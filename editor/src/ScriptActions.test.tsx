import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { describe, expect, it } from 'vitest'
import App from './App'
import { appleScriptSchema, shellSchema, shortcutSchema } from './generated/schema'
import { FixtureStore } from './store/fixtureStore'

const actions = [
  { key: '3', group: 'shortcuts', noun: 'Shortcut', label: 'Shortcut input', name: 'Create task', mode: 'input', schema: shortcutSchema },
  { key: '4', group: 'scriptsShell', noun: 'Shell', label: 'Shell command', name: 'copyResult', mode: 'command', schema: shellSchema },
  { key: '5', group: 'scriptsAS', noun: 'AppleScript', label: 'AppleScript source', name: 'notify', mode: 'source', schema: appleScriptSchema },
] as const

const combo = (name: string) => screen.getByRole('combobox', { name })
const button = (name: string) => screen.getByRole('button', { name })
const textbox = (name: string) => screen.getByRole('textbox', { name })
const disclosure = (name: string) => screen.getByText(name, { selector: 'strong' })

function start(key: string, noun: string) {
  const user = userEvent.setup()
  const store = new FixtureStore('populated', { writeDelayMs: 0 })
  render(<App store={store} />)
  fireEvent.keyDown(document, { key })
  const list = within(screen.getByRole('navigation', { name: `${noun} actions` }))
  return { user, store, list }
}

describe.each(actions)('$noun actions', ({ key, group, noun, label, name, mode, schema }) => {
  it('creates, duplicates, renames and deletes within the correct group', async () => {
    const { user, store, list } = start(key, noun)
    const original = store.getSnapshot()
    await user.click(list.getByRole('button', { name: `New ${noun}` }))
    if (group === 'shortcuts') expect(screen.getByText(/exact name of an existing macOS Shortcut/)).toBeInTheDocument()
    await user.type(textbox('Name'), 'Compose Note')
    await user.click(button(`Create ${noun}`))
    expect(await screen.findByRole('textbox', { name: label })).toHaveValue(group === 'shortcuts' ? '{{swResult}}' : '')
    const source = 'line 1\\n\\\\n\n\t"{{swResult}}"  \n'
    fireEvent.change(textbox(label), { target: { value: source } })
    fireEvent.blur(textbox(label))
    await user.click(button('More actions for Compose Note'))
    await user.click(screen.getByRole('menuitem', { name: 'Duplicate' }))
    await user.click(button('Duplicate'))
    await waitFor(() => expect(store.getSnapshot()[group]['Compose Note copy']?.action).toBe(source))
    await user.click(button('Rename'))
    await user.clear(textbox('Action name'))
    await user.type(textbox('Action name'), 'Other Note')
    await user.click(button('Save name'))
    await waitFor(() => expect(store.getSnapshot()[group]['Other Note']?.action).toBe(source))
    expect(store.getSnapshot()[group]['Compose Note copy']).toBeUndefined()
    list.getByRole('option', { name: /Other Note/ }).focus()
    await user.keyboard('{Delete}')
    await user.click(within(await screen.findByRole('dialog')).getByRole('button', { name: `Delete ${noun}` }))
    await waitFor(() => expect(store.getSnapshot()[group]['Other Note']).toBeUndefined())
    expect(store.getSnapshot()[group]['Compose Note'].action).toBe(source)
    expect(store.getSnapshot().inserts).toEqual(original.inserts)
    expect(store.getSnapshot().urls).toEqual(original.urls)
  })

  it('preserves literal source, changing only the chosen placeholder and retaining the draft across mode changes', async () => {
    const { user, store, list } = start(key, noun)
    await user.click(list.getByRole('option', { name: new RegExp(name) }))
    const input = textbox(label)
    if (group !== 'shortcuts') expect(input).toHaveAttribute('spellcheck', 'false')
    const source = String.raw`printf '%s\n' "{{swResult}}" | sed 's/\bword\b/\\n/g'
  {"input":"{{json:swResult}}", "quote":"\\""}
`
    fireEvent.change(input, { target: { value: source } })
    fireEvent.blur(input)
    await waitFor(() => expect(store.getSnapshot()[group][name].action).toBe(source))
    expect(input).toHaveValue(source)
    await user.click(screen.getByRole('button', { name: /2 placeholders found/ }))
    await user.click(within(screen.getByRole('listbox', { name: 'Placeholder occurrences' })).getAllByRole('option')[0])
    await user.selectOptions(combo('Placeholder escaping'), 'raw')
    expect(input).toHaveValue(source.replace('{{swResult}}', '{{raw:swResult}}'))
    await user.selectOptions(combo('Placeholder escaping'), 'json')
    await user.selectOptions(combo('Placeholder transform'), 'uppercase')
    await user.click(button('Add replacement'))
    fireEvent.change(textbox('Find pattern 1'), { target: { value: '\\s+' } })
    fireEvent.change(textbox('Replacement text 1'), { target: { value: 'a\nb' } })
    const expected = source.replace('{{swResult}}', '{{json:swResult::uppercase||\\s+||a\\nb}}')
    expect(input).toHaveValue(expected)
    await user.click(disclosure('Conditions'))
    await waitFor(() => expect(store.getSnapshot()[group][name].action).toBe(expected))
    await user.selectOptions(combo(`${noun} payload mode`), 'none')
    await waitFor(() => expect(store.getSnapshot()[group][name].action).toBe('.none'))
    expect(screen.queryByRole('textbox', { name: label })).not.toBeInTheDocument()
    await user.selectOptions(combo(`${noun} payload mode`), mode)
    await waitFor(() => expect(store.getSnapshot()[group][name].action).toBe(expected))
    expect(textbox(label)).toHaveValue(expected)
  })

  it('offers the schema settings, preserves explicit zero, and gates wait settings independently', async () => {
    const { user, store } = start(key, noun)
    await user.click(button(`New ${noun}`))
    await user.type(textbox('Name'), 'Test')
    await user.click(button(`Create ${noun}`))
    await user.click(disclosure('Action settings'))
    const settings = combo(`Add ${noun} setting`) as HTMLSelectElement
    const separate = ['action', 'triggerVoice', 'triggerModes', 'triggerApps', 'triggerUrls', 'triggerLogic', 'inputCondition', 'nextAction']
    expect([...settings.options].slice(1).map(option => option.value).sort()).toEqual(Object.keys(schema).filter(field => !separate.includes(field)).sort())
    await user.selectOptions(settings, 'scriptAsync')
    await user.selectOptions(combo('Run asynchronously'), 'off')
    await user.selectOptions(combo(`Add ${noun} setting`), 'scriptWaitTimeout')
    await user.selectOptions(combo('Script wait timeout mode'), 'custom')
    const timeout = textbox('Script wait timeout')
    await user.clear(timeout)
    await user.type(timeout, '0')
    await user.tab()
    await waitFor(() => expect(store.getSnapshot()[group].Test).toMatchObject({ scriptAsync: false, scriptWaitTimeout: 0 }))
    await user.click(disclosure('Conditions'))
    await user.selectOptions(combo('Add condition'), 'scriptWaitTimeout')
    await user.selectOptions(combo('Condition for Script wait timeout'), 'outside')
    await waitFor(() => expect(store.getSnapshot()[group].Test.inputCondition).toBe('!scriptWaitTimeout'))
    await user.selectOptions(combo(`${noun} payload mode`), 'none')
    await user.click(disclosure('Action settings'))
    expect(combo('Run asynchronously')).toBeDisabled()
    expect(textbox('Script wait timeout')).toBeDisabled()
    await user.selectOptions(combo(`${noun} payload mode`), mode)
    await user.click(button('Remove Run asynchronously setting'))
    await waitFor(() => expect(store.getSnapshot()[group].Test).toMatchObject({ scriptAsync: null, scriptWaitTimeout: 0, inputCondition: '!scriptWaitTimeout' }))
  })
})

it('keeps Run without input distinct from an empty Shortcut and Do nothing', async () => {
  const { user, store, list } = start('3', 'Shortcut')
  await user.click(list.getByRole('option', { name: /Create task/ }))
  const mode = combo('Shortcut payload mode')
  await user.selectOptions(mode, 'run')
  await waitFor(() => expect(store.getSnapshot().shortcuts['Create task'].action).toBe('.run'))
  await user.click(disclosure('Conditions'))
  await user.selectOptions(combo('Add condition'), 'action')
  await user.selectOptions(combo('Condition for Payload'), 'inside')
  await waitFor(() => expect(store.getSnapshot().shortcuts['Create task'].inputCondition).toBe('action'))
  await user.selectOptions(mode, 'none')
  expect(screen.getByText('Managed by Do nothing')).toBeInTheDocument()
  await user.selectOptions(mode, 'input')
  expect(textbox('Shortcut input')).toHaveValue('{{swResult}}')
  await user.clear(textbox('Shortcut input'))
  await user.tab()
  await user.click(disclosure('Chaining'))
  await waitFor(() => expect(store.getSnapshot().shortcuts['Create task'].action).toBe(''))
  expect(mode).toHaveValue('input')
  expect(store.getSnapshot().shortcuts['Create task'].inputCondition).toBe('action')
})

it('keeps failed mode changes recoverable while the source field is hidden', async () => {
  const { user, store, list } = start('4', 'Shell')
  await user.click(list.getByRole('option', { name: /copyResult/ }))
  const original = store.getSnapshot().scriptsShell.copyResult.action
  store.setFailWrites(true, 'Unable to save shell command.')
  await user.selectOptions(combo('Shell payload mode'), 'none')
  await screen.findByText('Unable to save shell command.')
  expect(store.getSnapshot().scriptsShell.copyResult.action).toBe(original)
  await user.click(button('Revert'))
  expect(textbox('Shell command')).toHaveValue(original)
})

it('links a triggered shell action to AppleScript and follows renames across groups', async () => {
  const { user, store, list } = start('4', 'Shell')
  await user.click(list.getByRole('option', { name: /copyResult/ }))
  await user.click(disclosure('Triggers'))
  await user.selectOptions(combo('Add trigger'), 'triggerUrls')
  await user.type(textbox('browser URL 1'), 'docs.example.test')
  await user.click(disclosure('Chaining'))
  await user.click(combo('Next action'))
  await user.click(within(screen.getByRole('listbox', { name: 'Next action choices' })).getByRole('option', { name: /notify/ }))
  await waitFor(() => expect(store.getSnapshot().scriptsShell.copyResult).toMatchObject({ triggerUrls: 'docs.example.test', nextAction: 'notify' }))
  await user.click(button('All sections'))
  await user.click(screen.getByRole('button', { name: /^AppleScript/ }))
  const target = within(screen.getByRole('navigation', { name: 'AppleScript actions' }))
  await user.click(target.getByRole('option', { name: /notify/ }))
  await user.click(button('Rename'))
  await user.clear(textbox('Action name'))
  await user.type(textbox('Action name'), 'Send update')
  await user.click(button('Save name'))
  await waitFor(() => expect(store.getSnapshot().scriptsShell.copyResult.nextAction).toBe('Send update'))
  await user.click(button('More actions for Send update'))
  await user.click(screen.getByRole('menuitem', { name: 'Delete' }))
  const dialog = within(screen.getByRole('dialog'))
  expect(dialog.getByText('Shell › copyResult › Next action')).toBeInTheDocument()
  await user.click(dialog.getByRole('button', { name: 'Clear links and delete' }))
  await waitFor(() => expect(store.getSnapshot().scriptsShell.copyResult.nextAction).toBe(''))
})
