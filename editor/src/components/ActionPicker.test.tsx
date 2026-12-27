import { afterEach, expect, it, vi } from 'vitest'
import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { ActionPicker } from './ActionPicker'

const originalWidth = window.innerWidth

afterEach(() => {
  vi.restoreAllMocks()
  Object.defineProperty(window, 'innerWidth', { configurable: true, value: originalWidth })
})

it('keeps an opened action menu inside a narrow viewport', async () => {
  Object.defineProperty(window, 'innerWidth', { configurable: true, value: 320 })
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    if (this.classList.contains('action-picker') || this.classList.contains('action-picker-trigger')) {
      return { left: 160, right: 300, top: 30, bottom: 74 } as DOMRect
    }
    return { left: 0, right: 0, top: 0, bottom: 0 } as DOMRect
  })

  render(<ActionPicker id="test-action" label="Current fallback action" value="first" options={[
    { value: 'first', label: 'First', group: 'Actions' },
    { value: 'second', label: 'Second', group: 'Actions' },
  ]} onChange={() => {}} />)

  fireEvent.click(screen.getByRole('combobox', { name: 'Current fallback action' }))
  const menu = screen.getByRole('listbox', { name: 'Current fallback action choices' }).parentElement as HTMLElement
  await waitFor(() => expect(menu.style.width).toBe('290px'))
  const menuLeft = 160 + Number.parseFloat(menu.style.left)
  expect(menuLeft).toBeGreaterThanOrEqual(15)
  expect(menuLeft + Number.parseFloat(menu.style.width)).toBeLessThanOrEqual(305)
})
