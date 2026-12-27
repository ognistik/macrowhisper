import { createContext, useCallback, useContext, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import type { ChangeEvent, FocusEvent, KeyboardEvent as ReactKeyboardEvent, ReactNode } from 'react'
import {
  ArrowDownIcon,
  ArrowLeftIcon,
  ArrowUpIcon,
  CheckIcon,
  ChevronDownIcon,
  CodeIcon,
  CopyIcon,
  Cross2Icon,
  DotsHorizontalIcon,
  ExclamationTriangleIcon,
  FileTextIcon,
  GearIcon,
  GlobeIcon,
  InfoCircledIcon,
  LightningBoltIcon,
  MagnifyingGlassIcon,
  OpenInNewWindowIcon,
  Pencil1Icon,
  PlusIcon,
  ResetIcon,
  RocketIcon,
  ScissorsIcon,
  TrashIcon,
  UpdateIcon,
} from '@radix-ui/react-icons'
import { getAllActionNames } from './fixtures'
import { payloadFields, payloadModeFor, payloadDetail } from './payloadFields'
import { defaultsSchema } from './generated/schema'
import { ActionPicker } from './components/ActionPicker'
import type { ActionPickerOption } from './components/ActionPicker'
import { HistoryControls } from './components/HistoryControls'
import { useConfigHistory } from './useConfigHistory'
import type { HistoryDirection } from './store/undoHistory'
import { useRegexValidation } from './regexValidation'
import type { RegexCheck } from './regexValidation'
import {
  analyzeTriggerExpression,
  serializeTriggerTokens,
  triggerFields,
  triggerRegexPatternWarning,
} from './triggerExpression'
import type { TriggerField, TriggerToken, VoicePhrasePlacement } from './triggerExpression'
import { FixtureStore } from './store/fixtureStore'
import { createDefaultStore } from './store/defaultStore'
import type {
  ActionGroup,
  ConfigSnapshot,
  Edit,
  EditorStore,
  FolderPickerPurpose,
  ActionConfig,
  JsonValue,
  PinnedActionRef,
  Revision,
  Scalar,
  StoreScenario,
  ThemeChoice,
} from './model/types'
import { isEditorStoreError } from './model/types'

type Screen = 'defaults' | ActionGroup
type FieldValue = Scalar | undefined
type DraftStatus = 'dirty' | 'saving' | 'saved' | 'error'

const PreviewModeContext = createContext(false)

interface DraftEntry {
  path: string[]
  value: FieldValue
  baseValue: FieldValue
  baseRevision: Revision
  status: DraftStatus
  error?: string
  errorCode?: string
  request?: Edit[]
  version: number
  requestId?: number
  reviewed?: boolean
  savedAt?: number
}

interface GroupDefinition {
  id: ActionGroup
  label: string
  shortLabel: string
  icon: ReactNode
  description: string
}

type SelectOption = ActionPickerOption

const groups: GroupDefinition[] = [
  { id: 'inserts', label: 'Inserts', shortLabel: 'Insert', icon: <FileTextIcon />, description: 'Paste or type text into the focused app.' },
  { id: 'urls', label: 'URLs', shortLabel: 'URL', icon: <GlobeIcon />, description: 'Open links with the default or chosen app.' },
  { id: 'shortcuts', label: 'Shortcuts', shortLabel: 'Shortcut', icon: <LightningBoltIcon />, description: 'Run a macOS Shortcut by name.' },
  { id: 'scriptsShell', label: 'Shell', shortLabel: 'Shell', icon: <CodeIcon />, description: 'Run a command in Bash.' },
  { id: 'scriptsAS', label: 'AppleScript', shortLabel: 'AppleScript', icon: <RocketIcon />, description: 'Automate Mac apps with AppleScript.' },
]

// Action override membership. The editor sorts configured and available fields by visible label.
const sharedOverrideFields = ['actionDelay', 'clipboardAttachments', 'clipboardAttachmentMarkers', 'clipboardContextMarkers', 'restoreClipboardDelay', 'icon', 'moveTo', 'restoreClipboard', 'simEsc', 'clipboardStacking']
export const overrideFields = [...sharedOverrideFields, 'clipboardAttachmentsPaste', 'clipboardAttachmentsPasteDelay', 'simReturn', 'smartCasing', 'smartPunctuation', 'smartSpacing', 'simKeypress']
const scriptOverrideFields = [...sharedOverrideFields, 'scriptAsync', 'scriptWaitTimeout']
const overridesByGroup: Record<ActionGroup, string[]> = {
  inserts: overrideFields,
  urls: [...sharedOverrideFields, 'openBackground', 'openWith'],
  shortcuts: scriptOverrideFields,
  scriptsShell: scriptOverrideFields,
  scriptsAS: scriptOverrideFields,
}

const groupById = new Map(groups.map((group) => [group.id, group]))

/**
 * These are UI metadata keys, not a second schema. The generated schema owns
 * types/defaults/descriptions; this list only describes which fields receive
 * a structured control in this milestone. The two legacy aliases are kept
 * read-only by the backend and intentionally have no editor control.
 */
const booleanFields = new Set([
  'disableUpdateCheck',
  'muteNotifications',
  'simEsc',
  'openBackground',
  'simKeypress',
  'smartCasing',
  'smartPunctuation',
  'smartSpacing',
  'simReturn',
  'restoreClipboard',
  'scriptAsync',
  'clipboardStacking',
  'clipboardAttachments',
  'clipboardAttachmentsPaste',
  'clipboardAttachmentMarkers',
  'clipboardContextMarkers',
  'muteTriggers',
  'autoUpdateConfig',
  'redactedLogs',
])

type BooleanFieldLabels = { on: string; off: string }

const booleanFieldLabels: Record<string, BooleanFieldLabels> = {
  disableUpdateCheck: { on: 'Disable checks', off: 'Allow checks' },
  muteNotifications: { on: 'Mute notifications', off: 'Show notifications' },
  simEsc: { on: 'Simulate Escape', off: 'Skip Escape' },
  openBackground: { on: 'Open in background', off: 'Open in foreground' },
  simKeypress: { on: 'Type characters', off: 'Paste text' },
  smartCasing: { on: 'Adjust casing', off: 'Keep casing' },
  smartPunctuation: { on: 'Adjust punctuation', off: 'Keep punctuation' },
  smartSpacing: { on: 'Adjust spacing', off: 'Keep spacing' },
  simReturn: { on: 'Press Return', off: 'Do not press Return' },
  restoreClipboard: { on: 'Restore clipboard', off: 'Keep new clipboard' },
  scriptAsync: { on: 'Run asynchronously', off: 'Wait for script' },
  clipboardStacking: { on: 'Stack clipboard context', off: 'Use one clipboard value' },
  clipboardAttachmentMarkers: { on: 'Show filenames', off: 'Hide filenames' },
  clipboardContextMarkers: { on: 'Show text references', off: 'Hide text references' },
  clipboardAttachments: { on: 'Enable attachments', off: 'Disable attachments' },
  clipboardAttachmentsPaste: { on: 'Paste attachments', off: 'Leave for manual paste' },
  muteTriggers: { on: 'Mute trigger matching', off: 'Evaluate triggers' },
  autoUpdateConfig: { on: 'Migrate on startup', off: 'Migrate manually' },
  redactedLogs: { on: 'Redact sensitive values', off: 'Include values in logs' },
}

const numberUnits: Record<string, string> = {
  actionDelay: 'seconds',
  returnDelay: 'seconds',
  restoreClipboardDelay: 'seconds',
  clipboardAttachmentsPasteDelay: 'seconds',
  scheduledActionTimeout: 'seconds',
  scriptWaitTimeout: 'seconds',
  clipboardBuffer: 'seconds',
  history: 'days',
}

function numericValidationMessage(field: string) {
  return field === 'history' ? 'Enter a valid number of days.' : 'Enter a valid number.'
}

export const defaultFieldGroups: Array<{ key: string; label: string; description: string; fields: string[] }> = [
  {
    key: 'general',
    label: 'General behavior',
    description: '',
    fields: ['nextAction', 'disableUpdateCheck', 'muteNotifications'],
  },
  {
    key: 'insertion',
    label: 'Insertion',
    description: '',
    fields: ['simEsc', 'simKeypress', 'smartCasing', 'smartPunctuation', 'smartSpacing', 'actionDelay', 'simReturn', 'returnDelay'],
  },
  {
    key: 'clipboard',
    label: 'Clipboard',
    description: '',
    fields: ['restoreClipboard', 'restoreClipboardDelay', 'clipboardStacking', 'clipboardAttachments', 'clipboardAttachmentsPaste', 'clipboardAttachmentsPasteDelay', 'clipboardAttachmentMarkers', 'clipboardContextMarkers', 'clipboardBuffer', 'clipboardIgnore'],
  },
  {
    key: 'recordings',
    label: 'Recordings',
    description: 'Where recordings are stored, how long they remain available, and how long scheduled actions wait for a recording.',
    fields: ['watch', 'moveTo', 'history', 'scheduledActionTimeout'],
  },
  {
    key: 'scripts',
    label: 'Scripts and triggers',
    description: '',
    fields: ['scriptAsync', 'scriptWaitTimeout', 'bypassModes', 'muteTriggers'],
  },
  {
    key: 'advanced',
    label: 'Advanced',
    description: '',
    fields: ['icon', 'autoUpdateConfig', 'redactedLogs'],
  },
]

interface DefaultFieldLayoutGroup {
  key: string
  label: string
  description: string
  fields: string[]
}

const defaultFieldLayouts: Partial<Record<string, DefaultFieldLayoutGroup[]>> = {
  insertion: [
    { key: 'before', label: 'Action start', description: 'Control what happens before an action begins.', fields: ['simEsc', 'actionDelay'] },
    { key: 'text', label: 'Text handling', description: 'Choose how text is entered and cleaned up at the insertion boundary.', fields: ['simKeypress', 'smartCasing', 'smartPunctuation', 'smartSpacing'] },
    { key: 'after', label: 'After insertion', description: 'Optional behavior after the Insert finishes.', fields: ['simReturn', 'returnDelay'] },
  ],
  clipboard: [
    { key: 'capture', label: 'Capture and filter', description: 'Control which recent clipboard changes Macrowhisper can use as context.', fields: ['clipboardBuffer', 'clipboardIgnore'] },
    { key: 'context', label: 'Clipboard context', description: 'Choose how eligible text and attachments are collected for an action chain.', fields: ['clipboardStacking', 'clipboardAttachments'] },
    { key: 'paste', label: 'Attachment pasting', description: 'Optionally paste captured files in order after a successful final Insert, before Return. Buffered files are included.', fields: ['clipboardAttachmentsPaste', 'clipboardAttachmentsPasteDelay'] },
    { key: 'markers', label: 'Inline markers', description: 'Experimental inline references require timed voice dictation without language model output. For accurate timing, turn off Silence removal in Superwhisper’s Advanced settings before recording.', fields: ['clipboardAttachmentMarkers', 'clipboardContextMarkers'] },
    { key: 'restore', label: 'After the action chain', description: 'Choose whether and when the original clipboard returns.', fields: ['restoreClipboard', 'restoreClipboardDelay'] },
  ],
  scripts: [
    { key: 'execution', label: 'Script execution', description: 'Control whether script-like actions continue immediately or wait for completion.', fields: ['scriptAsync', 'scriptWaitTimeout'] },
    { key: 'matching', label: 'Processing and triggers', description: 'Choose which Superwhisper modes Macrowhisper processes and whether triggers are evaluated.', fields: ['bypassModes', 'muteTriggers'] },
  ],
}

const defaultFieldLabels: Record<string, { label: string; description: string }> = {
  watch: { label: 'Superwhisper folder', description: 'The folder configured in Superwhisper. Macrowhisper watches its recordings subfolder.' },
  disableUpdateCheck: { label: 'Automatic update checks', description: 'Allow Macrowhisper to check for new versions.' },
  muteNotifications: { label: 'System notifications', description: 'Show completion and error notifications.' },
  activeAction: { label: 'Fallback action', description: 'Action used when no trigger matches.' },
  nextAction: { label: 'Default next action', description: 'Only applies to the first step of a chain.' },
  icon: { label: 'Default icon', description: 'Icon shown alongside actions when they do not override it.' },
  moveTo: { label: 'Move recording', description: 'Where processed recording folders should go.' },
  simEsc: { label: 'Simulate Escape', description: 'Press Escape before executing an action.' },
  simKeypress: { label: 'Type instead of paste', description: 'Use keystrokes when the focused app blocks paste.' },
  smartCasing: { label: 'Smart casing', description: 'Adjust the first letter at a reliable insertion boundary.' },
  smartPunctuation: { label: 'Smart punctuation', description: 'Remove conflicting punctuation at insertion boundaries.' },
  smartSpacing: { label: 'Smart spacing', description: 'Normalize spaces around inserted text.' },
  actionDelay: { label: 'Action delay', description: 'Wait before the action starts.' },
  history: { label: 'History retention', description: 'Days to keep recording history. Empty means keep forever.' },
  simReturn: { label: 'Press Return after insert', description: 'Press Return after an Insert completes.' },
  returnDelay: { label: 'Return delay', description: 'Default wait before pressing Return, including one-shot CLI auto-return.' },
  restoreClipboard: { label: 'Restore clipboard', description: 'Restore the original clipboard after the action chain.' },
  restoreClipboardDelay: { label: 'Clipboard restore delay', description: 'Default wait before restoring the original clipboard for an action flow.' },
  scheduledActionTimeout: { label: 'Scheduled action timeout', description: 'How long a scheduled action waits for a session.' },
  scriptAsync: { label: 'Run scripts asynchronously', description: 'Continue immediately instead of waiting for a script.' },
  scriptWaitTimeout: { label: 'Script wait timeout', description: 'Default maximum wait when a script action runs synchronously.' },
  clipboardStacking: { label: 'Stack clipboard context', description: 'Keep eligible copies in order. Even one text item gets numbered XML tags.' },
  clipboardAttachmentMarkers: { label: 'Clipboard attachment markers', description: 'Experimental. Show filenames in voice-only dictations. Requires clipboard attachments. Turn off Silence removal in Superwhisper’s Advanced settings for accurate timing.' },
  clipboardContextMarkers: { label: 'Clipboard context markers', description: 'Wrap {{clipboardContext}} in numbered XML, including in CLI actions. Experimental inline references in timed voice-only dictations work best with Silence removal off in Superwhisper’s Advanced settings.' },
  clipboardAttachments: { label: 'Clipboard attachments', description: 'Allow supported files and images during handoff.' },
  clipboardAttachmentsPaste: { label: 'Paste clipboard attachments', description: 'Paste captured files in order after a successful final Insert, before Return. Requires clipboard attachments.' },
  clipboardAttachmentsPasteDelay: { label: 'Attachment paste delay', description: 'Wait before the first paste and between files. The effective minimum is 0.05 seconds.' },
  clipboardBuffer: { label: 'Clipboard buffer', description: 'Seconds of clipboard history captured before dictation.' },
  clipboardIgnore: { label: 'Ignore clipboard apps', description: 'App names or bundle IDs to ignore. Separate alternatives with |; regular expressions are supported. Leave empty to capture every app.' },
  bypassModes: { label: 'Bypass modes', description: 'Superwhisper modes to leave untouched. Separate exact names with |. Leave empty to process every mode.' },
  muteTriggers: { label: 'Mute all triggers', description: 'Skip trigger matching and use the fallback action.' },
  autoUpdateConfig: { label: 'Migrate config on startup', description: 'Upgrade older configuration versions and add missing clipboard marker settings automatically.' },
  redactedLogs: { label: 'Redact sensitive logs', description: 'Keep dictation, clipboard, and context values out of logs.' },
}

const actionFieldLabels: Record<string, { label: string; description: string }> = {
  icon: { label: 'Icon', description: 'Override the default action icon.' },
  moveTo: { label: 'Move recording', description: 'Override where this action moves its recording folder.' },
  simEsc: { label: 'Simulate Escape', description: 'Override the default Escape behavior for this action.' },
  openWith: { label: 'Open with', description: 'For web links, leave empty to use your default browser. Other links use their default app.' },
  openBackground: { label: 'Open in background', description: 'Open this URL without bringing its app to the front.' },
  simKeypress: { label: 'Type instead of paste', description: 'Use keystrokes for this Insert.' },
  smartCasing: { label: 'Smart casing', description: 'Adjust capitalization at insertion boundaries.' },
  smartPunctuation: { label: 'Smart punctuation', description: 'Remove conflicting punctuation at boundaries.' },
  smartSpacing: { label: 'Smart spacing', description: 'Normalize spaces around inserted text.' },
  actionDelay: { label: 'Action delay', description: 'Wait before this action starts.' },
  simReturn: { label: 'Press Return after insert', description: 'Press Return after this Insert completes.' },
  restoreClipboard: { label: 'Restore clipboard', description: 'Override clipboard restoration for this action chain.' },
  restoreClipboardDelay: { label: 'Clipboard restore delay', description: 'Override the delay before clipboard restoration.' },
  clipboardStacking: { label: 'Stack clipboard context', description: 'Override stacking for the chain rooted at this action.' },
  clipboardAttachmentMarkers: { label: 'Clipboard attachment markers', description: 'Experimental. Show filenames in voice-only dictations. Requires clipboard attachments. Turn off Silence removal in Superwhisper’s Advanced settings for accurate timing.' },
  clipboardContextMarkers: { label: 'Clipboard context markers', description: 'Wrap {{clipboardContext}} in numbered XML, including in CLI actions. Experimental inline references in timed voice-only dictations work best with Silence removal off in Superwhisper’s Advanced settings.' },
  clipboardAttachments: { label: 'Clipboard attachments', description: 'Override attachment capture for the chain rooted at this action.' },
  clipboardAttachmentsPaste: { label: 'Paste clipboard attachments', description: 'Paste captured files in order when this is the successful final Insert, before Return. Requires clipboard attachments on the root action.' },
  clipboardAttachmentsPasteDelay: { label: 'Attachment paste delay', description: 'Override the wait before the first paste and between files. The effective minimum is 0.05 seconds.' },
  scriptAsync: { label: 'Run asynchronously', description: 'Turn off to wait for completion and make output available to later steps through {{actionResult}}.' },
  scriptWaitTimeout: { label: 'Script wait timeout', description: 'Applies only when waiting for completion. Macrowhisper waits at least 0.1 seconds.' },
  nextAction: { label: 'Next action', description: 'Continue with another action after this step.' },
}

const conditionFieldsByGroup: Record<ActionGroup, string[]> = {
  inserts: ['restoreClipboard', 'restoreClipboardDelay', 'simEsc', 'simReturn', 'nextAction', 'moveTo', 'action', 'actionDelay'],
  urls: ['restoreClipboard', 'restoreClipboardDelay', 'simEsc', 'nextAction', 'moveTo', 'action', 'actionDelay'],
  shortcuts: ['restoreClipboard', 'restoreClipboardDelay', 'simEsc', 'nextAction', 'moveTo', 'action', 'actionDelay', 'scriptAsync', 'scriptWaitTimeout'],
  scriptsShell: ['restoreClipboard', 'restoreClipboardDelay', 'simEsc', 'nextAction', 'moveTo', 'action', 'actionDelay', 'scriptAsync', 'scriptWaitTimeout'],
  scriptsAS: ['restoreClipboard', 'restoreClipboardDelay', 'simEsc', 'nextAction', 'moveTo', 'action', 'actionDelay', 'scriptAsync', 'scriptWaitTimeout'],
}

interface PlaceholderSource {
  key: string
  label: string
  hint: string
}

const placeholderGroups: Array<{ label: string; items: PlaceholderSource[] }> = [
  {
    label: 'Results',
    items: [
      { key: 'swResult', label: 'Result', hint: 'Language-model result when available, otherwise raw dictation.' },
      { key: 'result', label: 'Raw dictation', hint: 'The unprocessed Superwhisper result.' },
      { key: 'llmResult', label: 'Language-model result', hint: 'Only when Superwhisper produced one.' },
    ],
  },
  {
    label: 'Captured context',
    items: [
      { key: 'selectedText', label: 'Selected text', hint: 'Text selected when recording started.' },
      { key: 'clipboardContext', label: 'Clipboard context', hint: 'Clipboard content captured for this session.' },
      { key: 'frontApp', label: 'Front app', hint: 'The app anchored to this action chain.' },
      { key: 'frontAppUrl', label: 'Front app URL', hint: 'The active URL when the front app is a supported browser.' },
      { key: 'appContext', label: 'App context', hint: 'Accessible context from the front app.' },
      { key: 'appVocabulary', label: 'App vocabulary', hint: 'Likely terms gathered from the front app.' },
    ],
  },
  {
    label: 'Workflow',
    items: [
      { key: 'actionResult', label: 'Action result', hint: 'Output from an earlier synchronous action.' },
      { key: 'folderName', label: 'Recording folder name', hint: 'Name of a completed recording folder.' },
      { key: 'folderPath', label: 'Recording folder path', hint: 'Path to a completed recording folder.' },
    ],
  },
]

const placeholders = placeholderGroups.flatMap((group) => group.items)

const placeholderTransforms = [
  { key: 'uppercase', label: 'UPPERCASE', group: 'Text case' },
  { key: 'lowercase', label: 'lowercase', group: 'Text case' },
  { key: 'uppercaseFirst', label: 'Uppercase first letter', group: 'Text case' },
  { key: 'lowercaseFirst', label: 'Lowercase first letter', group: 'Text case' },
  { key: 'trim', label: 'Trim whitespace', group: 'Text case' },
  { key: 'ensureSentence', label: 'Ensure sentence', group: 'Text case' },
  { key: 'camelCase', label: 'camelCase', group: 'Identifiers' },
  { key: 'pascalCase', label: 'PascalCase', group: 'Identifiers' },
  { key: 'snakeCase', label: 'snake_case', group: 'Identifiers' },
  { key: 'kebabCase', label: 'kebab-case', group: 'Identifiers' },
  { key: 'titleCase', label: 'Title case · automatic language', group: 'Titles' },
  { key: 'titleCase:en', label: 'Title case · English', group: 'Titles' },
  { key: 'titleCase:es', label: 'Title case · Spanish', group: 'Titles' },
  { key: 'titleCase:fr', label: 'Title case · French', group: 'Titles' },
  { key: 'titleCase:all', label: 'Title Case · every word', group: 'Titles' },
  { key: 'altCase', label: 'aLtErNaTiNg case', group: 'Specialized' },
  { key: 'altCase:upperFirst', label: 'AlTeRnAtInG case', group: 'Specialized' },
  { key: 'randomCase', label: 'Random case', group: 'Specialized' },
]

interface ReplacementStage {
  find: string
  replace: string
}

interface EditablePlaceholder {
  start: number
  end: number
  raw: string
  prefixType?: 'json' | 'raw'
  key: string
  xmlTag?: string
  format?: string
  transformName?: string
  regexReplacements: ReplacementStage[]
}

interface PlaceholderOccurrence {
  index: number
  start: number
  end: number
  raw: string
  label: string
  placeholder: EditablePlaceholder | null
}

const dateFormats = [
  { value: 'short', label: 'Short date', hint: 'Locale-aware compact date.' },
  { value: 'long', label: 'Long date', hint: 'Locale-aware written date.' },
  { value: 'yyyy-MM-dd', label: 'ISO date', hint: 'Year, month, and day.' },
  { value: 'yyyy-MM-dd HH:mm', label: 'Date and time', hint: 'Date plus 24-hour time.' },
]

const triggerLabels: Record<string, { label: string; description: string; placeholder: string }> = {
  triggerVoice: { label: 'Voice phrases', description: 'Match and remove words at the beginning or end of dictation.', placeholder: 'reply' },
  triggerApps: { label: 'Front apps', description: 'Match the foreground app name, bundle ID, or regular expression.', placeholder: 'Mail or com.apple.mail' },
  triggerModes: { label: 'Superwhisper modes', description: 'Match the current mode name or a regular expression.', placeholder: 'writing' },
  triggerUrls: { label: 'Browser URLs', description: 'Match the current browser domain or URL prefix.', placeholder: 'docs.example.com' },
}

function isEscapedAt(value: string, index: number): boolean {
  let slashes = 0
  for (let cursor = index - 1; cursor >= 0 && value[cursor] === '\\'; cursor -= 1) slashes += 1
  return slashes % 2 === 1
}

function splitAtFirstUnescapedDelimiter(value: string, delimiters: string[]): { head: string; tail: string } {
  const sorted = [...delimiters].sort((a, b) => b.length - a.length)
  for (let index = 0; index < value.length; index += 1) {
    if (isEscapedAt(value, index)) continue
    const delimiter = sorted.find((candidate) => value.startsWith(candidate, index))
    if (delimiter) return { head: value.slice(0, index), tail: value.slice(index) }
  }
  return { head: value, tail: '' }
}

/**
 * The v3 editor presents replacement helpers as text a person can edit:
 * Macrowhisper's canonical `\n` spelling is shown as an actual Return, while
 * a canonical `\\n` spelling remains visibly escaped as `\\n`. Keeping that
 * doubled spelling in the textarea means an unrelated edit cannot turn a
 * literal backslash+n into a Return on the next change event.
 */
function parseMacrowhisperReplacement(value: string): string {
  let parsed = ''
  let index = 0
  while (index < value.length) {
    if (value[index] !== '\\') {
      parsed += value[index]
      index += 1
      continue
    }

    const runStart = index
    while (index < value.length && value[index] === '\\') index += 1
    const slashCount = index - runStart
    if (index < value.length && value[index] === 'n') {
      if (slashCount % 2 === 1) {
        // Preserve any literal slash pairs in front of the newline while
        // presenting the odd token itself as an actual Return.
        parsed += '\\'.repeat(slashCount - 1)
        parsed += '\n'
      } else {
        // Even runs are already the stable, visibly escaped spelling for a
        // literal backslash+n in the helper field.
        parsed += '\\'.repeat(slashCount) + 'n'
      }
      index += 1
    } else {
      parsed += '\\'.repeat(slashCount)
    }
  }
  return parsed.replace(/\r\n?/g, '\n')
}

/** Serialize the replacement helper back to canonical Macrowhisper syntax. */
function serializeMacrowhisperReplacement(value: string): string {
  const normalized = value.replace(/\r\n?/g, '\n')
  let serialized = ''
  let index = 0
  while (index < normalized.length) {
    if (normalized[index] !== '\\') {
      serialized += normalized[index] === '\n' ? '\\n' : normalized[index]
      index += 1
      continue
    }

    const runStart = index
    while (index < normalized.length && normalized[index] === '\\') index += 1
    const slashCount = index - runStart
    if (index >= normalized.length) {
      serialized += '\\'.repeat(slashCount)
      continue
    }

    if (normalized[index] === '\n') {
      // Helper text doubles literal slashes before a Return; add the odd
      // newline marker when converting back to canonical wire syntax.
      serialized += '\\'.repeat(slashCount + 1) + 'n'
      index += 1
    } else if (normalized[index] === 'n') {
      // Even slash runs are already the canonical literal backslash+n form.
      // An odd run can only exist in programmatic state; normalize it to the
      // same visible escaped spelling rather than creating a newline token.
      serialized += '\\'.repeat(slashCount % 2 === 0 ? slashCount : slashCount + 1) + 'n'
      index += 1
    } else {
      serialized += '\\'.repeat(slashCount)
    }
  }
  return serialized
}

/** URL replacements use the same v3 helper spelling as Insert replacements. */
function parseUrlReplacement(value: string): string {
  return parseMacrowhisperReplacement(value)
}

function serializeUrlReplacement(value: string): string {
  return serializeMacrowhisperReplacement(value)
}

/**
 * Present an Insert action as editable text without expanding the syntax inside
 * complete placeholders. Ordinary text is semantic in this surface, so its
 * newline tokens become Returns. Placeholder arguments stay canonical and
 * inline so their delimiters and replacement stages remain legible.
 */
function presentMacrowhisperInsertPayload(value: string): string {
  let presented = ''
  let cursor = 0
  for (const segment of extractPlaceholderSegments(value)) {
    presented += parseMacrowhisperReplacement(value.slice(cursor, segment.start))
    presented += value.slice(segment.start, segment.end)
    cursor = segment.end
  }
  presented += parseMacrowhisperReplacement(value.slice(cursor))
  return presented
}

/**
 * Convert the Insert editor's hybrid presentation back to canonical v3 text.
 * Returns in ordinary text become `\n`. A Return typed inside a complete
 * placeholder is normalized only at this commit boundary, never under the
 * user's caret while they are composing the expression.
 */
function serializeMacrowhisperInsertPayload(value: string): string {
  let serialized = ''
  let cursor = 0
  for (const segment of extractPlaceholderSegments(value)) {
    serialized += serializeMacrowhisperReplacement(value.slice(cursor, segment.start))
    serialized += value.slice(segment.start, segment.end).replace(/\r\n?|\n/g, '\\n')
    cursor = segment.end
  }
  serialized += serializeMacrowhisperReplacement(value.slice(cursor))
  return serialized
}

function parsePlaceholderTail(value: string, allowFormat: boolean, requireTransformName = false, parseReplacement = parseMacrowhisperReplacement): { format?: string; transformName?: string; regexReplacements: ReplacementStage[] } | null {
  let remaining = value
  let format: string | undefined
  if (remaining.startsWith(':') && !remaining.startsWith('::')) {
    if (!allowFormat) return null
    remaining = remaining.slice(1)
    const split = splitAtFirstUnescapedDelimiter(remaining, ['::', '||'])
    const trimmed = split.head.trim()
    if (trimmed) format = trimmed
    remaining = split.tail
  }

  let transformName: string | undefined
  if (remaining.startsWith('::')) {
    remaining = remaining.slice(2)
    const split = splitAtFirstUnescapedDelimiter(remaining, ['||'])
    const trimmed = split.head.trim()
    if (trimmed) transformName = trimmed
    if (requireTransformName && !transformName) return null
    remaining = split.tail
  }

  const regexReplacements: ReplacementStage[] = []
  if (remaining.startsWith('||')) {
    const parts = splitByUnescapedDoublePipe(remaining.slice(2))
    if (parts.length % 2 !== 0) return null
    for (let index = 0; index < parts.length; index += 2) {
      regexReplacements.push({ find: parts[index], replace: parseReplacement(parts[index + 1]) })
    }
    remaining = ''
  }
  if (remaining !== '') return null
  return { format, transformName, regexReplacements }
}

function splitByUnescapedDoublePipe(value: string): string[] {
  const parts: string[] = []
  let start = 0
  for (let index = 0; index < value.length - 1; index += 1) {
    if (value[index] !== '|' || value[index + 1] !== '|' || isEscapedAt(value, index)) continue
    parts.push(value.slice(start, index))
    start = index + 2
    index += 1
  }
  parts.push(value.slice(start))
  return parts
}

function extractPlaceholderSegments(value: string): Array<{ start: number; end: number; content: string }> {
  const segments: Array<{ start: number; end: number; content: string }> = []
  let cursor = 0
  while (cursor < value.length) {
    let start = -1
    for (let index = cursor; index < value.length - 1; index += 1) {
      if (value[index] === '{' && value[index + 1] === '{' && !isEscapedAt(value, index)) {
        start = index
        break
      }
    }
    if (start < 0) break
    const contentStart = start + 2
    let closeStart = -1
    for (let index = contentStart; index < value.length - 1; index += 1) {
      if (value[index] !== '}' || value[index + 1] !== '}' || isEscapedAt(value, index)) continue
      let runEnd = index + 2
      while (runEnd < value.length && value[runEnd] === '}') runEnd += 1
      closeStart = runEnd - 2
      break
    }
    if (closeStart < 0) break
    const end = closeStart + 2
    segments.push({ start, end, content: value.slice(contentStart, closeStart) })
    cursor = end
  }
  return segments
}

function parseEditablePlaceholder(value: string, segment: { start: number; end: number; content: string }, urlReplacement = false): EditablePlaceholder | null {
  const parseReplacement = urlReplacement ? parseUrlReplacement : parseMacrowhisperReplacement
  let remaining = segment.content
  let prefixType: 'json' | 'raw' | undefined
  if (remaining.startsWith('json:')) {
    prefixType = 'json'
    remaining = remaining.slice(5)
  } else if (remaining.startsWith('raw:')) {
    prefixType = 'raw'
    remaining = remaining.slice(4)
  }

  // XML placeholders have a separate runtime grammar. The tag name is fixed
  // source data, while transforms and replacement stages use the same editor
  // controls as ordinary placeholders.
  if (/^(?:json|raw):xml:/i.test(remaining)) return null
  if (/^xml:/i.test(remaining)) {
    const xmlMatch = remaining.match(/^xml:([A-Za-z0-9_]+)(.*)$/)
    if (!xmlMatch) return null
    const tail = parsePlaceholderTail(xmlMatch[2], false, true, parseReplacement)
    if (!tail) return null
    return {
      start: segment.start,
      end: segment.end,
      raw: value.slice(segment.start, segment.end),
      prefixType,
      key: 'xml',
      xmlTag: xmlMatch[1],
      transformName: tail.transformName,
      regexReplacements: tail.regexReplacements,
    }
  }

  let keyEnd = 0
  while (keyEnd < remaining.length && /[A-Za-z0-9_.]/.test(remaining[keyEnd])) keyEnd += 1
  if (keyEnd === 0) return null
  const key = remaining.slice(0, keyEnd)
  remaining = remaining.slice(keyEnd)

  const tail = parsePlaceholderTail(remaining, true, false, parseReplacement)
  if (!tail) return null

  return {
    start: segment.start,
    end: segment.end,
    raw: value.slice(segment.start, segment.end),
    prefixType,
    key,
    format: tail.format,
    transformName: tail.transformName,
    regexReplacements: tail.regexReplacements,
  }
}

function placeholderLabel(placeholder: EditablePlaceholder | null): string {
  if (!placeholder) return 'Raw placeholder'
  if (placeholder.xmlTag !== undefined) return 'XML placeholder'
  if (placeholder.key === 'date') return 'Date'
  return placeholders.find((source) => source.key === placeholder.key)?.label ?? placeholder.key
}

function placeholderOccurrences(value: string, urlReplacement = false): PlaceholderOccurrence[] {
  return extractPlaceholderSegments(value).map((segment, index) => {
    const placeholder = parseEditablePlaceholder(value, segment, urlReplacement)
    const raw = value.slice(segment.start, segment.end)
    return {
      index,
      start: segment.start,
      end: segment.end,
      raw,
      label: placeholderLabel(placeholder),
      placeholder,
    }
  })
}

function pathKey(path: string[]): string {
  return path.join('\u001f')
}

function isFieldBlurActionTarget(target: EventTarget | null, key: string): boolean {
  return target instanceof HTMLElement && target.closest<HTMLButtonElement>('[data-field-blur-action]')?.dataset.fieldBlurAction === key
}

function readPath(snapshot: ConfigSnapshot, path: string[]): FieldValue {
  let current: unknown = snapshot
  for (const segment of path) {
    if (typeof current !== 'object' || current === null || !Object.prototype.hasOwnProperty.call(current, segment)) return undefined
    current = (current as Record<string, unknown>)[segment]
  }
  return current as FieldValue
}

function cloneValue<T>(value: T): T {
  return structuredClone(value)
}

function sourceForAction(action: ActionConfig, snapshot: ConfigSnapshot, group: ActionGroup = 'inserts'): 'custom' | 'inherited' | 'template' | 'invalid' {
  const nextAction = typeof action.nextAction === 'string' ? action.nextAction.trim() : ''
  if ((nextAction && !findAction(snapshot, nextAction)) || action.triggerLogic === 'xor') return 'invalid'
  if ((group === 'inserts' && action.action === '.autoPaste') || action.action === '.none') return 'template'
  const fields = overridesByGroup[group]
  if (fields.every((field) => action[field] === null || action[field] === undefined)) return 'inherited'
  return 'custom'
}

/** Keep serialized sentinel names in the data model, but give them a human
 * label anywhere an action is presented as something a person can choose. */
function actionDisplayName(name: string, action?: ActionConfig): string {
  void action
  return name
}

function actionDisplayDetail(_name: string, action: ActionConfig, group: ActionGroup = 'inserts'): string {
  const detail = payloadDetail(group, action.action, 'list')
  return detail || action.action.replace(/\s+/g, ' ') || payloadFields[group].emptySummary
}

function schemaDefault(key: string): Scalar {
  const entry = (defaultsSchema as Record<string, { default?: unknown }>)[key]
  return entry && Object.prototype.hasOwnProperty.call(entry, 'default') ? entry.default as Scalar : null
}

function effectiveDefault(snapshot: ConfigSnapshot, key: string): Scalar {
  const value = (snapshot.defaults as unknown as Record<string, FieldValue>)[key]
  return value === null || value === undefined ? schemaDefault(key) : value
}

function booleanText(field: string, value: boolean): string {
  const labels = booleanFieldLabels[field]
  return labels ? (value ? labels.on : labels.off) : value ? 'On' : 'Off'
}

function numberDefaultText(field: string): string {
  const value = schemaDefault(field)
  return value === null || value === undefined || value === '' ? 'None' : String(value)
}

function shouldRestoreBuiltIn(field: string, value: FieldValue): boolean {
  if (field === 'clipboardIgnore' || field === 'bypassModes') return typeof value === 'string' && value !== ''
  if (field === 'history') return value !== null && value !== undefined && value !== ''
  const fixedNumericDefaults = new Set(['actionDelay', 'returnDelay', 'restoreClipboardDelay', 'clipboardAttachmentsPasteDelay', 'scheduledActionTimeout', 'scriptWaitTimeout', 'clipboardBuffer'])
  if (!fixedNumericDefaults.has(field)) return false
  const defaultValue = schemaDefault(field)
  if (defaultValue === null || defaultValue === undefined) return false
  if (value === null || value === undefined || value === '') return false
  const currentValue = typeof value === 'string' ? Number(value) : value
  return Number.isNaN(currentValue) || !Object.is(currentValue, defaultValue)
}

function effectiveValue(snapshot: ConfigSnapshot, valueFor: (path: string[]) => FieldValue, field: string): Scalar {
  void snapshot
  const value = valueFor(['defaults', field])
  return value === null || value === undefined ? schemaDefault(field) : value
}

function effectiveActionLabel(snapshot: ConfigSnapshot, valueFor: (path: string[]) => FieldValue, field: 'activeAction' | 'nextAction'): string {
  const stored = valueFor(['defaults', field])
  const name = displayValue(field === 'activeAction' && (stored === null || stored === undefined) ? '' : effectiveValue(snapshot, valueFor, field))
  if (!name) return field === 'activeAction' ? 'No fallback' : 'Stop'
  for (const group of groups) {
    const action = snapshot[group.id][name]
    if (!action) continue
    if (field === 'activeAction') return actionDisplayName(name, action)
    if (group.id === 'inserts' && action.action === '.autoPaste') return 'Built-in auto-paste'
    if (action.action === '.none') return 'Built-in do-nothing template'
    return actionDisplayName(name, action)
  }
  return name
}

function defaultSectionSummary(sectionKey: string, snapshot: ConfigSnapshot, valueFor: (path: string[]) => FieldValue): string {
  const bool = (field: string) => Boolean(effectiveValue(snapshot, valueFor, field))
  const text = (field: string) => displayValue(effectiveValue(snapshot, valueFor, field))
  switch (sectionKey) {
    case 'general':
      return `Next: ${effectiveActionLabel(snapshot, valueFor, 'nextAction')} · ${bool('disableUpdateCheck') ? 'Checks off' : 'Checks on'} · ${bool('muteNotifications') ? 'Notifications off' : 'Notifications on'}`
    case 'insertion':
      return `${bool('simEsc') ? 'Escape on' : 'Escape off'} · ${bool('simKeypress') ? 'Type characters' : 'Paste text'} · Smart text ${bool('smartCasing') && bool('smartPunctuation') && bool('smartSpacing') ? 'on' : 'custom'}`
    case 'clipboard':
      return `${bool('restoreClipboard') ? 'Restore clipboard' : 'Keep new clipboard'} · ${bool('clipboardStacking') ? 'Stacking on' : 'Stacking off'} · ${bool('clipboardAttachments') ? 'Attachments on' : 'Attachments off'}`
    case 'recordings': {
      const watch = text('watch') || 'Built-in watch folder'
      const history = effectiveValue(snapshot, valueFor, 'history')
      return `Watch ${watch} · ${history === null || history === '' ? 'Keep forever' : `${history} days`}`
    }
    case 'scripts':
      return `${bool('scriptAsync') ? 'Scripts continue immediately' : 'Wait for scripts'} · ${bool('muteTriggers') ? 'Triggers muted' : 'Triggers evaluated'}`
    case 'advanced':
      return `${text('icon') || 'No icon'} · ${bool('autoUpdateConfig') ? 'Auto-migration on' : 'Manual migration'} · ${bool('redactedLogs') ? 'Logs redacted' : 'Logs include values'}`
    default:
      return ''
  }
}

function fieldErrorId(path: string[]): string {
  return `${pathKey(path)}-error`.replace(/[^a-zA-Z0-9_-]/g, '-')
}

function revisionsEqual(a: Revision, b: Revision): boolean {
  return a.generation === b.generation && a.version === b.version && a.fingerprint === b.fingerprint
}

const NULL_CHOICE = '__macrowhisper_null__'
const EMPTY_CHOICE = '__macrowhisper_empty__'
const CURRENT_DEFAULT_CHOICE = '__macrowhisper_current_default__'

function displayValue(value: FieldValue): string {
  if (value === undefined || value === null) return ''
  return String(value)
}

interface UrlPayloadChunk {
  rawStart: number
  rawEnd: number
  visible: string
}

interface UrlPayloadRange {
  start: number
  end: number
}

function urlRegexReplacementRanges(value: string, segment: { start: number; end: number; content: string }): UrlPayloadRange[] {
  const delimiters: number[] = []
  for (let index = segment.start + 2; index < segment.end - 3; index += 1) {
    if (value[index] === '|' && value[index + 1] === '|' && !isEscapedAt(value, index)) {
      delimiters.push(index)
      index += 1
    }
  }
  const ranges: UrlPayloadRange[] = []
  for (let index = 1; index < delimiters.length; index += 2) {
    ranges.push({ start: delimiters[index] + 2, end: delimiters[index + 1] ?? segment.end - 2 })
  }
  return ranges
}

/** Build the URL field's reversible display spelling without changing source bytes. */
function urlPayloadChunks(value: string): UrlPayloadChunk[] {
  const safeSegments = extractPlaceholderSegments(value)
    .map((segment) => ({ ...segment, supported: parseEditablePlaceholder(value, segment, true) !== null }))
    .filter((segment) => segment.supported)
  const replacementRanges = safeSegments.flatMap((segment) => urlRegexReplacementRanges(value, segment))
  const chunks: UrlPayloadChunk[] = []
  let cursor = 0
  let segmentIndex = 0
  let replacementIndex = 0

  while (cursor < value.length) {
    while (segmentIndex < safeSegments.length && cursor >= safeSegments[segmentIndex].end) segmentIndex += 1
    while (replacementIndex < replacementRanges.length && cursor >= replacementRanges[replacementIndex].end) replacementIndex += 1
    const segment = safeSegments[segmentIndex]
    const inSupportedPlaceholder = Boolean(segment && cursor >= segment.start && cursor < segment.end)
    const replacement = replacementRanges[replacementIndex]
    const inReplacement = Boolean(inSupportedPlaceholder && replacement && cursor >= replacement.start && cursor < replacement.end)

    if (value[cursor] === '\r' || value[cursor] === '\n') {
      const rawEnd = value[cursor] === '\r' && value[cursor + 1] === '\n' ? cursor + 2 : cursor + 1
      chunks.push({ rawStart: cursor, rawEnd, visible: inReplacement ? '\\n' : '\n' })
      cursor = rawEnd
      continue
    }

    if (inReplacement && value[cursor] === '\\') {
      let runEnd = cursor
      while (runEnd < value.length && value[runEnd] === '\\' && runEnd < replacement.end) runEnd += 1
      if (runEnd < replacement.end && value[runEnd] === 'n') {
        const slashCount = runEnd - cursor
        chunks.push({ rawStart: cursor, rawEnd: runEnd + 1, visible: `${'\\'.repeat(slashCount)}n` })
        cursor = runEnd + 1
        continue
      }
    }

    chunks.push({ rawStart: cursor, rawEnd: cursor + 1, visible: value[cursor] })
    cursor += 1
  }
  return chunks
}

function visibleUrlPayload(value: string): string {
  return urlPayloadChunks(value).map((chunk) => chunk.visible).join('')
}

function rawUrlOffsetForVisibleIndex(value: string, visibleIndex: number): number {
  let visibleOffset = 0
  for (const chunk of urlPayloadChunks(value)) {
    const nextVisibleOffset = visibleOffset + chunk.visible.length
    if (visibleIndex < nextVisibleOffset) return chunk.rawStart
    if (visibleIndex === nextVisibleOffset) return chunk.rawEnd
    visibleOffset = nextVisibleOffset
  }
  return value.length
}

function visibleUrlOffsetForRawIndex(value: string, rawIndex: number): number {
  let visibleOffset = 0
  for (const chunk of urlPayloadChunks(value)) {
    if (rawIndex <= chunk.rawStart) return visibleOffset
    if (rawIndex < chunk.rawEnd) return visibleOffset
    visibleOffset += chunk.visible.length
  }
  return visibleOffset
}

function editUrlPayload(original: string, nextVisible: string, visibleSelectionStart: number, visibleSelectionEnd: number): { value: string; selectionStart: number; selectionEnd: number } {
  const previousVisible = visibleUrlPayload(original)
  let prefix = 0
  while (prefix < previousVisible.length && prefix < nextVisible.length && previousVisible[prefix] === nextVisible[prefix]) prefix += 1
  let suffix = 0
  while (suffix < previousVisible.length - prefix && suffix < nextVisible.length - prefix
    && previousVisible[previousVisible.length - 1 - suffix] === nextVisible[nextVisible.length - 1 - suffix]) suffix += 1
  const oldSuffixStart = previousVisible.length - suffix
  const newSuffixStart = nextVisible.length - suffix
  const rawStart = rawUrlOffsetForVisibleIndex(original, prefix)
  const rawEnd = rawUrlOffsetForVisibleIndex(original, oldSuffixStart)
  const inserted = nextVisible.slice(prefix, newSuffixStart)
  const value = previousVisible === nextVisible
    ? original
    : `${original.slice(0, rawStart)}${inserted}${original.slice(rawEnd)}`
  const rawLengthChange = inserted.length - (rawEnd - rawStart)
  const rawOffsetForNextVisible = (offset: number) => {
    if (offset <= prefix) return rawUrlOffsetForVisibleIndex(original, offset)
    if (offset <= newSuffixStart) return rawStart + offset - prefix
    return rawUrlOffsetForVisibleIndex(original, oldSuffixStart + offset - newSuffixStart) + rawLengthChange
  }
  return {
    value,
    selectionStart: visibleUrlOffsetForRawIndex(value, rawOffsetForNextVisible(visibleSelectionStart)),
    selectionEnd: visibleUrlOffsetForRawIndex(value, rawOffsetForNextVisible(visibleSelectionEnd)),
  }
}

function urlPayloadLineBreakError(value: string): string {
  const allowedRanges = extractPlaceholderSegments(value)
    .filter((segment) => parseEditablePlaceholder(value, segment, true) !== null)
    .flatMap((segment) => urlRegexReplacementRanges(value, segment))
  for (let index = 0; index < value.length; index += 1) {
    if (value[index] !== '\r' && value[index] !== '\n') continue
    if (!allowedRanges.some((range) => index >= range.start && index < range.end)) {
      return 'URL templates must be one line except for a complete, supported regex replacement. Static URL text stays on one line; the existing text is preserved.'
    }
  }
  return ''
}

function isInsideUrlRegexReplacement(value: string, visibleIndex: number): boolean {
  const rawIndex = rawUrlOffsetForVisibleIndex(value, visibleIndex)
  return extractPlaceholderSegments(value).some((segment) => parseEditablePlaceholder(value, segment, true) !== null
    && urlRegexReplacementRanges(value, segment).some((range) => rawIndex >= range.start && rawIndex <= range.end))
}

function currentDefaultLabel(label: string, matches: boolean): string {
  return matches ? `${label} (current Default)` : label
}

function currentDefaultSecondsLabel(value: Scalar): string {
  const numeric = typeof value === 'number' ? value : Number(value)
  const amount = Number.isFinite(numeric) ? String(numeric) : 'No value'
  return `${amount} ${numeric === 1 ? 'second' : 'seconds'} (current Default)`
}

function statusText(status: DraftStatus | undefined, previewMode = false): string {
  if (status === 'dirty') return 'Unsaved'
  if (status === 'saving') return previewMode ? 'Updating preview…' : 'Saving…'
  if (status === 'saved') return previewMode ? 'Updated in preview' : 'Saved'
  if (status === 'error') return previewMode ? 'Preview not updated' : 'Not saved'
  return ''
}

function isActionGroup(value: Screen): value is ActionGroup {
  return value !== 'defaults'
}

function isLegacySnapshot(snapshot: ConfigSnapshot): boolean {
  return snapshot.isLegacy === true || Boolean(snapshot.readOnly?.some((field) => field.path.length === 0))
}

function actionOptions(snapshot: ConfigSnapshot, currentPath?: string[]): SelectOption[] {
  const options: SelectOption[] = []
  const names = getAllActionNames(snapshot)
    .filter((item) => !(currentPath && item.group === currentPath[0] && item.name === currentPath[1]))
    .sort((a, b) => a.name.localeCompare(b.name))
  for (const item of names) {
    const action = snapshot[item.group][item.name]
    const groupLabel = groupById.get(item.group)?.shortLabel ?? item.group
    const templateDetail = payloadDetail(item.group, action.action)
    options.push({
      value: item.name,
      label: item.name,
      detail: [groupLabel, templateDetail].filter(Boolean).join(' · '),
      previewDetail: templateDetail ? groupLabel : undefined,
      group: 'Actions',
      keywords: `${item.name} ${groupLabel} ${templateDetail}`,
    })
  }
  return options
}

function fallbackActionOptions(snapshot: ConfigSnapshot): ActionPickerOption[] {
  const options = actionOptions(snapshot)
  const builtInName = displayValue(schemaDefault('activeAction'))
  return [
    ...options.filter((option) => option.value === builtInName).map((option) => ({ ...option, group: 'Built-in value' })),
    { value: EMPTY_CHOICE, label: 'No fallback', detail: 'Do nothing when no trigger matches', previewDetail: '', group: 'Actions', keywords: 'none' },
    ...options.filter((option) => option.value !== builtInName),
  ]
}

function findAction(snapshot: ConfigSnapshot, name: string): { group: ActionGroup; action: ActionConfig } | undefined {
  for (const group of groups) {
    const action = snapshot[group.id][name]
    if (action) return { group: group.id, action }
  }
  return undefined
}

function nextActionCreatesCycle(snapshot: ConfigSnapshot, sourceName: string, targetName: string): boolean {
  const visited = new Set<string>()
  let current = targetName
  while (current) {
    if (current === sourceName || visited.has(current)) return true
    visited.add(current)
    const next = findAction(snapshot, current)?.action.nextAction
    current = typeof next === 'string' ? next.trim() : ''
  }
  return false
}

function inboundReferences(snapshot: ConfigSnapshot, name: string): string[] {
  const inbound: string[] = []
  if (typeof snapshot.defaults.activeAction === 'string' && snapshot.defaults.activeAction.trim() === name) inbound.push('Defaults › Fallback action')
  if (typeof snapshot.defaults.nextAction === 'string' && snapshot.defaults.nextAction.trim() === name) inbound.push('Defaults › Default next action')
  for (const group of groups) {
    for (const [actionName, action] of Object.entries(snapshot[group.id])) {
      if (typeof action.nextAction === 'string' && action.nextAction.trim() === name) inbound.push(`${group.label} › ${actionName} › Next action`)
    }
  }
  return inbound
}

function parseCondition(raw: string | null | undefined): Record<string, 'inside' | 'outside'> {
  const values: Record<string, 'inside' | 'outside'> = {}
  for (const token of (raw ?? '').split('|')) {
    if (!token) continue
    const outside = token.startsWith('!')
    const name = outside ? token.slice(1) : token
    if (!name) continue
    values[name] = outside ? 'outside' : 'inside'
  }
  return values
}

interface ConditionAnalysis {
  values: Record<string, 'inside' | 'outside'>
  repeated: string[]
  malformed: boolean
}

function analyzeCondition(raw: string | null | undefined): ConditionAnalysis {
  const values: Record<string, 'inside' | 'outside'> = {}
  const repeated: string[] = []
  let malformed = false
  const seen = new Set<string>()
  for (const token of (raw ?? '').split('|')) {
    if (!token) {
      if (raw) malformed = true
      continue
    }
    const outside = token.startsWith('!')
    const name = outside ? token.slice(1) : token
    if (!name || /\s/.test(name)) {
      malformed = true
      continue
    }
    if (seen.has(name)) repeated.push(name)
    seen.add(name)
    const mode = outside ? 'outside' : 'inside'
    if (values[name] && values[name] !== mode) malformed = true
    values[name] = mode
  }
  return { values, repeated, malformed }
}

function conditionForValues(values: Record<string, 'inside' | 'outside'>): string {
  return Object.entries(values)
    .filter(([, mode]) => mode !== undefined)
    .map(([name, mode]) => mode === 'outside' ? `!${name}` : name)
    .join('|')
}

function ThemeControl({ theme, onChange }: { theme: ThemeChoice; onChange: (theme: ThemeChoice) => void }) {
  const choices: ThemeChoice[] = ['system', 'light', 'dark']
  const move = (choice: ThemeChoice) => {
    onChange(choice)
    requestAnimationFrame(() => document.getElementById(`theme-${choice}`)?.focus())
  }
  return (
    <div className="theme-control" role="radiogroup" aria-label="Appearance">
      {choices.map((choice, index) => (
        <button
          type="button"
          key={choice}
          id={`theme-${choice}`}
          role="radio"
          className={theme === choice ? 'theme-option is-selected' : 'theme-option'}
          aria-checked={theme === choice}
          tabIndex={theme === choice ? 0 : -1}
          onClick={() => move(choice)}
          onKeyDown={(event) => {
            const direction = event.key === 'ArrowRight' || event.key === 'ArrowDown' ? 1 : event.key === 'ArrowLeft' || event.key === 'ArrowUp' ? -1 : event.key === 'Home' ? -index : event.key === 'End' ? choices.length - 1 - index : 0
            if (!direction && event.key !== 'Home' && event.key !== 'End') return
            event.preventDefault()
            move(choices[(index + direction + choices.length) % choices.length])
          }}
        >
          {choice[0].toUpperCase() + choice.slice(1)}
        </button>
      ))}
    </div>
  )
}

function EditorStatusControl({
  snapshot,
  pendingCount,
  hasSaveError,
  updateRequired,
  theme,
  onThemeChange,
  revealConfiguration,
}: {
  snapshot: ConfigSnapshot
  pendingCount: number
  hasSaveError: boolean
  updateRequired: boolean
  theme: ThemeChoice
  onThemeChange: (theme: ThemeChoice) => void
  revealConfiguration?: () => Promise<void>
}) {
  const previewMode = useContext(PreviewModeContext)
  const rootRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  const [open, setOpen] = useState(false)
  const [feedback, setFeedback] = useState('')
  const [feedbackError, setFeedbackError] = useState(false)
  const [feedbackContext, setFeedbackContext] = useState<'configuration' | 'diagnostics'>('configuration')
  const [revealing, setRevealing] = useState(false)

  const runtimeStatus = snapshot.runtime.status
  const status = updateRequired
    ? { label: 'Update required', tone: 'update-required' }
    : runtimeStatus === 'disconnected'
    ? { label: 'Disconnected', tone: 'disconnected' }
    : runtimeStatus === 'fallback'
      ? { label: 'Runtime fallback', tone: 'fallback' }
      : runtimeStatus === 'loading'
        ? { label: 'Connecting…', tone: 'loading' }
        : hasSaveError
          ? { label: previewMode ? 'Preview not updated' : 'Not saved', tone: 'disconnected' }
          : pendingCount > 0
            ? { label: previewMode ? 'Updating preview…' : pendingCount > 1 ? `Saving ${pendingCount}…` : 'Saving…', tone: 'saving' }
            : previewMode
              ? { label: 'Preview mode', tone: 'preview' }
              : { label: 'Connected', tone: 'connected' }
  const showStatusDetails = previewMode || updateRequired || runtimeStatus !== 'connected' || hasSaveError
  const showDiagnostics = runtimeStatus === 'disconnected' || runtimeStatus === 'fallback' || hasSaveError
  const statusMessage = updateRequired
    ? 'This v1/v2 configuration is running in compatibility mode. Update it to version 3 before editing.'
    : hasSaveError
    ? previewMode
      ? 'The latest change could not update the preview. Review the highlighted field and try again.'
      : 'The latest change could not be saved. Review the highlighted field and try again.'
    : previewMode && runtimeStatus === 'connected'
      ? 'Changes stay in this browser tab and reset when the preview reloads. macrowhisper.json is not changed.'
      : snapshot.runtime.message
  const configurationName = snapshot.path.split('/').filter(Boolean).pop() || 'Unavailable'

  useEffect(() => {
    if (!open) return
    const closeOnOutsidePointer = (event: PointerEvent) => {
      if (!rootRef.current?.contains(event.target as Node)) setOpen(false)
    }
    const closeOnEscape = (event: KeyboardEvent) => {
      if (event.key !== 'Escape') return
      event.preventDefault()
      setOpen(false)
      triggerRef.current?.focus()
    }
    document.addEventListener('pointerdown', closeOnOutsidePointer)
    document.addEventListener('keydown', closeOnEscape)
    return () => {
      document.removeEventListener('pointerdown', closeOnOutsidePointer)
      document.removeEventListener('keydown', closeOnEscape)
    }
  }, [open])

  const copyPath = async () => {
    setFeedback('')
    setFeedbackError(false)
    setFeedbackContext('configuration')
    try {
      if (!navigator.clipboard?.writeText) throw new Error('Clipboard access is unavailable.')
      await navigator.clipboard.writeText(snapshot.path)
      setFeedback('Configuration path copied.')
    } catch (error) {
      setFeedbackError(true)
      setFeedback(error instanceof Error ? error.message : 'The configuration path could not be copied.')
    }
  }

  const copyDiagnostics = async () => {
    setFeedback('')
    setFeedbackError(false)
    setFeedbackContext('diagnostics')
    const diagnostics = [
      'Macrowhisper editor diagnostics',
      `Status: ${status.label}`,
      `Message: ${statusMessage}`,
      `Configuration: ${snapshot.path || 'Unavailable'}`,
      `Schema: ${snapshot.schemaVersion > 0 ? snapshot.schemaVersion : 'Unavailable'}`,
      `Revision: ${snapshot.revision.version}`,
      `Generation: ${snapshot.revision.generation}`,
      `Fingerprint: ${snapshot.revision.fingerprint}`,
      `Disk: ${snapshot.disk.status}`,
    ].join('\n')
    try {
      if (!navigator.clipboard?.writeText) throw new Error('Clipboard access is unavailable.')
      await navigator.clipboard.writeText(diagnostics)
      setFeedback('Diagnostics copied.')
    } catch (error) {
      setFeedbackError(true)
      setFeedback(error instanceof Error ? error.message : 'Diagnostics could not be copied.')
    }
  }

  const reveal = async () => {
    if (!revealConfiguration || revealing) return
    setFeedback('')
    setFeedbackError(false)
    setFeedbackContext('configuration')
    setRevealing(true)
    try {
      await revealConfiguration()
      setFeedback('Configuration revealed in Finder.')
    } catch (error) {
      setFeedbackError(true)
      setFeedback(error instanceof Error ? error.message : 'The configuration could not be revealed in Finder.')
    } finally {
      setRevealing(false)
    }
  }

  return (
    <div ref={rootRef} className="editor-status-control">
      <button
        ref={triggerRef}
        type="button"
        className={`editor-status-trigger status-tone-${status.tone}`}
        aria-haspopup="dialog"
        aria-expanded={open}
        onClick={() => {
          setFeedback('')
          setFeedbackError(false)
          setFeedbackContext('configuration')
          setOpen((current) => !current)
        }}
      >
        <span className={`status-dot status-${status.tone}`} aria-hidden="true" />
        <span>{status.label}</span>
        <ChevronDownIcon aria-hidden="true" />
      </button>

      {open && (
        <div className="editor-details-popover" role="dialog" aria-label="Editor details">
          <div className="editor-details-heading">
            <strong>Editor</strong>
          </div>

          {showStatusDetails && (
            <div className="editor-details-status">
              <span className={`status-dot status-${status.tone}`} aria-hidden="true" />
              <div>
                <strong>{status.label}</strong>
                <span>{statusMessage}</span>
                {showDiagnostics && <button type="button" className="text-button editor-diagnostics-button" onClick={() => void copyDiagnostics()}>Copy diagnostics</button>}
                {feedback && feedbackContext === 'diagnostics' && <span className={feedbackError ? 'editor-details-feedback is-error' : 'editor-details-feedback'} role="status">{feedback}</span>}
              </div>
            </div>
          )}

          <div className="editor-details-section">
            <span className="editor-details-label">{previewMode ? 'Preview storage' : 'Configuration'}</span>
            <span className="editor-configuration-name" title={previewMode ? undefined : snapshot.path}>{previewMode ? 'In-memory sample data' : configurationName}</span>
            {previewMode ? (
              <span className="editor-details-feedback">Reloading resets these sample values. No configuration file is read or written.</span>
            ) : (
              <>
                <div className="editor-details-actions">
                  <button type="button" className="quiet-button compact" disabled={!revealConfiguration || revealing} title={revealConfiguration ? undefined : 'Available in the connected editor'} onClick={() => void reveal()}><FileTextIcon aria-hidden="true" /> {revealing ? 'Revealing…' : 'Reveal'}</button>
                  <button type="button" className="quiet-button compact" disabled={!snapshot.path} onClick={() => void copyPath()}><CopyIcon aria-hidden="true" /> Copy path</button>
                </div>
                {feedback && feedbackContext === 'configuration' && <span className={feedbackError ? 'editor-details-feedback is-error' : 'editor-details-feedback'} role="status">{feedback}</span>}
              </>
            )}
          </div>

          <div className="editor-details-section">
            <span className="editor-details-label">Appearance</span>
            <ThemeControl theme={theme} onChange={onThemeChange} />
          </div>

          <div className="editor-details-section">
            <span className="editor-details-label">Keyboard shortcuts</span>
            <dl className="editor-shortcut-list">
              <div><dt><kbd>⌘ Z</kbd></dt><dd>Undo saved change</dd></div>
              <div><dt><kbd>⌘ ⇧ Z</kbd></dt><dd>Redo saved change</dd></div>
              <div><dt><kbd>⌘ K</kbd></dt><dd>Search</dd></div>
              <div><dt><kbd>⌘ ⇧ S</kbd></dt><dd>Toggle sidebar</dd></div>
              <div><dt><kbd>0</kbd></dt><dd>All sections</dd></div>
              <div><dt><kbd>1</kbd></dt><dd>Inserts</dd></div>
              <div><dt><kbd>2</kbd></dt><dd>URLs</dd></div>
              <div><dt><kbd>3</kbd></dt><dd>Shortcuts</dd></div>
              <div><dt><kbd>4</kbd></dt><dd>Shell</dd></div>
              <div><dt><kbd>5</kbd></dt><dd>AppleScript</dd></div>
            </dl>
          </div>
        </div>
      )}
    </div>
  )
}

function FieldState({
  entry,
  onRevert,
  onRetry,
  onResync,
  errorId,
  showError = true,
}: {
  entry?: DraftEntry
  onRevert: () => void
  onRetry?: () => void
  onResync?: () => void
  errorId?: string
  showError?: boolean
}) {
  const previewMode = useContext(PreviewModeContext)
  if (!entry) return null
  const canResync = entry.status === 'error' && (entry.errorCode === 'conflict' || entry.errorCode === 'stale')
  return (
    <div className="field-state-wrap">
      <span className={`field-state field-state-${entry.status}`} aria-live="polite">
        {entry.status === 'saved' && <CheckIcon aria-hidden="true" />}
        {entry.status === 'error' && <ExclamationTriangleIcon aria-hidden="true" />}
        {statusText(entry.status, previewMode)}
      </span>
      {(entry.status === 'dirty' || entry.status === 'error') && (
        <button type="button" className="text-button" data-field-blur-action={pathKey(entry.path)} onPointerDown={(event) => event.preventDefault()} onClick={onRevert}>Revert</button>
      )}
      {entry.status === 'error' && entry.request && onRetry && (
        <button type="button" className="text-button" onClick={onRetry}>Retry</button>
      )}
      {canResync && onResync && (
        <button type="button" className="text-button" onClick={onResync}>Review current value</button>
      )}
      {entry.reviewed && entry.status === 'dirty' && <span className="field-comparison">Current: <code>{JSON.stringify(entry.baseValue) ?? '(not set)'}</code><button type="button" className="text-button" onClick={onRetry}>Reapply draft</button></span>}
      {showError && entry.error && <span id={errorId} className="field-error" role="alert">{entry.error}</span>}
    </div>
  )
}

function FallbackTopbarControl({ snapshot, value, entry, disabled, onChange, onRevert, onRetry, onResync }: {
  snapshot: ConfigSnapshot
  value: FieldValue
  entry?: DraftEntry
  disabled: boolean
  onChange: (value: FieldValue) => void
  onRevert: () => void
  onRetry: () => void
  onResync: () => void
}) {
  const previewMode = useContext(PreviewModeContext)
  const valueForPicker = value === null || value === undefined || value === '' ? EMPTY_CHOICE : displayValue(value)
  const errorId = 'topbar-fallback-error'
  const descriptionId = 'topbar-fallback-description'
  const transientStatus = entry?.status === 'saving' || entry?.status === 'saved' ? entry.status : null
  const transientText = transientStatus ? statusText(transientStatus, previewMode) : ''
  return <div className="topbar-fallback-control">
    <span className="topbar-fallback-label">Fallback</span>
    <div className="topbar-fallback-picker">
      <ActionPicker
        id="topbar-fallback-action"
        label="Current fallback action"
        value={valueForPicker}
        options={fallbackActionOptions(snapshot)}
        onChange={(choice) => onChange(choice === EMPTY_CHOICE ? '' : choice)}
        describedBy={`${descriptionId}${entry?.error ? ` ${errorId}` : ''}`}
        disabled={disabled}
      />
    </div>
    <span className={`topbar-fallback-status${transientStatus ? ` is-${transientStatus}` : ''}`} role={transientStatus ? 'status' : undefined} aria-label={transientText || undefined} title={transientText || undefined}>
      {transientStatus === 'saved' ? <CheckIcon aria-hidden="true" /> : transientStatus === 'saving' ? <UpdateIcon aria-hidden="true" /> : null}
      {transientStatus && <span className="sr-only">{transientStatus === 'saved' ? previewMode ? 'Updated' : 'Saved' : previewMode ? 'Updating' : 'Saving'}</span>}
    </span>
    <span id={descriptionId} className="sr-only">Used when no trigger matches.{disabled ? ' Editing is unavailable until the configuration is connected and valid.' : ''}</span>
    {entry && !transientStatus && <div className="topbar-fallback-feedback"><FieldState entry={entry} onRevert={onRevert} onRetry={onRetry} onResync={onResync} errorId={errorId} /></div>}
  </div>
}

function EmptyState({ group, onCreate }: { group: GroupDefinition; onCreate: () => void }) {
  const actionNoun = group.shortLabel
  return (
    <div className="empty-state">
      <div className="empty-state-mark"><PlusIcon aria-hidden="true" /></div>
      <h2 tabIndex={-1}>No {group.label} yet</h2>
      <p>{group.id !== 'inserts' && group.id !== 'urls' ? group.description : actionNoun === 'URL' ? 'Create a reusable URL action. Static text stays as entered, and placeholder values are encoded when the action runs.' : 'Create a reusable text action for the app you’re working in. You can add placeholders after the action exists.'}</p>
      <button type="button" className="primary-button" onClick={onCreate}><PlusIcon aria-hidden="true" /> Create {actionNoun}</button>
    </div>
  )
}

interface NavigationPrompt {
  screen: Screen
  name?: string
  label: string
  scenario?: StoreScenario
  preserveRail?: boolean
  focusTarget?: boolean
}

function historyFieldLabel([group, name, field]: string[]) {
  if (group === 'defaults') return `change to ${defaultFieldLabels[name]?.label ?? name}`
  const label = field === 'action' ? payloadFields[group as ActionGroup].label
    : field === 'inputCondition' ? 'Input conditions'
    : field === 'triggerLogic' ? 'Trigger logic'
    : actionFieldLabels[field]?.label ?? triggerLabels[field]?.label ?? field
  return `change to ${label} in “${name}”`
}

function App({ store: suppliedStore }: { store?: EditorStore } = {}) {
  const store = useMemo(() => suppliedStore ?? createDefaultStore(), [suppliedStore])
  const checkRegex = useMemo<RegexCheck | undefined>(() => store.validateRegex
    ? (pattern) => store.validateRegex!(pattern)
    : undefined, [store])
  const { history, track, move, busy: movingHistory, notice, dismiss, reset: resetHistory } = useConfigHistory(store)
  const fixtureStore = store instanceof FixtureStore ? store : null
  const chooseDirectory = store.chooseDirectory
    ? (purpose: FolderPickerPurpose) => store.chooseDirectory!(purpose)
    : undefined
  const revealConfiguration = store.revealConfiguration
    ? () => store.revealConfiguration!()
    : undefined
  const updateConfiguration = store.updateConfiguration
    ? () => store.updateConfiguration!()
    : undefined
  const [snapshot, setSnapshot] = useState<ConfigSnapshot>(() => store.getSnapshot())
  const [screen, setScreen] = useState<Screen>('defaults')
  const [railGroup, setRailGroup] = useState<ActionGroup | null>(null)
  const [selectedName, setSelectedName] = useState('dailyNotes')
  const [globalSearch, setGlobalSearch] = useState('')
  const [searchActiveIndex, setSearchActiveIndex] = useState(-1)
  const [pinState, setPinState] = useState<{ path: string; pins: PinnedActionRef[]; loaded: boolean; error: string }>({ path: '', pins: [], loaded: false, error: '' })
  const pinnedActions = pinState.path === snapshot.path ? pinState.pins : []
  const pinsLoaded = pinState.path === snapshot.path && pinState.loaded
  const pinError = pinState.path === snapshot.path ? pinState.error : ''
  const [theme, setTheme] = useState<ThemeChoice>(() => {
    try {
      const stored = localStorage.getItem('macrowhisper-editor-theme')
      return stored === 'light' || stored === 'dark' || stored === 'system' ? stored : 'system'
    } catch {
      return 'system'
    }
  })
  const [scenario, setScenario] = useState<StoreScenario>('populated')
  const [drafts, setDrafts] = useState<Record<string, DraftEntry>>({})
  const [createOpen, setCreateOpen] = useState(false)
  const [duplicateOpen, setDuplicateOpen] = useState(false)
  const [lifecycleGroup, setLifecycleGroup] = useState<ActionGroup>('inserts')
  const [createName, setCreateName] = useState('')
  const [lifecycleError, setLifecycleError] = useState('')
  const [lifecycleStatus, setLifecycleStatus] = useState<'idle' | 'saving' | 'saved'>('idle')
  const [migrationStatus, setMigrationStatus] = useState<'idle' | 'updating' | 'updated' | 'error'>('idle')
  const [migrationError, setMigrationError] = useState('')
  const [deleteOpen, setDeleteOpen] = useState(false)
  const [renameValue, setRenameValue] = useState('')
  const [payloadRecovery, setPayloadRecovery] = useState<Record<string, string>>({})
  const [navPrompt, setNavPrompt] = useState<NavigationPrompt | null>(null)
  const [mobileNavOpen, setMobileNavOpen] = useState(false)
  const [shortcutDrawerPassive, setShortcutDrawerPassive] = useState(false)
  const [sidebarFocusRequest, setSidebarFocusRequest] = useState(0)
  const wasMobileNavOpenRef = useRef(false)
  const shortcutOpenedDrawerRef = useRef(false)
  const shortcutClosedDrawerRef = useRef(false)
  const shortcutCloseFocusedDrawerRef = useRef(false)
  const shortcutReturnFocusRef = useRef<HTMLElement | null>(null)
  const [desktopSidebarCollapsed, setDesktopSidebarCollapsed] = useState(false)
  const [pointerNavigation, setPointerNavigation] = useState(false)
  const [isNarrow, setIsNarrow] = useState(() => typeof window !== 'undefined' && window.matchMedia?.('(max-width: 780px)').matches)

  useEffect(() => {
    if (lifecycleStatus !== 'saved') return
    const timer = window.setTimeout(() => setLifecycleStatus('idle'), 1800)
    return () => window.clearTimeout(timer)
  }, [lifecycleStatus])
  const [pendingCount, setPendingCount] = useState(0)
  const snapshotRef = useRef(snapshot)
  const draftsRef = useRef(drafts)
  const mutationQueueRef = useRef<Promise<boolean>>(Promise.resolve(true))
  const pendingMutationsRef = useRef(new Map<string, Promise<boolean>>())
  const savedTimersRef = useRef(new Map<string, ReturnType<typeof setTimeout>>())
  const mountedRef = useRef(true)
  const requestCounterRef = useRef(0)
  const epochRef = useRef(0)
  const lifecyclePromiseRef = useRef<Promise<boolean> | null>(null)
  const pinRequestRef = useRef(0)
  const sidebarToggleRef = useRef<HTMLButtonElement>(null)
  const sidebarRef = useRef<HTMLElement>(null)
  const globalSearchRef = useRef<HTMLInputElement>(null)
  const searchReturnFocusRef = useRef<HTMLElement | null>(null)
  const pendingNavigationFocusRef = useRef<
    | { kind: 'defaults-root' }
    | { kind: 'group-actions'; group: ActionGroup }
    | { kind: 'group-root'; group: ActionGroup }
    | { kind: 'action-row'; group: ActionGroup; name: string }
    | { kind: 'main-heading'; group?: ActionGroup }
    | null
  >(null)

  snapshotRef.current = snapshot
  draftsRef.current = drafts

  useEffect(() => {
    const lifecycleStore = store as EditorStore & { start?: () => Promise<ConfigSnapshot>; dispose?: () => void }
    void lifecycleStore.start?.()
    return () => lifecycleStore.dispose?.()
  }, [store])

  useEffect(() => {
    let active = true
    const configPath = snapshot.path
    const preferenceStore = store
    ++pinRequestRef.current
    setPinState({ path: configPath, pins: [], loaded: false, error: '' })
    if (!configPath) return () => { active = false }
    if (!preferenceStore.getPinnedActions) {
      setPinState({ path: configPath, pins: [], loaded: true, error: '' })
      return () => { active = false }
    }
    void preferenceStore.getPinnedActions(configPath).then((pins) => {
      if (!active || snapshotRef.current.path !== configPath) return
      setPinState({ path: configPath, pins, loaded: true, error: '' })
    }).catch((error) => {
      if (!active || snapshotRef.current.path !== configPath) return
      setPinState({ path: configPath, pins: [], loaded: false, error: error instanceof Error ? error.message : 'Pinned actions could not be loaded.' })
    })
    return () => { active = false }
  }, [store, snapshot.path, snapshot.runtime.status])

  const persistPinnedActions = useCallback((next: PinnedActionRef[]) => {
    const preferenceStore = store
    const configPath = snapshot.path
    if (!configPath || !pinsLoaded || pinState.path !== configPath || snapshotRef.current.path !== configPath) return
    const previous = pinnedActions
    const requestId = ++pinRequestRef.current
    setPinState({ path: configPath, pins: next, loaded: true, error: '' })
    if (!preferenceStore.setPinnedActions) return
    void preferenceStore.setPinnedActions(next, configPath).then((saved) => {
      if (pinRequestRef.current === requestId && snapshotRef.current.path === configPath) {
        setPinState({ path: configPath, pins: saved, loaded: true, error: '' })
      }
    }).catch((error) => {
      if (pinRequestRef.current !== requestId || snapshotRef.current.path !== configPath) return
      setPinState({ path: configPath, pins: previous, loaded: true, error: error instanceof Error ? error.message : 'Pinned actions could not be saved.' })
    })
  }, [pinnedActions, pinsLoaded, pinState.path, snapshot.path, store])

  const isPinned = useCallback((group: ActionGroup, name: string) => pinnedActions.some((pin) => pin.group === group && pin.name === name), [pinnedActions])
  const togglePinnedAction = useCallback((group: ActionGroup, name: string) => {
    persistPinnedActions(isPinned(group, name)
      ? pinnedActions.filter((pin) => !(pin.group === group && pin.name === name))
      : [...pinnedActions, { group, name }])
  }, [isPinned, persistPinnedActions, pinnedActions])

  useEffect(() => {
    if (!pinsLoaded || pinError || snapshot.disk.status !== 'valid' || snapshot.runtime.status !== 'connected') return
    const available = pinnedActions.filter((pin) => Boolean(snapshot[pin.group]?.[pin.name]))
    if (available.length !== pinnedActions.length) persistPinnedActions(available)
  }, [pinnedActions, pinsLoaded, pinError, persistPinnedActions, snapshot])

  useEffect(() => {
    const media = window.matchMedia?.('(max-width: 780px)')
    if (!media) return
    const update = () => {
      setIsNarrow(media.matches)
      if (!media.matches) {
        setMobileNavOpen(false)
        setShortcutDrawerPassive(false)
        shortcutOpenedDrawerRef.current = false
        shortcutClosedDrawerRef.current = false
        shortcutCloseFocusedDrawerRef.current = false
      }
    }
    update()
    media.addEventListener?.('change', update)
    return () => media.removeEventListener?.('change', update)
  }, [])

  const toggleSidebar = useCallback((fromShortcut = false) => {
    if (isNarrow) {
      if (fromShortcut) {
        if (mobileNavOpen) {
          shortcutClosedDrawerRef.current = true
          shortcutCloseFocusedDrawerRef.current = Boolean(sidebarRef.current?.contains(document.activeElement))
          setShortcutDrawerPassive(false)
        } else {
          const active = document.activeElement
          shortcutReturnFocusRef.current = active instanceof HTMLElement && !sidebarRef.current?.contains(active) ? active : null
          shortcutOpenedDrawerRef.current = true
          setShortcutDrawerPassive(true)
        }
      } else {
        setShortcutDrawerPassive(false)
      }
      setMobileNavOpen((open) => !open)
      return
    }
    if (fromShortcut && !desktopSidebarCollapsed && sidebarRef.current?.contains(document.activeElement)) {
      const heading = document.querySelector<HTMLElement>('main h1, main .empty-state h2')
      heading?.focus({ preventScroll: true })
    }
    setDesktopSidebarCollapsed((collapsed) => !collapsed)
  }, [desktopSidebarCollapsed, isNarrow, mobileNavOpen])

  useEffect(() => {
    const handleSidebarShortcut = (event: KeyboardEvent) => {
      if (!(event.metaKey || event.ctrlKey) || !event.shiftKey || event.altKey || event.key.toLocaleLowerCase() !== 's') return
      event.preventDefault()
      if (!event.repeat) toggleSidebar(true)
    }
    document.addEventListener('keydown', handleSidebarShortcut)
    return () => document.removeEventListener('keydown', handleSidebarShortcut)
  }, [toggleSidebar])

  useEffect(() => {
    const focusGlobalSearch = (event: KeyboardEvent) => {
      setPointerNavigation(false)
      if (!(event.metaKey || event.ctrlKey) || event.key.toLocaleLowerCase() !== 'k') return
      if (event.target instanceof Element && event.target.closest('dialog, [role="dialog"]')) return
      event.preventDefault()
      const activeElement = document.activeElement
      if (activeElement instanceof HTMLElement && activeElement !== globalSearchRef.current) searchReturnFocusRef.current = activeElement
      if (isNarrow) {
        setShortcutDrawerPassive(false)
        setMobileNavOpen(true)
      }
      else if (desktopSidebarCollapsed) setDesktopSidebarCollapsed(false)
      requestAnimationFrame(() => globalSearchRef.current?.focus())
    }
    document.addEventListener('keydown', focusGlobalSearch)
    return () => document.removeEventListener('keydown', focusGlobalSearch)
  }, [desktopSidebarCollapsed, isNarrow])

  useEffect(() => {
    const wasOpen = wasMobileNavOpenRef.current
    wasMobileNavOpenRef.current = mobileNavOpen
    if (!isNarrow) return
    if (mobileNavOpen) {
      if (!shortcutOpenedDrawerRef.current) {
        const firstControl = sidebarRef.current?.querySelector<HTMLElement>('button, a, input, select, textarea, summary')
        firstControl?.focus()
      }
      const closeOnEscape = (event: KeyboardEvent) => {
        if (event.key === 'Escape') {
          event.preventDefault()
          if (shortcutDrawerPassive) {
            shortcutClosedDrawerRef.current = true
            shortcutCloseFocusedDrawerRef.current = Boolean(sidebarRef.current?.contains(document.activeElement))
            setShortcutDrawerPassive(false)
          }
          setMobileNavOpen(false)
          return
        }
        if (event.key !== 'Tab') return
        if (!sidebarRef.current?.contains(document.activeElement)) return
        const controls = Array.from(sidebarRef.current?.querySelectorAll<HTMLElement>('button:not([disabled]), a[href], input:not([disabled]), select:not([disabled]), textarea:not([disabled]), summary') ?? [])
        if (controls.length === 0) return
        const current = document.activeElement
        const index = controls.indexOf(current as HTMLElement)
        if (index === -1 || (event.shiftKey && index === 0) || (!event.shiftKey && index === controls.length - 1)) {
          event.preventDefault()
          controls[event.shiftKey ? controls.length - 1 : 0].focus()
        }
      }
      document.addEventListener('keydown', closeOnEscape)
      return () => document.removeEventListener('keydown', closeOnEscape)
    }
    if (wasOpen) {
      if (shortcutClosedDrawerRef.current) {
        if (shortcutCloseFocusedDrawerRef.current) {
          const returnFocus = shortcutReturnFocusRef.current
          const target = returnFocus?.isConnected && !returnFocus.closest('[inert]')
            ? returnFocus
            : document.querySelector<HTMLElement>('main h1, main .empty-state h2')
          target?.focus({ preventScroll: true })
        }
      } else if (pendingNavigationFocusRef.current?.kind !== 'main-heading') {
        sidebarToggleRef.current?.focus()
      }
    } else if (sidebarRef.current?.contains(document.activeElement)) {
      document.querySelector<HTMLElement>('main h1, main .empty-state h2')?.focus({ preventScroll: true })
    }
    shortcutOpenedDrawerRef.current = false
    shortcutClosedDrawerRef.current = false
    shortcutCloseFocusedDrawerRef.current = false
  }, [isNarrow, mobileNavOpen, shortcutDrawerPassive])

  useEffect(() => {
    const destination = pendingNavigationFocusRef.current
    if (!destination) return
    let target: HTMLElement | null = null
    if (destination.kind === 'defaults-root') {
      if (railGroup) return
      target = sidebarRef.current?.querySelector<HTMLElement>('button[data-sidebar-destination="defaults"]') ?? null
    } else if (destination.kind === 'group-actions') {
      if (railGroup !== destination.group) return
      const list = sidebarRef.current?.querySelector<HTMLElement>(`[data-action-group="${destination.group}"]`)
      target = list?.querySelector<HTMLElement>('[role="option"]') ?? list ?? null
    } else if (destination.kind === 'group-root') {
      if (railGroup) return
      target = sidebarRef.current?.querySelector<HTMLElement>(`button[data-sidebar-destination="group"][data-action-group="${destination.group}"]`) ?? null
    } else if (destination.kind === 'action-row') {
      const buttons = sidebarRef.current?.querySelectorAll<HTMLElement>('[data-sidebar-destination="action"]') ?? []
      target = Array.from(buttons).find((button) => button.dataset.actionGroup === destination.group && button.dataset.actionName === destination.name) ?? null
    } else {
      target = destination.group
        ? document.getElementById(`${destination.group}-editor-title`) ?? document.querySelector<HTMLElement>('main .empty-state h2')
        : document.querySelector<HTMLElement>('main h1')
    }
    if (!target) return
    pendingNavigationFocusRef.current = null
    target.focus({ preventScroll: true })
  }, [mobileNavOpen, railGroup, screen, selectedName, sidebarFocusRequest])

  useEffect(() => {
    document.documentElement.dataset.theme = theme
    try {
      localStorage.setItem('macrowhisper-editor-theme', theme)
    } catch {
      // Appearance is a convenience; private configuration never uses storage.
    }
  }, [theme])

  useEffect(() => {
    if (isActionGroup(screen) && selectedName && !snapshot[screen][selectedName]) {
      const nextName = Object.keys(snapshot[screen])[0] ?? ''
      setSelectedName(nextName)
      setRenameValue(nextName)
    }
    const currentScenario = fixtureStore?.getScenario?.()
    if (currentScenario && scenario !== currentScenario) setScenario(currentScenario)
  }, [screen, selectedName, snapshot, scenario, fixtureStore])

  const currentGroup = isActionGroup(screen) ? groupById.get(screen) : undefined
  const currentAction = isActionGroup(screen) && selectedName ? snapshot[screen][selectedName] : undefined
  const browsedGroup = railGroup ? groupById.get(railGroup) : undefined
  const searchResults = useMemo(() => findSidebarActions(snapshot, globalSearch, railGroup), [snapshot, globalSearch, railGroup])
  const searchDestinations = useMemo(() => railGroup ? [] : findSidebarDestinations(snapshot, globalSearch, searchResults), [snapshot, globalSearch, railGroup, searchResults])
  const activeSearchIndex = Math.min(searchActiveIndex, Math.max((railGroup ? searchResults : searchDestinations).length - 1, 0))
  const updateRequired = isLegacySnapshot(snapshot)

  const updateSidebarSearch = useCallback((value: string) => {
    setGlobalSearch(value)
    setSearchActiveIndex(-1)
  }, [])

  useEffect(() => {
    const handleSidebarDestinationShortcut = (event: KeyboardEvent) => {
      if (!/^[0-5]$/.test(event.key) || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return
      if (event.repeat || event.isComposing || event.keyCode === 229 || event.defaultPrevented) return

      const eventElement = event.target instanceof Element ? event.target : null
      const activeElement = document.activeElement instanceof Element ? document.activeElement : null
      const isEditableTarget = (element: Element | null) => Boolean(element?.closest(
        'input, textarea, select, [role="combobox"], [contenteditable]:not([contenteditable="false"])',
      )) || (element instanceof HTMLElement && element.isContentEditable)
      if (isEditableTarget(eventElement) || isEditableTarget(activeElement)) return

      const isOutsideSidebarOverlay = (element: Element | null) => {
        const overlay = element?.closest('dialog, [role="dialog"], [role="alertdialog"], [role="menu"]')
        return Boolean(overlay && !sidebarRef.current?.contains(overlay))
      }
      if (isOutsideSidebarOverlay(eventElement) || isOutsideSidebarOverlay(activeElement)) return

      const shortcut = Number(event.key)
      const group = shortcut > 0 ? groups[shortcut - 1] : undefined
      if (shortcut > 0 && !group) return

      event.preventDefault()
      setPointerNavigation(false)
      pendingNavigationFocusRef.current = group
        ? { kind: 'group-actions', group: group.id }
        : { kind: 'defaults-root' }
      setSidebarFocusRequest((request) => request + 1)
      setRailGroup(group?.id ?? null)
      updateSidebarSearch('')

      if (isNarrow) {
        const active = document.activeElement
        if (active instanceof HTMLElement && !sidebarRef.current?.contains(active)) shortcutReturnFocusRef.current = active
        shortcutOpenedDrawerRef.current = true
        shortcutClosedDrawerRef.current = false
        shortcutCloseFocusedDrawerRef.current = false
        setShortcutDrawerPassive(false)
        setMobileNavOpen(true)
      } else {
        setDesktopSidebarCollapsed(false)
      }
    }

    document.addEventListener('keydown', handleSidebarDestinationShortcut)
    return () => document.removeEventListener('keydown', handleSidebarDestinationShortcut)
  }, [isNarrow, updateSidebarSearch])

  const valueFor = useCallback((path: string[]): FieldValue => {
    const entry = draftsRef.current[pathKey(path)]
    // A saved entry is only a transient status indicator. Read its value from
    // the latest snapshot so an external update cannot leave a clean control
    // displaying an old value.
    return entry && entry.status !== 'saved' ? entry.value : readPath(snapshotRef.current, path)
  }, [])

  const updateDrafts = useCallback((updater: (previous: Record<string, DraftEntry>) => Record<string, DraftEntry>) => {
    const next = updater(draftsRef.current)
    draftsRef.current = next
    setDrafts(next)
  }, [])

  const scheduleSavedExpiry = useCallback((key: string, version: number, savedAt: number) => {
    if (!mountedRef.current) return
    const previousTimer = savedTimersRef.current.get(key)
    if (previousTimer) clearTimeout(previousTimer)
    const timer = setTimeout(() => {
      if (!mountedRef.current) return
      updateDrafts((previous) => {
        const entry = previous[key]
        if (entry?.status !== 'saved' || entry.version !== version || entry.savedAt !== savedAt) return previous
        const next = { ...previous }
        delete next[key]
        return next
      })
      savedTimersRef.current.delete(key)
    }, 1800)
    savedTimersRef.current.set(key, timer)
  }, [updateDrafts])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      for (const timer of savedTimersRef.current.values()) clearTimeout(timer)
      savedTimersRef.current.clear()
    }
  }, [])

  const setDraftValue = useCallback((path: string[], value: FieldValue) => {
    const key = pathKey(path)
    updateDrafts((previous) => {
      const existing = previous[key]
      const preserveBaseline = existing && existing.status !== 'saved'
      return {
        ...previous,
        [key]: {
          value,
          path: existing?.path ?? path,
          baseValue: preserveBaseline ? existing.baseValue : readPath(snapshotRef.current, path),
          baseRevision: preserveBaseline ? existing.baseRevision : cloneValue(snapshotRef.current.revision),
          status: 'dirty',
          error: undefined,
          errorCode: undefined,
          request: preserveBaseline ? existing.request : undefined,
          version: (preserveBaseline ? existing.version : (existing?.version ?? 0)) + 1,
          savedAt: undefined,
        },
      }
    })
  }, [updateDrafts])

  const commitField = useCallback(async (path: string[], rawValue: FieldValue): Promise<boolean> => {
    if (isLegacySnapshot(snapshotRef.current)) return false
    const key = pathKey(path)
    let value = rawValue
    const field = path[path.length - 1]
    if (path[0] === 'urls' && field === 'action' && typeof rawValue === 'string' && urlPayloadLineBreakError(rawValue)) {
      updateDrafts((previous) => {
        const existing = previous[key]
        const preserveBaseline = existing && existing.status !== 'saved'
        return {
          ...previous,
          [key]: {
            value: rawValue,
            path: existing?.path ?? path,
            baseValue: preserveBaseline ? existing.baseValue : readPath(snapshotRef.current, path),
            baseRevision: preserveBaseline ? existing.baseRevision : cloneValue(snapshotRef.current.revision),
            status: 'error',
            error: urlPayloadLineBreakError(rawValue),
            errorCode: 'invalid-url-linebreak',
            request: undefined,
            requestId: undefined,
            version: preserveBaseline ? existing.version + 1 : (existing?.version ?? 0) + 1,
            savedAt: undefined,
          },
        }
      })
      return false
    }
    const numericField = field === 'actionDelay' || field === 'returnDelay' || field === 'restoreClipboardDelay' || field === 'clipboardAttachmentsPasteDelay' || field === 'scheduledActionTimeout' || field === 'scriptWaitTimeout' || field === 'clipboardBuffer' || field === 'history'
    if (numericField) {
      if (typeof rawValue === 'string' && rawValue.trim() !== '') {
        value = Number(rawValue)
        if (!Number.isFinite(value)) {
          updateDrafts((previous) => {
            const existing = previous[key]
            const preserveBaseline = existing && existing.status !== 'saved'
            return {
              ...previous,
              [key]: {
                value: rawValue,
                path: existing?.path ?? path,
                baseValue: preserveBaseline ? existing.baseValue : readPath(snapshotRef.current, path),
                baseRevision: preserveBaseline ? existing.baseRevision : cloneValue(snapshotRef.current.revision),
                status: 'error',
                error: numericValidationMessage(field),
                errorCode: 'invalid-number',
                request: undefined,
                requestId: undefined,
                version: (preserveBaseline ? existing?.version ?? 0 : (existing?.version ?? 0) + 1),
                savedAt: undefined,
              },
            }
          })
          return false
        }
      } else if (typeof rawValue === 'string' && rawValue.trim() === '' && path[0] === 'defaults') value = null
    }
    const existingDraft = draftsRef.current[key]
    if ((!existingDraft || existingDraft.status === 'saved') && Object.is(value, readPath(snapshotRef.current, path))) return true
    const edit: Edit = value === undefined ? { path, operation: 'remove' } : { path, operation: 'set', value: cloneValue(value) as JsonValue }
    const requestId = ++requestCounterRef.current
    const epoch = epochRef.current
    updateDrafts((previous) => {
      const existing = previous[key]
      const preserveBaseline = existing && existing.status !== 'saved'
      return {
        ...previous,
        [key]: {
          value: rawValue,
          path: existing?.path ?? path,
          baseValue: preserveBaseline ? existing.baseValue : readPath(snapshotRef.current, path),
          baseRevision: preserveBaseline ? existing.baseRevision : cloneValue(snapshotRef.current.revision),
          status: 'saving',
          error: undefined,
          errorCode: undefined,
          request: [edit],
          version: (preserveBaseline ? existing?.version ?? 0 : (existing?.version ?? 0) + 1),
          requestId,
          savedAt: undefined,
        },
      }
    })
    const operation = async (): Promise<boolean> => {
      const entryAtStart = draftsRef.current[key]
      const request = store.request([edit])
      const expectedRevision = cloneValue(entryAtStart?.baseRevision ?? request.expectedRevision)
      request.expectedRevision = expectedRevision
      try {
        const result = await track(() => store.mutate(request), { label: historyFieldLabel(path) })
        const currentSnapshot = snapshotRef.current
        const resultIsCurrent = epoch === epochRef.current
          && (result.snapshot.revision.generation !== currentSnapshot.revision.generation
            || result.snapshot.revision.version >= currentSnapshot.revision.version)
        if (resultIsCurrent) {
          snapshotRef.current = result.snapshot
          setSnapshot(result.snapshot)
        }
        updateDrafts((previous) => {
          if (epoch !== epochRef.current) return previous
          const next = { ...previous }
          const resultRevision = cloneValue(result.snapshot.revision)
          for (const [draftKey, draft] of Object.entries(previous)) {
            if ((draft.status === 'dirty' || draft.status === 'saving') && revisionsEqual(draft.baseRevision, expectedRevision)) {
              // A successful local write advances the revision for every
              // queued local field. Rebase those pending drafts so rapid
              // edits to separate controls stay serializable, while an
              // external subscription still leaves their old baseline intact.
              if (draftKey !== key || draft.requestId !== requestId) {
                next[draftKey] = { ...draft, baseRevision: cloneValue(resultRevision) }
              }
            } else if (draft.status === 'saved') {
              const savedValue = readPath(result.snapshot, draft.path)
              next[draftKey] = {
                ...draft,
                value: savedValue,
                baseValue: savedValue,
                baseRevision: cloneValue(resultRevision),
                request: undefined,
                requestId: undefined,
              }
            }
          }
          const existing = previous[key]
          if (!existing) return next
          if (existing.requestId !== requestId || !Object.is(existing.value, rawValue)) {
            next[key] = { ...existing, baseRevision: cloneValue(resultRevision) }
            return next
          }
          const savedValue = readPath(result.snapshot, path)
          const savedAt = Date.now()
          next[key] = {
            ...existing,
            value: savedValue,
            baseValue: savedValue,
            baseRevision: cloneValue(resultRevision),
            status: 'saved',
            error: undefined,
            errorCode: undefined,
            request: undefined,
            requestId: undefined,
            version: existing.version + 1,
            savedAt,
          }
          return next
        })
        const savedEntry = draftsRef.current[key]
        if (savedEntry?.status === 'saved' && savedEntry.savedAt !== undefined) {
          scheduleSavedExpiry(key, savedEntry.version, savedEntry.savedAt)
        }
        return true
      } catch (error) {
        const message = error instanceof Error ? error.message : 'The change could not be saved.'
        updateDrafts((previous) => {
          const existing = previous[key]
          if (!existing || existing.requestId !== requestId) return previous
          return {
            ...previous,
            [key]: {
              ...existing,
              status: 'error',
              error: message,
              errorCode: isEditorStoreError(error) ? error.code : undefined,
              request: existing.request ?? [edit],
              requestId: undefined,
            },
          }
        })
        return false
      }
    }
    const queued = mutationQueueRef.current.then(operation, operation)
    mutationQueueRef.current = queued.then(() => true, () => true)
    pendingMutationsRef.current.set(key, queued)
    setPendingCount((count) => count + 1)
    void queued.finally(() => {
      if (pendingMutationsRef.current.get(key) === queued) pendingMutationsRef.current.delete(key)
      setPendingCount((count) => Math.max(0, count - 1))
    })
    return queued
  }, [store, track, updateDrafts])

  useEffect(() => store.subscribe((next) => {
    snapshotRef.current = next
    setSnapshot(next)
    updateDrafts((previous) => {
      let changed = false
      const reconciled = { ...previous }
      for (const [key, entry] of Object.entries(previous)) {
        if (entry.status !== 'saved') continue
        const value = readPath(next, entry.path)
        reconciled[key] = {
          ...entry,
          value,
          baseValue: value,
          baseRevision: cloneValue(next.revision),
          request: undefined,
          requestId: undefined,
        }
        changed = true
      }
      return changed ? reconciled : previous
    })
  }), [store, updateDrafts])

  const revertField = useCallback((path: string[]) => {
    updateDrafts((previous) => {
      const next = { ...previous }
      delete next[pathKey(path)]
      return next
    })
  }, [updateDrafts])

  const retryField = useCallback((path: string[]) => {
    const entry = draftsRef.current[pathKey(path)]
    if (entry) void commitField(path, entry.value)
  }, [commitField])

  const resyncField = useCallback((path: string[]) => {
    const next = store.getSnapshot()
    snapshotRef.current = next
    setSnapshot(next)
    const key = pathKey(path)
    updateDrafts((previous) => {
      const entry = previous[key]
      if (!entry) return previous
      return {
        ...previous,
        [key]: {
          ...entry,
          path: entry.path ?? path,
          baseValue: readPath(next, path),
          baseRevision: cloneValue(next.revision),
          status: 'dirty',
          error: undefined,
          errorCode: undefined,
          requestId: undefined,
          reviewed: true,
        },
      }
    })
  }, [store, updateDrafts])

  const textHandlers = (path: string[]) => ({
    value: displayValue(valueFor(path)),
    onChange: (event: ChangeEvent<HTMLInputElement | HTMLTextAreaElement>) => setDraftValue(path, event.target.value),
    onBlur: (event: FocusEvent<HTMLInputElement | HTMLTextAreaElement>) => {
      if (isFieldBlurActionTarget(event.relatedTarget, pathKey(path))) return
      const entry = draftsRef.current[pathKey(path)]
      if (entry?.status === 'dirty' || event.currentTarget.value !== displayValue(readPath(snapshotRef.current, path))) void commitField(path, event.currentTarget.value)
    },
    onKeyDown: (event: ReactKeyboardEvent<HTMLInputElement | HTMLTextAreaElement>) => {
      if (event.key !== 'Enter' || event.currentTarget instanceof HTMLTextAreaElement) return
      event.preventDefault()
      event.currentTarget.blur()
    },
  })

  const applyScenario = useCallback((next: StoreScenario) => {
    if (!fixtureStore) return
    epochRef.current += 1
    setScenario(next)
    fixtureStore.setScenario(next)
    resetHistory()
    draftsRef.current = {}
    setDrafts({})
    setLifecycleError('')
    setLifecycleStatus('idle')
    setPayloadRecovery({})
    setCreateOpen(false)
    setDuplicateOpen(false)
    setScreen('defaults')
    setRailGroup(null)
    setSelectedName(next === 'empty' ? '' : 'dailyNotes')
    setMobileNavOpen(false)
  }, [fixtureStore, resetHistory])

  const reconnectFixture = () => {
    fixtureStore?.reconnect()
  }

  const runConfigurationUpdate = async () => {
    if (!updateConfiguration || migrationStatus === 'updating') return false
    setMigrationStatus('updating')
    setMigrationError('')
    try {
      const next = await updateConfiguration()
      snapshotRef.current = next
      setSnapshot(next)
      if (isLegacySnapshot(next)) {
        throw new Error('The configuration still requires migration. Try the update again or run macrowhisper --update-config.')
      }
      draftsRef.current = {}
      setDrafts({})
      setMigrationStatus('updated')
      return true
    } catch (error) {
      setMigrationStatus('error')
      setMigrationError(error instanceof Error ? error.message : 'The configuration could not be updated to version 3.')
      return false
    }
  }

  const navigate = useCallback((target: NavigationPrompt) => {
    if (target.scenario) {
      applyScenario(target.scenario)
      return
    }
    if (target.focusTarget !== false) {
      if (target.screen === 'defaults') {
        pendingNavigationFocusRef.current = { kind: 'main-heading' }
      } else if (target.preserveRail && target.name && isActionGroup(target.screen)) {
        pendingNavigationFocusRef.current = isNarrow
          ? { kind: 'main-heading', group: target.screen }
          : { kind: 'action-row', group: target.screen, name: target.name }
      }
    }
    setDuplicateOpen(false)
    setCreateOpen(false)
    setScreen(target.screen)
    setLifecycleError('')
    setLifecycleStatus('idle')
    if (isActionGroup(target.screen)) {
      const nextName = target.name ?? ''
      setSelectedName(nextName)
      setRenameValue(nextName)
      if (!target.preserveRail) {
        setRailGroup(target.screen)
        updateSidebarSearch('')
      }
    } else {
      setRailGroup(null)
      updateSidebarSearch('')
    }
    setMobileNavOpen(false)
  }, [applyScenario, isNarrow, updateSidebarSearch])

  const flushDrafts = useCallback(async (): Promise<boolean> => {
    const pending = Array.from(pendingMutationsRef.current.values())
    if (pending.length > 0) await Promise.all(pending)
    let success = true
    for (const [key, entry] of Object.entries(draftsRef.current)) {
      const path = entry.path ?? key.split('\u001f')
      if (entry.status === 'dirty') {
        if (!await commitField(path, entry.value)) success = false
      } else if (entry.status === 'error') {
        success = false
      }
    }
    const after = Array.from(pendingMutationsRef.current.values())
    if (after.length > 0) {
      const results = await Promise.all(after)
      if (results.some((result) => !result)) success = false
    }
    if (Object.values(draftsRef.current).some((entry) => entry.status === 'dirty' || entry.status === 'error' || entry.status === 'saving')) success = false
    return success
  }, [commitField])

  const requestNavigation = useCallback(async (target: NavigationPrompt): Promise<boolean> => {
    if (!target.scenario && target.screen === screen && (target.name ?? '') === (isActionGroup(screen) ? selectedName : '')) {
      if (target.preserveRail) {
        if (target.focusTarget !== false && isNarrow && isActionGroup(target.screen)) pendingNavigationFocusRef.current = { kind: 'main-heading', group: target.screen }
        setMobileNavOpen(false)
      }
      return true
    }
    if (isActionGroup(screen) && renameValue.trim() !== selectedName) {
      const renamed = await renameAction(screen)
      if (!renamed) {
        setNavPrompt(target)
        return false
      }
    }
    if (lifecyclePromiseRef.current) {
      const lifecycleOk = await lifecyclePromiseRef.current
      if (!lifecycleOk) {
        setNavPrompt(target)
        return false
      }
    }
    if (await flushDrafts()) {
      navigate(target)
      return true
    } else {
      setNavPrompt(target)
      return false
    }
  }, [flushDrafts, isNarrow, navigate, renameValue, screen, selectedName])

  const handleSelectAction = async (group: ActionGroup, name: string) => {
    await requestNavigation({ screen: group, name, label: name, preserveRail: true })
  }

  const requestDeleteAction = async (group: ActionGroup, name: string) => {
    if (movingHistory || isLegacySnapshot(snapshotRef.current)) return
    if (await requestNavigation({ screen: group, name, label: name, preserveRail: true, focusTarget: false })) setDeleteOpen(true)
  }

  const handleSelectDestination = (destination: SidebarDestination) => {
    if (destination.kind === 'defaults') {
      goToDefaults()
    } else if (destination.kind === 'group') {
      browseGroup(destination.groupDefinition)
    } else if (destination.kind === 'create') {
      openCreate(destination.group)
    } else {
      void handleSelectAction(destination.group, destination.name)
    }
  }

  const goToDefaults = () => void requestNavigation({ screen: 'defaults', label: 'Defaults' })
  const browseGroup = (group: GroupDefinition) => {
    pendingNavigationFocusRef.current = { kind: 'group-actions', group: group.id }
    setRailGroup(group.id)
    updateSidebarSearch('')
  }

  const showSectionNavigation = () => {
    if (railGroup) pendingNavigationFocusRef.current = { kind: 'group-root', group: railGroup }
    setRailGroup(null)
    updateSidebarSearch('')
  }

  const handleRootNavigationKeyDown = (event: ReactKeyboardEvent<HTMLElement>) => {
    if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return
    const selector = globalSearch.trim()
      ? 'button[data-search-match="true"]'
      : 'button[data-sidebar-destination]'
    const destinations = Array.from(event.currentTarget.querySelectorAll<HTMLButtonElement>(selector))
    if (destinations.length === 0) return
    const currentIndex = destinations.indexOf(document.activeElement as HTMLButtonElement)
    const nextIndex = event.key === 'Home'
      ? 0
      : event.key === 'End'
        ? destinations.length - 1
        : currentIndex < 0
          ? (event.key === 'ArrowDown' ? 0 : destinations.length - 1)
          : (currentIndex + (event.key === 'ArrowDown' ? 1 : -1) + destinations.length) % destinations.length
    event.preventDefault()
    destinations[nextIndex]?.focus()
  }

  const handleSidebarPointerMove = () => {
    setPointerNavigation(true)
    setSearchActiveIndex((current) => current === -1 ? current : -1)
  }

  const discardAndNavigate = () => {
    if (!navPrompt) return
    const target = navPrompt
    draftsRef.current = {}
    setDrafts({})
    setNavPrompt(null)
    if (target.scenario) applyScenario(target.scenario)
    else navigate(target)
  }

  const handleScenario = (next: StoreScenario) => {
    if (next === scenario) return
    void requestNavigation({ screen: 'defaults', label: 'Defaults', scenario: next })
  }

  const openCreate = (group: ActionGroup = 'inserts', prefilledName = '') => {
    if (isLegacySnapshot(snapshotRef.current)) return
    if (railGroup !== group) updateSidebarSearch('')
    setRailGroup(group)
    if (isNarrow) setMobileNavOpen(true)
    setLifecycleGroup(group)
    setCreateOpen(true)
    setDuplicateOpen(false)
    setCreateName(prefilledName)
    setLifecycleError('')
  }

  const openDuplicate = (group: ActionGroup) => {
    if (isLegacySnapshot(snapshotRef.current)) return
    if (railGroup !== group) updateSidebarSearch('')
    setRailGroup(group)
    if (isNarrow) setMobileNavOpen(true)
    setLifecycleGroup(group)
    setDuplicateOpen(true)
    setCreateOpen(false)
    setCreateName(`${selectedName} copy`)
    setLifecycleError('')
  }

  const createAction = async (duplicate: boolean, group: ActionGroup = lifecycleGroup) => {
    if (isLegacySnapshot(snapshotRef.current)) return false
    if (lifecycleStatus === 'saving' || lifecyclePromiseRef.current) return false
    setLifecycleError('')
    const noun = groupById.get(group)!.shortLabel
    if (!createName.trim()) {
      setLifecycleError(`Give the ${noun} a name.`)
      return false
    }
    setLifecycleStatus('saving')
    const operation = (async () => {
      try {
        if (!await flushDrafts()) {
          setLifecycleError('Resolve the pending changes before creating an action.')
          setLifecycleStatus('idle')
          return false
        }
        const createdName = createName.trim()
        const result = await track(
          () => duplicate
            ? store.duplicateAction(group, selectedName, createName)
            : store.createAction(group, createName, { action: payloadFields[group].initial, triggerLogic: 'or' }),
          { label: `${duplicate ? 'duplication' : 'creation'} of “${createdName}”` },
        )
        snapshotRef.current = result.snapshot
        setSnapshot(result.snapshot)
        setCreateOpen(false)
        setDuplicateOpen(false)
        setCreateName('')
        setLifecycleStatus('idle')
        pendingNavigationFocusRef.current = isNarrow || !railGroup
          ? { kind: 'main-heading', group }
          : { kind: 'action-row', group, name: createdName }
        setScreen(group)
        setRailGroup(group)
        updateSidebarSearch('')
        setSelectedName(createdName)
        setRenameValue(createdName)
        setMobileNavOpen(false)
        return true
      } catch (error) {
        setLifecycleStatus('idle')
        setLifecycleError(error instanceof Error ? error.message : `The ${noun} could not be created.`)
        return false
      }
    })()
    lifecyclePromiseRef.current = operation
    try {
      return await operation
    } finally {
      if (lifecyclePromiseRef.current === operation) lifecyclePromiseRef.current = null
    }
  }

  const renameAction = async (group: ActionGroup): Promise<boolean> => {
    if (isLegacySnapshot(snapshotRef.current)) return false
    if (lifecycleStatus === 'saving' || lifecyclePromiseRef.current) return false
    const clean = renameValue.trim()
    if (!clean || clean === selectedName) {
      return clean === selectedName
    }
    setLifecycleError('')
    setLifecycleStatus('saving')
    const operation = (async () => {
      if (!await flushDrafts()) {
        setLifecycleStatus('idle')
        setLifecycleError(`Save or resolve the pending field changes before renaming this ${groupById.get(group)!.shortLabel}.`)
        return false
      }
      try {
        const result = await track(() => store.renameAction(group, selectedName, clean), {
          label: `rename of “${selectedName}” to “${clean}”`,
        })
        snapshotRef.current = result.snapshot
        setSnapshot(result.snapshot)
        if (isPinned(group, selectedName)) {
          persistPinnedActions(pinnedActions.map((pin) => pin.group === group && pin.name === selectedName ? { ...pin, name: clean } : pin))
        }
        setPayloadRecovery((current) => {
          if (!(selectedName in current)) return current
          const retained = current[selectedName]
          const next = { ...current }
          delete next[selectedName]
          next[clean] = retained
          return next
        })
        setSelectedName(clean)
        setRenameValue(clean)
        setLifecycleStatus('saved')
        return true
      } catch (error) {
        setLifecycleStatus('idle')
        setLifecycleError(error instanceof Error ? error.message : `The ${groupById.get(group)!.shortLabel} could not be renamed.`)
        return false
      }
    })()
    lifecyclePromiseRef.current = operation
    try {
      return await operation
    } finally {
      if (lifecyclePromiseRef.current === operation) lifecyclePromiseRef.current = null
    }
  }

  const deleteAction = async (group: ActionGroup) => {
    if (isLegacySnapshot(snapshotRef.current)) return false
    if (lifecycleStatus === 'saving' || lifecyclePromiseRef.current) return false
    setLifecycleError('')
    setLifecycleStatus('saving')
    const operation = (async () => {
      try {
        const result = await track(() => store.deleteAction(group, selectedName), {
          label: `deletion of “${selectedName}”`,
          pinIndex: pinnedActions.findIndex((pin) => pin.group === group && pin.name === selectedName),
          retainedPayload: payloadRecovery[selectedName],
        })
        snapshotRef.current = result.snapshot
        setSnapshot(result.snapshot)
        if (isPinned(group, selectedName)) {
          persistPinnedActions(pinnedActions.filter((pin) => !(pin.group === group && pin.name === selectedName)))
        }
        setPayloadRecovery((current) => {
          if (!(selectedName in current)) return current
          const next = { ...current }
          delete next[selectedName]
          return next
        })
        const next = Object.keys(result.snapshot[group])[0] ?? ''
        setDeleteOpen(false)
        pendingNavigationFocusRef.current = isNarrow || !railGroup
          ? { kind: 'main-heading', group }
          : next
            ? { kind: 'action-row', group, name: next }
            : { kind: 'group-actions', group }
        setSelectedName(next)
        setRenameValue(next)
        setRailGroup(group)
        setLifecycleStatus('idle')
        if (!next) setScreen(group)
        return true
      } catch (error) {
        setLifecycleStatus('idle')
        setLifecycleError(error instanceof Error ? error.message : `The ${groupById.get(group)!.shortLabel} could not be deleted.`)
        return false
      }
    })()
    lifecyclePromiseRef.current = operation
    try {
      return await operation
    } finally {
      if (lifecyclePromiseRef.current === operation) lifecyclePromiseRef.current = null
    }
  }

  const hasDrafts = Object.values(drafts).some((entry) => entry.status === 'dirty' || entry.status === 'saving' || entry.status === 'error')
  const hasSaveError = Object.values(drafts).some((entry) => entry.status === 'error') || Boolean(lifecycleError)
  const historyDisabled = movingHistory || hasDrafts || pendingCount > 0 || lifecycleStatus === 'saving'
    || updateRequired || snapshot.disk.status !== 'valid' || snapshot.runtime.status !== 'connected'
    || createOpen || duplicateOpen || deleteOpen || Boolean(navPrompt) || mobileNavOpen
    || Boolean(currentAction && renameValue !== selectedName)

  const moveHistory = async (direction: HistoryDirection) => {
    if (historyDisabled || pendingMutationsRef.current.size || lifecyclePromiseRef.current) return
    const change = await move(direction)
    if (!change) return
    updateDrafts((previous) => Object.fromEntries(Object.entries(previous).filter(([, entry]) => entry.status !== 'saved')))
    setLifecycleError('')
    setLifecycleStatus('idle')

    // Replaying a switch to a built-in mode must keep the custom text
    // available if the user then switches back using the mode picker.
    const payload = change.request.edits.find(({ path }) => path.length === 3 && path[2] === 'action')
    if (payload && typeof payload.value === 'string') {
      const group = payload.path[0] as ActionGroup
      const name = payload.path[1]
      const previous = snapshot[group][name]?.action
      const custom = payloadFields[group].mode
      if (previous && payloadModeFor(group, previous) === custom && payloadModeFor(group, payload.value) !== custom) {
        const text = group === 'inserts' ? presentMacrowhisperInsertPayload(previous) : previous
        setPayloadRecovery((current) => ({ ...current, [name]: text }))
      }
    }

    // Follow a renamed action and restore a deleted action's local UI state.
    // Navigation and pin changes themselves never become history entries.
    const actions = change.request.edits.filter(({ path }) => path.length === 2 && path[0] !== 'defaults')
    if (!actions.length) return
    const group = actions[0].path[0] as ActionGroup
    const removed = actions.find((edit) => edit.operation === 'remove')?.path[1]
    const added = actions.find((edit) => edit.operation === 'set')?.path[1]
    const { pinIndex = -1, retainedPayload } = change.entry.metadata ?? {}
    if (removed && isPinned(group, removed)) {
      persistPinnedActions(pinnedActions.flatMap((pin) => pin.group !== group || pin.name !== removed
        ? [pin] : added ? [{ group, name: added }] : []))
    } else if (added && pinIndex >= 0 && !isPinned(group, added)) {
      const pins = [...pinnedActions]
      pins.splice(pinIndex, 0, { group, name: added })
      persistPinnedActions(pins)
    }
    setPayloadRecovery((previous) => {
      const next = { ...previous }
      const retained = removed ? previous[removed] : retainedPayload
      if (removed) delete next[removed]
      if (added && retained !== undefined) next[added] = retained
      return next
    })
    if (screen === group && added && (!removed || selectedName === removed)) {
      setSelectedName(added)
      setRenameValue(added)
    }
  }

  const sidebarIsOpen = isNarrow ? mobileNavOpen : !desktopSidebarCollapsed
  const sidebarToggleLabel = sidebarIsOpen ? 'Hide sidebar' : 'Show sidebar'
  const exitSidebarSearch = () => {
    if (isNarrow) {
      searchReturnFocusRef.current = null
      setMobileNavOpen(false)
      return
    }
    const returnFocus = searchReturnFocusRef.current
    searchReturnFocusRef.current = null
    requestAnimationFrame(() => {
      const canRestore = returnFocus?.isConnected && !returnFocus.closest('[inert]')
      const fallback = document.querySelector<HTMLElement>('main h1, main .empty-state h2')
      ;(canRestore ? returnFocus : fallback)?.focus({ preventScroll: true })
    })
  }

  useEffect(() => {
    const beforeUnload = (event: BeforeUnloadEvent) => {
      if (!hasDrafts && !movingHistory) return
      event.preventDefault()
      event.returnValue = ''
    }
    window.addEventListener('beforeunload', beforeUnload)
    return () => window.removeEventListener('beforeunload', beforeUnload)
  }, [hasDrafts, movingHistory])

  return (
    <PreviewModeContext.Provider value={Boolean(fixtureStore)}>
    <div className={desktopSidebarCollapsed && !isNarrow ? 'app-shell is-sidebar-collapsed' : 'app-shell'}>
      <aside
        id="configuration-navigation"
        ref={sidebarRef}
        className={`sidebar${mobileNavOpen ? ' is-mobile-open' : ''}${pointerNavigation ? ' is-pointer-navigation' : ''}`}
        onPointerMove={handleSidebarPointerMove}
        aria-hidden={isNarrow ? !mobileNavOpen : desktopSidebarCollapsed}
        role={isNarrow && mobileNavOpen ? 'dialog' : undefined}
        aria-modal={isNarrow && mobileNavOpen && !shortcutDrawerPassive ? true : undefined}
        aria-label={isNarrow && mobileNavOpen ? 'Configuration navigation' : undefined}
        inert={isNarrow ? !mobileNavOpen : desktopSidebarCollapsed}
        onFocusCapture={() => { if (shortcutDrawerPassive) setShortcutDrawerPassive(false) }}
      >
        <div className="brand-row">
          <div className="brand-mark" aria-hidden="true">MW</div>
          <div>
            <div className="brand-name">Macrowhisper</div>
            <div className="brand-subtitle">Configuration editor</div>
          </div>
          <button type="button" className="icon-button close-mobile" aria-label="Close navigation" onClick={() => setMobileNavOpen(false)}><Cross2Icon /></button>
        </div>

        <SidebarActionSearch scope={browsedGroup} query={globalSearch} setQuery={updateSidebarSearch} results={searchResults} destinations={searchDestinations} activeIndex={activeSearchIndex} setActiveIndex={setSearchActiveIndex} onSelect={(group, name) => void handleSelectAction(group, name)} onSelectDestination={handleSelectDestination} onExitSearch={exitSidebarSearch} inputRef={globalSearchRef} />
        {pinError && <div className="sidebar-preference-error" role="status">{pinError}</div>}

        {browsedGroup ? (
          <ActionList
            group={browsedGroup}
            snapshot={snapshot}
            selectedName={screen === browsedGroup.id ? selectedName : ''}
            query={globalSearch}
            matchedNames={searchResults.map((result) => result.name)}
            activeSearchIndex={activeSearchIndex}
            onSearchActiveIndexChange={setSearchActiveIndex}
            onBack={showSectionNavigation}
            onSelect={(name) => void handleSelectAction(browsedGroup.id, name)}
            onRequestDelete={(name) => void requestDeleteAction(browsedGroup.id, name)}
            onClearSearch={() => { updateSidebarSearch(''); globalSearchRef.current?.focus() }}
            onCreate={() => openCreate(browsedGroup.id)}
            onCreateFromSearch={() => openCreate(browsedGroup.id, globalSearch.trim())}
            createOpen={createOpen && lifecycleGroup === browsedGroup.id}
            duplicateOpen={duplicateOpen && lifecycleGroup === browsedGroup.id}
            createName={createName}
            setCreateName={setCreateName}
            onSubmitCreate={() => void createAction(duplicateOpen, lifecycleGroup)}
            onCancelCreate={() => { setCreateOpen(false); setDuplicateOpen(false); setLifecycleError('') }}
            lifecycleError={lifecycleError}
            lifecycleStatus={lifecycleStatus}
            readOnly={updateRequired || movingHistory}
          />
        ) : (
          <nav className="sidebar-nav" aria-label="Configuration sections" aria-keyshortcuts="0" onKeyDown={handleRootNavigationKeyDown}>
            <div className="nav-label">Workspace</div>
            <button type="button" data-sidebar-destination="defaults" data-search-match={globalSearch.trim() && searchDestinations.some((destination) => destination.kind === 'defaults') ? 'true' : undefined} className={screen === 'defaults' ? 'nav-item is-active' : 'nav-item'} aria-current={screen === 'defaults' ? 'page' : undefined} onClick={goToDefaults}>
              <GearIcon aria-hidden="true" /><span>Defaults</span>
            </button>
            <PinnedActionList pins={pinnedActions} snapshot={snapshot} screen={screen} selectedName={selectedName} matchingDestinations={searchDestinations} onSelect={(group, name) => void handleSelectAction(group, name)} onRequestDelete={(group, name) => void requestDeleteAction(group, name)} />
            <div className="nav-label nav-label-spaced">Actions</div>
            {globalSearch.trim()
              ? <SidebarSearchDestinations query={globalSearch} destinations={searchDestinations} pins={pinnedActions} screen={screen} selectedName={selectedName} onSelect={handleSelectDestination} onRequestDelete={(group, name) => void requestDeleteAction(group, name)} />
              : groups.map((group, index) => {
                const count = Object.keys(snapshot[group.id]).length
                return (
                  <button
                    type="button"
                    key={group.id}
                    aria-keyshortcuts={String(index + 1)}
                    data-sidebar-destination="group"
                    data-action-group={group.id}
                    className={screen === group.id ? 'nav-item is-active' : 'nav-item'}
                    aria-current={screen === group.id ? 'page' : undefined}
                    onClick={() => browseGroup(group)}
                  >
                    {group.icon}<span>{group.label}</span><span className="nav-count">{count}</span>
                  </button>
                )
              })}
          </nav>
        )}

        <div className="sidebar-bottom">
          <EditorStatusControl snapshot={snapshot} pendingCount={pendingCount + Number(movingHistory)} hasSaveError={hasSaveError} updateRequired={updateRequired} theme={theme} onThemeChange={setTheme} revealConfiguration={revealConfiguration} />
          {fixtureStore && snapshot.runtime.status === 'disconnected' && <button type="button" className="quiet-button compact connection-action" onClick={reconnectFixture}>Reconnect fixture</button>}
        </div>
      </aside>

      <main className="main-panel">
        <header className="topbar">
          <button ref={sidebarToggleRef} type="button" className="sidebar-toggle" aria-label={sidebarToggleLabel} title={`${sidebarToggleLabel} (⌘⇧S)`} aria-expanded={sidebarIsOpen} aria-controls="configuration-navigation" onClick={() => toggleSidebar()}>
            <svg viewBox="0 0 16 16" aria-hidden="true" focusable="false"><rect x="1.75" y="2.25" width="12.5" height="11.5" rx="1.5" /><path d="M5.25 2.5v11" /></svg>
          </button>
          <div className="breadcrumb"><span>Macrowhisper</span><span className="breadcrumb-separator">/</span><span>{screen === 'defaults' ? 'Defaults' : currentGroup?.label}</span>{currentAction && <><span className="breadcrumb-separator">/</span><strong title={selectedName}>{selectedName}</strong></>}</div>
          <HistoryControls history={history} disabled={historyDisabled} onMove={moveHistory} notice={notice} onDismiss={dismiss} />
          <div className="topbar-tools">
            <FallbackTopbarControl
              snapshot={snapshot}
              value={valueFor(['defaults', 'activeAction'])}
              entry={drafts[pathKey(['defaults', 'activeAction'])]}
              disabled={movingHistory || updateRequired || snapshot.disk.status !== 'valid' || snapshot.runtime.status === 'disconnected' || snapshot.runtime.status === 'loading'}
              onChange={(value) => void commitField(['defaults', 'activeAction'], value)}
              onRevert={() => revertField(['defaults', 'activeAction'])}
              onRetry={() => retryField(['defaults', 'activeAction'])}
              onResync={() => resyncField(['defaults', 'activeAction'])}
            />
            {fixtureStore && <label className="scenario-picker">Preview
              <select disabled={movingHistory} aria-label="Preview scenario" value={scenario} onChange={(event) => handleScenario(event.target.value as StoreScenario)}>
                <option value="populated">Populated</option><option value="invalid">Invalid field</option><option value="conflict">Conflict</option><option value="empty">Empty Inserts</option><option value="disconnected">Disconnected</option>
              </select>
              <ChevronDownIcon aria-hidden="true" />
            </label>}
          </div>
        </header>

        {fixtureStore && <div className="prototype-notice" role="note"><span className="status-dot status-preview" aria-hidden="true" /><div><strong>Preview mode</strong><span>Changes are temporary in this browser tab. They do not write macrowhisper.json, and reloading resets them.</span></div></div>}

        {updateRequired && <LegacyMigrationBanner snapshot={snapshot} status={migrationStatus} error={migrationError} canUpdate={Boolean(updateConfiguration)} onUpdate={() => void runConfigurationUpdate()} />}
        {snapshot.disk.status !== 'valid' && snapshot.runtime.status !== 'loading' && <DiskBanner snapshot={snapshot} hasDrafts={hasDrafts} />}
        {snapshot.runtime.status === 'disconnected' && snapshot.disk.status !== 'unavailable' && <div className="inline-banner warning"><ExclamationTriangleIcon aria-hidden="true" /><div><strong>Working offline</strong><span>{fixtureStore ? 'Drafts stay in this tab until the fixture adapter reconnects. Retry after choosing a connected scenario.' : 'Use macrowhisper --editor to open the current editor address. Keep this tab open until you copy or reapply any unsaved drafts; closing it can discard them.'}</span></div></div>}

        <fieldset disabled={updateRequired || movingHistory} className="workspace-editing-disabled" aria-label={updateRequired ? 'Configuration editing disabled until migration' : undefined}>
          {screen === 'defaults' ? (
            <DefaultsScreen snapshot={snapshot} valueFor={valueFor} drafts={drafts} textHandlers={textHandlers} setDraftValue={setDraftValue} commitField={commitField} revertField={revertField} retryField={retryField} resyncField={resyncField} folderPickerPreview={Boolean(fixtureStore)} chooseDirectory={chooseDirectory} />
          ) : currentAction ? (
            <ActionEditor
              key={`${screen}:${selectedName}`}
              groupId={screen}
              snapshot={snapshot}
              selectedName={selectedName}
              action={currentAction}
              drafts={drafts}
              valueFor={valueFor}
              setDraftValue={setDraftValue}
              commitField={commitField}
              revertField={revertField}
              retryField={retryField}
              resyncField={resyncField}
              renameValue={renameValue}
              setRenameValue={setRenameValue}
              onRename={() => renameAction(screen)}
              onDuplicate={() => openDuplicate(screen)}
              onDelete={() => setDeleteOpen(true)}
              pinned={isPinned(screen, selectedName)}
              onTogglePin={() => togglePinnedAction(screen, selectedName)}
              onBack={() => setMobileNavOpen(true)}
              lifecycleError={createOpen || duplicateOpen ? '' : lifecycleError}
              lifecycleStatus={lifecycleStatus}
              editingBlocked={updateRequired}
              recoveredPayload={payloadRecovery[selectedName]}
              onRetainPayload={(text) => setPayloadRecovery((current) => ({ ...current, [selectedName]: text }))}
              onClearRetainedPayload={() => setPayloadRecovery((current) => {
                if (!(selectedName in current)) return current
                const next = { ...current }
                delete next[selectedName]
                return next
              })}
              folderPickerPreview={Boolean(fixtureStore)}
              chooseDirectory={chooseDirectory}
              checkRegex={checkRegex}
            />
          ) : (
            <EmptyState group={currentGroup!} onCreate={() => openCreate(screen)} />
          )}
        </fieldset>
      </main>

      {isNarrow && mobileNavOpen && <button type="button" className="mobile-nav-backdrop" tabIndex={-1} aria-label="Close navigation" onClick={() => setMobileNavOpen(false)} />}

      {deleteOpen && isActionGroup(screen) && <DeleteDialog actionNoun={currentGroup!.shortLabel} name={actionDisplayName(selectedName, currentAction)} storedName={selectedName} fixtureBacked={Boolean(fixtureStore)} references={inboundReferences(snapshot, selectedName)} onClose={() => setDeleteOpen(false)} onDelete={() => void deleteAction(screen)} busy={lifecycleStatus === 'saving'} />}
      {navPrompt && <NavigationDialog target={navPrompt.label} onClose={() => setNavPrompt(null)} onDiscard={discardAndNavigate} />}
    </div>
    </PreviewModeContext.Provider>
  )
}

function LegacyMigrationBanner({ snapshot, status, error, canUpdate, onUpdate }: { snapshot: ConfigSnapshot; status: 'idle' | 'updating' | 'updated' | 'error'; error: string; canUpdate: boolean; onUpdate: () => void }) {
  const [copyFeedback, setCopyFeedback] = useState('')
  const command = 'macrowhisper --update-config'
  const copyCommand = async () => {
    try {
      if (!navigator.clipboard?.writeText) throw new Error('Clipboard access is unavailable.')
      await navigator.clipboard.writeText(command)
      setCopyFeedback('Update command copied.')
    } catch (copyError) {
      setCopyFeedback(copyError instanceof Error ? copyError.message : 'The update command could not be copied.')
    }
  }
  const updating = status === 'updating'
  return <section className="inline-banner legacy-migration-banner" role="alert" aria-labelledby="legacy-migration-title" aria-describedby="legacy-migration-description">
    <ExclamationTriangleIcon aria-hidden="true" />
    <div className="legacy-migration-copy">
      <h2 id="legacy-migration-title">Update required before editing</h2>
      <p id="legacy-migration-description">This v1/v2 configuration is running in compatibility mode, so the editor is read-only. Update it to version 3 to use the workspace. Macrowhisper saves one backup per format upgrade beside <code>{snapshot.path.split('/').filter(Boolean).pop() || 'your configuration file'}</code>. Updating now leaves your automatic update setting unchanged.</p>
      {error && <span className="legacy-migration-error" role="status">{error}</span>}
      <div className="legacy-migration-actions">
        <button type="button" className="primary-button compact" onClick={onUpdate} disabled={!canUpdate || updating}>{updating ? 'Updating to version 3…' : 'Update to version 3'}</button>
        <button type="button" className="quiet-button compact" onClick={() => void copyCommand()} disabled={updating}><CopyIcon aria-hidden="true" /> Copy update command</button>
      </div>
      {status === 'error' && <span className="legacy-migration-help">You can also run <code>{command}</code> in Terminal, then return here to refresh.</span>}
      {copyFeedback && <span className="legacy-migration-feedback" role="status">{copyFeedback}</span>}
    </div>
  </section>
}

function DiskBanner({ snapshot, hasDrafts }: { snapshot: ConfigSnapshot; hasDrafts: boolean }) {
  if (snapshot.disk.status === 'unavailable' && snapshot.runtime.status === 'disconnected') {
    return <div className="inline-banner error" role="alert"><ExclamationTriangleIcon aria-hidden="true" /><div>
      <strong>Editor not connected</strong>
      <span>{snapshot.runtime.message}</span>
      <span>Run <code>macrowhisper --editor</code> (<code>-e</code>) to open a fresh session, or <code>macrowhisper --editor url</code> (<code>-eu</code>) to copy a link for another browser.</span>
      {hasDrafts && <span>Unsaved changes are in this tab. Copy or reapply them before closing it.</span>}
    </div></div>
  }
  const title = snapshot.disk.status === 'invalid' ? 'Configuration needs attention' : snapshot.disk.status === 'empty' ? 'Configuration file is empty' : 'Configuration unavailable'
  return <div className="inline-banner error"><ExclamationTriangleIcon aria-hidden="true" /><div><strong>{title}</strong><span>{snapshot.disk.message}</span></div></div>
}

interface DefaultsScreenProps {
  snapshot: ConfigSnapshot
  valueFor: (path: string[]) => FieldValue
  drafts: Record<string, DraftEntry>
  textHandlers: (path: string[]) => { value: string; onChange: (event: ChangeEvent<HTMLInputElement | HTMLTextAreaElement>) => void; onBlur: (event: FocusEvent<HTMLInputElement | HTMLTextAreaElement>) => void }
  setDraftValue: (path: string[], value: FieldValue) => void
  commitField: (path: string[], value: FieldValue) => Promise<boolean>
  revertField: (path: string[]) => void
  retryField: (path: string[]) => void
  resyncField: (path: string[]) => void
  folderPickerPreview: boolean
  chooseDirectory?: (purpose: FolderPickerPurpose) => Promise<string | null>
}

function DefaultsScreen({ snapshot, valueFor, drafts, textHandlers, setDraftValue, commitField, revertField, retryField, resyncField, folderPickerPreview, chooseDirectory }: DefaultsScreenProps) {
  const [openSection, setOpenSection] = useState<string | null>(null)
  const sectionProps = (section: { key: string; label: string; description: string; fields: string[] }) => ({
    section,
    open: openSection === section.key,
    onToggle: (nextOpen: boolean) => setOpenSection((current) => {
      if (nextOpen) return section.key
      return current === section.key ? null : current
    }),
  })
  return (
    <div className="screen-content defaults-screen">
      <div className="screen-intro">
        <div><h1 tabIndex={-1}>Defaults</h1><p className="screen-description">Set shared behavior here. The fallback in the header runs when no trigger matches. Actions can override some settings. Built-in marks Macrowhisper’s original value.</p></div>
      </div>
      <div className="defaults-accordion">
        {defaultFieldGroups.map((section) => <DefaultSection key={section.key} {...sectionProps(section)} snapshot={snapshot} valueFor={valueFor} drafts={drafts} textHandlers={textHandlers} setDraftValue={setDraftValue} commitField={commitField} revertField={revertField} retryField={retryField} resyncField={resyncField} folderPickerPreview={folderPickerPreview} chooseDirectory={chooseDirectory} />)}
      </div>
    </div>
  )
}

interface DefaultSectionProps extends DefaultsScreenProps {
  section: { key: string; label: string; description: string; fields: string[] }
  open: boolean
  onToggle: (open: boolean) => void
}

function DefaultSection({ section, open, onToggle, snapshot, valueFor, drafts, textHandlers, setDraftValue, commitField, revertField, retryField, resyncField, folderPickerPreview, chooseDirectory }: DefaultSectionProps) {
  const summary = defaultSectionSummary(section.key, snapshot, valueFor)
  const layout = defaultFieldLayouts[section.key]
  const renderField = (field: string) => <DefaultField key={field} field={field} snapshot={snapshot} valueFor={valueFor} drafts={drafts} textHandlers={textHandlers} setDraftValue={setDraftValue} commitField={commitField} revertField={revertField} retryField={retryField} resyncField={resyncField} folderPickerPreview={folderPickerPreview} chooseDirectory={chooseDirectory} />
  return (
    <section className="settings-section">
      <Disclosure title={section.label} subtitle="" meta={summary} open={open} onToggle={onToggle} variant="defaults">
        {section.description && <p className="defaults-section-description">{section.description}</p>}
        <div className={layout ? 'field-list default-field-groups' : 'field-list'}>
          {layout ? layout.map((group) => {
            const headingId = `defaults-${section.key}-${group.key}`
            return <div className="default-field-group" role="group" aria-labelledby={headingId} key={group.key}><div className="default-field-group-heading"><h3 id={headingId}>{group.label}</h3><p>{group.description}</p></div><div className="default-field-group-fields">{group.fields.map(renderField)}</div></div>
          }) : section.fields.map(renderField)}
        </div>
      </Disclosure>
    </section>
  )
}

function FolderIcon() {
  return <svg viewBox="0 0 15 15" aria-hidden="true"><path fill="currentColor" d="M1.5 2.5A1.5 1.5 0 0 1 3 1h2.1c.4 0 .8.16 1.08.44L7.74 3H12a1.5 1.5 0 0 1 1.5 1.5v6A1.5 1.5 0 0 1 12 12H3a1.5 1.5 0 0 1-1.5-1.5v-8Zm1 1.5v6.5c0 .28.22.5.5.5h9a.5.5 0 0 0 .5-.5v-6a.5.5 0 0 0-.5-.5H7.53c-.4 0-.78-.16-1.06-.44L4.9 2H3a.5.5 0 0 0-.5.5V4Z" /></svg>
}

function FolderPathControl({ label, blurActionKey, children, chooseFolder, onSelected }: { label: string; blurActionKey?: string; children: ReactNode; chooseFolder?: () => Promise<string | null>; onSelected?: (path: string) => void }) {
  const [previewOpen, setPreviewOpen] = useState(false)
  const [choosing, setChoosing] = useState(false)
  const [pickerError, setPickerError] = useState('')
  const errorId = `folder-picker-${label.replace(/[^a-z0-9]+/gi, '-').toLowerCase()}-error`
  const choose = async () => {
    if (!chooseFolder) {
      setPreviewOpen(true)
      return
    }
    setChoosing(true)
    setPickerError('')
    try {
      const path = await chooseFolder()
      if (path) onSelected?.(path)
    } catch (error) {
      setPickerError(error instanceof Error ? error.message : 'The folder picker could not be opened. Try again, or type the path.')
    } finally {
      setChoosing(false)
    }
  }
  return <>
    <div className="path-control">
      {children}
      <button type="button" className="quiet-button path-choose-button" aria-label={`Choose ${label}`} aria-haspopup={chooseFolder ? undefined : 'dialog'} aria-expanded={chooseFolder ? undefined : previewOpen} aria-describedby={pickerError ? errorId : undefined} disabled={choosing} data-field-blur-action={blurActionKey} onClick={() => void choose()}><FolderIcon /> {choosing ? 'Choosing…' : 'Choose…'}</button>
    </div>
    {pickerError && <p id={errorId} className="path-picker-error" role="alert">{pickerError}</p>}
    {previewOpen && <FolderChooserPreviewDialog label={label} onClose={() => setPreviewOpen(false)} />}
  </>
}

function NullableTextControl({
  editing,
  kind,
  controlId,
  value,
  onChoice,
  onText,
  onBlur,
  ariaLabel,
  errorId,
  revertKey,
  collapseDefault = false,
  pending = false,
  inheritedValue,
  folderPickerPreview = false,
  chooseDirectory,
}: {
  editing: boolean
  kind: 'icon' | 'moveTo'
  controlId: string
  value: FieldValue
  onChoice: (value: FieldValue) => void
  onText: (value: string) => void
  onBlur: (value: string) => void
  ariaLabel: string
  errorId?: string
  revertKey?: string
  collapseDefault?: boolean
  pending?: boolean
  inheritedValue?: Scalar
  folderPickerPreview?: boolean
  chooseDirectory?: (purpose: FolderPickerPurpose) => Promise<string | null>
}) {
  const isMove = kind === 'moveTo'
  const isCustomValue = typeof value === 'string' && value !== '' && (!isMove || value !== '.delete')
  const inheritedText = typeof inheritedValue === 'string' ? inheritedValue : ''
  const inheritedMode = isMove && inheritedText === '.delete' ? 'delete' : inheritedText === '' ? 'empty' : 'custom'
  const [customOpen, setCustomOpen] = useState(isCustomValue)
  useEffect(() => {
    // Clearing a draft keeps the input focused. Replaying a saved value
    // switches the mode back to the corresponding built-in choice.
    if (!editing) setCustomOpen(isCustomValue)
  }, [editing, isCustomValue])
  const mode = customOpen || isCustomValue ? 'custom' : isMove && value === '.delete' ? 'delete' : collapseDefault ? 'empty' : pending ? 'pending' : 'empty'
  const inputId = `${controlId}-custom-value`
  const builtInActive = collapseDefault && mode === 'empty'
  const builtInDescriptionId = `${kind}-built-in-description`
  return (
    <div className={`nullable-control nullable-control-${kind}`}>
      <div className={`select-control-wrapper nullable-select-control${builtInActive ? ' has-built-in-pill' : ''}`}>
        <select id={controlId} aria-label={`${ariaLabel} mode`} aria-describedby={builtInActive ? builtInDescriptionId : undefined} value={mode} onChange={(event) => {
          const next = event.target.value
          if (next === 'empty') {
            setCustomOpen(false)
            onChoice('')
          } else if (next === 'delete') {
            setCustomOpen(false)
            onChoice('.delete')
          } else {
            setCustomOpen(true)
            if (!collapseDefault && inheritedMode === 'custom') onChoice(inheritedText)
          }
        }}>
          {collapseDefault ? <>
            <optgroup label="Built-in value"><option value="empty">{isMove ? 'Keep recording' : 'No icon'}</option></optgroup>
            <hr />
            <optgroup label="Explicit values">{isMove && <option value="delete">Delete recording</option>}<option value="custom">Custom</option></optgroup>
          </> : <>
            {pending && <option value="pending" disabled>Choose value…</option>}
            <option value="empty">{currentDefaultLabel(isMove ? 'Keep recording' : 'No icon', inheritedMode === 'empty')}</option>
            {isMove && <option value="delete">{currentDefaultLabel('Delete recording', inheritedMode === 'delete')}</option>}
            <option value="custom">{currentDefaultLabel('Custom', inheritedMode === 'custom')}</option>
          </>}
        </select>
        {builtInActive && <BuiltInPill id={builtInDescriptionId} />}
      </div>
      {mode === 'custom' && (isMove && (folderPickerPreview || chooseDirectory) ? <FolderPathControl label="recording destination" blurActionKey={revertKey} chooseFolder={chooseDirectory ? () => chooseDirectory('moveTo') : undefined} onSelected={(path) => onChoice(path)}><input
        id={inputId}
        value={displayValue(value) === '.delete' ? '' : displayValue(value)}
        onChange={(event) => onText(event.target.value)}
        onBlur={(event) => { if (!revertKey || !isFieldBlurActionTarget(event.relatedTarget, revertKey)) onBlur(event.target.value) }}
        aria-label="Recording folder path"
        aria-describedby={errorId}
        placeholder="~/Documents/processed-recordings"
      /></FolderPathControl> : <input
        id={inputId}
        value={displayValue(value) === '.delete' ? '' : displayValue(value)}
        onChange={(event) => onText(event.target.value)}
        onBlur={(event) => { if (!revertKey || !isFieldBlurActionTarget(event.relatedTarget, revertKey)) onBlur(event.target.value) }}
        aria-label={isMove ? 'Recording folder path' : 'Custom icon'}
        aria-describedby={errorId}
        placeholder={isMove ? '~/Documents/processed-recordings' : 'Optional symbol'}
      />)}
    </div>
  )
}

function DefaultField({ field, snapshot, valueFor, drafts, textHandlers, setDraftValue, commitField, revertField, retryField, resyncField, folderPickerPreview, chooseDirectory }: { field: string } & DefaultsScreenProps) {
  const path = ['defaults', field]
  const entry = drafts[pathKey(path)]
  const meta = defaultFieldLabels[field]
  const value = valueFor(path)
  const saveProps = { onRevert: () => revertField(path), onRetry: () => retryField(path), onResync: () => resyncField(path), errorId: fieldErrorId(path) }
  const onChoice = (next: FieldValue) => void commitField(path, next)

  if (field === 'activeAction' || field === 'nextAction') {
    const options = actionOptions(snapshot)
    const rootReferenceValue = value === null || value === undefined || value === '' ? EMPTY_CHOICE : displayValue(value)
    const emptyChoiceLabel = field === 'activeAction' ? 'No fallback' : 'No next action'
    const actionChoices = options
    const builtInChoiceValue = field === 'activeAction' ? displayValue(schemaDefault('activeAction')) : EMPTY_CHOICE
    const configuredChoices = actionChoices.filter((option) => option.value !== builtInChoiceValue)
    const selectedOption = actionChoices.find((option) => option.value === rootReferenceValue)
    const builtInActive = field === 'nextAction' ? rootReferenceValue === EMPTY_CHOICE : selectedOption?.value === builtInChoiceValue
    const builtInDescriptionId = `${field}-built-in-description`
    const descriptionIds = [entry?.error ? fieldErrorId(path) : '', builtInActive ? builtInDescriptionId : ''].filter(Boolean).join(' ') || undefined
    const pickerOptions: ActionPickerOption[] = field === 'activeAction'
      ? fallbackActionOptions(snapshot)
      : [
        { value: EMPTY_CHOICE, label: emptyChoiceLabel, detail: 'Built-in', previewDetail: '', group: 'Built-in value', keywords: 'none stop chain' },
        ...configuredChoices.map((option) => ({ ...option, group: 'Actions' })),
      ]
    return <SettingRow label={meta.label} description={meta.description} state={<FieldState entry={entry} {...saveProps} />} controlId={field}><div className={`select-control-wrapper select-metadata-stack${builtInActive ? ' has-built-in-pill' : ''}`}><ActionPicker id={field} label={meta.label} describedBy={descriptionIds} value={rootReferenceValue} options={pickerOptions} onChange={(selectedValue) => {
      const next = selectedValue === EMPTY_CHOICE ? '' : selectedValue
      onChoice(next)
    }} />{builtInActive && <BuiltInPill id={builtInDescriptionId} />}</div></SettingRow>
  }

  if (field === 'icon' || field === 'moveTo') {
    return <SettingRow label={meta.label} description={meta.description} state={<FieldState entry={entry} {...saveProps} />} controlId={field}><NullableTextControl editing={Boolean(entry && entry.status !== 'saved')} kind={field} controlId={field} value={value} onChoice={onChoice} onText={(next) => setDraftValue(path, next)} onBlur={(next) => { if (entry?.status === 'dirty' || next !== displayValue(readPath(snapshot, path))) void commitField(path, next) }} ariaLabel={meta.label} errorId={fieldErrorId(path)} revertKey={pathKey(path)} collapseDefault folderPickerPreview={folderPickerPreview} chooseDirectory={chooseDirectory} /></SettingRow>
  }

  if (field === 'watch' || field === 'clipboardIgnore' || field === 'bypassModes') {
    const props = textHandlers(path)
    const useBuiltIn = shouldRestoreBuiltIn(field, value) ? <button type="button" className="text-button" data-field-blur-action={pathKey(path)} onPointerDown={(event) => event.preventDefault()} onClick={() => onChoice(null)}>Use built-in</button> : null
    const descriptionIds = [`${field}-description`, entry?.error ? fieldErrorId(path) : ''].filter(Boolean).join(' ')
    const placeholder = field === 'watch' ? '~/superwhisper' : field === 'clipboardIgnore' ? 'Arc|Bitwarden|com.apple.passwords' : 'dictation|raw'
    const input = <input id={field} {...props} aria-label={meta.label} aria-describedby={descriptionIds} placeholder={placeholder} />
    return <SettingRow label={meta.label} description={meta.description} state={<FieldState entry={entry} {...saveProps} />} utility={useBuiltIn} controlId={field}><div className="setting-input-stack">{field === 'watch' && (folderPickerPreview || chooseDirectory) ? <FolderPathControl label="Superwhisper folder" blurActionKey={pathKey(path)} chooseFolder={chooseDirectory ? () => chooseDirectory('watch') : undefined} onSelected={(selectedPath) => void commitField(path, selectedPath)}>{input}</FolderPathControl> : input}</div></SettingRow>
  }

  if (field === 'history' || field === 'actionDelay' || field === 'returnDelay' || field === 'restoreClipboardDelay' || field === 'clipboardAttachmentsPasteDelay' || field === 'scheduledActionTimeout' || field === 'scriptWaitTimeout' || field === 'clipboardBuffer') {
    const props = textHandlers(path)
    const useBuiltIn = shouldRestoreBuiltIn(field, value) ? <button type="button" className="text-button" data-field-blur-action={pathKey(path)} onPointerDown={(event) => event.preventDefault()} onClick={() => onChoice(null)}>Use built-in</button> : null
    const helpId = `${field}-number-help`
    return <SettingRow label={meta.label} description={meta.description} state={<FieldState entry={entry} {...saveProps} showError={false} />} utility={useBuiltIn} controlId={field}><div className="setting-input-stack"><div className="input-with-unit"><input id={field} {...props} aria-label={meta.label} aria-describedby={entry?.error ? helpId : undefined} aria-invalid={Boolean(entry?.error)} inputMode="decimal" type="text" placeholder={field === 'history' ? 'Keep forever' : numberDefaultText(field)} /><span>{numberUnits[field]}</span></div>{entry?.error && <span id={helpId} className="numeric-field-error" role="alert">{entry.error}</span>}</div></SettingRow>
  }

  if (booleanFields.has(field)) {
    const builtIn = schemaDefault(field) === true
    const selected = value === null || value === undefined ? (builtIn ? 'on' : 'off') : value ? 'on' : 'off'
    const builtInValue = builtIn ? 'on' : 'off'
    const alternativeValue = builtIn ? 'off' : 'on'
    const builtInActive = selected === builtInValue
    const builtInDescriptionId = `${field}-built-in-description`
    const descriptionIds = [entry?.error ? fieldErrorId(path) : '', builtInActive ? builtInDescriptionId : ''].filter(Boolean).join(' ') || undefined
    return <SettingRow label={meta.label} description={meta.description} state={<FieldState entry={entry} {...saveProps} />} controlId={field}><div className={`select-control-wrapper select-metadata-stack${builtInActive ? ' has-built-in-pill' : ''}`}><select id={field} aria-describedby={descriptionIds} aria-label={meta.label} value={selected} onChange={(event) => onChoice(event.target.value === 'on')}><optgroup label="Built-in value"><option value={builtInValue}>{booleanText(field, builtIn)}</option></optgroup><hr /><optgroup label="Explicit values"><option value={alternativeValue}>{booleanText(field, !builtIn)}</option></optgroup></select>{builtInActive && <BuiltInPill id={builtInDescriptionId} />}</div></SettingRow>
  }

  return null
}

function SettingRow({ label, description, state, utility, children, controlId }: { label: string; description: string; state?: ReactNode; utility?: ReactNode; children: ReactNode; controlId?: string }) {
  return <div className="setting-row"><div className="setting-copy"><div className="setting-label"><label htmlFor={controlId}>{label}</label></div><p id={controlId ? `${controlId}-description` : undefined}>{description}</p></div><div className="setting-utility"><div className="setting-utility-state">{state}</div><div className="setting-utility-action">{utility}</div></div><div className="setting-control">{children}</div></div>
}

function BuiltInPill({ id }: { id: string }) {
  return <span id={id} className="built-in-pill">Built-in</span>
}

interface SidebarActionResult {
  group: ActionGroup
  name: string
  groupDefinition: GroupDefinition
  action: ActionConfig
  rank: number
}

type SidebarDestination =
  | { kind: 'defaults'; label: 'Defaults'; detail: 'Workspace'; rank: number }
  | { kind: 'group'; groupDefinition: GroupDefinition; detail: string; rank: number }
  | { kind: 'create'; group: ActionGroup; label: string; detail: 'Create action'; rank: number }
  | ({ kind: 'action' } & SidebarActionResult)

interface SidebarActionSearchProps {
  scope?: GroupDefinition
  query: string
  setQuery: (value: string) => void
  results: SidebarActionResult[]
  destinations: SidebarDestination[]
  activeIndex: number
  setActiveIndex: (index: number) => void
  onSelect: (group: ActionGroup, name: string) => void
  onSelectDestination: (destination: SidebarDestination) => void
  onExitSearch: () => void
  inputRef: React.RefObject<HTMLInputElement | null>
}

function sidebarActionSearchRank(name: string, group: GroupDefinition, action: ActionConfig, query: string, scoped: boolean): number {
  const normalizedName = name.toLocaleLowerCase()
  const template = payloadDetail(group.id, action.action)
  const words = `${name} ${scoped ? '' : `${group.label} ${group.shortLabel}`} ${template}`.toLocaleLowerCase()
  if (normalizedName === query) return 0
  if (normalizedName.startsWith(query)) return 1
  if (words.split(/\s+/).some((word) => word.startsWith(query))) return 2
  if (words.includes(query)) return 3
  return -1
}

function findSidebarActions(snapshot: ConfigSnapshot, query: string, scope: ActionGroup | null): SidebarActionResult[] {
  const normalized = query.trim().toLocaleLowerCase()
  if (!normalized) return []
  return getAllActionNames(snapshot)
    .filter((item) => !scope || item.group === scope)
    .map((item) => {
      const group = groupById.get(item.group)!
      const action = snapshot[item.group][item.name]
      return { ...item, groupDefinition: group, action, rank: sidebarActionSearchRank(item.name, group, action, normalized, Boolean(scope)) }
    })
    .filter((item) => item.rank >= 0)
    .sort((left, right) => left.rank - right.rank || left.name.localeCompare(right.name) || left.group.localeCompare(right.group))
}

function sidebarDestinationRank(label: string, keywords: string, query: string): number {
  const normalizedLabel = label.toLocaleLowerCase()
  const words = `${label} ${keywords}`.toLocaleLowerCase()
  if (normalizedLabel === query) return 0
  if (normalizedLabel.startsWith(query)) return 1
  if (words.split(/\s+/).some((word) => word.startsWith(query))) return 2
  if (words.includes(query)) return 3
  return -1
}

function findSidebarDestinations(snapshot: ConfigSnapshot, query: string, actions: SidebarActionResult[]): SidebarDestination[] {
  const normalized = query.trim().toLocaleLowerCase()
  if (!normalized) {
    return [
      { kind: 'defaults', label: 'Defaults', detail: 'Workspace', rank: 0 },
      ...groups.map((groupDefinition) => {
        const count = Object.keys(snapshot[groupDefinition.id]).length
        return { kind: 'group' as const, groupDefinition, detail: `${count} ${count === 1 ? 'action' : 'actions'}`, rank: 0 }
      }),
    ]
  }

  const defaultsRank = sidebarDestinationRank('Defaults', 'workspace settings', normalized)
  const matchingGroups = groups.flatMap((groupDefinition) => {
    const rank = sidebarDestinationRank(groupDefinition.label, `${groupDefinition.shortLabel} actions`, normalized)
    const count = Object.keys(snapshot[groupDefinition.id]).length
    return rank < 0 ? [] : [{ kind: 'group' as const, groupDefinition, detail: `${count} ${count === 1 ? 'action' : 'actions'}`, rank }]
  })
  const matchingActions = actions.map((action) => ({ kind: 'action' as const, ...action }))
  const matchingCreates = isLegacySnapshot(snapshot) ? [] : groups.flatMap(({ id: group, shortLabel, label: plural }) => {
    const label = `New ${shortLabel}`
    const detail = 'Create action' as const
    const keywords = `create ${shortLabel} ${plural}`.toLowerCase()
    const rank = sidebarDestinationRank(label, keywords, normalized)
    return rank < 0 ? [] : [{ kind: 'create' as const, group, label, detail, rank }]
  })
  return [
    ...(defaultsRank < 0 ? [] : [{ kind: 'defaults' as const, label: 'Defaults' as const, detail: 'Workspace' as const, rank: defaultsRank }]),
    ...matchingGroups,
    ...matchingActions,
    ...matchingCreates,
  ].sort((left, right) => left.rank - right.rank
    || (left.kind === 'group' ? 0 : left.kind === 'defaults' ? 1 : left.kind === 'create' ? 2 : 3) - (right.kind === 'group' ? 0 : right.kind === 'defaults' ? 1 : right.kind === 'create' ? 2 : 3)
    || destinationLabel(left).localeCompare(destinationLabel(right)))
}

function destinationLabel(destination: SidebarDestination): string {
  return destination.kind === 'action' ? destination.name : destination.kind === 'group' ? destination.groupDefinition.label : destination.label
}

function SidebarActionSearch({ scope, query, setQuery, results, destinations, activeIndex, setActiveIndex, onSelect, onSelectDestination, onExitSearch, inputRef }: SidebarActionSearchProps) {
  const normalized = query.trim()
  const listboxId = scope ? `action-search-results-${scope.id}` : 'global-action-search-results'
  const choices = scope ? results.map((result) => ({ kind: 'action' as const, ...result })) : destinations
  const activeOptionId = scope && normalized && activeIndex >= 0 && choices[activeIndex] ? `${listboxId}-${activeIndex}` : undefined
  const choose = (index: number) => {
    const choice = choices[index]
    if (!choice) return
    if (choice.kind === 'action') onSelect(choice.group, choice.name)
    else onSelectDestination(choice)
  }
  const exitOrClearSearch = (event: ReactKeyboardEvent<HTMLElement>) => {
    event.preventDefault()
    event.stopPropagation()
    if (normalized) {
      setQuery('')
      setActiveIndex(-1)
      inputRef.current?.focus()
      return
    }
    onExitSearch()
    inputRef.current?.blur()
  }
  const onKeyDown = (event: ReactKeyboardEvent<HTMLInputElement>) => {
    if (event.key === 'Escape') {
      exitOrClearSearch(event)
      return
    }
    if (!normalized && ['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) {
      const sidebar = inputRef.current?.closest('aside')
      const container = scope
        ? sidebar?.querySelector<HTMLElement>('.action-list')
        : sidebar?.querySelector<HTMLElement>('.sidebar-nav')
      const options = scope
        ? Array.from(container?.querySelectorAll<HTMLButtonElement>('[data-action-list-destination="true"]:not(:disabled)') ?? [])
        : Array.from(container?.querySelectorAll<HTMLButtonElement>('button[data-sidebar-destination]') ?? [])
      if (options.length === 0) return
      const next = event.key === 'Home' || event.key === 'ArrowDown' ? 0 : options.length - 1
      event.preventDefault()
      options[next]?.focus()
      return
    }
    if (!scope && normalized && ['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) {
      const sidebar = inputRef.current?.closest('aside')
      const options = Array.from(sidebar?.querySelectorAll<HTMLButtonElement>('.sidebar-nav button[data-search-match="true"]') ?? [])
      if (options.length === 0) return
      const next = event.key === 'Home' || event.key === 'ArrowDown' ? 0 : options.length - 1
      event.preventDefault()
      options[next]?.focus()
      return
    }
    if (choices.length === 0) return
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault()
      const next = activeIndex < 0
        ? (event.key === 'ArrowDown' ? 0 : choices.length - 1)
        : (activeIndex + (event.key === 'ArrowDown' ? 1 : -1) + choices.length) % choices.length
      setActiveIndex(next)
      return
    }
    if (event.key === 'Home' || event.key === 'End') {
      event.preventDefault()
      setActiveIndex(event.key === 'Home' ? 0 : choices.length - 1)
      return
    }
    if (event.key === 'Enter') {
      event.preventDefault()
      choose(activeIndex < 0 ? 0 : activeIndex)
    }
  }

  return <>
    <label className="global-action-search"><MagnifyingGlassIcon aria-hidden="true" /><span className="sr-only">{scope ? `Search ${scope.label}` : 'Search all actions'}</span><input ref={inputRef} role="combobox" aria-autocomplete="list" aria-expanded={Boolean(normalized)} aria-controls={normalized ? listboxId : undefined} aria-activedescendant={activeOptionId} value={query} onChange={(event) => setQuery(event.target.value)} onKeyDown={onKeyDown} placeholder={scope ? `Search ${scope.label}` : 'Search all actions'} /></label>
  </>
}

function PinnedActionList({ pins, snapshot, screen, selectedName, matchingDestinations, onSelect, onRequestDelete }: {
  pins: PinnedActionRef[]
  snapshot: ConfigSnapshot
  screen: Screen
  selectedName: string
  matchingDestinations: SidebarDestination[]
  onSelect: (group: ActionGroup, name: string) => void
  onRequestDelete: (group: ActionGroup, name: string) => void
}) {
  const available = pins.flatMap((pin) => {
    const action = snapshot[pin.group][pin.name]
    const group = groupById.get(pin.group)
    return action && group ? [{ ...pin, action, groupDefinition: group }] : []
  })
  if (available.length === 0) return null
  return <>
    <div className="nav-label nav-label-spaced">Pinned</div>
    {available.map((pin) => {
      const searchIndex = matchingDestinations.findIndex((destination) => destination.kind === 'action' && destination.group === pin.group && destination.name === pin.name)
      const isCurrent = screen === pin.group && selectedName === pin.name
      const detail = payloadDetail(pin.group, pin.action.action, 'pin')
      return <button type="button" key={`${pin.group}:${pin.name}`} data-sidebar-destination="action" data-action-group={pin.group} data-action-name={pin.name} data-search-match={searchIndex >= 0 ? 'true' : undefined} className={isCurrent ? 'nav-item pinned-nav-item is-active' : 'nav-item pinned-nav-item'} aria-current={isCurrent ? 'page' : undefined} onKeyDown={(event) => {
        if (event.key === 'Delete' || event.key === 'Backspace') {
          event.preventDefault()
          onRequestDelete(pin.group, pin.name)
        }
      }} onClick={() => onSelect(pin.group, pin.name)}>
        {pin.action.icon || pin.groupDefinition.icon}
        <span className="pinned-nav-copy"><strong>{pin.name}</strong><small>{[pin.groupDefinition.shortLabel, detail].filter(Boolean).join(' · ')}</small></span>
      </button>
    })}
  </>
}

function SidebarSearchDestinations({ query, destinations, pins, screen, selectedName, onSelect, onRequestDelete }: {
  query: string
  destinations: SidebarDestination[]
  pins: PinnedActionRef[]
  screen: Screen
  selectedName: string
  onSelect: (destination: SidebarDestination) => void
  onRequestDelete: (group: ActionGroup, name: string) => void
}) {
  const matches = destinations.flatMap((destination, index) => {
    if (destination.kind === 'defaults') return []
    if (destination.kind === 'action' && pins.some((pin) => pin.group === destination.group && pin.name === destination.name)) return []
    return [{ destination, index }]
  })
  const omittedMatch = matches.length !== destinations.length
  return <div id="global-action-search-results" className="sidebar-search-results" role="listbox" aria-label="Matching destinations">
    {matches.map(({ destination, index }) => {
      const isCurrent = destination.kind === 'group'
        ? screen === destination.groupDefinition.id
        : destination.kind === 'action' && screen === destination.group && selectedName === destination.name
      const label = destination.kind === 'group' ? destination.groupDefinition.label : destination.kind === 'action' ? destination.name : destination.label
      const detail = destination.kind === 'group' ? '' : destination.kind === 'create' ? destination.detail
        : [destination.groupDefinition.shortLabel, payloadDetail(destination.group, destination.action.action)].filter(Boolean).join(' · ')
      const icon = destination.kind === 'group'
        ? destination.groupDefinition.icon
        : destination.kind === 'create'
          ? <PlusIcon aria-hidden="true" />
          : destination.action.icon || destination.groupDefinition.icon
      const actionGroup = destination.kind === 'group' ? destination.groupDefinition.id : destination.kind === 'action' ? destination.group : destination.kind === 'create' ? destination.group : undefined
      const key = destination.kind === 'group' ? `group:${destination.groupDefinition.id}` : destination.kind === 'action' ? `action:${destination.group}:${destination.name}` : `create:${destination.group}`
      return <button id={`global-action-search-results-${index}`} type="button" role="option" aria-selected="false" aria-current={isCurrent ? 'page' : undefined} data-sidebar-destination={destination.kind} data-action-group={actionGroup} data-action-name={destination.kind === 'action' ? destination.name : undefined} data-search-match="true" className={`nav-item sidebar-search-result${isCurrent ? ' is-active' : ''}`} key={key} onKeyDown={(event) => { if ((event.key === 'Delete' || event.key === 'Backspace') && destination.kind === 'action') { event.preventDefault(); onRequestDelete(destination.group, destination.name) } }} onClick={() => onSelect(destination)}>
        {icon}<span className="sidebar-search-result-copy"><strong>{label}</strong>{detail && <small>{detail}</small>}</span>
        {destination.kind === 'group' && <span className="nav-count">{destination.detail.split(' ')[0]}</span>}
      </button>
    })}
    {matches.length === 0 && <div className="sidebar-search-empty">{omittedMatch ? 'Matching destinations are shown above.' : `No matches for “${query.trim()}”`}</div>}
  </div>
}

interface ActionListProps {
  group: GroupDefinition
  snapshot: ConfigSnapshot
  selectedName: string
  query: string
  matchedNames: string[]
  activeSearchIndex: number
  onSearchActiveIndexChange: (index: number) => void
  onBack: () => void
  onSelect: (name: string) => void
  onRequestDelete: (name: string) => void
  onClearSearch: () => void
  onCreate: () => void
  onCreateFromSearch: () => void
  createOpen: boolean
  duplicateOpen: boolean
  createName: string
  setCreateName: (value: string) => void
  onSubmitCreate: () => void
  onCancelCreate: () => void
  lifecycleError: string
  lifecycleStatus: 'idle' | 'saving' | 'saved'
  readOnly?: boolean
}

function ActionList({ group, snapshot, selectedName, query, matchedNames, activeSearchIndex, onSearchActiveIndexChange, onBack, onSelect, onRequestDelete, onClearSearch, onCreate, onCreateFromSearch, createOpen, duplicateOpen, createName, setCreateName, onSubmitCreate, onCancelCreate, lifecycleError, lifecycleStatus, readOnly = false }: ActionListProps) {
  const actions = snapshot[group.id]
  const filtering = Boolean(query.trim())
  const names = filtering ? matchedNames : Object.keys(actions).sort((left, right) => left.localeCompare(right))
  const conflictingAction = filtering && names.length === 0
    ? getAllActionNames(snapshot).find((item) => item.name === query.trim())
    : undefined
  const actionNoun = group.shortLabel
  const onNavigationKeyDown = (event: ReactKeyboardEvent<HTMLElement>) => {
    if (event.key === 'Escape' && filtering) {
      event.preventDefault()
      onClearSearch()
      return
    }
    if (event.key === 'Delete' || event.key === 'Backspace') {
      const option = (document.activeElement as HTMLElement | null)?.closest<HTMLButtonElement>('[role="option"]')
      if (!option || !event.currentTarget.contains(option)) return
      event.preventDefault()
      const name = option.dataset.actionName
      if (name && !readOnly) onRequestDelete(name)
      return
    }
    if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return
    const target = event.target
    if (target instanceof HTMLElement && target.closest('input, textarea, select, [contenteditable="true"]')) return
    const destinations = Array.from(event.currentTarget.querySelectorAll<HTMLButtonElement>('[data-action-list-destination="true"]:not(:disabled)'))
    if (destinations.length === 0) return
    event.preventDefault()
    const index = destinations.indexOf(document.activeElement as HTMLButtonElement)
    const nextIndex = event.key === 'Home'
      ? 0
      : event.key === 'End'
        ? destinations.length - 1
        : index < 0
          ? (event.key === 'ArrowDown' ? 0 : destinations.length - 1)
          : (index + (event.key === 'ArrowDown' ? 1 : -1) + destinations.length) % destinations.length
    const nextDestination = destinations[nextIndex]
    nextDestination?.focus()
    const options = destinations.filter((destination) => destination.matches('[role="option"]'))
    onSearchActiveIndexChange(nextDestination?.matches('[role="option"]') ? options.indexOf(nextDestination) : -1)
  }
  return (
    <nav className="action-list" aria-label={`${group.shortLabel} actions`} onKeyDown={onNavigationKeyDown}>
      <button type="button" data-action-list-destination="true" className="context-back-button" aria-keyshortcuts="0" onClick={onBack}><ArrowLeftIcon aria-hidden="true" /> All sections</button>
      <div className="action-list-heading"><div><h1>{group.label}</h1></div><span className="section-count" aria-label={filtering ? `${names.length} of ${Object.keys(actions).length} actions match` : undefined}>{filtering ? `${names.length}/${Object.keys(actions).length}` : Object.keys(actions).length}</span></div>
      <p className="list-description">{group.description}</p>
      {filtering ? <div className="action-list-search-divider" aria-hidden="true" /> : <div className="action-list-tools"><div className="list-action-buttons"><button type="button" data-action-list-destination="true" className="primary-button compact" onClick={onCreate} disabled={readOnly}><PlusIcon aria-hidden="true" /> New {actionNoun}</button></div></div>}
      {(createOpen || duplicateOpen) && <div className="create-panel">
        <strong className="create-panel-title">{duplicateOpen ? `Duplicate ${actionNoun}` : `New ${actionNoun}`}</strong>
        <label>Name<input autoFocus aria-describedby={group.id === 'shortcuts' ? 'shortcut-name-hint' : undefined} value={createName} onChange={(event) => setCreateName(event.target.value)} onKeyDown={(event) => { if (event.key === 'Enter') { event.preventDefault(); onSubmitCreate() } }} placeholder={payloadFields[group.id].exampleName} disabled={readOnly} /></label>
        {group.id === 'shortcuts' && <small id="shortcut-name-hint" className="shortcut-name-hint">Use the exact name of an existing macOS Shortcut.{duplicateOpen && ' This copies the configuration only.'}</small>}
        <div className="panel-actions"><button type="button" className="quiet-button" onClick={onCancelCreate}>Cancel</button><button type="button" className="primary-button compact" onClick={onSubmitCreate} disabled={readOnly || lifecycleStatus === 'saving'}>{lifecycleStatus === 'saving' ? 'Creating…' : duplicateOpen ? 'Duplicate' : `Create ${actionNoun}`}</button></div>
        {lifecycleError && <div className="panel-error" role="alert"><ExclamationTriangleIcon aria-hidden="true" />{lifecycleError}</div>}
      </div>}
      <div id={`action-search-results-${group.id}`} data-action-group={group.id} className="action-items" role="listbox" aria-label={`Available ${group.label}`} tabIndex={-1}>
        {names.map((name, index) => {
          const action = actions[name]
          const detail = actionDisplayDetail(name, action, group.id)
          return (
            <button
              id={filtering ? `action-search-results-${group.id}-${index}` : undefined}
              type="button"
              role="option"
              data-sidebar-destination="action"
              data-action-list-destination="true"
              data-action-group={group.id}
              data-action-name={name}
              aria-selected={filtering ? activeSearchIndex >= 0 && index === activeSearchIndex : name === selectedName}
              aria-current={name === selectedName ? 'page' : undefined}
              className={`action-item${name === selectedName ? ' is-selected' : ''}${filtering && index === activeSearchIndex ? ' is-keyboard-active' : ''}`}
              key={name}
              onClick={() => onSelect(name)}
            >
              <span className="action-item-icon">{action.icon || group.icon}</span>
              <span className="action-item-copy">
                <strong title={name}>{actionDisplayName(name, action)}</strong>
                <small title={detail}>{detail}</small>
              </span>
            </button>
          )
        })}
        {names.length === 0 && <div className="list-empty"><MagnifyingGlassIcon aria-hidden="true" /><span>{filtering ? `No ${group.label} match “${query.trim()}”` : `No ${group.label} yet`}</span>{conflictingAction && <span>That name is already used in {groupById.get(conflictingAction.group)?.label}.</span>}{!filtering && <button type="button" className="text-button" onClick={onCreate} disabled={readOnly}>Create one</button>}{filtering && !conflictingAction && !createOpen && !duplicateOpen && <button type="button" data-action-list-destination="true" className="text-button create-from-search" onClick={onCreateFromSearch} disabled={readOnly}>Create {actionNoun} “{query.trim()}”</button>}</div>}
      </div>
    </nav>
  )
}

interface ActionEditorProps {
  groupId: ActionGroup
  snapshot: ConfigSnapshot
  selectedName: string
  action: ActionConfig
  drafts: Record<string, DraftEntry>
  valueFor: (path: string[]) => FieldValue
  setDraftValue: (path: string[], value: FieldValue) => void
  commitField: (path: string[], value: FieldValue) => Promise<boolean>
  revertField: (path: string[]) => void
  retryField: (path: string[]) => void
  resyncField: (path: string[]) => void
  renameValue: string
  setRenameValue: (value: string) => void
  onRename: () => Promise<boolean>
  onDuplicate: () => void
  onDelete: () => void
  pinned: boolean
  onTogglePin: () => void
  onBack: () => void
  lifecycleError: string
  lifecycleStatus: 'idle' | 'saving' | 'saved'
  editingBlocked?: boolean
  recoveredPayload?: string
  onRetainPayload: (text: string) => void
  onClearRetainedPayload: () => void
  folderPickerPreview: boolean
  chooseDirectory?: (purpose: FolderPickerPurpose) => Promise<string | null>
  checkRegex?: RegexCheck
}

function ActionEditor({ groupId, snapshot, selectedName, action, drafts, valueFor, setDraftValue, commitField, revertField, retryField, resyncField, renameValue, setRenameValue, onRename, onDuplicate, onDelete, pinned, onTogglePin, onBack, lifecycleError, lifecycleStatus, editingBlocked = false, recoveredPayload, onRetainPayload, onClearRetainedPayload, folderPickerPreview, chooseDirectory, checkRegex }: ActionEditorProps) {
  const isUrl = groupId === 'urls'
  const isInsert = groupId === 'inserts'
  const isCode = groupId === 'scriptsShell' || groupId === 'scriptsAS'
  const isScript = isCode || groupId === 'shortcuts'
  const group = groupById.get(groupId)!
  const field = payloadFields[groupId]
  const [renaming, setRenaming] = useState(false)
  const actionDescription = groupId === 'shortcuts'
    ? renaming ? 'Changing the name targets a different macOS Shortcut.' : 'The action name must match the name in Shortcuts exactly.'
    : group.description
  const actionPath = (field: string) => [groupId, selectedName, field]
  const payloadPath = actionPath('action')
  const payloadEntry = drafts[pathKey(payloadPath)]
  const storedPayload = displayValue(valueFor(payloadPath))
  // Dirty drafts are already in the textarea's presentation form. Saving and
  // error states hold canonical text, as does the configuration snapshot.
  const payload = isInsert && payloadEntry?.status !== 'dirty' ? presentMacrowhisperInsertPayload(storedPayload) : storedPayload
  const serializePayload = (value: string) => isInsert ? serializeMacrowhisperInsertPayload(value) : value
  // Keep the editor mounted while typing a value that starts with a sentinel.
  const payloadMode = payloadEntry?.status === 'dirty' && !payloadEntry.reviewed
    ? field.mode
    : payloadModeFor(groupId, storedPayload)
  const editingPayload = payloadMode === field.mode
  const conditionsActive = editingPayload || payloadMode === 'run'
  const visiblePayload = isUrl ? visibleUrlPayload(payload) : payload
  const source = sourceForAction({ ...action, action: storedPayload }, snapshot, groupId)
  const savedNextAction = typeof action.nextAction === 'string' ? action.nextAction.trim() : ''
  const savedNextActionUnavailable = Boolean(savedNextAction && !findAction(snapshot, savedNextAction))
  const invalidDisclosure: 'conditions' | 'triggers' | 'chaining' | null = savedNextActionUnavailable ? 'chaining' : action.triggerLogic === 'xor' ? 'triggers' : source === 'invalid' ? 'conditions' : null
  const [placeholderOpen, setPlaceholderOpen] = useState(false)
  const [openDisclosure, setOpenDisclosure] = useState<'placeholders' | 'insertion' | 'conditions' | 'triggers' | 'chaining' | null>(invalidDisclosure)
  const [selectedPlaceholderIndex, setSelectedPlaceholderIndex] = useState<number | null>(null)
  const [inspectedPlaceholder, setInspectedPlaceholder] = useState<EditablePlaceholder | null>(null)
  const [pendingOverrides, setPendingOverrides] = useState<string[]>([])
  const [pendingConditions, setPendingConditions] = useState<string[]>([])
  const [sessionConditionOrder, setSessionConditionOrder] = useState<string[]>([])
  const composingRef = useRef(false)
  const deferredBlurRef = useRef(false)
  const textareaRef = useRef<HTMLTextAreaElement>(null)
  const selectionRef = useRef({ start: payload.length, end: payload.length })
  const boundaryRef = useRef<HTMLDivElement>(null)
  const selectedActionRef = useRef(selectedName)
  const conditionPath = actionPath('inputCondition')
  const conditionRaw = displayValue(valueFor(conditionPath))
  const conditionValues = parseCondition(conditionRaw)
  const conditionAnalysis = analyzeCondition(conditionRaw)
  const occurrences = useMemo(() => placeholderOccurrences(payload, isUrl), [isUrl, payload])
  const activeOccurrence = selectedPlaceholderIndex === null ? null : occurrences[selectedPlaceholderIndex] ?? null
  useEffect(() => {
    if (!payloadEntry && activeOccurrence) setInspectedPlaceholder(activeOccurrence.placeholder)
  }, [activeOccurrence, payloadEntry])
  const urlPayloadError = isUrl ? urlPayloadLineBreakError(payload) : ''
  const guidanceId = isUrl ? 'url-payload-guidance' : 'payload-guidance'
  const payloadDescription = [guidanceId, (urlPayloadError || payloadEntry?.error) && fieldErrorId(payloadPath)].filter(Boolean).join(' ')
  const payloadState = <FieldState entry={payloadEntry} onRevert={() => revertField(payloadPath)} onRetry={() => retryField(payloadPath)} onResync={() => resyncField(payloadPath)} errorId={fieldErrorId(payloadPath)} showError={!isUrl || !editingPayload} />

  const rememberSelection = () => {
    const element = textareaRef.current
    if (element) {
      selectionRef.current = { start: element.selectionStart, end: element.selectionEnd }
    }
  }

  useEffect(() => {
    if (selectedPlaceholderIndex !== null && selectedPlaceholderIndex >= occurrences.length) {
      setSelectedPlaceholderIndex(null)
      setInspectedPlaceholder(null)
    }
  }, [occurrences.length, selectedPlaceholderIndex])

  useEffect(() => {
    if (selectedActionRef.current === selectedName) return
    selectedActionRef.current = selectedName
    setSelectedPlaceholderIndex(null)
    setInspectedPlaceholder(null)
    setPlaceholderOpen(false)
    setOpenDisclosure(invalidDisclosure)
  }, [invalidDisclosure, selectedName])

  const setDisclosureOpen = (disclosure: 'placeholders' | 'insertion' | 'conditions' | 'triggers' | 'chaining', open: boolean) => {
    setOpenDisclosure((current) => open ? disclosure : current === disclosure ? null : current)
  }

  useEffect(() => {
    if (openDisclosure !== 'insertion') {
      setPendingOverrides([])
    }
  }, [openDisclosure])

  useEffect(() => {
    if (openDisclosure !== 'conditions') {
      setPendingConditions([])
      setSessionConditionOrder([])
    }
  }, [openDisclosure])

  useEffect(() => {
    if (!placeholderOpen) return
    const closeOnOutsidePointer = (event: PointerEvent) => {
      if (!boundaryRef.current?.contains(event.target as Node)) setPlaceholderOpen(false)
    }
    const closeOnEscape = (event: KeyboardEvent) => {
      if (event.key === 'Escape') {
        event.preventDefault()
        setPlaceholderOpen(false)
        textareaRef.current?.focus()
      }
    }
    document.addEventListener('pointerdown', closeOnOutsidePointer)
    document.addEventListener('keydown', closeOnEscape)
    return () => {
      document.removeEventListener('pointerdown', closeOnOutsidePointer)
      document.removeEventListener('keydown', closeOnEscape)
    }
  }, [placeholderOpen])

  const insertExpression = (insertion: string) => {
    const element = textareaRef.current
    const { start, end } = selectionRef.current
    const currentPayload = payload
    if (isUrl) {
      const visible = visibleUrlPayload(currentPayload)
      const safeStart = Math.min(start, visible.length)
      const safeEnd = Math.min(Math.max(end, safeStart), visible.length)
      const rawStart = rawUrlOffsetForVisibleIndex(currentPayload, safeStart)
      const rawEnd = rawUrlOffsetForVisibleIndex(currentPayload, safeEnd)
      const next = `${currentPayload.slice(0, rawStart)}${insertion}${currentPayload.slice(rawEnd)}`
      if (!element || composingRef.current) return
      setDraftValue(payloadPath, next)
      setSelectedPlaceholderIndex(null)
      setInspectedPlaceholder(null)
      setPlaceholderOpen(false)
      setOpenDisclosure((current) => current === 'placeholders' ? null : current)
      requestAnimationFrame(() => {
        const caret = visibleUrlOffsetForRawIndex(next, rawStart + insertion.length)
        element.focus()
        element.setSelectionRange(caret, caret)
        selectionRef.current = { start: caret, end: caret }
      })
      return
    }
    const safeStart = Math.min(start, currentPayload.length)
    const safeEnd = Math.min(Math.max(end, safeStart), currentPayload.length)
    const next = `${currentPayload.slice(0, safeStart)}${insertion}${currentPayload.slice(safeEnd)}`
    if (!element || composingRef.current) return
    element.focus()
    element.setSelectionRange(safeStart, safeEnd)
    // insertText is the browser editing operation that retains native undo.
    // React receives its input event; the explicit draft also supports engines
    // which perform the operation without dispatching that event.
    const inserted = typeof document.execCommand === 'function' && document.execCommand('insertText', false, insertion)
    setDraftValue(payloadPath, inserted ? element.value : next)
    setPlaceholderOpen(false)
    setOpenDisclosure((current) => current === 'placeholders' ? null : current)
    requestAnimationFrame(() => {
      if (!element) return
      element.focus()
      const caret = safeStart + insertion.length
      element.setSelectionRange(caret, caret)
      selectionRef.current = { start: caret, end: caret }
      setSelectedPlaceholderIndex(null)
      setInspectedPlaceholder(null)
    })
  }

  const updatePlaceholder = (next: EditablePlaceholder) => {
    const currentPayload = payload
    const prefix = next.prefixType ? `${next.prefixType}:` : ''
    const source = next.xmlTag !== undefined ? `xml:${next.xmlTag}` : next.key
    const format = next.xmlTag !== undefined ? '' : next.format ? `:${next.format}` : next.key === 'date' ? ':short' : ''
    const transform = next.transformName ? `::${next.transformName}` : ''
    const replacements = next.regexReplacements
      .map((stage) => `||${regexBuilderPart(stage.find)}||${regexBuilderPart(isUrl ? serializeUrlReplacement(stage.replace) : serializeMacrowhisperReplacement(stage.replace))}`)
      .join('')
    const raw = `{{${prefix}${source}${format}${transform}${replacements}}}`
    const updatedPayload = `${currentPayload.slice(0, next.start)}${raw}${currentPayload.slice(next.end)}`
    const updated = { ...next, end: next.start + raw.length, raw }
    setDraftValue(payloadPath, updatedPayload)
    setInspectedPlaceholder(updated)
    requestAnimationFrame(() => {
      const start = isUrl ? visibleUrlOffsetForRawIndex(updatedPayload, updated.start) : updated.start
      const end = isUrl ? visibleUrlOffsetForRawIndex(updatedPayload, updated.end) : updated.end
      textareaRef.current?.setSelectionRange(start, end)
      selectionRef.current = { start, end }
    })
  }

  const selectPlaceholder = (index: number) => {
    if (selectedPlaceholderIndex === index) {
      setSelectedPlaceholderIndex(null)
      setInspectedPlaceholder(null)
      return
    }
    const occurrence = occurrences[index]
    if (!occurrence) return
    setSelectedPlaceholderIndex(index)
    setInspectedPlaceholder(occurrence.placeholder)
    requestAnimationFrame(() => {
      const element = textareaRef.current
      if (!element) return
      const start = isUrl ? visibleUrlOffsetForRawIndex(payload, occurrence.start) : occurrence.start
      const end = isUrl ? visibleUrlOffsetForRawIndex(payload, occurrence.end) : occurrence.end
      const inspectorHasFocus = Boolean(boundaryRef.current?.querySelector('.placeholder-inspector')?.contains(document.activeElement))
      if (!inspectorHasFocus) element.focus()
      element.setSelectionRange(start, end)
      selectionRef.current = { start, end }
    })
  }

  const commitIfChanged = (path: string[], next: FieldValue) => {
    const entry = drafts[pathKey(path)]
    if (entry?.status === 'dirty' || displayValue(next) !== displayValue(readPath(snapshot, path))) void commitField(path, next)
  }

  const onPayloadBlur = (event: FocusEvent<HTMLDivElement>) => {
    const nextTarget = event.relatedTarget as Node | null
    if (nextTarget && boundaryRef.current?.contains(nextTarget)) return
    if (composingRef.current) { deferredBlurRef.current = true; return }
    setPlaceholderOpen(false)
    const entry = drafts[pathKey(payloadPath)]
    if (entry?.status === 'dirty' && !urlPayloadError) void commitField(payloadPath, serializePayload(displayValue(entry.value)))
  }

  const changeUrlPayload = (nextVisible: string, selectionStart: number, selectionEnd: number) => {
    const edited = editUrlPayload(payload, nextVisible, selectionStart, selectionEnd)
    setDraftValue(payloadPath, edited.value)
    setSelectedPlaceholderIndex(null)
    setInspectedPlaceholder(null)
    const element = textareaRef.current
    const expectedVisible = visibleUrlPayload(edited.value)
    requestAnimationFrame(() => {
      if (element !== textareaRef.current || element?.value !== expectedVisible) return
      element.setSelectionRange(edited.selectionStart, edited.selectionEnd)
      selectionRef.current = { start: edited.selectionStart, end: edited.selectionEnd }
    })
  }

  const insertUrlClipboardText = (text: string, visibleStart: number, visibleEnd: number) => {
    const rawStart = rawUrlOffsetForVisibleIndex(payload, visibleStart)
    const rawEnd = rawUrlOffsetForVisibleIndex(payload, visibleEnd)
    const next = `${payload.slice(0, rawStart)}${text}${payload.slice(rawEnd)}`
    setDraftValue(payloadPath, next)
    setSelectedPlaceholderIndex(null)
    setInspectedPlaceholder(null)
    requestAnimationFrame(() => {
      const caret = visibleUrlOffsetForRawIndex(next, rawStart + text.length)
      textareaRef.current?.setSelectionRange(caret, caret)
      selectionRef.current = { start: caret, end: caret }
    })
  }

  const onPlaceholderKey = (event: React.KeyboardEvent<HTMLDivElement>) => {
    const items = Array.from(event.currentTarget.querySelectorAll<HTMLButtonElement>('[role="menuitem"]'))
    const index = items.indexOf(document.activeElement as HTMLButtonElement)
    if (['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) {
      event.preventDefault()
      const next = event.key === 'Home' || (index < 0 && event.key === 'ArrowDown')
        ? 0
        : event.key === 'End' || (index < 0 && event.key === 'ArrowUp')
          ? items.length - 1
          : (index + (event.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length
      items[next]?.focus()
    }
  }

  useEffect(() => {
    if (placeholderOpen) boundaryRef.current?.querySelector<HTMLElement>('[role="menu"]')?.focus({ preventScroll: true })
  }, [placeholderOpen])

  const setActionChoice = async (next: string) => {
    if (next === payloadMode) return
    if (next === field.mode) {
      const saved = await commitField(payloadPath, serializePayload(recoveredPayload ?? ''))
      if (saved && recoveredPayload !== undefined) onClearRetainedPayload()
      return
    }
    if (editingPayload && payload.length > 0) onRetainPayload(payload)
    await commitField(payloadPath, `.${next}`)
  }

  useEffect(() => {
    if (editingPayload && recoveredPayload !== undefined && (!payloadEntry || payloadEntry.status === 'saved')) onClearRetainedPayload()
  }, [editingPayload, recoveredPayload, payloadEntry, onClearRetainedPayload])

  const cancelRename = () => {
    setRenameValue(selectedName)
    setRenaming(false)
  }

  const saveRename = async () => {
    const saved = await onRename()
    if (saved) setRenaming(false)
  }

  const setConditionMode = (field: string, mode: 'always' | 'inside' | 'outside') => {
    const next = { ...conditionValues }
    if (mode === 'always') delete next[field]
    else next[field] = mode
    void commitField(conditionPath, conditionForValues(next))
    setPendingConditions((current) => current.filter((item) => item !== field))
  }

  const actionMeta = actionFieldLabels
  const actionOverrideFields = overridesByGroup[groupId]
    .filter((field) => field in actionMeta)
    .sort((left, right) => actionMeta[left].label.localeCompare(actionMeta[right].label))
  const conditionFields = conditionFieldsByGroup[groupId]
  const conditionLabel = (field: string) => field === 'action' ? 'Payload' : actionMeta[field]?.label ?? field
  const conditionUnsupported = Object.keys(conditionValues).some((field) => !conditionFields.includes(field))
  const conditionHasIssue = conditionAnalysis.malformed || conditionAnalysis.repeated.length > 0 || conditionUnsupported
  const conditionSummary = conditionRaw
    ? conditionHasIssue
      ? 'Needs review'
      : `${Object.keys(conditionValues).length} condition${Object.keys(conditionValues).length === 1 ? '' : 's'}`
    : 'No conditions'
  const configuredOverrides = actionOverrideFields.filter((field) => valueFor(actionPath(field)) !== null && valueFor(actionPath(field)) !== undefined)
  const overrideCount = configuredOverrides.length
  const visibleOverrides = actionOverrideFields.filter((field) => configuredOverrides.includes(field) || pendingOverrides.includes(field))
  const templateOwnedOverrides = new Set(conditionsActive ? [] : ['simEsc', 'restoreClipboard'])
  const inactiveFields = isInsert
    ? ['simKeypress', 'smartCasing', 'smartPunctuation', 'smartSpacing', 'clipboardAttachmentsPaste', 'clipboardAttachmentsPasteDelay']
    : isUrl ? ['openWith', 'openBackground'] : ['scriptAsync', 'scriptWaitTimeout']
  const noPayloadOverrides = new Set(payloadMode === 'none' ? ['restoreClipboardDelay', ...inactiveFields] : [])
  const availableOverrides = actionOverrideFields.filter((field) => !visibleOverrides.includes(field) && !templateOwnedOverrides.has(field) && !noPayloadOverrides.has(field))
  const sortedConditionFields = [...conditionFields].sort((left, right) => conditionLabel(left).localeCompare(conditionLabel(right)))
  const conditionTargetIsConfigured = (field: string) => {
    if (field === 'action') return conditionsActive
    const value = valueFor(actionPath(field))
    return value !== null && value !== undefined
  }
  const configuredConditions = sortedConditionFields.filter((field) => conditionValues[field])
  const visibleConditions = [
    ...configuredConditions.filter((field) => !sessionConditionOrder.includes(field)),
    ...sessionConditionOrder.filter((field) => configuredConditions.includes(field) || pendingConditions.includes(field)),
  ]
  const eligibleConditionFields = conditionsActive
    ? sortedConditionFields.filter((field) => conditionTargetIsConfigured(field))
    : []
  const availableConditions = eligibleConditionFields.filter((field) => !visibleConditions.includes(field))
  const normalizedConditionValues = Object.fromEntries(
    sortedConditionFields
      .filter((field) => conditionValues[field])
      .map((field) => [field, conditionValues[field]]),
  ) as Record<string, 'inside' | 'outside'>
  const normalizedCondition = conditionForValues(normalizedConditionValues)
  const triggerKinds = [
    ['triggerVoice', 'voice phrase', 'voice phrases'],
    ['triggerApps', 'front app', 'front apps'],
    ['triggerModes', 'Superwhisper mode', 'Superwhisper modes'],
    ['triggerUrls', 'browser URL', 'browser URLs'],
  ] as const
  const triggerParts = triggerKinds.flatMap(([field, singular, plural]) => {
    const raw = displayValue(valueFor(actionPath(field)))
    if (!raw) return []
    const analysis = analyzeTriggerExpression(raw, field)
    const count = analysis.kind === 'tokens' ? analysis.rows.length : 1
    return [`${count} ${count === 1 ? singular : plural}`]
  })
  const joinSummaryParts = (parts: string[]) => parts.length <= 1 ? (parts[0] ?? '') : `${parts.slice(0, -1).join(', ')} and ${parts.at(-1)}`
  const effectiveTriggerLogic = displayValue(valueFor(actionPath('triggerLogic'))) === 'and' ? 'and' : 'or'
  const triggerSummary = triggerParts.length === 0
    ? 'none; available as a fallback or chain step'
    : `${joinSummaryParts(triggerParts)}${triggerParts.length > 1 ? ` (${effectiveTriggerLogic === 'and' ? 'all types must match' : 'any type can match'})` : ''}`
  const payloadSummary = payloadMode === 'autoPaste' ? 'built-in Auto-paste'
    : payloadMode === 'none' ? 'none'
    : payloadMode === 'run' ? 'Without input'
    : storedPayload.trim() ? field.summary : field.emptySummary
  const runsAsync = valueFor(actionPath('scriptAsync')) ?? effectiveDefault(snapshot, 'scriptAsync')
  const timeout = Number(valueFor(actionPath('scriptWaitTimeout')) ?? effectiveDefault(snapshot, 'scriptWaitTimeout'))
  const executionSummary = (conditionValues.scriptAsync && conditionTargetIsConfigured('scriptAsync'))
    || (!runsAsync && conditionValues.scriptWaitTimeout && conditionTargetIsConfigured('scriptWaitTimeout'))
    ? 'Conditional wait settings'
    : runsAsync ? 'Runs asynchronously' : Number.isFinite(timeout) ? `Waits up to ${Math.max(0.1, timeout)} s` : 'Check wait timeout'
  const settingsCountSummary = overrideCount === 0 ? 'No settings added' : `${overrideCount} setting${overrideCount === 1 ? '' : 's'} added`
  const settingsSummary = (() => {
    if (isScript && payloadMode !== 'none' && storedPayload.trim()) return executionSummary
    if (isUrl && payloadMode === 'none') return 'Inactive while Do nothing'
    if (!isInsert) return settingsCountSummary
    if (!editingPayload) return 'built-in behavior'
    return overrideCount === 0 ? 'Defaults' : `${overrideCount} override${overrideCount === 1 ? '' : 's'}`
  })()
  const conditionEntries = Object.entries(conditionValues)
  const conditionsSummary = conditionsActive
    ? conditionHasIssue
      ? 'need review'
      : conditionEntries.length === 1
        ? (() => {
          const [field, location] = conditionEntries[0]
          if (!conditionTargetIsConfigured(field)) return '1 rule (currently has no effect)'
          const where = location === 'inside' ? 'in text fields' : 'outside text fields'
          return field === 'action'
            ? `${conditionLabel(field)} only ${where}`
            : `${conditionLabel(field)} only ${where}; Defaults elsewhere`
        })()
        : conditionEntries.length > 1
          ? `${conditionEntries.length} rules`
        : 'none'
    : 'built-in input behavior'
  const nextActionValue = valueFor(actionPath('nextAction'))
  const inheritsNextAction = nextActionValue === null || nextActionValue === undefined
  const inheritedNextAction = displayValue(effectiveDefault(snapshot, 'nextAction')).trim()
  const explicitNextAction = inheritsNextAction ? '' : displayValue(nextActionValue).trim()
  const resolvedNextAction = inheritsNextAction ? inheritedNextAction : explicitNextAction
  const nextActionRecord = resolvedNextAction ? findAction(snapshot, resolvedNextAction)?.action : undefined
  const nextActionLabel = resolvedNextAction ? actionDisplayName(resolvedNextAction, nextActionRecord) : ''
  const nextActionUnavailable = Boolean(explicitNextAction && !nextActionRecord)
  const nextSummary = nextActionUnavailable
    ? 'Needs repair · Action unavailable'
    : inheritsNextAction
      ? inheritedNextAction
        ? `Uses Defaults · ${nextActionLabel} when first`
        : 'Uses Defaults · Stops'
      : explicitNextAction
        ? `Continues to ${nextActionLabel}`
        : 'Stops after this action'
  const chainStateTitle = nextActionUnavailable
    ? 'Needs repair'
    : inheritsNextAction
      ? 'Uses Defaults'
      : explicitNextAction
        ? `Continues to ${nextActionLabel}`
        : 'Stops after this action'
  const chainStateDetail = nextActionUnavailable
    ? `“${explicitNextAction}” is unavailable.`
    : inheritsNextAction
      ? inheritedNextAction
        ? `${nextActionLabel} when first · Stops when chained`
        : 'Stops'
      : ''
  const nextActionOptions: ActionPickerOption[] = [
    ...(nextActionUnavailable ? [{ value: explicitNextAction, label: explicitNextAction, detail: 'Unavailable', group: 'Needs repair', disabled: true }] : []),
    { value: NULL_CHOICE, label: 'Use Defaults', detail: inheritedNextAction ? `${actionDisplayName(inheritedNextAction, findAction(snapshot, inheritedNextAction)?.action)} when first` : 'Stops', group: 'Defaults', keywords: 'inherit root first' },
    { value: EMPTY_CHOICE, label: 'Stop chain', group: 'Chain behavior', keywords: 'none stop' },
    ...actionOptions(snapshot, [groupId, selectedName]).map((option) => {
      const createsCycle = nextActionCreatesCycle(snapshot, selectedName, option.value)
      return {
        ...option,
        label: currentDefaultLabel(option.label, option.value === inheritedNextAction),
        detail: createsCycle ? [option.detail, 'Creates loop'].filter(Boolean).join(' · ') : option.detail,
        disabled: createsCycle,
      }
    }),
  ]
  const chainEffectiveSummary = nextActionUnavailable
    ? 'needs repair; action unavailable'
    : inheritsNextAction
      ? inheritedNextAction
        ? `${nextActionLabel} when first (from Defaults); stops when chained`
        : 'stops (from Defaults)'
      : explicitNextAction
        ? `continues to ${nextActionLabel}`
        : 'stops after this action'
  const effectiveBehaviorFacts = [
    { label: 'Triggers', value: triggerSummary },
    { label: 'Payload', value: payloadSummary },
    { label: 'Action settings', value: settingsSummary },
    { label: 'Conditions', value: conditionsSummary },
    { label: 'Chain', value: chainEffectiveSummary },
  ]
  const actionSettingsDisclosureMeta = !isInsert
    ? payloadMode === 'none'
      ? `Do nothing${overrideCount > 0 ? ` · ${overrideCount} stored setting${overrideCount === 1 ? '' : 's'}` : ''}`
      : settingsCountSummary
    : payloadMode === 'text'
      ? (overrideCount === 0 ? 'Uses Defaults' : `${overrideCount} override${overrideCount === 1 ? '' : 's'}`)
      : `Built-in active${overrideCount > 0 ? ` · ${overrideCount} stored override${overrideCount === 1 ? '' : 's'}` : ''}`
  const conditionDisclosureMeta = conditionsActive
    ? conditionSummary
    : `${payloadMode === 'autoPaste' ? 'Auto-paste' : 'Do nothing'}${conditionRaw ? ' · Conditions retained' : ''}`
  const overrideNoun = isInsert ? 'override' : 'setting'
  const addSettingLabel = isInsert ? 'Add override' : `Add ${group.shortLabel} setting`
  const addOverrideControl = availableOverrides.length > 0 ? <label className="add-setting-control insertion-add-control"><span className="sr-only">{addSettingLabel}</span><PlusIcon aria-hidden="true" /><select aria-label={addSettingLabel} value="" onChange={(event) => { const field = event.target.value; if (field) setPendingOverrides((current) => [...current, field]) }}><option value="">Add {overrideNoun}…</option>{availableOverrides.map((field) => <option key={field} value={field}>{actionMeta[field].label}</option>)}</select></label> : null
  const addConditionControl = availableConditions.length > 0 ? <label className="add-setting-control insertion-add-control condition-add-control"><span className="sr-only">Add condition</span><PlusIcon aria-hidden="true" /><select aria-label="Add condition" value="" onChange={(event) => { const field = event.target.value; if (field) { setPendingConditions((current) => [...current, field]); setSessionConditionOrder((current) => [...current, field]) } }}><option value="">Add condition…</option>{availableConditions.map((field) => <option key={field} value={field}>{conditionLabel(field)}</option>)}</select></label> : null

  return (
    <section className="insert-editor">
      <div className="editor-scroll">
        <button type="button" className="back-button mobile-action-back" onClick={onBack}><ArrowLeftIcon aria-hidden="true" />{group.label}</button>

        <section className="action-overview-card" aria-labelledby={`${groupId}-editor-title`}>
          <div className="action-overview-heading">
            <div className="action-overview-identity">
              <div className="action-title-line">
                {renaming ? <><h1 id={`${groupId}-editor-title`} className="sr-only" tabIndex={-1}>{selectedName}</h1><div className="action-title-editor"><label className="sr-only" htmlFor="action-name">Action name</label><input id="action-name" autoFocus value={renameValue} onChange={(event) => setRenameValue(event.target.value)} onKeyDown={(event) => { if (event.key === 'Enter') { event.preventDefault(); void saveRename() } else if (event.key === 'Escape') { event.preventDefault(); cancelRename() } }} disabled={editingBlocked} /><button type="button" className="primary-button compact" onClick={() => void saveRename()} disabled={editingBlocked || lifecycleStatus === 'saving' || !renameValue.trim()}>Save name</button><button type="button" className="quiet-button compact" onClick={cancelRename}>Cancel</button></div></> : <><h1 id={`${groupId}-editor-title`} title={selectedName} tabIndex={-1}>{selectedName}</h1><button type="button" className="quiet-button compact rename-action-button" onClick={() => setRenaming(true)} disabled={editingBlocked}><Pencil1Icon aria-hidden="true" /> Rename</button></>}
                <SourcePill source={source} groupId={groupId} />
              </div>
              <p className="screen-description">{actionDescription}</p>
            </div>
            <div className="action-overview-actions"><ActionOverflowMenu actionName={selectedName} pinned={pinned} onTogglePin={onTogglePin} onDuplicate={onDuplicate} onDelete={onDelete} mutationsDisabled={editingBlocked} /></div>
            {lifecycleStatus !== 'idle' && <div className="action-overview-feedback"><FieldLifecycle status={lifecycleStatus} /></div>}
          </div>
          {lifecycleError && <div className="inline-field-error" role="alert"><ExclamationTriangleIcon aria-hidden="true" />{lifecycleError}</div>}
          <div className="effective-summary" role="group" aria-label="Effective behavior">
            <strong>Effective behavior</strong>
            <dl className="effective-summary-facts">
              {effectiveBehaviorFacts.map(({ label, value }) => (
                <div key={label}>
                  <dt>{label}</dt>
                  <dd>{value}</dd>
                </div>
              ))}
            </dl>
          </div>
        </section>

        {source === 'invalid' && <div className="field-alert" role="alert"><ExclamationTriangleIcon aria-hidden="true" /><div><strong>This action has invalid configuration.</strong><span>Fix the highlighted fields before saving another change. Existing text is preserved so you can repair it deliberately.</span></div></div>}

        <section className="editor-section payload-section insert-card">
          <div className="insert-card-heading">
            <div><h2>Payload</h2><p id={guidanceId}>{field.guidance}</p></div>
          </div>
          <div className="payload-mode-row">
            <div><label htmlFor="payload-mode">{isInsert ? 'What should this Insert do?' : `What should this ${group.shortLabel} action do?`}</label></div>
            <select id="payload-mode" aria-label={isInsert ? 'Payload mode' : `${group.shortLabel} payload mode`} value={payloadMode} onChange={(event) => void setActionChoice(event.target.value)}>
              {isInsert && <option value="autoPaste">Auto-paste dictation</option>}
              {!isInsert && <option value={field.mode}>{field.choice}</option>}
              {groupId === 'shortcuts' && <option value="run">Run without input</option>}
              <option value="none">Do nothing</option>
              {isInsert && <option value={field.mode}>{field.choice}</option>}
            </select>
          </div>
          {editingPayload ? <div className={isUrl ? 'payload-boundary url-payload-boundary' : 'payload-boundary'} ref={boundaryRef} onBlur={onPayloadBlur}>
            <div className="payload-toolbar">
              <span>{field.label}</span>
              <div className="payload-toolbar-actions">
                <a className="syntax-guide-link" href="https://github.com/ognistik/macrowhisper/blob/main/docs/placeholders-and-context.md" target="_blank" rel="noreferrer">{isInsert ? 'Syntax guide' : 'Placeholder syntax'} <OpenInNewWindowIcon aria-hidden="true" /></a>
                <div className="placeholder-menu">
                  <button type="button" className="toolbar-button" aria-haspopup="menu" aria-expanded={placeholderOpen} aria-controls="insert-placeholder-menu" onMouseDown={(event) => event.preventDefault()} onClick={() => { rememberSelection(); setPlaceholderOpen((open) => !open) }}><PlusIcon aria-hidden="true" /> Insert placeholder <ChevronDownIcon aria-hidden="true" /></button>
                  {placeholderOpen && <PlaceholderMenu onInsert={insertExpression} onKeyDown={onPlaceholderKey} />}
                </div>
              </div>
            </div>
            <textarea
              ref={textareaRef}
              className={isUrl ? 'url-template-input' : isCode ? 'script-source' : undefined}
              spellCheck={isCode ? false : undefined}
              autoCapitalize={isCode ? 'off' : undefined}
              autoCorrect={isCode ? 'off' : undefined}
              value={visiblePayload}
              aria-label={field.accessibleLabel}
              aria-describedby={payloadDescription}
              aria-invalid={Boolean(urlPayloadError || payloadEntry?.error)}
              rows={isUrl ? Math.max(8, visiblePayload.split('\n').length) : 8}
              onChange={(event) => {
                if (isUrl) return changeUrlPayload(event.target.value, event.currentTarget.selectionStart, event.currentTarget.selectionEnd)
                setDraftValue(payloadPath, event.target.value)
                setSelectedPlaceholderIndex(null)
                setInspectedPlaceholder(null)
              }}
              onKeyDown={isUrl ? (event) => {
                if (event.key === 'Enter' && !isInsideUrlRegexReplacement(payload, event.currentTarget.selectionStart)) event.preventDefault()
              } : undefined}
              onPaste={isUrl ? (event) => {
                const text = event.clipboardData.getData('text/plain')
                if (text !== '') {
                  event.preventDefault()
                  insertUrlClipboardText(text, event.currentTarget.selectionStart, event.currentTarget.selectionEnd)
                }
              } : undefined}
              onSelect={rememberSelection}
              onKeyUp={rememberSelection}
              onFocus={rememberSelection}
              onCompositionStart={() => { composingRef.current = true }}
              onCompositionEnd={(event) => {
                composingRef.current = false
                if (deferredBlurRef.current) {
                  deferredBlurRef.current = false
                  void commitField(payloadPath, serializePayload(isUrl ? payload : event.currentTarget.value))
                }
              }}
              placeholder={field.placeholder}
            />
            {isUrl && (urlPayloadError || payloadEntry?.error) && <div id={fieldErrorId(payloadPath)} className="field-error url-payload-error" role="alert">{urlPayloadError || payloadEntry?.error}</div>}
            <PlaceholderReview occurrences={occurrences} open={openDisclosure === 'placeholders'} selectedIndex={selectedPlaceholderIndex} onToggle={(open) => setDisclosureOpen('placeholders', open)} onSelect={selectPlaceholder} surfaceName={field.surface} />
            {openDisclosure === 'placeholders' && activeOccurrence && (inspectedPlaceholder
              ? <PlaceholderInspector placeholder={inspectedPlaceholder} onChange={updatePlaceholder} groupId={groupId} checkRegex={checkRegex} />
              : <RawPlaceholderInspector occurrence={activeOccurrence} surfaceName={field.surface} />)}
            <div className="payload-footer"><span>{payload.length} characters</span>{payloadState}</div>
          </div> : <div className="payload-template-summary">
            {payloadMode === 'run'
              ? <div><strong>Run without input</strong><span>Macrowhisper starts the Shortcut without sending text. Conditions and execution settings still apply.</span></div>
              : payloadMode === 'autoPaste'
                ? <div><strong>Auto-paste dictation</strong><span>Macrowhisper uses its built-in paste flow and adapts to whether a text field is focused.</span></div>
                : <div><strong>Do nothing</strong><span>{isInsert ? 'This Insert performs no payload operation. Its triggers and chain settings can still apply.' : 'The payload and its conditions are inactive. Triggers, delays, chaining, and recording-folder handling can still apply.'}</span></div>}
            {payloadState}
          </div>}
        </section>

        <div className="editor-section insert-disclosure-section settings-section"><Disclosure title="Action settings" subtitle={isScript ? 'Choose whether to wait for output or override Defaults for this action.' : isUrl ? 'Add opening choices or override Defaults for this action.' : 'Shared settings use Defaults unless changed here.'} meta={actionSettingsDisclosureMeta} open={openDisclosure === 'insertion'} onToggle={(open) => setDisclosureOpen('insertion', open)} variant="defaults">
          {visibleOverrides.length === 0 && <div className="section-empty insertion-empty-state"><div className="insertion-empty-copy"><strong>{isInsert ? 'Using Defaults' : 'No settings added'}</strong></div>{addOverrideControl}</div>}
          <div className="configured-list override-configured-list">{visibleOverrides.map((field) => {
            const configured = configuredOverrides.includes(field)
            const disabled = templateOwnedOverrides.has(field) || noPayloadOverrides.has(field)
            const fieldNote = isScript && disabled
              ? 'Do nothing keeps this setting inactive. Its value is retained.'
              : templateOwnedOverrides.has(field)
              ? `${isUrl ? 'Do nothing controls this setting: Off.' : payloadMode === 'autoPaste' ? 'Template-controlled: Off outside text fields; uses Defaults inside text fields.' : 'Template-controlled: Off.'} Stored override is retained for ${isUrl ? 'a URL template' : 'Custom text'}.`
              : noPayloadOverrides.has(field)
                ? isUrl && (field === 'openWith' || field === 'openBackground')
                  ? `No URL payload is available. The stored choice is retained${payloadMode === 'none' ? ' for a URL template' : ' until you add a URL'}.`
                  : 'Do nothing has no payload for this setting to affect. The stored override is retained for Custom text.'
                : isUrl && storedPayload === '' && (field === 'openWith' || field === 'openBackground')
                  ? 'This choice will apply after you add a URL.'
                : payloadMode === 'autoPaste' && field === 'simKeypress'
                  ? 'Applies when Auto-paste uses the normal text-field insertion path.'
                  : payloadMode === 'autoPaste' && field === 'restoreClipboardDelay'
                    ? 'Applies only when clipboard restoration is active inside a text field.'
                    : undefined
            const removeLabel = configured ? `Remove ${actionMeta[field].label} ${overrideNoun}` : `Cancel adding ${actionMeta[field].label} ${overrideNoun}`
            const finishPendingOverride = () => {
              setPendingOverrides((current) => current.filter((item) => item !== field))
            }
            const utility = <button type="button" className="remove-configured" aria-label={removeLabel} onClick={() => { setPendingOverrides((current) => current.filter((item) => item !== field)); if (configured) void commitField(actionPath(field), null) }}><Cross2Icon aria-hidden="true" /></button>
            return <div className="configured-item" key={field}><OverrideField field={field} path={actionPath(field)} value={valueFor(actionPath(field))} inheritedValue={effectiveDefault(snapshot, field)} entry={drafts[pathKey(actionPath(field))]} meta={actionMeta[field]} pending={!configured} onChoice={(value) => { void commitField(actionPath(field), value); if (value !== null && value !== undefined) finishPendingOverride() }} onText={(value) => setDraftValue(actionPath(field), value)} onBlur={(value) => { commitIfChanged(actionPath(field), value); finishPendingOverride() }} onRevert={() => revertField(actionPath(field))} onRetry={() => retryField(actionPath(field))} onResync={() => resyncField(actionPath(field))} folderPickerPreview={folderPickerPreview} chooseDirectory={chooseDirectory} disabled={disabled} disabledNote={fieldNote} utility={utility} /></div>
          })}</div>
          {visibleOverrides.length > 0 && addOverrideControl && <div className="insertion-footer">{addOverrideControl}</div>}
        </Disclosure></div>

        <div className="editor-section insert-disclosure-section settings-section"><Disclosure title="Conditions" subtitle="Choose when the payload or a setting applies inside or outside text fields." meta={conditionDisclosureMeta} open={openDisclosure === 'conditions'} onToggle={(open) => setDisclosureOpen('conditions', open)} variant="defaults">
          {!conditionsActive ? <div className="condition-template-state">
            <strong>Managed by {payloadMode === 'autoPaste' ? 'Auto-paste dictation' : 'Do nothing'}</strong>
            <span>{isScript
              ? conditionRaw ? 'Your conditions are retained and return when you enable the payload.' : 'Enable the payload to add conditions.'
              : conditionRaw
              ? isUrl ? 'Your conditions are retained and return when you choose Open a URL.' : 'Your Custom text conditions are retained and return when you switch modes.'
              : isUrl ? 'Switch to a URL template to add conditions.' : 'Switch to Custom text to add conditions.'}</span>
          </div> : conditionHasIssue ? <div className="condition-recovery" role="group" aria-labelledby="condition-recovery-title">
            <div className="condition-recovery-heading" role="alert"><ExclamationTriangleIcon aria-hidden="true" /><div><strong id="condition-recovery-title">These conditions need review</strong><span>This saved value cannot be changed safely with the visual controls. It remains exactly as written until you replace it deliberately.</span></div></div>
            <div className="condition-saved-expression"><span>Saved expression</span><code>{conditionRaw}</code></div>
            <div className="condition-recovery-actions">
              <button type="button" className="quiet-button" disabled={editingBlocked} onClick={() => void commitField(conditionPath, normalizedCondition)}>Replace with visual conditions</button>
              <a className="text-button condition-reference-link" href="https://github.com/ognistik/macrowhisper/blob/main/docs/triggers-and-conditions.md#conditional-behavior-with-inputcondition" target="_blank" rel="noreferrer">Condition syntax reference <UpdateIcon aria-hidden="true" /></a>
            </div>
            <FieldState entry={drafts[pathKey(conditionPath)]} onRevert={() => revertField(conditionPath)} onRetry={() => retryField(conditionPath)} onResync={() => resyncField(conditionPath)} errorId={fieldErrorId(conditionPath)} />
          </div> : <fieldset className="template-field condition-builder" disabled={editingBlocked}>
            <div className="configured-list condition-configured-list">{visibleConditions.map((field) => {
              const configured = configuredConditions.includes(field)
              const targetConfigured = conditionTargetIsConfigured(field)
              const label = conditionLabel(field)
              const removeLabel = configured ? `Remove ${label} condition` : `Cancel adding ${label} condition`
              const mode = conditionValues[field]
              const consequence = !targetConfigured
                ? field === 'nextAction'
                  ? 'No effect until this action has an explicit next step.'
                  : `No effect until ${label} has an action override.`
                : !mode
                  ? field === 'action'
                    ? 'Choose where this payload should run.'
                    : 'Choose where this setting should apply.'
                  : field === 'action'
                    ? mode === 'inside'
                      ? 'Runs only in text fields; other settings still apply.'
                      : 'Runs only outside text fields; other settings still apply.'
                    : mode === 'inside'
                      ? 'Applies in text fields. Uses Defaults outside.'
                      : 'Applies outside text fields. Uses Defaults inside.'
              const configureTarget = () => {
                if (field === 'nextAction') {
                  setDisclosureOpen('chaining', true)
                  return
                }
                setPendingOverrides((current) => current.includes(field) ? current : [...current, field])
                setDisclosureOpen('insertion', true)
              }
              return <div className={`configured-item condition-configured-item${targetConfigured ? '' : ' is-inert'}`} key={field}>
                <div className="condition-row">
                  <div className="condition-copy"><strong>{label}</strong><span>{consequence}</span>{configured && !targetConfigured && <button type="button" className="text-button condition-configure-target" onClick={configureTarget}>{field === 'nextAction' ? 'Configure next action' : 'Add override'}</button>}</div>
                  <select aria-label={`Condition for ${label}`} value={conditionValues[field] ?? ''} disabled={configured && !targetConfigured} onChange={(event) => setConditionMode(field, event.target.value as 'inside' | 'outside')}><option value="" disabled>Choose where…</option><option value="inside">Only in a text field</option><option value="outside">Only outside text fields</option></select>
                  <button type="button" className="remove-configured" aria-label={removeLabel} onClick={() => { setPendingConditions((current) => current.filter((item) => item !== field)); setSessionConditionOrder((current) => current.filter((item) => item !== field)); if (configured) setConditionMode(field, 'always') }}><Cross2Icon aria-hidden="true" /></button>
                </div>
              </div>
            })}</div>
            {visibleConditions.length === 0
              ? <div className="section-empty insertion-empty-state condition-empty-state"><div className="insertion-empty-copy"><strong>Same behavior everywhere</strong><FieldState entry={drafts[pathKey(conditionPath)]} onRevert={() => revertField(conditionPath)} onRetry={() => retryField(conditionPath)} onResync={() => resyncField(conditionPath)} errorId={fieldErrorId(conditionPath)} /></div>{addConditionControl}</div>
              : <div className="condition-footer"><FieldState entry={drafts[pathKey(conditionPath)]} onRevert={() => revertField(conditionPath)} onRetry={() => retryField(conditionPath)} onResync={() => resyncField(conditionPath)} errorId={fieldErrorId(conditionPath)} />{addConditionControl ?? <span className="condition-exhausted-state">All available conditions added</span>}</div>}
          </fieldset>}
        </Disclosure></div>

        <TriggerEditor action={action} selectedName={selectedName} actionPath={actionPath} drafts={drafts} valueFor={valueFor} setDraftValue={setDraftValue} commitField={commitField} revertField={revertField} retryField={retryField} resyncField={resyncField} open={openDisclosure === 'triggers'} onToggle={(open) => setDisclosureOpen('triggers', open)} checkRegex={checkRegex} />

        <div className="editor-section insert-disclosure-section settings-section"><Disclosure title="Chaining" subtitle="Continue to another action after this step." meta={nextSummary} open={openDisclosure === 'chaining'} onToggle={(open) => setDisclosureOpen('chaining', open)} variant="defaults">
          <div className="section-empty chain-state-row">
            <div className="chain-state-copy"><strong>{chainStateTitle}</strong>{chainStateDetail && <span id="next-action-description">{chainStateDetail}</span>}</div>
            <div className="chain-state-control"><ActionPicker id="next-action" label="Next action" describedBy={[chainStateDetail ? 'next-action-description' : '', drafts[pathKey(actionPath('nextAction'))]?.error ? fieldErrorId(actionPath('nextAction')) : ''].filter(Boolean).join(' ') || undefined} value={inheritsNextAction ? NULL_CHOICE : explicitNextAction === '' ? EMPTY_CHOICE : explicitNextAction} options={nextActionOptions} onChange={(selectedValue) => { const next = selectedValue === NULL_CHOICE ? null : selectedValue === EMPTY_CHOICE ? '' : selectedValue; void commitField(actionPath('nextAction'), next) }} /><FieldState entry={drafts[pathKey(actionPath('nextAction'))]} onRevert={() => revertField(actionPath('nextAction'))} onRetry={() => retryField(actionPath('nextAction'))} onResync={() => resyncField(actionPath('nextAction'))} errorId={fieldErrorId(actionPath('nextAction'))} /></div>
          </div>
        </Disclosure></div>
      </div>
    </section>
  )
}

function PlaceholderMenu({ onInsert, onKeyDown }: { onInsert: (expression: string) => void; onKeyDown: (event: React.KeyboardEvent<HTMLDivElement>) => void }) {
  const [activeKey, setActiveKey] = useState<string | null>(null)

  return (
    <div className={`placeholder-popover${activeKey ? ' is-keyboard-navigating' : ''}`} id="insert-placeholder-menu" role="menu" aria-label="Insert placeholder" tabIndex={-1} onKeyDown={onKeyDown} onPointerMove={() => setActiveKey(null)}>
      <div className="placeholder-popover-heading"><strong>Insert placeholder</strong><span>Choose a value to insert.</span></div>
      <div className="placeholder-source-groups">
        {placeholderGroups.map((group) => {
          const groupId = `placeholder-group-${group.label.toLowerCase().replaceAll(' ', '-')}`
          return <div className="placeholder-group" role="group" aria-labelledby={groupId} key={group.label}><span className="placeholder-group-title" id={groupId}>{group.label}</span><div className="placeholder-option-list">{group.items.map((item) => {
            const labelId = `placeholder-${item.key}-label`
            const hintId = `placeholder-${item.key}-hint`
            return <button type="button" role="menuitem" aria-labelledby={labelId} aria-describedby={hintId} className={activeKey === item.key ? 'is-keyboard-active' : undefined} tabIndex={activeKey === item.key ? 0 : -1} key={item.key} onFocus={() => setActiveKey(item.key)} onMouseDown={(event) => event.preventDefault()} onClick={() => onInsert(`{{${item.key}}}`)}><strong id={labelId}>{item.label}</strong><small id={hintId}>{item.hint}</small></button>
          })}</div></div>
        })}
        <div className="placeholder-group date-placeholder" role="group" aria-labelledby="placeholder-group-date"><span className="placeholder-group-title" id="placeholder-group-date">Date and time</span><div className="placeholder-option-list">{dateFormats.map((format) => {
          const id = format.value.replaceAll(/[^a-zA-Z0-9]+/g, '-')
          const key = `date:${format.value}`
          return <button type="button" role="menuitem" aria-labelledby={`placeholder-date-${id}-label`} aria-describedby={`placeholder-date-${id}-hint`} className={activeKey === key ? 'is-keyboard-active' : undefined} tabIndex={activeKey === key ? 0 : -1} key={format.value} onFocus={() => setActiveKey(key)} onMouseDown={(event) => event.preventDefault()} onClick={() => onInsert(`{{${key}}}`)}><strong id={`placeholder-date-${id}-label`}>{format.label}</strong><small id={`placeholder-date-${id}-hint`}>{format.hint}</small></button>
        })}</div></div>
      </div>
    </div>
  )
}

function PlaceholderReview({ occurrences, open, selectedIndex, onToggle, onSelect, surfaceName = 'Custom text' }: { occurrences: PlaceholderOccurrence[]; open: boolean; selectedIndex: number | null; onToggle: (open: boolean) => void; onSelect: (index: number) => void; surfaceName?: string }) {
  const count = occurrences.length
  const onListKeyDown = (event: React.KeyboardEvent<HTMLDivElement>) => {
    if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return
    const options = Array.from(event.currentTarget.querySelectorAll<HTMLButtonElement>('[role="option"]'))
    const current = options.indexOf(document.activeElement as HTMLButtonElement)
    event.preventDefault()
    const next = event.key === 'Home' ? 0 : event.key === 'End' ? options.length - 1 : (current + (event.key === 'ArrowDown' ? 1 : -1) + options.length) % options.length
    options[next]?.focus()
  }
  return <section className="placeholder-review" aria-label="Detected placeholders">
    <button type="button" className="placeholder-review-toggle" aria-expanded={open} aria-controls="placeholder-occurrence-list" onClick={() => onToggle(!open)} disabled={count === 0}>
      <CodeIcon aria-hidden="true" />
      <span><strong>{count === 0 ? 'No placeholders found' : `${count} placeholder${count === 1 ? '' : 's'} found`}</strong><small>{count === 0 ? `Type double curly brackets in ${surfaceName} or use Insert placeholder.` : open ? 'Choose an occurrence to inspect it.' : 'Review sources, transforms, and replacements.'}</small></span>
      {count > 0 && <ChevronDownIcon aria-hidden="true" />}
    </button>
    {open && count > 0 && <div id="placeholder-occurrence-list" className="placeholder-occurrence-list" role="listbox" aria-label="Placeholder occurrences" onKeyDown={onListKeyDown}>
      {occurrences.map((occurrence) => <button type="button" role="option" aria-selected={selectedIndex === occurrence.index} className={selectedIndex === occurrence.index ? 'is-selected' : ''} key={`${occurrence.start}-${occurrence.raw}`} onClick={() => onSelect(occurrence.index)}><span className="occurrence-number">{occurrence.index + 1}</span><span className="occurrence-copy"><strong>{occurrence.label}</strong><code>{occurrence.raw}</code></span><span className="occurrence-meta">{occurrence.placeholder ? occurrence.placeholder.regexReplacements.length > 0 ? `${occurrence.placeholder.regexReplacements.length} replacement${occurrence.placeholder.regexReplacements.length === 1 ? '' : 's'}` : occurrence.placeholder.transformName ? 'Transformed' : 'Plain' : 'Raw syntax'}</span></button>)}
    </div>}
  </section>
}

function RawPlaceholderInspector({ occurrence, surfaceName = 'Custom text' }: { occurrence: PlaceholderOccurrence; surfaceName?: string }) {
  return <section className="placeholder-inspector raw-placeholder-inspector" aria-label="Edit placeholder">
    <div className="placeholder-inspector-heading"><div><strong>Raw placeholder</strong><span>This occurrence uses syntax the visual inspector cannot safely rewrite.</span></div><code>{occurrence.raw}</code></div>
    <p>Edit it directly in {surfaceName}. Its exact syntax remains untouched when you review other placeholders.</p>
  </section>
}

function regexBuilderPart(value: string): string {
  let encoded = ''
  for (let index = 0; index < value.length; index += 1) {
    const character = value[index]
    if (character === '|' && value[index + 1] === '|') {
      let precedingSlashes = 0
      for (let slashIndex = encoded.length - 1; slashIndex >= 0 && encoded[slashIndex] === '\\'; slashIndex -= 1) precedingSlashes += 1
      if (precedingSlashes % 2 === 0) {
        encoded += '\\|\\|'
        index += 1
        continue
      }
    }
    encoded += character
  }
  let trailingSlashes = 0
  for (let index = encoded.length - 1; index >= 0 && encoded[index] === '\\'; index -= 1) trailingSlashes += 1
  if (trailingSlashes % 2 === 1) encoded += '\\'
  return encoded
}

function PlaceholderIndexField({ placeholder, onChange }: { placeholder: EditablePlaceholder; onChange: (placeholder: EditablePlaceholder) => void }) {
  const sourceValue = placeholder.format ?? ''
  const [draftValue, setDraftValue] = useState(sourceValue)
  const fieldIdentity = `${placeholder.start}-${placeholder.key}`
  const errorId = `placeholder-index-error-${placeholder.start}`
  const hintId = `placeholder-index-hint-${placeholder.start}`

  useEffect(() => {
    setDraftValue(sourceValue)
  }, [fieldIdentity, sourceValue])

  const invalid = draftValue !== '' && !/^\d+$/.test(draftValue)

  return <label className="placeholder-argument-field">Source index
    <input
      aria-label="Placeholder index"
      aria-invalid={invalid || undefined}
      aria-describedby={invalid ? errorId : hintId}
      inputMode="numeric"
      pattern="[0-9]*"
      value={draftValue}
      onChange={(event) => {
        const nextValue = event.target.value
        setDraftValue(nextValue)
        if (nextValue === '' || /^\d+$/.test(nextValue)) {
          onChange({ ...placeholder, format: nextValue || undefined })
        }
      }}
      placeholder="Latest"
    />
    {invalid
      ? <small className="placeholder-index-validation" id={errorId} role="status">Use digits only (0 or greater). The placeholder stays unchanged until this is valid.</small>
      : <small id={hintId}>Optional, zero-based. Leave empty for the current value.</small>}
  </label>
}

function PlaceholderInspector({ placeholder, onChange, groupId, checkRegex }: { placeholder: EditablePlaceholder; onChange: (placeholder: EditablePlaceholder) => void; groupId: ActionGroup; checkRegex?: RegexCheck }) {
  const isUrl = groupId === 'urls'
  const pendingSelectionRef = useRef<{ index: number; caret: number } | null>(null)
  const replacementTextareaRefs = useRef(new Map<number, HTMLTextAreaElement>())
  useLayoutEffect(() => {
    const pending = pendingSelectionRef.current
    if (!pending) return
    const element = replacementTextareaRefs.current.get(pending.index)
    if (!element) return
    element.setSelectionRange(pending.caret, pending.caret)
    pendingSelectionRef.current = null
  }, [placeholder])
  const regexFeedback = useRegexValidation(placeholder.regexReplacements.map((stage) => stage.find), checkRegex)
  const updateStage = (index: number, next: ReplacementStage) => onChange({ ...placeholder, regexReplacements: placeholder.regexReplacements.map((stage, stageIndex) => stageIndex === index ? next : stage) })
  const moveStage = (index: number, direction: -1 | 1) => {
    const target = index + direction
    if (target < 0 || target >= placeholder.regexReplacements.length) return
    const stages = [...placeholder.regexReplacements]
    ;[stages[index], stages[target]] = [stages[target], stages[index]]
    onChange({ ...placeholder, regexReplacements: stages })
  }
  const builtInSource = placeholders.some((source) => source.key === placeholder.key)
  const xmlSource = placeholder.xmlTag !== undefined
  const customSource = !builtInSource && !xmlSource && placeholder.key !== 'date'
  const knownTransform = !placeholder.transformName || placeholderTransforms.some((transform) => transform.key === placeholder.transformName)
  const indexedSource = ['actionResult', 'folderName', 'folderPath'].includes(placeholder.key)
  const sourceValue = placeholder.key === 'date' ? `date:${placeholder.format ?? 'short'}` : placeholder.key
  const currentDateFormat = placeholder.key === 'date' ? placeholder.format ?? 'short' : null
  const setSource = (value: string) => {
    if (value.startsWith('date:')) {
      onChange({ ...placeholder, key: 'date', format: value.slice('date:'.length) || 'short' })
      return
    }
    const preserveIndex = value === placeholder.key && ['actionResult', 'folderName', 'folderPath'].includes(value)
    onChange({ ...placeholder, key: value, format: preserveIndex ? placeholder.format : undefined })
  }
  return <section className="placeholder-inspector" aria-label="Edit placeholder">
    <div className="placeholder-inspector-heading"><div><strong>Occurrence inspector</strong><span>Changes apply only to the selected occurrence.</span></div><code>{placeholder.raw}</code></div>
    <div className="placeholder-inspector-grid">
      {xmlSource
        ? <div className="placeholder-fixed-source"><span>XML tag</span><code>{placeholder.xmlTag}</code></div>
        : customSource
          ? <div className="placeholder-fixed-source"><span>Source</span><code>{placeholder.key}</code></div>
        : <label>Source<select aria-label="Placeholder source" value={sourceValue} onChange={(event) => setSource(event.target.value)}>{placeholderGroups.map((group) => <optgroup label={group.label} key={group.label}>{group.items.map((item) => <option key={item.key} value={item.key}>{item.label}</option>)}</optgroup>)}<optgroup label="Date and time">{currentDateFormat && !dateFormats.some((format) => format.value === currentDateFormat) && <option value={`date:${currentDateFormat}`}>Custom date · {currentDateFormat}</option>}{dateFormats.map((format) => <option key={format.value} value={`date:${format.value}`}>{format.label}</option>)}</optgroup></select></label>}
      <label>Transform<select aria-label="Placeholder transform" value={placeholder.transformName ?? ''} onChange={(event) => onChange({ ...placeholder, transformName: event.target.value || undefined })}><option value="">No transform</option>{!knownTransform && placeholder.transformName && <option value={placeholder.transformName}>Custom · {placeholder.transformName}</option>}{['Text case', 'Identifiers', 'Titles', 'Specialized'].map((group) => <optgroup label={group} key={group}>{placeholderTransforms.filter((item) => item.group === group).map((item) => <option key={item.key} value={item.key}>{item.label}</option>)}</optgroup>)}</select></label>
      {groupId !== 'inserts' && !isUrl && <label>Escaping
        <select aria-label="Placeholder escaping" value={placeholder.prefixType ?? ''} onChange={(event) => {
          const value = event.target.value
          onChange({ ...placeholder, prefixType: value === 'raw' || value === 'json' ? value : undefined })
        }}>
          <option value="">Default</option>
          <option value="json">JSON string</option>
          <option value="raw">Raw</option>
        </select>
        <small>{placeholder.prefixType === 'raw'
          ? groupId === 'shortcuts' ? 'Passes the value unchanged.' : 'Only use trusted values. Raw text can change the code that runs.'
          : placeholder.prefixType === 'json' ? 'Escapes the value for use inside a JSON string.'
          : groupId === 'shortcuts' ? 'Passes plain text.' : 'Escapes text for use inside double quotes.'}</small>
      </label>}
      {indexedSource && <PlaceholderIndexField placeholder={placeholder} onChange={onChange} />}
      {customSource && placeholder.format !== undefined && <label className="placeholder-argument-field">Argument<input aria-label="Placeholder argument" value={placeholder.format} onChange={(event) => onChange({ ...placeholder, format: event.target.value || undefined })} /><small>Preserved after the custom source name.</small></label>}
    </div>
    <div className="replacement-editor"><div className="replacement-editor-heading"><div><strong>Regex replacements</strong><span>{placeholder.regexReplacements.length === 0 ? 'No replacements' : `${placeholder.regexReplacements.length} stage${placeholder.regexReplacements.length === 1 ? '' : 's'} · applied top to bottom`}</span></div><button type="button" className="text-button" onClick={() => onChange({ ...placeholder, regexReplacements: [...placeholder.regexReplacements, { find: '', replace: '' }] })}><PlusIcon aria-hidden="true" /> Add replacement</button></div>
      {placeholder.regexReplacements.length === 0 && <div className="replacement-empty"><span>Use replacements for cleanup that a single transform cannot handle.</span><small>Capture text with parentheses, reuse it with <code>{'${1}'}</code>, or transform a capture with <code>{'${1::uppercase}'}</code>.</small></div>}
      {placeholder.regexReplacements.map((stage, index) => {
        const feedback = regexFeedback(stage.find)
        const note = !stage.find ? 'Add a find pattern to use this replacement.' : feedback?.message
        const noteId = `replacement-pattern-status-${placeholder.start}-${index}`
        const replacementValue = stage.replace
        const replacementHint = isUrl
          ? <>Type <code>\n</code> for a line break. Type <code>\\n</code> for a literal backslash+n.</>
          : <>Use <code>{'${1}'}</code> for a capture group, or <code>{'${1::titleCase}'}</code> to transform it. Type <code>\n</code> for a line break.</>
        return <div className="replacement-stage" key={index}><div className="replacement-stage-heading"><strong>Replacement {index + 1}</strong><div><button type="button" className="stage-icon-action" aria-label={`Move replacement ${index + 1} up`} disabled={index === 0} onClick={() => moveStage(index, -1)}><ArrowUpIcon aria-hidden="true" /></button><button type="button" className="stage-icon-action" aria-label={`Move replacement ${index + 1} down`} disabled={index === placeholder.regexReplacements.length - 1} onClick={() => moveStage(index, 1)}><ArrowDownIcon aria-hidden="true" /></button><button type="button" className="stage-icon-action stage-icon-remove" aria-label={`Remove replacement ${index + 1}`} onClick={() => onChange({ ...placeholder, regexReplacements: placeholder.regexReplacements.filter((_, stageIndex) => stageIndex !== index) })}><Cross2Icon aria-hidden="true" /></button></div></div><div className="replacement-stage-fields"><label>Find pattern<textarea aria-label={`Find pattern ${index + 1}`} aria-invalid={feedback?.kind === 'invalid' || undefined} aria-describedby={note ? noteId : undefined} value={stage.find} onChange={(event) => updateStage(index, { ...stage, find: event.target.value })} rows={3} placeholder="e.g. \\s+$" />{note && <small id={noteId} className={feedback?.kind === 'invalid' ? 'regex-validation' : 'regex-note'} role="status">{note}</small>}</label><label>Replace with<textarea ref={(element) => { if (element) replacementTextareaRefs.current.set(index, element); else replacementTextareaRefs.current.delete(index) }} aria-label={`Replacement text ${index + 1}`} value={replacementValue} onChange={(event) => {
          const element = event.currentTarget
          const input = element.value
          const inputCaret = element.selectionStart
          const parsed = parseMacrowhisperReplacement(input)
          const caret = parseMacrowhisperReplacement(input.slice(0, inputCaret)).length
          pendingSelectionRef.current = { index, caret }
          updateStage(index, { ...stage, replace: parsed })
        }} rows={3} placeholder="Leave empty to remove matches" /><small>{replacementHint}</small></label></div></div>
      })}
    </div>
  </section>
}

function ActionOverflowMenu({ actionName, pinned, onTogglePin, onDuplicate, onDelete, mutationsDisabled = false }: {
  actionName: string
  pinned: boolean
  onTogglePin: () => void
  onDuplicate?: () => void
  onDelete?: () => void
  mutationsDisabled?: boolean
}) {
  const [open, setOpen] = useState(false)
  const rootRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  const menuRef = useRef<HTMLDivElement>(null)
  const menuId = `action-menu-${actionName.replace(/[^a-zA-Z0-9_-]/g, '-')}`

  useEffect(() => {
    if (!open) return
    const frame = requestAnimationFrame(() => menuRef.current?.querySelector<HTMLButtonElement>('[role="menuitem"]:not([disabled])')?.focus({ preventScroll: true }))
    const closeOnPointerDown = (event: PointerEvent) => {
      if (!rootRef.current?.contains(event.target as Node)) setOpen(false)
    }
    document.addEventListener('pointerdown', closeOnPointerDown)
    return () => {
      cancelAnimationFrame(frame)
      document.removeEventListener('pointerdown', closeOnPointerDown)
    }
  }, [open])

  const closeAndRestoreFocus = () => {
    setOpen(false)
    requestAnimationFrame(() => triggerRef.current?.focus({ preventScroll: true }))
  }
  const run = (action: () => void, restoreFocus = true) => {
    setOpen(false)
    if (restoreFocus) triggerRef.current?.focus({ preventScroll: true })
    action()
  }
  const onMenuKeyDown = (event: React.KeyboardEvent<HTMLDivElement>) => {
    if (event.key === 'Escape') {
      event.preventDefault()
      closeAndRestoreFocus()
      return
    }
    if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return
    const items = Array.from(event.currentTarget.querySelectorAll<HTMLButtonElement>('[role="menuitem"]:not([disabled])'))
    if (items.length === 0) return
    const current = items.indexOf(document.activeElement as HTMLButtonElement)
    const next = event.key === 'Home'
      ? 0
      : event.key === 'End'
        ? items.length - 1
        : (current + (event.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length
    event.preventDefault()
    items[next]?.focus()
  }

  return <div className="action-menu-root" ref={rootRef} onBlur={(event) => {
    if (!event.currentTarget.contains(event.relatedTarget as Node | null)) setOpen(false)
  }}>
    <button ref={triggerRef} type="button" className="quiet-button action-menu-trigger" aria-label={`More actions for ${actionName}`} title="More actions" aria-haspopup="menu" aria-expanded={open} aria-controls={open ? menuId : undefined} onClick={() => setOpen((current) => !current)}><DotsHorizontalIcon aria-hidden="true" /></button>
    {open && <div ref={menuRef} className="action-overflow-menu" id={menuId} role="menu" aria-label={`Actions for ${actionName}`}
      // WebKit blurs the focused item before dispatching a click on another button.
      onMouseDown={(event) => event.preventDefault()} onKeyDown={onMenuKeyDown}>
      <button type="button" role="menuitem" onClick={() => run(onTogglePin)}>{pinned ? 'Unpin action' : 'Pin action'}</button>
      {onDuplicate && <button type="button" role="menuitem" disabled={mutationsDisabled} onClick={() => run(onDuplicate, false)}>Duplicate</button>}
      {onDelete && <button type="button" role="menuitem" className="is-destructive" disabled={mutationsDisabled} onClick={() => run(onDelete)}>Delete</button>}
    </div>}
  </div>
}

function TriggerRowActions({ menuId, itemLabel, excluded, onExceptionChange, onRemove }: {
  menuId: string
  itemLabel: string
  excluded: boolean
  onExceptionChange?: (excluded: boolean) => void
  onRemove?: () => void
}) {
  const [open, setOpen] = useState(false)
  const rootRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  const menuRef = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (!open) return
    const frame = requestAnimationFrame(() => menuRef.current?.querySelector<HTMLButtonElement>('[role="menuitem"]')?.focus({ preventScroll: true }))
    const closeOnPointerDown = (event: PointerEvent) => {
      if (!rootRef.current?.contains(event.target as Node)) setOpen(false)
    }
    document.addEventListener('pointerdown', closeOnPointerDown)
    return () => {
      cancelAnimationFrame(frame)
      document.removeEventListener('pointerdown', closeOnPointerDown)
    }
  }, [open])

  const closeAndRestoreFocus = () => {
    setOpen(false)
    requestAnimationFrame(() => triggerRef.current?.focus({ preventScroll: true }))
  }
  const onMenuKeyDown = (event: React.KeyboardEvent<HTMLDivElement>) => {
    if (event.key === 'Escape') {
      event.preventDefault()
      closeAndRestoreFocus()
      return
    }
    if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return
    const items = Array.from(event.currentTarget.querySelectorAll<HTMLButtonElement>('[role="menuitem"]'))
    if (items.length === 0) return
    const current = items.indexOf(document.activeElement as HTMLButtonElement)
    const next = event.key === 'Home'
      ? 0
      : event.key === 'End'
        ? items.length - 1
        : (current + (event.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length
    event.preventDefault()
    items[next]?.focus()
  }

  return <div className="trigger-row-actions" ref={rootRef} onBlur={(event) => {
    if (!event.currentTarget.contains(event.relatedTarget as Node | null)) setOpen(false)
  }}>
    <button ref={triggerRef} type="button" className="icon-button trigger-row-menu-button" aria-label={`Actions for ${itemLabel}`} aria-haspopup="menu" aria-expanded={open} aria-controls={open ? menuId : undefined} onClick={() => setOpen((current) => !current)}><DotsHorizontalIcon aria-hidden="true" /></button>
    {open && <div ref={menuRef} className="trigger-row-menu" id={menuId} role="menu" aria-label={`Actions for ${itemLabel}`} onKeyDown={onMenuKeyDown}>
      {onExceptionChange && <button type="button" role="menuitem" onClick={() => { onExceptionChange(!excluded); closeAndRestoreFocus() }}>{excluded ? 'Match normally' : 'Make exception'}</button>}
      {onRemove && <button type="button" role="menuitem" className="is-destructive" onClick={() => { setOpen(false); onRemove() }}>Remove {itemLabel.replace(/ \d+$/, '')}</button>}
    </div>}
  </div>
}

function TriggerTokenRows({ field, rows, onChange, onCommit, onPlacementChange, onExceptionChange, onAdd, onRemove, checkRegex }: {
  field: TriggerField
  rows: TriggerToken[]
  onChange: (index: number, next: TriggerToken) => void
  onCommit: () => void
  onPlacementChange: (index: number, placement: VoicePhrasePlacement) => void
  onExceptionChange: (index: number, excluded: boolean) => void
  onAdd: (kind?: 'literal' | 'regex') => void
  onRemove: (index: number) => void
  checkRegex?: RegexCheck
}) {
  const isVoice = field === 'triggerVoice'
  const addLabel = field === 'triggerVoice' ? 'phrase' : field === 'triggerApps' ? 'app' : field === 'triggerModes' ? 'mode' : 'URL'
  const configuredRows = rows.filter((row) => row.value.trim() !== '')
  const onlyExceptions = configuredRows.length > 0 && configuredRows.every((row) => row.excluded)
  const hasVoiceRegex = isVoice && rows.some((row) => row.kind === 'regex')
  const regexHelpId = `${field}-regex-help`
  const regexFeedback = useRegexValidation(rows.filter((row) => (field === 'triggerVoice' && row.kind === 'regex') || field === 'triggerApps' || field === 'triggerModes').map((row) => row.value), checkRegex)

  const listRef = useRef<HTMLDivElement>(null)
  const removeAndRestoreFocus = (index: number) => {
    onRemove(index)
    requestAnimationFrame(() => {
      const actions = listRef.current?.querySelectorAll<HTMLButtonElement>('.trigger-row-menu-button')
      actions?.[Math.min(index, actions.length - 1)]?.focus({ preventScroll: true })
      if (actions?.length === 0) listRef.current?.querySelector<HTMLButtonElement>('.add-trigger-button')?.focus({ preventScroll: true })
    })
  }

  return <div className="trigger-token-list" ref={listRef}>
    {rows.map((row, index) => {
      const isVoiceRegex = isVoice && row.kind === 'regex'
      const singular = isVoiceRegex ? 'voice regular expression' : isVoice ? 'voice phrase' : field === 'triggerApps' ? 'front app' : field === 'triggerModes' ? 'Superwhisper mode' : 'browser URL'
      const feedback = (isVoiceRegex || field === 'triggerApps' || field === 'triggerModes') ? regexFeedback(row.value, triggerRegexPatternWarning) : null
      const warningId = `${field}-value-${index}-warning`
      const describedBy = [isVoiceRegex ? regexHelpId : null, feedback ? warningId : null].filter(Boolean).join(' ') || undefined
      return <div className={`trigger-token-row${isVoice ? ' voice-trigger-token-row' : ''}${isVoiceRegex ? ' is-regex' : ''}`} key={`${field}-${index}`}>
        <div className={`trigger-value-control${row.excluded ? ' is-exception' : ''}${feedback?.kind === 'invalid' ? ' is-invalid' : ''}`}>
          {isVoiceRegex && <span className="trigger-kind-badge">Regex</span>}
          {row.excluded && <span className="trigger-exception-badge">Except</span>}
          <input id={`${field}-value-${index}`} aria-label={`${singular} ${index + 1}`} aria-invalid={feedback?.kind === 'invalid' || undefined} aria-describedby={describedBy} value={row.value} onChange={(event) => onChange(index, { ...row, value: event.target.value })} onBlur={onCommit} onKeyDown={(event) => { if (event.key === 'Enter') { event.preventDefault(); event.currentTarget.blur() } }} placeholder={isVoiceRegex ? '^(reply|respond)\\s+(.+)$' : triggerLabels[field].placeholder} />
        </div>
        {isVoice && !isVoiceRegex && <label className="phrase-placement"><span className="sr-only">{`Placement for voice phrase ${index + 1}`}</span><select aria-label={`Placement for voice phrase ${index + 1}`} value={row.placement ?? 'beginning'} onChange={(event) => onPlacementChange(index, event.target.value as VoicePhrasePlacement)}><option value="beginning">Beginning</option><option value="end">End</option></select></label>}
        <TriggerRowActions menuId={`${field}-row-${index}-actions`} itemLabel={`${singular} ${index + 1}`} excluded={row.excluded} onExceptionChange={isVoiceRegex ? undefined : (excluded) => onExceptionChange(index, excluded)} onRemove={() => removeAndRestoreFocus(index)} />
        {feedback && <small id={warningId} className={`${feedback.kind === 'invalid' ? 'regex-validation' : 'regex-note'} trigger-token-warning`} role="status">{feedback.message}</small>}
      </div>
    })}
    {isVoice ? <div className="trigger-add-actions"><button type="button" className="text-button add-trigger-button" onClick={() => onAdd('literal')}><PlusIcon aria-hidden="true" /> Add phrase</button><button type="button" className="text-button add-trigger-button" onClick={() => onAdd('regex')}><PlusIcon aria-hidden="true" /> Add regular expression</button></div> : <button type="button" className="text-button add-trigger-button" onClick={() => onAdd()}><PlusIcon aria-hidden="true" /> Add {addLabel}</button>}
    {(hasVoiceRegex || onlyExceptions) && <div className="trigger-context-notes">
      {hasVoiceRegex && <small id={regexHelpId} className="trigger-context-note"><InfoCircledIcon aria-hidden="true" /><span>Regex matches as written and stays in the dictation.</span></small>}
      {onlyExceptions && <small className="trigger-context-note"><InfoCircledIcon aria-hidden="true" /><span>Exceptions only. This trigger matches when none of these values match.</span></small>}
    </div>}
  </div>
}

interface TriggerEditorProps {
  action: ActionConfig
  selectedName: string
  actionPath: (field: string) => string[]
  drafts: Record<string, DraftEntry>
  valueFor: (path: string[]) => FieldValue
  setDraftValue: (path: string[], value: FieldValue) => void
  commitField: (path: string[], value: FieldValue) => Promise<boolean>
  revertField: (path: string[]) => void
  retryField: (path: string[]) => void
  resyncField: (path: string[]) => void
  open: boolean
  onToggle: (open: boolean) => void
  checkRegex?: RegexCheck
}

function TriggerEditor({ action, selectedName, actionPath, drafts, valueFor, setDraftValue, commitField, revertField, retryField, resyncField, open, onToggle, checkRegex }: TriggerEditorProps) {
  const [pendingFields, setPendingFields] = useState<TriggerField[]>([])
  const [removingFields, setRemovingFields] = useState<TriggerField[]>([])
  const [rows, setRows] = useState<Record<TriggerField, TriggerToken[]>>(() => Object.fromEntries(triggerFields.map((field) => {
    const analysis = analyzeTriggerExpression(displayValue(valueFor(actionPath(field))), field)
    return [field, analysis.kind === 'tokens' ? analysis.rows : []]
  })) as Record<TriggerField, TriggerToken[]>)
  const rowsActionRef = useRef(selectedName)
  const rawSignature = triggerFields.map((field) => displayValue(action[field])).join('\u001e')
  useEffect(() => {
    const actionChanged = rowsActionRef.current !== selectedName
    rowsActionRef.current = selectedName
    setRows((current) => Object.fromEntries(triggerFields.map((field) => {
      const analysis = analyzeTriggerExpression(displayValue(action[field]), field)
      const savedRows = analysis.kind === 'tokens' ? analysis.rows : []
      if (!open || actionChanged) return [field, savedRows]
      let savedIndex = 0
      const rowsInLocalOrder = current[field].flatMap((row) => {
        if (row.value.trim() === '') return [row]
        const savedRow = savedRows[savedIndex]
        savedIndex += 1
        return savedRow ? [savedRow] : []
      })
      return [field, [...rowsInLocalOrder, ...savedRows.slice(savedIndex)]]
    })) as Record<TriggerField, TriggerToken[]>)
    if (!open || actionChanged) setPendingFields([])
    setRemovingFields([])
  }, [selectedName, rawSignature, open])

  useEffect(() => {
    if (open) return
    setRows(Object.fromEntries(triggerFields.map((field) => {
      const analysis = analyzeTriggerExpression(displayValue(valueFor(actionPath(field))), field)
      return [field, analysis.kind === 'tokens' ? analysis.rows : []]
    })) as Record<TriggerField, TriggerToken[]>)
    setPendingFields([])
  }, [open, selectedName])

  const updateRows = (field: TriggerField, nextRows: TriggerToken[]) => {
    setRows((current) => ({ ...current, [field]: nextRows }))
    const serialized = serializeTriggerTokens(nextRows, field)
    const path = actionPath(field)
    const entry = drafts[pathKey(path)]
    if (serialized !== displayValue(action[field]) || entry?.status === 'dirty') setDraftValue(path, serialized)
  }
  const commitRows = (field: TriggerField, nextRows = rows[field]) => {
    const serialized = serializeTriggerTokens(nextRows, field)
    if (!serialized && !displayValue(action[field]) && pendingFields.includes(field)) return
    const path = actionPath(field)
    const entry = drafts[pathKey(path)]
    if (entry?.status !== 'dirty' && serialized === displayValue(action[field])) return
    void commitField(path, serialized)
    setPendingFields((current) => serialized ? current.filter((item) => item !== field) : current)
  }
  const updatePlacement = (field: TriggerField, index: number, placement: VoicePhrasePlacement) => {
    const nextRows = rows[field].map((row, rowIndex) => rowIndex === index ? { ...row, placement } : row)
    updateRows(field, nextRows)
    commitRows(field, nextRows)
  }
  const updateException = (field: TriggerField, index: number, excluded: boolean) => {
    const nextRows = rows[field].map((row, rowIndex) => rowIndex === index ? { ...row, excluded } : row)
    updateRows(field, nextRows)
    commitRows(field, nextRows)
  }
  const removeRow = (field: TriggerField, index: number) => {
    const nextRows = rows[field].filter((_, rowIndex) => rowIndex !== index)
    if (nextRows.length === 0 && !displayValue(action[field]) && pendingFields.includes(field)) {
      setRows((current) => ({ ...current, [field]: [] }))
      setPendingFields((current) => current.filter((item) => item !== field))
      revertField(actionPath(field))
      return
    }
    updateRows(field, nextRows)
    commitRows(field, nextRows)
  }
  const removeField = (field: TriggerField) => {
    const wasPendingOnly = pendingFields.includes(field) && !displayValue(action[field])
    setPendingFields((current) => current.filter((item) => item !== field))
    if (wasPendingOnly) {
      setRows((current) => ({ ...current, [field]: [] }))
      revertField(actionPath(field))
      return
    }
    setRemovingFields((current) => current.includes(field) ? current : [...current, field])
    void commitField(actionPath(field), '').then((saved) => {
      if (!saved) return
      setRemovingFields((current) => current.filter((item) => item !== field))
      setRows((current) => ({ ...current, [field]: [] }))
    })
  }
  const configuredCount = triggerFields.reduce((count, field) => count + (displayValue(valueFor(actionPath(field))) ? 1 : 0), 0)
  const configuredFields = triggerFields.filter((field) => displayValue(valueFor(actionPath(field))))
  const visibleFields = [...configuredFields, ...pendingFields.filter((field) => !configuredFields.includes(field)), ...removingFields.filter((field) => !configuredFields.includes(field) && !pendingFields.includes(field))]
  const availableFields = triggerFields.filter((field) => !visibleFields.includes(field))
  const logicValue = valueFor(actionPath('triggerLogic'))
  const logic = displayValue(logicValue)
  const logicInvalid = logicValue !== null && logicValue !== undefined && logic !== 'or' && logic !== 'and'
  const summary = configuredCount === 0
    ? 'No triggers'
    : configuredCount === 1
      ? logicInvalid ? '1 trigger type · Logic needs review' : '1 trigger type'
      : `${configuredCount} trigger types · ${logicInvalid ? 'Logic needs review' : logic === 'and' ? 'All types must match' : 'Any type can match'}`
  const stateFor = (field: string) => {
    const path = actionPath(field)
    return <FieldState entry={drafts[pathKey(path)]} onRevert={() => { revertField(path); setRemovingFields((current) => current.filter((item) => item !== field)) }} onRetry={() => retryField(path)} onResync={() => { resyncField(path); setRemovingFields((current) => current.filter((item) => item !== field)) }} errorId={fieldErrorId(path)} />
  }
  return <div className="editor-section insert-disclosure-section settings-section"><Disclosure title="Triggers" subtitle="Match a phrase, app, mode, or URL." meta={summary} open={open} onToggle={onToggle} variant="defaults">
    {visibleFields.length === 0 && availableFields.length > 0 && <div className="section-empty insertion-empty-state trigger-empty-state"><div className="insertion-empty-copy"><strong>No triggers configured</strong></div><TriggerAddControl fields={availableFields} onAdd={(field) => {
      setPendingFields((current) => [...current, field])
      setRows((current) => ({ ...current, [field]: [{ value: '', excluded: false, ...(field === 'triggerVoice' ? { placement: 'beginning' as const } : {}) }] }))
    }} /></div>}
    <div className="configured-list trigger-configured-list">{visibleFields.map((field) => {
      const path = actionPath(field)
      const raw = displayValue(valueFor(path))
      const analysis = analyzeTriggerExpression(raw, field)
      const savedAnalysis = analyzeTriggerExpression(displayValue(action[field]), field)
      const labelId = `${field}-trigger-label`
      const removing = removingFields.includes(field)
      const unreadable = (analysis.kind === 'unreadable' || (removing && savedAnalysis.kind === 'unreadable')) && !pendingFields.includes(field)
      return <div className="configured-item trigger-configured-item" key={field}>
        <div className="trigger-field" role="group" aria-labelledby={labelId}>
          <div className="trigger-copy"><strong id={labelId}>{triggerLabels[field].label}</strong><span>{triggerLabels[field].description}</span><div className="trigger-status">{stateFor(field)}</div></div>
          <div className="trigger-control">
            {unreadable ? <div className="trigger-recovery" role="group" aria-labelledby={`${field}-recovery-title`}>
              <div><strong id={`${field}-recovery-title`}>{triggerLabels[field].label} couldn’t be read</strong><span>This saved trigger cannot be shown as visual rows. Remove it and add the values again, or edit macrowhisper.json directly.</span></div>
              <div className="trigger-recovery-actions"><button type="button" className="quiet-button compact" disabled={removing} onClick={() => removeField(field)}>Remove trigger</button><a className="text-button condition-reference-link" href="https://github.com/ognistik/macrowhisper/blob/main/docs/triggers-and-conditions.md#triggers" target="_blank" rel="noreferrer">Trigger documentation <UpdateIcon aria-hidden="true" /></a></div>
            </div> : <>
              <TriggerTokenRows field={field} rows={rows[field]} onChange={(index, next) => updateRows(field, rows[field].map((row, rowIndex) => rowIndex === index ? next : row))} onCommit={() => commitRows(field)} onPlacementChange={(index, placement) => updatePlacement(field, index, placement)} onExceptionChange={(index, excluded) => updateException(field, index, excluded)} onAdd={(kind = 'literal') => setRows((current) => ({ ...current, [field]: [...current[field], { value: '', excluded: false, ...(field === 'triggerVoice' && kind === 'regex' ? { kind: 'regex' as const } : field === 'triggerVoice' ? { placement: 'beginning' as const } : {}) }] }))} onRemove={(index) => removeRow(field, index)} checkRegex={checkRegex} />
            </>}
          </div>
          {!unreadable && <button type="button" className="remove-configured trigger-group-remove" aria-label={`Remove ${triggerLabels[field].label} trigger`} disabled={removing} onClick={() => removeField(field)}><Cross2Icon aria-hidden="true" /></button>}
        </div>
      </div>
    })}</div>
    {visibleFields.length > 0 && availableFields.length > 0 && <div className="trigger-footer"><TriggerAddControl compact fields={availableFields} onAdd={(field) => {
      setPendingFields((current) => [...current, field])
      setRows((current) => ({ ...current, [field]: current[field].length ? current[field] : [{ value: '', excluded: false, ...(field === 'triggerVoice' ? { placement: 'beginning' as const } : {}) }] }))
    }} /></div>}
    {(configuredCount >= 2 || logicInvalid) && <div className="logic-row trigger-logic-row"><div><strong>Trigger logic</strong><span>Choose how different trigger types combine.</span></div><div className="trigger-logic-control"><select aria-label="Trigger logic" aria-invalid={logicInvalid} aria-describedby={logicInvalid ? 'trigger-logic-error' : undefined} value={logicInvalid ? (logic === '' ? EMPTY_CHOICE : logic) : logic === 'and' ? 'and' : 'or'} onChange={(event) => { void commitField(actionPath('triggerLogic'), event.target.value) }}>{logicInvalid && <option value={logic === '' ? EMPTY_CHOICE : logic} disabled>Invalid saved value{logic ? ` (${logic})` : ' (empty)'}</option>}<option value="or">Any type can match (default)</option><option value="and">All types must match</option></select><div className="trigger-logic-status">{stateFor('triggerLogic')}</div></div></div>}
    {logicInvalid && <div id="trigger-logic-error" className="inline-field-error" role="alert"><ExclamationTriangleIcon aria-hidden="true" />Choose Any type can match or All types must match to repair the saved Trigger logic.</div>}
  </Disclosure></div>
}

function TriggerAddControl({ fields, onAdd, compact = false }: { fields: TriggerField[]; onAdd: (field: TriggerField) => void; compact?: boolean }) {
  return <label className={`add-setting-control insertion-add-control trigger-add-control${compact ? ' is-compact' : ''}`}><span className="sr-only">Add trigger</span><PlusIcon aria-hidden="true" /><select aria-label="Add trigger" value="" onChange={(event) => { const field = event.target.value as TriggerField; if (field) onAdd(field) }}><option value="">Add trigger{compact ? '' : '…'}</option>{fields.map((field) => <option key={field} value={field}>{triggerLabels[field].label}</option>)}</select></label>
}

function SourcePill({ source, groupId = 'inserts' }: { source: 'custom' | 'inherited' | 'template' | 'invalid'; groupId?: ActionGroup }) {
  const label = source === 'custom' ? (groupId !== 'inserts' ? 'Custom settings' : 'Custom override') : source === 'inherited' ? groupId !== 'inserts' ? 'No settings added' : 'Insertion settings: Defaults' : source === 'template' ? 'Built-in template' : 'Needs repair'
  return <span className={`source-pill source-${source}`}>{source === 'invalid' ? <ExclamationTriangleIcon aria-hidden="true" /> : source === 'template' ? <RocketIcon aria-hidden="true" /> : source === 'inherited' ? <ResetIcon aria-hidden="true" /> : <CheckIcon aria-hidden="true" />}{label}</span>
}

function FieldLifecycle({ status }: { status: 'idle' | 'saving' | 'saved' }) {
  const previewMode = useContext(PreviewModeContext)
  if (status === 'idle') return null
  return <span role="status" className={`field-state field-state-${status === 'saving' ? 'saving' : 'saved'}`}>{status === 'saving' ? (previewMode ? 'Updating preview…' : 'Saving…') : <><CheckIcon aria-hidden="true" /> {previewMode ? 'Updated in preview' : 'Saved'}</>}</span>
}

function OverrideField({ field, path, value, inheritedValue, entry, meta, pending = false, onChoice, onText, onBlur, onRevert, onRetry, onResync, folderPickerPreview, chooseDirectory, disabled = false, disabledNote, utility }: { field: string; path: string[]; value: FieldValue; inheritedValue: Scalar; entry?: DraftEntry; meta: { label: string; description: string }; pending?: boolean; onChoice: (value: FieldValue) => void; onText: (value: string) => void; onBlur: (value: string) => void; onRevert: () => void; onRetry: () => void; onResync: () => void; folderPickerPreview: boolean; chooseDirectory?: (purpose: FolderPickerPurpose) => Promise<string | null>; disabled?: boolean; disabledNote?: string; utility?: ReactNode }) {
  const errorId = fieldErrorId(path)
  const state = <FieldState entry={entry} onRevert={onRevert} onRetry={onRetry} onResync={onResync} errorId={errorId} showError={false} />
  const inputId = path.join('-')
  const numberField = field === 'actionDelay' || field === 'restoreClipboardDelay' || field === 'clipboardAttachmentsPasteDelay' || field === 'scriptWaitTimeout'
  const numberHelpId = `${inputId}-number-help`
  const [numberOpen, setNumberOpen] = useState(value !== null && value !== undefined)
  let control: ReactNode = null

  if (field === 'icon' || field === 'moveTo') {
    control = <NullableTextControl editing={Boolean(entry && entry.status !== 'saved')} kind={field} controlId={inputId} value={value} pending={pending} inheritedValue={inheritedValue} onChoice={onChoice} onText={onText} onBlur={onBlur} ariaLabel={meta.label} errorId={fieldErrorId(path)} revertKey={pathKey(path)} folderPickerPreview={folderPickerPreview} chooseDirectory={chooseDirectory} />
  } else if (numberField) {
    const inheritedNumber = typeof inheritedValue === 'number' ? inheritedValue : Number(inheritedValue)
    const hasInheritedNumber = inheritedValue !== null && inheritedValue !== '' && Number.isFinite(inheritedNumber)
    const showingValue = numberOpen || (value !== null && value !== undefined)
    const numberMode = pending && !numberOpen ? 'pending' : 'custom'
    control = <div className="override-control"><select id={inputId} aria-label={`${meta.label} mode`} value={numberMode} onChange={(event) => { setNumberOpen(true); if (hasInheritedNumber && (pending || event.target.value === CURRENT_DEFAULT_CHOICE)) onChoice(inheritedNumber) }}>{pending && !numberOpen && <option value="pending" disabled>Choose value…</option>}{hasInheritedNumber && <option value={CURRENT_DEFAULT_CHOICE}>{currentDefaultSecondsLabel(inheritedNumber)}</option>}<option value="custom">Custom…</option></select>{showingValue && <><input id={`${inputId}-value`} value={displayValue(value)} inputMode="decimal" onChange={(event) => onText(event.target.value)} onBlur={(event) => { if (!isFieldBlurActionTarget(event.relatedTarget, pathKey(path))) onBlur(event.target.value) }} aria-label={meta.label} aria-describedby={entry?.error ? numberHelpId : undefined} aria-invalid={Boolean(entry?.error)} /><span className="unit">seconds</span></>}</div>
  } else if (field === 'openWith') {
    control = <div className="setting-input-stack"><input id={inputId} aria-label={meta.label} aria-describedby={entry?.error ? errorId : undefined} aria-invalid={Boolean(entry?.error)} value={displayValue(value)} onChange={(event) => onText(event.target.value)} onBlur={(event) => { if (!isFieldBlurActionTarget(event.relatedTarget, pathKey(path))) onBlur(event.target.value) }} placeholder="System default" /></div>
  } else if (booleanFields.has(field)) {
    const selected = value === true
    control = <div className="setting-input-stack"><select id={inputId} aria-label={meta.label} aria-describedby={entry?.error ? fieldErrorId(path) : undefined} value={pending ? 'pending' : selected ? 'on' : 'off'} onChange={(event) => onChoice(event.target.value === 'on')}>{pending && <option value="pending" disabled>Choose value…</option>}<option value="on">{currentDefaultLabel(booleanText(field, true), inheritedValue === true)}</option><option value="off">{currentDefaultLabel(booleanText(field, false), inheritedValue === false)}</option></select></div>
  }

  if (!control) return null
  return <div className="override-field"><div className="override-copy"><div className="override-label"><label htmlFor={inputId}>{meta.label}</label></div><p>{meta.description}</p></div><div className="override-status">{state}</div><fieldset className="template-field override-setting" disabled={disabled}>{control}{numberField && entry?.error && <span id={numberHelpId} className="numeric-field-error" role="alert">{entry.error}</span>}{!numberField && entry?.error && <span id={errorId} className="field-error override-field-error" role="alert">{entry.error}</span>}{disabledNote && <p className="template-note">{disabledNote}</p>}</fieldset>{utility}</div>
}

function Disclosure({ title, subtitle, meta, open, onToggle, children, variant = 'standard' }: { title: string; subtitle: string; meta?: ReactNode; open: boolean; onToggle: (open: boolean) => void; children: ReactNode; variant?: 'standard' | 'defaults' }) {
  return <details className={`disclosure ${variant === 'defaults' ? 'defaults-disclosure' : ''}`} open={open} onToggle={(event) => onToggle((event.currentTarget as HTMLDetailsElement).open)}><summary><span className="disclosure-heading"><strong>{title}</strong>{subtitle && <small>{subtitle}</small>}</span><span className="disclosure-summary-meta">{meta}</span><ChevronDownIcon aria-hidden="true" /></summary><div className="disclosure-body">{children}</div></details>
}

function useModalBehavior(dialogRef: React.RefObject<HTMLElement | null>, initialRef: React.RefObject<HTMLElement | null>, onClose: () => void) {
  useEffect(() => {
    const dialog = dialogRef.current
    if (!dialog) return
    const previous = document.activeElement instanceof HTMLElement ? document.activeElement : null
    const focusable = () => Array.from(dialog.querySelectorAll<HTMLElement>('button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), a[href], [tabindex]:not([tabindex="-1"])'))
    const first = initialRef.current ?? focusable()[0]
    first?.focus()
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') {
        event.preventDefault()
        onClose()
        return
      }
      if (event.key !== 'Tab') return
      const items = focusable()
      if (items.length === 0) return
      const current = document.activeElement
      const index = items.indexOf(current as HTMLElement)
      const nextIndex = event.shiftKey
        ? (index <= 0 ? items.length - 1 : index - 1)
        : (index === items.length - 1 ? 0 : index + 1)
      if (index === -1 || (event.shiftKey && index === 0) || (!event.shiftKey && index === items.length - 1)) {
        event.preventDefault()
        items[nextIndex].focus()
      }
    }
    dialog.addEventListener('keydown', onKeyDown)
    return () => {
      dialog.removeEventListener('keydown', onKeyDown)
      previous?.focus()
    }
  }, [dialogRef, initialRef, onClose])
}

function FolderChooserPreviewDialog({ label, onClose }: { label: string; onClose: () => void }) {
  const dialogRef = useRef<HTMLDialogElement>(null)
  const closeRef = useRef<HTMLButtonElement>(null)
  useModalBehavior(dialogRef, closeRef, onClose)
  return <div className="modal-backdrop" role="presentation"><dialog open ref={dialogRef} className="modal small-modal" aria-modal="true" aria-labelledby="folder-preview-title" aria-describedby="folder-preview-description"><div className="modal-icon neutral"><FolderIcon /></div><h2 id="folder-preview-title">Folder picker preview</h2><p id="folder-preview-description">This Vite preview cannot open the native macOS picker or return a usable path for the {label}. Type or paste the path for now. The connected editor uses this control through the daemon's native folder bridge.</p><div className="modal-actions"><button ref={closeRef} type="button" className="primary-button" onClick={onClose}>Continue typing</button></div></dialog></div>
}

function DeleteDialog({ actionNoun, name, storedName, fixtureBacked, references, onClose, onDelete, busy }: { actionNoun: string; name: string; storedName?: string; fixtureBacked: boolean; references: string[]; onClose: () => void; onDelete: () => void; busy: boolean }) {
  const dialogRef = useRef<HTMLDialogElement>(null)
  const cancelRef = useRef<HTMLButtonElement>(null)
  useModalBehavior(dialogRef, cancelRef, onClose)
  const referenceCount = references.length
  return <div className="modal-backdrop" role="presentation"><dialog open ref={dialogRef} className="modal" aria-modal="true" aria-labelledby="delete-title" aria-describedby="delete-description"><div className="modal-icon"><TrashIcon aria-hidden="true" /></div><h2 id="delete-title">Delete “{name}”?</h2>{storedName && storedName !== name && <p className="stored-action-name">Stored action name: <code>{storedName}</code></p>}<p id="delete-description">{referenceCount > 0 ? `Used in ${referenceCount} ${referenceCount === 1 ? 'place' : 'places'}. Deleting it will clear those links.` : `This removes the ${actionNoun} from the ${fixtureBacked ? 'preview' : 'configuration'}.`}</p>{referenceCount > 0 && <div className="reference-block" role="note"><strong>Affected settings</strong>{references.map((reference) => <span key={reference}>{reference}</span>)}</div>}<div className="modal-actions"><button ref={cancelRef} type="button" className="quiet-button" onClick={onClose}>Cancel</button><button type="button" className="danger-button filled" disabled={busy} onClick={onDelete}>{busy ? 'Deleting…' : referenceCount > 0 ? 'Clear links and delete' : `Delete ${actionNoun}`}</button></div></dialog></div>
}

function NavigationDialog({ target, onClose, onDiscard }: { target: string; onClose: () => void; onDiscard: () => void }) {
  const dialogRef = useRef<HTMLDialogElement>(null)
  const keepRef = useRef<HTMLButtonElement>(null)
  useModalBehavior(dialogRef, keepRef, onClose)
  return <div className="modal-backdrop" role="presentation"><dialog open ref={dialogRef} className="modal small-modal" aria-modal="true" aria-labelledby="navigation-title" aria-describedby="navigation-description"><div className="modal-icon neutral"><ScissorsIcon aria-hidden="true" /></div><h2 id="navigation-title">Leave unsaved changes?</h2><p id="navigation-description">Your draft could not be acknowledged. Keep editing this action or discard the draft before opening “{target}”.</p><div className="modal-actions"><button ref={keepRef} type="button" className="quiet-button" onClick={onClose}>Keep editing</button><button type="button" className="danger-button filled" onClick={onDiscard}>Discard draft</button></div></dialog></div>
}

export { App }
export default App
