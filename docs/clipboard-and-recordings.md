# Clipboard and Recordings

[← Documentation index](README.md) · [Placeholders and context](placeholders-and-context.md) · [Runtime](runtime.md)

## Clipboard Behavior

First, apply the [recommended Superwhisper settings](getting-started.md#set-up-superwhisper): **Clipboard content → Replace with dictation**, **Clipboard history: On**, **Paste result text: Off**, and **Simulate keypresses: Off**. Clipboard history On is recommended for finding and reusing dictations in clipboard-history apps; Off is also supported. Let Macrowhisper handle insertion and restoration. The details below are mainly for debugging and advanced setups.

### Why Macrowhisper handles the clipboard carefully

Superwhisper and Macrowhisper may touch the clipboard near the same time. Macrowhisper's clipboard system exists to reduce race conditions and prevent stale clipboard values from leaking into later actions.

Superwhisper marks dictations as transient when its **Clipboard history** setting is Off, telling clipboard-history apps to skip them. Macrowhisper still counts transient clipboard activity for synchronization while excluding it from captured clipboard context. With history On, result reconciliation keeps recognized Superwhisper result writes out of context too. The history toggle is not a Macrowhisper detection requirement and does not control restoration of the original clipboard. It only controls Superwhisper's writes: Macrowhisper's paste-based inserts write ordinary text that clipboard-history apps may capture even with Superwhisper's history Off.

At recording startup, Superwhisper can write a temporary clipboard value while Macrowhisper is taking its bootstrap snapshot, then restore the exact stable clipboard state that existed just before that write. When the session began outside an input field, Macrowhisper can reconcile that first post-bootstrap restoration and exclude the temporary write and its restore from `{{clipboardContext}}` together. This is deliberately narrow: the stable content or payload must match exactly, the change counts must be adjacent, and the observations must fall within the startup timing window. A genuine first copy, a mismatched baseline, or a delayed/non-adjacent change remains eligible for context capture.

### The main timing values

- a short wait for Superwhisper clipboard sync before the first action in a chain: `0.1s`
- a recent-activity window to avoid unnecessary waiting: `0.5s`
- a startup replay guard that extends `5.0s` after the recording folder appears; when buffered history is available, the same-content check also examines up to `3.0s` before that point. Same-content replays in the guard are ignored while different content remains eligible. The guard stays active after audio starts and closes when action execution starts. A separate narrowly bounded adjacent-transient bootstrap rule applies only when the session began outside an input field and requires an exact stable-state match plus adjacent change counts
- the user-controlled pre-recording capture window from `clipboardBuffer`

Capture is bounded to 50 clipboard operations per session and 100 entries in the app-wide rolling history; older observations are dropped.

### The settings that matter most

- `restoreClipboard`
- `clipboardBuffer`
- `clipboardStacking`
- `clipboardAttachments`
- `clipboardAttachmentsPaste`
- `clipboardAttachmentsPasteDelay`
- `clipboardAttachmentMarkers`
- `clipboardContextMarkers`
- `clipboardIgnore`

How they work together:

- `clipboardBuffer = 0` turns off pre-recording clipboard capture
- `clipboardStacking = false` lets the most recent eligible clipboard operation control both text context and attachment handoff
- `clipboardStacking = true` returns all eligible text snippets and accumulates eligible attachment operations in order
- an action-level `clipboardStacking` value overrides the default for the full chain; `null` or omission inherits the default
- `clipboardAttachments = false` preserves the existing string-only `{{clipboardContext}}` projection
- `clipboardAttachments = true` enables supported attachment handoff for the full root action chain; `null` or omission inherits the default
- `clipboardAttachmentMarkers` and `clipboardContextMarkers` inherit their defaults when omitted or `null`. Any action type can override them for the full chain.
- `clipboardAttachmentsPaste = true` opts the final watcher insert into automatic pasting; it defaults to `false` and can be overridden on an insert
- `clipboardAttachmentsPasteDelay` controls the automatic-paste timing in seconds; it defaults to `0.3` and must be nonnegative
- `restoreClipboard = true` permits original-clipboard restoration at finalization; ordinary action chains restore on their final step even when no ESC is simulated, while auto-return uses the effective ESC path

Use `macrowhisper --reset-clipboard` when you copied the wrong content or no longer want previously captured clipboard context sent to the action. During a recording it resets that recording's shared clipboard-context session; outside a recording it resets the pre-recording buffer. Any new copy made afterward can be captured normally.

For CLI execution (`--exec-action` and `--run-auto`):

- Macrowhisper captures one clipboard snapshot at chain start
- it restores once at the end, not after every insert step
- it only restores if a step in that CLI chain actually wrote to the clipboard
- pure URL / shell / AppleScript / Shortcut chains do not perform a fake restore write

#### Clipboard markers

> **Inline marker placement is experimental. Turn off Silence removal in Superwhisper’s Advanced settings before recording.** Macrowhisper measures copy times from the start of the recording. If Superwhisper removes pauses before transcription, word timestamps can drift away from those copy times. The difference can change within a single dictation, so a fixed offset cannot reliably correct it.
>
> This only affects inline placement. You can leave silence removal on if you just need attachment handoff or numbered XML in `{{clipboardContext}}`.

During a voice-only dictation, copy a file or a piece of text as you mention it. Macrowhisper uses the observed copy time and Superwhisper's timed words to place a reference in `{{swResult}}` or `{{result}}`. Both marker options default to `false`. Set them in `defaults` or override them on the root action. An omitted or `null` override inherits the default.

In the configuration editor, open **Defaults → Clipboard → Inline markers**. For an Insert, URL, Shortcut, Shell, or AppleScript action, open **Action settings** and add a marker override. The action selected at the start of a chain controls both markers for the entire chain.

This insert action collects multiple copies and adds a blank line before the context only when text is available.

```json
{
  "action": "{{swResult::ensureSentence}}{{clipboardContext||(?s)^(.+)$||\\n\\n$1}}",
  "clipboardStacking": true,
  "clipboardAttachments": true,
  "clipboardAttachmentMarkers": true,
  "clipboardContextMarkers": true
}
```

For example, copy a screenshot, then an error message. The inserted text could look like this.

```text
Look at this panel [panel.png] and explain this error [clipboard-context-1].

<clipboard-context-1>
Missing configuration file
</clipboard-context-1>
```

Press Command-V to paste the file after the action succeeds, or enable [automatic attachment pasting](#automatic-attachment-pasting) on the final insert. The reference is ordinary text. The receiving app decides how to handle the paste.

- `clipboardAttachmentMarkers` requires `clipboardAttachments`. It uses filenames without paths. A raw image gets its generated PNG name. Multiple files copied together share a position. Duplicate names get ordinals such as `[1: panel.png]` and `[2: panel.png]`. A late conversion, clipboard write or action failure can leave a reference without a matching file.
- `clipboardContextMarkers` adds references only in templates that also use `{{clipboardContext}}`. The actual text stays where the placeholder appears. Keep the numbered tags intact when using custom replacements.
- **Formatting change for existing actions** — With stacking on, even a single text copy now uses `<clipboard-context-1>` tags, including when both markers are off. Remove redundant wrappers if desired. With stacking off, `clipboardContextMarkers: true` wraps only the latest eligible text in `<clipboard-context-1>` tags. This works even in a URL template containing only `{{clipboardContext}}`, with no dictation placeholder. No text means no tags. Attachment markers alone never enable text numbering.
- With stacking off, the latest eligible operation wins. Copying text after a file can therefore remove the file and its reference. Ignored or reset copies do not get references.
- Placement is approximate. Buffered copies come first and copies after speech come last. A copy during a removed voice trigger goes at the corresponding edge. Pauses, delayed clipboard writes and coarse transcription timings can affect placement. Macrowhisper aligns the text after trigger removal, placeholder transforms and replacements. If timing or word alignment is unreliable it omits markers, without appending a fallback list.
- If three or more consecutive words share a single zero-duration timestamp, Macrowhisper estimates their spacing from the surrounding word timings. Near the recording end, it can redistribute up to three preceding words across a nearby gap, or reach back four words if the fourth word lasts at least 1.5 seconds. When there is too little room, it keeps the original timing. This estimate uses no audio or extra setting.
- A word lasting at least 1.5 seconds followed by three or more unusually fast words can indicate a misplaced pause. Macrowhisper estimates the spacing of that short phrase and treats excess time as a pause. A genuine hesitation can still lead to an inaccurate placement.
- Normally, if timing places a marker just before the end of a sentence, Macrowhisper moves it past a period, question mark or exclamation point up to three words and 1.5 seconds ahead. For a comma, the limit is one word and 0.5 seconds. It stops at the first punctuation boundary and leaves markers already after punctuation in place. This uses transcript timing only.
- If a copy falls inside a gap or word lasting at least 1.5 seconds, Macrowhisper can look up to four words and 2.25 seconds ahead for a sentence ending. It requires at least two quickly spoken words after the gap or stretched word and a pause of at least half a second before the next word. A real hesitation can look like a timing error, so a marker may move to the end of a phrase you were still speaking. Copies stay in order.
- A nonempty `llmResult` disables both kinds of inline references even when the model returned identical text. CLI execution, including `--meta` and `--copy-action`, never creates timed markers. In all these cases, either `clipboardStacking` or `clipboardContextMarkers` enables numbered XML before placeholder replacements and URL encoding. Routing, recording metadata and the manual handoff rules remain unchanged.

#### Attachment handoff

Attachment handoff is separate from both the string `{{clipboardContext}}` value and the original-clipboard snapshot. `clipboardAttachments = true` enables supported file/image handoff even when the action does not contain `{{clipboardContext}}`. The placeholder remains string-only; an attachment-only clipboard operation therefore expands to an empty value when the placeholder is present.

The effective root action setting applies to the full chain. When attachments are enabled, any successfully executed action path is eligible; no context-placeholder consumer is required. With automatic pasting disabled, an eligible attachment handoff is the final clipboard outcome after successful completion, even when the final step has `restoreClipboard: false`. Failed, cancelled, or structurally invalid chains never hand attachments off. If stacking is disabled and a text copy follows an attachment copy, the later text operation wins, no older attachment is handed off, and normal clipboard-restoration behavior applies.

Clipboard stacking is operation-based: one stable pasteboard operation (`NSPasteboard.changeCount`) is one history operation, with its ordered representations kept together. With stacking disabled, only the latest eligible operation is selected. With stacking enabled, text operations contribute to the string context and attachment operations contribute to one ordered file handoff. Reset boundaries, `clipboardIgnore`, the pre-recording buffer, internal-write suppression, overlap handling, and chain execution-group ownership apply to both.

For reliable manual multi-attachment paste, final handoff publishes every attachment in one eager Finder-compatible filename array. AppKit synthesizes the public file-URL flavors from that array without depending on lazy NSURL pasteboard writers. Existing files remain borrowed URLs. Raw images stay in bounded memory during capture and are written only when a successful action reaches final handoff: PNG representations are validated and atomically materialized unchanged, while TIFF-only data is transcoded to PNG because many upload targets do not consistently accept TIFF files. If `clipboardBuffer` is active and at least one configured action can enable attachments, bounded raw image bytes may be retained during pre-recording monitoring, but no cache file is created unless a later successful action hands that image off. If the final clipboard commit cannot be completed safely, the attempted generation is discarded.

After publication, one background check asks AppKit to read the file URLs back and compares their count and order with the published list. It skips the check if the clipboard has changed, and never retries, opens the files, or rewrites the clipboard. A missing or mismatched URL list produces a privacy-safe warning. Publication and successful readback do not establish that the receiving app has permission to open the files or completed a paste. See [attachment troubleshooting](troubleshooting.md#clipboard-attachments-do-not-paste) for protected-folder and file-access limitations.

Some image copies, including an application icon copied from Finder's Get Info window, expose TIFF through the pasteboard as a whole even though the individual item advertises only an icon format. Macrowhisper captures that supported PNG/TIFF representation when it can be attributed to a single item, then uses the same image handoff and PNG conversion described above. File URLs retain priority over image previews, and a pasteboard-level fallback never replaces or duplicates an ordered list of multiple items.

If image data arrives after an initially empty or unavailable read of an accepted copy, monitoring can fill in that same operation without requiring another copy. This preserves its original capture time and app attribution, works during recording with `clipboardBuffer: 0`, and does not restore image data deliberately dropped by retention limits.

Generated images are stored in a private `~/Library/Caches/Macrowhisper/ClipboardAttachments` generation, stay available while the clipboard references an existing generated file (including across a service restart), and remain cached for 24 hours after clipboard ownership ends. A 1 GiB cleanup ceiling removes the oldest unreferenced generations first; active and valid current-clipboard generations remain protected even if that temporarily leaves the cache above the ceiling. Cleanup revalidates clipboard ownership before deletion and does not let a stale path to a missing file preserve debris indefinitely. A private ownership marker identifies managed generations; cleanup also reclaims expired empty UUID directories that can be left if generation creation is interrupted, while nonempty unmarked and non-UUID directories are left alone.

Each managed generation directory is one cleanup unit. Files that another tool creates inside that directory share its retention and are removed with it. A file moved or copied outside the generation is never a cache-cleanup target. Original-clipboard restoration remains representation-native and does not use this materialization path.

Faithful supported representations are ordered text, file URLs, PNG, and TIFF. Files remain URLs and are not read into memory. Images are bounded to 64 MiB each and 192 MiB in aggregate; the oldest pre-recording image data is evicted before active-session or original-snapshot data. An oversized attachment remains classified as an attachment, never falls back to incidental text, and produces a privacy-safe diagnostic without handing off that unavailable item. If a complete original snapshot cannot be retained within those bounds, Macrowhisper refuses a misleading partial/text-only restoration, leaves the current clipboard untouched, and records a diagnostic. Arbitrary private pasteboard types are out of scope.

Pure CLI execution and `--copy-action` do not perform attachment handoff. CLI original-clipboard restoration may still preserve the supported representations.

##### Automatic attachment pasting

Enable automatic pasting on an insert for an app you trust. **Buffered copies are included.** With the default five-second buffer, a file copied just before you start speaking could be pasted too. Set `defaults.clipboardBuffer` to `0` to limit capture to the recording.

```json
"sendWithFiles": {
  "action": "{{swResult}}",
  "clipboardAttachments": true,
  "clipboardAttachmentsPaste": true,
  "clipboardAttachmentsPasteDelay": 0.3,
  "simReturn": true
}
```

The root `clipboardAttachments` setting selects the files for the entire chain. The final insert's `clipboardAttachmentsPaste` and `clipboardAttachmentsPasteDelay` settings inherit from `defaults` when omitted or `null`. Automatic pasting runs only after a successful, nonempty watcher insert that is the final step. One-shot auto-return also supports it when it actually inserts text. Empty or `.none` inserts and chains ending in another action type use the ordinary handoff behavior. CLI execution never automatically pastes attachments. A failed or cancelled chain does not hand files off.

Macrowhisper inserts the text, then pastes each selected file in order, including files copied together. It waits `clipboardAttachmentsPasteDelay` before the first paste and each subsequent item, with a minimum of 0.05 seconds to give the receiving app time to read the clipboard. It also allows at least 0.05 seconds after the last paste before Return or a clipboard change, even if the relevant delays are zero. `simReturn` and one-shot auto-return press Return after the attachments. If Macrowhisper detects an interruption such as a focus change, or cannot materialize an attachment, it stops automatic pasting and suppresses Return. It can leave the remaining available files for manual paste when safe. It never replaces a newer clipboard copy or another execution group's clipboard state.

When restoration is enabled and permitted by the existing restoration rules, Macrowhisper restores the original clipboard after the sequence using `restoreClipboardDelay`. Otherwise the full attachment list remains available for manual paste. With automatic pasting disabled, the usual manual handoff remains in effect. Paste delivery is best effort. Macrowhisper cannot verify that the app accepted or uploaded a file.

### `clipboardIgnore` example

```json
"clipboardIgnore": "Arc|Bitwarden|com.apple.passwords"
```

This prevents noisy clipboard events from those apps from polluting `{{clipboardContext}}`.

Macrowhisper also respects clipboard items marked as concealed.

### Best practices

1. Keep Superwhisper's **Clipboard content** set to **Replace with dictation**. We recommend **Clipboard history: On** for visibility in clipboard-history apps; choose Off if you prefer those apps to skip Superwhisper's writes. Control restoration with Macrowhisper's `restoreClipboard` setting.
2. Start with `clipboardBuffer: 5` if you use `{{clipboardContext}}`.
3. Turn on `clipboardStacking` globally or only for the actions that actually need several clipboard items.
4. Use `clipboardIgnore` for password managers and other noisy apps.
5. If clipboard behavior feels racy, try a small `actionDelay` such as `0.05` to `0.2`.

### Async execution and clipboard

The short version:

- Macrowhisper is optimized to stay responsive
- shell, AppleScript, and Shortcut actions launch asynchronously by default
- if you need Macrowhisper to wait, set `scriptAsync: false`
- when restoration is effective, it happens according to `restoreClipboardDelay` on the final chain step

With the recommended setup, Superwhisper writes its result to the clipboard. To pass earlier clipboard content into scripts, use `{{clipboardContext}}` instead of reading the live clipboard during script execution.

---

## Recording File Handling

### `moveTo`

Supported values:

- a folder path: move the processed recording folder there, overriding the default
- `.delete`: delete the processed folder, overriding the default
- `""` at the action level: keep the folder in place, even when `defaults.moveTo` is nonempty
- `null` or omission at the action level: inherit from `defaults.moveTo`

### `history`

`defaults.history` controls retention cleanup:

- `null`: keep everything
- `0`: keep only the newest recording folder
- positive integer: keep the last N days

Cleanup is scheduled asynchronously after about 30 seconds, and requests are coalesced so it runs at most once per 24 hours in the running process; see [runtime recovery and cleanup](runtime.md#recovery-and-cleanup).

---
