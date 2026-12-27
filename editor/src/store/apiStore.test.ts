import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Edit, PinnedActionRef, Revision } from '../model/types'
import { API_SESSION_STORAGE_KEY, ApiStore, BOOTSTRAP_HEADER } from './apiStore'

const revision: Revision = { generation: 'daemon-1', version: 3, fingerprint: 'disk-3' }

function snapshotPayload(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    config: {
      configVersion: 3,
      defaults: {
        watch: '~/superwhisper',
        actionDelay: 0,
        history: null,
        simEsc: false,
        icon: '',
        activeAction: 'oldName',
      },
      inserts: {
        oldName: { action: '', nextAction: null, simEsc: false },
        other: { action: 'other', nextAction: 'oldName' },
      },
      urls: { open: { action: 'https://example.test', nextAction: 'oldName' } },
      shortcuts: {},
      scriptsShell: {},
      scriptsAS: {},
    },
    revision,
    configPath: '/tmp/macrowhisper.json',
    diskIsValid: true,
    isLegacyOnDisk: false,
    diskIssues: [],
    ...overrides,
  }
}

function jsonResponse(body: unknown, status = 200): Response {
  return {
    ok: status >= 200 && status < 300,
    status,
    statusText: status === 200 ? 'OK' : 'Error',
    json: async () => body,
  } as Response
}

function edit(path: string[], value: unknown): Edit {
  return { path, operation: 'set', value: value as Edit['value'] }
}

function deferredResponse() {
  let resolve!: (response: Response) => void
  const promise = new Promise<Response>((done) => { resolve = done })
  return { promise, resolve }
}

function versionPayload(version: number, overrides: Record<string, unknown> = {}) {
  return snapshotPayload({ revision: { ...revision, version, fingerprint: `disk-${version}` }, ...overrides })
}

describe('ApiStore', () => {
  beforeEach(() => {
    window.history.replaceState(null, '', '/editor/')
    window.sessionStorage.clear()
    window.sessionStorage.setItem(API_SESSION_STORAGE_KEY, JSON.stringify({ sessionToken: 'stored-bearer', expiresAt: '2099-01-01T00:00:00.000Z' }))
  })

  afterEach(() => {
    vi.restoreAllMocks()
    vi.useRealTimers()
    window.sessionStorage.clear()
  })

  it('exchanges a fragment token, removes it immediately, and stores only the bearer in tab storage', async () => {
    window.history.replaceState(null, '', '/editor/#bootstrap=one-time-secret')
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse({ sessionToken: 'bearer-secret', expiresAt: '2099-01-01T00:00:00.000Z' }))
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))

    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    expect(window.location.hash).toBe('')
    expect(store.getSnapshot().runtime.status).toBe('loading')
    await store.start()

    expect(fetchMock).toHaveBeenNthCalledWith(1, '/api/session', expect.objectContaining({
      method: 'POST',
      headers: expect.objectContaining({ [BOOTSTRAP_HEADER]: 'one-time-secret' }),
    }))
    expect(fetchMock.mock.calls[0][0].toString()).not.toContain('one-time-secret')
    expect(fetchMock.mock.calls[1][1]).toEqual(expect.objectContaining({
      headers: expect.objectContaining({ Authorization: 'Bearer bearer-secret' }),
    }))
    expect(JSON.parse(window.sessionStorage.getItem(API_SESSION_STORAGE_KEY) ?? '{}')).toMatchObject({ sessionToken: 'bearer-secret' })
    store.dispose()
  })

  it('loads a clean URL from the tab session and maps the daemon snapshot without coercing values', async () => {
    window.sessionStorage.setItem(API_SESSION_STORAGE_KEY, JSON.stringify({ sessionToken: 'stored-bearer', expiresAt: '2099-01-01T00:00:00.000Z' }))
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(snapshotPayload({
      diskIsValid: false,
      isLegacyOnDisk: true,
      diskIssues: [{ path: 'defaults.actionDelay', message: 'bad value', kind: 'semantic', rawValue: 'x' }],
    })))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    const snapshot = store.getSnapshot()
    expect(fetchMock).toHaveBeenCalledWith('/api/config', expect.objectContaining({
      method: 'GET',
      headers: expect.objectContaining({ Authorization: 'Bearer stored-bearer' }),
    }))
    expect(snapshot.path).toBe('/tmp/macrowhisper.json')
    expect(snapshot.schemaVersion).toBe(3)
    expect(snapshot.defaults.actionDelay).toBe(0)
    expect(snapshot.defaults.history).toBeNull()
    expect(snapshot.defaults.simEsc).toBe(false)
    expect(snapshot.defaults.icon).toBe('')
    expect(snapshot.disk.status).toBe('invalid')
    expect(snapshot.disk.message).toBe('bad value')
    expect(snapshot.runtime.status).toBe('fallback')
    expect(snapshot.isLegacy).toBe(true)
    expect(snapshot.readOnly).toEqual([{ path: [], reason: expect.stringContaining('legacy') }])
    store.dispose()
  })

  it('checks regex syntax through the authenticated daemon without placing patterns in URLs', async () => {
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockResolvedValueOnce(jsonResponse({ valid: true }))
      .mockResolvedValueOnce(jsonResponse({ valid: false, message: 'Regular expression syntax is invalid.' }))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    await expect(store.validateRegex('(?s)^(.*)$')).resolves.toEqual({ valid: true })
    await expect(store.validateRegex('(')).resolves.toEqual({ valid: false })
    expect(fetchMock).toHaveBeenNthCalledWith(2, '/api/regex/validate', expect.objectContaining({
      method: 'POST',
      headers: expect.objectContaining({ Authorization: 'Bearer stored-bearer', 'Content-Type': 'application/json' }),
      body: JSON.stringify({ pattern: '(?s)^(.*)$' }),
    }))
    store.dispose()
  })

  it('lets the daemon validate a tab session whose original expiry passed during active use', async () => {
    window.sessionStorage.setItem(API_SESSION_STORAGE_KEY, JSON.stringify({
      sessionToken: 'still-active-bearer',
      expiresAt: '2000-01-01T00:00:00.000Z',
    }))
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(snapshotPayload()))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    expect(fetchMock).toHaveBeenCalledWith('/api/config', expect.objectContaining({
      headers: expect.objectContaining({ Authorization: 'Bearer still-active-bearer' }),
    }))
    expect(store.getSnapshot().runtime.status).toBe('connected')
    store.dispose()
  })

  it('loads and atomically replaces authenticated configuration-scoped pins', async () => {
    const pins: PinnedActionRef[] = [
      { group: 'scriptsAS', name: 'sayIt' },
      { group: 'inserts', name: 'oldName' },
      { group: 'urls', name: 'open' },
      { group: 'shortcuts', name: 'openNotes' },
      { group: 'scriptsShell', name: 'notify' },
    ]
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockResolvedValueOnce(jsonResponse({ pins: [] }))
      .mockResolvedValueOnce(jsonResponse({ pins }))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    await expect(store.getPinnedActions()).resolves.toEqual([])
    await expect(store.setPinnedActions(pins)).resolves.toEqual(pins)
    expect(fetchMock).toHaveBeenNthCalledWith(2, '/api/config/pins?configPath=%2Ftmp%2Fmacrowhisper.json', expect.objectContaining({
      method: 'GET',
      headers: expect.objectContaining({ Authorization: 'Bearer stored-bearer' }),
    }))
    expect(fetchMock).toHaveBeenNthCalledWith(3, '/api/config/pins', expect.objectContaining({
      method: 'PUT',
      headers: expect.objectContaining({
        Authorization: 'Bearer stored-bearer',
        'Content-Type': 'application/json',
      }),
      body: JSON.stringify({ configPath: '/tmp/macrowhisper.json', pins }),
    }))
    store.dispose()
  })

  it('rejects malformed pin responses and local pin inputs', async () => {
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockResolvedValueOnce(jsonResponse({ pins: [{ group: 'unknown', name: 'bad' }] }))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    await expect(store.getPinnedActions()).rejects.toMatchObject({ code: 'persistence' })
    await expect(store.setPinnedActions([{ group: 'inserts', name: '' }])).rejects.toMatchObject({ code: 'validation' })
    store.dispose()
  })

  it('rejects in-flight pin GET and PUT responses after the selected path changes', async () => {
    let resolveGet: ((response: Response) => void) | undefined
    let resolvePut: ((response: Response) => void) | undefined
    let configReads = 0
    const fetchMock = vi.fn((input: RequestInfo | URL, options?: RequestInit) => {
      const url = String(input)
      if (url === '/api/config') {
        configReads += 1
        const path = configReads === 2 ? '/tmp/config-b.json' : '/tmp/config-a.json'
        return Promise.resolve(jsonResponse(snapshotPayload({ configPath: path })))
      }
      if (url.startsWith('/api/config/pins') && options?.method === 'GET') {
        return new Promise<Response>((resolve) => { resolveGet = resolve })
      }
      if (url.startsWith('/api/config/pins') && options?.method === 'PUT') {
        return new Promise<Response>((resolve) => { resolvePut = resolve })
      }
      throw new Error(`Unexpected request: ${url}`)
    })
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()
    const loading = store.getPinnedActions('/tmp/config-a.json')
    await Promise.resolve()
    expect(resolveGet).toBeDefined()
    await store.refresh()
    resolveGet?.(jsonResponse({ pins: [{ group: 'inserts', name: 'oldName' }] }))
    await expect(loading).rejects.toMatchObject({ code: 'conflict' })

    const saving = store.setPinnedActions([{ group: 'inserts', name: 'other' }], '/tmp/config-b.json')
    await Promise.resolve()
    await Promise.resolve()
    expect(resolvePut).toBeDefined()
    await store.refresh()
    resolvePut?.(jsonResponse({ pins: [{ group: 'inserts', name: 'other' }] }))
    await expect(saving).rejects.toMatchObject({ code: 'conflict' })
    expect(fetchMock).toHaveBeenCalledWith('/api/config/pins?configPath=%2Ftmp%2Fconfig-a.json', expect.objectContaining({ method: 'GET' }))
    expect(fetchMock).toHaveBeenCalledWith('/api/config/pins', expect.objectContaining({
      method: 'PUT',
      body: JSON.stringify({ configPath: '/tmp/config-b.json', pins: [{ group: 'inserts', name: 'other' }] }),
    }))
    store.dispose()
  })

  it('uses the current revision and maps stable server errors to EditorStoreError', async () => {
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockResolvedValueOnce(jsonResponse({
        code: 'staleRevision',
        path: ['inserts', 'oldName', 'action'],
        message: 'The revision is stale.',
        issues: [],
      }, 409))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()
    const request = store.request([edit(['inserts', 'oldName', 'action'], 'new')])
    await expect(store.mutate(request)).rejects.toMatchObject({
      code: 'stale',
      path: ['inserts', 'oldName', 'action'],
      message: 'The revision is stale.',
      request,
    })
    expect(JSON.parse(fetchMock.mock.calls[1][1].body as string)).toEqual({
      expectedRevision: revision,
      edits: request.edits,
    })
    expect(fetchMock.mock.calls[1][1].headers).toEqual(expect.objectContaining({
      Authorization: 'Bearer stored-bearer',
      'Content-Type': 'application/json',
    }))
    expect(store.getSnapshot().revision).toEqual(revision)
    store.dispose()
  })

  it('serializes mutations and sends null, false, zero, and empty values verbatim', async () => {
    const responses = [
      jsonResponse(snapshotPayload()),
      jsonResponse(snapshotPayload({ revision: { ...revision, version: 4, fingerprint: 'disk-4' } })),
      jsonResponse(snapshotPayload({ revision: { ...revision, version: 5, fingerprint: 'disk-5' } })),
    ]
    const fetchMock = vi.fn().mockImplementation(async () => responses.shift())
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()
    const first = store.mutate(store.request([
      edit(['defaults', 'actionDelay'], 0),
      edit(['defaults', 'history'], null),
      edit(['defaults', 'simEsc'], false),
      edit(['defaults', 'icon'], ''),
    ]))
    const second = store.mutate(store.request([edit(['defaults', 'returnDelay'], 0)]))
    await expect(Promise.all([first, second])).resolves.toHaveLength(2)
    expect(fetchMock.mock.calls[1][0]).toBe('/api/config/edits')
    expect(fetchMock.mock.calls[2][0]).toBe('/api/config/edits')
    expect(JSON.parse(fetchMock.mock.calls[1][1].body as string).edits).toEqual([
      { path: ['defaults', 'actionDelay'], operation: 'set', value: 0 },
      { path: ['defaults', 'history'], operation: 'set', value: null },
      { path: ['defaults', 'simEsc'], operation: 'set', value: false },
      { path: ['defaults', 'icon'], operation: 'set', value: '' },
    ])
    store.dispose()
  })

  it('does not publish a delayed poll over a newer write', async () => {
    vi.useFakeTimers()
    const poll = deferredResponse()
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockReturnValueOnce(poll.promise)
      .mockResolvedValueOnce(jsonResponse(versionPayload(5)))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 10 })
    await store.start()
    const observed: number[] = []
    store.subscribe((snapshot) => observed.push(snapshot.revision.version))
    await vi.advanceTimersByTimeAsync(10)
    await store.mutate(store.request([edit(['defaults', 'simEsc'], true)]))
    poll.resolve(jsonResponse(versionPayload(4)))
    await vi.advanceTimersByTimeAsync(0)
    expect(store.getSnapshot().revision.version).toBe(5)
    expect(observed).toEqual([5])
    store.dispose()
  })

  it('rejects a delayed write response when a newer poll has already been published', async () => {
    vi.useFakeTimers()
    const write = deferredResponse()
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockReturnValueOnce(write.promise)
      .mockResolvedValueOnce(jsonResponse(versionPayload(5)))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 10 })
    await store.start()
    const observed: number[] = []
    store.subscribe((snapshot) => observed.push(snapshot.revision.version))
    const mutation = store.mutate(store.request([edit(['defaults', 'simEsc'], true)]))
    const rejection = expect(mutation).rejects.toMatchObject({ code: 'stale' })
    await vi.advanceTimersByTimeAsync(10)
    expect(store.getSnapshot().revision.version).toBe(5)
    write.resolve(jsonResponse(versionPayload(4)))
    await rejection
    expect(store.getSnapshot().revision.version).toBe(5)
    expect(observed).toEqual([5])
    store.dispose()
  })

  it('accepts a write already observed by polling without publishing it twice', async () => {
    vi.useFakeTimers()
    const write = deferredResponse()
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockReturnValueOnce(write.promise)
      .mockResolvedValueOnce(jsonResponse(versionPayload(4)))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 10 })
    await store.start()
    const observed: number[] = []
    store.subscribe((snapshot) => observed.push(snapshot.revision.version))
    const mutation = store.mutate(store.request([edit(['defaults', 'simEsc'], true)]))
    await vi.advanceTimersByTimeAsync(10)
    write.resolve(jsonResponse(versionPayload(4)))
    await expect(mutation).resolves.toMatchObject({ snapshot: { revision: { version: 4 } } })
    expect(observed).toEqual([4])
    store.dispose()
  })

  it('ignores a delayed poll from a previous configuration source', async () => {
    vi.useFakeTimers()
    const poll = deferredResponse()
    const newSource = versionPayload(1, {
      configPath: '/tmp/other.json',
      revision: { generation: 'daemon-2', version: 1, fingerprint: 'other-1' },
    })
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockReturnValueOnce(poll.promise)
      .mockResolvedValueOnce(jsonResponse(newSource))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 10 })
    await store.start()
    await vi.advanceTimersByTimeAsync(10)
    await store.refresh()
    poll.resolve(jsonResponse(versionPayload(4)))
    await vi.advanceTimersByTimeAsync(0)
    expect(store.getSnapshot()).toMatchObject({ path: '/tmp/other.json', revision: { generation: 'daemon-2' } })
    store.dispose()
  })

  it('rejects a write response after the selected configuration changes', async () => {
    const write = deferredResponse()
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockReturnValueOnce(write.promise)
      .mockResolvedValueOnce(jsonResponse(versionPayload(1, {
        configPath: '/tmp/other.json',
        revision: { generation: 'daemon-2', version: 1, fingerprint: 'other-1' },
      })))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()
    const mutation = store.mutate(store.request([edit(['defaults', 'simEsc'], true)]))
    const rejection = expect(mutation).rejects.toMatchObject({ code: 'stale' })
    await vi.waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(2))
    await store.refresh()
    write.resolve(jsonResponse(versionPayload(4)))
    await rejection
    expect(store.getSnapshot()).toMatchObject({ path: '/tmp/other.json', revision: { generation: 'daemon-2' } })
    store.dispose()
  })

  it('renames an Insert and all inbound references in one atomic request', async () => {
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockResolvedValueOnce(jsonResponse(snapshotPayload({
        revision: { ...revision, version: 4, fingerprint: 'disk-4' },
      })))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    await store.renameAction('inserts', 'oldName', 'new.name')
    const body = JSON.parse(fetchMock.mock.calls[1][1].body as string) as { expectedRevision: Revision; edits: Edit[] }
    expect(body.expectedRevision).toEqual(revision)
    expect(body.edits).toEqual([
      { path: ['inserts', 'new.name'], operation: 'set', value: { action: '', nextAction: null, simEsc: false } },
      { path: ['inserts', 'other', 'nextAction'], operation: 'set', value: 'new.name' },
      { path: ['urls', 'open', 'nextAction'], operation: 'set', value: 'new.name' },
      { path: ['defaults', 'activeAction'], operation: 'set', value: 'new.name' },
      { path: ['inserts', 'oldName'], operation: 'remove' },
    ])
    store.dispose()
  })

  it('clears inbound references and deletes an Insert in one atomic request', async () => {
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockResolvedValueOnce(jsonResponse(snapshotPayload({
        revision: { ...revision, version: 4, fingerprint: 'disk-4' },
      })))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()
    await store.deleteAction('inserts', 'oldName')
    const body = JSON.parse(fetchMock.mock.calls[1][1].body as string) as { expectedRevision: Revision; edits: Edit[] }
    expect(body.expectedRevision).toEqual(revision)
    expect(body.edits).toEqual([
      { path: ['inserts', 'other', 'nextAction'], operation: 'set', value: '' },
      { path: ['urls', 'open', 'nextAction'], operation: 'set', value: '' },
      { path: ['defaults', 'activeAction'], operation: 'set', value: '' },
      { path: ['inserts', 'oldName'], operation: 'remove' },
    ])
    store.dispose()
  })

  it('creates a URL without changing static percent escapes or placeholder syntax', async () => {
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockResolvedValueOnce(jsonResponse(snapshotPayload({ revision: { ...revision, version: 4 } })))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    const action = { action: 'myapp://search?q=already%20encoded&term={{swResult}}', openWith: '', openBackground: false }
    await store.createAction('urls', 'search', action)
    const body = JSON.parse(fetchMock.mock.calls[1][1].body as string) as { edits: Edit[] }
    expect(body.edits).toEqual([{ path: ['urls', 'search'], operation: 'set', value: action }])
    store.dispose()
  })

  it('renames a URL and all inbound references in one atomic request', async () => {
    const payload = snapshotPayload()
    const config = payload.config as Record<string, Record<string, unknown>>
    const inserts = config.inserts as Record<string, Record<string, unknown>>
    inserts.other.nextAction = 'open'
    config.defaults.activeAction = 'open'
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(payload))
      .mockResolvedValueOnce(jsonResponse(snapshotPayload({ revision: { ...revision, version: 4 } })))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    await store.renameAction('urls', 'open', 'renamed')
    const body = JSON.parse(fetchMock.mock.calls[1][1].body as string) as { edits: Edit[] }
    expect(body.edits).toEqual([
      { path: ['urls', 'renamed'], operation: 'set', value: { action: 'https://example.test', nextAction: 'oldName' } },
      { path: ['inserts', 'other', 'nextAction'], operation: 'set', value: 'renamed' },
      { path: ['defaults', 'activeAction'], operation: 'set', value: 'renamed' },
      { path: ['urls', 'open'], operation: 'remove' },
    ])
    store.dispose()
  })

  it('clears inbound references and deletes a URL in one atomic request', async () => {
    const payload = snapshotPayload()
    const config = payload.config as Record<string, Record<string, unknown>>
    const inserts = config.inserts as Record<string, Record<string, unknown>>
    inserts.other.nextAction = 'open'
    config.defaults.activeAction = 'open'
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(payload))
      .mockResolvedValueOnce(jsonResponse(snapshotPayload({ revision: { ...revision, version: 4 } })))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    await store.deleteAction('urls', 'open')
    const body = JSON.parse(fetchMock.mock.calls[1][1].body as string) as { edits: Edit[] }
    expect(body.edits).toEqual([
      { path: ['inserts', 'other', 'nextAction'], operation: 'set', value: '' },
      { path: ['defaults', 'activeAction'], operation: 'set', value: '' },
      { path: ['urls', 'open'], operation: 'remove' },
    ])
    store.dispose()
  })

  it('sends script lifecycle edits with literal source and cross-group references', async () => {
    const payload = snapshotPayload()
    const config = payload.config as Record<string, Record<string, unknown>>
    const source = { action: 'tell application "Notes"\n  display dialog "{{swResult}}"\nend tell', scriptAsync: false, scriptWaitTimeout: 0 }
    config.scriptsAS = { 'old.script': source }
    ;(config.inserts.other as Record<string, unknown>).nextAction = 'old.script'
    config.defaults.activeAction = 'old.script'
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(payload))
      .mockResolvedValueOnce(jsonResponse(snapshotPayload({ revision: { ...revision, version: 4 } })))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()
    await store.renameAction('scriptsAS', 'old.script', 'new.script')
    const body = JSON.parse(fetchMock.mock.calls[1][1].body as string) as { expectedRevision: Revision; edits: Edit[] }
    expect(body.expectedRevision).toEqual(revision)
    expect(body.edits).toEqual([
      { path: ['scriptsAS', 'new.script'], operation: 'set', value: source },
      { path: ['inserts', 'other', 'nextAction'], operation: 'set', value: 'new.script' },
      { path: ['defaults', 'activeAction'], operation: 'set', value: 'new.script' },
      { path: ['scriptsAS', 'old.script'], operation: 'remove' },
    ])
    store.dispose()
  })

  it('reveals only the daemon-selected configuration through the authenticated bridge', async () => {
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockResolvedValueOnce(jsonResponse({ success: true }))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    await expect(store.revealConfiguration()).resolves.toBeUndefined()
    expect(fetchMock).toHaveBeenNthCalledWith(2, '/api/config/reveal', expect.objectContaining({
      method: 'POST',
      headers: expect.objectContaining({
        Authorization: 'Bearer stored-bearer',
        'Content-Type': 'application/json',
      }),
    }))
    expect(fetchMock.mock.calls[1][1]).not.toHaveProperty('body')
    store.dispose()
  })

  it('runs the explicit legacy migration endpoint and accepts its refreshed snapshot', async () => {
    const migrated = snapshotPayload({
      config: {
        ...snapshotPayload().config as Record<string, unknown>,
        configVersion: 3,
      },
      isLegacyOnDisk: false,
      revision: { ...revision, version: 4, fingerprint: 'disk-4' },
    })
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload({ isLegacyOnDisk: true })))
      .mockResolvedValueOnce(jsonResponse(migrated))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    await expect(store.updateConfiguration?.()).resolves.toMatchObject({ schemaVersion: 3, isLegacy: false })
    expect(fetchMock).toHaveBeenNthCalledWith(2, '/api/config/update', expect.objectContaining({
      method: 'POST',
      headers: expect.objectContaining({
        Authorization: 'Bearer stored-bearer',
        'Content-Type': 'application/json',
      }),
    }))
    expect(fetchMock.mock.calls[1][1]).not.toHaveProperty('body')
    expect(store.getSnapshot().isLegacy).toBe(false)
    store.dispose()
  })

  it('keeps a legacy snapshot read-only when the explicit migration fails', async () => {
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload({ isLegacyOnDisk: true })))
      .mockResolvedValueOnce(jsonResponse({ code: 'updateFailed', message: 'Migration failed.' }, 500))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    await expect(store.updateConfiguration?.()).rejects.toMatchObject({ code: 'persistence', message: 'Migration failed.' })
    expect(store.getSnapshot().isLegacy).toBe(true)
    expect(store.getSnapshot().readOnly).toEqual([{ path: [], reason: expect.stringContaining('legacy') }])
    store.dispose()
  })

  it('starts and polls the authenticated native folder picker', async () => {
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockResolvedValueOnce(jsonResponse({ operationID: 'picker-1', status: 'pending', path: null }, 202))
      .mockResolvedValueOnce(jsonResponse({ operationID: 'picker-1', status: 'selected', path: '~/Documents/superwhisper' }))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()

    await expect(store.chooseDirectory('watch')).resolves.toBe('~/Documents/superwhisper')
    expect(fetchMock).toHaveBeenNthCalledWith(2, '/api/folder-picker', expect.objectContaining({
      method: 'POST',
      headers: expect.objectContaining({
        Authorization: 'Bearer stored-bearer',
        'Content-Type': 'application/json',
      }),
      body: JSON.stringify({ purpose: 'watch' }),
    }))
    expect(fetchMock).toHaveBeenNthCalledWith(3, '/api/folder-picker/picker-1', expect.objectContaining({
      method: 'GET',
      headers: expect.objectContaining({ Authorization: 'Bearer stored-bearer' }),
    }))
    store.dispose()
  })

  it('treats folder-picker cancellation as a normal empty selection', async () => {
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(jsonResponse(snapshotPayload()))
      .mockResolvedValueOnce(jsonResponse({ operationID: 'picker-2', status: 'pending', path: null }, 202))
      .mockResolvedValueOnce(jsonResponse({ operationID: 'picker-2', status: 'cancelled', path: null }))
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })
    await store.start()
    await expect(store.chooseDirectory('moveTo')).resolves.toBeNull()
    store.dispose()
  })
})
