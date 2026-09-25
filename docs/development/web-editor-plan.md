# Local configuration editor plan

[Documentation index](../README.md) · [Development guide](README.md)

Status: connected Defaults/Insert/URL implementation on `feat/web-config-editor`.
Fresh signed-build and connected runtime verification remain gates before
publication.

## Current implementation status

The connected editor is served by the running daemon and opened with
`macrowhisper --editor` (or `-e`). `macrowhisper --editor url` (or `-eu`)
prints the fresh authenticated URL without opening a browser. Both commands
contact the existing daemon through the same-user Unix socket; they do not
start another daemon, install a service, or change the selected configuration path.

The HTTP server binds to `127.0.0.1`, prefers the saved user-defaults port or
`49172`, and falls back to an OS-selected loopback port. A single-use bootstrap token in the URL fragment is
exchanged for a bearer session, then removed from the address bar. The browser
keeps that session in tab-scoped `sessionStorage` with an eight-hour idle deadline
extended by authenticated activity; a new
tab or daemon restart requires a fresh editor link. API reads and writes
require the bearer and exact loopback Origin/Host checks.

The JSON configuration remains canonical. The connected writable scope is
Defaults, Inserts, and URLs; Shortcuts, Shell, and AppleScript are present for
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
Editor availability is a separate user-defaults opt-out. It is enabled by
default and applies across configuration paths. `--editor disable` drains
accepted requests, stops the HTTP listener, and invalidates credentials without
stopping transcription automation; `--editor enable` starts the listener using
the saved preferred port. `--editor status` reports the saved state and
actual listener address. With no daemon, the commands change or read only the
saved next-start preference. Port preferences remain available while disabled
but do not activate the listener. A failed disable retains the old listener and
preference; a failed enable retains the disabled preference.

## Editor access boundary

The first editor release uses the CLI bootstrap only. `--editor` (`-e`)
opens a fresh authenticated URL in the default browser; `--editor url`
(`-eu`) prints a fresh single-use URL for a browser chosen by the user. A
new, unauthenticated tab obtains another link through one of those commands.
The editor has no browser-initiated approval endpoint or persistent browser
credential. A browser that restores an existing tab may also restore its
session; browser restart is not a guaranteed sign-out.
`--editor port` (`-ep`) reports the preferred and actual bound port;
`--editor port <port>` and `--editor port reset` change the saved preference.

The same-user Unix socket checks the peer UID before issuing a short-lived
bootstrap token. The browser exchanges it for a bearer held in that tab's
`sessionStorage`, removes the bootstrap fragment from the address bar, and
sends the bearer explicitly on protected requests. The server keeps sessions
only in memory, extends an active session's eight-hour idle deadline, and
invalidates sessions on restart or successful listener port change. Exact
Host/Origin checks and no CORS protect against ordinary cross-origin websites;
the editor does not use cookies or persistent browser credentials.

The release security boundary is the running editor: it binds only to loopback;
configuration reads and writes require an authenticated session; ordinary
remote sites and cross-origin browser content cannot access its API; and
another macOS user cannot obtain a bootstrap credential through Macrowhisper's
same-user Unix socket. Verify these properties before release. The editor does
not promise isolation from malicious software already running as the same
macOS user.

Loopback HTTP does not prove which process previously served an address. If
Macrowhisper is stopped, another local process can take its port. If the owner
visits that process's page at the editor origin, it could register a service
worker that later intercepts a fresh CLI-authenticated opening at the same
origin. The attack requires deliberate local endpoint impersonation and a
browser visit while Macrowhisper is stopped; the Unix-socket UID check alone
cannot remove a hostile browser registration. This browser-origin integrity
scenario is outside the first editor release's threat model and is a documented
limitation, not a release blocker. It follows from the
[Secure Contexts loopback rule](https://www.w3.org/TR/secure-contexts/#is-origin-trustworthy)
and [Service Workers registration and lifetime rules](https://www.w3.org/TR/service-workers/).
Do not describe loopback serving as a complete defense against hostile local
software. No attack was run against the user's browsers or active service.

Release verification still needs a fresh signed build and an explicitly
authorized connected runtime session for Safari and Chromium, normal and
alternate ports, the live port handoff, keyboard and VoiceOver operation,
light and dark themes, narrow windows, and 200% zoom. Isolated frontend and
Swift tests, signed builds, and fixture previews cannot establish those
platform behaviors. The script archive and Homebrew fixture layouts can be
checked offline; publishing a matching Homebrew archive and formula remains a
coordinated release step. No further browser-authentication architecture work
is a gate for this CLI-only access model.

## Product goal and decisions

Give people a comfortable way to configure Macrowhisper without learning JSON. The existing configuration file remains canonical, and manual editing remains supported. The editor presents actions, defaults, inheritance, and conditions as understandable controls over the same behavior.

The brief establishes these decisions:

- Serve a local editor from the existing daemon. Use a predictable loopback port with an available-port fallback and Unix-socket discovery. No editor-port setting in the configuration for the first milestone.
- Add `--editor` and `-e` to open it, and `--editor url` and `-eu` to print an authenticated opening URL without opening the browser.
- Save discrete choices immediately. Save text inputs and textareas when the user leaves the editing control, including numeric text inputs. No timer-based text autosave and no global Save button.
- Show Defaults first as a direct main-panel destination. Organize Inserts, URLs, Shortcuts, Shell, and AppleScript as contextual rail collections whose concrete actions open in the main panel. Keep one search field in the rail: search every group at the root, then only the open group while browsing it.
- Show inheritance explicitly and provide action pickers, plain-language condition controls, and placeholder insertion. Do not expose condition syntax in the normal path; preserve unusual expressions exactly and offer an exceptional recovery action when richer controls cannot represent them faithfully.
- Build with React, TypeScript, and Vite; ship static assets with Macrowhisper. Node is a development/build dependency only.
- Treat polished light and dark modes as a requirement of the first useful editor. Limit the number of supported screens before lowering their design quality.
- Support manual installation and Homebrew resource layouts before the feature is release-ready.

The first implementation should establish a polished Defaults screen and a complete Insert editing flow. Building all five action editors at once would make the foundational interactions harder to review.

## Initial repository findings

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

**⌘⇧S** toggles the sidebar at desktop and narrow widths without focusing the drawer close button or the header toggle. At desktop widths, if focus is in the sidebar, move it to the main editor heading; if focus is outside the sidebar, leave it where it is. At narrow widths, keep editor focus when opening the drawer; if focus enters the drawer, closing it with the shortcut restores the prior editor focus when available. Crossing into the narrow layout hides the sidebar without moving focus to its toggle; focus inside the disappearing sidebar moves to the editor heading. When a Defaults section opens, keep its description close to the section title and place the larger gap below the description, before its fields.

Use one quiet contextual left rail beside one editing pane. Its root shows Defaults and all five action groups. Place one consistent icon-only sidebar toggle before the breadcrumbs at every width. It has no persistent square border and shows an indication on hover or keyboard focus; its accessible name changes between **Hide sidebar** and **Show sidebar** with its state. On desktop, it collapses or reveals the rail; at narrow widths, it opens or closes the navigation drawer. Press **⌘K** to reveal the sidebar if needed and focus its search without changing scope: at the root, search covers every group; inside a group, it covers that group's actions. Focusing an empty search leaves the sidebar contents unchanged, including pinned actions. Root search matches groups and actions while keeping pins available. Typed **New Insert** and **New URL** results open their creation forms.

Use Up/Down and Return to navigate the visible root and group entries, including the creation controls when they are shown. Moving the pointer over a sidebar row clears the keyboard highlight; the current page marker stays quieter than the single keyboard highlight. Choosing a group focuses its action list; returning through **All sections** focuses that group's root entry so arrow navigation continues from there. Choosing an action keeps its row focused on desktop; at narrow widths, close the navigation drawer and focus the editor heading. Escape clears a nonempty query first; with an empty query, Escape leaves search on desktop or closes the drawer and restores focus to the sidebar toggle at narrow widths. Delete or Backspace on a focused Insert or URL row opens the existing deletion confirmation; typing in search or another field never triggers row deletion.

Plain **0** returns to the root **All sections** view without opening Defaults. **1–5** browse the Inserts, URLs, Shortcuts, Shell, and AppleScript lists, in that order. If the desktop rail is collapsed or the narrow drawer is closed, the shortcut reveals it and focuses the destination. These keys browse the rail without changing the main editor, and are ignored while typing in a field or using a dialog or menu outside the navigation drawer. Do not show number hint badges in the sidebar. List **⌘⇧S**, **⌘K**, and **0–5** in the **Editor details** popover at the bottom left of the sidebar. Keep the existing Up/Down and Return navigation available.

Opening a group changes the rail to that group's list, and a group-scoped search filters that existing list only once; keep the group heading and Back control visible while filtering. **New Insert** and **New URL** appear when their group search is empty; once the user types, a quiet divider replaces the creation control above the results. Keep the search query and results visible after an action is selected. Selecting a pinned action or search result from the root keeps the root rail open; selecting a result from a group keeps that group's list open. The group creation controls open a name-only form: seed a new Insert with `{{swResult}}` and a new URL with an empty URL payload, then create the action only after its name is submitted. An unmatched Inserts or URLs search offers **Create Insert “<query>”** or **Create URL “<query>”** when the name is unused across all groups. It opens the same form with the name prefilled. Shortcut, Shell, and AppleScript remain read-only and have no create CTA. Browsing a group does not replace the current main panel. Only choosing a concrete action navigates away from the open Defaults or action editor. Action overflow triggers display only an ellipsis, stay at the top right on narrow screens, and retain an accessible label.

Keep a compact page title and save state in a stable, responsive header. Let header controls share a row while they fit and wrap only when space runs out; keep save feedback beside the relevant control. A compact sidebar status opens secondary editor details for the selected configuration filename, bounded Copy/Reveal actions, Appearance, and keyboard shortcuts; the full path stays accessible without becoming permanent copy. Connection and save failures become prominent and offer copyable diagnostics containing schema and revision metadata without exposing those internals in the healthy panel.

The Defaults page begins with this exact introduction: “Set shared behavior here. The fallback in the header runs when no trigger matches. Actions can override some settings. Built-in marks Macrowhisper’s original value.” Group its fields by purpose: general behavior, insertion, clipboard, recordings, chains/scripts, and advanced settings; the General behavior section has no description, and its collapsed summary reflects only its own settings. Keep the **Fallback action** picker in the sticky header on every editor screen as the sole editable control for `defaults.activeAction`; do not repeat it in General behavior. Save its choices immediately without running or testing the selected action, and disable it while the configuration cannot be safely edited. Brief save feedback stays beside the picker, and the menu stays within the viewport on narrow screens. **No fallback** means no runtime fallback action; `null` and `""` do not mean inheritance or reset to a built-in value. Keep Defaults sectional, open one area at a time, and make each collapsed summary describe its effective behavior rather than expose an implementation-oriented field count. Start with the overview fully collapsed whenever the user enters Defaults; disclosure state is temporary presentation state and is not stored in the browser. Insert editing uses the same centered card/disclosure rhythm: one overview surface keeps the stored action name primary, shows **Auto-paste** or **Do nothing** as template detail when applicable, and keeps Rename visible beside an overflow menu whose trigger is an ellipsis with an accessible label, and whose actions are Pin/Unpin, Duplicate, and Delete. Pins are editor preferences outside `macrowhisper.json`, scoped to the selected configuration. Payload follows as the primary card, then the overrides, conditions, triggers, and chaining that are actually configured. Empty sections offer an explicit Add control instead of rendering every possible schema field. Configured Action settings rows and Add override options share alphabetical order based on the displayed labels, not the underlying field names. Conditions first show any saved rule, including an inert one, and Add condition offers only Payload plus eligible settings that the action explicitly configures; omit the control when no target is available. Search should reveal a matching field inside a collapsed group.

On narrow windows, turn the contextual rail into an overlay drawer. Opening a group reveals its action list without replacing the main panel; selecting an action closes the drawer onto that editor, whose Back action reopens the same root or group context. The drawer becomes modal when keyboard focus enters it; the sidebar shortcut can also reveal it passively while focus remains in the editor. No horizontal form scrolling. Verify at 1440, 1024, and 768px widths plus a narrow layout, with 200% zoom and long action names.

The initial frontend milestone must include actual interactive components with synthetic configuration fixtures in both themes. The fixtures must cover a populated Defaults screen, an inherited Insert, a custom override, a built-in template with retained conditions, an inert or unusual condition that needs review, an invalid field, a conflict, a healthy empty action list, and a disconnected editor. Empty action dictionaries are valid configuration states and must use creation prompts rather than disk-error treatment. The visual review is an iteration milestone, not a requirement for another permission prompt.

## Editing behavior

### Save and draft states

Each field tracks the server value, local draft, and the revision from which editing began. A dirty text field displays `Unsaved`; a submitted change displays `Saving…`; only a successful server response permits a brief `Saved` acknowledgement, which clears after roughly two seconds. Routine status and reset actions occupy stable utility slots that remain visually empty when idle, so their appearance does not resize the setting row. Validation and storage failures retain the draft and explain the problem inline. Save activity does not become part of a collapsed effective-behavior summary. Field-level Revert discards the draft without allowing the same focus transition to start a write; Retry remains explicit after transport failure. Action creation uses its own `Creating…` state; success returns to the action editor without leaving a persistent `Saved` header, while an error remains in the creation form with the name draft available to correct or retry.

Treat a textarea plus its placeholder toolbar as one editing boundary. Opening the placeholder menu or clicking an insertion pill must not cause a premature blur-save or lose the insertion position. Leaving that composite control validates and commits the resulting text. Respect IME composition and preserve text selections and undo behavior. Enter inserts a newline in textareas; ordinary single-line fields may commit on Enter.

Serialize outgoing mutations per browser tab. Consecutive rapid choices must not let an older response overwrite the newest local selection. A control must remain visibly pending until acknowledged. After an uncertain network result, fetch the current revision before retrying; do not blindly replay an action creation or rename.

Browsing an action group changes only the contextual rail and does not run the destination-navigation flush; ordinary text controls still commit when that interaction moves focus beyond their editing boundary. Selecting a concrete action or Defaults is internal navigation: it attempts to commit a valid text draft before leaving. Invalid/conflicted drafts remain available and navigation offers an explicit discard choice. Register the browser's unsaved-change warning only while drafts or unacknowledged writes exist; browser close warnings are best-effort, so do not depend on an unload request to save data. Do not persist payload drafts into browser local storage by default.

### Controls must preserve meaning

| Concept | Planned control and behavior |
| --- | --- |
| Inheritable boolean | `Use Defaults (On)` / `On` / `Off`. The Defaults choice writes inheritance, not the displayed effective value. An accessible description names the Defaults field. |
| Inheritable number | `Use Defaults (0.3 s)` or an explicit numeric value with its unit. Empty typing is a draft, not zero or an implicit reset. |
| Root default | Show the resolved shipped value with a subdued `Built-in` marker and field-specific `Use built-in` behavior. For ordinary numeric Defaults, blank commits `null`/the shipped value while explicit `0` remains distinct; preserve special nullable meanings such as history retention. Do not give root defaults an action-style parent inheritance control. |
| Insert payload | One plain-language mode control chooses Custom text, Auto-paste dictation, or Do nothing without exposing serialized sentinels. `action` is required and has no Defaults payload to inherit. Empty text and `.none` remain separate choices. Replacing non-empty Custom text retains the exact value in tab-scoped editing state and offers an explicit Restore action; this recovery follows navigation and rename but is not written to configuration or browser-local storage. |
| URL payload | Give the URL field the same eight-row height as Insert text and wrap long addresses without adding line breaks. Permit Return only inside the replacement portion of a complete, supported placeholder; show that LF inline as `\n` while saving the v3 newline token. Block Return in static text, and show existing or pasted line breaks in unsupported positions with an error before save; retain the exact text for deliberate repair. Preserve static template text during placeholder expansion and URL-encode only resolved placeholder values after transforms and regex replacements. `raw:` bypasses that encoding and can produce an invalid URL; `json:` keeps its documented meaning. App schemes remain valid URL templates. |
| URL opening | Offer `openWith` and `openBackground` only for URL actions. Keep both choices available when **Open a URL** is selected but the address is empty so they can be prepared in advance; they control how a URL payload opens and have no effect until one is configured. The Action settings subtitle is **Add opening choices or override Defaults for this action.** |
| Built-in templates | Show `.autoPaste` and `.none` as named modes with their actual effective settings. Template-owned controls and Conditions are unavailable while the mode is active. Preserve their stored sibling values and conditions; template behavior governs while active, and the stored values resume when custom text returns. `.autoPaste` remains deletable, with normal fallback and chain-reference cleanup. |
| `nextAction` | Search all five action groups. Include `Use Defaults` and explicit `Stop chain`; exclude the current action and disable choices that would create a loop. The compact state row names the effective action when this is the first step and notes that inherited chaining stops on later steps. Do not repeat an inline **Built-in** detail beside the Default next-action control. An explicit action that matches Defaults is marked `(current Default)` but remains explicit. Preserve invalid saved links for deliberate repair. Server validation remains authoritative. |
| `defaults.activeAction` | Search existing actions, with a clear `No fallback` option. Expose it only in the sticky header, label it as the fallback action rather than the next step, and do not duplicate it in General behavior. |
| `moveTo` | Default, Keep recording, Move to folder, Delete recording. Preserve `null`, empty text, a path, and `.delete` respectively. The connected editor uses the authenticated daemon's native directory picker; text entry remains available. |
| `icon` | Default, No icon, or Custom. Do not translate an empty icon to `.none`. |
| `triggerLogic` | Any type can match (default) / All types must match, with consequence-oriented copy. Omitted and explicit `or` values share the same visible default because this field is not inherited from Defaults. An invalid saved value always exposes its repair choice, even when fewer than two trigger types are configured. |
| Input conditions | Show every saved rule, including an inert one, and offer Add condition for Payload plus eligible settings that the action explicitly configures. Label the content target Payload for both Insert and URL actions. Order setting targets by displayed label and do not offer inherited-only settings. Removing a rule removes that inside/outside exception. An unmet setting rule resolves from Defaults; an unmet Payload rule skips the payload while other lifecycle behavior can continue. Normal controls serialize tokens without showing pipe syntax. Repeated, contradictory, malformed, or unsupported expressions remain exact and visibly flagged until the user deliberately replaces them through exceptional visual recovery; there is no permanent raw-condition editor. |
| Trigger expressions | Present configured trigger types as a full-width list. Voice uses one ordered list that can mix phrase and regular-expression rows. Each phrase keeps Beginning/End visible; regex rows show a quiet Regex badge and omit placement. Explicit Add phrase and Add regular expression actions create the desired row type. Phrase and non-voice row menus own exception state and removal; regex row menus expose removal only. Excluded saved values retain a visible Except badge without exposing marker syntax. Empty separators are tolerated on read and normalized only after a deliberate edit. Blank pending rows remain available in their original positions across ordinary focus changes and saves to later rows, but never persist after collapse or navigation. Regex behavior and exception-only matching use short, muted info notes beneath the affected group rather than warnings or more left-column description. Genuinely unrepresentable values remain byte-for-byte intact in a compact remove-or-documentation recovery state rather than a raw editor. |
| Placeholders | A compact, categorized `Insert placeholder` menu offers result, captured-context, workflow, recording-folder, and Date sources as full-width rows with a clear name-purpose hierarchy and no repeated raw syntax; common Date formats are direct choices. It opens with no selected row. Pointer hover follows the row directly without changing focus or selection, while keyboard navigation introduces a quiet state only after an arrow, Home, or End key; keyboard state temporarily takes precedence until the pointer moves again, so only one row appears active. A stable review row counts every complete occurrence without reacting to caret movement or opening automatically after insertion. Review participates in the same one-open-at-a-time disclosure set as Insertion behavior, Conditions, Triggers, and Chaining. Selecting one occurrence opens one inspector; selecting it again closes only the inspector. The inspector source selector mirrors the insertion menu's built-in and direct Date choices, then exposes the complete runtime transform catalog and ordered multiline regex replacements with capture-group guidance plus compact symbolic reordering and removal actions. In both Insert and URL replacement inspectors, Return or typing `\n` inserts a real line feed immediately and keeps the caret after it; typing `\\n` enters a literal backslash-n. The same v3 replacement escape syntax applies to Inserts and URLs. Custom text shows real lines in ordinary text but keeps complete placeholders canonical and inline; a Return typed inside a complete placeholder is normalized only on commit. JSON escaping remains a backend concern. Repeated occurrences remain independent. Custom metadata paths and XML tags display their exact identities as fixed sources rather than offering a replacement selector, while retaining the same transform and replacement controls. `raw:` and `json:` prefixes survive structured edits but remain manually controlled in the payload. Action-result and recording-folder indexes accept only blank or non-negative digits; invalid hand-written values remain exact and visibly flagged until repaired. Structurally unsupported syntax remains exact, raw, and read-only to the inspector. Do not expand placeholders against private live context in the editor. |

An effective-value explanation is a configuration explanation, not a simulation of execution. Conditions depend on runtime focus: an unmet setting rule uses Defaults, while an unmet Payload rule skips the payload and can leave later lifecycle behavior active. Built-in templates retain stored conditions but their protected behavior takes precedence, and clipboard stacking/attachments are controlled by the root action for the full chain. Reuse or extract the production resolution rules where necessary, with regression coverage shared across watcher and CLI expectations.

Existing input-condition strings can contain repeated or conflicting tokens; validation accepts these and the runtime uses the last occurrence. A structured control should prevent generating duplicates, but preserve an existing expression byte-for-byte and flag it for exceptional recovery until the user deliberately replaces it with supported visual rules. Do not silently simplify it when loading or expose a permanent raw editing mode. Resolve new-configuration watch paths through the backend's `AppConfiguration.defaultConfig()` behavior, not a hardcoded schema example or the lower-level defaults factory, which still contains the legacy folder path.

### Insert action lifecycle

Include creating, duplicating, renaming, and deleting Inserts before calling the first Insert editor complete. Creation uses a local draft with only the name to enter; seed its payload with `{{swResult}}` and create the whole action in one transaction after the name is submitted. A create error remains in that form with the name draft available to correct or retry, and successful creation returns to the editor without a persistent `Saved` header. Keep Rename visible on the action surface; its overflow menu contains Pin/Unpin, Duplicate, and Delete. Pinning is an editor preference outside `macrowhisper.json`, keyed to the selected configuration. Show **New Insert** when the Inserts group search is empty, then replace it with a divider while filtering. When an Inserts search has no matches and the name is unused across groups, offer **Create Insert “<query>”** to open the name-only form with the name prefilled; do not create an action until the user submits the form. Keep Shortcut, Shell, and AppleScript read-only and omit create controls from those groups. An explicit Create action is compatible with avoiding a global Save button.

Names are globally unique across all action types. Action rows keep the stored name primary and show Auto-paste or Do nothing only as template detail. Rename must update relevant `activeAction` and `nextAction` references atomically across the configuration. Deletion, including for `.autoPaste`, identifies inbound references in its confirmation, then clears them and removes the Insert in one transaction: action-level and Default `nextAction` links become explicit stops, and `defaults.activeAction` becomes no fallback action. The UI confirms the concrete deletion and its affected settings. Empty Inserts lists offer **Create Insert**; an unmatched Inserts search offers **Create Insert “<query>”** only when the name is unused, and opens the form with that name prefilled without automatically creating the action.

### URL action lifecycle

URL actions support create, duplicate, rename, and delete through the same
revision-checked editor transactions. Names remain unique across all five action
groups. Renaming updates inbound `activeAction` and `nextAction` references;
deleting an action identifies and clears its inbound links in the same
transaction. New URLs start in a name-only form with an empty custom URL
payload and are added only after the user provides a unique name and submits
it. A create error remains in the form, and successful creation returns to the
editor without a persistent `Saved` header. The contextual rail offers
**New URL** and an unmatched-search **Create URL “<query>”** path.

The URL editor reuses the structured trigger, condition, override, and chain
controls but exposes only fields supported for URL actions. `openWith` and
`openBackground` are URL-specific choices and remain available when **Open a
URL** is selected but its address is empty; they have no runtime effect until a
URL is configured. An empty Action settings section uses the neutral **No settings
added** copy and keeps its Add setting control available. Conditions can target
Payload and only eligible settings the action explicitly configures; setting
targets use alphabetical display-label order, and Insert-only controls remain
absent. The URL template is saved as entered, including static percent
escapes. Macrowhisper's placeholder expansion preserves that static text and
applies URL encoding only to resolved placeholder values after transforms and
regex replacements. `raw:` bypasses placeholder encoding and can yield an
invalid URL; `json:` retains its documented behavior. URL opening may parse or
normalize the completed address.

The URL field wraps long addresses without adding line breaks. Return inserts a real LF only when
the caret is inside the replacement portion of a complete, supported
placeholder; the URL field displays that LF inline as `\n`. Return in static
text is blocked, and pasted or existing line breaks in static text, incomplete
placeholders, or unsupported positions remain visible with an inline error and
block saving. The editor retains the original text for deliberate repair. The
replacement inspector is multiline, and typing `\n` there immediately inserts
a real LF while keeping the caret after it. Existing literal backslash-n in a
URL replacement remains unchanged until deliberately edited and displays as
`\\n` in both the URL field and replacement inspector.
The same v3 newline token is used when saving URL replacements; static URL text
stays literal. Selecting `.none` disables the payload,
`inputCondition`, `simEsc`, and `restoreClipboard` controls, retaining their
stored values until a custom payload is restored. URL opening choices have no
effect without a payload, while triggers, delays, `nextAction`, and `moveTo`
can still apply. Empty custom text remains different from `.none`.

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

`--editor` / `-e` requests a fresh opening URL, opens it with the normal macOS browser mechanism, and prints the clean address. `--editor url` / `-eu` prints only the fresh authenticated opening URL to stdout, with errors on stderr and a nonzero failure status. If opening the browser fails, explain that `--editor url` can supply a fresh link. Do not start a second daemon or change service installation automatically when these commands fail.

### Authentication and HTTP boundaries

Issue short-lived, single-use bootstrap tokens only to the same-user CLI. Validate the daemon socket's ownership/type on the client and peer UID on the server; review safe handling of pre-existing socket paths and restrict permissions while preserving same-user CLI behavior.

Keep the clean address separate from the credential-bearing opening URL. Prefer a fragment token, exchanged by the local bootstrap page in a same-origin POST and immediately removed with `history.replaceState`. Tokens and config payloads must not appear in request logs, referrers, analytics, or third-party asset requests. The page loads bundled resources only.

The implementation uses an origin-scoped bearer session in tab
`sessionStorage`, supplied explicitly on API requests, with an eight-hour
server-side idle expiry extended on authenticated requests and invalidation on
daemon restart or listener port change. The browser's initial expiry metadata
is not used to reject a still-active tab session after reload. A clean-URL reload in
the same tab normally remains connected; a new tab requires `-e`
or `--editor url` again. Cookies are intentionally not used for this local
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

Keep schema-provided types, descriptions, constraints, and examples separate from a thin UI metadata map that supplies labels, groups, control choices, and special semantics. Generate frontend types where practical; do not hand-maintain a second copy of every configuration field. Add coverage that every editable Defaults, Insert, and URL field has metadata or a deliberate read-only explanation. Use stable identifiers and backend path mapping for errors, rather than parsing English validation messages.

The connected editor uses bounded polling to detect revision changes, then fetches a fresh snapshot. The browser must resynchronize after sleeping, reconnecting, or missing a poll; revision notifications are not the configuration itself.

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

The root setup/basic usage, CLI help and [CLI reference](../cli-reference.md), relevant configuration/action topics, [codebase map](codebase-map.md), development/resource build instructions, release packaging instructions, documentation index, and dedicated [editor user page](../editor.md) now describe the connected Defaults/Insert/URL slice. Keep them aligned as the remaining action editors and release verification proceed.

## Implementation sequence and completion gates

| Milestone | Work and evidence needed to finish |
| --- | --- |
| Design the working controls | Complete for the fixture-backed React shell, Defaults, Insert, and URL screens, both themes, inheritance controls, placeholder insertion, blur saving, and error/conflict states. Continue the browser accessibility audit before release. |
| Establish safe transactions | Implemented the manager-owned revision/disk transaction and focused regression seams. Keep valid/invalid/stale edits, failed writes, symlinks, unknown fields, and interleaved CLI/watcher/editor updates covered. |
| Prove local access | Implemented loopback lifecycle, bounded resources, same-user bootstrap, auth/session handling, CLI opening commands, and a saved editor off switch. Signed runtime verification of bind addresses, port fallback, `-e`/`-eu` opening, disabling and re-enabling while running, tab recovery, and failure states remains a release gate. |
| Connect the useful slice | Complete for the connected Defaults/Insert/URL controls and action lifecycles, live synchronization, drafts, recovery, and actual canonical JSON changes. Shortcut, Shell, and AppleScript actions are browsable through the same contextual rail and concrete selections open read-only panels; their type-specific editors remain future work. The Vite preview remains fixture-backed. |
| Package and verify | Release and install scripts now build frontend assets first and package/validate the binary, schema, and editor tree. Build and verify a signed manual-test binary and exercise offline resource layouts and installer fixtures before publication. |
| Expand action coverage | Reuse the proven architecture for Shortcuts, Shell, and AppleScript. Shell and AppleScript need code-oriented multiline editors that show decoded program text exactly: real source lines remain real lines, while language escapes such as `\n`, quotes, regexes, and backslashes remain code. Insert's hybrid newline presentation must not be applied to script source. Keep JSON serialization behind the backend boundary, preserve static source exactly, and apply action-type escaping only to resolved placeholder values. Add round-trip coverage before optional advanced builders or execution previews. |

### Connected URL editor contract

- The connected URL editor reuses the revisioned save flow, action lifecycle,
  triggers, structured conditions, overrides, and chaining. It exposes only
  fields supported for URL actions, including the URL-specific `openWith` and
  `openBackground` choices. Conditions offer Payload and eligible settings that
  the action explicitly configures; Insert-only controls stay out of URL edits.
  Keep the Trigger editor and its parsing/serialization reusable for the later
  writable action groups without building a generic framework across all
  action settings.
- Label the payload choices **Open a URL** and **Do nothing**. Accept the complete
  address. `https://` is helpful web-address guidance, but do not require `://`
  or reject `mailto:`, `tel:`, or app-specific schemes based on scheme. Store
  the template text as entered. During placeholder expansion, preserve static
  template text and URL-encode only resolved values
  after transforms and regex replacements; the URL opening path may parse or
  normalize the result. `raw:` bypasses placeholder encoding and can produce an
  invalid URL; `json:` keeps its documented meaning.
- The URL field wraps long addresses and starts at eight rows. Permit Return only inside the
  replacement portion of a complete, supported placeholder, where it inserts
  a real LF shown inline as `\n`; block Return in static text. Existing or
  pasted line breaks in static text, incomplete placeholders, or unsupported
  positions remain visible with an error and block saving. The multiline
  replacement inspector accepts Return and the typed `\n` shortcut as a real
  LF, immediately placing the caret after the break. In both Insert and URL
  replacement inspectors, typing `\n` performs that input conversion and
  typing `\\n` enters a literal backslash-n. Existing URL literal backslash-n
  remains literal in the inspector until deliberately edited. The v3 replacement
  token `\n` is written as `\\n` in JSON, matching Inserts.
  Static URL text retains its literal meaning. In the URL field, a replacement
  newline displays as `\n` and a literal backslash-n displays as `\\n`.
- Line breaks in static URL text, incomplete placeholders, or placeholder
  positions the editor cannot represent safely stay visible with an inline
  error and block saving. Never silently strip or rewrite the existing value.
- Selecting `.none` disables editing of the payload, `inputCondition`, `simEsc`,
  and `restoreClipboard`, retaining those stored values for when a custom
  payload is restored. URL opening choices have no effect without a payload,
  while triggers, delays, chaining, and recording-folder behavior can still
  apply. Empty custom payload remains distinct from `.none`.
- Cover creation, duplication, rename, deletion, cross-group references,
  allowed overrides and conditions, trigger editing, templates, and exact
  round trips for static URL text, placeholders, percent signs, CR/LF recovery,
  `null`, empty strings, and explicit `false`. Production placeholder coverage
  checks that a static `already%20encoded` segment survives while dynamic
  `a b/c` becomes `a%20b%2Fc`.

For later Shell and AppleScript editors, include quotes, backslashes, real
newlines, `\\n` versus `\\\\n`, regex escapes, and templates containing JSON
in the source round-trip tests.

Frontend design work and backend transaction work can proceed independently with a shared contract and synthetic fixtures. Delegate bounded tasks with explicit file ownership; integrate and review before parallelizing further. Keep changes small enough to review as coherent commits. Periodically bring main-branch changes into the experimental branch; do not merge or publish the editor until its release gates pass.

### Required regression and manual scenarios

- Invalid types, missing payloads, invalid conditions/trigger logic, duplicate names, missing references, and cycles never replace a valid config. Failed writes never produce `Saved` or a runtime commit.
- Inheritance survives Default / explicit / Default changes. Test empty strings, explicit false, zero, root resets, built-in sentinel templates, root-only chain defaults, and clipboard root ownership.
- Immediate toggle changes, blur commits, IME entry, placeholder insertion, long payloads, contextual group browsing, concrete action navigation, Defaults navigation, deletion references, and failed requests retain predictable draft behavior.
- Two tabs and external JSON edits cannot silently apply stale browser mutations. Test external edits arriving before the watcher, during internal-write suppression, successful and failed config path switches, symlink target changes, invalid/empty files, startup callback ordering, and reconnect after daemon restart.
- Unauthenticated reads and writes, foreign/null Origins, incorrect Hosts, cross-origin preflights/forms, token replay/expiry, other-user socket access, path traversal, oversized requests, and missing assets fail safely. Verify sockets are listening only on the intended loopback address.
- Disabling editor hosting closes its listener after accepted saves drain, invalidates bootstrap and bearer credentials, and leaves transcription running. A stalled request makes disable fail without changing the saved preference. Re-enabling uses the saved port or an available fallback; failure leaves the editor disabled. Verify the opt-out persists across restart and configuration-path changes, and port preferences remain inert while disabled.
- Existing configuration runners for defaults, chains, input conditions, and trigger logic remain green. Add focused production-backed regression runners for the new transaction and server contracts; the Swift package has no test target.
- Conditions coverage includes configured-target eligibility, pending rows that do not save before a context is chosen, setting fallback versus Payload skipping, inert saved rules, built-in retention with protected behavior, hidden normal-path syntax, and exact exceptional recovery for repeated, contradictory, malformed, or unsupported expressions.
- Complete real-browser flows in Safari and a Chromium browser, both themes, keyboard-only navigation, screen-reader labels, 200% zoom, and narrow windows. Verify error contrast and disabled/inherited controls remain readable.
- Run daemon/watch-folder/CLI integration using the signed workflow in an explicitly isolated test setup. The existing `--config` option persists selection and communicates with the running daemon; a worktree alone does not isolate runtime state. Design the test harness before invoking service-affecting commands.

## Resolved implementation decisions and next scope

The engineering choices are now explicit: the default preferred port is `49172`
with an OS-selected loopback fallback; sessions are bearer tokens in tab-scoped
`sessionStorage`, valid for eight hours of inactivity and invalidated on daemon
restart or listener port change;
the browser uses bounded polling; and the compatible resource layout is
`bin/macrowhisper` plus `share/macrowhisper/macrowhisper-schema.json` and
`share/macrowhisper/editor/{index.html,assets/...}`. The remaining product scope
decision is intentional: type-specific editing for Shortcuts, Shell, and
AppleScript follows the connected Defaults/Insert/URL slice. Unsupported fields stay
visible/read-only rather than being silently rewritten. Unsupported condition
expressions retain their exact saved value and expose only an exceptional visual
recovery action, not a permanent raw editor.
