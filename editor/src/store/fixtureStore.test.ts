import { describe, expect, it, vi } from 'vitest'
import { createFixtureSnapshot } from '../fixtures'
import { urlSchema } from '../generated/schema'
import type { Edit, InsertConfig, PinnedActionRef, UrlConfig } from '../model/types'
import { EditorStoreError, isEditorStoreError } from '../model/types'
import { FixtureStore } from './fixtureStore'

const edit = (path: string[], value: unknown): Edit => ({
  path,
  operation: 'set',
  value: value as Edit['value'],
})

const insert = (action: string): InsertConfig => ({ action, triggerLogic: 'or' })

describe('fixture configuration snapshots', () => {
  it('keeps the populated fixture valid and confines brokenLink to invalid', () => {
    expect(createFixtureSnapshot('populated').inserts).not.toHaveProperty('brokenLink')
    const empty = createFixtureSnapshot('empty')
    expect(empty.defaults.activeAction).toBe('')
    expect(empty.inserts).toEqual({})
    expect(empty.disk.status).toBe('valid')
    expect(empty.runtime.status).toBe('connected')
    expect(createFixtureSnapshot('invalid').inserts.brokenLink.nextAction).toBe('does-not-exist')
  })
})

describe('FixtureStore transactions', () => {
  it('replaces ordered pins in memory without changing the configuration snapshot', async () => {
    const store = new FixtureStore()
    const pins: PinnedActionRef[] = [
      { group: 'scriptsAS', name: 'sayIt' },
      { group: 'inserts', name: 'quickReply' },
      { group: 'urls', name: 'search' },
      { group: 'shortcuts', name: 'openNotes' },
      { group: 'scriptsShell', name: 'notify' },
    ]
    const before = store.getSnapshot()

    await expect(store.getPinnedActions()).resolves.toEqual([])
    await expect(store.setPinnedActions(pins)).resolves.toEqual(pins)
    await expect(store.getPinnedActions()).resolves.toEqual(pins)
    expect(store.getSnapshot()).toEqual(before)
  })

  it('rejects malformed fixture pins atomically', async () => {
    const store = new FixtureStore()
    const pins: PinnedActionRef[] = [{ group: 'inserts', name: 'quickReply' }]
    await store.setPinnedActions(pins)

    await expect(store.setPinnedActions([{ group: 'not-a-group' as PinnedActionRef['group'], name: 'x' }]))
      .rejects.toMatchObject({ code: 'validation' })
    await expect(store.getPinnedActions()).resolves.toEqual(pins)
  })

  it('preserves explicit null, false, zero, and empty string values', async () => {
    const store = new FixtureStore()
    const result = await store.mutate(store.request([
      edit(['defaults', 'actionDelay'], 0),
      edit(['defaults', 'history'], null),
      edit(['defaults', 'simEsc'], false),
      edit(['defaults', 'icon'], ''),
    ]))

    expect(result.snapshot.defaults.actionDelay).toBe(0)
    expect(result.snapshot.defaults.history).toBeNull()
    expect(result.snapshot.defaults.simEsc).toBe(false)
    expect(result.snapshot.defaults.icon).toBe('')
  })

  it('validates attachment paste settings for defaults and Inserts only', async () => {
    const store = new FixtureStore()
    await store.mutate(store.request([
      edit(['defaults', 'clipboardAttachmentsPaste'], true),
      edit(['defaults', 'clipboardAttachmentsPasteDelay'], 0),
      edit(['inserts', 'dailyNotes', 'clipboardAttachmentsPaste'], false),
      edit(['inserts', 'dailyNotes', 'clipboardAttachmentsPasteDelay'], 0.25),
    ]))
    expect(store.getSnapshot().defaults.clipboardAttachmentsPaste).toBe(true)
    expect(store.getSnapshot().defaults.clipboardAttachmentsPasteDelay).toBe(0)
    expect(store.getSnapshot().inserts.dailyNotes.clipboardAttachmentsPaste).toBe(false)
    expect(store.getSnapshot().inserts.dailyNotes.clipboardAttachmentsPasteDelay).toBe(0.25)

    for (const path of [
      ['defaults', 'clipboardAttachmentsPasteDelay'],
      ['inserts', 'dailyNotes', 'clipboardAttachmentsPasteDelay'],
    ]) {
      await expect(store.mutate(store.request([edit(path, -0.1)])))
        .rejects.toMatchObject({ code: 'validation', path })
    }
    for (const field of ['clipboardAttachmentsPaste', 'clipboardAttachmentsPasteDelay']) {
      const path = ['urls', 'search', field]
      await expect(store.mutate(store.request([edit(path, field.endsWith('Delay') ? 0.3 : true)])))
        .rejects.toMatchObject({ code: 'validation', path })
    }
  })

  it('rejects malformed candidates atomically', async () => {
    const store = new FixtureStore()
    const before = store.getSnapshot()

    await expect(store.mutate(store.request([edit(['defaults', 'actionDelay'], -1)])))
      .rejects.toMatchObject({ code: 'validation', path: ['defaults', 'actionDelay'] })
    await expect(store.mutate(store.request([edit(['defaults', 'history'], 1.5)])))
      .rejects.toMatchObject({ code: 'validation', path: ['defaults', 'history'] })
    await expect(store.mutate(store.request([edit(['inserts', 'quickReply', 'inputCondition'], 'simEsc||action')])))
      .rejects.toMatchObject({ code: 'validation', path: ['inserts', 'quickReply', 'inputCondition'] })
    await expect(store.mutate(store.request([edit(['inserts', 'quickReply', 'nextAction'], 'missing')])))
      .rejects.toMatchObject({ code: 'validation', path: ['inserts', 'quickReply', 'nextAction'] })

    const after = store.getSnapshot()
    expect(after.revision).toEqual(before.revision)
    expect(after.inserts.quickReply.nextAction).toBe('')
  })

  it('validates duplicate names and cycles across every action group', async () => {
    const store = new FixtureStore()
    const duplicate = store.request([
      { path: ['inserts', 'same'], operation: 'set', value: insert('one') as unknown as Edit['value'] },
      { path: ['urls', 'same'], operation: 'set', value: insert('two') as unknown as Edit['value'] },
    ])
    await expect(store.mutate(duplicate)).rejects.toMatchObject({ code: 'validation', path: ['urls', 'same'] })
    expect(store.getSnapshot().inserts).not.toHaveProperty('same')

    const cycle = store.request([
      edit(['inserts', 'quickReply', 'nextAction'], 'dailyNotes'),
      edit(['inserts', 'dailyNotes', 'nextAction'], 'quickReply'),
    ])
    await expect(store.mutate(cycle)).rejects.toMatchObject({ code: 'validation' })
    expect(store.getSnapshot().inserts.quickReply.nextAction).toBe('')
  })

  it('treats dotted and prototype-looking action names as literal path segments', async () => {
    const store = new FixtureStore()
    await store.createInsert('name.with.dots', insert('payload'))
    await store.createInsert('__proto__', insert('safe payload'))

    expect(store.getSnapshot().inserts['name.with.dots'].action).toBe('payload')
    expect(store.getSnapshot().inserts['__proto__'].action).toBe('safe payload')
    expect(({} as Record<string, unknown>).polluted).toBeUndefined()

    await store.renameInsert('name.with.dots', 'renamed.with.dots')
    expect(store.getSnapshot().inserts).not.toHaveProperty('name.with.dots')
    expect(store.getSnapshot().inserts['renamed.with.dots'].action).toBe('payload')
  })

  it('renames references and clears inbound links when deleting', async () => {
    const store = new FixtureStore()
    await store.mutate(store.request([
      edit(['defaults', 'nextAction'], 'dailyNotes'),
      edit(['inserts', 'quickReply', 'nextAction'], 'dailyNotes'),
      edit(['urls', 'search', 'nextAction'], 'dailyNotes'),
    ]))

    const renamed = await store.renameInsert('dailyNotes', 'notes.with.dots')
    expect(renamed.snapshot.defaults.nextAction).toBe('notes.with.dots')
    expect(renamed.snapshot.inserts.quickReply.nextAction).toBe('notes.with.dots')
    expect(renamed.snapshot.urls.search.nextAction).toBe('notes.with.dots')
    expect(renamed.snapshot.inserts['notes.with.dots']).toBeDefined()
    expect(renamed.snapshot.inserts.dailyNotes).toBeUndefined()

    const deleted = await store.deleteInsert('notes.with.dots')
    expect(deleted.snapshot.defaults.nextAction).toBe('')
    expect(deleted.snapshot.inserts.quickReply.nextAction).toBe('')
    expect(deleted.snapshot.urls.search.nextAction).toBe('')
    expect(deleted.snapshot.inserts['notes.with.dots']).toBeUndefined()
  })

  it('creates, duplicates, renames, and deletes URL actions with shared references', async () => {
    const store = new FixtureStore()
    const config: UrlConfig = {
      action: 'https://example.test/search?q=a+b&text={{swResult}}',
      openWith: 'Safari',
      openBackground: false,
      restoreClipboard: false,
      simEsc: true,
      triggerVoice: 'search this',
    }

    await store.createUrl('webSearch', config)
    expect(store.getSnapshot().urls.webSearch).toEqual(config)

    await store.duplicateUrl('webSearch', 'webSearchCopy')
    expect(store.getSnapshot().urls.webSearchCopy).toEqual(config)
    await store.mutate(store.request([edit(['urls', 'webSearchCopy', 'openWith'], 'Google Chrome')]))
    expect(store.getSnapshot().urls.webSearch.openWith).toBe('Safari')

    await store.mutate(store.request([
      edit(['defaults', 'nextAction'], 'webSearch'),
      edit(['inserts', 'quickReply', 'nextAction'], 'webSearch'),
    ]))
    const renamed = await store.renameUrl('webSearch', 'webSearchDocs')
    expect(renamed.snapshot.urls.webSearchDocs).toEqual(config)
    expect(renamed.snapshot.urls).not.toHaveProperty('webSearch')
    expect(renamed.snapshot.defaults.nextAction).toBe('webSearchDocs')
    expect(renamed.snapshot.inserts.quickReply.nextAction).toBe('webSearchDocs')

    const deleted = await store.deleteUrl('webSearchDocs')
    expect(deleted.snapshot.urls).not.toHaveProperty('webSearchDocs')
    expect(deleted.snapshot.defaults.nextAction).toBe('')
    expect(deleted.snapshot.inserts.quickReply.nextAction).toBe('')
  })

  it('preserves empty and .none URL payloads and nullable URL overrides', async () => {
    const store = new FixtureStore()
    await store.createUrl('emptyUrl', { action: '', openWith: '', openBackground: null })
    await store.createUrl('noOpUrl', { action: '.none', openWith: null, openBackground: false })

    expect(store.getSnapshot().urls.emptyUrl).toEqual({ action: '', openWith: '', openBackground: null })
    expect(store.getSnapshot().urls.noOpUrl).toEqual({ action: '.none', openWith: null, openBackground: false })
    await store.mutate(store.request([
      edit(['urls', 'noOpUrl', 'openWith'], 'Safari'),
      edit(['urls', 'noOpUrl', 'openBackground'], null),
    ]))
    expect(store.getSnapshot().urls.noOpUrl).toMatchObject({ action: '.none', openWith: 'Safari', openBackground: null })
  })

  it('supports only URL schema fields and URL-eligible condition tokens', async () => {
    const store = new FixtureStore()
    const eligible = 'restoreClipboard|restoreClipboardDelay|simEsc|nextAction|moveTo|action|actionDelay'
    await store.mutate(store.request([edit(['urls', 'search', 'inputCondition'], eligible)]))
    expect(store.getSnapshot().urls.search.inputCondition).toBe(eligible)

    for (const token of ['simKeypress', 'smartCasing', 'smartPunctuation', 'smartSpacing', 'simReturn', 'scriptAsync']) {
      await expect(store.mutate(store.request([edit(['urls', 'search', 'inputCondition'], token)])))
        .rejects.toMatchObject({ code: 'validation', path: ['urls', 'search', 'inputCondition'] })
    }
    for (const field of ['simKeypress', 'smartCasing', 'smartPunctuation', 'smartSpacing', 'simReturn', 'scriptAsync']) {
      await expect(store.mutate(store.request([edit(['urls', 'search', field], true)])))
        .rejects.toMatchObject({ code: 'validation', path: ['urls', 'search', field] })
    }
    expect(store.getSnapshot().urls.search.inputCondition).toBe(eligible)
  })

  it('keeps URL fixture edits aligned with generated URL schema fields', async () => {
    const store = new FixtureStore()
    const schemaFields = Object.keys(urlSchema).sort()
    expect(schemaFields).toEqual([
      'action',
      'actionDelay',
      'clipboardAttachmentMarkers',
      'clipboardAttachments',
      'clipboardContextMarkers',
      'clipboardStacking',
      'icon',
      'inputCondition',
      'moveTo',
      'nextAction',
      'openBackground',
      'openWith',
      'restoreClipboard',
      'restoreClipboardDelay',
      'simEsc',
      'triggerApps',
      'triggerLogic',
      'triggerModes',
      'triggerUrls',
      'triggerVoice',
    ])

    for (const field of schemaFields) {
      const definition = urlSchema[field as keyof typeof urlSchema]
      const types = Array.isArray(definition.type) ? definition.type : [definition.type]
      const kind = types.find((type) => type !== 'null')
      const value = kind === 'boolean'
        ? true
        : kind === 'number' || kind === 'integer'
          ? 0
          : field === 'nextAction'
            ? 'dailyNotes'
            : field === 'inputCondition'
              ? 'action'
              : field === 'triggerLogic'
                ? 'or'
                : field === 'action'
                  ? 'https://example.test/?q={{swResult}}'
                  : 'fixture'

      await expect(store.mutate(store.request([edit(['urls', 'search', field], value)]))).resolves.toBeDefined()
    }

    for (const excluded of ['simKeypress', 'smartCasing', 'smartPunctuation', 'smartSpacing', 'simReturn']) {
      expect(schemaFields).not.toContain(excluded)
    }
  })

  it('updates defaults.activeAction when URL actions are renamed or deleted', async () => {
    const store = new FixtureStore()
    await store.mutate(store.request([edit(['defaults', 'activeAction'], 'search')]))

    const renamed = await store.renameUrl('search', 'searchWeb')
    expect(renamed.snapshot.defaults.activeAction).toBe('searchWeb')
    const deleted = await store.deleteUrl('searchWeb')
    expect(deleted.snapshot.defaults.activeAction).toBe('')
  })

  it('serializes same-tab field writes but rejects writes after an external change', async () => {
    const store = new FixtureStore({ writeDelayMs: 1 })
    const first = store.mutate(store.request([edit(['defaults', 'actionDelay'], 0.1)]))
    const second = store.mutate(store.request([edit(['defaults', 'returnDelay'], 0)]))
    await expect(Promise.all([first, second])).resolves.toHaveLength(2)
    expect(store.getSnapshot().defaults.actionDelay).toBe(0.1)
    expect(store.getSnapshot().defaults.returnDelay).toBe(0)

    const staleRequest = store.request([edit(['defaults', 'simEsc'], false)])
    store.simulateExternalChange(edit(['defaults', 'simEsc'], true))
    await expect(store.mutate(staleRequest)).rejects.toMatchObject({ code: 'stale' })
    expect(store.getSnapshot().defaults.simEsc).toBe(true)
  })

  it('makes the conflict scenario recoverable after an explicit fresh-revision reapply', async () => {
    const store = new FixtureStore('conflict')
    const before = store.getSnapshot()
    const request = store.request([edit(['inserts', 'quickReply', 'action'], 'My deliberate reply')])

    await expect(store.mutate(request)).rejects.toMatchObject({ code: 'conflict' })
    const afterConflict = store.getSnapshot()
    expect(afterConflict.revision.version).toBe(before.revision.version + 1)
    expect(afterConflict.inserts.quickReply.action).not.toBe(before.inserts.quickReply.action)

    // The request captured before the remote write is still stale and cannot
    // silently replay over that newer content.
    await expect(store.mutate(request)).rejects.toMatchObject({ code: 'stale' })

    const freshRequest = store.request([edit(['inserts', 'quickReply', 'action'], 'My deliberate reply')])
    const result = await store.mutate(freshRequest)
    expect(result.snapshot.inserts.quickReply.action).toBe('My deliberate reply')
    expect(result.snapshot.revision.version).toBe(afterConflict.revision.version + 1)
  })

  it('injects a URL field conflict and requires a fresh revision before reapplying', async () => {
    const store = new FixtureStore('conflict')
    const before = store.getSnapshot()
    const request = store.request([edit(['urls', 'search', 'action'], 'https://example.test/?q={{swResult}}')])

    await expect(store.mutate(request)).rejects.toMatchObject({ code: 'conflict', path: ['urls'] })
    const afterConflict = store.getSnapshot()
    expect(afterConflict.revision.version).toBe(before.revision.version + 1)
    expect(afterConflict.urls.search.action).toContain('[remote edit]')
    await expect(store.mutate(request)).rejects.toMatchObject({ code: 'stale' })

    const freshRequest = store.request([edit(['urls', 'search', 'action'], 'https://example.test/?q={{swResult}}')])
    await expect(store.mutate(freshRequest)).resolves.toMatchObject({
      snapshot: { urls: { search: { action: 'https://example.test/?q={{swResult}}' } } },
    })
  })

  it('does not publish failed writes and can reconnect or retry', async () => {
    const listener = vi.fn()
    const store = new FixtureStore({ failWrites: true, failureMessage: 'fixture disk full' })
    store.subscribe(listener)
    const request = store.request([edit(['defaults', 'actionDelay'], 0.2)])
    await expect(store.mutate(request)).rejects.toMatchObject({ code: 'persistence', message: 'fixture disk full' })
    expect(listener).not.toHaveBeenCalled()
    expect(store.getSnapshot().defaults.actionDelay).toBe(0)

    store.setFailWrites(false)
    await store.mutate(request)
    expect(store.getSnapshot().defaults.actionDelay).toBe(0.2)

    const disconnected = new FixtureStore('disconnected')
    const disconnectedRequest = disconnected.request([edit(['defaults', 'simEsc'], false)])
    await expect(disconnected.mutate(disconnectedRequest)).rejects.toMatchObject({ code: 'disconnected' })
    expect(disconnected.reconnect().runtime.status).toBe('connected')
    await expect(disconnected.mutate(disconnectedRequest)).rejects.toMatchObject({ code: 'stale' })
  })

  it('exposes stable error type checks', async () => {
    const store = new FixtureStore()
    try {
      await store.mutate(store.request([edit(['defaults', 'actionDelay'], -1)]))
    } catch (error) {
      expect(error).toBeInstanceOf(EditorStoreError)
      expect(isEditorStoreError(error, 'validation')).toBe(true)
      return
    }
    throw new Error('expected a validation error')
  })
})
