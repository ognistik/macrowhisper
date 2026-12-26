import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import App, { defaultFieldGroups, overrideFields } from './App'
import { defaultsSchema, insertSchema } from './generated/schema'
import { FixtureStore } from './store/fixtureStore'
import { ApiStore } from './store/apiStore'
import { createDefaultStore } from './store/defaultStore'
import type { ConfigSnapshot, PinnedActionRef, StoreScenario } from './model/types'
import type { EditorStore } from './model/types'

function installMediaQuery(matches: boolean) {
  const media = {
    matches,
    media: '(max-width: 780px)',
    onchange: null,
    addEventListener: vi.fn(),
    removeEventListener: vi.fn(),
    addListener: vi.fn(),
    removeListener: vi.fn(),
    dispatchEvent: vi.fn(() => true),
  }
  Object.defineProperty(window, 'matchMedia', {
    configurable: true,
    value: vi.fn(() => media),
  })
  return media
}

function renderWithStore(scenario: StoreScenario = 'populated', writeDelayMs = 0) {
  const store = new FixtureStore(scenario, { writeDelayMs })
  render(<App store={store} />)
  return store
}

async function waitForSaved() {
  await waitFor(() => expect(screen.getAllByText('Updated in preview').length).toBeGreaterThan(0))
}

function liveLikeStore(fixture = new FixtureStore('populated', { writeDelayMs: 35 })): EditorStore {
  return {
    getSnapshot: () => fixture.getSnapshot(),
    subscribe: (listener) => fixture.subscribe(listener),
    request: (edits) => fixture.request(edits),
    mutate: (request) => fixture.mutate(request),
    createInsert: (name, action) => fixture.createInsert(name, action),
    duplicateInsert: (sourceName, targetName) => fixture.duplicateInsert(sourceName, targetName),
    renameInsert: (sourceName, targetName) => fixture.renameInsert(sourceName, targetName),
    deleteInsert: (name) => fixture.deleteInsert(name),
    createUrl: (name, action) => fixture.createUrl(name, action),
    duplicateUrl: (sourceName, targetName) => fixture.duplicateUrl(sourceName, targetName),
    renameUrl: (sourceName, targetName) => fixture.renameUrl(sourceName, targetName),
    deleteUrl: (name) => fixture.deleteUrl(name),
  }
}

function switchablePinStore(initialPins: Record<string, PinnedActionRef[]> = {}) {
  const fixture = new FixtureStore('populated')
  let snapshot = { ...fixture.getSnapshot(), path: '/tmp/config-a.json' }
  const listeners = new Set<(next: ConfigSnapshot) => void>()
  const pins = new Map(Object.entries(initialPins))
  const getPinnedActions = vi.fn(async (path = snapshot.path) => structuredClone(pins.get(path) ?? []))
  const setPinnedActions = vi.fn(async (next: PinnedActionRef[], path = snapshot.path) => {
    pins.set(path, structuredClone(next))
    return structuredClone(next)
  })
  const store: EditorStore = {
    getSnapshot: () => structuredClone(snapshot),
    subscribe: (listener) => { listeners.add(listener); return () => { listeners.delete(listener) } },
    request: (edits) => fixture.request(edits),
    mutate: (request) => fixture.mutate(request),
    createInsert: (name, action) => fixture.createInsert(name, action),
    duplicateInsert: (sourceName, targetName) => fixture.duplicateInsert(sourceName, targetName),
    renameInsert: (sourceName, targetName) => fixture.renameInsert(sourceName, targetName),
    deleteInsert: (name) => fixture.deleteInsert(name),
    createUrl: (name, action) => fixture.createUrl(name, action),
    duplicateUrl: (sourceName, targetName) => fixture.duplicateUrl(sourceName, targetName),
    renameUrl: (sourceName, targetName) => fixture.renameUrl(sourceName, targetName),
    deleteUrl: (name) => fixture.deleteUrl(name),
    getPinnedActions,
    setPinnedActions,
  }
  const select = (path: string, changes: Partial<ConfigSnapshot> = {}) => {
    snapshot = { ...fixture.getSnapshot(), ...changes, path }
    for (const listener of listeners) listener(structuredClone(snapshot))
  }
  return { store, select, pins, getPinnedActions, setPinnedActions }
}

describe('configuration editor interactions', () => {
  beforeEach(() => {
    try {
      window.localStorage?.clear()
    } catch {
      // Node's jsdom runtime may omit localStorage unless a storage file is set.
    }
    installMediaQuery(false)
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('uses fixture data on an alternate Vite port and the API in a packaged build', () => {
    const originalWindow = window
    vi.stubGlobal('window', { ...window, location: { ...window.location, port: '5174' } })
    try {
      expect(createDefaultStore()).toBeInstanceOf(FixtureStore)
      const packaged = createDefaultStore(false)
      expect(packaged).toBeInstanceOf(ApiStore)
      ;(packaged as ApiStore).dispose()
    } finally {
      vi.stubGlobal('window', originalWindow)
      vi.unstubAllGlobals()
    }
  })

  it('keeps rendered field metadata aligned with the generated schema', () => {
    // The fallback remains schema-backed, but its only editor control now
    // lives in the sticky top bar rather than among the Defaults fields.
    const defaultControls = [...defaultFieldGroups.flatMap((section) => section.fields), 'activeAction']
    const insertControls = [
      ...overrideFields,
      'action',
      'inputCondition',
      'nextAction',
      'triggerVoice',
      'triggerApps',
      'triggerModes',
      'triggerUrls',
      'triggerLogic',
    ]

    expect([...new Set([...defaultControls, 'noUpdates', 'noNoti'])].sort()).toEqual(Object.keys(defaultsSchema).sort())
    expect([...new Set(insertControls)].sort()).toEqual(Object.keys(insertSchema).sort())
  })

  it('keeps one sticky fallback picker while preserving serialized field changes', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()

    const fallback = screen.getByRole('combobox', { name: 'Current fallback action' })
    expect(screen.getAllByRole('combobox', { name: /fallback action/i })).toHaveLength(1)
    expect(screen.queryByRole('combobox', { name: 'Fallback action' })).not.toBeInTheDocument()
    await user.click(fallback)
    const fallbackChoices = screen.getByRole('listbox', { name: 'Current fallback action choices' })
    expect(within(fallbackChoices).getByRole('option', { name: /No fallback/ })).toBeInTheDocument()
    expect(within(fallbackChoices).queryByRole('option', { name: /explicit/ })).not.toBeInTheDocument()
    expect(within(fallbackChoices).queryByRole('option', { name: 'Use built-in (autoPaste)' })).not.toBeInTheDocument()

    await user.click(within(fallbackChoices).getByRole('option', { name: /quickReply/ }))
    const notifications = screen.getByRole('combobox', { name: 'System notifications' })
    const updates = screen.getByRole('combobox', { name: 'Automatic update checks' })
    expect(updates.closest('.select-metadata-stack')).toHaveTextContent('Built-in')
    // Both writes start from the same visible revision. The editor queues the
    // second write against the first result instead of surfacing a stale error.
    await user.selectOptions(notifications, 'on')
    await user.selectOptions(updates, 'on')
    await waitFor(() => {
      expect(store.getSnapshot().defaults.activeAction).toBe('quickReply')
      expect(store.getSnapshot().defaults.muteNotifications).toBe(true)
      expect(store.getSnapshot().defaults.disableUpdateCheck).toBe(true)
    })
    expect(fallback).toHaveTextContent('quickReply')
    expect(notifications).toHaveValue('on')
    expect(updates).toHaveValue('on')
    expect(within(updates).getByRole('option', { name: 'Allow checks' })).toBeInTheDocument()
    expect(updates.closest('.select-metadata-stack')).not.toHaveTextContent('Built-in')
  })

  it('changes the fallback from the sticky top bar without duplicating it in Defaults', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const topbarFallback = screen.getByRole('combobox', { name: 'Current fallback action' })

    await user.click(topbarFallback)
    const choices = screen.getByRole('listbox', { name: 'Current fallback action choices' })
    await user.click(within(choices).getByRole('option', { name: /No fallback/ }))

    await waitFor(() => expect(store.getSnapshot().defaults.activeAction).toBe(''))
    expect(topbarFallback).toHaveTextContent('No fallback')
    expect(screen.getAllByRole('combobox', { name: /fallback action/i })).toHaveLength(1)
    expect(screen.queryByRole('combobox', { name: 'Fallback action' })).not.toBeInTheDocument()
  })

  it('separates built-in action choices from explicit values', async () => {
    const user = userEvent.setup()
    renderWithStore()

    const fallback = screen.getByRole('combobox', { name: 'Current fallback action' })
    const updates = screen.getByRole('combobox', { name: 'Automatic update checks' })
    const moveRecording = screen.getByRole('combobox', { name: 'Move recording mode' })

    await user.click(fallback)
    const fallbackChoices = screen.getByRole('listbox', { name: 'Current fallback action choices' })
    expect(within(fallbackChoices).getByRole('group', { name: 'Built-in value' })).toHaveTextContent('Auto-paste')
    expect(within(fallbackChoices).getByRole('group', { name: 'Actions' })).toHaveTextContent('No fallback')
    expect(updates.querySelector('optgroup[label="Built-in value"] + hr + optgroup[label="Explicit values"]')).toBeInTheDocument()
    expect(moveRecording.querySelector('optgroup[label="Built-in value"] + hr + optgroup[label="Explicit values"]')).toBeInTheDocument()
  })

  it('browses Inserts without replacing Defaults, then opens a concrete Insert', async () => {
    const user = userEvent.setup()
    renderWithStore()

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))

    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    const firstInsert = within(actionList).getByRole('option', { name: /autoPaste/ })
    const dailyNotes = within(actionList).getByRole('option', { name: /dailyNotes/ })
    expect(firstInsert).toHaveAttribute('aria-selected', 'false')
    expect(screen.getByRole('heading', { name: 'Defaults' })).toBeInTheDocument()
    expect(screen.queryByRole('heading', { name: 'autoPaste' })).not.toBeInTheDocument()

    firstInsert.focus()
    await user.keyboard('{ArrowDown}')
    expect(dailyNotes).toHaveFocus()
    expect(screen.getByRole('heading', { name: 'Defaults' })).toBeInTheDocument()
    await user.keyboard('{Enter}')
    expect(screen.getByRole('heading', { name: 'dailyNotes' })).toBeInTheDocument()
    const logic = screen.getByRole('combobox', { name: 'Trigger logic' })
    expect(within(logic).getByRole('option', { name: 'Any type can match (default)' })).toBeInTheDocument()
    expect(within(logic).getByRole('option', { name: 'All types must match' })).toBeInTheDocument()
    expect(within(logic).queryByRole('option', { name: /Use Defaults/ })).not.toBeInTheDocument()
    expect(within(logic).queryByRole('option', { name: /explicit empty/ })).not.toBeInTheDocument()
  })

  it.each([
    ['1', 'Insert actions'],
    ['2', 'URL actions'],
    ['3', 'Shortcut actions'],
    ['4', 'Shell actions'],
    ['5', 'AppleScript actions'],
  ])('uses %s to browse its action group without replacing the editor', async (key, navigationName) => {
    renderWithStore()
    const defaultsHeading = screen.getByRole('heading', { name: 'Defaults', level: 1 })

    fireEvent.keyDown(document, { key })

    const navigation = await screen.findByRole('navigation', { name: navigationName })
    const firstAction = within(navigation).getAllByRole('option')[0]
    await waitFor(() => expect(firstAction).toHaveFocus())
    expect(screen.getByRole('heading', { name: 'Defaults', level: 1 })).toBe(defaultsHeading)
  })

  it('uses 0 to return to All sections and focus Defaults without changing the editor', async () => {
    renderWithStore()
    const defaultsHeading = screen.getByRole('heading', { name: 'Defaults', level: 1 })

    fireEvent.keyDown(document, { key: '1' })
    await screen.findByRole('navigation', { name: 'Insert actions' })
    fireEvent.keyDown(document, { key: '0' })

    const root = await screen.findByRole('navigation', { name: 'Configuration sections' })
    const defaults = within(root).getByRole('button', { name: 'Defaults' })
    await waitFor(() => expect(defaults).toHaveFocus())
    expect(screen.getByRole('heading', { name: 'Defaults', level: 1 })).toBe(defaultsHeading)
  })

  it('reveals a collapsed desktop rail and focuses the requested group destination', async () => {
    const user = userEvent.setup()
    renderWithStore()

    await user.click(screen.getByRole('button', { name: 'Hide sidebar' }))
    expect(screen.queryByRole('navigation', { name: 'Configuration sections' })).not.toBeInTheDocument()
    fireEvent.keyDown(document, { key: '2' })

    const navigation = await screen.findByRole('navigation', { name: 'URL actions' })
    const firstAction = within(navigation).getAllByRole('option')[0]
    await waitFor(() => expect(firstAction).toHaveFocus())
    expect(screen.getByRole('button', { name: 'Hide sidebar' })).toHaveAttribute('aria-expanded', 'true')
    expect(screen.getByRole('heading', { name: 'Defaults', level: 1 })).toBeInTheDocument()
  })

  it('opens the narrow drawer and focuses the requested group destination', async () => {
    installMediaQuery(true)
    renderWithStore()

    fireEvent.keyDown(document, { key: '5' })

    const drawer = await screen.findByRole('dialog', { name: 'Configuration navigation' })
    const navigation = within(drawer).getByRole('navigation', { name: 'AppleScript actions' })
    const firstAction = within(navigation).getAllByRole('option')[0]
    await waitFor(() => expect(firstAction).toHaveFocus())
    expect(screen.getByRole('heading', { name: 'Defaults', level: 1 })).toBeInTheDocument()
  })

  it('ignores number shortcuts while an input, textarea, select, or editable region is active', async () => {
    renderWithStore()
    await act(async () => {})
    const targets: HTMLElement[] = [
      document.createElement('input'),
      document.createElement('textarea'),
      document.createElement('select'),
    ]
    const editable = document.createElement('div')
    editable.setAttribute('contenteditable', 'true')
    targets.push(editable)

    for (const target of targets) {
      document.body.append(target)
      target.focus()
      fireEvent.keyDown(target, { key: '1' })
      expect(screen.queryByRole('navigation', { name: 'Insert actions' })).not.toBeInTheDocument()
      target.remove()
    }
  })

  it('ignores modified, repeated, and composing number keys', async () => {
    renderWithStore()
    const ignoredEvents = [
      { key: '1', metaKey: true },
      { key: '1', ctrlKey: true },
      { key: '1', altKey: true },
      { key: '1', shiftKey: true },
      { key: '1', repeat: true },
      { key: '1', isComposing: true },
    ]

    for (const event of ignoredEvents) {
      fireEvent.keyDown(document, event)
      expect(screen.queryByRole('navigation', { name: 'Insert actions' })).not.toBeInTheDocument()
    }

    fireEvent.keyDown(document, { key: '1' })
    expect(await screen.findByRole('navigation', { name: 'Insert actions' })).toBeInTheDocument()
  })

  it('ignores number shortcuts from a non-sidebar dialog or menu', async () => {
    const user = userEvent.setup()
    renderWithStore()

    await user.click(screen.getByText('Recordings', { selector: 'strong' }))
    const watch = screen.getByRole('textbox', { name: 'Superwhisper folder' })
    await user.click(within(watch.closest('.setting-row') as HTMLElement).getByRole('button', { name: 'Choose Superwhisper folder' }))
    const dialog = screen.getByRole('dialog', { name: 'Folder picker preview' })
    fireEvent.keyDown(within(dialog).getByRole('button', { name: 'Continue typing' }), { key: '1' })
    expect(screen.queryByRole('navigation', { name: 'Insert actions' })).not.toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Continue typing' }))

    const sections = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(sections).getByRole('button', { name: /^Inserts/ }))
    const insertList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(insertList).getByRole('option', { name: /dailyNotes/ }))
    await user.click(screen.getByRole('button', { name: 'More actions for dailyNotes' }))
    const menu = screen.getByRole('menu', { name: 'Actions for dailyNotes' })
    fireEvent.keyDown(within(menu).getByRole('menuitem', { name: 'Pin action' }), { key: '3' })
    expect(screen.getByRole('navigation', { name: 'Insert actions' })).toBeInTheDocument()
    expect(screen.queryByRole('navigation', { name: 'Shortcut actions' })).not.toBeInTheDocument()
  })

  it('includes All sections and New Insert or New URL in group arrow navigation', async () => {
    const user = userEvent.setup()
    renderWithStore()

    const enterGroupAndCreate = async (group: 'Inserts' | 'URLs', noun: 'Insert' | 'URL') => {
      const root = screen.getByRole('navigation', { name: 'Configuration sections' })
      await user.click(within(root).getByRole('button', { name: new RegExp(`^${group}`) }))

      const navigation = screen.getByRole('navigation', { name: noun === 'Insert' ? 'Insert actions' : 'URL actions' })
      const firstAction = within(navigation).getAllByRole('option')[0]
      await waitFor(() => expect(firstAction).toHaveFocus())
      await user.keyboard('{ArrowUp}')
      const create = within(navigation).getByRole('button', { name: `New ${noun}` })
      expect(create).toHaveFocus()
      await user.keyboard('{Enter}')
      expect(screen.getByRole('textbox', { name: 'Name' })).toHaveFocus()
      await user.click(screen.getByRole('button', { name: 'Cancel' }))

      firstAction.focus()
      await user.keyboard('{Home}')
      const allSections = within(navigation).getByRole('button', { name: 'All sections' })
      expect(allSections).toHaveFocus()
      await user.keyboard('{Enter}')
      expect(screen.getByRole('navigation', { name: 'Configuration sections' })).toBeInTheDocument()
    }

    await enterGroupAndCreate('Inserts', 'Insert')
    await enterGroupAndCreate('URLs', 'URL')
  })

  it('restores keyboard focus to the exited group when returning to root sections', async () => {
    const user = userEvent.setup()
    renderWithStore()

    const root = screen.getByRole('navigation', { name: 'Configuration sections' })
    const defaults = within(root).getByRole('button', { name: 'Defaults' })
    defaults.focus()
    await user.keyboard('{ArrowDown}')
    const inserts = within(root).getByRole('button', { name: /^Inserts/ })
    expect(inserts).toHaveFocus()

    await user.keyboard('{Enter}')
    const actions = screen.getByRole('navigation', { name: 'Insert actions' })
    const firstAction = within(actions).getAllByRole('option')[0]
    await waitFor(() => expect(firstAction).toHaveFocus())
    await user.keyboard('{Home}')

    const allSections = within(actions).getByRole('button', { name: 'All sections' })
    expect(allSections).toHaveFocus()
    await user.keyboard('{Enter}')

    const returnedRoot = screen.getByRole('navigation', { name: 'Configuration sections' })
    const returnedInserts = within(returnedRoot).getByRole('button', { name: /^Inserts/ })
    await waitFor(() => expect(returnedInserts).toHaveFocus())
    await user.keyboard('{ArrowDown}')
    expect(within(returnedRoot).getByRole('button', { name: /^URLs/ })).toHaveFocus()
  })

  it('keeps root navigation in place and uses keyboard search within the selected group', async () => {
    const user = userEvent.setup()
    renderWithStore()

    fireEvent.keyDown(document, { key: 'k', metaKey: true })
    const search = screen.getByRole('combobox', { name: 'Search all actions' })
    await waitFor(() => expect(search).toHaveFocus())
    const root = screen.getByRole('navigation', { name: 'Configuration sections' })
    expect(within(root).getByRole('button', { name: 'Defaults' })).toBeInTheDocument()
    expect(within(root).getByRole('button', { name: /^Inserts/ })).toBeInTheDocument()
    expect(screen.queryByRole('listbox', { name: 'Navigation destinations' })).not.toBeInTheDocument()
    expect(screen.queryByText('Navigate to')).not.toBeInTheDocument()
    expect(within(root).getAllByRole('button').filter((button) => button.classList.contains('is-keyboard-active'))).toHaveLength(0)

    await user.keyboard('{ArrowDown}')
    expect(within(root).getByRole('button', { name: 'Defaults' })).toHaveFocus()
    await user.keyboard('{ArrowDown}')
    const insertsButton = within(root).getByRole('button', { name: /^Inserts/ })
    expect(insertsButton).toHaveFocus()
    await user.keyboard('{Enter}')
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    const first = within(actionList).getByRole('option', { name: /autoPaste/ })
    await waitFor(() => expect(first).toHaveFocus())

    const scopedSearch = screen.getByRole('combobox', { name: 'Search Inserts' })
    fireEvent.keyDown(document, { key: 'k', ctrlKey: true })
    await waitFor(() => expect(scopedSearch).toHaveFocus())
    expect(screen.getByRole('navigation', { name: 'Insert actions' })).toBe(actionList)
    await user.type(scopedSearch, 'daily')
    const dailyNotes = within(actionList).getByRole('option', { name: /dailyNotes/ })
    expect(screen.queryByRole('listbox', { name: 'Matching destinations' })).not.toBeInTheDocument()
    expect(dailyNotes).not.toHaveClass('is-keyboard-active')
    await user.keyboard('{ArrowDown}')
    expect(dailyNotes).toHaveClass('is-keyboard-active')
    expect(dailyNotes).toHaveAttribute('aria-selected', 'true')
    await user.keyboard('{Enter}')
    expect(screen.getByRole('heading', { name: 'dailyNotes', level: 1 })).toBeInTheDocument()
    expect(dailyNotes).toHaveFocus()
  })

  it('reveals and focuses desktop search when Cmd+K is pressed with the sidebar hidden', async () => {
    const user = userEvent.setup()
    renderWithStore()

    expect(document.querySelector('header.topbar')?.firstElementChild).toBe(screen.getByRole('button', { name: 'Hide sidebar' }))
    await user.click(screen.getByRole('button', { name: 'Hide sidebar' }))
    expect(screen.queryByRole('navigation', { name: 'Configuration sections' })).not.toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Show sidebar' })).toBeInTheDocument()

    fireEvent.keyDown(document, { key: 'k', metaKey: true })
    const search = await screen.findByRole('combobox', { name: 'Search all actions' })
    await waitFor(() => expect(search).toHaveFocus())
    expect(screen.getByRole('navigation', { name: 'Configuration sections' })).toBeInTheDocument()

    await user.click(screen.getByRole('button', { name: 'Hide sidebar' }))
    expect(screen.queryByRole('navigation', { name: 'Configuration sections' })).not.toBeInTheDocument()
    await user.click(screen.getByRole('button', { name: 'Show sidebar' }))
    expect(screen.getByRole('navigation', { name: 'Configuration sections' })).toBeInTheDocument()
  })

  it('preserves outside focus and focuses the main heading when Cmd+Shift+S collapses the desktop sidebar', async () => {
    renderWithStore()
    await act(async () => {})
    const fallback = screen.getByRole('combobox', { name: 'Current fallback action' })
    act(() => fallback.focus())

    fireEvent.keyDown(document, { key: 'S', metaKey: true, shiftKey: true })
    const toggle = screen.getByRole('button', { name: 'Show sidebar' })
    expect(toggle).toHaveAttribute('aria-expanded', 'false')
    expect(fallback).toHaveFocus()
    expect(toggle).not.toHaveFocus()

    fireEvent.keyDown(document, { key: 'S', metaKey: true, shiftKey: true })
    expect(screen.getByRole('button', { name: 'Hide sidebar' })).toHaveAttribute('aria-expanded', 'true')
    expect(screen.getByRole('navigation', { name: 'Configuration sections' })).toBeInTheDocument()
    expect(fallback).toHaveFocus()

    const defaults = within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: 'Defaults' })
    act(() => defaults.focus())
    expect(defaults).toHaveFocus()

    fireEvent.keyDown(document, { key: 'S', metaKey: true, shiftKey: true })
    expect(screen.getByRole('button', { name: 'Show sidebar' })).toHaveAttribute('aria-expanded', 'false')
    expect(screen.getByRole('heading', { name: 'Defaults', level: 1 })).toHaveFocus()
    expect(screen.getByRole('button', { name: 'Show sidebar' })).not.toHaveFocus()
  })

  it('hides the sidebar on a narrow resize without focusing its toggle', async () => {
    const media = installMediaQuery(false)
    renderWithStore()
    await act(async () => {})
    const fallback = screen.getByRole('combobox', { name: 'Current fallback action' })
    act(() => fallback.focus())

    const onChange = media.addEventListener.mock.calls.find(([type]) => type === 'change')?.[1] as (() => void) | undefined
    act(() => {
      media.matches = true
      onChange?.()
    })

    expect(screen.getByRole('button', { name: 'Show sidebar' })).toHaveAttribute('aria-expanded', 'false')
    expect(fallback).toHaveFocus()
  })

  it('moves focus into the editor when a narrow resize hides the focused sidebar', async () => {
    const media = installMediaQuery(false)
    renderWithStore()
    await act(async () => {})
    const search = screen.getByRole('combobox', { name: 'Search all actions' })
    act(() => search.focus())

    const onChange = media.addEventListener.mock.calls.find(([type]) => type === 'change')?.[1] as (() => void) | undefined
    act(() => {
      media.matches = true
      onChange?.()
    })

    expect(screen.getByRole('heading', { name: 'Defaults', level: 1 })).toHaveFocus()
    expect(screen.getByRole('button', { name: 'Show sidebar' })).not.toHaveFocus()
  })

  it('searches typed global destinations for actions and creation entries', async () => {
    const user = userEvent.setup()
    renderWithStore()

    fireEvent.keyDown(document, { key: 'k', ctrlKey: true })
    const search = screen.getByRole('combobox', { name: 'Search all actions' })
    await waitFor(() => expect(search).toHaveFocus())
    await user.type(search, 'dailyNotes')
    const results = screen.getByRole('listbox', { name: 'Matching destinations' })
    const dailyNotes = within(results).getByRole('option', { name: /dailyNotes.*Insert/ })
    expect(dailyNotes).toBeInTheDocument()
    await user.keyboard('{Enter}')
    await waitFor(() => expect(screen.getByRole('heading', { name: 'dailyNotes', level: 1 })).toBeInTheDocument())
    expect(dailyNotes).toHaveFocus()

    fireEvent.keyDown(document, { key: 'k', ctrlKey: true })
    await waitFor(() => expect(search).toHaveFocus())
    await user.keyboard('{Escape}')
    expect(search).toHaveValue('')
    expect(search).toHaveFocus()
    await user.keyboard('{Escape}')
    const heading = screen.getByRole('heading', { name: 'dailyNotes', level: 1 })
    await waitFor(() => expect(heading).toHaveFocus())

    fireEvent.keyDown(document, { key: 'k', ctrlKey: true })
    await waitFor(() => expect(search).toHaveFocus())
    await user.clear(search)
    await user.type(search, 'new insert')
    const createResult = within(screen.getByRole('listbox', { name: 'Matching destinations' })).getByRole('option', { name: /New Insert.*Create action/ })
    await user.keyboard('{Enter}')
    expect(screen.getByRole('textbox', { name: 'Name' })).toHaveFocus()
    expect(createResult).not.toBeInTheDocument()
  })

  it('clears search before leaving it and restores focus when the mobile drawer closes', async () => {
    installMediaQuery(true)
    const user = userEvent.setup()
    renderWithStore()

    const menu = screen.getByRole('button', { name: 'Show sidebar' })
    expect(document.querySelector('header.topbar')?.firstElementChild).toBe(menu)
    expect(menu).toHaveAttribute('aria-expanded', 'false')
    fireEvent.keyDown(document, { key: 'k', ctrlKey: true })
    const search = screen.getByRole('combobox', { name: 'Search all actions' })
    const navigation = await screen.findByRole('dialog', { name: 'Configuration navigation' })
    await waitFor(() => expect(search).toHaveFocus())
    await user.type(search, 'dailyNotes')
    await user.keyboard('{Escape}')
    expect(search).toHaveValue('')
    expect(search).toHaveFocus()
    expect(navigation).toBeInTheDocument()
    await user.keyboard('{Escape}')
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Configuration navigation' })).not.toBeInTheDocument())
    expect(menu).toHaveFocus()

    fireEvent.keyDown(document, { key: 'k', ctrlKey: true })
    await waitFor(() => expect(search).toHaveFocus())
    await user.type(search, 'dailyNotes')
    await user.keyboard('{Enter}')
    const heading = await screen.findByRole('heading', { name: 'dailyNotes', level: 1 })
    await waitFor(() => expect(heading).toHaveFocus())
    expect(screen.queryByRole('dialog', { name: 'Configuration navigation' })).not.toBeInTheDocument()
  })

  it('toggles the narrow navigation drawer with Cmd+Shift+S without moving editor focus', async () => {
    installMediaQuery(true)
    renderWithStore()
    await act(async () => {})
    const fallback = screen.getByRole('combobox', { name: 'Current fallback action' })
    act(() => fallback.focus())

    fireEvent.keyDown(document, { key: 'S', metaKey: true, shiftKey: true })
    const drawer = screen.getByRole('dialog', { name: 'Configuration navigation' })
    const closeNavigation = within(drawer).getByRole('button', { name: 'Close navigation' })
    const focusAfterOpen = {
      closeNavigation: document.activeElement === closeNavigation,
      editor: document.activeElement === fallback,
    }
    expect(drawer).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Hide sidebar' })).toHaveAttribute('aria-expanded', 'true')

    fireEvent.keyDown(document, { key: 'S', metaKey: true, shiftKey: true })
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Configuration navigation' })).not.toBeInTheDocument())
    const focusAfterClose = {
      showSidebar: document.activeElement === screen.getByRole('button', { name: 'Show sidebar' }),
      editor: document.activeElement === fallback,
    }
    expect({ open: focusAfterOpen, close: focusAfterClose }).toEqual({
      open: { closeNavigation: false, editor: true },
      close: { showSidebar: false, editor: true },
    })
  })

  it('preserves editor focus when Cmd+Shift+S opens the drawer after a wide-to-narrow resize', async () => {
    const media = installMediaQuery(false)
    renderWithStore()
    await act(async () => {})
    const fallback = screen.getByRole('combobox', { name: 'Current fallback action' })
    act(() => fallback.focus())

    const onChange = media.addEventListener.mock.calls.find(([type]) => type === 'change')?.[1] as (() => void) | undefined
    act(() => {
      media.matches = true
      onChange?.()
    })
    expect(screen.getByRole('button', { name: 'Show sidebar' })).toHaveAttribute('aria-expanded', 'false')
    expect(fallback).toHaveFocus()

    fireEvent.keyDown(document, { key: 'S', metaKey: true, shiftKey: true })
    const drawer = screen.getByRole('dialog', { name: 'Configuration navigation' })
    const closeNavigation = within(drawer).getByRole('button', { name: 'Close navigation' })
    const focusAfterOpen = {
      closeNavigation: document.activeElement === closeNavigation,
      editor: document.activeElement === fallback,
    }

    fireEvent.keyDown(document, { key: 'S', metaKey: true, shiftKey: true })
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Configuration navigation' })).not.toBeInTheDocument())
    const focusAfterClose = {
      showSidebar: document.activeElement === screen.getByRole('button', { name: 'Show sidebar' }),
      editor: document.activeElement === fallback,
    }
    expect({ open: focusAfterOpen, close: focusAfterClose }).toEqual({
      open: { closeNavigation: false, editor: true },
      close: { showSidebar: false, editor: true },
    })
  })

  it('restores the editor control when shortcut closing a drawer that received focus', async () => {
    installMediaQuery(true)
    renderWithStore()
    await act(async () => {})
    const fallback = screen.getByRole('combobox', { name: 'Current fallback action' })
    act(() => fallback.focus())

    fireEvent.keyDown(document, { key: 'S', metaKey: true, shiftKey: true })
    const drawer = screen.getByRole('dialog', { name: 'Configuration navigation' })
    const closeNavigation = within(drawer).getByRole('button', { name: 'Close navigation' })
    act(() => closeNavigation.focus())
    expect(closeNavigation).toHaveFocus()

    fireEvent.keyDown(document, { key: 'S', metaKey: true, shiftKey: true })
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Configuration navigation' })).not.toBeInTheDocument())
    expect(fallback).toHaveFocus()
    expect(screen.getByRole('button', { name: 'Show sidebar' })).not.toHaveFocus()
  })

  it('opens the existing delete confirmation from a focused action row only', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const sections = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(sections).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    const quickReply = within(actionList).getByRole('option', { name: /quickReply/ })
    quickReply.focus()
    await user.keyboard('{Delete}')
    expect(await screen.findByRole('heading', { name: 'Delete “quickReply”?' })).toBeInTheDocument()
    await user.click(screen.getByRole('button', { name: 'Cancel' }))

    const search = screen.getByRole('combobox', { name: /Search.*Inserts/i })
    await user.click(search)
    await user.type(search, 'quick')
    await user.keyboard('{Backspace}')
    expect(search).toHaveValue('quic')
    expect(screen.queryByRole('heading', { name: 'Delete “quickReply”?' })).not.toBeInTheDocument()
  })

  it('keeps the open editor while browsing another action group', async () => {
    const user = userEvent.setup()
    renderWithStore()

    const sections = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(sections).getByRole('button', { name: /^Inserts/ }))
    const inserts = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(inserts).getByRole('option', { name: /dailyNotes/ }))
    expect(screen.getByRole('heading', { name: 'dailyNotes' })).toBeInTheDocument()

    await user.click(within(inserts).getByRole('button', { name: 'All sections' }))
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^URLs/ }))
    const urls = screen.getByRole('navigation', { name: 'URL actions' })
    expect(within(urls).getByRole('option', { name: /search/ })).toHaveAttribute('aria-selected', 'false')
    expect(screen.getByRole('heading', { name: 'dailyNotes' })).toBeInTheDocument()

    await user.click(within(urls).getByRole('option', { name: /search/ }))
    expect(screen.getByRole('heading', { name: 'search' })).toBeInTheDocument()
    await user.click(within(urls).getByRole('button', { name: 'All sections' }))
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: 'Defaults' }))
    expect(screen.getByRole('heading', { name: 'Defaults' })).toBeInTheDocument()
  })

  it('searches every action group and keeps root results available while jumping between actions', async () => {
    const user = userEvent.setup()
    renderWithStore()

    const search = screen.getByRole('combobox', { name: 'Search all actions' })
    await user.type(search, 'e')
    const results = screen.getByRole('listbox', { name: 'Matching destinations' })
    expect(within(results).getByRole('option', { name: /dailyNotes.*Insert/ })).toBeInTheDocument()
    expect(within(results).getByRole('option', { name: /search.*URL/ })).toBeInTheDocument()
    expect(within(results).getByRole('option', { name: /Create task.*Shortcut/ })).toBeInTheDocument()
    expect(within(results).getByRole('option', { name: /copyResult.*Shell/ })).toBeInTheDocument()
    const notify = within(results).getByRole('option', { name: /notify.*AppleScript/ })
    expect(notify).toHaveAttribute('aria-selected', 'false')
    await user.click(notify)

    expect(screen.getByRole('heading', { name: 'notify', level: 1 })).toBeInTheDocument()
    expect(search).toHaveValue('e')
    expect(screen.getByRole('listbox', { name: 'Matching destinations' })).toBeInTheDocument()

    await user.click(within(screen.getByRole('listbox', { name: 'Matching destinations' })).getByRole('option', { name: /search.*URL/ }))
    expect(screen.getByRole('heading', { name: 'search', level: 1 })).toBeInTheDocument()
    expect(search).toHaveValue('e')
    expect(screen.getByRole('listbox', { name: 'Matching destinations' })).toBeInTheDocument()

    await user.click(search)
    await user.keyboard('{Escape}')
    expect(search).toHaveValue('')
    expect(search).toHaveFocus()
    expect(screen.getByRole('navigation', { name: 'Configuration sections' })).toBeInTheDocument()
    expect(screen.queryByRole('listbox', { name: 'Navigation destinations' })).not.toBeInTheDocument()
    await user.keyboard('{Escape}')
    expect(screen.getByRole('navigation', { name: 'Configuration sections' })).toBeInTheDocument()
  })

  it('filters only the open action group while keeping its navigation and creation controls', async () => {
    const user = userEvent.setup()
    renderWithStore()
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^Inserts/ }))

    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    const search = screen.getByRole('combobox', { name: /Search.*Inserts/i })
    await user.type(search, 'search')
    expect(within(actionList).getByRole('heading', { name: 'Inserts' })).toBeInTheDocument()
    expect(within(actionList).getByRole('button', { name: 'All sections' })).toBeInTheDocument()
    expect(within(actionList).queryByRole('button', { name: 'New Insert' })).not.toBeInTheDocument()
    expect(within(actionList).queryByRole('option', { name: /search.*URL/ })).not.toBeInTheDocument()

    await user.clear(search)
    expect(within(actionList).getByRole('button', { name: 'New Insert' })).toBeInTheDocument()
    await user.type(search, 'daily')
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    expect(screen.getByRole('heading', { name: 'dailyNotes', level: 1 })).toBeInTheDocument()
    expect(search).toHaveValue('daily')
    expect(within(actionList).getByRole('option', { name: /dailyNotes/ })).toBeInTheDocument()
    expect(within(actionList).queryByRole('option', { name: /quickReply/ })).not.toBeInTheDocument()
  })

  it('clears the keyboard preselection when the pointer moves over a group result', async () => {
    const user = userEvent.setup()
    renderWithStore()
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^Inserts/ }))

    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    const search = screen.getByRole('combobox', { name: 'Search Inserts' })
    await user.type(search, 'a')
    const results = within(actionList).getByRole('listbox', { name: 'Available Inserts' })
    await user.keyboard('{ArrowDown}')
    expect(within(results).getAllByRole('option').some((option) => option.classList.contains('is-keyboard-active'))).toBe(true)

    const hovered = within(results).getAllByRole('option').at(-1) as HTMLElement
    await user.hover(hovered)
    expect(within(results).getAllByRole('option').filter((option) => option.classList.contains('is-keyboard-active'))).toHaveLength(0)
  })

  it('offers a prefilled Insert form for a no-match Insert query without creating it', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^Inserts/ }))

    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    const search = screen.getByRole('combobox', { name: /Search.*Inserts/i })
    const query = 'weeklyReview'
    await user.type(search, query)
    const createSuggestion = within(actionList).getByRole('button', { name: new RegExp(`Create Insert.*${query}`) })
    expect(createSuggestion).toBeEnabled()
    expect(store.getSnapshot().inserts[query]).toBeUndefined()

    await user.click(createSuggestion)
    expect(within(actionList).getByRole('textbox', { name: 'Name' })).toHaveValue(query)
    expect(within(actionList).getByRole('button', { name: 'Create Insert' })).toBeEnabled()
    expect(search).toHaveValue(query)
    expect(store.getSnapshot().inserts[query]).toBeUndefined()
  })

  it('does not suggest an Insert name already used by another action group', async () => {
    const user = userEvent.setup()
    renderWithStore()
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^Inserts/ }))

    await user.type(screen.getByRole('combobox', { name: 'Search Inserts' }), 'search')
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    expect(within(actionList).getByText('That name is already used in URLs.')).toBeInTheDocument()
    expect(within(actionList).queryByRole('button', { name: /Create Insert.*search/ })).not.toBeInTheDocument()
  })

  it('pins actions outside the configuration and exposes them from the root rail', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))
    await user.click(screen.getByRole('button', { name: 'More actions for quickReply' }))
    await user.click(screen.getByRole('menuitem', { name: 'Pin action' }))

    await waitFor(() => expect(store.getPinnedActions()).resolves.toEqual([{ group: 'inserts', name: 'quickReply' }]))
    await user.click(within(actionList).getByRole('button', { name: 'All sections' }))
    const root = screen.getByRole('navigation', { name: 'Configuration sections' })
    expect(within(root).getByText('Pinned')).toBeInTheDocument()
    expect(within(root).getByRole('button', { name: /quickReply.*Insert/ })).toBeInTheDocument()
    const search = screen.getByRole('combobox', { name: 'Search all actions' })
    await user.click(search)
    expect(within(root).getByRole('button', { name: /quickReply.*Insert/ })).toBeInTheDocument()
    await user.type(search, 'quickReply')
    expect(within(root).getByRole('button', { name: /quickReply.*Insert/ })).toBeInTheDocument()
    expect(within(root).getAllByText('quickReply')).toHaveLength(1)
    await user.click(within(root).getByRole('button', { name: /quickReply.*Insert/ }))
    expect(screen.getByRole('navigation', { name: 'Configuration sections' })).toBeInTheDocument()
    expect(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /quickReply.*Insert/ })).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'quickReply', level: 1 })).toBeInTheDocument()
  })

  it('reloads configuration pins on A → B → A and clears the old sidebar while B loads', async () => {
    const aPin = { group: 'inserts', name: 'quickReply' } as const
    const bPin = { group: 'inserts', name: 'dailyNotes' } as const
    const testStore = switchablePinStore({ '/tmp/config-a.json': [aPin], '/tmp/config-b.json': [bPin] })
    let resolveB: ((pins: PinnedActionRef[]) => void) | undefined
    testStore.getPinnedActions.mockImplementation((path = '/tmp/config-a.json') => path === '/tmp/config-b.json'
      ? new Promise<PinnedActionRef[]>((resolve) => { resolveB = resolve })
      : Promise.resolve(structuredClone(testStore.pins.get(path) ?? [])))
    render(<App store={testStore.store} />)
    await screen.findByRole('button', { name: /quickReply.*Insert/ })

    act(() => testStore.select('/tmp/config-b.json'))
    expect(screen.queryByRole('button', { name: /quickReply.*Insert/ })).not.toBeInTheDocument()
    expect(screen.queryByRole('button', { name: /dailyNotes.*Insert/ })).not.toBeInTheDocument()
    await waitFor(() => expect(resolveB).toBeDefined())
    await act(async () => { resolveB?.([bPin]) })
    await screen.findByRole('button', { name: /dailyNotes.*Insert/ })

    act(() => testStore.select('/tmp/config-a.json'))
    expect(screen.queryByRole('button', { name: /dailyNotes.*Insert/ })).not.toBeInTheDocument()
    await screen.findByRole('button', { name: /quickReply.*Insert/ })
    expect(testStore.getPinnedActions).toHaveBeenCalledWith('/tmp/config-a.json')
  })

  it('ignores a pin GET that completes after another configuration is selected', async () => {
    const aPin = { group: 'inserts', name: 'quickReply' } as const
    const bPin = { group: 'inserts', name: 'dailyNotes' } as const
    const testStore = switchablePinStore({ '/tmp/config-a.json': [aPin], '/tmp/config-b.json': [bPin] })
    let resolveB: ((pins: PinnedActionRef[]) => void) | undefined
    testStore.getPinnedActions.mockImplementation((path = '/tmp/config-a.json') => path === '/tmp/config-b.json'
      ? new Promise<PinnedActionRef[]>((resolve) => { resolveB = resolve })
      : Promise.resolve([aPin]))
    render(<App store={testStore.store} />)
    await screen.findByRole('button', { name: /quickReply.*Insert/ })
    act(() => testStore.select('/tmp/config-b.json'))
    await waitFor(() => expect(resolveB).toBeDefined())
    act(() => testStore.select('/tmp/config-a.json'))
    await screen.findByRole('button', { name: /quickReply.*Insert/ })
    await act(async () => { resolveB?.([bPin]) })
    expect(screen.queryByRole('button', { name: /dailyNotes.*Insert/ })).not.toBeInTheDocument()
    expect(screen.getByRole('button', { name: /quickReply.*Insert/ })).toBeInTheDocument()
  })

  it('prunes a removed action only after matching valid pins and actions load', async () => {
    const aPin = { group: 'inserts', name: 'quickReply' } as const
    const testStore = switchablePinStore({ '/tmp/config-a.json': [aPin] })
    render(<App store={testStore.store} />)
    await screen.findByRole('button', { name: /quickReply.*Insert/ })
    act(() => testStore.select('/tmp/config-b.json'))
    await waitFor(() => expect(testStore.getPinnedActions).toHaveBeenCalledWith('/tmp/config-b.json'))

    const missingAction = { ...testStore.store.getSnapshot().inserts }
    delete missingAction.quickReply
    act(() => testStore.select('/tmp/config-a.json', { inserts: missingAction, disk: { status: 'invalid' }, runtime: { status: 'fallback', message: 'Invalid configuration' } }))
    await waitFor(() => expect(testStore.getPinnedActions).toHaveBeenCalledTimes(3))
    expect(testStore.pins.get('/tmp/config-a.json')).toEqual([aPin])
    expect(testStore.setPinnedActions).not.toHaveBeenCalled()

    act(() => testStore.select('/tmp/config-a.json', { inserts: missingAction, disk: { status: 'unavailable' }, runtime: { status: 'disconnected', message: 'Unavailable' } }))
    expect(testStore.pins.get('/tmp/config-a.json')).toEqual([aPin])
    expect(testStore.setPinnedActions).not.toHaveBeenCalled()

    act(() => testStore.select('/tmp/config-a.json', { inserts: missingAction }))
    await waitFor(() => expect(testStore.setPinnedActions).toHaveBeenCalledWith([], '/tmp/config-a.json'))
    expect(testStore.pins.get('/tmp/config-a.json')).toEqual([])
  })

  it('ignores a stale pin PUT after switching paths', async () => {
    const aPin = { group: 'inserts', name: 'quickReply' } as const
    const bPin = { group: 'inserts', name: 'dailyNotes' } as const
    const testStore = switchablePinStore({ '/tmp/config-a.json': [aPin], '/tmp/config-b.json': [bPin] })
    let resolveA: ((pins: PinnedActionRef[]) => void) | undefined
    testStore.setPinnedActions.mockImplementation((next, path = '/tmp/config-a.json') => path === '/tmp/config-a.json'
      ? new Promise<PinnedActionRef[]>((resolve) => { resolveA = resolve })
      : Promise.resolve(next))
    const user = userEvent.setup()
    render(<App store={testStore.store} />)
    await screen.findByRole('button', { name: /quickReply.*Insert/ })
    await user.click(screen.getByRole('button', { name: /quickReply.*Insert/ }))
    await user.click(screen.getByRole('button', { name: 'More actions for quickReply' }))
    await user.click(screen.getByRole('menuitem', { name: 'Unpin action' }))
    await waitFor(() => expect(resolveA).toBeDefined())

    act(() => testStore.select('/tmp/config-b.json'))
    await screen.findByRole('button', { name: /dailyNotes.*Insert/ })
    await act(async () => { resolveA?.([]) })
    expect(screen.getByRole('button', { name: /dailyNotes.*Insert/ })).toBeInTheDocument()
  })

  it('keeps the overflow action label when the trigger shows only its ellipsis icon', async () => {
    const user = userEvent.setup()
    renderWithStore()
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^Inserts/ }))
    await user.click(within(screen.getByRole('navigation', { name: 'Insert actions' })).getByRole('option', { name: /quickReply/ }))

    const moreActions = screen.getByRole('button', { name: 'More actions for quickReply' })
    expect(moreActions).toHaveAccessibleName('More actions for quickReply')
    expect(moreActions).not.toHaveTextContent('More')
  })

  it('treats an empty Inserts group as a healthy starting state', async () => {
    const user = userEvent.setup()
    renderWithStore('empty')
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })

    expect(screen.getByRole('button', { name: 'Preview mode' })).toBeInTheDocument()
    expect(screen.queryByText('Configuration file is empty')).not.toBeInTheDocument()
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))

    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    expect(within(actionList).getByText('No Inserts yet')).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'Defaults' })).toBeInTheDocument()
    await user.click(within(actionList).getByRole('button', { name: 'New Insert' }))
    expect(within(actionList).getByRole('button', { name: 'Create Insert' })).toBeEnabled()
    expect(screen.queryByRole('alert')).not.toBeInTheDocument()
  })

  it('creates an Insert from its name and does not carry a success badge to another action', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('button', { name: 'New Insert' }))
    expect(within(actionList).queryByRole('textbox', { name: 'Payload' })).not.toBeInTheDocument()
    await user.type(within(actionList).getByRole('textbox', { name: 'Name' }), 'newInsert')
    await user.click(within(actionList).getByRole('button', { name: 'Create Insert' }))
    await waitFor(() => expect(store.getSnapshot().inserts.newInsert?.action).toBe('{{swResult}}'))
    expect(screen.getByRole('heading', { name: 'newInsert', level: 1 })).toBeInTheDocument()
    expect(within(actionList).getByRole('option', { name: /newInsert/ })).toHaveFocus()
    expect(document.querySelector('.action-overview-feedback')).not.toBeInTheDocument()

    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    expect(document.querySelector('.action-overview-feedback')).not.toBeInTheDocument()
  })

  it('keeps Defaults calm until a section is opened', async () => {
    const user = userEvent.setup()
    renderWithStore()

    expect(screen.getByRole('heading', { name: 'Defaults' })).toBeInTheDocument()
    const generalSummary = screen.getByText('General behavior', { selector: 'strong' }).closest('summary')
    expect(generalSummary).toHaveTextContent('Next:')
    expect(generalSummary).not.toHaveTextContent('Fallback:')
    const insertionField = screen.getByRole('combobox', { name: 'Simulate Escape' })
    expect(insertionField.closest('details')).not.toHaveAttribute('open')
    await user.click(screen.getByText('Insertion', { selector: 'strong' }))
    expect(screen.getByRole('combobox', { name: 'Simulate Escape' })).toBeInTheDocument()
    expect(screen.getByText('Insertion', { selector: 'strong' }).closest('details')).toHaveAttribute('open')
    expect(screen.getByText('General behavior', { selector: 'strong' }).closest('details')).not.toHaveAttribute('open')
    expect(screen.queryByText(/settings ·/)).not.toBeInTheDocument()
  })

  it('chunks long Defaults sections and keeps inherited timing defaults available', async () => {
    const user = userEvent.setup()
    renderWithStore()

    await user.click(screen.getByText('Insertion', { selector: 'strong' }))
    expect(screen.getByRole('heading', { name: 'Action start', level: 3 })).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'Text handling', level: 3 })).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'After insertion', level: 3 })).toBeInTheDocument()
    expect(screen.getByRole('textbox', { name: 'Return delay' })).toBeInTheDocument()
    expect(screen.getByText('Default wait before pressing Return, including one-shot CLI auto-return.')).toBeInTheDocument()
    await user.selectOptions(screen.getByRole('combobox', { name: 'Press Return after insert' }), 'on')
    expect(screen.getByRole('textbox', { name: 'Return delay' })).toBeInTheDocument()
    await user.selectOptions(screen.getByRole('combobox', { name: 'Press Return after insert' }), 'off')
    expect(screen.getByRole('textbox', { name: 'Return delay' })).toBeInTheDocument()

    await user.click(screen.getByText('Clipboard', { selector: 'strong' }))
    expect(screen.getByRole('heading', { name: 'Capture and filter', level: 3 })).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'Clipboard context', level: 3 })).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'After the action chain', level: 3 })).toBeInTheDocument()
    expect(screen.getByRole('textbox', { name: 'Clipboard restore delay' })).toBeInTheDocument()
    await user.selectOptions(screen.getByRole('combobox', { name: 'Restore clipboard' }), 'off')
    expect(screen.getByRole('textbox', { name: 'Clipboard restore delay' })).toBeInTheDocument()

    await user.click(screen.getByText('Scripts and triggers', { selector: 'strong' }))
    expect(screen.getByRole('heading', { name: 'Script execution', level: 3 })).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'Processing and triggers', level: 3 })).toBeInTheDocument()
    expect(screen.getByRole('textbox', { name: 'Script wait timeout' })).toBeInTheDocument()
    await user.selectOptions(screen.getByRole('combobox', { name: 'Run scripts asynchronously' }), 'off')
    expect(screen.getByRole('textbox', { name: 'Script wait timeout' })).toBeInTheDocument()
    await user.selectOptions(screen.getByRole('combobox', { name: 'Run scripts asynchronously' }), 'on')
    expect(screen.getByRole('textbox', { name: 'Script wait timeout' })).toBeInTheDocument()
  })

  it('saves both voice-only clipboard marker defaults independently', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated', { writeDelayMs: 0 })
    render(<App store={store} />)
    await user.click(screen.getByText('Clipboard', { selector: 'strong' }))
    await user.selectOptions(screen.getByRole('combobox', { name: 'Clipboard attachment markers' }), 'on')
    await waitFor(() => expect(store.getSnapshot().defaults.clipboardAttachmentMarkers).toBe(true))
    expect(store.getSnapshot().defaults.clipboardContextMarkers).toBe(false)
    await user.selectOptions(screen.getByRole('combobox', { name: 'Clipboard context markers' }), 'on')
    await waitFor(() => expect(store.getSnapshot().defaults.clipboardContextMarkers).toBe(true))
  })

  it('edits attachment pasting defaults and final Insert overrides independently', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated', { writeDelayMs: 0 })
    render(<App store={store} />)
    await user.click(screen.getByText('Clipboard', { selector: 'strong' }))
    const paste = screen.getByRole('combobox', { name: 'Paste clipboard attachments' })
    const delay = screen.getByRole('textbox', { name: 'Attachment paste delay' })
    expect(paste).toHaveValue('off')
    expect(delay).toHaveValue('0.3')
    await user.selectOptions(paste, 'on')
    await user.clear(delay)
    await user.type(delay, '0.5')
    await user.tab()
    await waitFor(() => {
      expect(store.getSnapshot().defaults.clipboardAttachmentsPaste).toBe(true)
      expect(store.getSnapshot().defaults.clipboardAttachmentsPasteDelay).toBe(0.5)
    })
    expect(store.getSnapshot().defaults.clipboardAttachments).toBe(false)

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actions = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actions).getByRole('option', { name: /dailyNotes/ }))
    const settings = screen.getByText('Action settings', { selector: 'strong' })
    await user.click(settings)
    const insertion = settings.closest('details') as HTMLDetailsElement
    await user.selectOptions(within(insertion).getByRole('combobox', { name: 'Add override' }), 'clipboardAttachmentsPaste')
    await user.selectOptions(within(insertion).getByRole('combobox', { name: 'Paste clipboard attachments' }), 'off')
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.clipboardAttachmentsPaste).toBe(false))
    await user.selectOptions(within(insertion).getByRole('combobox', { name: 'Add override' }), 'clipboardAttachmentsPasteDelay')
    const mode = within(insertion).getByRole('combobox', { name: 'Attachment paste delay mode' })
    expect(within(mode).getByRole('option', { name: '0.5 seconds (current Default)' })).toBeInTheDocument()
    await user.selectOptions(mode, 'custom')
    const customDelay = within(insertion).getByRole('textbox', { name: 'Attachment paste delay' })
    await user.clear(customDelay)
    await user.type(customDelay, '0')
    await user.tab()
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.clipboardAttachmentsPasteDelay).toBe(0))
    await user.click(within(insertion).getByRole('button', { name: 'Remove Attachment paste delay override' }))
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.clipboardAttachmentsPasteDelay).toBeNull())

    await user.click(within(screen.getByRole('navigation', { name: 'Insert actions' })).getByRole('button', { name: 'All sections' }))
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^URLs/ }))
    const urls = screen.getByRole('navigation', { name: 'URL actions' })
    await user.click(within(urls).getByRole('option', { name: /search/ }))
    await user.click(screen.getByText('Action settings', { selector: 'strong' }))
    const urlSettings = screen.getByText('Action settings', { selector: 'strong' }).closest('details') as HTMLDetailsElement
    const available = within(urlSettings).getByRole('combobox', { name: 'Add URL setting' })
    expect(within(available).queryByRole('option', { name: 'Paste clipboard attachments' })).not.toBeInTheDocument()
    expect(within(available).queryByRole('option', { name: 'Attachment paste delay' })).not.toBeInTheDocument()
  })

  it('switches Defaults sections with one click and lets the current section close', async () => {
    const user = userEvent.setup()
    renderWithStore()

    const general = screen.getByText('General behavior', { selector: 'strong' }).closest('details')
    const insertionTitle = screen.getByText('Insertion', { selector: 'strong' })
    const insertion = insertionTitle.closest('details')

    expect(general).not.toHaveAttribute('open')
    await user.click(insertionTitle)
    expect(general).not.toHaveAttribute('open')
    expect(insertion).toHaveAttribute('open')
    await user.click(insertionTitle)
    expect(insertion).not.toHaveAttribute('open')
  })

  it('returns to a fully collapsed Defaults overview after navigation and remounting', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    try {
      window.localStorage?.setItem('macrowhisper-editor-defaults-open-section', 'insertion')
    } catch {
      // This runtime may not provide localStorage; the editor must still start collapsed.
    }
    const first = render(<App store={store} />)
    const insertionTitle = screen.getByText('Insertion', { selector: 'strong' })
    expect(defaultFieldGroups.every((section) => !screen.getByText(section.label, { selector: 'strong' }).closest('details')?.hasAttribute('open'))).toBe(true)
    await user.click(insertionTitle)
    expect(insertionTitle.closest('details')).toHaveAttribute('open')

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const inserts = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(inserts).getByRole('option', { name: /dailyNotes/ }))
    await user.click(within(inserts).getByRole('button', { name: 'All sections' }))
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: 'Defaults' }))
    expect(defaultFieldGroups.every((section) => !screen.getByText(section.label, { selector: 'strong' }).closest('details')?.hasAttribute('open'))).toBe(true)

    await user.click(screen.getByText('Insertion', { selector: 'strong' }))
    first.unmount()
    await act(async () => {
      render(<App store={store} />)
    })
    expect(defaultFieldGroups.every((section) => !screen.getByText(section.label, { selector: 'strong' }).closest('details')?.hasAttribute('open'))).toBe(true)
  })

  it('previews the Superwhisper folder chooser without changing the draft', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    await user.click(screen.getByText('Recordings', { selector: 'strong' }))

    const watch = screen.getByRole('textbox', { name: 'Superwhisper folder' })
    const initial = store.getSnapshot().defaults.watch
    const mutate = vi.spyOn(store, 'mutate')
    const row = watch.closest('.setting-row') as HTMLElement
    await user.click(within(row).getByRole('button', { name: 'Choose Superwhisper folder' }))

    expect(screen.getByRole('dialog', { name: 'Folder picker preview' })).toBeInTheDocument()
    expect(store.getSnapshot().defaults.watch).toBe(initial)
    expect(mutate).not.toHaveBeenCalled()
    await user.keyboard('{Escape}')
    expect(screen.queryByRole('dialog', { name: 'Folder picker preview' })).not.toBeInTheDocument()

    await user.click(within(row).getByRole('button', { name: 'Choose Superwhisper folder' }))
    await user.click(screen.getByRole('button', { name: 'Continue typing' }))
    expect(screen.queryByRole('dialog', { name: 'Folder picker preview' })).not.toBeInTheDocument()
  })

  it('saves a folder returned by the live picker bridge', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated', { writeDelayMs: 0 })
    const chooseDirectory = vi.fn().mockResolvedValue('~/Documents/selected-superwhisper')
    Object.assign(store, { chooseDirectory })
    render(<App store={store} />)
    await user.click(screen.getByText('Recordings', { selector: 'strong' }))

    const watch = screen.getByRole('textbox', { name: 'Superwhisper folder' })
    const row = watch.closest('.setting-row') as HTMLElement
    await user.click(within(row).getByRole('button', { name: 'Choose Superwhisper folder' }))

    expect(chooseDirectory).toHaveBeenCalledWith('watch')
    await waitFor(() => expect(store.getSnapshot().defaults.watch).toBe('~/Documents/selected-superwhisper'))
    expect(watch).toHaveValue('~/Documents/selected-superwhisper')
    expect(screen.queryByRole('dialog', { name: 'Folder picker preview' })).not.toBeInTheDocument()
  })

  it('shows the clipboard app and bypass mode examples in their empty fields', async () => {
    const user = userEvent.setup()
    renderWithStore()
    await user.click(screen.getByText('Clipboard', { selector: 'strong' }))
    await user.click(screen.getByText('Scripts and triggers', { selector: 'strong' }))

    expect(screen.getByRole('textbox', { name: 'Ignore clipboard apps' })).toHaveAttribute('placeholder', 'Arc|Bitwarden|com.apple.passwords')
    expect(screen.getByRole('textbox', { name: 'Bypass modes' })).toHaveAttribute('placeholder', 'dictation|raw')
    expect(screen.getByText(/App names or bundle IDs to ignore/)).toBeInTheDocument()
    expect(screen.getByText(/Superwhisper modes to leave untouched/)).toBeInTheDocument()
  })

  it('reveals a recording path and chooser when Move recording is custom', async () => {
    const user = userEvent.setup()
    renderWithStore()
    await user.click(screen.getByText('Recordings', { selector: 'strong' }))

    const mode = screen.getByRole('combobox', { name: 'Move recording mode' })
    await user.selectOptions(mode, 'custom')
    const path = screen.getByRole('textbox', { name: 'Recording folder path' })
    const row = path.closest('.setting-row') as HTMLElement
    expect(within(row).getByRole('button', { name: 'Choose recording destination' })).toBeInTheDocument()
  })

  it('groups root actions by each field’s shipped built-in value', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const active = screen.getByRole('combobox', { name: 'Current fallback action' })
    const next = screen.getByRole('combobox', { name: 'Default next action' })
    await user.click(active)
    const activeChoices = screen.getByRole('listbox', { name: 'Current fallback action choices' })
    expect(within(activeChoices).getByRole('group', { name: 'Built-in value' })).toHaveTextContent('Auto-paste')
    expect(within(activeChoices).getByRole('group', { name: 'Actions' })).toHaveTextContent('Do nothing')
    await user.keyboard('{Escape}')
    await user.click(next)
    const nextChoices = screen.getByRole('listbox', { name: 'Default next action choices' })
    expect(within(nextChoices).getByRole('group', { name: 'Built-in value' })).toHaveTextContent('No next action')
    expect(within(nextChoices).getByRole('group', { name: 'Actions' })).toHaveTextContent('Auto-paste')
    await user.keyboard('{Escape}')
    const nextWrapper = next.closest('.select-control-wrapper') as HTMLElement
    expect(nextWrapper.querySelectorAll('.built-in-pill')).toHaveLength(1)
    expect(next.querySelector('.action-picker-value small')).not.toBeInTheDocument()
    expect(next).toHaveAccessibleDescription('Built-in')
  })

  it('keeps fallback picker previews concise while preserving option descriptions', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const fallback = screen.getByRole('combobox', { name: 'Current fallback action' })

    const expectPreview = (title: string, subtitle?: string) => {
      const value = fallback.querySelector('.action-picker-value') as HTMLElement
      expect(value.querySelector('strong')?.textContent).toBe(title)
      if (subtitle) expect(value.querySelector('small')?.textContent).toBe(subtitle)
      else expect(value.querySelector('small')).not.toBeInTheDocument()
    }

    expectPreview('autoPaste', 'Insert')
    await user.click(fallback)
    let choices = screen.getByRole('listbox', { name: 'Current fallback action choices' })
    expect(within(choices).getByRole('option', { name: /^autoPaste Insert · Auto-paste template$/ })).toBeInTheDocument()
    expect(within(choices).getByRole('option', { name: /^skipOutside Insert · Do nothing template$/ })).toBeInTheDocument()
    await user.click(within(choices).getByRole('option', { name: /skipOutside/ }))
    await waitFor(() => expect(store.getSnapshot().defaults.activeAction).toBe('skipOutside'))
    expectPreview('skipOutside', 'Insert')

    await user.click(fallback)
    choices = screen.getByRole('listbox', { name: 'Current fallback action choices' })
    const noFallback = within(choices).getByRole('option', { name: /^No fallback Do nothing when no trigger matches$/ })
    expect(noFallback).toBeInTheDocument()
    await user.click(noFallback)
    await waitFor(() => expect(store.getSnapshot().defaults.activeAction).toBe(''))
    expectPreview('No fallback')
  })

  it('filters action choices and selects the active result from the keyboard', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    await user.click(screen.getByRole('combobox', { name: 'Current fallback action' }))
    const searchActions = screen.getByRole('searchbox', { name: 'Search current fallback action' })
    await user.type(searchActions, 'notify')
    const choices = screen.getByRole('listbox', { name: 'Current fallback action choices' })
    expect(within(choices).getAllByRole('option')).toHaveLength(1)
    expect(within(choices).getByRole('option', { name: /notify/ })).toBeInTheDocument()
    await user.keyboard('{Enter}')
    await waitFor(() => expect(store.getSnapshot().defaults.activeAction).toBe('notify'))
    expect(screen.getByRole('combobox', { name: 'Current fallback action' })).toHaveTextContent('notify')
  })

  it('closes an action picker with Escape and returns focus to its trigger', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const fallback = screen.getByRole('combobox', { name: 'Current fallback action' })
    await user.click(fallback)
    await waitFor(() => expect(screen.getByRole('searchbox', { name: 'Search current fallback action' })).toHaveFocus())
    await user.keyboard('{Escape}')
    expect(screen.queryByRole('listbox', { name: 'Current fallback action choices' })).not.toBeInTheDocument()
    expect(fallback).toHaveFocus()
  })

  it('preserves inheritance and stop-chain sentinels in the searchable action picker', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    expect(screen.getByText('Uses Defaults · Stops')).toBeInTheDocument()
    expect(within(screen.getByRole('group', { name: 'Effective behavior' })).getByText('stops (from Defaults)', { selector: 'dd' })).toBeInTheDocument()
    await user.click(screen.getByText('Chaining', { selector: 'strong' }))

    const nextAction = screen.getByRole('combobox', { name: 'Next action' })
    await user.click(nextAction)
    let choices = screen.getByRole('listbox', { name: 'Next action choices' })
    expect(within(choices).getByRole('option', { name: /Use Defaults/ })).toBeInTheDocument()
    expect(within(choices).getByRole('option', { name: /Stop chain/ })).toBeInTheDocument()
    expect(within(choices).queryByRole('option', { name: /dailyNotes/ })).not.toBeInTheDocument()
    await user.click(within(choices).getByRole('option', { name: /Stop chain/ }))
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.nextAction).toBe(''))
    expect(screen.getByText('Stops after this action', { selector: 'strong' })).toBeInTheDocument()
    expect(within(screen.getByRole('group', { name: 'Effective behavior' })).getByText('stops after this action', { selector: 'dd' })).toBeInTheDocument()

    await user.click(nextAction)
    choices = screen.getByRole('listbox', { name: 'Next action choices' })
    await user.click(within(choices).getByRole('option', { name: /Use Defaults/ }))
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.nextAction).toBeNull())
  })

  it('marks the current Default and prevents an explicit chain loop', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated', { writeDelayMs: 0 })
    store.externalChange((snapshot) => {
      snapshot.defaults.nextAction = 'quickReply'
      snapshot.inserts.quickReply.nextAction = 'dailyNotes'
    })
    render(<App store={store} />)

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    expect(screen.getByText('Uses Defaults · quickReply when first')).toBeInTheDocument()
    expect(within(screen.getByRole('group', { name: 'Effective behavior' })).getByText('quickReply when first (from Defaults); stops when chained', { selector: 'dd' })).toBeInTheDocument()
    await user.click(screen.getByText('Chaining', { selector: 'strong' }))

    const nextAction = screen.getByRole('combobox', { name: 'Next action' })
    expect(nextAction).toHaveTextContent('Use Defaults')
    expect(nextAction).toHaveTextContent('quickReply when first')
    await user.click(nextAction)
    const choices = screen.getByRole('listbox', { name: 'Next action choices' })
    const explicitDefault = within(choices).getByRole('option', { name: /quickReply \(current Default\)/ })
    expect(explicitDefault).toBeDisabled()
    expect(explicitDefault).toHaveTextContent('Creates loop')
  })

  it('labels the fixture as an in-memory preview instead of a connected configuration', async () => {
    const user = userEvent.setup()
    renderWithStore()
    expect(screen.getByRole('note')).toHaveTextContent('Preview mode')
    expect(screen.getByRole('note')).toHaveTextContent('They do not write macrowhisper.json')
    expect(screen.queryByRole('dialog', { name: 'Editor details' })).not.toBeInTheDocument()
    expect(screen.queryByText('Revision 7')).not.toBeInTheDocument()
    expect(screen.queryByText('CONFIG VERSION')).not.toBeInTheDocument()
    expect(screen.queryByText('WATCH FOLDER')).not.toBeInTheDocument()

    await user.click(screen.getByRole('button', { name: 'Preview mode' }))
    const details = screen.getByRole('dialog', { name: 'Editor details' })
    expect(within(details).getByText('Changes stay in this browser tab and reset when the preview reloads. macrowhisper.json is not changed.')).toBeInTheDocument()
    expect(within(details).getByText('Preview storage')).toBeInTheDocument()
    expect(within(details).getByText('In-memory sample data')).toBeInTheDocument()
    expect(within(details).getByText('Reloading resets these sample values. No configuration file is read or written.')).toBeInTheDocument()
    expect(within(details).queryByRole('button', { name: 'Close editor details' })).not.toBeInTheDocument()
    expect(within(details).queryByRole('button', { name: 'Copy diagnostics' })).not.toBeInTheDocument()
    expect(within(details).queryByRole('button', { name: 'Copy path' })).not.toBeInTheDocument()
    expect(within(details).queryByRole('button', { name: 'Reveal' })).not.toBeInTheDocument()
    expect(within(details).getByRole('radiogroup', { name: 'Appearance' })).toBeInTheDocument()
    const shortcutGuide = details.textContent?.replace(/\s+/g, ' ') ?? ''
    expect(within(details).getByText(/Keyboard shortcuts/i)).toBeInTheDocument()
    expect(shortcutGuide).toMatch(/⌘\s*K[\s\S]*Search/i)
    expect(shortcutGuide).toMatch(/⌘\s*⇧\s*S[\s\S]*Toggle sidebar/i)
    expect(shortcutGuide).toMatch(/0\s*All sections/i)
    for (const [number, label] of [['1', 'Inserts'], ['2', 'URLs'], ['3', 'Shortcuts'], ['4', 'Shell'], ['5', 'AppleScript']]) {
      expect(shortcutGuide).toMatch(new RegExp(`${number}\\s*${label}`, 'i'))
    }
    expect(within(details).queryByText('Technical details')).not.toBeInTheDocument()
    await user.keyboard('{Escape}')
    expect(screen.queryByRole('dialog', { name: 'Editor details' })).not.toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Preview mode' })).toHaveFocus()
  })

  it('keeps numeric navigation shortcuts documented without visible sidebar number hints', async () => {
    const user = userEvent.setup()
    renderWithStore()

    const sections = screen.getByRole('navigation', { name: 'Configuration sections' })
    expect(sections.querySelectorAll('.nav-hint')).toHaveLength(0)
    await user.click(within(sections).getByRole('button', { name: /^Inserts/ }))
    const insertActions = screen.getByRole('navigation', { name: 'Insert actions' })
    expect(insertActions.querySelectorAll('.nav-hint')).toHaveLength(0)

    await user.click(screen.getByRole('button', { name: 'Preview mode' }))
    const details = screen.getByRole('dialog', { name: 'Editor details' })
    expect(details).toHaveTextContent(/0\s*All sections/i)
    const shortcutGuide = details.textContent?.replace(/\s+/g, ' ') ?? ''
    for (const [number, label] of [['1', 'Inserts'], ['2', 'URLs'], ['3', 'Shortcuts'], ['4', 'Shell'], ['5', 'AppleScript']]) {
      expect(shortcutGuide).toMatch(new RegExp(`${number}\\s*${label}`, 'i'))
    }
  })

  it('preserves canonical Connected and Saved labels for a live store', async () => {
    const user = userEvent.setup()
    render(<App store={liveLikeStore()} />)

    expect(screen.getByRole('button', { name: 'Connected' })).toBeInTheDocument()
    expect(screen.queryByRole('note')).not.toBeInTheDocument()
    await user.selectOptions(screen.getByRole('combobox', { name: 'Simulate Escape' }), 'off')
    await waitFor(() => expect(screen.getAllByText('Saving…').length).toBeGreaterThan(0))
    await waitFor(() => expect(screen.getAllByText('Saved').length).toBeGreaterThan(0))
  })

  it('blocks legacy editing behind an accessible v3 migration banner', async () => {
    const user = userEvent.setup()
    const live = liveLikeStore()
    const current = live.getSnapshot()
    const migrated = { ...current, schemaVersion: 3, isLegacy: false, readOnly: undefined }
    const updateConfiguration = vi.fn().mockResolvedValue(migrated)
    const legacy = {
      ...live,
      getSnapshot: () => ({
        ...current,
        isLegacy: true,
        readOnly: [{ path: [], reason: 'This legacy configuration must be migrated before it can be edited here.' }],
      }),
      updateConfiguration,
    } as EditorStore
    render(<App store={legacy} />)

    const banner = screen.getByRole('alert', { name: 'Update required before editing' })
    expect(banner).toHaveTextContent('compatibility mode')
    expect(banner).toHaveTextContent('backup')
    expect(banner).toHaveTextContent('version 3')
    expect(screen.getByRole('button', { name: 'Update required' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Update to version 3' })).toBeEnabled()
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^Inserts/ }))
    await user.click(within(screen.getByRole('navigation', { name: 'Insert actions' })).getByRole('option', { name: /dailyNotes/ }))
    expect(screen.getByRole('button', { name: 'Rename' })).toBeDisabled()

    await user.click(screen.getByRole('button', { name: 'Update to version 3' }))
    await waitFor(() => expect(updateConfiguration).toHaveBeenCalledTimes(1))
    await waitFor(() => expect(screen.queryByRole('alert', { name: 'Update required before editing' })).not.toBeInTheDocument())
    expect(screen.getByRole('button', { name: 'Connected' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Rename' })).toBeEnabled()
  })

  it('keeps legacy editing blocked and explains a failed explicit migration', async () => {
    const user = userEvent.setup()
    const live = liveLikeStore()
    const current = live.getSnapshot()
    const updateConfiguration = vi.fn().mockRejectedValue(new Error('Migration failed.'))
    const legacy = {
      ...live,
      getSnapshot: () => ({
        ...current,
        isLegacy: true,
        readOnly: [{ path: [], reason: 'This legacy configuration must be migrated before it can be edited here.' }],
      }),
      updateConfiguration,
    } as EditorStore
    render(<App store={legacy} />)

    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^Inserts/ }))
    await user.click(within(screen.getByRole('navigation', { name: 'Insert actions' })).getByRole('option', { name: /dailyNotes/ }))
    expect(screen.getByRole('button', { name: 'Rename' })).toBeDisabled()
    await user.click(screen.getByRole('button', { name: 'Update to version 3' }))
    await waitFor(() => expect(updateConfiguration).toHaveBeenCalledTimes(1))
    expect(screen.getByText('Migration failed.')).toBeInTheDocument()
    expect(screen.getByRole('alert', { name: 'Update required before editing' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Rename' })).toBeDisabled()
  })

  it('reveals status context and diagnostics only when the editor needs attention', async () => {
    const user = userEvent.setup()
    renderWithStore('invalid')

    await user.click(screen.getByRole('button', { name: 'Runtime fallback' }))
    const details = screen.getByRole('dialog', { name: 'Editor details' })
    expect(within(details).getByText('Runtime is using fallback defaults while the file is invalid.')).toBeInTheDocument()
    expect(within(details).getByRole('button', { name: 'Copy diagnostics' })).toBeInTheDocument()
    expect(within(details).queryByText('Technical details')).not.toBeInTheDocument()
  })

  it('shows the History retention unit beside its numeric field', async () => {
    const user = userEvent.setup()
    renderWithStore()
    await user.click(screen.getByText('Recordings', { selector: 'strong' }))
    const history = screen.getByRole('textbox', { name: 'History retention' })
    expect(history.closest('.input-with-unit')).toHaveTextContent('days')
    expect(history).toHaveAttribute('placeholder', 'Keep forever')
  })

  it('shows configured action state first and adds exceptions on demand', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    expect(within(actionList).queryByRole('button', { name: 'Duplicate' })).not.toBeInTheDocument()
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))

    await user.click(screen.getByText('Action settings', { selector: 'strong' }))
    const insertion = screen.getByText('Action settings', { selector: 'strong' }).closest('details')
    expect(insertion).not.toBeNull()
    expect(screen.queryByText('Insertion behavior', { selector: 'strong' })).not.toBeInTheDocument()
    expect(within(insertion!).getByText('Using Defaults')).toBeInTheDocument()
    expect(screen.queryByRole('combobox', { name: 'Simulate Escape' })).not.toBeInTheDocument()
    const emptyAddOverride = within(insertion!).getByRole('combobox', { name: 'Add override' })
    expect(emptyAddOverride.closest('.insertion-empty-state')).not.toBeNull()

    await user.selectOptions(emptyAddOverride, 'simEsc')
    const escapeControl = within(insertion!).getByRole('combobox', { name: 'Simulate Escape' })
    expect(escapeControl).toHaveValue('pending')
    expect(within(escapeControl).getByRole('option', { name: 'Choose value…' })).toBeDisabled()
    expect(within(escapeControl).getByRole('option', { name: 'Simulate Escape (current Default)' })).toBeInTheDocument()
    expect(within(escapeControl).getByRole('option', { name: 'Skip Escape' })).toBeInTheDocument()
    const cancelOverride = within(insertion!).getByRole('button', { name: 'Cancel adding Simulate Escape override' })
    expect(cancelOverride).not.toHaveAttribute('title')
    expect(cancelOverride).toHaveTextContent('')
    await user.selectOptions(escapeControl, 'off')
    const removeOverride = await within(insertion!).findByRole('button', { name: 'Remove Simulate Escape override' })
    expect(removeOverride).not.toHaveAttribute('title')
    expect(removeOverride).toHaveTextContent('')

    await user.click(removeOverride)
    await waitFor(() => expect(within(insertion!).getByText('Using Defaults')).toBeInTheDocument())
    expect(within(insertion!).queryByText(/Removing an override/)).not.toBeInTheDocument()
    const addAgain = within(insertion!).getByRole('combobox', { name: 'Add override' })
    expect(addAgain).toBeInTheDocument()

    await user.selectOptions(addAgain, 'simEsc')
    await user.selectOptions(within(insertion!).getByRole('combobox', { name: 'Simulate Escape' }), 'on')
    expect(await within(insertion!).findByRole('button', { name: 'Remove Simulate Escape override' })).toBeInTheDocument()
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.simEsc).toBe(true))
  })

  it('keeps newly added and configured overrides alphabetized by visible label', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    const actionOverrides = screen.getByText('Action settings', { selector: 'strong' })
    await user.click(actionOverrides)
    const insertion = actionOverrides.closest('details')
    expect(insertion).not.toBeNull()

    const addOverride = within(insertion!).getByRole('combobox', { name: 'Add override' })
    const menuLabels = within(addOverride).getAllByRole('option').slice(1).map((option) => option.textContent)
    expect(menuLabels).toEqual([
      'Action delay',
      'Attachment paste delay',
      'Clipboard attachment markers',
      'Clipboard attachments',
      'Clipboard context markers',
      'Clipboard restore delay',
      'Icon',
      'Move recording',
      'Paste clipboard attachments',
      'Press Return after insert',
      'Restore clipboard',
      'Simulate Escape',
      'Smart casing',
      'Smart punctuation',
      'Smart spacing',
      'Stack clipboard context',
      'Type instead of paste',
    ])

    const visibleLabels = () => Array.from(insertion!.querySelectorAll('.override-label label')).map((label) => label.textContent)
    await user.selectOptions(addOverride, 'simEsc')
    await user.selectOptions(within(insertion!).getByRole('combobox', { name: 'Add override' }), 'actionDelay')
    expect(visibleLabels()).toEqual(['Action delay', 'Simulate Escape'])
    await user.selectOptions(within(insertion!).getByRole('combobox', { name: 'Action delay mode' }), 'custom')
    await waitFor(() => expect(visibleLabels()).toEqual(['Action delay', 'Simulate Escape']))
    await user.selectOptions(within(insertion!).getByRole('combobox', { name: 'Simulate Escape' }), 'off')
    await waitFor(() => expect(visibleLabels()).toEqual(['Action delay', 'Simulate Escape']))

    await user.click(actionOverrides)
    await user.click(actionOverrides)
    await waitFor(() => expect(visibleLabels()).toEqual(['Action delay', 'Simulate Escape']))

    const actionDelay = within(insertion!).getByRole('textbox', { name: 'Action delay' })
    await user.clear(actionDelay)
    await user.type(actionDelay, '0.2')
    await user.tab()
    await waitFor(() => expect(visibleLabels()).toEqual(['Action delay', 'Simulate Escape']))
  })

  it('does not persist an override row until the user chooses a value', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated', { writeDelayMs: 0 })
    const mutate = vi.spyOn(store, 'mutate')
    const mounted = render(<App store={store} />)
    const openDailyNotesOverrides = async () => {
      const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
      await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
      const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
      await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
      const actionOverrides = screen.getByText('Action settings', { selector: 'strong' })
      await user.click(actionOverrides)
      return actionOverrides.closest('details') as HTMLDetailsElement
    }

    let insertion = await openDailyNotesOverrides()
    await user.selectOptions(within(insertion).getByRole('combobox', { name: 'Add override' }), 'clipboardAttachments')
    expect(within(insertion).getByRole('combobox', { name: 'Clipboard attachments' })).toHaveValue('pending')
    expect(store.getSnapshot().inserts.dailyNotes.clipboardAttachments).toBeNull()

    await user.click(screen.getByText('Action settings', { selector: 'strong' }))
    await user.click(screen.getByText('Action settings', { selector: 'strong' }))
    expect(within(insertion).queryByRole('combobox', { name: 'Clipboard attachments' })).not.toBeInTheDocument()
    expect(mutate).not.toHaveBeenCalled()

    await user.selectOptions(within(insertion).getByRole('combobox', { name: 'Add override' }), 'clipboardAttachments')
    expect(within(insertion).getByRole('combobox', { name: 'Clipboard attachments' })).toHaveValue('pending')

    await user.click(screen.getByText('Conditions', { selector: 'strong' }))
    await user.click(screen.getByText('Action settings', { selector: 'strong' }))
    expect(within(insertion).queryByRole('combobox', { name: 'Clipboard attachments' })).not.toBeInTheDocument()

    await user.selectOptions(within(insertion).getByRole('combobox', { name: 'Add override' }), 'clipboardAttachments')
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    await user.click(screen.getByText('Action settings', { selector: 'strong' }))
    insertion = screen.getByText('Action settings', { selector: 'strong' }).closest('details') as HTMLDetailsElement
    expect(within(insertion).queryByRole('combobox', { name: 'Clipboard attachments' })).not.toBeInTheDocument()

    await user.selectOptions(within(insertion).getByRole('combobox', { name: 'Add override' }), 'clipboardAttachments')

    mounted.unmount()
    render(<App store={store} />)
    insertion = await openDailyNotesOverrides()
    expect(within(insertion).queryByRole('combobox', { name: 'Clipboard attachments' })).not.toBeInTheDocument()
    expect(store.getSnapshot().inserts.dailyNotes.clipboardAttachments).toBeNull()
  })

  it('keeps custom icon controls together in an insertion override row', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))

    await user.click(screen.getByText('Action settings', { selector: 'strong' }))
    const insertion = screen.getByText('Action settings', { selector: 'strong' }).closest('details')
    expect(insertion).not.toBeNull()
    await user.selectOptions(within(insertion!).getByRole('combobox', { name: 'Add override' }), 'icon')
    const iconMode = within(insertion!).getByRole('combobox', { name: 'Icon mode' })
    expect(iconMode).toHaveValue('pending')
    expect(within(iconMode).getByRole('option', { name: 'Choose value…' })).toBeDisabled()
    expect(within(iconMode).getByRole('option', { name: 'No icon (current Default)' })).toBeInTheDocument()
    await user.selectOptions(iconMode, 'custom')

    const customIcon = within(insertion!).getByRole('textbox', { name: 'Custom icon' })
    expect(customIcon.closest('.nullable-control-icon')).not.toBeNull()
    expect(within(insertion!).getByRole('button', { name: 'Cancel adding Icon override' })).toBeInTheDocument()
  })

  it('pins and prefills custom inherited icon and recording values', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated', { writeDelayMs: 0 })
    store.externalChange((snapshot) => {
      snapshot.defaults.icon = '★'
      snapshot.defaults.moveTo = '~/Documents/processed-recordings'
    })
    render(<App store={store} />)

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    await user.click(screen.getByText('Action settings', { selector: 'strong' }))
    const insertion = screen.getByText('Action settings', { selector: 'strong' }).closest('details')
    expect(insertion).not.toBeNull()

    await user.selectOptions(within(insertion!).getByRole('combobox', { name: 'Add override' }), 'icon')
    const iconMode = within(insertion!).getByRole('combobox', { name: 'Icon mode' })
    expect(within(iconMode).getByRole('option', { name: 'Custom (current Default)' })).toBeInTheDocument()
    await user.selectOptions(iconMode, 'custom')
    expect(within(insertion!).getByRole('textbox', { name: 'Custom icon' })).toHaveValue('★')
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.icon).toBe('★'))

    await user.selectOptions(within(insertion!).getByRole('combobox', { name: 'Add override' }), 'moveTo')
    const moveMode = within(insertion!).getByRole('combobox', { name: 'Move recording mode' })
    expect(within(moveMode).getByRole('option', { name: 'Custom (current Default)' })).toBeInTheDocument()
    await user.selectOptions(moveMode, 'custom')
    expect(within(insertion!).getByRole('textbox', { name: 'Recording folder path' })).toHaveValue('~/Documents/processed-recordings')
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.moveTo).toBe('~/Documents/processed-recordings'))
  })

  it('offers the inherited numeric value as an explicit override and a Custom starting point', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    await user.click(screen.getByText('Action settings', { selector: 'strong' }))
    const insertion = screen.getByText('Action settings', { selector: 'strong' }).closest('details')
    expect(insertion).not.toBeNull()

    await user.selectOptions(within(insertion!).getByRole('combobox', { name: 'Add override' }), 'actionDelay')
    let delayMode = within(insertion!).getByRole('combobox', { name: 'Action delay mode' })
    expect(within(delayMode).getByRole('option', { name: '0 seconds (current Default)' })).toBeInTheDocument()
    await user.selectOptions(delayMode, within(delayMode).getByRole('option', { name: '0 seconds (current Default)' }))
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.actionDelay).toBe(0))
    expect(delayMode).toHaveValue('custom')
    expect(within(insertion!).getByRole('textbox', { name: 'Action delay' })).toHaveValue('0')

    act(() => {
      store.externalChange((snapshot) => { snapshot.defaults.actionDelay = 0.25 })
    })
    await waitFor(() => expect(within(delayMode).getByRole('option', { name: '0.25 seconds (current Default)' })).toBeInTheDocument())
    expect(delayMode).toHaveValue('custom')
    expect(within(insertion!).getByRole('textbox', { name: 'Action delay' })).toHaveValue('0')
    expect(store.getSnapshot().inserts.dailyNotes.actionDelay).toBe(0)

    await user.click(within(insertion!).getByRole('button', { name: 'Remove Action delay override' }))
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.actionDelay).toBeNull())
    await user.selectOptions(within(insertion!).getByRole('combobox', { name: 'Add override' }), 'actionDelay')
    delayMode = within(insertion!).getByRole('combobox', { name: 'Action delay mode' })
    await user.selectOptions(delayMode, 'custom')
    expect(delayMode).toHaveValue('custom')
    expect(within(insertion!).getByRole('textbox', { name: 'Action delay' })).toHaveValue('0.25')
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.actionDelay).toBe(0.25))
  })

  it('keeps invalid numeric overrides contained beside their editor with useful guidance', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    await user.click(screen.getByText('Action settings', { selector: 'strong' }))
    const insertion = screen.getByText('Action settings', { selector: 'strong' }).closest('details')
    expect(insertion).not.toBeNull()

    await user.selectOptions(within(insertion!).getByRole('combobox', { name: 'Add override' }), 'restoreClipboardDelay')
    await user.selectOptions(within(insertion!).getByRole('combobox', { name: 'Clipboard restore delay mode' }), 'custom')
    const input = within(insertion!).getByRole('textbox', { name: 'Clipboard restore delay' })
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.restoreClipboardDelay).toBe(0.3))
    await user.clear(input)
    await user.type(input, '2d')
    fireEvent.blur(input)

    const guidance = await within(insertion!).findByText('Enter a valid number.')
    const row = input.closest('.override-field') as HTMLElement
    expect(guidance.closest('.override-setting')).not.toBeNull()
    expect(within(row.querySelector('.override-status') as HTMLElement).getByText('Preview not updated')).toBeInTheDocument()
    expect(row.querySelector('.override-copy')?.contains(row.querySelector('.override-status'))).toBe(false)
    expect(within(row).queryByRole('button', { name: 'Retry' })).not.toBeInTheDocument()
    expect(screen.queryByText('A set edit needs a JSON value.')).not.toBeInTheDocument()
    expect(store.getSnapshot().inserts.dailyNotes.restoreClipboardDelay).toBe(0.3)
  })

  it('keeps an empty Conditions section visual and commits only after a context is chosen', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))

    const conditionsHeading = screen.getByText('Conditions', { selector: 'strong' })
    await user.click(conditionsHeading)
    const conditions = conditionsHeading.closest('details') as HTMLDetailsElement
    expect(within(conditions).queryByText('No conditional behavior is configured.')).not.toBeInTheDocument()
    expect(within(conditions).queryByText('Generated expression')).not.toBeInTheDocument()
    expect(within(conditions).queryByRole('textbox', { name: 'Advanced input condition' })).not.toBeInTheDocument()
    expect(within(conditions).getByText('Same behavior everywhere')).toBeInTheDocument()

    let addCondition = within(conditions).getByRole('combobox', { name: 'Add condition' })
    expect(within(addCondition).getAllByRole('option').map((option) => option.textContent)).toEqual(['Add condition…', 'Payload'])
    await user.selectOptions(addCondition, 'action')
    const payloadCondition = within(conditions).getByRole('combobox', { name: 'Condition for Payload' })
    expect(payloadCondition).toHaveValue('')
    expect(within(conditions).getByText('Choose where this payload should run.')).toBeInTheDocument()
    expect(within(payloadCondition).getByRole('option', { name: 'Choose where…' })).toBeInTheDocument()
    expect(store.getSnapshot().inserts.dailyNotes.inputCondition).toBeNull()
    expect(within(conditions).getByRole('button', { name: 'Cancel adding Payload condition' })).toBeInTheDocument()

    await user.click(within(conditions).getByRole('button', { name: 'Cancel adding Payload condition' }))
    expect(within(conditions).queryByRole('combobox', { name: 'Condition for Payload' })).not.toBeInTheDocument()
    addCondition = within(conditions).getByRole('combobox', { name: 'Add condition' })
    await user.selectOptions(addCondition, 'action')
    await user.selectOptions(within(conditions).getByRole('combobox', { name: 'Condition for Payload' }), 'inside')
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.inputCondition).toBe('action'))
    expect(within(conditions).getByText('Runs only in text fields; other settings still apply.')).toBeInTheDocument()
    expect(within(screen.getByRole('group', { name: 'Effective behavior' })).getByText('Payload only in text fields', { selector: 'dd' })).toBeInTheDocument()

    await user.selectOptions(within(conditions).getByRole('combobox', { name: 'Condition for Payload' }), 'outside')
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.inputCondition).toBe('!action'))
    expect(within(conditions).getByText('Runs only outside text fields; other settings still apply.')).toBeInTheDocument()
    expect(within(screen.getByRole('group', { name: 'Effective behavior' })).getByText('Payload only outside text fields', { selector: 'dd' })).toBeInTheDocument()

    await user.click(within(conditions).getByRole('button', { name: 'Remove Payload condition' }))
    await waitFor(() => expect(store.getSnapshot().inserts.dailyNotes.inputCondition).toBe(''))
    expect(within(conditions).queryByRole('combobox', { name: 'Condition for Payload' })).not.toBeInTheDocument()
    expect(within(screen.getByRole('group', { name: 'Effective behavior' })).getByText('none', { selector: 'dd' })).toBeInTheDocument()
  })

  it('offers conditions only for Payload and explicitly configured eligible settings', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))
    const conditionsHeading = screen.getByText('Conditions', { selector: 'strong' })
    await user.click(conditionsHeading)
    const conditions = conditionsHeading.closest('details') as HTMLDetailsElement

    expect(within(conditions).getByText('Payload')).toBeInTheDocument()
    expect(within(conditions).getByText('Press Return after insert')).toBeInTheDocument()
    expect(within(conditions).getByText('Runs only in text fields; other settings still apply.')).toBeInTheDocument()
    expect(within(conditions).getByText('Applies in text fields. Uses Defaults outside.')).toBeInTheDocument()
    const addCondition = within(conditions).getByRole('combobox', { name: 'Add condition' })
    expect(within(addCondition).getAllByRole('option').slice(1).map((option) => option.textContent)).toEqual([
      'Action delay',
      'Clipboard restore delay',
      'Move recording',
      'Next action',
      'Restore clipboard',
      'Simulate Escape',
    ])
    expect(within(addCondition).queryByRole('option', { name: 'Stack clipboard context' })).not.toBeInTheDocument()
    expect(within(addCondition).queryByRole('option', { name: 'Type instead of paste' })).not.toBeInTheDocument()
  })

  it('shows a quiet exhausted state when every eligible condition is configured', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated', { writeDelayMs: 0 })
    store.externalChange((snapshot) => {
      snapshot.inserts.quickReply.inputCondition = 'action|actionDelay|moveTo|nextAction|restoreClipboard|restoreClipboardDelay|simEsc|simReturn'
    })
    render(<App store={store} />)
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))
    const conditionsHeading = screen.getByText('Conditions', { selector: 'strong' })
    await user.click(conditionsHeading)
    const conditions = conditionsHeading.closest('details') as HTMLDetailsElement

    const exhausted = within(conditions).getByText('All available conditions added')
    expect(exhausted.tagName).toBe('SPAN')
    expect(within(conditions).queryByRole('button', { name: 'All available conditions added' })).not.toBeInTheDocument()
    expect(within(conditions).queryByRole('combobox', { name: 'Add condition' })).not.toBeInTheDocument()
    expect(within(conditions).getByRole('combobox', { name: 'Condition for Payload' })).toHaveValue('inside')
  })

  it('preserves inert saved conditions and routes users to configure their target', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated', { writeDelayMs: 0 })
    store.externalChange((snapshot) => { snapshot.inserts.dailyNotes.inputCondition = 'simReturn' })
    render(<App store={store} />)
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    const conditionsHeading = screen.getByText('Conditions', { selector: 'strong' })
    await user.click(conditionsHeading)
    const conditions = conditionsHeading.closest('details') as HTMLDetailsElement

    expect(within(conditions).getByText('No effect until Press Return after insert has an action override.')).toBeInTheDocument()
    expect(within(conditions).getByRole('combobox', { name: 'Condition for Press Return after insert' })).toBeDisabled()
    await user.click(within(conditions).getByRole('button', { name: 'Add override' }))

    const actionOverridesHeading = screen.getByText('Action settings', { selector: 'strong' })
    const actionOverrides = actionOverridesHeading.closest('details') as HTMLDetailsElement
    expect(actionOverrides).toHaveAttribute('open')
    expect(within(actionOverrides).getByRole('combobox', { name: 'Press Return after insert' })).toHaveValue('pending')
    expect(store.getSnapshot().inserts.dailyNotes.inputCondition).toBe('simReturn')
  })

  it('keeps unusual manual expressions exact until deliberate visual recovery', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated', { writeDelayMs: 0 })
    const unusual = 'simReturn|!simReturn|action'
    store.externalChange((snapshot) => { snapshot.inserts.quickReply.inputCondition = unusual })
    render(<App store={store} />)
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))
    const conditionsHeading = screen.getByText('Conditions', { selector: 'strong' })
    await user.click(conditionsHeading)
    const conditions = conditionsHeading.closest('details') as HTMLDetailsElement

    expect(within(conditions).getByRole('group', { name: 'These conditions need review' })).toHaveTextContent(unusual)
    expect(store.getSnapshot().inserts.quickReply.inputCondition).toBe(unusual)
    expect(within(conditions).queryByRole('combobox', { name: 'Add condition' })).not.toBeInTheDocument()
    expect(within(conditions).queryByRole('textbox', { name: 'Advanced input condition' })).not.toBeInTheDocument()

    await user.click(within(conditions).getByRole('button', { name: 'Replace with visual conditions' }))
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.inputCondition).toBe('action|!simReturn'))
    expect(within(conditions).getByRole('combobox', { name: 'Condition for Payload' })).toHaveValue('inside')
    expect(within(conditions).getByRole('combobox', { name: 'Condition for Press Return after insert' })).toHaveValue('outside')
  })

  it('retains Custom text conditions behind built-in payload behavior', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /Do nothing/ }))
    const conditionsHeading = screen.getByText('Conditions', { selector: 'strong' })
    await user.click(conditionsHeading)
    const conditions = conditionsHeading.closest('details') as HTMLDetailsElement

    expect(within(conditions).getByText('Managed by Do nothing')).toBeInTheDocument()
    expect(within(conditions).getByText('Your Custom text conditions are retained and return when you switch modes.')).toBeInTheDocument()
    expect(within(conditions).queryByRole('combobox', { name: 'Add condition' })).not.toBeInTheDocument()
    expect(within(conditions).queryByRole('combobox', { name: 'Condition for Press Return after insert' })).not.toBeInTheDocument()
    expect(store.getSnapshot().inserts.skipOutside.inputCondition).toBe('simReturn')
  })

  it('locks only template-owned or payload-inapplicable overrides', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /skipOutside/ }))
    await user.click(screen.getByText('Action settings', { selector: 'strong' }))

    expect(screen.getByRole('combobox', { name: 'Simulate Escape' })).toBeDisabled()
    expect(screen.getByRole('combobox', { name: 'Restore clipboard' })).toBeDisabled()
    expect(screen.getByRole('combobox', { name: 'Smart casing' })).toBeDisabled()
    expect(screen.getByRole('combobox', { name: 'Press Return after insert' })).toBeEnabled()
    expect(screen.getAllByText(/Do nothing has no payload for this setting to affect/)).toHaveLength(5)

    await user.click(within(actionList).getByRole('option', { name: /autoPaste/ }))
    await user.click(screen.getByText('Action settings', { selector: 'strong' }))
    const addOverride = screen.getByRole('combobox', { name: 'Add override' })
    expect(within(addOverride).queryByRole('option', { name: 'Simulate Escape' })).not.toBeInTheDocument()
    expect(within(addOverride).queryByRole('option', { name: 'Restore clipboard' })).not.toBeInTheDocument()
    expect(within(addOverride).getByRole('option', { name: 'Press Return after insert' })).toBeInTheDocument()
  })

  it('keeps Auto-paste as a template while allowing its action to be deleted', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /autoPaste/ }))

    await user.click(screen.getByRole('button', { name: 'More actions for autoPaste' }))
    await user.click(screen.getByRole('menuitem', { name: 'Delete' }))
    const dialog = screen.getByRole('dialog', { name: /Delete/ })
    expect(within(dialog).getByText('Defaults › Fallback action')).toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Clear links and delete' }))
    await waitFor(() => expect(store.getSnapshot().inserts.autoPaste).toBeUndefined())
    expect(store.getSnapshot().defaults.activeAction).toBe('')
    expect(within(screen.getByRole('combobox', { name: 'Payload mode' })).getByRole('option', { name: 'Do nothing' })).toBeInTheDocument()
    expect(screen.queryByText('Prototype mode')).not.toBeInTheDocument()
  })

  it('keeps a .none action name primary and presents Do nothing as template detail', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))

    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    const skipOutside = within(actionList).getByRole('option', { name: /Do nothing/ })
    expect(skipOutside.querySelector('strong')).toHaveTextContent('skipOutside')
    expect(skipOutside.querySelector('small')).toHaveTextContent('Do nothing · Template')
    await user.click(skipOutside)

    expect(screen.getByRole('heading', { name: 'skipOutside', level: 1 })).toBeInTheDocument()
    await user.click(screen.getByRole('button', { name: 'Rename' }))
    expect(screen.getByRole('textbox', { name: 'Action name' })).toHaveValue('skipOutside')
    expect(store.getSnapshot().inserts.skipOutside.action).toBe('.none')
    expect(screen.queryByText('.none')).not.toBeInTheDocument()
  })

  it('keeps full Insert details discoverable from a sidebar row', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))

    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    const quickReply = within(actionList).getByRole('option', { name: /quickReply/ })
    const detail = quickReply.querySelector('small')
    const fullDescription = store.getSnapshot().inserts.quickReply.action.replace(/\s+/g, ' ')
    expect(detail).not.toBeNull()
    expect(detail?.textContent).toBe(fullDescription)
    expect(detail).toHaveAttribute('title', fullDescription)

    await user.hover(quickReply)
    expect(detail).toHaveAttribute('title', fullDescription)
    await user.unhover(quickReply)
    quickReply.focus()
    expect(quickReply).toHaveFocus()
    expect(detail?.textContent).toBe(fullDescription)
  })

  it('renames an Insert inline and keeps the canonical action identity in sync', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    await user.click(screen.getByRole('button', { name: 'Rename' }))
    const name = screen.getByRole('textbox', { name: 'Action name' })
    await user.clear(name)
    await user.type(name, 'conciseReply')
    await user.click(screen.getByRole('button', { name: 'Save name' }))

    await waitFor(() => expect(screen.getByRole('heading', { name: 'conciseReply', level: 1 })).toBeInTheDocument())
    expect(store.getSnapshot().inserts.conciseReply).toBeDefined()
    expect(store.getSnapshot().inserts.quickReply).toBeUndefined()
    expect(within(actionList).getByRole('option', { name: /conciseReply/ })).toHaveAttribute('aria-selected', 'true')
  })

  it('waits for an in-flight field save before Save name renames an Insert', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const originalMutate = store.mutate.bind(store)
    let releaseFieldSave!: () => void
    const fieldSaveGate = new Promise<void>((resolve) => { releaseFieldSave = resolve })
    const mutateSpy = vi.spyOn(store, 'mutate').mockImplementation(async (request) => {
      if (request.edits.some((edit) => edit.path[0] === 'inserts' && edit.path[1] === 'quickReply' && edit.path[2] === 'action')) {
        await fieldSaveGate
      }
      return originalMutate(request)
    })
    const originalRename = store.renameInsert.bind(store)
    const renameSpy = vi.spyOn(store, 'renameInsert').mockImplementation((source, target) => {
      expect(store.getSnapshot().inserts[source].action).toBe('Updated before rename.')
      return originalRename(source, target)
    })

    try {
      const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
      await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
      await user.click(within(screen.getByRole('navigation', { name: 'Insert actions' })).getByRole('option', { name: /quickReply/ }))

      const payload = screen.getByRole('textbox', { name: 'Insert payload' })
      await user.clear(payload)
      await user.type(payload, 'Updated before rename.')
      await user.click(screen.getByRole('button', { name: 'Rename' }))
      await waitFor(() => expect(mutateSpy).toHaveBeenCalledTimes(1))

      const name = screen.getByRole('textbox', { name: 'Action name' })
      await user.clear(name)
      await user.type(name, 'orderedReply')
      await user.click(screen.getByRole('button', { name: 'Save name' }))

      expect(renameSpy).not.toHaveBeenCalled()
      expect(store.getSnapshot().inserts.quickReply).toBeDefined()
      expect(store.getSnapshot().inserts.orderedReply).toBeUndefined()

      await act(async () => { releaseFieldSave() })
      await waitFor(() => expect(renameSpy).toHaveBeenCalledTimes(1))
      await waitFor(() => expect(store.getSnapshot().inserts.orderedReply?.action).toBe('Updated before rename.'))
    } finally {
      releaseFieldSave()
    }
  })

  it('keeps a failed field draft recoverable and blocks Save name until it is saved', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const renameSpy = vi.spyOn(store, 'renameInsert')
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    await user.click(within(screen.getByRole('navigation', { name: 'Insert actions' })).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' })
    await user.clear(payload)
    await user.type(payload, 'Recover this failed draft.')
    store.setFailWrites(true, 'The payload write failed.')
    await user.click(screen.getByRole('button', { name: 'Rename' }))
    await screen.findByText('The payload write failed.')

    const name = screen.getByRole('textbox', { name: 'Action name' })
    await user.clear(name)
    await user.type(name, 'recoveredReply')
    await user.click(screen.getByRole('button', { name: 'Save name' }))

    expect(renameSpy).not.toHaveBeenCalled()
    expect(payload).toHaveValue('Recover this failed draft.')
    expect(screen.getByRole('button', { name: 'Retry' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Revert' })).toBeInTheDocument()
    expect(screen.getByText('Save or resolve the pending field changes before renaming this Insert.')).toBeInTheDocument()
    expect(store.getSnapshot().inserts.quickReply).toBeDefined()

    store.setFailWrites(false)
    await user.click(screen.getByRole('button', { name: 'Retry' }))
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.action).toBe('Recover this failed draft.'))
    await user.click(screen.getByRole('button', { name: 'Save name' }))

    await waitFor(() => expect(screen.getByRole('heading', { name: 'recoveredReply', level: 1 })).toBeInTheDocument())
    expect(store.getSnapshot().inserts.recoveredReply.action).toBe('Recover this failed draft.')
    expect(store.getSnapshot().inserts.quickReply).toBeUndefined()
  })

  it('keeps an in-flight draft visibly unsaved when an editor listener disconnects', async () => {
    const user = userEvent.setup()
    const fixture = new FixtureStore('populated', { writeDelayMs: 40 })
    render(<App store={liveLikeStore(fixture)} />)
    const path = screen.getByRole('textbox', { name: 'Superwhisper folder' })
    await user.clear(path)
    await user.type(path, '~/Documents/recover-after-port-change')
    fireEvent.blur(path)

    act(() => fixture.setScenario('disconnected'))

    await waitFor(() => expect(screen.getByText('Working offline')).toBeInTheDocument())
    await waitFor(() => expect(screen.getByText('Not saved')).toBeInTheDocument())
    expect(screen.getByText(/Keep this tab open until you copy or reapply any unsaved drafts/)).toBeInTheDocument()
    expect(path).toHaveValue('~/Documents/recover-after-port-change')
    expect(screen.getByRole('button', { name: 'Retry' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Revert' })).toBeInTheDocument()
  })

  it('shows one actionable error for an expired editor opening link', async () => {
    window.sessionStorage.clear()
    window.history.replaceState(null, '', '/editor/#bootstrap=expired-link')
    const fetchMock = vi.fn(async () => ({
      ok: false,
      status: 401,
      statusText: 'Unauthorized',
      json: async () => ({ error: { code: 'bootstrapExpired', message: 'The editor bootstrap token is invalid or expired' } }),
    }) as Response)
    const store = new ApiStore({ fetch: fetchMock, pollIntervalMs: 0 })

    try {
      render(<App store={store} />)
      const alert = await screen.findByRole('alert')
      expect(within(alert).getByText('Editor not connected')).toBeInTheDocument()
      expect(within(alert).getByText('This editor link has expired or was already used.')).toBeInTheDocument()
      expect(within(alert).getByText('macrowhisper --editor')).toBeInTheDocument()
      expect(within(alert).getByText('macrowhisper --editor url')).toBeInTheDocument()
      expect(within(alert).getByText('-e')).toBeInTheDocument()
      expect(within(alert).getByText('-eu')).toBeInTheDocument()
      expect(screen.queryByText('Working offline')).not.toBeInTheDocument()
      expect(screen.queryByText(/Unsaved changes are in this tab/)).not.toBeInTheDocument()
      expect(document.querySelectorAll('.main-panel > .inline-banner')).toHaveLength(1)
    } finally {
      store.dispose()
      window.history.replaceState(null, '', '/editor/')
    }
  })

  it('waits for a navigation-triggered rename draft save and preserves conflict recovery', async () => {
    const user = userEvent.setup()
    const store = renderWithStore('conflict')
    const originalPayload = store.getSnapshot().inserts.quickReply.action
    const originalMutate = store.mutate.bind(store)
    let releaseFieldSave!: () => void
    const fieldSaveGate = new Promise<void>((resolve) => { releaseFieldSave = resolve })
    const mutateSpy = vi.spyOn(store, 'mutate').mockImplementation(async (request) => {
      if (request.edits.some((edit) => edit.path[0] === 'inserts' && edit.path[1] === 'quickReply' && edit.path[2] === 'action')) {
        await fieldSaveGate
      }
      return originalMutate(request)
    })
    const renameSpy = vi.spyOn(store, 'renameInsert')

    try {
      const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
      await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
      const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
      await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

      const payload = screen.getByRole('textbox', { name: 'Insert payload' })
      await user.clear(payload)
      await user.type(payload, 'Reapply before leaving.')
      await user.click(screen.getByRole('button', { name: 'Rename' }))
      await waitFor(() => expect(mutateSpy).toHaveBeenCalledTimes(1))

      const name = screen.getByRole('textbox', { name: 'Action name' })
      await user.clear(name)
      await user.type(name, 'renamedAfterReview')
      await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))

      expect(renameSpy).not.toHaveBeenCalled()
      expect(screen.queryByRole('dialog', { name: 'Leave unsaved changes?' })).not.toBeInTheDocument()

      await act(async () => { releaseFieldSave() })
      await screen.findByRole('dialog', { name: 'Leave unsaved changes?' })
      expect(renameSpy).not.toHaveBeenCalled()
      expect(store.getSnapshot().inserts.quickReply.action).toBe(`${originalPayload} [remote edit]`)
      expect(payload).toHaveValue('Reapply before leaving.')
      expect(screen.getByRole('textbox', { name: 'Action name' })).toHaveValue('renamedAfterReview')

      await user.click(screen.getByRole('button', { name: 'Keep editing' }))
      await user.click(screen.getByRole('button', { name: 'Review current value' }))
      await user.click(screen.getByRole('button', { name: 'Reapply draft' }))
      await waitFor(() => expect(store.getSnapshot().inserts.quickReply.action).toBe('Reapply before leaving.'))
      await user.click(screen.getByRole('button', { name: 'Save name' }))

      await waitFor(() => expect(screen.getByRole('heading', { name: 'renamedAfterReview', level: 1 })).toBeInTheDocument())
      expect(store.getSnapshot().inserts.renamedAfterReview.action).toBe('Reapply before leaving.')
      expect(store.getSnapshot().inserts.quickReply).toBeUndefined()
      expect(renameSpy).toHaveBeenCalledTimes(1)
    } finally {
      releaseFieldSave()
    }
  })

  it('keeps appearance choices keyboard-operable and presents one payload mode control', async () => {
    const user = userEvent.setup()
    renderWithStore()

    await user.click(screen.getByRole('button', { name: 'Preview mode' }))
    const appearance = screen.getByRole('radiogroup', { name: 'Appearance' })
    const light = within(appearance).getByRole('radio', { name: 'Light' })
    const dark = within(appearance).getByRole('radio', { name: 'Dark' })
    expect(light).toHaveAttribute('aria-checked', 'false')
    await user.click(light)
    expect(light).toHaveAttribute('aria-checked', 'true')
    light.focus()
    await user.keyboard('{ArrowRight}')
    expect(dark).toHaveAttribute('aria-checked', 'true')

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /autoPaste/ }))
    const payloadMode = screen.getByRole('combobox', { name: 'Payload mode' })
    expect(payloadMode).toHaveValue('autoPaste')
    await user.selectOptions(payloadMode, 'text')
    await waitFor(() => expect(payloadMode).toHaveValue('text'))
    expect(screen.getByRole('textbox', { name: 'Insert payload' })).toHaveValue('')
    await user.selectOptions(payloadMode, 'none')
    await waitFor(() => expect(payloadMode).toHaveValue('none'))
  })

  it('retains and restores exact custom text when returning to Insert custom text', async () => {
    const user = userEvent.setup()
    const store = renderWithStore('populated', 35)
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const exactText = 'First line\n\n{{swResult::ensureSentence}}'
    const payload = screen.getByRole('textbox', { name: 'Insert payload' })
    fireEvent.change(payload, { target: { value: exactText, selectionStart: exactText.length } })
    await user.selectOptions(screen.getByRole('combobox', { name: 'Payload mode' }), 'none')
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.action).toBe('.none'))
    expect(screen.queryByText('Custom text retained')).not.toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Restore custom text' })).not.toBeInTheDocument()

    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))
    await user.selectOptions(screen.getByRole('combobox', { name: 'Payload mode' }), 'text')
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.action).toBe('First line\\n\\n{{swResult::ensureSentence}}'))
    expect(screen.getByRole('textbox', { name: 'Insert payload' })).toHaveValue(exactText)
  })

  it('retains whitespace-only custom text exactly when changing payload modes', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const whitespace = ' \n  '
    fireEvent.change(screen.getByRole('textbox', { name: 'Insert payload' }), { target: { value: whitespace, selectionStart: whitespace.length } })
    await user.selectOptions(screen.getByRole('combobox', { name: 'Payload mode' }), 'autoPaste')
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.action).toBe('.autoPaste'))
    expect(screen.queryByText('Custom text retained')).not.toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Restore custom text' })).not.toBeInTheDocument()
    await user.selectOptions(screen.getByRole('combobox', { name: 'Payload mode' }), 'text')
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.action).toBe(' \\n  '))
    expect(screen.getByRole('textbox', { name: 'Insert payload' })).toHaveValue(whitespace)
  })

  it('summarizes triggers, payload, conditions, insertion, and chaining without simulation', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const readFacts = (summary: HTMLElement) => Array.from(summary.querySelectorAll<HTMLElement>('dt')).map((term) => ({
      label: term.textContent ?? '',
      value: term.nextElementSibling?.textContent ?? '',
    }))
    const summary = screen.getByRole('group', { name: 'Effective behavior' })
    expect(readFacts(summary)).toEqual([
      { label: 'Triggers', value: '2 voice phrases, 3 front apps and 1 browser URL (all types must match)' },
      { label: 'Payload', value: 'custom text' },
      { label: 'Action settings', value: '15 overrides' },
      { label: 'Conditions', value: '2 rules' },
      { label: 'Chain', value: 'stops after this action' },
    ])

    await user.click(within(actionList).getByRole('option', { name: /Do nothing/ }))
    const builtInSummary = readFacts(screen.getByRole('group', { name: 'Effective behavior' }))
    expect(builtInSummary.map(({ label }) => label)).toEqual(['Triggers', 'Payload', 'Action settings', 'Conditions', 'Chain'])
    expect(builtInSummary).toContainEqual({ label: 'Triggers', value: '2 voice phrases' })
    expect(builtInSummary).toContainEqual({ label: 'Payload', value: 'none' })
    expect(builtInSummary).toContainEqual({ label: 'Action settings', value: 'built-in behavior' })
    expect(builtInSummary).toContainEqual({ label: 'Conditions', value: 'built-in input behavior' })
    expect(screen.queryByRole('link', { name: 'Syntax guide' })).not.toBeInTheDocument()

    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    expect(screen.getByText('Insertion settings: Defaults', { selector: '.source-pill' })).toBeInTheDocument()
    const inheritedSummary = readFacts(screen.getByRole('group', { name: 'Effective behavior' }))
    expect(inheritedSummary).toContainEqual({ label: 'Action settings', value: 'Defaults' })
    expect(inheritedSummary).toContainEqual({ label: 'Conditions', value: 'none' })
    expect(inheritedSummary).toContainEqual({ label: 'Chain', value: 'stops (from Defaults)' })
    expect(screen.getByRole('link', { name: 'Syntax guide' })).toBeInTheDocument()
  })

  it('edits voice phrase placement without exposing runtime marker syntax', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))

    const firstPlacement = screen.getByRole('combobox', { name: 'Placement for voice phrase 1' })
    const secondPlacement = screen.getByRole('combobox', { name: 'Placement for voice phrase 2' })
    expect(firstPlacement).toHaveValue('beginning')
    expect(secondPlacement).toHaveValue('end')
    expect(screen.getByRole('textbox', { name: 'voice phrase 1' })).toHaveValue('reply')
    expect(screen.getByRole('textbox', { name: 'voice phrase 2' })).toHaveValue('respond')

    expect(screen.queryByRole('combobox', { name: 'Voice trigger mode' })).not.toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Add phrase' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Add regular expression' })).toBeInTheDocument()
    expect(screen.queryByText(/stay unchanged until/i)).not.toBeInTheDocument()
    expect(store.getSnapshot().inserts.quickReply.triggerVoice).toBe('reply|*respond')

    await user.selectOptions(screen.getByRole('combobox', { name: 'Placement for voice phrase 1' }), 'end')
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.triggerVoice).toBe('*reply|*respond'))

    const voiceField = screen.getByText('Voice phrases', { selector: 'strong' }).closest('.trigger-field') as HTMLElement
    const firstActions = within(voiceField).getByRole('button', { name: 'Actions for voice phrase 1' })
    expect(firstActions).toHaveAttribute('aria-haspopup', 'menu')
    await user.click(firstActions)
    expect(firstActions).toHaveAttribute('aria-expanded', 'true')
    await user.keyboard('{Escape}')
    expect(firstActions).toHaveFocus()

    await user.click(within(voiceField).getByRole('button', { name: 'Actions for voice phrase 2' }))
    const secondMenu = within(voiceField).getByRole('menu', { name: 'Actions for voice phrase 2' })
    await user.click(within(secondMenu).getByRole('menuitem', { name: 'Make exception' }))
    expect(screen.getByRole('textbox', { name: 'voice phrase 2' }).closest('.trigger-value-control')).toHaveTextContent('Except')

    await user.click(screen.getByRole('button', { name: 'Add regular expression' }))
    const regex = screen.getByRole('textbox', { name: 'voice regular expression 3' })
    await user.click(regex)
    await user.tab()
    expect(screen.getByRole('textbox', { name: 'voice regular expression 3' })).toHaveValue('')
    expect(store.getSnapshot().inserts.quickReply.triggerVoice).toBe('*reply|!*respond')
    await user.type(regex, '^draft$')
    await user.tab()
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.triggerVoice).toBe('*reply|!*respond|==^draft$=='))
    expect(regex.closest('.trigger-value-control')).toHaveTextContent('Regex')
    expect(screen.getByText('Regex matches as written and stays in the dictation.')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: /convert/i })).not.toBeInTheDocument()
    await user.click(screen.getByRole('button', { name: 'Actions for voice regular expression 3' }))
    const regexMenu = screen.getByRole('menu', { name: 'Actions for voice regular expression 3' })
    expect(within(regexMenu).queryByRole('menuitem', { name: 'Make exception' })).not.toBeInTheDocument()
    expect(within(regexMenu).getByRole('menuitem', { name: 'Remove voice regular expression' })).toBeInTheDocument()
    await user.keyboard('{Escape}')

    await user.click(screen.getByRole('button', { name: 'Add phrase' }))
    const unfinishedPhrase = screen.getByRole('textbox', { name: 'voice phrase 4' })
    await user.click(unfinishedPhrase)
    await user.tab()
    expect(screen.getByRole('textbox', { name: 'voice phrase 4' })).toHaveValue('')
    await user.selectOptions(screen.getByRole('combobox', { name: 'Placement for voice phrase 1' }), 'beginning')
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.triggerVoice).toBe('reply|!*respond|==^draft$=='))
    expect(screen.getByRole('textbox', { name: 'voice phrase 4' })).toHaveValue('')
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))
    expect(screen.queryByRole('textbox', { name: 'voice phrase 4' })).not.toBeInTheDocument()
    expect(screen.getByRole('textbox', { name: 'voice regular expression 3' })).toHaveValue('^draft$')
    await user.click(within(navigation).getByRole('button', { name: 'Defaults' }))
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.triggerVoice).toBe('reply|!*respond|==^draft$=='))
  })

  it('keeps an empty trigger editor quiet and does not persist an unfinished row', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const mutate = vi.spyOn(store, 'mutate')
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /autoPaste/ }))
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))

    const triggers = screen.getByText('Triggers', { selector: 'strong' }).closest('details') as HTMLDetailsElement
    expect(within(triggers).getByText('No triggers configured')).toBeInTheDocument()
    expect(within(triggers).getByRole('combobox', { name: 'Add trigger' })).toBeInTheDocument()
    expect(screen.queryByText(/Matching priority/i)).not.toBeInTheDocument()

    await user.selectOptions(screen.getByRole('combobox', { name: 'Add trigger' }), 'triggerVoice')
    expect(screen.getByRole('textbox', { name: 'voice phrase 1' })).toHaveValue('')
    await user.click(screen.getByRole('button', { name: 'Add regular expression' }))
    const unfinishedRegex = screen.getByRole('textbox', { name: 'voice regular expression 2' })
    await user.click(unfinishedRegex)
    await user.tab()
    expect(screen.getByRole('textbox', { name: 'voice regular expression 2' })).toBeInTheDocument()
    await user.selectOptions(screen.getByRole('combobox', { name: 'Placement for voice phrase 1' }), 'end')
    expect(mutate).not.toHaveBeenCalled()
    expect(store.getSnapshot().inserts.autoPaste.triggerVoice).toBeNull()

    await user.click(screen.getByText('Triggers', { selector: 'strong' }))
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))
    expect(screen.queryByRole('textbox', { name: 'voice phrase 1' })).not.toBeInTheDocument()
    expect(screen.queryByRole('textbox', { name: 'voice regular expression 2' })).not.toBeInTheDocument()
    expect(mutate).not.toHaveBeenCalled()

    await user.selectOptions(screen.getByRole('combobox', { name: 'Add trigger' }), 'triggerVoice')
    await user.click(screen.getByRole('button', { name: 'Actions for voice phrase 1' }))
    await user.click(screen.getByRole('menuitem', { name: 'Remove voice phrase' }))
    expect(screen.queryByRole('textbox', { name: 'voice phrase 1' })).not.toBeInTheDocument()
    expect(mutate).not.toHaveBeenCalled()

    await user.selectOptions(screen.getByRole('combobox', { name: 'Add trigger' }), 'triggerVoice')
    await user.click(screen.getByRole('button', { name: 'Remove Voice phrases trigger' }))
    expect(screen.queryByRole('textbox', { name: 'voice phrase 1' })).not.toBeInTheDocument()
    expect(mutate).not.toHaveBeenCalled()

    await user.selectOptions(screen.getByRole('combobox', { name: 'Add trigger' }), 'triggerVoice')
    await user.click(screen.getByText('Conditions', { selector: 'strong' }))
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))
    expect(screen.queryByRole('textbox', { name: 'voice phrase 1' })).not.toBeInTheDocument()
    expect(mutate).not.toHaveBeenCalled()
  })

  it('keeps blank non-voice trigger rows through focus changes and clears them on action navigation', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))

    await user.click(screen.getByRole('button', { name: 'Add app' }))
    const unfinishedApp = screen.getByRole('textbox', { name: 'front app 4' })
    await user.click(unfinishedApp)
    await user.tab()
    expect(screen.getByRole('textbox', { name: 'front app 4' })).toHaveValue('')
    expect(store.getSnapshot().inserts.quickReply.triggerApps).toBe('Mail|Messages|com.apple.mail')

    await user.click(within(actionList).getByRole('option', { name: /autoPaste/ }))
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))
    expect(screen.queryByRole('textbox', { name: 'front app 4' })).not.toBeInTheDocument()
    expect(screen.getByRole('textbox', { name: 'front app 3' })).toHaveValue('com.apple.mail')
  })

  it('keeps unfinished trigger rows in place when a later row is saved', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /autoPaste/ }))
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))

    await user.selectOptions(screen.getByRole('combobox', { name: 'Add trigger' }), 'triggerVoice')
    const unfinishedPhrase = screen.getByRole('textbox', { name: 'voice phrase 1' })
    await user.click(screen.getByRole('button', { name: 'Add regular expression' }))
    const completedRegex = screen.getByRole('textbox', { name: 'voice regular expression 2' })
    await user.type(completedRegex, '^capture$')
    await user.tab()

    await waitFor(() => expect(store.getSnapshot().inserts.autoPaste.triggerVoice).toBe('==^capture$=='))
    expect(screen.getByRole('textbox', { name: 'voice phrase 1' })).toBe(unfinishedPhrase)
    expect(screen.getByRole('textbox', { name: 'voice phrase 1' })).toHaveValue('')
    expect(screen.getByRole('textbox', { name: 'voice regular expression 2' })).toHaveValue('^capture$')

    await user.click(screen.getByText('Triggers', { selector: 'strong' }))
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))
    expect(screen.queryByRole('textbox', { name: 'voice phrase 1' })).not.toBeInTheDocument()
    expect(screen.getByRole('textbox', { name: 'voice regular expression 1' })).toHaveValue('^capture$')
  })

  it('always exposes a repair choice for invalid trigger logic', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    store.externalChange((snapshot) => { snapshot.inserts.quickReply.triggerLogic = 'xor' })
    render(<App store={store} />)
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    await user.click(within(screen.getByRole('navigation', { name: 'Insert actions' })).getByRole('option', { name: /quickReply/ }))
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))

    const logic = screen.getByRole('combobox', { name: 'Trigger logic' })
    const logicControl = logic.closest('.trigger-logic-control') as HTMLElement
    expect(logicControl).toContainElement(logic)
    expect(logic).toHaveAttribute('aria-invalid', 'true')
    expect(screen.getByText(/Choose Any type can match or All types must match/).closest('[role="alert"]')).toBeInTheDocument()
    await user.selectOptions(logic, 'or')
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.triggerLogic).toBe('or'))
    await waitFor(() => {
      const currentLogic = screen.getByRole('combobox', { name: 'Trigger logic' })
      expect(within(currentLogic.closest('.trigger-logic-control') as HTMLElement).getByText('Updated in preview')).toBeInTheDocument()
    })
    expect(screen.queryByText(/repair the saved Trigger logic/i)).not.toBeInTheDocument()
  })

  it('keeps trigger logic errors beneath the choice instead of adding a layout column', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    await user.click(within(screen.getByRole('navigation', { name: 'Insert actions' })).getByRole('option', { name: /quickReply/ }))
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))

    const logic = screen.getByRole('combobox', { name: 'Trigger logic' })
    const logicControl = logic.closest('.trigger-logic-control') as HTMLElement
    store.setFailWrites(true, 'The trigger logic could not be saved.')
    await user.selectOptions(logic, 'or')

    await waitFor(() => expect(within(logicControl).getByText('The trigger logic could not be saved.')).toBeInTheDocument())
    expect(within(logicControl).getByText('Preview not updated')).toBeInTheDocument()
    expect(within(logicControl).getByRole('button', { name: 'Retry' })).toBeInTheDocument()
    expect(logicControl).toContainElement(logic)
  })

  it('keeps a failed trigger choice recoverable and retries the same edit', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    await user.click(within(screen.getByRole('navigation', { name: 'Insert actions' })).getByRole('option', { name: /quickReply/ }))
    await user.click(screen.getByText('Triggers', { selector: 'strong' }))
    const voiceField = screen.getByText('Voice phrases', { selector: 'strong' }).closest('.trigger-field') as HTMLElement

    store.setFailWrites(true, 'The trigger could not be saved.')
    await user.selectOptions(within(voiceField).getByRole('combobox', { name: 'Placement for voice phrase 1' }), 'end')
    await waitFor(() => expect(within(voiceField).getByText('The trigger could not be saved.')).toBeInTheDocument())
    expect(store.getSnapshot().inserts.quickReply.triggerVoice).toBe('reply|*respond')

    store.setFailWrites(false)
    await user.click(within(voiceField).getByRole('button', { name: 'Retry' }))
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.triggerVoice).toBe('*reply|*respond'))
    expect(within(voiceField).queryByText('The trigger could not be saved.')).not.toBeInTheDocument()

    store.setFailWrites(true, 'The trigger could not be removed.')
    await user.click(within(voiceField).getByRole('button', { name: 'Remove Voice phrases trigger' }))
    await waitFor(() => expect(within(voiceField).getByText('The trigger could not be removed.')).toBeInTheDocument())
    expect(screen.getByText('Voice phrases', { selector: 'strong' })).toBeInTheDocument()
    expect(store.getSnapshot().inserts.quickReply.triggerVoice).toBe('*reply|*respond')

    store.setFailWrites(false)
    await user.click(within(voiceField).getByRole('button', { name: 'Retry' }))
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.triggerVoice).toBe(''))
    expect(screen.queryByText('Voice phrases', { selector: 'strong' })).not.toBeInTheDocument()
  })

  it('keeps placeholder insertion organized and opens customization deliberately', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    await user.click(screen.getByRole('button', { name: /Insert placeholder/ }))
    const menu = screen.getByRole('menu', { name: 'Insert placeholder' })
    expect(menu).toHaveTextContent('Choose a value to insert.')
    expect(within(menu).getByRole('menuitem', { name: /Raw dictation/ })).toBeInTheDocument()
    expect(within(menu).getByRole('menuitem', { name: /^Language-model result/ })).toBeInTheDocument()
    expect(within(menu).getByRole('menuitem', { name: /Front app URL/ })).toBeInTheDocument()
    expect(within(menu).getByRole('menuitem', { name: /Recording folder path/ })).toBeInTheDocument()
    expect(within(menu).getByRole('menuitem', { name: /Action result/ })).toBeInTheDocument()
    expect(within(menu).queryByRole('menuitem', { name: /Uppercase/ })).not.toBeInTheDocument()
    expect(within(menu).queryByRole('menuitem', { name: /regex replacement/i })).not.toBeInTheDocument()
    expect(within(menu).getByRole('menuitem', { name: 'Result' })).toHaveAccessibleDescription('Language-model result when available, otherwise raw dictation.')
    expect(within(menu).getByRole('menuitem', { name: /Short date/ })).toBeInTheDocument()
    expect(within(menu).getByRole('menuitem', { name: /Long date/ })).toBeInTheDocument()
    expect(within(menu).getByRole('menuitem', { name: /ISO date/ })).toBeInTheDocument()
    expect(within(menu).getByRole('menuitem', { name: /Date and time/ })).toBeInTheDocument()
    expect(menu).not.toHaveTextContent('{{')
    expect(within(menu).queryByRole('combobox')).not.toBeInTheDocument()
    await user.keyboard('{Escape}')

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    const placeholderStart = payload.value.indexOf('{{swResult}}')
    payload.focus()
    payload.setSelectionRange(placeholderStart + 2, placeholderStart + 2)
    fireEvent.select(payload)
    expect(screen.queryByRole('region', { name: 'Edit placeholder' })).not.toBeInTheDocument()
    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    const occurrence = within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Result/i })
    await user.click(occurrence)
    expect(screen.getByRole('region', { name: 'Edit placeholder' })).toBeInTheDocument()
    const source = screen.getByRole('combobox', { name: 'Placeholder source' })
    expect(within(source).getAllByRole('option')).toHaveLength(16)
    for (const label of ['Result', 'Raw dictation', 'Language-model result', 'Selected text', 'Clipboard context', 'Front app', 'Front app URL', 'App context', 'App vocabulary', 'Action result', 'Recording folder name', 'Recording folder path', 'Short date', 'Long date', 'ISO date', 'Date and time']) {
      expect(within(source).getByRole('option', { name: label })).toBeInTheDocument()
    }
    expect(screen.getByRole('combobox', { name: 'Placeholder transform' })).toBeInTheDocument()
    expect(screen.getByRole('option', { name: 'Title case · French' })).toBeInTheDocument()
    expect(screen.queryByText('Raw syntax', { selector: 'summary' })).not.toBeInTheDocument()
    const syntaxGuide = screen.getByRole('link', { name: 'Syntax guide' })
    expect(syntaxGuide).toHaveAttribute('href', 'https://github.com/ognistik/macrowhisper/blob/main/docs/placeholders-and-context.md')
    expect(syntaxGuide.closest('.payload-toolbar')).toBeInTheDocument()
    await user.click(occurrence)
    expect(screen.queryByRole('region', { name: 'Edit placeholder' })).not.toBeInTheDocument()
    expect(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).toBeInTheDocument()
    expect(occurrence).toHaveAttribute('aria-selected', 'false')
  })

  it('uses the direct Insert menu date choices in the occurrence source selector', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Result/i }))

    await user.selectOptions(screen.getByRole('combobox', { name: 'Placeholder source' }), 'date:yyyy-MM-dd')
    expect(payload.value).toContain('{{date:yyyy-MM-dd}}')
    expect(screen.getByRole('combobox', { name: 'Placeholder source' })).toHaveValue('date:yyyy-MM-dd')
    expect(screen.queryByRole('combobox', { name: 'Placeholder date format' })).not.toBeInTheDocument()

    await user.selectOptions(screen.getByRole('combobox', { name: 'Placeholder source' }), 'frontApp')
    expect(payload.value).toContain('{{frontApp}}')
    expect(payload.value).not.toContain('yyyy-MM-dd')
  })

  it('keeps placeholder review and Insert settings to one open panel', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const review = screen.getByRole('button', { name: /1 placeholder found/ })
    const detailsFor = (label: string) => screen.getByText(label, { selector: 'strong' }).closest('details') as HTMLDetailsElement

    await user.click(review)
    expect(review).toHaveAttribute('aria-expanded', 'true')

    for (const label of ['Action settings', 'Conditions', 'Triggers', 'Chaining']) {
      await user.click(screen.getByText(label, { selector: 'strong' }))
      expect(detailsFor(label)).toHaveAttribute('open')
      expect(review).toHaveAttribute('aria-expanded', 'false')
      for (const other of ['Action settings', 'Conditions', 'Triggers', 'Chaining'].filter((item) => item !== label)) {
        expect(detailsFor(other)).not.toHaveAttribute('open')
      }
    }

    await user.click(review)
    expect(review).toHaveAttribute('aria-expanded', 'true')
    expect(detailsFor('Chaining')).not.toHaveAttribute('open')
    await user.click(review)
    expect(review).toHaveAttribute('aria-expanded', 'false')
  })

  it('supports keyboard-only placeholder discovery and insertion', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' })
    const insertPlaceholder = screen.getByRole('button', { name: /Insert placeholder/ })
    insertPlaceholder.focus()
    await user.keyboard('{Enter}')
    const menu = screen.getByRole('menu', { name: 'Insert placeholder' })
    const result = within(menu).getByRole('menuitem', { name: 'Result' })
    const raw = within(menu).getByRole('menuitem', { name: 'Raw dictation' })
    const items = within(menu).getAllByRole('menuitem')

    expect(menu).toHaveFocus()
    expect(result).not.toHaveClass('is-keyboard-active')
    expect(result).toHaveAttribute('tabindex', '-1')
    expect(raw).toHaveAttribute('tabindex', '-1')
    expect(items.filter((item) => item.tabIndex === 0)).toHaveLength(0)
    expect(items.filter((item) => item.classList.contains('is-keyboard-active'))).toHaveLength(0)
    expect(result).toHaveAccessibleDescription('Language-model result when available, otherwise raw dictation.')
    await user.keyboard('{ArrowDown}')
    expect(result).toHaveFocus()
    expect(result).toHaveClass('is-keyboard-active')
    expect(result).toHaveAttribute('tabindex', '0')
    expect(items.filter((item) => item.tabIndex === 0)).toEqual([result])
    expect(items.filter((item) => item.classList.contains('is-keyboard-active'))).toEqual([result])
    await user.keyboard('{ArrowDown}')
    expect(raw).toHaveFocus()
    expect(raw).toHaveClass('is-keyboard-active')
    expect(raw).toHaveAttribute('tabindex', '0')
    expect(result).not.toHaveClass('is-keyboard-active')
    expect(result).toHaveAttribute('tabindex', '-1')
    expect(items.filter((item) => item.tabIndex === 0)).toEqual([raw])
    expect(items.filter((item) => item.classList.contains('is-keyboard-active'))).toEqual([raw])
    expect(raw).toHaveAccessibleDescription('The unprocessed Superwhisper result.')
    await user.keyboard('{Enter}')

    expect((payload as HTMLTextAreaElement).value).toContain('{{result}}')
    expect(payload).toHaveFocus()
    expect(screen.queryByRole('menu', { name: 'Insert placeholder' })).not.toBeInTheDocument()
  })

  it('keeps pointer hover independent from intentional keyboard selection', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    await user.click(screen.getByRole('button', { name: /Insert placeholder/ }))
    const menu = screen.getByRole('menu', { name: 'Insert placeholder' })
    const result = within(menu).getByRole('menuitem', { name: 'Result' })
    const raw = within(menu).getByRole('menuitem', { name: 'Raw dictation' })
    const languageModel = within(menu).getByRole('menuitem', { name: 'Language-model result' })
    const activeItems = () => within(menu).getAllByRole('menuitem').filter((item) => item.classList.contains('is-keyboard-active'))

    expect(menu).toHaveFocus()
    expect(menu).not.toHaveClass('is-keyboard-navigating')
    expect(activeItems()).toHaveLength(0)
    fireEvent.pointerMove(raw, { pointerType: 'mouse' })
    expect(raw).not.toHaveFocus()
    expect(menu).not.toHaveClass('is-keyboard-navigating')
    expect(activeItems()).toHaveLength(0)
    fireEvent.pointerMove(languageModel, { pointerType: 'mouse' })
    expect(languageModel).not.toHaveFocus()
    expect(activeItems()).toHaveLength(0)
    expect(result).toHaveAttribute('tabindex', '-1')

    await user.keyboard('{ArrowUp}')
    const lastItem = within(menu).getAllByRole('menuitem').at(-1) as HTMLButtonElement
    expect(lastItem).toHaveFocus()
    expect(menu).toHaveClass('is-keyboard-navigating')
    expect(activeItems()).toEqual([lastItem])

    fireEvent.pointerMove(raw, { pointerType: 'mouse' })
    expect(menu).not.toHaveClass('is-keyboard-navigating')
    expect(activeItems()).toHaveLength(0)
    expect(raw).not.toHaveFocus()
  })

  it('collapses placeholder review after inserting from the palette', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const review = screen.getByRole('button', { name: /1 placeholder found/ })
    await user.click(review)
    expect(review).toHaveAttribute('aria-expanded', 'true')

    await user.click(screen.getByRole('button', { name: /Insert placeholder/ }))
    await user.click(within(screen.getByRole('menu', { name: 'Insert placeholder' })).getByRole('menuitem', { name: 'Result' }))

    expect(screen.getByRole('button', { name: /2 placeholders found/ })).toHaveAttribute('aria-expanded', 'false')
    expect(screen.queryByRole('listbox', { name: 'Placeholder occurrences' })).not.toBeInTheDocument()
  })

  it('encodes literal double pipes in regex replacement stages for parser round-trips', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Result/i }))
    await user.click(screen.getByRole('button', { name: /Add replacement/ }))
    await user.type(screen.getByRole('textbox', { name: 'Find pattern 1' }), '||')
    await user.type(screen.getByRole('textbox', { name: 'Replacement text 1' }), '||')

    const expression = '{{swResult||\\|\\|||\\|\\|}}'
    expect(payload.value).toContain(expression)
  })

  it('uses the daemon regex result for replacement errors instead of JavaScript parsing', async () => {
    const user = userEvent.setup()
    const validateRegex = vi.fn(async (pattern: string) => ({ valid: pattern !== '(' }))
    render(<App store={{ ...liveLikeStore(), validateRegex }} />)
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    fireEvent.change(screen.getByRole('textbox', { name: 'Insert payload' }), { target: { value: '{{swResult||(?s)^(.*)$||$1}}' } })
    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Result/i }))
    const findPattern = screen.getByRole('textbox', { name: 'Find pattern 1' })
    await waitFor(() => expect(validateRegex).toHaveBeenCalledWith('(?s)^(.*)$'))
    expect(findPattern).not.toHaveAttribute('aria-invalid')
    expect(screen.queryByText(/could not be checked here/i)).not.toBeInTheDocument()

    fireEvent.change(findPattern, { target: { value: '(' } })
    await waitFor(() => expect(findPattern).toHaveAttribute('aria-invalid', 'true'))
    expect(screen.getByText(/Macrowhisper cannot parse this pattern/i)).toHaveClass('regex-validation')
  })

  it('serializes actual Returns in regex replacement helpers as Macrowhisper newline tokens', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Result/i }))
    await user.click(screen.getByRole('button', { name: /Add replacement/ }))
    fireEvent.change(screen.getByRole('textbox', { name: 'Find pattern 1' }), { target: { value: 'middle' } })
    fireEvent.change(screen.getByRole('textbox', { name: 'Replacement text 1' }), { target: { value: 'line 1\nline 2' } })

    expect(screen.getByText(/Use.*for a capture group/)).toHaveTextContent('Use ${1} for a capture group, or ${1::titleCase} to transform it.')
    expect(screen.queryByText(/Press Return for a new line/)).not.toBeInTheDocument()
    const expression = '{{swResult||middle||line 1\\nline 2}}'
    expect(payload.value).toContain(expression)
  })

  it('keeps the caret in place when typed slash-n becomes an Insert replacement Return', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    await user.click(within(screen.getByRole('navigation', { name: 'Insert actions' })).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Result/i }))
    await user.click(screen.getByRole('button', { name: /Add replacement/ }))
    fireEvent.change(screen.getByRole('textbox', { name: 'Find pattern 1' }), { target: { value: 'middle' } })
    const replacement = screen.getByRole('textbox', { name: 'Replacement text 1' }) as HTMLTextAreaElement
    fireEvent.change(replacement, { target: { value: 'beforeafter' } })
    replacement.focus()
    replacement.setSelectionRange(6, 6)
    fireEvent.select(replacement)
    expect(replacement.selectionStart).toBe(6)
    await user.keyboard('\\')
    await user.keyboard('n')

    await waitFor(() => expect(replacement).toHaveValue('before\nafter'))
    expect(replacement.selectionStart).toBe(7)
    expect(payload.value).toContain('{{swResult||middle||before\\nafter}}')
    fireEvent.blur(replacement)
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.action).toBe('Reply with a concise answer:\\n\\n{{swResult||middle||before\\nafter}}'))
  })

  it('shows canonical newline tokens as Returns and preserves literal backslash+n spellings', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    const legacySingleSlash = '{{swResult||middle||\\n}}'
    fireEvent.change(payload, { target: { value: legacySingleSlash } })
    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Result/i }))

    const replacement = screen.getByRole('textbox', { name: 'Replacement text 1' })
    expect(replacement).toHaveValue('\n')
    fireEvent.change(screen.getByRole('textbox', { name: 'Find pattern 1' }), { target: { value: 'center' } })
    expect(payload).toHaveValue('{{swResult||center||\\n}}')

    await user.clear(replacement)
    await user.type(replacement, 'before\\nafter')
    expect(replacement).toHaveValue('before\nafter')
    expect(payload).toHaveValue('{{swResult||center||before\\nafter}}')

    const legacyDoubleSlash = '{{swResult||middle||\\\\n}}'
    fireEvent.change(payload, { target: { value: legacyDoubleSlash } })
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Result/i }))
    const doubleSlashReplacement = screen.getByRole('textbox', { name: 'Replacement text 1' })
    expect(doubleSlashReplacement).toHaveValue('\\\\n')
    expect(payload).toHaveValue(legacyDoubleSlash)

    fireEvent.change(doubleSlashReplacement, { target: { value: 'before\\\\nafter' } })
    expect(doubleSlashReplacement).toHaveValue('before\\\\nafter')
    expect(payload).toHaveValue('{{swResult||middle||before\\\\nafter}}')

    // An unrelated edit must not reinterpret the visible escaped literal.
    await user.type(doubleSlashReplacement, ' tail')
    expect(doubleSlashReplacement).toHaveValue('before\\\\nafter tail')
    expect(payload).toHaveValue('{{swResult||middle||before\\\\nafter tail}}')

    // A literal slash immediately before a Return is displayed as a doubled
    // slash and needs the odd v3 run (`\\\\\\n`) on the wire.
    const slashAndReturn = 'before' + '\\\\' + '\n' + 'after'
    fireEvent.change(doubleSlashReplacement, { target: { value: slashAndReturn } })
    expect(doubleSlashReplacement).toHaveValue(slashAndReturn)
    expect(payload).toHaveValue('{{swResult||middle||before\\\\\\n' + 'after}}')
  })

  it('renders ordinary Insert text as multiline while keeping complete placeholders inline', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    const canonical = 'Capture this:\\n\\n{{swResult||middle||New\\nLine}}\\nLiteral \\\\n'
    act(() => {
      store.simulateExternalChange({ path: ['inserts', 'quickReply', 'action'], operation: 'set', value: canonical })
    })

    await waitFor(() => expect(payload).toHaveValue('Capture this:\n\n{{swResult||middle||New\\nLine}}\nLiteral \\\\n'))
    expect(screen.getByRole('button', { name: /1 placeholder found/ })).toBeInTheDocument()
  })

  it('normalizes a Return inside a complete placeholder only when the payload commits', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    const editingValue = 'Before\n{{swResult||middle||New\nLine}}\nAfter'
    fireEvent.change(payload, { target: { value: editingValue } })

    // Do not replace text under the caret while the user is still composing.
    expect(payload).toHaveValue(editingValue)
    fireEvent.blur(payload)

    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.action).toBe('Before\\n{{swResult||middle||New\\nLine}}\\nAfter'))
    expect(payload).toHaveValue('Before\n{{swResult||middle||New\\nLine}}\nAfter')
  })

  it('keeps an incomplete hand-written placeholder visually multiline after save', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    const incomplete = 'Before\n{{swResult||middle||New\nLine'
    fireEvent.change(payload, { target: { value: incomplete } })
    fireEvent.blur(payload)

    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.action).toBe('Before\\n{{swResult||middle||New\\nLine'))
    expect(payload).toHaveValue(incomplete)
  })

  it('edits XML placeholders while preserving prefixes, repeated occurrences, and malformed syntax', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    const malformedTag = '{{xml:bad-tag::uppercase}}'
    const malformedReplacement = '{{xml:answer||odd}}'
    const malformedPrefix = '{{json:raw:xml:answer}}'
    fireEvent.change(payload, { target: { value: `A {{swResult}} B {{json:swResult}} C {{raw:custom.path::titleCase}} D {{xml:answer}} E {{json:xml:answer}} F {{raw:xml:OtherTag||A||B||B||C}} G {{xml:answer}} H ${malformedTag} I ${malformedReplacement} J ${malformedPrefix}` } })
    expect(screen.queryByRole('region', { name: 'Edit placeholder' })).not.toBeInTheDocument()

    await user.click(screen.getByRole('button', { name: /10 placeholders found/ }))
    const list = screen.getByRole('listbox', { name: 'Placeholder occurrences' })
    const resultOccurrences = within(list).getAllByRole('option', { name: /Result/i })
    expect(resultOccurrences).toHaveLength(2)
    await user.click(resultOccurrences[1])
    await user.selectOptions(screen.getByRole('combobox', { name: 'Placeholder transform' }), 'uppercase')
    expect(payload.value).toContain('A {{swResult}} B {{json:swResult::uppercase}} C {{raw:custom.path::titleCase}} D {{xml:answer}}')

    await user.click(within(list).getByRole('option', { name: /custom\.path/ }))
    expect(screen.queryByText('Metadata key or path preserved exactly.')).not.toBeInTheDocument()
    expect(screen.queryByRole('combobox', { name: 'Placeholder source' })).not.toBeInTheDocument()
    expect(screen.getByText('custom.path', { selector: '.placeholder-fixed-source code' })).toBeInTheDocument()
    await user.selectOptions(screen.getByRole('combobox', { name: 'Placeholder transform' }), 'lowercase')
    expect(payload.value).toContain('{{raw:custom.path::lowercase}}')
    expect(payload.value).toContain('{{xml:answer}}')

    await user.click(screen.getByRole('button', { name: 'Add replacement' }))
    fireEvent.change(screen.getByRole('textbox', { name: 'Find pattern 1' }), { target: { value: 'path' } })
    fireEvent.change(screen.getByRole('textbox', { name: 'Replacement text 1' }), { target: { value: 'value' } })
    expect(payload.value).toContain('{{raw:custom.path::lowercase||path||value}}')

    let xmlOccurrences = within(list).getAllByRole('option', { name: /XML placeholder/ })
    expect(xmlOccurrences).toHaveLength(4)

    // A plain XML tag is a fixed source, but uses the same transform editor.
    await user.click(xmlOccurrences[0])
    expect(screen.queryByRole('combobox', { name: 'Placeholder source' })).not.toBeInTheDocument()
    expect(screen.getByText('answer', { selector: '.placeholder-fixed-source code' })).toBeInTheDocument()
    await user.selectOptions(screen.getByRole('combobox', { name: 'Placeholder transform' }), 'uppercase')
    expect(payload.value).toContain('{{xml:answer::uppercase}}')

    // Prefixes and tag names survive structured edits.
    await user.click(within(list).getByRole('option', { name: /json:xml:answer/ }))
    expect(screen.queryByRole('combobox', { name: 'Placeholder source' })).not.toBeInTheDocument()
    expect(screen.getByText('answer', { selector: '.placeholder-fixed-source code' })).toBeInTheDocument()
    await user.selectOptions(screen.getByRole('combobox', { name: 'Placeholder transform' }), 'lowercase')
    await user.click(screen.getByRole('button', { name: 'Add replacement' }))
    fireEvent.change(screen.getByRole('textbox', { name: 'Find pattern 1' }), { target: { value: 'A' } })
    fireEvent.change(screen.getByRole('textbox', { name: 'Replacement text 1' }), { target: { value: 'B' } })
    expect(payload.value).toContain('{{json:xml:answer::lowercase||A||B}}')

    // A raw-prefixed XML tag is editable with the same fixed-source controls.
    await user.click(within(list).getByRole('option', { name: /raw:xml:OtherTag/ }))
    expect(screen.queryByRole('combobox', { name: 'Placeholder source' })).not.toBeInTheDocument()
    expect(screen.getByText('OtherTag', { selector: '.placeholder-fixed-source code' })).toBeInTheDocument()
    expect(screen.getByRole('textbox', { name: 'Find pattern 1' })).toHaveValue('A')
    expect(screen.getByRole('textbox', { name: 'Find pattern 2' })).toHaveValue('B')
    await user.selectOptions(screen.getByRole('combobox', { name: 'Placeholder transform' }), 'trim')
    expect(payload.value).toContain('{{raw:xml:OtherTag::trim||A||B||B||C}}')

    // Repeated XML occurrences are independent entries.
    xmlOccurrences = within(list).getAllByRole('option', { name: /XML placeholder/ })
    await user.click(xmlOccurrences[3])
    await user.selectOptions(screen.getByRole('combobox', { name: 'Placeholder transform' }), 'lowercase')
    expect(payload.value).toContain('G {{xml:answer::lowercase}}')

    // Unsupported XML syntax stays raw and is never normalized by another edit.
    const rawOccurrences = within(list).getAllByRole('option', { name: /Raw placeholder/ })
    expect(rawOccurrences).toHaveLength(3)
    await user.click(rawOccurrences[0])
    const rawInspector = screen.getByRole('region', { name: 'Edit placeholder' })
    expect(within(rawInspector).getByText('Raw placeholder')).toBeInTheDocument()
    expect(within(rawInspector).getByText(malformedTag)).toBeInTheDocument()
    expect(screen.queryByRole('combobox', { name: 'Placeholder transform' })).not.toBeInTheDocument()
    expect(payload.value).toContain(malformedTag)
    expect(payload.value).toContain(malformedReplacement)
    expect(payload.value).toContain(malformedPrefix)
  })

  it('preserves indexed action results while editing transforms', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    fireEvent.change(payload, { target: { value: '{{actionResult:1}}' } })
    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Action result/ }))
    expect(screen.getByRole('textbox', { name: 'Placeholder index' })).toHaveValue('1')
    await user.selectOptions(screen.getByRole('combobox', { name: 'Placeholder transform' }), 'titleCase:fr')
    expect(payload).toHaveValue('{{actionResult:1::titleCase:fr}}')
  })

  it('validates indexed sources without rewriting invalid drafts or direct configuration', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    fireEvent.change(payload, { target: { value: '{{folderPath:2::lowercase||/Users||~}}' } })
    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Recording folder path/ }))

    const index = screen.getByRole('textbox', { name: 'Placeholder index' })
    expect(index).toHaveValue('2')
    expect(screen.getByRole('combobox', { name: 'Placeholder transform' })).toHaveValue('lowercase')
    expect(screen.getByRole('textbox', { name: 'Find pattern 1' })).toHaveValue('/Users')

    fireEvent.change(index, { target: { value: 'two' } })
    expect(index).toHaveValue('two')
    expect(index).toHaveAttribute('aria-invalid', 'true')
    expect(screen.getByText(/Use digits only/)).toBeInTheDocument()
    expect(payload).toHaveValue('{{folderPath:2::lowercase||/Users||~}}')

    fireEvent.change(index, { target: { value: '3' } })
    expect(index).toHaveValue('3')
    expect(index).not.toHaveAttribute('aria-invalid')
    expect(payload).toHaveValue('{{folderPath:3::lowercase||/Users||~}}')

    fireEvent.change(index, { target: { value: '' } })
    expect(payload).toHaveValue('{{folderPath::lowercase||/Users||~}}')

    fireEvent.change(payload, { target: { value: '{{folderName:invalid}}' } })
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Recording folder name/ }))
    const invalidSavedIndex = screen.getByRole('textbox', { name: 'Placeholder index' })
    expect(invalidSavedIndex).toHaveValue('invalid')
    expect(invalidSavedIndex).toHaveAttribute('aria-invalid', 'true')
    expect(payload).toHaveValue('{{folderName:invalid}}')

    fireEvent.change(invalidSavedIndex, { target: { value: '1' } })
    expect(payload).toHaveValue('{{folderName:1}}')
  })

  it('reorders multiline regex stages without separating patterns from replacements', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    fireEvent.change(payload, { target: { value: '{{swResult||one||1||two||2}}' } })
    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Result/i }))
    expect(screen.getByRole('textbox', { name: 'Find pattern 1' }).tagName).toBe('TEXTAREA')
    await user.click(screen.getByRole('button', { name: 'Move replacement 2 up' }))
    expect(payload).toHaveValue('{{swResult||two||2||one||1}}')
  })

  it('renders supported regex normally and repairs harmless separators on the next deliberate edit', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    act(() => {
      store.simulateExternalChange({ path: ['inserts', 'quickReply', 'triggerVoice'], operation: 'set', value: '==^(reply|respond)$==' })
    })
    const supportedRegex = await screen.findByRole('textbox', { name: 'voice regular expression 1' })
    expect(supportedRegex).toHaveValue('^(reply|respond)$')
    expect(supportedRegex.closest('.trigger-value-control')).toHaveTextContent('Regex')
    expect(screen.queryByRole('combobox', { name: 'Voice trigger mode' })).not.toBeInTheDocument()
    expect(screen.queryByText(/Advanced raw/)).not.toBeInTheDocument()

    act(() => {
      store.simulateExternalChange({ path: ['inserts', 'quickReply', 'triggerVoice'], operation: 'set', value: '==(==' })
    })
    const invalidRegex = await screen.findByRole('textbox', { name: 'voice regular expression 1' })
    await waitFor(() => expect(invalidRegex).toHaveValue('('))
    expect(invalidRegex).not.toHaveAttribute('aria-invalid')
    expect(screen.getByText(/could not be checked here/i)).toHaveClass('regex-note')
    expect(screen.queryByText(/couldn’t be read/)).not.toBeInTheDocument()

    act(() => {
      store.simulateExternalChange({ path: ['inserts', 'quickReply', 'triggerVoice'], operation: 'set', value: 'reply|==^(respond|answer)$==|!*cancel|!==^debug$==' })
    })
    await waitFor(() => expect(screen.getByRole('textbox', { name: 'voice phrase 1' })).toHaveValue('reply'))
    expect(screen.getByRole('textbox', { name: 'voice regular expression 2' })).toHaveValue('^(respond|answer)$')
    expect(screen.getByRole('textbox', { name: 'voice phrase 3' })).toHaveValue('cancel')
    expect(screen.getByRole('combobox', { name: 'Placement for voice phrase 3' })).toHaveValue('end')
    const excludedRegex = screen.getByRole('textbox', { name: 'voice regular expression 4' })
    expect(excludedRegex).toHaveValue('^debug$')
    expect(excludedRegex.closest('.trigger-value-control')).toHaveTextContent('Regex')
    expect(excludedRegex.closest('.trigger-value-control')).toHaveTextContent('Except')
    await user.click(screen.getByRole('button', { name: 'Actions for voice regular expression 4' }))
    const excludedRegexMenu = screen.getByRole('menu', { name: 'Actions for voice regular expression 4' })
    expect(within(excludedRegexMenu).queryByRole('menuitem', { name: 'Match normally' })).not.toBeInTheDocument()
    expect(within(excludedRegexMenu).getByRole('menuitem', { name: 'Remove voice regular expression' })).toBeInTheDocument()
    await user.keyboard('{Escape}')
    expect(store.getSnapshot().inserts.quickReply.triggerVoice).toBe('reply|==^(respond|answer)$==|!*cancel|!==^debug$==')

    act(() => {
      store.simulateExternalChange({ path: ['inserts', 'quickReply', 'triggerApps'], operation: 'set', value: 'Mail||Messages' })
    })
    await waitFor(() => expect(screen.getByRole('textbox', { name: 'front app 1' })).toHaveValue('Mail'))
    expect(screen.getByRole('textbox', { name: 'front app 2' })).toHaveValue('Messages')
    expect(store.getSnapshot().inserts.quickReply.triggerApps).toBe('Mail||Messages')
    await user.click(screen.getByRole('button', { name: 'Actions for front app 2' }))
    await user.click(screen.getByRole('menuitem', { name: 'Make exception' }))
    expect(screen.getByRole('textbox', { name: 'front app 2' }).closest('.trigger-value-control')).toHaveTextContent('Except')
    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.triggerApps).toBe('Mail|!Messages'))

    act(() => {
      store.simulateExternalChange({ path: ['inserts', 'quickReply', 'triggerApps'], operation: 'set', value: 'Mail|[' })
    })
    const invalidAppPattern = await screen.findByRole('textbox', { name: 'front app 2' })
    await waitFor(() => expect(invalidAppPattern).toHaveValue('['))
    expect(invalidAppPattern).not.toHaveAttribute('aria-invalid')
    expect(screen.getAllByText(/could not be checked here/i).length).toBeGreaterThan(0)

    act(() => {
      store.simulateExternalChange({ path: ['inserts', 'quickReply', 'triggerVoice'], operation: 'set', value: '!cancel|!*stop' })
    })
    await waitFor(() => expect(screen.getByText('Exceptions only. This trigger matches when none of these values match.')).toBeInTheDocument())
    await user.click(screen.getByRole('button', { name: 'Add phrase' }))
    expect(screen.getByText('Exceptions only. This trigger matches when none of these values match.')).toBeInTheDocument()

    act(() => {
      store.simulateExternalChange({ path: ['inserts', 'quickReply', 'triggerVoice'], operation: 'set', value: '==unclosed' })
    })
    await waitFor(() => expect(screen.getByText('Voice phrases couldn’t be read')).toBeInTheDocument())
    expect(screen.queryByRole('textbox', { name: /raw/i })).not.toBeInTheDocument()
    expect(store.getSnapshot().inserts.quickReply.triggerVoice).toBe('==unclosed')
    expect(screen.getByRole('link', { name: /Trigger documentation/ })).toBeInTheDocument()
  })

  it('uses native syntax results for trigger regex fields', async () => {
    const user = userEvent.setup()
    const fixture = new FixtureStore('populated')
    const validateRegex = vi.fn(async (pattern: string) => ({ valid: pattern !== '(' }))
    render(<App store={{ ...liveLikeStore(fixture), validateRegex }} />)
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    act(() => {
      fixture.simulateExternalChange({ path: ['inserts', 'quickReply', 'triggerVoice'], operation: 'set', value: '==(?im)^reply$==' })
    })
    const pattern = await screen.findByRole('textbox', { name: 'voice regular expression 1' })
    await waitFor(() => expect(validateRegex).toHaveBeenCalledWith('(?im)^reply$'))
    expect(pattern).not.toHaveAttribute('aria-invalid')
    expect(screen.queryByText(/could not be checked here/i)).not.toBeInTheDocument()

    fireEvent.change(pattern, { target: { value: '(' } })
    await waitFor(() => expect(pattern).toHaveAttribute('aria-invalid', 'true'))
    expect(screen.getByText(/Macrowhisper cannot parse this pattern/i)).toHaveClass('regex-validation')
  })

  it('inserts a placeholder at the saved caret while keeping the payload toolbar composite', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' }) as HTMLTextAreaElement
    const original = payload.value
    payload.focus()
    payload.setSelectionRange(0, 0)
    await user.click(screen.getByRole('button', { name: /Insert placeholder/ }))
    const placeholderMenu = screen.getByRole('menu', { name: 'Insert placeholder' })
    await user.click(within(placeholderMenu).getByRole('menuitem', { name: 'Result' }))

    expect(payload).toHaveValue('{{swResult}}' + original)
    expect(payload).toHaveFocus()
    expect(screen.getByRole('button', { name: /2 placeholders found/ })).toHaveAttribute('aria-expanded', 'false')
    expect(screen.queryByRole('listbox', { name: 'Placeholder occurrences' })).not.toBeInTheDocument()
    expect(screen.queryByRole('region', { name: 'Edit placeholder' })).not.toBeInTheDocument()
    // Moving to another editor section commits once, after the toolbar menu
    // has finished, instead of saving the pre-insertion value on blur.
    await user.click(screen.getByRole('heading', { name: 'Payload' }))
    await screen.findByText('Updated in preview', {}, { timeout: 1500 })
    expect(payload).toHaveValue('{{swResult}}' + original)
  })

  it('uses a native modal dialog with focus restoration for deletion confirmation', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))
    const moreActions = screen.getByRole('button', { name: 'More actions for quickReply' })
    await user.click(moreActions)
    await user.click(screen.getByRole('menuitem', { name: 'Delete' }))

    const dialog = screen.getByRole('dialog', { name: /Delete/ })
    expect(dialog.tagName).toBe('DIALOG')
    const cancel = within(dialog).getByRole('button', { name: 'Cancel' })
    expect(cancel).toHaveFocus()
    await user.keyboard('{Escape}')
    expect(screen.queryByRole('dialog', { name: /Delete/ })).not.toBeInTheDocument()
    expect(moreActions).toHaveFocus()
  })

  it('clears inbound links while deleting an Insert', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated', { writeDelayMs: 0 })
    store.externalChange((snapshot) => {
      snapshot.defaults.nextAction = 'quickReply'
      snapshot.urls.search.nextAction = 'quickReply'
    })
    render(<App store={store} />)

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))
    await user.click(screen.getByRole('button', { name: 'More actions for quickReply' }))
    await user.click(screen.getByRole('menuitem', { name: 'Delete' }))

    const dialog = screen.getByRole('dialog', { name: /Delete/ })
    expect(within(dialog).getByText('Used in 2 places. Deleting it will clear those links.')).toBeInTheDocument()
    expect(within(dialog).getByText('Defaults › Default next action')).toBeInTheDocument()
    expect(within(dialog).getByText('URLs › search › Next action')).toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Clear links and delete' }))

    await waitFor(() => expect(store.getSnapshot().inserts.quickReply).toBeUndefined())
    expect(store.getSnapshot().defaults.nextAction).toBe('')
    expect(store.getSnapshot().urls.search.nextAction).toBe('')
    expect(screen.queryByRole('dialog', { name: /Delete/ })).not.toBeInTheDocument()
    await waitFor(() => expect(within(actionList).getByRole('option', { name: /autoPaste/ })).toHaveFocus())
  })

  it('uses the mobile navigation as a sequential action browser', async () => {
    installMediaQuery(true)
    const user = userEvent.setup()
    renderWithStore()
    const menu = screen.getByRole('button', { name: 'Show sidebar' })
    await user.click(menu)
    expect(menu).toHaveAttribute('aria-expanded', 'true')

    const sidebar = screen.getByRole('dialog', { name: 'Configuration navigation' })
    expect(sidebar).toHaveAttribute('aria-modal', 'true')
    expect(sidebar).not.toHaveAttribute('aria-hidden', 'true')
    await user.click(within(sidebar).getByRole('button', { name: /^Inserts/ }))
    const actionList = within(sidebar).getByRole('navigation', { name: 'Insert actions' })
    expect(screen.getByRole('heading', { name: 'Defaults' })).toBeInTheDocument()
    await user.click(within(actionList).getByRole('option', { name: /dailyNotes/ }))
    expect(screen.queryByRole('dialog', { name: 'Configuration navigation' })).not.toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'dailyNotes' })).toBeInTheDocument()

    await user.click(screen.getByRole('button', { name: 'Inserts' }))
    expect(screen.getByRole('dialog', { name: 'Configuration navigation' })).toBeInTheDocument()
    await user.keyboard('{Escape}')
    expect(screen.queryByRole('dialog', { name: 'Configuration navigation' })).not.toBeInTheDocument()
    expect(menu).toHaveFocus()
  })

  it('acknowledges a choice immediately and persists the selected value', async () => {
    const user = userEvent.setup()
    const store = renderWithStore('populated', 35)
    const control = screen.getByRole('combobox', { name: 'Simulate Escape' })

    await user.selectOptions(control, 'off')

    await waitFor(() => expect(screen.getAllByText('Updating preview…').length).toBeGreaterThan(0))
    await waitFor(() => expect(store.getSnapshot().defaults.simEsc).toBe(false), { timeout: 1000 })
    await waitForSaved()
    expect(control).toHaveValue('off')
  })

  it('removes a preview acknowledgement after its transient window', async () => {
    const user = userEvent.setup()
    renderWithStore()
    await user.selectOptions(screen.getByRole('combobox', { name: 'Simulate Escape' }), 'off')
    await waitForSaved()
    await waitFor(() => expect(screen.queryByText('Updated in preview')).not.toBeInTheDocument(), { timeout: 2300 })
  })

  it('offers Use built-in in a stable utility area only while a root field differs from its shipped value', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const control = screen.getByRole('textbox', { name: 'Action delay' })
    const row = control.closest('.setting-row') as HTMLElement
    const utility = row.querySelector('.setting-utility') as HTMLElement

    expect(utility).toBeInTheDocument()
    expect(row.querySelector('.setting-copy')?.contains(utility)).toBe(false)
    expect(within(utility).queryByRole('button', { name: 'Use built-in' })).not.toBeInTheDocument()
    await user.clear(control)
    await user.type(control, '0.2')
    fireEvent.blur(control)

    await waitFor(() => expect(store.getSnapshot().defaults.actionDelay).toBe(0.2))
    const useBuiltIn = within(utility).getByRole('button', { name: 'Use built-in' })
    expect(within(row.querySelector('.setting-control') as HTMLElement).queryByRole('button', { name: 'Use built-in' })).not.toBeInTheDocument()
    await user.click(useBuiltIn)

    await waitFor(() => expect(store.getSnapshot().defaults.actionDelay).toBeNull())
    expect(within(utility).queryByRole('button', { name: 'Use built-in' })).not.toBeInTheDocument()
    expect(utility).toBeInTheDocument()
  })

  it('keeps the custom icon input mounted and identifiable when its draft is cleared', async () => {
    const user = userEvent.setup()
    renderWithStore()
    const iconMode = screen.getByRole('combobox', { name: 'Default icon mode' })
    const row = iconMode.closest('.setting-row') as HTMLElement

    await user.selectOptions(iconMode, 'custom')
    const customIcon = screen.getByRole('textbox', { name: 'Custom icon' })
    await user.type(customIcon, '4')
    await user.clear(customIcon)

    expect(customIcon).toBeInTheDocument()
    expect(customIcon).toHaveValue('')
    expect(row.querySelector('.nullable-control > input')).toBe(customIcon)
    expect(within(row).getByText('Unsaved')).toBeInTheDocument()
  })

  it('lets pointer and keyboard Revert discard a focused draft without saving it', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const mutate = vi.spyOn(store, 'mutate')
    const control = screen.getByRole('textbox', { name: 'Superwhisper folder' })
    const initial = store.getSnapshot().defaults.watch

    await user.clear(control)
    await user.type(control, '~/Documents/pointer-draft')
    await user.click(screen.getByRole('button', { name: 'Revert' }))
    expect(control).toHaveValue(initial)
    expect(mutate).not.toHaveBeenCalled()

    await user.clear(control)
    await user.type(control, '~/Documents/keyboard-draft')
    const revert = screen.getByRole('button', { name: 'Revert' })
    await user.tab({ shift: true })
    expect(revert).toHaveFocus()
    await user.keyboard('{Enter}')
    expect(control).toHaveValue(initial)
    expect(mutate).not.toHaveBeenCalled()
  })

  it('uses built-in numeric Defaults when an ordinary numeric field is left blank', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const actionDelay = screen.getByRole('textbox', { name: 'Action delay' })

    await user.clear(actionDelay)
    fireEvent.blur(actionDelay)
    await waitFor(() => expect(store.getSnapshot().defaults.actionDelay).toBeNull())
    expect(actionDelay).toHaveValue('')
    expect(screen.queryByText('Use a number for this field.')).not.toBeInTheDocument()

    await user.selectOptions(screen.getByRole('combobox', { name: 'Press Return after insert' }), 'on')
    const returnDelay = screen.getByRole('textbox', { name: 'Return delay' })
    await user.clear(returnDelay)
    await user.keyboard('{Enter}')
    await waitFor(() => expect(store.getSnapshot().defaults.returnDelay).toBeNull())
    expect(returnDelay).toHaveValue('')
  })

  it('keeps invalid numeric Defaults local and reports a concise field error', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const actionDelay = screen.getByRole('textbox', { name: 'Action delay' })

    await user.clear(actionDelay)
    await user.type(actionDelay, '2d')
    fireEvent.blur(actionDelay)

    const error = await screen.findByText('Enter a valid number.')
    expect(actionDelay).toHaveAttribute('aria-invalid', 'true')
    expect(error.closest('.setting-control')).not.toBeNull()
    expect(screen.queryByRole('button', { name: 'Retry' })).not.toBeInTheDocument()
    expect(store.getSnapshot().defaults.actionDelay).toBe(0)
  })

  it('keeps an explicit zero distinct from an unset numeric Default', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const timeout = screen.getByRole('textbox', { name: 'Scheduled action timeout' })

    await user.clear(timeout)
    await user.type(timeout, '0')
    fireEvent.blur(timeout)
    await waitFor(() => expect(store.getSnapshot().defaults.scheduledActionTimeout).toBe(0))
    expect(timeout).toHaveValue('0')
  })

  it('keeps text edits local until the control blurs', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const control = screen.getByRole('textbox', { name: 'Superwhisper folder' })
    const initial = store.getSnapshot().defaults.watch

    await user.clear(control)
    await user.type(control, '~/Documents/recordings')

    expect(store.getSnapshot().defaults.watch).toBe(initial)
    expect(screen.getByText('Unsaved')).toBeInTheDocument()

    fireEvent.blur(control)
    await waitFor(() => expect(store.getSnapshot().defaults.watch).toBe('~/Documents/recordings'))
    await waitForSaved()
  })

  it('updates a saved control when an external revision changes its value', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const control = screen.getByRole('combobox', { name: 'Simulate Escape' })

    await user.selectOptions(control, 'off')
    await waitFor(() => expect(store.getSnapshot().defaults.simEsc).toBe(false))
    await waitForSaved()

    act(() => {
      store.simulateExternalChange({ path: ['defaults', 'simEsc'], operation: 'set', value: true })
    })

    await waitFor(() => expect(control).toHaveValue('on'))
    expect(store.getSnapshot().defaults.simEsc).toBe(true)
  })

  it('serializes rapid changes to different controls against each revision', async () => {
    const user = userEvent.setup()
    const store = renderWithStore('populated', 25)
    const escape = screen.getByRole('combobox', { name: 'Simulate Escape' })
    const notifications = screen.getByRole('combobox', { name: 'System notifications' })

    await user.selectOptions(escape, 'off')
    await user.selectOptions(notifications, 'on')

    await waitFor(() => {
      expect(store.getSnapshot().defaults.simEsc).toBe(false)
      expect(store.getSnapshot().defaults.muteNotifications).toBe(true)
    }, { timeout: 1500 })
    expect(escape).toHaveValue('off')
    expect(notifications).toHaveValue('on')
    await waitForSaved()
  })

  it('keeps a dirty draft and its external baseline through an independent save', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const watch = screen.getByRole('textbox', { name: 'Superwhisper folder' })
    const escape = screen.getByRole('combobox', { name: 'Simulate Escape' })

    await user.clear(watch)
    await user.type(watch, '~/Documents/local-draft')
    expect(watch).toHaveValue('~/Documents/local-draft')
    expect(screen.getByText('Unsaved')).toBeInTheDocument()

    act(() => {
      store.simulateExternalChange({ path: ['defaults', 'watch'], operation: 'set', value: '~/Documents/remote-folder' })
    })
    expect(watch).toHaveValue('~/Documents/local-draft')
    expect(store.getSnapshot().defaults.watch).toBe('~/Documents/remote-folder')

    // Dispatch the independent choice without moving focus away from the
    // text control. A real pointer selection would blur the draft and
    // intentionally save it.
    fireEvent.change(escape, { target: { value: 'off' } })
    await waitFor(() => expect(store.getSnapshot().defaults.simEsc).toBe(false))
    expect(watch).toHaveValue('~/Documents/local-draft')
    expect(screen.getByText('Unsaved')).toBeInTheDocument()
    expect(store.getSnapshot().defaults.watch).toBe('~/Documents/remote-folder')
  })

  it('recovers a conflicted Insert after reviewing the remote value', async () => {
    const user = userEvent.setup()
    const store = renderWithStore('conflict')
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^Inserts/ }))
    const actionList = screen.getByRole('navigation', { name: 'Insert actions' })
    await user.click(within(actionList).getByRole('option', { name: /quickReply/ }))

    const payload = screen.getByRole('textbox', { name: 'Insert payload' })
    const desired = 'A locally re-applied payload.'
    await user.clear(payload)
    await user.type(payload, desired)
    fireEvent.blur(payload)

    const review = await screen.findByRole('button', { name: /Review current value|Resync/ }, { timeout: 1500 })
    expect(store.getSnapshot().revision.version).toBeGreaterThan(7)
    expect(store.getSnapshot().inserts.quickReply.action).not.toBe(desired)

    await user.click(review)
    await user.click(screen.getByRole('button', { name: 'Reapply draft' }))

    await waitFor(() => expect(store.getSnapshot().inserts.quickReply.action).toBe(desired), { timeout: 1500 })
    await waitForSaved()
    expect(payload).toHaveValue(desired)
  })

  it('creates, duplicates, renames, and deletes URL actions in the editor', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^URLs/ }))
    const actionList = screen.getByRole('navigation', { name: 'URL actions' })
    await user.click(within(actionList).getByRole('button', { name: 'New URL' }))

    await user.type(within(actionList).getByRole('textbox', { name: 'Name' }), 'searchDocs')
    expect(within(actionList).queryByRole('textbox', { name: /URL to open/ })).not.toBeInTheDocument()
    await user.click(within(actionList).getByRole('button', { name: 'Create URL' }))

    await waitFor(() => expect(store.getSnapshot().urls.searchDocs?.action).toBe(''))
    expect(screen.getByRole('heading', { name: 'searchDocs', level: 1 })).toBeInTheDocument()
    const urlTemplate = screen.getByRole('textbox', { name: /URL to open/ })
    expect(urlTemplate).toHaveValue('')
    expect(screen.queryByText('Updated in preview', { selector: '.action-overview-feedback *' })).not.toBeInTheDocument()
    const payloadValue = 'https://example.test/search?q=hello world+plus&prompt={{swResult}}'
    fireEvent.change(urlTemplate, { target: { value: payloadValue } })
    fireEvent.blur(urlTemplate)
    await waitFor(() => expect(store.getSnapshot().urls.searchDocs?.action).toBe(payloadValue))
    expect(urlTemplate).toHaveValue(payloadValue)
    expect(urlTemplate).toHaveAttribute('rows', '8')
    expect(screen.getByText('Placeholder values are URL-encoded by default.')).toBeInTheDocument()
    expect(urlTemplate).toHaveAttribute('aria-describedby', 'url-payload-guidance')
    expect(screen.getByRole('button', { name: /1 placeholder found/ })).toBeInTheDocument()

    await user.click(screen.getByRole('button', { name: 'More actions for searchDocs' }))
    await user.click(screen.getByRole('menuitem', { name: 'Duplicate' }))
    await user.clear(within(actionList).getByRole('textbox', { name: 'Name' }))
    await user.type(within(actionList).getByRole('textbox', { name: 'Name' }), 'searchDocsCopy')
    await user.click(within(actionList).getByRole('button', { name: 'Duplicate' }))
    await waitFor(() => expect(store.getSnapshot().urls.searchDocsCopy?.action).toBe(payloadValue))

    await user.click(screen.getByRole('button', { name: 'Rename' }))
    const rename = screen.getByRole('textbox', { name: 'Action name' })
    await user.clear(rename)
    await user.type(rename, 'researchLookup')
    await user.click(screen.getByRole('button', { name: 'Save name' }))
    await waitFor(() => expect(store.getSnapshot().urls.researchLookup?.action).toBe(payloadValue))
    expect(store.getSnapshot().urls.searchDocsCopy).toBeUndefined()

    await user.click(screen.getByRole('button', { name: 'More actions for researchLookup' }))
    await user.click(screen.getByRole('menuitem', { name: 'Delete' }))
    const dialog = screen.getByRole('dialog', { name: /Delete/ })
    await user.click(within(dialog).getByRole('button', { name: 'Delete URL' }))
    await waitFor(() => expect(store.getSnapshot().urls.researchLookup).toBeUndefined())
    expect(screen.queryByRole('dialog', { name: /Delete/ })).not.toBeInTheDocument()
  })

  it('offers alphabetized URL opening settings before an address is entered', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^URLs/ }))
    const actionList = screen.getByRole('navigation', { name: 'URL actions' })
    await user.click(within(actionList).getByRole('button', { name: 'New URL' }))
    await user.type(within(actionList).getByRole('textbox', { name: 'Name' }), 'blankUrl')
    await user.click(within(actionList).getByRole('button', { name: 'Create URL' }))
    await waitFor(() => expect(store.getSnapshot().urls.blankUrl?.action).toBe(''))
    expect(within(actionList).getAllByRole('option').map((option) => option.querySelector('strong')?.textContent)).toEqual(['blankUrl', 'search'])
    expect(document.querySelector('.action-overview-feedback')).not.toBeInTheDocument()
    expect(screen.getByText('No settings added', { selector: '.source-pill' })).toBeInTheDocument()
    expect(within(actionList).getByRole('option', { name: 'blankUrl No URL entered' })).toBeInTheDocument()

    const settingsHeading = screen.getByText('Action settings', { selector: 'strong' })
    await user.click(settingsHeading)
    const settings = settingsHeading.closest('details') as HTMLDetailsElement
    expect(within(settings).getByText('No settings added', { selector: '.insertion-empty-copy strong' })).toBeInTheDocument()
    const addSetting = within(settings).getByRole('combobox', { name: 'Add URL setting' })
    expect(within(addSetting).getAllByRole('option').slice(1).map((option) => option.textContent)).toEqual([
      'Action delay',
      'Clipboard attachment markers',
      'Clipboard attachments',
      'Clipboard context markers',
      'Clipboard restore delay',
      'Icon',
      'Move recording',
      'Open in background',
      'Open with',
      'Restore clipboard',
      'Simulate Escape',
      'Stack clipboard context',
    ])
    await user.selectOptions(addSetting, 'openBackground')
    await user.selectOptions(within(settings).getByRole('combobox', { name: 'Open in background' }), 'on')
    await waitFor(() => expect(store.getSnapshot().urls.blankUrl?.openBackground).toBe(true))
    await user.selectOptions(within(settings).getByRole('combobox', { name: 'Add URL setting' }), 'openWith')
    const openWith = within(settings).getByRole('textbox', { name: 'Open with' })
    await user.type(openWith, 'Safari')
    fireEvent.blur(openWith)
    await waitFor(() => expect(store.getSnapshot().urls.blankUrl?.openWith).toBe('Safari'))
    expect(store.getSnapshot().urls.blankUrl?.action).toBe('')
    expect(Array.from(settings.querySelectorAll('.override-label label')).map((label) => label.textContent)).toEqual(['Open in background', 'Open with'])
  })

  it('keeps a failed URL creation in the name form and allows a retry', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    vi.spyOn(store, 'createUrl').mockRejectedValueOnce(new Error('Could not save this URL.'))
    render(<App store={store} />)
    await user.click(within(screen.getByRole('navigation', { name: 'Configuration sections' })).getByRole('button', { name: /^URLs/ }))
    const actionList = screen.getByRole('navigation', { name: 'URL actions' })
    await user.click(within(actionList).getByRole('button', { name: 'New URL' }))
    await user.type(within(actionList).getByRole('textbox', { name: 'Name' }), 'retryUrl')
    await user.click(within(actionList).getByRole('button', { name: 'Create URL' }))
    expect(await within(actionList).findByRole('alert')).toHaveTextContent('Could not save this URL.')
    expect(within(actionList).getByRole('textbox', { name: 'Name' })).toHaveValue('retryUrl')
    expect(screen.queryByRole('heading', { name: 'retryUrl', level: 1 })).not.toBeInTheDocument()
    expect(store.getSnapshot().urls.retryUrl).toBeUndefined()

    await user.click(within(actionList).getByRole('button', { name: 'Create URL' }))
    await waitFor(() => expect(store.getSnapshot().urls.retryUrl?.action).toBe(''))
    expect(screen.getByRole('heading', { name: 'retryUrl', level: 1 })).toBeInTheDocument()
  })

  it('keeps multiline URL drafts intact and blocks saving them until they are repaired', async () => {
    const user = userEvent.setup()
    const store = renderWithStore()
    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^URLs/ }))
    const actionList = screen.getByRole('navigation', { name: 'URL actions' })
    await user.click(within(actionList).getByRole('button', { name: 'New URL' }))

    await user.type(within(actionList).getByRole('textbox', { name: 'Name' }), 'lineBreakTest')
    await user.click(within(actionList).getByRole('button', { name: 'Create URL' }))
    await waitFor(() => expect(store.getSnapshot().urls.lineBreakTest?.action).toBe(''))
    const payload = screen.getByRole('textbox', { name: /URL to open/ }) as HTMLTextAreaElement
    const multiline = 'https://example.test/search?q=first\r\nsecond'
    fireEvent.change(payload, { target: { value: multiline } })
    expect(payload.value.split(/\r\n|\r|\n/)).toEqual(['https://example.test/search?q=first', 'second'])

    const enter = new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true })
    fireEvent(payload, enter)
    expect(enter.defaultPrevented).toBe(true)
    expect(payload.value.split(/\r\n|\r|\n/)).toEqual(['https://example.test/search?q=first', 'second'])

    fireEvent.blur(payload)
    expect(screen.getAllByText(/URL templates must be one line/).length).toBeGreaterThan(0)
    expect(payload.value.split(/\r\n|\r|\n/)).toEqual(['https://example.test/search?q=first', 'second'])
    expect(store.getSnapshot().urls.lineBreakTest?.action).toBe('')

    fireEvent.change(payload, { target: { value: 'https://example.test/search?q={{swResult}}' } })
    fireEvent.blur(payload)
    await waitFor(() => expect(store.getSnapshot().urls.lineBreakTest?.action).toBe('https://example.test/search?q={{swResult}}'))
  })

  it('preserves saved URL CRLF bytes and keeps an invalid pasted edit recoverable', async () => {
    const user = userEvent.setup()
    const original = 'https://example.test/search?q=first\r\nsecond'
    const store = new FixtureStore('populated')
    store.externalChange({ path: ['urls', 'search', 'action'], operation: 'set', value: original })
    render(<App store={store} />)
    expect(store.getSnapshot().urls.search.action).toBe(original)

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^URLs/ }))
    const actionList = screen.getByRole('navigation', { name: 'URL actions' })
    await user.click(within(actionList).getByRole('option', { name: /search/ }))
    const payload = screen.getByRole('textbox', { name: /URL to open/ }) as HTMLTextAreaElement
    expect(payload.value.split(/\r\n|\r|\n/)).toEqual(['https://example.test/search?q=first', 'second'])

    const pasted = 'https://example.test/search?q=edited\r\nsecond'
    fireEvent.change(payload, { target: { value: pasted } })
    fireEvent.blur(payload)
    expect(await screen.findByRole('alert')).toHaveTextContent('URL templates must be one line')
    expect(payload.value.split(/\r\n|\r|\n/)).toEqual(['https://example.test/search?q=edited', 'second'])
    expect(store.getSnapshot().urls.search.action).toBe(original)

    const repaired = 'https://example.test/search?q=edited&text={{swResult}}'
    fireEvent.change(payload, { target: { value: repaired } })
    fireEvent.blur(payload)
    await waitFor(() => expect(store.getSnapshot().urls.search.action).toBe(repaired))
    expect(screen.queryByText('URL templates must be one line')).not.toBeInTheDocument()
  })

  it('shows decoded URL replacement line breaks inline and keeps them semantic in the inspector', async () => {
    const user = userEvent.setup()
    const original = 'https://example.test/search?q={{swResult||middle||line one\nline two}}'
    const store = new FixtureStore('populated')
    store.externalChange({ path: ['urls', 'search', 'action'], operation: 'set', value: original })
    render(<App store={store} />)

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^URLs/ }))
    const actionList = screen.getByRole('navigation', { name: 'URL actions' })
    await user.click(within(actionList).getByRole('option', { name: /search/ }))

    const payload = screen.getByRole('textbox', { name: 'URL to open' }) as HTMLTextAreaElement
    expect(payload).toHaveValue('https://example.test/search?q={{swResult||middle||line one\\nline two}}')
    expect(screen.queryByText(/URL templates must be one line/)).not.toBeInTheDocument()
    expect(store.getSnapshot().urls.search.action).toBe(original)

    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Result/i }))
    const replacement = screen.getByRole('textbox', { name: 'Replacement text 1' })
    expect(replacement).toHaveValue('line one\nline two')

    const findPattern = screen.getByRole('textbox', { name: 'Find pattern 1' })
    findPattern.focus()
    fireEvent.change(findPattern, { target: { value: 'center' } })
    expect(payload).toHaveValue('https://example.test/search?q={{swResult||center||line one\\nline two}}')
    await user.click(screen.getByText('Action settings', { selector: 'strong' }).closest('summary')!)
    await waitFor(() => expect(store.getSnapshot().urls.search.action).toBe('https://example.test/search?q={{swResult||center||line one\\nline two}}'))
    expect(payload).toHaveValue('https://example.test/search?q={{swResult||center||line one\\nline two}}')
    expect(payload.value).not.toContain('\n')
  })

  it('keeps saved URL literal backslash+n distinct through unrelated inspector edits', async () => {
    const user = userEvent.setup()
    const original = 'https://example.test/search?q={{swResult||middle||literal\\\\n}}'
    const store = new FixtureStore('populated')
    store.externalChange({ path: ['urls', 'search', 'action'], operation: 'set', value: original })
    render(<App store={store} />)

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^URLs/ }))
    await user.click(within(screen.getByRole('navigation', { name: 'URL actions' })).getByRole('option', { name: /search/ }))
    const payload = screen.getByRole('textbox', { name: 'URL to open' }) as HTMLTextAreaElement
    expect(payload).toHaveValue('https://example.test/search?q={{swResult||middle||literal\\\\n}}')
    expect(screen.queryByText(/URL templates must be one line/)).not.toBeInTheDocument()

    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Result/i }))
    const replacement = screen.getByRole('textbox', { name: 'Replacement text 1' })
    expect(replacement).toHaveValue('literal\\\\n')
    const findPattern = screen.getByRole('textbox', { name: 'Find pattern 1' })
    findPattern.focus()
    fireEvent.change(findPattern, { target: { value: 'center' } })
    await user.click(screen.getByText('Action settings', { selector: 'strong' }).closest('summary')!)
    await waitFor(() => expect(store.getSnapshot().urls.search.action).toBe('https://example.test/search?q={{swResult||center||literal\\\\n}}'))
    expect(payload).toHaveValue('https://example.test/search?q={{swResult||center||literal\\\\n}}')
  })

  it('keeps URL typing in order with the caret after each character and saves without a scheme warning', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    render(<App store={store} />)

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^URLs/ }))
    const actionList = screen.getByRole('navigation', { name: 'URL actions' })
    await user.click(within(actionList).getByRole('button', { name: 'New URL' }))
    await user.type(within(actionList).getByRole('textbox', { name: 'Name' }), 'typedUrl')
    await user.click(within(actionList).getByRole('button', { name: 'Create URL' }))
    await waitFor(() => expect(store.getSnapshot().urls.typedUrl?.action).toBe(''))
    const payload = screen.getByRole('textbox', { name: 'URL to open' }) as HTMLTextAreaElement
    payload.focus()
    for (const [index, character] of Array.from('google.com').entries()) {
      await user.type(payload, character)
      expect(payload).toHaveValue(`google.com`.slice(0, index + 1))
      expect(payload.selectionStart).toBe(index + 1)
    }
    expect(screen.queryByText(/Include a scheme such as https:/)).not.toBeInTheDocument()
    expect(screen.getByText('Placeholder values are URL-encoded by default.')).toBeInTheDocument()
    fireEvent.blur(payload)
    await waitFor(() => expect(store.getSnapshot().urls.typedUrl?.action).toBe('google.com'))
  })

  it('turns newly typed URL replacement slash-n into a Return and keeps the caret in place', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    store.externalChange({ path: ['urls', 'search', 'action'], operation: 'set', value: 'https://example.test/search?q={{swResult||middle||beforeafter}}' })
    render(<App store={store} />)

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^URLs/ }))
    await user.click(within(screen.getByRole('navigation', { name: 'URL actions' })).getByRole('option', { name: /search/ }))
    await user.click(screen.getByRole('button', { name: /1 placeholder found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getByRole('option', { name: /Result/i }))

    const replacement = screen.getByRole('textbox', { name: 'Replacement text 1' }) as HTMLTextAreaElement
    replacement.focus()
    replacement.setSelectionRange(6, 6)
    fireEvent.select(replacement)
    await user.type(replacement, '\\n', { skipClick: true })
    await waitFor(() => expect(replacement).toHaveValue('before\nafter'))
    expect(replacement.selectionStart).toBe(7)
    const payload = screen.getByRole('textbox', { name: 'URL to open' }) as HTMLTextAreaElement
    expect(payload).toHaveValue('https://example.test/search?q={{swResult||middle||before\\nafter}}')
    expect(payload.value).not.toContain('\n')

    await user.click(screen.getByText('Action settings', { selector: 'strong' }).closest('summary')!)
    await waitFor(() => expect(store.getSnapshot().urls.search.action).toBe('https://example.test/search?q={{swResult||middle||before\\nafter}}'))
  })

  it('exposes URL settings and shared controls while keeping Insert controls out of URL actions', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    store.externalChange((snapshot) => {
      Object.assign(snapshot.urls.search, {
        actionDelay: 0.2,
        restoreClipboard: true,
        restoreClipboardDelay: 0.3,
        simEsc: false,
        moveTo: '',
        openWith: 'Safari',
        openBackground: true,
        inputCondition: 'simEsc',
      })
    })
    render(<App store={store} />)

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^URLs/ }))
    await user.click(within(screen.getByRole('navigation', { name: 'URL actions' })).getByRole('option', { name: /search/ }))

    const mode = screen.getByRole('combobox', { name: 'URL payload mode' })
    expect(mode).toHaveValue('url')
    expect(screen.getByText('What should this URL action do?')).toBeInTheDocument()
    expect(within(mode).getByRole('option', { name: 'Open a URL' })).toBeInTheDocument()
    expect(within(mode).getByRole('option', { name: 'Do nothing' })).toBeInTheDocument()

    const settingsHeading = screen.getByText('Action settings', { selector: 'strong' })
    await user.click(settingsHeading)
    const settings = settingsHeading.closest('details') as HTMLDetailsElement
    expect(within(settings).getByRole('textbox', { name: 'Open with' })).toHaveValue('Safari')
    expect(within(settings).getByRole('combobox', { name: 'Open in background' })).toHaveValue('on')
    expect(within(settings).getByRole('textbox', { name: 'Action delay' })).toHaveValue('0.2')
    expect(within(settings).getByRole('combobox', { name: 'Move recording mode' })).toBeInTheDocument()
    expect(within(settings).getByRole('combobox', { name: 'Restore clipboard' })).toHaveValue('on')
    for (const label of ['Type instead of paste', 'Smart casing', 'Smart punctuation', 'Smart spacing', 'Press Return after insert']) {
      expect(screen.queryByRole('combobox', { name: label })).not.toBeInTheDocument()
    }
    expect(screen.queryByRole('textbox', { name: 'Insert payload' })).not.toBeInTheDocument()
    expect(screen.queryByRole('combobox', { name: 'Payload mode' })).not.toBeInTheDocument()

    await user.selectOptions(mode, 'none')
    await waitFor(() => expect(store.getSnapshot().urls.search.action).toBe('.none'))
    expect(within(settings).getByRole('textbox', { name: 'Open with' })).toBeDisabled()
    expect(within(settings).getByRole('combobox', { name: 'Open in background' })).toBeDisabled()
    expect(within(settings).getByRole('combobox', { name: 'Simulate Escape' })).toBeDisabled()
    expect(within(settings).getByRole('combobox', { name: 'Restore clipboard' })).toBeDisabled()

    const conditionsHeading = screen.getByText('Conditions', { selector: 'strong' })
    await user.click(conditionsHeading)
    const conditions = conditionsHeading.closest('details') as HTMLDetailsElement
    expect(within(conditions).getByText('Managed by Do nothing')).toBeInTheDocument()
    expect(within(conditions).queryByRole('combobox', { name: 'Add condition' })).not.toBeInTheDocument()
    expect(store.getSnapshot().urls.search.inputCondition).toBe('simEsc')

    await user.selectOptions(mode, 'url')
    await waitFor(() => expect(store.getSnapshot().urls.search.action).toBe('https://www.google.com/search?q={{swResult}}'))
    expect(within(settings).getByRole('textbox', { name: 'Open with' })).toHaveValue('Safari')
  })

  it('offers URL-eligible conditions, editable triggers, and cross-group chain references', async () => {
    const user = userEvent.setup()
    const store = new FixtureStore('populated')
    store.externalChange((snapshot) => {
      Object.assign(snapshot.urls.search, {
        actionDelay: 0.1,
        restoreClipboard: true,
        restoreClipboardDelay: 0.2,
        simEsc: false,
        moveTo: '',
        nextAction: '',
      })
      snapshot.defaults.nextAction = 'search'
      snapshot.inserts.quickReply.nextAction = 'search'
    })
    render(<App store={store} />)

    const navigation = screen.getByRole('navigation', { name: 'Configuration sections' })
    await user.click(within(navigation).getByRole('button', { name: /^URLs/ }))
    const actionList = screen.getByRole('navigation', { name: 'URL actions' })
    await user.click(within(actionList).getByRole('option', { name: /search/ }))

    const conditionsHeading = screen.getByText('Conditions', { selector: 'strong' })
    await user.click(conditionsHeading)
    const conditions = conditionsHeading.closest('details') as HTMLDetailsElement
    const addCondition = within(conditions).getByRole('combobox', { name: 'Add condition' })
    expect(within(addCondition).getAllByRole('option').slice(1).map((option) => option.textContent)).toEqual([
      'Action delay',
      'Clipboard restore delay',
      'Move recording',
      'Next action',
      'Payload',
      'Restore clipboard',
      'Simulate Escape',
    ])
    for (const excluded of ['Press Return after insert', 'Type instead of paste', 'Smart casing', 'Open with', 'Open in background']) {
      expect(within(addCondition).queryByRole('option', { name: excluded })).not.toBeInTheDocument()
    }
    await user.selectOptions(addCondition, 'actionDelay')
    await user.selectOptions(within(conditions).getByRole('combobox', { name: 'Condition for Action delay' }), 'inside')
    await waitFor(() => expect(store.getSnapshot().urls.search.inputCondition).toBe('actionDelay'))

    const triggersHeading = screen.getByText('Triggers', { selector: 'strong' })
    await user.click(triggersHeading)
    const addTrigger = screen.getByRole('combobox', { name: 'Add trigger' })
    expect(within(addTrigger).getByRole('option', { name: 'Browser URLs' })).toBeInTheDocument()
    await user.selectOptions(addTrigger, 'triggerUrls')
    const browserUrl = screen.getByRole('textbox', { name: 'browser URL 1' })
    await user.type(browserUrl, 'docs.example.test')
    fireEvent.blur(browserUrl)
    await waitFor(() => expect(store.getSnapshot().urls.search.triggerUrls).toBe('docs.example.test'))

    const chainingHeading = screen.getByText('Chaining', { selector: 'strong' })
    await user.click(chainingHeading)
    const nextAction = screen.getByRole('combobox', { name: 'Next action' })
    await user.click(nextAction)
    const choices = screen.getByRole('listbox', { name: 'Next action choices' })
    await user.click(within(choices).getByRole('option', { name: /dailyNotes/ }))
    await waitFor(() => expect(store.getSnapshot().urls.search.nextAction).toBe('dailyNotes'))

    await user.click(screen.getByRole('button', { name: 'More actions for search' }))
    await user.click(screen.getByRole('menuitem', { name: 'Delete' }))
    const dialog = screen.getByRole('dialog', { name: /Delete/ })
    expect(within(dialog).getByText('Used in 2 places. Deleting it will clear those links.')).toBeInTheDocument()
    expect(within(dialog).getByText('Defaults › Default next action')).toBeInTheDocument()
    expect(within(dialog).getByText('Inserts › quickReply › Next action')).toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Clear links and delete' }))
    await waitFor(() => expect(store.getSnapshot().urls.search).toBeUndefined())
    expect(store.getSnapshot().defaults.nextAction).toBe('')
    expect(store.getSnapshot().inserts.quickReply.nextAction).toBe('')
  })
})
