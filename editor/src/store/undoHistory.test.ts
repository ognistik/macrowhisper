import { describe, expect, it } from 'vitest'
import type { ActionGroup, ConfigSnapshot, Edit, MutationResult } from '../model/types'
import { FixtureStore } from './fixtureStore'
import {
  completeHistoryMove, createUndoHistory, HISTORY_LIMIT, prepareHistoryMove,
  recordUndoTransaction, syncUndoHistory,
} from './undoHistory'
import type { UndoHistory } from './undoHistory'

const set = (path: string[], value: Edit['value']): Edit => ({ path, operation: 'set', value })
const remove = (path: string[]): Edit => ({ path, operation: 'remove' })
const groups: ActionGroup[] = ['inserts', 'urls', 'shortcuts', 'scriptsShell', 'scriptsAS']

async function move(store: FixtureStore, history: UndoHistory, direction: 'undo' | 'redo'): Promise<UndoHistory> {
  const prepared = prepareHistoryMove(history, store.getSnapshot(), direction)
  expect(prepared).not.toBeNull()
  if (!prepared) throw new Error('No history entry')
  const result = await store.mutate(prepared.request)
  return completeHistoryMove(history, prepared, result)
}

function content(snapshot: ConfigSnapshot) {
  return {
    defaults: snapshot.defaults, inserts: snapshot.inserts, urls: snapshot.urls,
    shortcuts: snapshot.shortcuts, scriptsShell: snapshot.scriptsShell, scriptsAS: snapshot.scriptsAS,
  }
}

describe('per-tab configuration history', () => {
  it('distinguishes absent, null, empty, false and zero and detaches stored values', async () => {
    const store = new FixtureStore()
    const before = store.getSnapshot()
    let history = createUndoHistory(before)
    const result = await store.mutate(store.request([
      set(['urls', 'search', 'openWith'], null),
      set(['inserts', 'dailyNotes', 'icon'], ''),
      set(['defaults', 'simEsc'], false),
      set(['defaults', 'actionDelay'], 0.25),
    ]))
    history = recordUndoTransaction(history, before, result, { label: 'Change settings' })
    expect(history.undo[0].inverse).toContainEqual(remove(['urls', 'search', 'openWith']))
    expect(history.undo[0].inverse).toContainEqual(set(['inserts', 'dailyNotes', 'icon'], null))
    expect(history.undo[0].metadata).toEqual({ label: 'Change settings' })
    result.snapshot.inserts.dailyNotes.icon = 'changed outside history'
    history = await move(store, history, 'undo')
    expect(content(store.getSnapshot())).toEqual(content(before))
    history = await move(store, history, 'redo')
    expect(store.getSnapshot().urls.search.openWith).toBeNull()
    expect(store.getSnapshot().inserts.dailyNotes.icon).toBe('')
    expect(store.getSnapshot().defaults.simEsc).toBe(false)
    expect(history.undo).toHaveLength(1)
  })

  it.each(groups)('restores full %s actions and linked references across create, rename and delete', async (group) => {
    const store = new FixtureStore()
    const original = store.getSnapshot()
    const source = Object.keys(original[group])[0]
    let history = createUndoHistory(original)
    const record = (before: ConfigSnapshot, result: MutationResult) => {
      history = recordUndoTransaction(history, before, result)
    }
    let before = store.getSnapshot()
    record(before, await store.duplicateAction(group, source, 'copy.with.dots'))
    const created = store.getSnapshot()
    before = created
    record(before, await store.mutate(store.request([
      set(['defaults', 'nextAction'], 'copy.with.dots'),
      set(['inserts', 'quickReply', 'nextAction'], 'copy.with.dots'),
    ])))
    const linked = store.getSnapshot()
    before = linked
    record(before, await store.renameAction(group, 'copy.with.dots', '__proto__'))
    const renamed = store.getSnapshot()
    expect(renamed.defaults.nextAction).toBe('__proto__')
    before = renamed
    record(before, await store.deleteAction(group, '__proto__'))
    const deleted = store.getSnapshot()
    expect(deleted.defaults.nextAction).toBe('')
    history = await move(store, history, 'undo')
    expect(content(store.getSnapshot())).toEqual(content(renamed))
    history = await move(store, history, 'undo')
    expect(content(store.getSnapshot())).toEqual(content(linked))
    history = await move(store, history, 'undo')
    expect(content(store.getSnapshot())).toEqual(content(created))
    history = await move(store, history, 'undo')
    expect(content(store.getSnapshot())).toEqual(content(original))
    for (let index = 0; index < 4; index++) history = await move(store, history, 'redo')
    expect(content(store.getSnapshot())).toEqual(content(deleted))
  })

  it('uses accepted values, including normalization, and preserves redo on a no-op', async () => {
    const store = new FixtureStore()
    const before = store.getSnapshot()
    let history = createUndoHistory(before)
    const result = await store.mutate(store.request([set(['defaults', 'actionDelay'], 0.5)]))
    history = recordUndoTransaction(history, before, result)
    history = await move(store, history, 'undo')
    const afterUndo = store.getSnapshot()
    const noOp = await store.mutate(store.request([set(['defaults', 'actionDelay'], afterUndo.defaults.actionDelay)]))
    history = recordUndoTransaction(history, afterUndo, noOp)
    expect(history.undo).toHaveLength(0)
    expect(history.redo).toHaveLength(1)
    history = await move(store, history, 'redo')
    expect(store.getSnapshot().defaults.actionDelay).toBe(0.5)
    expect(history.undo).toHaveLength(1)
  })

  it('replays the canonical accepted payload instead of the submitted spelling', async () => {
    const store = new FixtureStore()
    const before = store.getSnapshot()
    const source = '{{swResult||x||first\nsecond}}'
    const accepted = '{{swResult||x||first\\nsecond}}'
    const result = await store.mutate(store.request([set(['scriptsAS', 'notify', 'action'], source)]))
    expect(result.snapshot.scriptsAS.notify.action).toBe(accepted)
    let history = recordUndoTransaction(createUndoHistory(before), before, result)
    expect(history.undo[0].forward).toEqual([set(['scriptsAS', 'notify', 'action'], accepted)])
    history = await move(store, history, 'undo')
    expect(store.getSnapshot().scriptsAS.notify.action).toBe(before.scriptsAS.notify.action)
    history = await move(store, history, 'redo')
    expect(store.getSnapshot().scriptsAS.notify.action).toBe(accepted)
    expect(history.undo).toHaveLength(1)
  })

  it('limits history and clears the redo branch on a new edit', async () => {
    const store = new FixtureStore()
    let history = createUndoHistory(store.getSnapshot())
    for (let index = 1; index <= HISTORY_LIMIT + 3; index++) {
      const before = store.getSnapshot()
      const result = await store.mutate(store.request([set(['defaults', 'actionDelay'], index)]))
      history = recordUndoTransaction(history, before, result)
    }
    expect(history.undo).toHaveLength(HISTORY_LIMIT)
    history = await move(store, history, 'undo')
    const before = store.getSnapshot()
    history = recordUndoTransaction(history, before, await store.mutate(store.request([set(['defaults', 'actionDelay'], 0.1)])))
    expect(history.redo).toHaveLength(0)
    expect(history.undo).toHaveLength(HISTORY_LIMIT)
  })

  it('invalidates history on external revisions, generation or configuration path changes', async () => {
    const store = new FixtureStore()
    const before = store.getSnapshot()
    const result = await store.mutate(store.request([set(['defaults', 'actionDelay'], 0.5)]))
    const history = recordUndoTransaction(createUndoHistory(before), before, result)
    expect(syncUndoHistory(history, result.snapshot)).toBe(history)
    const external = store.simulateExternalChange(set(['defaults', 'actionDelay'], 0.75))
    expect(prepareHistoryMove(history, external, 'undo')).toBeNull()
    expect(syncUndoHistory(history, external).undo).toHaveLength(0)
    expect(syncUndoHistory(history, { ...result.snapshot, path: '/other/config.json' }).undo).toHaveLength(0)
    expect(syncUndoHistory(history, {
      ...result.snapshot, revision: { ...result.snapshot.revision, generation: 'different' },
    }).undo).toHaveLength(0)
    expect(recordUndoTransaction(history, before, result).undo).toHaveLength(0)
    expect(recordUndoTransaction(createUndoHistory(before), before, {
      ...result, snapshot: { ...result.snapshot, revision: { ...result.snapshot.revision, version: result.snapshot.revision.version + 1 } },
    }).undo).toHaveLength(0)
  })

  it('leaves a failed move untouched and clears history for an inconsistent accepted replay', async () => {
    const store = new FixtureStore()
    const before = store.getSnapshot()
    const result = await store.mutate(store.request([set(['defaults', 'actionDelay'], 0.5)]))
    const history = recordUndoTransaction(createUndoHistory(before), before, result)
    const prepared = prepareHistoryMove(history, store.getSnapshot(), 'undo')!
    store.setPersistenceFailure(true)
    await expect(store.mutate(prepared.request)).rejects.toMatchObject({ code: 'persistence' })
    expect(history.undo).toHaveLength(1)
    store.setPersistenceFailure(false)
    const accepted = await store.mutate(prepared.request)
    accepted.snapshot.defaults.actionDelay = 42
    expect(completeHistoryMove(history, prepared, accepted).undo).toHaveLength(0)
    expect(completeHistoryMove(history, prepared, accepted).redo).toHaveLength(0)
  })
})
