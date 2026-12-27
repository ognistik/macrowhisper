# Placeholders and Context

[← Documentation index](README.md) · [Actions](actions.md) · [Clipboard and recordings](clipboard-and-recordings.md)

## Placeholders

Placeholders let you insert dynamic values into any action string.

This is one of the most powerful parts of Macrowhisper.

### Processing order

For each action payload, Macrowhisper processes values in this order:

1. Parse placeholder structure and decode its versioned argument escapes.
2. Extract requested XML tag content and remove those blocks from the selected Superwhisper result.
3. Resolve each placeholder value, then apply its transform and ordered regex replacements.
4. Apply escaping rules based on action type.

### Basic placeholders

- `{{swResult}}` - prefers `llmResult`, falls back to `result`
- `{{result}}`
- `{{llmResult}}`
- `{{folderName}}`
- `{{folderPath}}`
- `{{folderName:<index>}}`
- `{{folderPath:<index>}}`
- `{{actionResult}}`
- `{{actionResult:0}}`, `{{actionResult:1}}`, and so on

For most users, `{{swResult}}` is the main one to remember.

Folder indexes are zero-based. Index `0` points to the most recent eligible active
recording folder when one exists; subsequent indexes use eligible completed
folders in newest-first order. A folder with readable metadata whose `kind`,
after trimming surrounding whitespace, matches `meeting` without regard to case
is excluded from folder lookups, including when it is the active recording.
Other `kind` values, and a missing or unreadable `kind`, do not trigger this
meeting filter. A completed folder is eligible when its `meta.json` has a
non-empty `result`, or, when `languageModelName` is non-empty, a non-empty
`llmResult`.
Missing, invalid, or out-of-range indexes resolve to an empty value. CLI
commands that resolve the latest valid result can skip newer completed folders
still waiting for `llmResult` and use an older valid folder instead.

### Date placeholders

- `{{date:short}}`
- `{{date:long}}`
- `{{date:yyyy-MM-dd}}`

### Context placeholders

These come from Macrowhisper, not from Superwhisper:

- `{{selectedText}}`
- `{{clipboardContext}}`
- `{{appContext}}`
- `{{appVocabulary}}`
- `{{frontApp}}`
- `{{frontAppUrl}}`

These are especially useful in voice-only modes because they do not depend on an AI-processed result.

### XML placeholders

Supported formats:

- `{{xml:tagName}}`
- `{{json:xml:tagName}}`
- `{{raw:xml:tagName}}`

XML values support the same transform and regex suffixes as other placeholders. Macrowhisper applies them to the extracted tag content before escaping the result:

- `{{xml:tagName::trim}}`
- `{{xml:tagName::uppercase||\s+|| }}`
- `{{json:xml:tagName::ensureSentence}}`

Behavior:

- when `llmResult` is non-empty, Macrowhisper looks for `<tagName>...</tagName>` there; otherwise it looks in a non-empty `result`
- if the tag exists, Macrowhisper inserts the content
- if the tag is empty or missing, the placeholder becomes empty
- extracted XML blocks are removed from whichever source was used before `{{swResult}}`, `{{llmResult}}`, or `{{result}}` is finalized
- transforms and regex replacements operate on the extracted tag content before final action-specific, `json:`, or `raw:` escaping
- placeholder-looking text inside an extracted tag remains literal content; Macrowhisper does not expand it as another placeholder

### Metadata keys and paths

A metadata key or dot path can be used as a placeholder when each key component contains letters, numbers, or underscores.

Examples:

- `{{modeName}}`
- `{{languageModelName}}`
- `{{language}}`

Nested values are supported too:

- `{{promptContext.systemContext.language}}`
- `{{promptContext.modeContext.type}}`
- `{{segments.0.text}}`

About `{{segments}}`:

- when speaker data exists, consecutive words from the same speaker are merged into readable blocks
- time-like values such as `duration`, `languageModelProcessingTime`, and `processingTime` are shown in a human-readable format like `350ms`, `1.2s`, or `2m 5s`

If a placeholder key does not exist, it becomes an empty string.

Valid metadata keys and dot paths use the same `::transform` and
`||regex||replacement` pipeline as built-in placeholders.

### Placeholder transforms with `::`

You can transform a placeholder before it is used.

Basic format:

```text
{{placeholder::transformName}}
```

Transform names are case-insensitive.

Available transforms:

- `uppercase`
- `lowercase`
- `uppercaseFirst`
- `lowercaseFirst`
- `camelCase`
- `pascalCase`
- `snakeCase`
- `kebabCase`
- `altCase`
- `altCase:upperFirst`
- `randomCase`
- `trim`
- `titleCase`
- `titleCase:en`
- `titleCase:es`
- `titleCase:fr`
- `titleCase:all`
- `ensureSentence`

Examples:

- `{{swResult::uppercase}}`
- `{{json:swResult::lowercase}}`
- `{{raw:swResult::uppercaseFirst}}`
- `{{date:short::uppercase}}`
- `{{folderName:1::lowercase}}`
- `{{swResult::ensureSentence}}`
- `{{swResult::camelCase}}`
- `{{swResult::altCase:upperFirst}}`
- `{{swResult::trim}}`

When the built-in transforms are not enough, you can use a synchronous script action to create your own transform pipeline, then pass its output to a later step through `{{actionResult}}`.

### Smart insert behavior and transforms

- transforms do not automatically disable smart insert behavior
- `smartCasing`, `smartPunctuation`, and `smartSpacing` are still controlled by config
- `ensureSentence` is a good option when you want cleaner dictation before insert
- if your transform relies on a very specific first-letter case, you may want to disable `smartCasing`

If Accessibility is unavailable or the insertion context is low-confidence, the smart insert passes are skipped.

---

## When Context Is Captured

This section explains when Macrowhisper takes snapshots for context placeholders.

### `{{selectedText}}`

Captured when the recording session starts when Accessibility can read a selection; otherwise it is empty.

### `{{clipboardContext}}`

Session flow:

1. Macrowhisper captures recent clipboard history from the `clipboardBuffer` window before dictation starts.
2. During the session, clipboard changes are tracked.
3. `{{clipboardContext}}` is built from that session data.

Behavior details:

- if stacking is off, Macrowhisper selects the latest eligible clipboard operation as a unit; an attachment-only winner produces an empty string value
- if stacking is on, it returns eligible text values in order while retaining attachment operations in the same capture order for native handoff
- Superwhisper result text is filtered before either representation is selected; single-item mode then uses the latest remaining text operation unless attachment capture is enabled and the latest eligible operation is attachment-classified, in which case its string projection is empty
- empty clipboard entries are ignored
- apps matched by `clipboardIgnore` are ignored

The selected root action controls stacking for the full action chain. Its `clipboardStacking` value inherits from `defaults.clipboardStacking` when it is `null` or omitted. A chained action's override applies when that action is invoked directly as the root of its own chain.

If unwanted clipboard content is captured, run `macrowhisper --reset-clipboard` before the recording finishes and its action runs. Macrowhisper discards the clipboard context captured so far and starts collecting new copies from that point. This works with both single-item capture and clipboard stacking, and it does not clear or modify the macOS clipboard itself.

When no recording is active, the command resets the pre-recording clipboard buffer instead. This lets you clear unwanted buffered context before starting the next dictation.

With `clipboardStacking: true`, **even one text item** uses numbered XML tags, starting at 1. With stacking off, [`clipboardContextMarkers: true`](clipboard-and-recordings.md#clipboard-markers) wraps the latest text in numbered XML even for CLI actions, LLM output and recordings without usable timing. An empty result always expands to an empty string. For a URL, path or script argument that must stay plain, set both `clipboardStacking` and `clipboardContextMarkers` to `false` on the root action.

Two stacked items look like this:

```xml
<clipboard-context-1>
...
</clipboard-context-1>

<clipboard-context-2>
...
</clipboard-context-2>
```

### `{{appContext}}`

- anchored to the app that was frontmost when recording finished, before the first action step
- collected only if needed
- reused across the whole chain
- can include richer app, window, and text-field context
- includes `ACTIVE URL` only for supported browsers

### `{{appVocabulary}}`

- anchored to the same app snapshot used for `{{appContext}}`
- collected only if needed
- reused across the whole chain
- extracts a comma-separated list of likely terms, names, or identifiers from the app's accessibility text
- recognized browsers can contribute readable web-area content as well as window and focused-element text

### `{{frontApp}}` and `{{frontAppUrl}}`

- use the same anchored app snapshot used for triggers and chains
- stay stable across the whole chain even if focus changes while the chain is running
- `{{frontAppUrl}}` works only in supported browsers
- unsupported apps return an empty value quickly

For a supported browser, URL candidates come from Accessibility data and are normalized before use. A value without a scheme is treated as `https://...`; values without a usable host are discarded. Arc's command-bar fallback requires a path, query, or fragment, so a host-only command-bar value is ignored.

### CLI execution

For CLI commands such as `--exec-action`, `--run-auto`, `--get-action`, and `--copy-action`, context placeholders are captured at the moment you run the command.

For `--copy-action`, context placeholders use live invocation-time state instead of stored session snapshots. This includes `selectedText`, `clipboardContext`, `frontApp`, `frontAppUrl`, `appContext`, and `appVocabulary`. Action execution paths still use the normal frozen validated context for the running action chain.

Useful example:

With `--copy-action`, you can collect stacked clipboard context and then send that into Superwhisper if the selected Superwhisper mode uses clipboard capture.

---

## Regex Replacements

Regex replacements work inside placeholders and run after placeholder transforms.

Basic format:

```text
{{placeholder||find_regex||replace||find_regex2||replace2}}
```

With a transform:

```text
{{placeholder::titleCase||find_regex||replace}}
```

### Capture transforms inside replacements

You can also transform captures inside the replacement value:

```text
${N::transformName}
```

`N` is the capture index:

- `0` = full match
- `1+` = capture groups

### Examples

Remove filler words:

```text
{{swResult||(uh|um|like)||}}
```

Remove a trailing period:

```text
{{swResult||\.$||}}
```

Replace line breaks with HTML `<br>`:

```text
{{swResult||\n||<br>}}
```

Uppercase only an acronym capture:

```text
{{swResult||\b(api|sdk)\b||${1::uppercase}}}
```

Mix raw and transformed captures:

```text
{{swResult||(foo)\s+(bar)||${1} ${2::titleCase}}}
```

### Behavior details

- replacements run in order
- invalid regex patterns are logged and skipped
- unknown transforms are logged and ignored
- capture transforms are optional
- standard replacement syntax such as `${1}` and `$1` still works

### Escapes and replacement line breaks

Configuration version 3 uses one newline spelling in placeholder **replacement
text** for Inserts, URLs, Shortcuts, Shell, and AppleScript actions. The
Macrowhisper token `\n` means a line break; `\\n` means the literal characters
backslash and `n`. These tokens are written with one additional escape layer in
JSON:

| Meaning | Action/placeholder syntax | JSON source |
| --- | --- | --- |
| Line break | `\n` | `\\n` |
| Literal `\n` | `\\n` | `\\\\n` |
| Regex word boundary | `\b` | `\\b` |

For example, this JSON URL action places a line break between the two phrases
before URL encoding the placeholder value:

```json
"action": "mailto:team@example.com?subject={{swResult||^.*$||First line\\nSecond line}}"
```

The editor shows a replacement line break as a real Return in **Replace with**
and as `\n` in the URL field. Pressing Return or typing `\n` in the
replacement inspector inserts a line break. A literal backslash+n is shown as
`\\n`. On save, both Inserts and URLs use the v3 action syntax above. The
resolved URL placeholder value is then URL-encoded; static URL text is never
encoded or newline-decoded.

Insert actions apply the v3 newline rule to the entire action, including
ordinary payload text and placeholder arguments. The other action groups apply
it only inside complete placeholder replacement values. Static URLs, Shortcut
names, and Shell or AppleScript code retain their literal text, including any
`\n` they contain. Regex patterns retain their regex meaning; `\b`, for
example, stays a word boundary.

The URL field wraps long addresses without adding line breaks. A Return in
static URL text or an incomplete placeholder is blocked; existing actual line
breaks there cause a save error until repaired. A real line break inside a
complete replacement is accepted and written using the canonical `\n` token.

The version 2 to 3 migration preserves existing action results while rewriting
replacement newline spellings to the v3 form. With automatic migration off,
the same conversion runs in memory, leaving the version 2 file unchanged.
An already-version-3 file keeps its action text on load. Editing a replacement
writes the canonical spelling; saving an unrelated setting leaves other
actions alone.

### Prompt template for AI help

If you want ChatGPT, Claude, Gemini, or another AI to help you write a Macrowhisper placeholder regex, use this template:

```text
Output requirements (strict):
1) Return ONLY Macrowhisper placeholder snippets (no explanation text).
2) Prefer this full format when needed:
   {{swResult::transformName||pattern||replacement||pattern2||replacement2}}
3) If no placeholder-level transform is needed, use:
   {{swResult||pattern||replacement}}
4) Use regex syntax compatible with Apple NSRegularExpression.
5) Do NOT use JavaScript regex literals like /pattern/gi.
6) If case-insensitive matching is needed, use inline options in pattern (for example (?i), (?-i), (?m), (?s)).
7) Assume replacements are already global; do not add g flags.
8) Use Macrowhisper placeholder escapes directly (example: \b, \s, \n). When placing the result in JSON, escape each backslash once more.
9) Capture references in replacement can use $1 or ${1}.
10) If capture transforms are useful, use this syntax in replacement:
    ${N::transformName}

Available transformName values:
uppercase, lowercase, uppercaseFirst, lowercaseFirst, camelCase, pascalCase,
snakeCase, kebabCase, altCase, altCase:upperFirst, randomCase, trim,
titleCase, titleCase:en, titleCase:es, titleCase:fr, titleCase:all, ensureSentence

Goal:
[Describe what should be matched, removed, or replaced]

Input examples to handle:
[Paste 3-10 realistic phrases or transcriptions]
```

Replace `swResult` with another placeholder if needed, such as `clipboardContext`.

---

## Escaping Rules

Macrowhisper automatically escapes placeholder values differently depending on the action type.

### Default escaping by action type

- Insert: no escaping
- Shortcut: no escaping
- URL: percent-encode each resolved placeholder value after transforms and regex
  replacements; preserve the surrounding static URL template during expansion
- Shell: shell-safe escaping
- AppleScript: AppleScript-safe escaping

### Override prefixes

Use `raw:` to disable escaping:

```text
{{raw:swResult}}
```

Example use case: Superwhisper returns AppleScript that you want to run directly.
In a URL action, `raw:` also bypasses placeholder percent-encoding, so the
resolved value must already be suitable for its position in the URL or the
result can be invalid.

Use `json:` to force JSON string escaping:

```text
{{json:swResult}}
```

Example:

```json
"action": "{\"input\":\"{{json:swResult}}\"}"
```

This is especially useful in Shortcut actions when the receiving side expects valid JSON.

---
