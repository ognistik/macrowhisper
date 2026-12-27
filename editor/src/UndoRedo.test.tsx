import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { describe, expect, it, vi } from 'vitest'
import App from './App'
import type { ConfigSnapshot } from './model/types'
import { FixtureStore } from './store/fixtureStore'

const button = (name: string) => screen.getByRole('button', { name })
const undo = () => button('Undo')
const redo = () => button('Redo')

// Revisions advance on every write, including undo and redo. Compare the
// actual configuration, including references and absent fields, separately.
function configuration(snapshot: ConfigSnapshot) {
  const { defaults, inserts, urls, shortcuts, scriptsShell, scriptsAS } = snapshot
  return { defaults, inserts, urls, shortcuts, scriptsShell, scriptsAS }
}

async function expectConfiguration(store: FixtureStore, expected: ReturnType<typeof configuration>) {
  await waitFor(() => expect(configuration(store.getSnapshot())).toEqual(expected))
}

async function openInsert(user: ReturnType<typeof userEvent.setup>, name: string) {
  if (!screen.queryByRole('navigation', { name: 'Insert actions' })) {
    const allSections = screen.queryByRole('button', { name: 'All sections' })
    if (allSections) await user.click(allSections)
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^Inserts/ }))
  }
  await user.click(within(screen.getByRole('navigation', { name: 'Insert actions' })).getByRole('option', { name: new RegExp(name) }))
}

describe('configuration undo and redo', () => {
  it('records acknowledged choices and blurred text, walks history, and discards redo on a new edit', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    const initial = configuration(store.getSnapshot())
    render(<App store={store} />)

    expect(undo()).toBeDisabled()
    expect(redo()).toBeDisabled()
    expect(undo().title).toMatch(/⌘|cmd|command/i)
    expect(redo().title).toMatch(/⌘|cmd|command/i)

    await user.selectOptions(screen.getByRole('combobox', { name: 'Simulate Escape' }), 'off')
    await waitFor(() => expect(store.getSnapshot().defaults.simEsc).toBe(false))
    await waitFor(() => expect(undo()).toBeEnabled())
    const choice = configuration(store.getSnapshot())

    const folder = screen.getByRole('textbox', { name: 'Superwhisper folder' })
    await user.clear(folder)
    await user.type(folder, '~/Documents/new-recordings')
    expect(configuration(store.getSnapshot())).toEqual(choice)
    fireEvent.blur(folder)
    await waitFor(() => expect(store.getSnapshot().defaults.watch).toBe('~/Documents/new-recordings'))
    const text = configuration(store.getSnapshot())
    expect(undo().title).not.toContain('new-recordings')
    expect(redo().title).not.toContain('new-recordings')

    await user.click(undo())
    await expectConfiguration(store, choice)
    await waitFor(() => expect(redo()).toBeEnabled())
    await user.click(undo())
    await expectConfiguration(store, initial)
    await waitFor(() => expect(undo()).toBeDisabled())
    await user.click(redo())
    await expectConfiguration(store, choice)
    await waitFor(() => expect(redo()).toBeEnabled())
    await user.click(redo())
    await expectConfiguration(store, text)
    await waitFor(() => expect(redo()).toBeDisabled())

    await user.click(undo())
    await expectConfiguration(store, choice)
    await waitFor(() => expect(redo()).toBeEnabled())
    await user.selectOptions(screen.getByRole('combobox', { name: 'System notifications' }), 'on')
    await waitFor(() => expect(store.getSnapshot().defaults.muteNotifications).toBe(true))
    await waitFor(() => expect(redo()).toBeDisabled())
  })

  it('restores the built-in mode after undoing a custom icon and reopens it on redo', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    render(<App store={store} />)
    const mode = screen.getByRole('combobox', { name: 'Default icon mode' })
    await user.selectOptions(mode, 'custom')
    const icon = screen.getByRole('textbox', { name: 'Custom icon' })
    await user.type(icon, '✎')
    fireEvent.blur(icon)
    await waitFor(() => expect(undo()).toBeEnabled())
    await user.click(undo())
    await waitFor(() => expect(mode).toHaveValue('empty'))
    expect(screen.queryByRole('textbox', { name: 'Custom icon' })).toBeNull()
    await user.click(redo())
    expect(await screen.findByRole('textbox', { name: 'Custom icon' })).toHaveValue('✎')
  })

  it.each(['activeAction', 'nextAction'] as const)('undoes and redoes rename and deletion with cross-group references and Defaults.%s', async (defaultReference) => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    store.simulateExternalChange((snapshot) => {
      snapshot.defaults[defaultReference] = 'quickReply'
      snapshot.urls.search.nextAction = 'quickReply'
      snapshot.scriptsShell.copyResult.nextAction = 'quickReply'
    })
    const initial = configuration(store.getSnapshot())
    render(<App store={store} />)
    await openInsert(user, 'quickReply')

    await user.click(button('Rename'))
    const name = screen.getByRole('textbox', { name: 'Action name' })
    await user.clear(name)
    await user.type(name, 'newReply')
    await user.click(button('Save name'))
    await waitFor(() => expect(store.getSnapshot().inserts.newReply).toBeDefined())
    await waitFor(() => expect(undo()).toBeEnabled())
    const renamed = configuration(store.getSnapshot())
    expect(renamed.defaults[defaultReference]).toBe('newReply')
    expect(renamed.urls.search.nextAction).toBe('newReply')
    expect(renamed.scriptsShell.copyResult.nextAction).toBe('newReply')

    await user.click(undo())
    await expectConfiguration(store, initial)
    await waitFor(() => expect(redo()).toBeEnabled())
    await user.click(redo())
    await expectConfiguration(store, renamed)
    await waitFor(() => expect(undo()).toBeEnabled())

    // Find the renamed action again if history navigation changed the view.
    if (!screen.queryByRole('button', { name: 'More actions for newReply' })) {
      await openInsert(user, 'newReply')
    }
    await user.click(button('More actions for newReply'))
    await user.click(screen.getByRole('menuitem', { name: 'Delete' }))
    const dialog = within(screen.getByRole('dialog', { name: /Delete/ }))
    await user.click(dialog.getByRole('button', { name: 'Clear links and delete' }))
    await waitFor(() => expect(store.getSnapshot().inserts.newReply).toBeUndefined())
    await waitFor(() => expect(undo()).toBeEnabled())
    const deleted = configuration(store.getSnapshot())
    expect(deleted.defaults[defaultReference]).toBe('')
    expect(deleted.urls.search.nextAction).toBe('')
    expect(deleted.scriptsShell.copyResult.nextAction).toBe('')

    await user.click(undo())
    await expectConfiguration(store, renamed)
    await waitFor(() => expect(redo()).toBeEnabled())
    await user.click(redo())
    await expectConfiguration(store, deleted)
    await waitFor(() => expect(undo()).toBeEnabled())
    // The earlier rename is still a separate history entry.
    await user.click(undo())
    await expectConfiguration(store, renamed)
    await waitFor(() => expect(undo()).toBeEnabled())
    await user.click(undo())
    await expectConfiguration(store, initial)
  })

  it('preserves custom Insert text when redoing a switch to Do nothing', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    render(<App store={store} />)
    await openInsert(user, 'quickReply')
    const mode = screen.getByRole('combobox', { name: 'Payload mode' })
    const original = store.getSnapshot().inserts.quickReply.action
    await user.selectOptions(mode, 'none')
    await waitFor(() => expect(undo()).toBeEnabled())
    await user.click(undo())
    await waitFor(() => expect(mode).toHaveValue('text'))
    expect(store.getSnapshot().inserts.quickReply.action).toBe(original)
    await user.click(redo())
    await waitFor(() => expect(mode).toHaveValue('none'))
    await user.selectOptions(mode, 'text')
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.action).toBe(original))
  })

  it('keeps pins attached to renamed and restored actions', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    await store.setPinnedActions([{ group: 'inserts', name: 'quickReply' }])
    render(<App store={store} />)
    await openInsert(user, 'quickReply')
    await user.click(button('Rename'))
    const name = screen.getByRole('textbox', { name: 'Action name' })
    await user.clear(name)
    await user.type(name, 'renamed')
    await user.click(button('Save name'))
    await waitFor(() => expect(undo()).toBeEnabled())
    await user.click(undo())
    await waitFor(() => expect(store.getPinnedActions()).resolves.toEqual([{ group: 'inserts', name: 'quickReply' }]))
    await user.click(redo())
    await waitFor(() => expect(store.getPinnedActions()).resolves.toEqual([{ group: 'inserts', name: 'renamed' }]))
    await user.click(button('More actions for renamed'))
    await user.click(screen.getByRole('menuitem', { name: 'Delete' }))
    await user.click(within(screen.getByRole('dialog')).getByRole('button', { name: /delete/i }))
    await waitFor(() => expect(store.getPinnedActions()).resolves.toEqual([]))
    await user.click(undo())
    await waitFor(() => expect(store.getPinnedActions()).resolves.toEqual([{ group: 'inserts', name: 'renamed' }]))
  })

  it('tracks creation and duplication as separate transactions', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    const initial = configuration(store.getSnapshot())
    render(<App store={store} />)
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^Inserts/ }))
    await user.click(button('New Insert'))
    await user.type(screen.getByRole('textbox', { name: 'Name' }), 'Fresh insert')
    await user.click(button('Create Insert'))
    await waitFor(() => expect(store.getSnapshot().inserts['Fresh insert']).toBeDefined())
    await waitFor(() => expect(undo()).toBeEnabled())
    const created = configuration(store.getSnapshot())
    await user.click(button('More actions for Fresh insert'))
    await user.click(screen.getByRole('menuitem', { name: 'Duplicate' }))
    await user.click(button('Duplicate'))
    await waitFor(() => expect(store.getSnapshot().inserts['Fresh insert copy']).toBeDefined())
    const duplicated = configuration(store.getSnapshot())
    await user.click(undo())
    await expectConfiguration(store, created)
    await waitFor(() => expect(undo()).toBeEnabled())
    await user.click(undo())
    await expectConfiguration(store, initial)
    await waitFor(() => expect(redo()).toBeEnabled())
    await user.click(redo())
    await expectConfiguration(store, created)
    await waitFor(() => expect(redo()).toBeEnabled())
    await user.click(redo())
    await expectConfiguration(store, duplicated)
  })

  it('clears both history directions on an external revision and retains the external edit', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    render(<App store={store} />)
    await user.selectOptions(screen.getByRole('combobox', { name: 'Simulate Escape' }), 'off')
    await waitFor(() => expect(undo()).toBeEnabled())
    await user.selectOptions(screen.getByRole('combobox', { name: 'System notifications' }), 'on')
    await waitFor(() => expect(store.getSnapshot().defaults.muteNotifications).toBe(true))
    await user.click(undo())
    await waitFor(() => expect(redo()).toBeEnabled())
    await waitFor(() => expect(undo()).toBeEnabled())
    act(() => { store.simulateExternalChange({ path: ['defaults', 'watch'], operation: 'set', value: '~/external' }) })
    await waitFor(() => expect(undo()).toBeDisabled())
    expect(redo()).toBeDisabled()
    expect(store.getSnapshot().defaults.watch).toBe('~/external')
    expect(store.getSnapshot().defaults.simEsc).toBe(false)
  })

  it('keeps the undo entry and persisted value when the undo write fails', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated', { writeDelayMs: 20 })
    const initial = configuration(store.getSnapshot())
    render(<App store={store} />)
    await user.selectOptions(screen.getByRole('combobox', { name: 'Simulate Escape' }), 'off')
    await waitFor(() => expect(undo()).toBeEnabled())
    const saved = configuration(store.getSnapshot())
    const mutate = vi.spyOn(store, 'mutate')
    store.setFailWrites(true, 'Disk unavailable')
    await user.click(undo())
    await waitFor(() => expect(mutate).toHaveBeenCalledTimes(1))
    await screen.findByText(/Disk unavailable/)
    await waitFor(() => expect(undo()).toBeEnabled())
    expect(configuration(store.getSnapshot())).toEqual(saved)
    expect(redo()).toBeDisabled()

    store.setFailWrites(false)
    await user.click(undo())
    await expectConfiguration(store, initial)
    await waitFor(() => expect(redo()).toBeEnabled())
  })

  it('does not record a failed field save', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated', { failWrites: true, failureMessage: 'Disk unavailable' })
    const initial = configuration(store.getSnapshot())
    render(<App store={store} />)
    await user.selectOptions(screen.getByRole('combobox', { name: 'Simulate Escape' }), 'off')
    await screen.findByText(/Disk unavailable/)
    expect(configuration(store.getSnapshot())).toEqual(initial)
    expect(undo()).toBeDisabled()
    expect(redo()).toBeDisabled()
    await user.click(button('Revert'))
    expect(undo()).toBeDisabled()
  })

  it('starts with empty history when the editor is reopened', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    const view = render(<App store={store} />)
    await user.selectOptions(screen.getByRole('combobox', { name: 'Simulate Escape' }), 'off')
    await waitFor(() => expect(undo()).toBeEnabled())
    view.unmount()
    await act(async () => { render(<App store={store} />) })
    expect(store.getSnapshot().defaults.simEsc).toBe(false)
    expect(undo()).toBeDisabled()
    expect(redo()).toBeDisabled()
  })

  it('handles command shortcuts outside text fields and leaves native text undo alone', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    render(<App store={store} />)
    await user.selectOptions(screen.getByRole('combobox', { name: 'Simulate Escape' }), 'off')
    await waitFor(() => expect(undo()).toBeEnabled())

    const folder = screen.getByRole('textbox', { name: 'Superwhisper folder' })
    await user.clear(folder)
    await user.type(folder, '~/unsaved')
    expect(fireEvent.keyDown(folder, { key: 'z', code: 'KeyZ', metaKey: true })).toBe(true)
    expect(folder).toHaveValue('~/unsaved')
    expect(store.getSnapshot().defaults.simEsc).toBe(false)
    // Revert the uncommitted draft before using the global shortcut.
    await user.click(button('Revert'))
    const heading = screen.getByRole('heading', { name: 'Defaults', level: 1 })
    heading.focus()
    fireEvent.keyDown(heading, { key: 'z', code: 'KeyZ', metaKey: true })
    await waitFor(() => expect(store.getSnapshot().defaults.simEsc).toBe(true))
    await waitFor(() => expect(redo()).toBeEnabled())
    fireEvent.keyDown(heading, { key: 'Z', code: 'KeyZ', metaKey: true, shiftKey: true })
    await waitFor(() => expect(store.getSnapshot().defaults.simEsc).toBe(false))
  })

  it('keeps history available while navigating to another action group with the keyboard', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    render(<App store={store} />)
    await user.selectOptions(screen.getByRole('combobox', { name: 'Simulate Escape' }), 'off')
    await waitFor(() => expect(undo()).toBeEnabled())
    screen.getByRole('heading', { name: 'Defaults', level: 1 }).focus()
    fireEvent.keyDown(document, { key: '4' })
    const shell = within(await screen.findByRole('navigation', { name: 'Shell actions' })).getByRole('option', { name: /copyResult/ })
    await waitFor(() => expect(shell).toHaveFocus())
    await user.keyboard('{Enter}')
    expect(screen.getByRole('heading', { name: 'copyResult' })).toBeInTheDocument()
    const heading = screen.getByRole('heading', { name: 'copyResult' })
    heading.focus()
    fireEvent.keyDown(heading, { key: 'z', code: 'KeyZ', metaKey: true })
    await waitFor(() => expect(store.getSnapshot().defaults.simEsc).toBe(true))
    expect(screen.getByRole('heading', { name: 'copyResult' })).toBeInTheDocument()
    await waitFor(() => expect(redo()).toBeEnabled())
  })
})
