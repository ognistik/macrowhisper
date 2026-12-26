---
target: Defaults, Inserts, and contextual sidebar
total_score: 29
max_score: 40
na_heuristics: 
p0_count: 0
p1_count: 0
target_identity: "file:/Users/ognistik/Documents/GitHubRepos/macrowhisper/editor/src/App.tsx"
target_fingerprint: "sha256:e4cede5cb5ef5c4fab52bf2af54a7bdc5aac3d1ddd488a5e70798def665def36"
target_path: /Users/ognistik/Documents/GitHubRepos/macrowhisper/editor/src/App.tsx
timestamp: 2026-09-23T02-36-15Z
slug: editor-src-app-tsx
closed: true
---
Method: dual-agent (A: /root/design_review · B: /root/detector_review)

## Design Health Score

| # | Heuristic | Score | Key issue |
|---|---|---:|---|
| 1 | Visibility of system status | 3 | Preview and save states are explicit; connected edge cases still need runtime verification. |
| 2 | Match system / real world | 3 | Plain-language labels help, though Built-in and some insertion terms need interpretation. |
| 3 | User control and freedom | 3 | Revert, retry, section return, and draft recovery are present. |
| 4 | Consistency and standards | 3 | Defaults and Inserts now share card and disclosure patterns. |
| 5 | Error prevention | 3 | Constrained controls and guarded deletion help; pending-save rename remains a risk. |
| 6 | Recognition rather than recall | 3 | Closed summaries, source labels, search, and action context reduce memory demands. |
| 7 | Flexibility and efficiency | 3 | Contextual search, pins, and keyboard navigation support frequent editing. |
| 8 | Aesthetic and minimalist design | 3 | Calm neutral hierarchy; the five-part behavior summary is dense. |
| 9 | Error recovery | 3 | Validation, revert, retry, and conflict review are well represented. |
| 10 | Help and documentation | 2 | Field help and syntax guide are useful; there is no general help route in the editor. |
| **Total** | | **29/40** | **Good; ready to extend with targeted polish and verification.** |

## Design Specificity Verdict

The editor feels built for Macrowhisper through its action semantics, inherited values, trigger summaries, and local preview language. The quiet control-room visual system is consistent. Its layout is deliberately conventional, but the task language and one-rail browsing model make it more specific than a generic settings form.

The deterministic detector returned zero findings for `editor/src/App.tsx`. Source, tests, and browser inspection exposed product-specific issues that a generic scan cannot detect: Vite preview only selects fixture mode on port 5173, pins may cross configuration identities in an open tab, and rename may race a pending field save. No visual overlay was available because browser injection preflight was rejected; browser screenshots and accessibility state supplied the visual evidence.

## Overall Impression

The planned structural redesign is implemented. Defaults is calm, Inserts has a coherent primary path, and browsing a collection no longer displaces the editor. The next work should be bounded polish and correctness checks, rather than another structural redesign.

## What's Working

- Browsing Inserts or another group changes only the rail; a concrete action changes the main editor. The same model works in the narrow drawer.
- Payload modes, retained custom text, placeholder review, and the one-open-at-a-time disclosures give the Insert a clear reading order.
- Preview state explicitly says writes are temporary; inherited settings and effective behavior stay visible.

## Priority Issues

### [P2] Preview selection depends on Vite's default port

`App.tsx:1225` uses fixture mode only on port 5173. Vite may choose another port, as documented, and the preview then displays a disconnected daemon editor. Select fixture mode from an explicit development/build signal. Suggested command: `$impeccable harden`.

### [P2] Pins can cross configuration identities

`App.tsx:1300` loads pins once and `App.tsx:1342` later only filters them against the current snapshot. Switching configuration paths in an open tab can carry overlapping pins into a different config and write them there. Reload pins when the configuration identity changes. Suggested command: `$impeccable harden`.

### [P2] Rename can race a pending field save

`App.tsx:1811` starts rename before flushing drafts, and the direct rename route also bypasses that flush. `apiStore.ts:592` captures a revision before queuing the operation. A preceding blur save can make the rename stale. Flush pending edits before rename and cover the race in a regression test. Suggested command: `$impeccable harden`.

### [P2] The effective-behavior summary is dense

The Insert overview concatenates Triggers, Payload, Insertion settings, Conditions, and Chain in one dot-separated run. Keep the content but render distinct labeled segments that wrap clearly. Suggested command: `$impeccable polish`.

### [P3] Rail descriptions truncate early

At the reviewed desktop width, dailyNotes and quickReply previews end in ellipses. Preserve the action name and offer the full description through a tooltip or a second-line treatment when space permits. Suggested command: `$impeccable polish`.

## Persona Red Flags

- A first-time user can reach the primary Insert path, but six equal Defaults sections and terms such as Built-in or insertion boundary slow the first decision.
- A frequent user benefits from search and pins, but config switching can show the wrong saved pin set.
- A keyboard or screen-reader user has labeled controls and visible focus in source; Safari, VoiceOver, and 200% zoom still need hands-on verification.

## Minor Observations

The 23/40 September 20 score targeted Triggers alone, while the 26/40 September 18 baseline targeted the Inserts tab. Today's 29/40 covers Defaults, Inserts, and sidebar together, so it is directional rather than a controlled before/after measure. The automated suite passes 125 tests and the frontend builds, but those checks do not close the remaining browser and accessibility gates.

## Questions to Consider

- Could the five effective-behavior facts be scanned individually without making the overview taller than necessary?
- Should the common Defaults sections have a stronger visual tier than Scripts and triggers and Advanced?
