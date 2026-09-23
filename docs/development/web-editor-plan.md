# Local configuration editor plan

[Documentation index](../README.md) · [Development guide](README.md)

Status: approved implementation plan (commit `a440e9a`), prepared September 5, 2026 against `main` at `c88ad1f` (2.2.0). The experimental branch is `feat/web-config-editor`, checked out separately in `../macrowhisper-editor` so the original checkout can remain on `main`. The branch now contains the connected Defaults/Insert slice and matching resource assembly; signed-build and release verification remain gates before publication.

## Current implementation status

The connected editor is served by the running daemon and opened with
`macrowhisper --editor` (or `-e`). `macrowhisper --get-editor-url` (or `-eu`)
prints the fresh authenticated URL without opening a browser. Both commands
contact the existing daemon through the same-user Unix socket; they do not
start another daemon, install a service, or change the selected configuration path.

The HTTP server binds to `127.0.0.1`, prefers the saved user-defaults port or
`49172`, and falls back to an OS-selected loopback port. A single-use bootstrap token in the URL fragment is
exchanged for a bearer session, then removed from the address bar. The browser
keeps that session in tab-scoped `sessionStorage` with an eight-hour idle deadline
extended by authenticated activity; a new
tab/bookmark or daemon restart requires a fresh editor link. API reads and writes
require the bearer and exact loopback Origin/Host checks.

The JSON configuration remains canonical. The connected writable scope is
Defaults and Inserts; URLs, Shortcuts, Shell, and AppleScript are present for
cross-action context but remain live-snapshot-backed/read-only until their
type-specific editors are implemented. Choices save immediately. Text inputs,
textareas, numeric text, and composite placeholder editing save on blur; there is
no global Save button. Revision, configuration generation, and disk fingerprint
checks reject stale drafts. Explicit `null`, empty strings, `false`, and `0`
remain distinct from omission or inheritance.

Invalid, empty, legacy, future-version, or unknown-field files are reported as a
disk problem and are not rewritten when the editor opens. The runtime fallback
is shown separately. A failed validation or persistence write retains the draft;
an external edit produces a conflict with an explicit review/reapply choice.
Changing the selected configuration path or restarting the daemon invalidates
the old generation/session.

The preferred port is separate from the JSON configuration. Its set/reset CLI
commands rebind only the editor listener while the daemon is running; a
stopped daemon uses the saved preference at next start. Replacement is bound
before the previous listener is retired, accepted requests drain before the
new address is published, and failure retains the old listener and preference.
The CLI reports the actual bound address, including fallback. Old tabs can
disconnect when the origin changes and must retain unsaved drafts for recovery.

## Remembered browser access security gate

The clean-bookmark, browser-initiated first approval remains **blocked** under
the current plain-HTTP loopback origin and same-user requirement. It has not
been implemented. The present one-time CLI bootstrap remains the supported
way to authorize a new tab after its previous session is gone.

The product does **not** require remembered approval to survive daemon restart
or a listener port change. A proposed narrower design keeps a high-entropy
browser re-entry capability in persistent browser storage, but holds its
authorization only in this daemon's memory. It exchanges that capability for a
tab-scoped working session on a clean bookmark visit. A new daemon must never
load or accept an old capability. A successful listener move invalidates it;
a failed move keeps the old listener and generation. This proposal correctly
answers the **stale-token replay** part of the port-takeover concern: after the
daemon or listener generation ends, a different local process can read the old
capability but cannot redeem it against a later Macrowhisper generation.

| Case | Result if generation checks and invalidation are implemented correctly |
| --- | --- |
| Close and reopen a tab, or restart the browser while the same editor listener runs | The stored capability can mint a fresh working session without another approval, in a normal browser profile that retains site storage. |
| Restart the daemon | In-memory authorization disappears; the old capability must be rejected and cleared, then the browser offers fresh approval. |
| Successfully move the listener to another port | Re-entry authorization and working sessions for the old listener must be revoked before the old address can be served by another process. The new origin needs approval. |
| Fail or roll back a listener move | Keep the old listener and its authorization; do not invalidate or mint for the discarded replacement. |
| Replay an old capability after either successful change | Reject it even if the old port is later reused. A random capability alone does not identify the generation; the server must hold the only matching authorization in memory. |
| Another local user temporarily serves the old port | The old capability is useless after generation invalidation, but a browser visit to that user's page can install same-origin code that survives and captures future credentials. This case fails the current gate. |

`EditorServer` already clears bootstrap and working sessions on start, stop,
and successful rebind. A successful rebind pauses acceptance, drains accepted
requests, then publishes the new port and clears auth under the state lock; a
failed rebind leaves the old listener and auth intact. A future re-entry map
would need exactly those boundaries, with an explicit listener-generation value
and validation under the same lock as capability lookup. `stop()` clears auth
before releasing the port, but unlike rebind it does not wait for accepted
workers to finish. A strict shutdown guarantee for a new re-entry exchange
needs drain or generation rechecks before token issuance and other side effects.
Rapid stop/start can also briefly choose a fallback port while the old socket
closes. These are code-review findings, not runtime race-test results.

There is still a **future-origin compromise** after port takeover. While
Macrowhisper is stopped, another account or process can bind the bookmarked
`127.0.0.1:port`. If the owner opens that bookmark, the other process can serve
a page that registers a service worker at the origin. Loopback HTTP is treated
as a potentially trustworthy web context, and service worker registrations
persist across browser restarts and can control later navigations at that
origin. After the other process releases the port and Macrowhisper returns, the
worker can serve altered editor JavaScript on a later visit. That JavaScript can
read a **new** re-entry capability or intercept a newly issued working session.
The old capability being invalid does not stop this later theft. This is an
inference from the [Secure Contexts loopback rule](https://www.w3.org/TR/secure-contexts/#is-origin-trustworthy)
and [Service Workers registration, lifetime, and navigation rules](https://www.w3.org/TR/service-workers/).
No exploit was run against the user's browsers or service. Exact Host/Origin
checks cannot distinguish the program that previously served the same origin;
a header or script check from the page cannot be trusted after that page is
controlled by the malicious worker. The same latent issue also affects a
future `-e` bootstrap if a hostile worker is already installed for that origin.

Therefore, limiting re-entry authorization to one daemon generation is a useful
improvement but does **not** by itself pass the existing port-takeover and
same-user security gate. Do not implement persistent origin storage on that
basis alone. A further proof must prevent or recover from hostile origin code
surviving a takeover, including Safari and Chromium behavior, before enabling
remembered access. The owner does not want a browser extension or Keychain
password/trust-enrollment experience.

### Candidate: stable launcher, temporary editor origin

A later proposal separates the bookmarked address from the authenticated
editor: `http://127.0.0.1:49172/` (or the chosen preferred entry port) serves
only an unauthenticated redirect to a different loopback port selected for the
current editor generation. The redirect has no bearer, bootstrap fragment,
approval code, configuration data, or credential-bearing cookie. `-e` and
`-eu` must open/print the temporary editor origin directly when carrying a
bootstrap fragment: a fragment on the launcher URL can be read by a hostile
launcher page and can be inherited by a redirect whose `Location` has no
fragment. Do not use cookies for editor authority because cookies are shared
across ports on the same host. First approval
occurs at the temporary editor origin. Its browser re-entry capability remains
authorized only in the current daemon's memory. The bookmark stays the same
after daemon restart; the new editor origin requires approval again. The
previous per-daemon proposal did **not** inherently make the bookmark URL
stale; this split addresses the origin-takeover problem instead.

This is a promising answer to the **specific** hostile-service-worker-at-the-
bookmark attack. Browser origin includes scheme, host, and port. A worker
registered at the launcher port cannot register for or control a different
editor-port origin. With no editor credential at the launcher, its compromise
can block or misdirect discovery but should not authorize reads or writes.
This conclusion assumes the browser reaches an editor origin that the attacker
has never controlled, the editor rejects cross-origin API calls and browser
messages, and all credentials are issued and consumed only at that editor
origin. The current editor already uses explicit bearer authorization and
`frame-ancestors 'none'`; the new launcher and approval flow still need review.
The origin distinction follows the [HTML Standard](https://html.spec.whatwg.org/multipage/browsers.html#origin),
and worker registration is constrained to its own origin by the
[Service Workers specification](https://www.w3.org/TR/service-workers/#register).
The fragment rule is in the [Fetch Standard](https://fetch.spec.whatwg.org/#concept-response-location-url),
and cookie port sharing is described in [RFC 6265](https://www.rfc-editor.org/rfc/rfc6265#section-8.5).

A fresh **port** is not a proof of a never-before-controlled origin. Port
numbers are only 16 bits; the OS may reuse one after a restart, and an attacker
who temporarily serves candidate ports could plant workers there if the owner
visits them. Macrowhisper cannot inspect every browser profile for such prior
registrations. The launcher can also be occupied at daemon startup, in which
case its bookmark cannot redirect until that port is free; CLI discovery must
remain a fallback. The preferred-port setting currently moves the sole editor
listener, so implementing this design also requires deciding that the saved
port selects the launcher, reporting both launcher and actual editor addresses,
and handling immediate launcher moves without changing transcription automation.
On this Mac, an isolated bind check found that `127.0.0.2` and
`127.42.19.7` were unavailable without configuring additional loopback
addresses; only `127.0.0.1` bound. Do not assume random loopback IP literals
expand the origin space without a portable implementation and verification.

The candidate has not passed the security gate or been implemented. Before
approval, prove how editor-origin reuse and attacker pre-seeding are prevented
or bounded acceptably, and test launcher compromise, first approval, restart,
rebind, fallback, and old-listener shutdown in isolated Safari and Chromium
profiles. Do not treat a redirect by itself as an authenticator.

This follows from the browser's [scheme/host/port origin
definition](https://developer.mozilla.org/en-US/docs/Glossary/Origin) and
[origin-scoped persistent storage](https://developer.mozilla.org/en-US/docs/Web/API/Web_Storage_API).
The [Web Cryptography specification](https://www.w3.org/TR/WebCryptoAPI/#key-storage)
also makes persisted `CryptoKey` objects available through ordinary web
storage and warns that applications sharing a scheme, host, and port share its
storage partition. A nonextractable key prevents export; it does not prevent
same-origin JavaScript from using an allowed signing operation.

The current boundary relies on a same-user Unix-socket bootstrap, short-lived
in-memory server tokens, and a tab-scoped working session. Exact Host/Origin
checks, no CORS, and authenticated reads and writes still prevent ordinary
cross-origin websites from accessing the editor. Do not put durable browser
credentials in `localStorage`, cookies, IndexedDB, or origin-scoped browser keys
until a service identity that survives port takeover is proved. Keep approval
requests bounded and fail closed on cancel, timeout, lock, or user switching if
an approval flow is later developed.

The existing AppKit folder-picker bridge shows that a
LaunchAgent can request UI in an active login session, but it does not prove
prompt delivery while locked or during fast user switching. Any new design
needs signed LaunchAgent and second-account port-takeover tests before release.
The owner rejected a Keychain password/trust-enrollment prompt and browser
extensions. Native approval on each new visit would avoid storing a remembered
capability, but would not provide the requested silent re-entry and would not
by itself remove a hostile service worker. The temporary editor-access plan
remains open.

Release verification still needs an explicitly authorized connected runtime
session for Safari and Chromium, normal and alternate ports, the live port
handoff, keyboard and VoiceOver operation, light and dark themes, narrow
windows, and 200% zoom. Isolated frontend and Swift tests, signed builds, and
fixture previews cannot establish those platform behaviors. The script archive
and Homebrew fixture layouts can be checked offline; publishing a matching
Homebrew archive and formula remains a coordinated release step.

## Product goal and decisions

Give people a comfortable way to configure Macrowhisper without learning JSON. The existing configuration file remains canonical, and manual editing remains supported. The editor presents actions, defaults, inheritance, and conditions as understandable controls over the same behavior.

The brief establishes these decisions:

- Serve a local editor from the existing daemon. Use a predictable loopback port with an available-port fallback and Unix-socket discovery. No editor-port setting in the configuration for the first milestone.
- Add `--editor` and `-e` to open it, and `--get-editor-url` and `-eu` to print an authenticated opening URL without opening the browser.
- Save discrete choices immediately. Save text inputs and textareas when the user leaves the editing control, including numeric text inputs. No timer-based text autosave and no global Save button.
- Show Defaults first as a direct main-panel destination. Organize Inserts, URLs, Shortcuts, Shell, and AppleScript as contextual rail collections whose concrete actions open in the main panel. Keep one search field in the rail: search every group at the root, then only the open group while browsing it.
- Show inheritance explicitly and provide action pickers, plain-language condition controls, and placeholder insertion. Do not expose condition syntax in the normal path; preserve unusual expressions exactly and offer an exceptional recovery action when richer controls cannot represent them faithfully.
- Build with React, TypeScript, and Vite; ship static assets with Macrowhisper. Node is a development/build dependency only.
- Treat polished light and dark modes as a requirement of the first useful editor. Limit the number of supported screens before lowering their design quality.
- Support manual installation and Homebrew resource layouts before the feature is release-ready.

The first implementation should establish a polished Defaults screen and a complete Insert editing flow. Building all five action editors at once would make the foundational interactions harder to review.

## Findings from the current repository

| Existing foundation | Consequence for the implementation |
| --- | --- |
| [AppConfiguration](../../src/macrowhisper/Config/AppConfiguration.swift) has typed models, custom encoding, sequential version migration, and version 3 placeholder escaping. | Reuse these semantics. A generic JSON form or dictionary-only mutation layer is insufficient. |
| [ConfigurationManager](../../src/macrowhisper/Config/ConfigurationManager.swift) validates references, conditions, and chains and verifies a temporary file before atomic replacement. | Extract a transaction API around that work. The current `saveConfig()` can return without saving and catches errors despite its `throws` signature; HTTP must not interpret a normal return as successful persistence. |
| The manager has a serial queue, but not every existing write/callback path forms one atomic transaction. | Audit editor, CLI, watcher, startup normalization, and config-path switching together. Do not add HTTP writes around a separate read/modify/save sequence. |
| The loader can fall back to in-memory defaults for invalid files and has recovery side effects for empty files/read failures. | Model disk validity separately from runtime configuration. Editor reads and candidate validation must not invoke a loader that can reset files. |
| [ConfigChangeWatcher](../../src/macrowhisper/Watcher/ConfigChangeWatcher.swift) follows file replacement; manager suppression currently skips the next event. | Preserve replacement and symlink handling, but make internal-write suppression identity-aware so it cannot hide an unrelated external edit. |
| [SocketCommunication](../../src/macrowhisper/Networking/SocketCommunication.swift) creates the per-user socket with mode `0777`. | A socket path containing a UID does not authenticate its caller. Restrict access and verify peer identity before issuing editor credentials. |
| [Swifter is already a dependency](../../src/Package.swift); its resolved implementation defaults to a broad listen address and reads declared request bodies before routing. | Set the loopback address explicitly. Prove dynamic-port discovery and stream cancellation, and enforce request limits before body allocation rather than only inside routes. |
| [SchemaManager](../../src/macrowhisper/Utils/SchemaManager.swift) searches beside the binary, Homebrew share paths, and development locations, with current-directory precedence. | Reuse installation layout concepts, but do not automatically serve executable JavaScript from arbitrary working directories. |

The existing [configuration reference](../configuration.md), [action reference](../actions.md), [conditions](../triggers-and-conditions.md), and [placeholder catalog](../placeholders-and-context.md) remain the canonical behavioral documentation. This plan describes the editor, not another maintained copy of those references.

## Design direction

Reading this as a settings workspace for everyday Superwhisper users, with a restrained monochrome language and familiar macOS interaction patterns. This is a new interface inspired by the user's description of Superwhisper, not a claim to reproduce its current UI or official design tokens.

The requested taste skill is primarily a marketing-page skill and explicitly excludes dense product interfaces. Use accessible form and navigation patterns here. Do not transfer its hero layouts, decorative photography, animation quotas, or section-composition rules into a configuration tool.

### Visual system

- Neutral whites and pale grays in light mode; charcoal surfaces and soft white text in dark mode. Use semantic CSS variables for surfaces, borders, text, selection, focus, and validation states. No decorative color gradients or glass panels.
- Use the local system sans-serif stack, with a system monospace stack only for payloads, paths, and syntax. Start around 14px body text, 13px supporting text, and 22px screen headings; verify readability rather than shrinking everything to fit.
- Use a consistent 4px spacing scale, roughly 36px control heights, 8px control corners, and restrained popover elevation. Group related settings with spacing and section separators instead of a card around every field.
- Keep primary actions monochrome. Use semantic error/warning color sparingly with text and icons so meaning never depends on color alone.
- Default to the system theme and offer System / Light / Dark. Store this presentation preference in the browser, outside `macrowhisper.json`.
- Keep motion limited to short focus, selection, disclosure, and status transitions. Respect reduced motion. Working design values: variance 2/10, motion 2/10, density 5/10, adapted to a daily-use settings tool.
- Use native controls where suitable and a single family of accessible primitives for menus, dialogs, and popovers. Radix Primitives is the proposed foundation because it supplies unstyled behavior that can be designed for this interface. Complex controls still require application-level keyboard and screen-reader testing. [Radix documentation](https://www.radix-ui.com/primitives/docs/overview/introduction).

### Layout and hierarchy

On desktop, use one quiet contextual left rail beside one editing pane. Its root shows Defaults and the action groups. Root search finds actions across all five groups. Opening a group changes the rail to that group's list and a group-scoped search filters only its actions; keep the group heading and Back control visible while filtering. **New Insert** appears when the group search is empty; once the user types, a quiet divider replaces it above the results. Keep the search query and results visible after an action is selected. Selecting a pinned action or search result from the root keeps the root rail open; selecting a result from a group keeps that group's list open. An empty Inserts search offers **Create Insert “<query>”** when the name is unused across all groups. It opens the existing creation form with the name prefilled and waits for the user to complete and submit it. Other groups remain read-only and have no create CTA. Browsing a group does not replace the current main panel. Only choosing a concrete action navigates away from the open Defaults or action editor. Action overflow triggers display only an ellipsis and retain an accessible label. This keeps quick cross-group browsing without spending width on a second permanent sidebar. Keep a compact page title and save state in a stable location. A compact sidebar status opens secondary editor details for the selected configuration filename, bounded Copy/Reveal actions, and Appearance; the full path stays accessible without becoming permanent copy. Connection and save failures become prominent and offer copyable diagnostics containing schema and revision metadata without exposing those internals in the healthy panel.

Defaults should group fields by purpose: general behavior, insertion, clipboard, recordings, chains/scripts, and advanced settings. Keep these areas sectional, open one at a time, and make each collapsed summary describe its effective behavior rather than expose an implementation-oriented field count. Start with the overview fully collapsed whenever the user enters Defaults; disclosure state is temporary presentation state and is not stored in the browser. Insert editing uses the same centered card/disclosure rhythm: one overview surface keeps the stored action name primary, shows **Auto-paste** or **Do nothing** as template detail when applicable, and keeps Rename visible beside an overflow menu whose trigger is an ellipsis with an accessible label, and whose actions are Pin/Unpin, Duplicate, and Delete. Pins are editor preferences outside `macrowhisper.json`, scoped to the selected configuration. Payload follows as the primary card, then the overrides, conditions, triggers, and chaining that are actually configured. Empty sections offer an explicit Add control instead of rendering every possible schema field. Conditions first show any saved rule, including an inert one, and Add condition offers only Payload plus eligible settings that the action explicitly configures; omit the control when no target is available. Search should reveal a matching field inside a collapsed group.

On narrow windows, turn the contextual rail into a modal drawer. Opening a group reveals its action list without replacing the main panel; selecting an action closes the drawer onto that editor, whose Back action reopens the same root or group context. No horizontal form scrolling. Verify at 1440, 1024, and 768px widths plus a narrow layout, with 200% zoom and long action names.

The initial frontend milestone must include actual interactive components with synthetic configuration fixtures in both themes. The fixtures must cover a populated Defaults screen, an inherited Insert, a custom override, a built-in template with retained conditions, an inert or unusual condition that needs review, an invalid field, a conflict, a healthy empty action list, and a disconnected editor. Empty action dictionaries are valid configuration states and must use creation prompts rather than disk-error treatment. The visual review is an iteration milestone, not a requirement for another permission prompt.

## Editing behavior

### Save and draft states

Each field tracks the server value, local draft, and the revision from which editing began. A dirty text field displays `Unsaved`; a submitted change displays `Saving…`; only a successful server response permits a brief `Saved` acknowledgement, which clears after roughly two seconds. Routine status and reset actions occupy stable utility slots that remain visually empty when idle, so their appearance does not resize the setting row. Validation and storage failures retain the draft and explain the problem inline. Save activity does not become part of a collapsed effective-behavior summary. Field-level Revert discards the draft without allowing the same focus transition to start a write; Retry remains explicit after transport failure.

Treat a textarea plus its placeholder toolbar as one editing boundary. Opening the placeholder menu or clicking an insertion pill must not cause a premature blur-save or lose the insertion position. Leaving that composite control validates and commits the resulting text. Respect IME composition and preserve text selections and undo behavior. Enter inserts a newline in textareas; ordinary single-line fields may commit on Enter.

Serialize outgoing mutations per browser tab. Consecutive rapid choices must not let an older response overwrite the newest local selection. A control must remain visibly pending until acknowledged. After an uncertain network result, fetch the current revision before retrying; do not blindly replay an action creation or rename.

Browsing an action group changes only the contextual rail and does not run the destination-navigation flush; ordinary text controls still commit when that interaction moves focus beyond their editing boundary. Selecting a concrete action or Defaults is internal navigation: it attempts to commit a valid text draft before leaving. Invalid/conflicted drafts remain available and navigation offers an explicit discard choice. Register the browser's unsaved-change warning only while drafts or unacknowledged writes exist; browser close warnings are best-effort, so do not depend on an unload request to save data. Do not persist payload drafts into browser local storage by default.

### Controls must preserve meaning

| Concept | Planned control and behavior |
| --- | --- |
| Inheritable boolean | `Use Defaults (On)` / `On` / `Off`. The Defaults choice writes inheritance, not the displayed effective value. An accessible description names the Defaults field. |
| Inheritable number | `Use Defaults (0.3 s)` or an explicit numeric value with its unit. Empty typing is a draft, not zero or an implicit reset. |
| Root default | Show the resolved shipped value with a subdued `Built-in` marker and field-specific `Use built-in` behavior. For ordinary numeric Defaults, blank commits `null`/the shipped value while explicit `0` remains distinct; preserve special nullable meanings such as history retention. Do not give root defaults an action-style parent inheritance control. |
| Action payload | One plain-language mode control chooses Custom text, Auto-paste dictation, or Do nothing without exposing serialized sentinels. `action` is required and has no Defaults payload to inherit. Empty text and `.none` remain separate choices. Replacing non-empty Custom text retains the exact value in tab-scoped editing state and offers an explicit Restore action; this recovery follows navigation and rename but is not written to configuration or browser-local storage. |
| Built-in templates | Show `.autoPaste` and `.none` as named modes with their actual effective settings. Template-owned controls and Conditions are unavailable while the mode is active. Preserve their stored sibling values and conditions; template behavior governs while active, and the stored values resume when custom text returns. `.autoPaste` remains deletable, with normal fallback and chain-reference cleanup. |
| `nextAction` | Search all five action groups. Include `Use Defaults` and explicit `Stop chain`; exclude the current action and disable choices that would create a loop. The compact state row names the effective action when this is the first step and notes that inherited chaining stops on later steps. An explicit action that matches Defaults is marked `(current Default)` but remains explicit. Preserve invalid saved links for deliberate repair. Server validation remains authoritative. |
| `defaults.activeAction` | Search existing actions, with a clear `None` option. Label it as the fallback action, not the next step. |
| `moveTo` | Default, Keep recording, Move to folder, Delete recording. Preserve `null`, empty text, a path, and `.delete` respectively. The connected editor uses the authenticated daemon's native directory picker; text entry remains available. |
| `icon` | Default, No icon, or Custom. Do not translate an empty icon to `.none`. |
| `triggerLogic` | Any type can match (default) / All types must match, with consequence-oriented copy. Omitted and explicit `or` values share the same visible default because this field is not inherited from Defaults. An invalid saved value always exposes its repair choice, even when fewer than two trigger types are configured. |
| Input conditions | Show every saved rule, including an inert one, and offer Add condition for Payload plus eligible settings that the action explicitly configures. Do not offer inherited-only settings. Removing a rule removes that inside/outside exception. An unmet setting rule resolves from Defaults; an unmet Payload rule skips the payload while other lifecycle behavior can continue. Normal controls serialize tokens without showing pipe syntax. Repeated, contradictory, malformed, or unsupported expressions remain exact and visibly flagged until the user deliberately replaces them through exceptional visual recovery; there is no permanent raw-condition editor. |
| Trigger expressions | Present configured trigger types as a full-width list. Voice uses one ordered list that can mix phrase and regular-expression rows. Each phrase keeps Beginning/End visible; regex rows show a quiet Regex badge and omit placement. Explicit Add phrase and Add regular expression actions create the desired row type. Phrase and non-voice row menus own exception state and removal; regex row menus expose removal only. Excluded saved values retain a visible Except badge without exposing marker syntax. Empty separators are tolerated on read and normalized only after a deliberate edit. Blank pending rows remain available in their original positions across ordinary focus changes and saves to later rows, but never persist after collapse or navigation. Regex behavior and exception-only matching use short, muted info notes beneath the affected group rather than warnings or more left-column description. Genuinely unrepresentable values remain byte-for-byte intact in a compact remove-or-documentation recovery state rather than a raw editor. |
| Placeholders | A compact, categorized `Insert placeholder` menu offers result, captured-context, workflow, recording-folder, and Date sources as full-width rows with a clear name-purpose hierarchy and no repeated raw syntax; common Date formats are direct choices. It opens with no selected row. Pointer hover follows the row directly without changing focus or selection, while keyboard navigation introduces a quiet state only after an arrow, Home, or End key; keyboard state temporarily takes precedence until the pointer moves again, so only one row appears active. A stable review row counts every complete occurrence without reacting to caret movement or opening automatically after insertion. Review participates in the same one-open-at-a-time disclosure set as Insertion behavior, Conditions, Triggers, and Chaining. Selecting one occurrence opens one inspector; selecting it again closes only the inspector. The inspector source selector mirrors the insertion menu's built-in and direct Date choices, then exposes the complete runtime transform catalog and ordered multiline regex replacements with capture-group guidance plus compact symbolic reordering and removal actions. Replacement helpers edit semantic values: Return and typed `\n` mean a line break, while `\\n` means literal `\n`. Custom text shows real lines in ordinary text but keeps complete placeholders canonical and inline; a Return typed inside a complete placeholder is normalized only on commit. JSON escaping remains a backend concern. Repeated occurrences remain independent. Custom metadata paths and XML tags display their exact identities as fixed sources rather than offering a replacement selector, while retaining the same transform and replacement controls. `raw:` and `json:` prefixes survive structured edits but remain manually controlled in the payload. Action-result and recording-folder indexes accept only blank or non-negative digits; invalid hand-written values remain exact and visibly flagged until repaired. Structurally unsupported syntax remains exact, raw, and read-only to the inspector. Do not expand placeholders against private live context in the editor. |

An effective-value explanation is a configuration explanation, not a simulation of execution. Conditions depend on runtime focus: an unmet setting rule uses Defaults, while an unmet Payload rule skips the payload and can leave later lifecycle behavior active. Built-in templates retain stored conditions but their protected behavior takes precedence, and clipboard stacking/attachments are controlled by the root action for the full chain. Reuse or extract the production resolution rules where necessary, with regression coverage shared across watcher and CLI expectations.

Existing input-condition strings can contain repeated or conflicting tokens; validation accepts these and the runtime uses the last occurrence. A structured control should prevent generating duplicates, but preserve an existing expression byte-for-byte and flag it for exceptional recovery until the user deliberately replaces it with supported visual rules. Do not silently simplify it when loading or expose a permanent raw editing mode. Resolve new-configuration watch paths through the backend's `AppConfiguration.defaultConfig()` behavior, not a hardcoded schema example or the lower-level defaults factory, which still contains the legacy folder path.

### Insert action lifecycle

Include creating, duplicating, renaming, and deleting Inserts before calling the first Insert editor complete. Creation uses a local draft until name and required payload are valid, then creates the whole action in one transaction. Keep Rename visible on the action surface; its overflow menu contains Pin/Unpin, Duplicate, and Delete. Pinning is an editor preference outside `macrowhisper.json`, keyed to the selected configuration. Show **New Insert** when the Inserts group search is empty, then replace it with a divider while filtering. When an Inserts search has no matches and the name is unused across groups, offer **Create Insert “<query>”** to open the existing creation form with the name prefilled; do not create an action until the user completes and submits the form. Keep the other action groups read-only and omit create controls from them. An explicit Create action is compatible with avoiding a global Save button.

Names are globally unique across all action types. Action rows keep the stored name primary and show Auto-paste or Do nothing only as template detail. Rename must update relevant `activeAction` and `nextAction` references atomically across the configuration. Deletion, including for `.autoPaste`, identifies inbound references in its confirmation, then clears them and removes the Insert in one transaction: action-level and Default `nextAction` links become explicit stops, and `defaults.activeAction` becomes no fallback action. The UI confirms the concrete deletion and its affected settings. Empty Inserts lists offer **Create Insert**; an unmatched Inserts search offers **Create Insert “<query>”** only when the name is unused, and opens the form with that name prefilled without automatically creating the action.

## Backend architecture

```mermaid
flowchart LR
    CLI[CLI editor command] --> Socket[Same-user Unix socket]
    Socket --> HTTP[Editor server]
    Browser[Browser editor] --> HTTP
    HTTP --> Manager[ConfigurationManager transaction]
    Manager --> File[Canonical JSON file]
    File --> Watcher[Existing file watcher]
    Watcher --> Manager
    Manager --> Runtime[Existing runtime callbacks]
    Manager --> Updates[Revision notifications]
    Updates --> Browser
```

The dedicated `EditorServer` and resource resolver keep HTTP routing outside
`main.swift`; the entry point owns lifecycle and dependency wiring. Editor
startup belongs to daemon startup after configuration/socket setup, including
the existing missing-recordings-folder recovery flow. Runtime callbacks are
installed before accepting editor mutations. The editor remains available when
no recordings are being watched or the config is invalid.

The implementation binds explicitly to `127.0.0.1`, tries documented port
`49172`, and lets the OS allocate another loopback port when necessary. Multiple
macOS user sessions can coexist. Editor failure does not take down transcription
automation; it is reported through logs and the editor CLI commands.

`--editor` / `-e` requests a fresh opening URL, opens it with the normal macOS browser mechanism, and prints the clean address. `--get-editor-url` / `-eu` prints only the fresh authenticated opening URL to stdout, with errors on stderr and a nonzero failure status. If opening the browser fails, explain that `--get-editor-url` can supply a fresh link. Do not start a second daemon or change service installation automatically when these commands fail.

### Authentication and HTTP boundaries

Issue short-lived, single-use bootstrap tokens only to the same-user CLI. Validate the daemon socket's ownership/type on the client and peer UID on the server; review safe handling of pre-existing socket paths and restrict permissions while preserving same-user CLI behavior.

Keep the clean address separate from the credential-bearing opening URL. Prefer a fragment token, exchanged by the local bootstrap page in a same-origin POST and immediately removed with `history.replaceState`. Tokens and config payloads must not appear in request logs, referrers, analytics, or third-party asset requests. The page loads bundled resources only.

The implementation uses an origin-scoped bearer session in tab
`sessionStorage`, supplied explicitly on API requests, with an eight-hour
server-side idle expiry extended on authenticated requests and invalidation on
daemon restart or listener port change. The browser's initial expiry metadata
is not used to reject a still-active tab session after reload. A clean-URL reload in
the same tab normally remains connected; a new tab or bookmark requires `-e`
or `--get-editor-url` again. Cookies are intentionally not used for this local
credential flow. The security rationale remains documented in [RFC 6265,
weak confidentiality](https://www.rfc-editor.org/rfc/rfc6265#section-8.5) and
[cookie attributes and localhost behavior](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Set-Cookie).

Validate exact Host including bound port, reject foreign/null Origins on mutations, require JSON plus an explicit authentication header, deny cross-origin API access, and reject unexpected methods/content types. Protect configuration reads as well as writes. Use no-store for private responses, a restrictive CSP with frame embedding disabled, no-referrer, and nosniff. Serve only a bounded asset root, reject traversal/symlink escapes, and enforce request-size, connection, and timeout limits. SameSite alone is not a complete CSRF defense. [OWASP CSRF guidance](https://cheatsheetseries.owasp.org/cheatsheets/Cross-Site_Request_Forgery_Prevention_Cheat_Sheet.html).

This protects against unrelated websites and other users obtaining editor access; it is not a sandbox against software already executing as the same macOS user. No action-execution, shell evaluation, arbitrary file-read, or remote-access API is part of the first editor. The folder-picker endpoint is a bounded native-UI bridge: it starts one daemon-owned directory panel, returns only the path explicitly selected by the user, and never lists or reads a client-supplied path. The HTTP request returns a short-lived operation ID immediately and the browser polls its authenticated status, so the server worker is never held open by user interaction. The configuration-reveal endpoint accepts no request body and can reveal only the manager's currently selected configuration path; it is not an arbitrary Finder or file-access primitive.

### Configuration transaction contract

Define one manager-owned operation with an expected revision and a bounded set of typed edits. Address fields using structured path segments, not dotted strings that misinterpret punctuation in action names. Distinguish an absent edit, an explicit null value, and removal of a field; decoding a partial patch directly into ordinary optional Codable properties loses this distinction. Allow related edits in one atomic transaction for action creation and rename. Route existing CLI mutations through this same transaction boundary, not merely HTTP edits.

The operation must:

1. Enter the manager's serialization boundary, check configuration identity/path and revision, and read the current disk state without loader recovery side effects.
2. Reject stale, malformed, unsupported-version, or unsupported-field state without replacing it. Initially block editor writes to legacy configurations that require migration; direct users to the existing migration workflow. Do not migrate merely by opening the editor.
3. Copy the typed candidate, apply only allowed edits, and validate the complete result using the existing semantic rules plus appropriate field type/range constraints. Do not impose new global restrictions on hand-edited configurations unintentionally.
4. Encode using the established persistence conventions, verify the candidate through a side-effect-free validator, and use a unique temporary sibling of the resolved target. Preserve intended symlink, file-permission, and schema handling.
5. Recheck the external disk fingerprint as close to replacement as possible, atomically replace the file, and report any failure to the caller. Clean up only the transaction's own temporary file.
6. Publish the committed in-memory configuration, revision, and runtime reconfiguration event only after persistence succeeds, returning the canonical committed snapshot to the caller. Failure must leave both accepted runtime state and the original valid file unchanged.

Distinguish disk identity/fingerprint, disk validity, and accepted runtime revision. Include a configuration generation that changes on path selection and daemon restart so old browser drafts cannot be applied to a different config. Do not depend solely on file modification time or on the watcher having fired already.

A fingerprint check detects normal concurrent edits, but atomic file replacement is not a filesystem compare-and-swap against an arbitrary noncooperating editor. Test the remaining read/replace window, preserve a recoverable pre-write snapshot, and document this boundary accurately. Do not promise universal race-free external editing on the strength of a revision number.

Typed re-encoding may normalize null/omitted fields and formatting. Preserve their documented semantics. Detect unknown keys before edits so unsupported data cannot be silently dropped; the first implementation may enter read-only mode with a specific explanation rather than attempt lossless editing of a future model.

### API and live synchronization

The initial API should expose an authenticated configuration snapshot, schema/UI metadata, validated mutations, and change notifications. Return stable errors with field path segments and a readable message. Distinguish validation failure, stale revision, authentication expiry, invalid disk state, resource mismatch, and persistence failure.

Keep schema-provided types, descriptions, constraints, and examples separate from a thin UI metadata map that supplies labels, groups, control choices, and special semantics. Generate frontend types where practical; do not hand-maintain a second copy of every configuration field. Add coverage that every editable Defaults and Insert field has metadata or a deliberate read-only explanation. Use stable identifiers and backend path mapping for errors, rather than parsing English validation messages.

Prefer SSE for revision notifications if the resolved server supports cancellable bounded streams. With bearer authentication, use a fetch-based stream or choose bounded polling; native EventSource cannot simply be assumed to send an Authorization header. First prove stream cleanup, sleeping/waking browsers, and reconnect behavior. Notifications announce revision/validity, then the browser fetches a fresh snapshot; missed events are harmless after resynchronization.

Clean fields update on external changes. Dirty fields retain their base value and draft; conflicting writes receive a conflict response rather than silently replacing newer data. Initially offer compare/reload/reapply with explicit user choice instead of an automatic merge. Config-path changes cancel pending writes and require resynchronization. Invalid external JSON displays a blocking file error and identifies runtime fallback separately. The editor must never turn fallback defaults into an automatic replacement for the user's broken file.

## Resources, installation, and documentation

Put frontend source in `editor/` at the repository root, with pinned dependencies and a lockfile. Keep generated frontend output and test artifacts under `.build/`. Vite's production output is static; neither its development server nor `vite preview` is the shipped server. [Vite production build guidance](https://vite.dev/guide/build.html).

The shared resource resolver retains existing schema behavior where compatible.
It resolves editor assets from the installed executable/resource root, including
resolved Homebrew symlinks, or the explicit `.build/editor` development path.
It does not give arbitrary working-directory JavaScript precedence and fails
clearly when the required editor entry point or assets are missing.

Target Homebrew layout:

```text
bin/macrowhisper
share/macrowhisper/macrowhisper-schema.json
share/macrowhisper/editor/index.html
share/macrowhisper/editor/assets/...
```

Coordinate resource copying for signed Xcode builds, the SwiftPM developer workflow, manual archives/install/update/uninstall, and the Homebrew formula. The Xcode target copies the built editor directory beside the signed local binary; SwiftPM remains a compile-oriented developer workflow. The release helper builds the frontend before Xcode, verifies the copied resources, and asserts the deterministic archive layout below. The installer replaces the binary and owned share tree as one staged update, preserving the prior pair if replacement fails. The Homebrew formula is maintained in the separate formula repository; prepare and test a coordinated formula change without publishing it as part of local development.

Test both Apple Silicon and Intel prefix layouts, executable symlinks, paths containing spaces, and an offline launch from an unrelated working directory. Ensure an upgrade cannot leave an old editor paired with a new API and uninstall removes only owned editor assets.

Read the [release guide](releasing.md) before changing release tooling. Testing package construction does not require publishing a release, changing the live Homebrew tap, installing over the user's binary, or modifying launchd. Existing release versions and credentials remain outside this feature's work.

As implementation lands, update root setup/basic usage, CLI help and [CLI reference](../cli-reference.md), relevant configuration/action topics, [codebase map](codebase-map.md), development/resource build instructions, release packaging instructions, and the documentation index. Add a dedicated editor user page when real editor behavior exists; do not document proposed commands as already available.

## Implementation sequence and completion gates

| Milestone | Work and evidence needed to finish |
| --- | --- |
| Design the working controls | Complete for the fixture-backed React shell, Defaults and Insert screens, both themes, inheritance controls, placeholder insertion, blur saving, and error/conflict states. Continue the browser accessibility audit before release. |
| Establish safe transactions | Implemented the manager-owned revision/disk transaction and focused regression seams. Keep valid/invalid/stale edits, failed writes, symlinks, unknown fields, and interleaved CLI/watcher/editor updates covered. |
| Prove local access | Implemented loopback lifecycle, bounded resources, same-user bootstrap, auth/session handling, and CLI opening commands. Signed runtime verification of bind addresses, port fallback, browser re-open behavior, and failure states remains a release gate. |
| Connect the useful slice | Complete for the connected Defaults/Insert controls, Insert lifecycle, live synchronization, drafts, recovery, and actual canonical JSON changes. URL, Shortcut, Shell, and AppleScript actions are browsable through the same contextual rail and concrete selections open read-only panels; their type-specific editors remain future work. The Vite preview remains fixture-backed. |
| Package and verify | Release and install scripts now build frontend assets first and package/validate the binary, schema, and editor tree. Build and verify a signed manual-test binary and exercise offline resource layouts and installer fixtures before publication. |
| Expand action coverage | Reuse the proven architecture for URLs, Shortcuts, Shell, and AppleScript. Shell and AppleScript need code-oriented multiline editors that show decoded program text exactly: real source lines remain real lines, while language escapes such as `\n`, quotes, regexes, and backslashes remain code. Insert's hybrid newline presentation must not be applied to script source. Keep JSON serialization behind the backend boundary, preserve static source exactly, and apply action-type escaping only to resolved placeholder values. Add round-trip coverage before optional advanced builders or execution previews. |

Frontend design work and backend transaction work can proceed independently with a shared contract and synthetic fixtures. Delegate bounded tasks with explicit file ownership; integrate and review before parallelizing further. Keep changes small enough to review as coherent commits. Periodically bring main-branch changes into the experimental branch; do not merge or publish the editor until its release gates pass.

### Required regression and manual scenarios

- Invalid types, missing payloads, invalid conditions/trigger logic, duplicate names, missing references, and cycles never replace a valid config. Failed writes never produce `Saved` or a runtime commit.
- Inheritance survives Default / explicit / Default changes. Test empty strings, explicit false, zero, root resets, built-in sentinel templates, root-only chain defaults, and clipboard root ownership.
- Immediate toggle changes, blur commits, IME entry, placeholder insertion, long payloads, contextual group browsing, concrete action navigation, Defaults navigation, deletion references, and failed requests retain predictable draft behavior.
- Two tabs and external JSON edits cannot silently apply stale browser mutations. Test external edits arriving before the watcher, during internal-write suppression, successful and failed config path switches, symlink target changes, invalid/empty files, startup callback ordering, and reconnect after daemon restart.
- Unauthenticated reads and writes, foreign/null Origins, incorrect Hosts, cross-origin preflights/forms, token replay/expiry, other-user socket access, path traversal, oversized requests, and missing assets fail safely. Verify sockets are listening only on the intended loopback address.
- Existing configuration runners for defaults, chains, input conditions, and trigger logic remain green. Add focused production-backed regression runners for the new transaction and server contracts; the Swift package has no test target.
- Conditions coverage includes configured-target eligibility, pending rows that do not save before a context is chosen, setting fallback versus Payload skipping, inert saved rules, built-in retention with protected behavior, hidden normal-path syntax, and exact exceptional recovery for repeated, contradictory, malformed, or unsupported expressions.
- Complete real-browser flows in Safari and a Chromium browser, both themes, keyboard-only navigation, screen-reader labels, 200% zoom, and narrow windows. Verify error contrast and disabled/inherited controls remain readable.
- Run daemon/watch-folder/CLI integration using the signed workflow in an explicitly isolated test setup. The existing `--config` option persists selection and communicates with the running daemon; a worktree alone does not isolate runtime state. Design the test harness before invoking service-affecting commands.

## Remaining decisions to resolve during implementation

The engineering choices are now explicit: the default preferred port is `49172`
with an OS-selected loopback fallback; sessions are bearer tokens in tab-scoped
`sessionStorage`, valid for eight hours of inactivity and invalidated on daemon
restart or listener port change;
the browser uses bounded polling; and the compatible resource layout is
`bin/macrowhisper` plus `share/macrowhisper/macrowhisper-schema.json` and
`share/macrowhisper/editor/{index.html,assets/...}`. The remaining product scope
decision is intentional: type-specific editing for URLs, Shortcuts, Shell, and
AppleScript follows the connected Defaults/Insert slice. Unsupported fields stay
visible/read-only rather than being silently rewritten. Unsupported condition
expressions retain their exact saved value and expose only an exceptional visual
recovery action, not a permanent raw editor.
