import type { ActionGroup } from './model/types'

interface PayloadField {
  initial: string
  exampleName: string
  mode: string
  choice: string
  guidance: string
  label: string
  accessibleLabel: string
  surface: string
  placeholder: string
  summary: string
  emptySummary: string
}

export const payloadFields: Record<ActionGroup, PayloadField> = {
  inserts: {
    initial: '{{swResult}}',
    exampleName: 'e.g. meetingNotes',
    mode: 'text',
    choice: 'Insert custom text',
    guidance: 'Choose a built-in mode or write Custom text. Placeholder helpers only appear for Custom text.',
    label: 'Custom text',
    accessibleLabel: 'Insert payload',
    surface: 'Custom text',
    placeholder: 'Type the text to insert…',
    summary: 'custom text',
    emptySummary: 'Empty payload',
  },
  urls: {
    initial: '',
    exampleName: 'e.g. searchDocs',
    mode: 'url',
    choice: 'Open a URL',
    guidance: 'Placeholder values are URL-encoded by default.',
    label: 'URL',
    accessibleLabel: 'URL to open',
    surface: 'the URL template',
    placeholder: 'https://example.com/?q={{swResult}}',
    summary: 'URL',
    emptySummary: 'No URL entered',
  },
  shortcuts: {
    initial: '{{swResult}}',
    exampleName: 'e.g. Create Note',
    mode: 'input',
    choice: 'Run with input',
    guidance: 'Input is passed as plain text. Empty input skips the Shortcut.',
    label: 'Shortcut input',
    accessibleLabel: 'Shortcut input',
    surface: 'the Shortcut input',
    placeholder: 'Enter text or insert a placeholder…',
    summary: 'With input',
    emptySummary: 'Empty input · Skipped',
  },
  scriptsShell: {
    initial: '',
    exampleName: 'e.g. copyResult',
    mode: 'command',
    choice: 'Run a command',
    guidance: 'Put text placeholders inside double quotes. Macrowhisper escapes their values for Bash.',
    label: 'Shell command',
    accessibleLabel: 'Shell command',
    surface: 'the shell command',
    placeholder: `printf '%s\\n' "{{swResult}}"`,
    summary: 'Bash command',
    emptySummary: 'No command entered',
  },
  scriptsAS: {
    initial: '',
    exampleName: 'e.g. notify',
    mode: 'source',
    choice: 'Run AppleScript',
    guidance: 'Put text placeholders inside double quotes. Macrowhisper escapes their values for AppleScript.',
    label: 'AppleScript source',
    accessibleLabel: 'AppleScript source',
    surface: 'the AppleScript source',
    placeholder: 'display notification "{{swResult}}"',
    summary: 'AppleScript',
    emptySummary: 'No source entered',
  },
}

export function payloadModeFor(group: ActionGroup, value: string): string {
  if (value === '.none') return 'none'
  if (group === 'inserts' && value === '.autoPaste') return 'autoPaste'
  if (group === 'shortcuts' && value.trim() === '.run') return 'run'
  return payloadFields[group].mode
}

export function payloadDetail(group: ActionGroup, value: string, context: 'picker' | 'list' | 'pin' = 'picker'): string {
  const mode = payloadModeFor(group, value)
  if (mode === 'run') return 'Run without input'
  if (mode !== 'autoPaste' && mode !== 'none') return ''
  const label = mode === 'autoPaste' ? 'Auto-paste' : 'Do nothing'
  if (context === 'pin') return label
  return label + (context === 'list' ? ' · Template' : ' template')
}
