import type { ConfigSnapshot, Edit, EditRequest, JsonValue, MutationResult, Revision } from '../model/types'

/** History belongs to one open editor tab and one selected configuration revision. */
export const HISTORY_LIMIT = 100

export interface HistoryMetadata {
  label: string
  pinIndex?: number
  retainedPayload?: string
}

export interface HistoryEntry {
  /** Edits use the accepted values, including any normalization by the store. */
  forward: Edit[]
  inverse: Edit[]
  paths: string[][]
  metadata?: HistoryMetadata
}

export interface UndoHistory {
  path: string
  revision: Revision
  undo: HistoryEntry[]
  redo: HistoryEntry[]
}

export type HistoryDirection = 'undo' | 'redo'

export interface HistoryMove {
  direction: HistoryDirection
  path: string
  entry: HistoryEntry
  request: EditRequest
}

const groups = new Set(['inserts', 'urls', 'shortcuts', 'scriptsShell', 'scriptsAS'])
const own = (object: object, key: string) => Object.prototype.hasOwnProperty.call(object, key)
const record = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === 'object' && !Array.isArray(value)

function sameRevision(a: Revision, b: Revision): boolean {
  return a.generation === b.generation && a.version === b.version && a.fingerprint === b.fingerprint
}

function matches(history: UndoHistory, snapshot: ConfigSnapshot): boolean {
  return history.path === snapshot.path && sameRevision(history.revision, snapshot.revision)
}

function validSuccessor(before: Revision, after: Revision, hasEdits: boolean): boolean {
  return before.generation === after.generation
    && (after.version === before.version + 1 || (!hasEdits && sameRevision(before, after)))
}

/** Compare JSON values without treating object key order as a change. */
function equal(a: unknown, b: unknown): boolean {
  if (a === b) return true
  if (Array.isArray(a) && Array.isArray(b)) {
    return a.length === b.length && a.every((value, index) => equal(value, b[index]))
  }
  if (!record(a) || !record(b)) return false
  const aKeys = Object.keys(a).filter((key) => a[key] !== undefined)
  const bKeys = Object.keys(b).filter((key) => b[key] !== undefined)
  return aKeys.length === bKeys.length && aKeys.every((key) => own(b, key) && equal(a[key], b[key]))
}

/** Undefined represents absence, while null and empty strings remain values. */
function valueAt(snapshot: ConfigSnapshot, path: string[]): JsonValue | undefined {
  let value: unknown = snapshot
  for (const part of path) {
    if (!record(value) || !own(value, part)) return undefined
    value = value[part]
  }
  return value as JsonValue | undefined
}

function supportedPath(path: string[]): boolean {
  return path.every((part) => typeof part === 'string' && part.trim() !== '')
    && ((path[0] === 'defaults' && path.length === 2)
      || (groups.has(path[0]) && (path.length === 2 || path.length === 3)))
}

function prefixOf(a: string[], b: string[]): boolean {
  return a.length <= b.length && a.every((part, index) => part === b[index])
}

function editFor(path: string[], value: JsonValue | undefined): Edit {
  return value === undefined
    ? { path: [...path], operation: 'remove' }
    : { path: [...path], operation: 'set', value: structuredClone(value) }
}

interface Change {
  path: string[]
  before: JsonValue | undefined
  after: JsonValue | undefined
}

function changesFor(before: ConfigSnapshot, after: ConfigSnapshot, edits: Edit[]): Change[] {
  // A whole-action edit subsumes edits to its fields, including rename links.
  const roots: string[][] = []
  for (const { path } of edits) {
    if (roots.some((root) => prefixOf(root, path))) continue
    for (let index = roots.length - 1; index >= 0; index--) {
      if (prefixOf(path, roots[index])) roots.splice(index, 1)
    }
    roots.push([...path])
  }

  const changes: Change[] = []
  const add = (path: string[]) => {
    const previous = valueAt(before, path)
    const next = valueAt(after, path)
    if (!equal(previous, next)) changes.push({ path, before: previous, after: next })
  }
  for (const path of roots) {
    const previous = valueAt(before, path)
    const next = valueAt(after, path)
    if (path.length === 2 && groups.has(path[0]) && record(previous) && record(next)) {
      // Some stores accept replacing an action, while others require a new
      // name for a whole-action set. Existing actions can be changed by field.
      for (const key of new Set([...Object.keys(previous), ...Object.keys(next)])) add([...path, key])
    } else {
      add(path)
    }
  }
  return changes
}

function editsFor(changes: Change[], side: 'before' | 'after'): Edit[] {
  const creates: Edit[] = []
  const fields: Edit[] = []
  const deletes: Edit[] = []
  for (const change of changes) {
    const value = change[side]
    const other = change[side === 'before' ? 'after' : 'before']
    const edit = editFor(change.path, value)
    if (groups.has(change.path[0]) && change.path.length === 2) {
      if (value === undefined) deletes.push(edit)
      else if (other === undefined) creates.push(edit)
      else fields.push(edit)
    } else {
      fields.push(edit)
    }
  }
  // Create destinations before updating links and removing sources.
  return [...creates, ...fields, ...deletes]
}

export function createUndoHistory(snapshot: ConfigSnapshot): UndoHistory {
  return { path: snapshot.path, revision: { ...snapshot.revision }, undo: [], redo: [] }
}

/** An unrecognized revision or a different configuration invalidates both stacks. */
export function syncUndoHistory(history: UndoHistory, snapshot: ConfigSnapshot): UndoHistory {
  return matches(history, snapshot) ? history : createUndoHistory(snapshot)
}

/** Record only a successful local transaction, using its actual accepted snapshot. */
export function recordUndoTransaction(
  history: UndoHistory,
  before: ConfigSnapshot,
  result: MutationResult,
  metadata?: HistoryMetadata,
): UndoHistory {
  const { snapshot: after, request } = result
  if (!matches(history, before) || !sameRevision(request.expectedRevision, before.revision)
    || before.path !== after.path || !validSuccessor(before.revision, after.revision, request.edits.length > 0)
    || !request.edits.every(({ path }) => supportedPath(path))) {
    return createUndoHistory(after)
  }

  const changes = changesFor(before, after, request.edits)
  const revision = { ...after.revision }
  // A successful write can canonicalize to the previous value. It must not
  // create an empty entry or discard the available redo branch.
  if (changes.length === 0) return { ...history, revision }
  const entry: HistoryEntry = {
    forward: editsFor(changes, 'after'),
    inverse: editsFor(changes, 'before'),
    paths: changes.map(({ path }) => [...path]),
    ...(metadata ? { metadata: { ...metadata } } : {}),
  }
  return { ...history, revision, undo: [...history.undo, entry].slice(-HISTORY_LIMIT), redo: [] }
}

/** Prepare against the latest revision; the caller submits the request normally. */
export function prepareHistoryMove(
  history: UndoHistory,
  snapshot: ConfigSnapshot,
  direction: HistoryDirection,
): HistoryMove | null {
  if (!matches(history, snapshot)) return null
  const entry = history[direction].at(-1)
  if (!entry) return null
  return {
    direction,
    path: history.path,
    entry,
    request: {
      expectedRevision: { ...snapshot.revision },
      edits: structuredClone(direction === 'undo' ? entry.inverse : entry.forward),
    },
  }
}

/** Move a stack entry only after its matching request was accepted. */
export function completeHistoryMove(history: UndoHistory, move: HistoryMove, result: MutationResult): UndoHistory {
  const { snapshot, request } = result
  if (history.path !== move.path || snapshot.path !== move.path
    || !sameRevision(history.revision, move.request.expectedRevision)
    || !sameRevision(request.expectedRevision, move.request.expectedRevision)
    || !equal(request.edits, move.request.edits)
    || history[move.direction].at(-1) !== move.entry
    || !validSuccessor(history.revision, snapshot.revision, true)) {
    return createUndoHistory(snapshot)
  }
  // If the server changed a requested value during replay, the stored
  // opposite operation would no longer describe the current state.
  if (!move.request.edits.every((edit) => equal(valueAt(snapshot, edit.path), edit.operation === 'set' ? edit.value : undefined))) {
    return createUndoHistory(snapshot)
  }
  const revision = { ...snapshot.revision }
  return move.direction === 'undo'
    ? { ...history, revision, undo: history.undo.slice(0, -1), redo: [...history.redo, move.entry] }
    : { ...history, revision, redo: history.redo.slice(0, -1), undo: [...history.undo, move.entry] }
}
