import { act, render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { describe, expect, it } from 'vitest'
import App from './App'
import type { ConfigSnapshot, EditRequest } from './model/types'
import { ApiStore } from './store/apiStore'
import { FixtureStore } from './store/fixtureStore'

function response(body: unknown, status = 200): Response {
  return {
    ok: status >= 200 && status < 300,
    status,
    statusText: status === 200 ? 'OK' : 'Error',
    json: async () => structuredClone(body),
  } as Response
}

/** A shared HTTP boundary for independent tabs, with revision-checked writes. */
function makeServer() {
  const disk = new FixtureStore('populated')
  disk.simulateExternalChange((snapshot) => {
    snapshot.defaults.activeAction = 'quickReply'
    snapshot.urls.search.nextAction = 'quickReply'
    snapshot.scriptsShell.copyResult.nextAction = 'quickReply'
  })
  const requests: EditRequest[] = []
  const payload = (snapshot: ConfigSnapshot) => ({
    config: {
      configVersion: snapshot.schemaVersion,
      defaults: snapshot.defaults,
      inserts: snapshot.inserts,
      urls: snapshot.urls,
      shortcuts: snapshot.shortcuts,
      scriptsShell: snapshot.scriptsShell,
      scriptsAS: snapshot.scriptsAS,
    },
    revision: snapshot.revision,
    configPath: snapshot.path,
    diskIsValid: true,
    isLegacyOnDisk: false,
    diskIssues: [],
  })
  const fetch: typeof globalThis.fetch = async (input, init) => {
    const path = String(input)
    if (path === '/api/session') return response({ sessionToken: 'test-session' })
    const headers = init?.headers as Record<string, string>
    if (headers?.Authorization !== 'Bearer test-session') return response({ message: 'Unauthorized' }, 401)
    if (path === '/api/config' && init?.method === 'GET') return response(payload(disk.getSnapshot()))
    if (path.startsWith('/api/config/pins?') && init?.method === 'GET') return response({ pins: [] })
    if (path === '/api/config/edits' && init?.method === 'POST') {
      const request = JSON.parse(String(init.body)) as EditRequest
      requests.push(request)
      const current = disk.getSnapshot().revision
      if (request.expectedRevision.generation !== current.generation
        || request.expectedRevision.version !== current.version
        || request.expectedRevision.fingerprint !== current.fingerprint) {
        return response({ code: 'staleRevision', message: 'Configuration changed.' }, 409)
      }
      const result = await disk.mutate(request)
      return response(payload(result.snapshot))
    }
    throw new Error(`Unexpected request: ${init?.method} ${path}`)
  }
  const tab = () => new ApiStore({ fetch, bootstrapToken: 'one-use-token', sessionStorage: null, pollIntervalMs: 0 })
  return { disk, requests, tab }
}

describe('live API configuration history', () => {
  it('replays linked renames through the API and clears history after another tab saves', async () => {
    const user = userEvent.setup()
    const server = makeServer()
    const first = server.tab()
    const second = server.tab()
    await Promise.all([first.start(), second.start()])
    const view = render(<App store={first} />)
    try {
      await user.selectOptions(screen.getByRole('combobox', { name: 'Simulate Escape' }), 'off')
      await waitFor(() => expect(screen.getByRole('button', { name: 'Undo' })).toBeEnabled())
      await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^Inserts/ }))
      await user.click(within(screen.getByRole('navigation', { name: 'Insert actions' })).getByRole('option', { name: /quickReply/ }))
      await user.click(screen.getByRole('button', { name: 'Rename' }))
      const name = screen.getByRole('textbox', { name: 'Action name' })
      await user.clear(name)
      await user.type(name, 'renamedReply')
      await user.click(screen.getByRole('button', { name: 'Save name' }))
      await waitFor(() => expect(server.disk.getSnapshot().defaults.activeAction).toBe('renamedReply'))
      await waitFor(() => expect(screen.getByRole('button', { name: 'Undo' })).toBeEnabled())

      await user.click(screen.getByRole('button', { name: 'Undo' }))
      await waitFor(() => expect(screen.getByRole('button', { name: 'Redo' })).toBeEnabled())
      expect(server.disk.getSnapshot().defaults.activeAction).toBe('quickReply')
      expect(server.disk.getSnapshot().urls.search.nextAction).toBe('quickReply')
      expect(server.disk.getSnapshot().scriptsShell.copyResult.nextAction).toBe('quickReply')
      expect(screen.getByRole('button', { name: 'Undo' })).toBeEnabled()

      await user.click(screen.getByRole('button', { name: 'Redo' }))
      await waitFor(() => expect(server.disk.getSnapshot().urls.search.nextAction).toBe('renamedReply'))
      await waitFor(() => expect(screen.getByRole('button', { name: 'Undo' })).toBeEnabled())
      await user.click(screen.getByRole('button', { name: 'Undo' }))
      await waitFor(() => expect(screen.getByRole('button', { name: 'Redo' })).toBeEnabled())

      await second.refresh()
      await second.mutate(second.request([{ path: ['defaults', 'watch'], operation: 'set', value: '~/other-tab' }]))
      await act(async () => { await first.refresh() })
      expect(screen.getByRole('button', { name: 'Undo' })).toBeDisabled()
      expect(screen.getByRole('button', { name: 'Redo' })).toBeDisabled()
      expect(server.disk.getSnapshot().defaults.watch).toBe('~/other-tab')
      expect(server.disk.getSnapshot().defaults.activeAction).toBe('quickReply')
      expect(server.requests.map((request) => request.expectedRevision.version))
        .toEqual(server.requests.map((_, index) => server.requests[0].expectedRevision.version + index))
    } finally {
      view.unmount()
      first.dispose()
      second.dispose()
    }
  })
})
