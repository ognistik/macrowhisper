import type { ActionConfig, ActionGroup, ConfigSnapshot, Edit, JsonValue } from '../model/types'
import { EditorStoreError } from '../model/types'

const groups: ActionGroup[] = ['inserts', 'urls', 'shortcuts', 'scriptsShell', 'scriptsAS']
const labels: Record<ActionGroup, string> = {
  inserts: 'Insert',
  urls: 'URL',
  shortcuts: 'Shortcut',
  scriptsShell: 'Shell action',
  scriptsAS: 'AppleScript',
}

function hasAction(snapshot: ConfigSnapshot, group: ActionGroup, name: string): boolean {
  return Object.prototype.hasOwnProperty.call(snapshot[group], name)
}

function checkName(snapshot: ConfigSnapshot, group: ActionGroup, name: string): void {
  if (groups.some((candidate) => hasAction(snapshot, candidate, name))) {
    throw new EditorStoreError('validation', 'Action names must be unique across every action group.', [group, name])
  }
}

function sourceAction(snapshot: ConfigSnapshot, group: ActionGroup, name: string): ActionConfig {
  if (!hasAction(snapshot, group, name)) {
    throw new EditorStoreError('validation', `The source ${labels[group]} is unavailable.`, [group, name])
  }
  return snapshot[group][name]
}

function setAction(group: ActionGroup, name: string, action: ActionConfig): Edit {
  // Structured path segments preserve names containing dots and other punctuation.
  return { path: [group, name], operation: 'set', value: structuredClone(action) as JsonValue }
}

export function createActionEdits(snapshot: ConfigSnapshot, group: ActionGroup, name: string, action: ActionConfig): Edit[] {
  const cleanName = name.trim()
  if (!cleanName) throw new EditorStoreError('validation', `Give the ${labels[group]} a name.`, [group])
  checkName(snapshot, group, cleanName)
  return [setAction(group, cleanName, action)]
}

export function duplicateActionEdits(snapshot: ConfigSnapshot, group: ActionGroup, sourceName: string, targetName: string): Edit[] {
  const action = sourceAction(snapshot, group, sourceName)
  const cleanName = targetName.trim()
  if (!cleanName) throw new EditorStoreError('validation', 'Give the duplicate a name.', [group])
  checkName(snapshot, group, cleanName)
  return [setAction(group, cleanName, action)]
}

function referenceEdits(snapshot: ConfigSnapshot, oldName: string, newName: string, moved?: ActionGroup): Edit[] {
  const edits: Edit[] = []
  for (const group of groups) {
    for (const [name, action] of Object.entries(snapshot[group])) {
      if (!action || typeof action.nextAction !== 'string' || action.nextAction.trim() !== oldName) continue
      const destinationName = group === moved && name === oldName ? newName : name
      edits.push({ path: [group, destinationName, 'nextAction'], operation: 'set', value: newName })
    }
  }
  for (const field of ['activeAction', 'nextAction'] as const) {
    const value = snapshot.defaults[field]
    if (typeof value === 'string' && value.trim() === oldName) {
      edits.push({ path: ['defaults', field], operation: 'set', value: newName })
    }
  }
  return edits
}

export function renameActionEdits(snapshot: ConfigSnapshot, group: ActionGroup, sourceName: string, targetName: string): Edit[] {
  const action = sourceAction(snapshot, group, sourceName)
  const cleanName = targetName.trim()
  if (!cleanName) throw new EditorStoreError('validation', `Give the ${labels[group]} a name.`, [group, sourceName])
  if (sourceName === cleanName) return []
  checkName(snapshot, group, cleanName)
  return [
    setAction(group, cleanName, action),
    ...referenceEdits(snapshot, sourceName, cleanName, group),
    { path: [group, sourceName], operation: 'remove' },
  ]
}

export function deleteActionEdits(snapshot: ConfigSnapshot, group: ActionGroup, name: string): Edit[] {
  if (!hasAction(snapshot, group, name)) {
    throw new EditorStoreError('validation', `The ${labels[group]} is no longer available.`, [group, name])
  }
  return [...referenceEdits(snapshot, name, ''), { path: [group, name], operation: 'remove' }]
}
