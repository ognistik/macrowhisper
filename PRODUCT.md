# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

## Users

The configuration editor is for people who use Superwhisper on macOS and want Macrowhisper to turn dictation into dependable, repeatable actions without having to learn or hand-edit its JSON configuration.

It must welcome people setting up their first useful workflow while preserving the control expected by existing Macrowhisper users who work with triggers, placeholders, inheritance, scripts, and action chains.

## Product Purpose

Give Macrowhisper a comfortable local configuration experience. The editor should help people understand what Macrowhisper will do, create and refine actions, and recover confidently from invalid or conflicting changes.

Success means a user can move from intent to a valid configuration with less syntax knowledge and less uncertainty, without reducing what the underlying configuration can express or making manual editing unsafe.

## Positioning

Macrowhisper is the automation layer after Superwhisper turns voice into text. Its configuration editor exposes that post-transcription system—context-aware action selection, formatting, insertion, URLs, Shortcuts, scripts, and multi-step chains—as understandable controls while keeping the same portable JSON configuration canonical.

The editor is local to the Macrowhisper daemon. It is not a hosted account, a separate automation engine, or a simplified replacement format.

## Operating Context

The editor runs in a browser but belongs to a macOS-only workflow. The local Macrowhisper command-line tool opens it from the existing daemon over loopback with bundled, offline-capable assets.

Users configure Defaults first, then actions grouped as Inserts, URLs, Shortcuts, Shell, and AppleScript. They may also edit the same `macrowhisper.json` file directly, sometimes while the editor is open. Configuration choices affect a background service that watches Superwhisper recordings and executes actions in the context of the frontmost app, selected text, browser URL, and clipboard state.

## Capabilities and Constraints

- The version 3 JSON configuration remains the canonical source of truth; manual editing remains supported. JSON serialization and Macrowhisper Insert escaping are separate layers, so the editor can show semantic values without making manual JSON behavior surprising. URL placeholder expansion preserves static template text and applies URL encoding only to resolved placeholder values; URL opening may still parse or normalize the completed address.
- The editor must preserve the runtime's existing configuration semantics, including action-level inheritance through `null`, intentional empty values, built-in values such as `.autoPaste` and `.none`, globally unique action names, trigger expressions, input conditions, and `nextAction` chains. Visual input conditions use configured-setting eligibility, fall back to Defaults for a setting, skip Payload when its rule does not match, and preserve inert or unusual saved rules until deliberate recovery.
- The editor must distinguish clean server values, local drafts, saving, accepted changes, validation failures, transport failures, stale revisions, external edits, invalid disk state, and disconnected state. It must never report a failed or fixture-only write as saved to the real configuration.
- Discrete choices save immediately. Text and numeric text controls save when their editing boundary is left. There is no global Save button and no timer-based text autosave.
- The connected writable slice covers Defaults, the full Insert lifecycle, and URL actions with their URL-specific opening choices. Shortcut, Shell, and AppleScript type-specific editors follow through the same model.
- The editor must not execute actions, expand placeholders against private live context, expose remote access, or provide arbitrary file-read or shell-evaluation APIs.
- Configuration reads and writes are private local operations. The editor obtains a one-time bootstrap through the same-user Unix socket, rejects cross-origin requests, keeps configuration content and active sessions out of logs and request URLs, and allows automation to continue if the editor fails.
- The React, TypeScript, and Vite frontend has a connected Defaults, Inserts, and URLs slice. Its separate development preview uses fixtures and cannot write the live configuration.
- `macrowhisper -e` opens a fresh authenticated editor link; `-eu` prints one for a chosen browser. Working sessions stay in the tab and a new tab needs a fresh link. The editor is enabled by default and can be disabled globally through a saved user-defaults preference; disabling stops its listener without stopping automation. The preferred loopback port is also stored in user defaults, with an available-port fallback and immediate listener rebind while the daemon runs. Conditions that cannot round-trip through structured controls use an exceptional recovery state: the exact saved expression remains visible and recoverable, but raw syntax is not a permanent editing mode.

## Brand Commitments

Preserve the names and capitalization **Macrowhisper** and **Superwhisper**. Describe Macrowhisper as an independent automation helper or layer for Superwhisper, never as an official Superwhisper product.

Product language should be direct, practical, approachable, and precise. Explain advanced behavior in plain language without hiding its consequences or inventing certainty.

No current editor styling, palette, typography, or component treatment is a durable commitment. The existing interface is a first iteration and may be redesigned.

## Evidence on Hand

- The connected editor and its separate fixture-backed development preview are in `editor/`, with interaction coverage in `editor/src/App.test.tsx`, `editor/src/store/apiStore.test.ts`, and `editor/src/store/fixtureStore.test.ts`.
- `docs/development/web-editor-plan.md` records the approved editor scope, behavior, architecture, security boundaries, implementation sequence, and verification gates.
- `docs/development/web-editor-prototype.md` records the preview and connected slice and what their checks do and do not prove.
- The root `README.md` and user documentation under `docs/` define Macrowhisper's shipped behavior and canonical terminology. `src/macrowhisper-schema.json` is the configuration schema projected into the frontend.
- Existing product assets include the Superwhisper setup screenshot under `docs/assets/` and Macrowhisper artwork under `alfred/workflow/assets/images/`.
- There are no confirmed user-research findings, usability metrics, testimonials, customer logos, or editor adoption data in the repository. Future design work must not fabricate them.

## Product Principles

1. Make powerful configuration understandable without making it less powerful.
2. Preserve meaning across the editor, JSON, daemon, watcher, and CLI; one setting must not acquire different semantics in different surfaces.
3. Make state and consequences legible—especially inheritance, drafts, validation, conflicts, disconnection, and what has actually been saved.
4. Keep the configuration local, private, recoverable, and manually editable.
5. Prefer a smaller complete workflow over broad but shallow coverage of every action type.

## Accessibility & Inclusion

The editor must support keyboard navigation, meaningful labels and descriptions, visible focus, non-color-only status communication, readable error and disabled states, reduced motion, narrow windows, and 200% browser zoom. Before release, verify the shipped interface in Safari and a Chromium browser, with VoiceOver and keyboard-only navigation, in light and dark appearances.

These are release requirements, not claims that the current prototype has already passed those audits.
