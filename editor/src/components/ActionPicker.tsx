import { useEffect, useId, useLayoutEffect, useMemo, useRef, useState } from 'react'
import type { KeyboardEvent as ReactKeyboardEvent } from 'react'
import { CheckIcon, ChevronDownIcon, MagnifyingGlassIcon } from '@radix-ui/react-icons'

export interface ActionPickerOption {
  value: string
  label: string
  detail?: string
  previewDetail?: string
  group: string
  keywords?: string
  disabled?: boolean
}

interface ActionPickerProps {
  id: string
  label: string
  value: string
  options: ActionPickerOption[]
  onChange: (value: string) => void
  describedBy?: string
  disabled?: boolean
}

function searchRank(option: ActionPickerOption, query: string): number {
  if (!query) return 0
  const label = option.label.toLocaleLowerCase()
  const value = option.value.toLocaleLowerCase()
  const text = `${label} ${value} ${option.detail ?? ''} ${option.group} ${option.keywords ?? ''}`.toLocaleLowerCase()
  if (label === query || value === query) return 0
  if (label.startsWith(query) || value.startsWith(query)) return 1
  if (text.split(/\s+/).some((word) => word.startsWith(query))) return 2
  if (text.includes(query)) return 3
  return -1
}

export function ActionPicker({ id, label, value, options, onChange, describedBy, disabled }: ActionPickerProps) {
  const reactId = useId().replace(/:/g, '')
  const listboxId = `${id}-${reactId}-listbox`
  const searchId = `${id}-${reactId}-search`
  const rootRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  const searchRef = useRef<HTMLInputElement>(null)
  const listRef = useRef<HTMLDivElement>(null)
  const [open, setOpen] = useState(false)
  const [query, setQuery] = useState('')
  const [activeIndex, setActiveIndex] = useState(0)
  const [placement, setPlacement] = useState({ above: false, maxHeight: 440, left: 0, width: 360 })

  const selected = options.find((option) => option.value === value)
  const selectedPreviewDetail = selected?.previewDetail ?? selected?.detail
  const filtered = useMemo(() => {
    const normalized = query.trim().toLocaleLowerCase()
    return options
      .map((option, index) => ({ option, index, rank: searchRank(option, normalized) }))
      .filter((item) => item.rank >= 0)
      .sort((a, b) => a.rank - b.rank || a.index - b.index)
      .map((item) => item.option)
  }, [options, query])

  useEffect(() => {
    if (!open) return
    const selectedIndex = filtered.findIndex((option) => option.value === value && !option.disabled)
    const firstEnabledIndex = filtered.findIndex((option) => !option.disabled)
    setActiveIndex(selectedIndex >= 0 ? selectedIndex : Math.max(0, firstEnabledIndex))
  }, [filtered, open, value])

  useEffect(() => {
    if (!open) return
    requestAnimationFrame(() => searchRef.current?.focus())
    const closeOnOutsidePointer = (event: PointerEvent) => {
      if (!rootRef.current?.contains(event.target as Node)) setOpen(false)
    }
    document.addEventListener('pointerdown', closeOnOutsidePointer)
    return () => document.removeEventListener('pointerdown', closeOnOutsidePointer)
  }, [open])

  useLayoutEffect(() => {
    if (!open) return
    const updatePlacement = () => {
      const trigger = triggerRef.current?.getBoundingClientRect()
      const root = rootRef.current?.getBoundingClientRect()
      if (!trigger || !root) return
      const gutter = 15
      const width = Math.min(360, Math.max(0, window.innerWidth - gutter * 2))
      const viewportLeft = Math.max(gutter, Math.min(trigger.left, window.innerWidth - gutter - width))
      const below = window.innerHeight - trigger.bottom - 12
      const above = trigger.top - 12
      const opensAbove = below < 260 && above > below
      const available = opensAbove ? above : below
      setPlacement({ above: opensAbove, maxHeight: Math.min(440, Math.max(180, available)), left: viewportLeft - root.left, width })
    }
    updatePlacement()
    window.addEventListener('resize', updatePlacement)
    return () => window.removeEventListener('resize', updatePlacement)
  }, [open])

  useEffect(() => {
    if (!open) return
    const option = filtered[activeIndex]
    if (!option || option.disabled) return
    const optionId = `${listboxId}-option-${option.value.replace(/[^a-zA-Z0-9_-]/g, '-')}`
    document.getElementById(optionId)?.scrollIntoView?.({ block: 'nearest' })
  }, [activeIndex, filtered, listboxId, open])

  const close = (returnFocus = false) => {
    setOpen(false)
    setQuery('')
    if (returnFocus) triggerRef.current?.focus()
  }

  const select = (option: ActionPickerOption) => {
    if (option.disabled) return
    onChange(option.value)
    close(true)
  }

  const openPicker = (initialQuery = '') => {
    if (disabled) return
    setQuery(initialQuery)
    setOpen(true)
  }

  const handleListKeyDown = (event: ReactKeyboardEvent<HTMLInputElement>) => {
    if (event.key === 'Escape') {
      event.preventDefault()
      close(true)
      return
    }
    if (event.key === 'Tab') {
      close(false)
      return
    }
    const enabledIndexes = filtered.flatMap((option, index) => option.disabled ? [] : [index])
    if (enabledIndexes.length === 0) return
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault()
      const direction = event.key === 'ArrowDown' ? 1 : -1
      setActiveIndex((current) => {
        const currentPosition = enabledIndexes.indexOf(current)
        const start = currentPosition >= 0 ? currentPosition : direction > 0 ? -1 : 0
        return enabledIndexes[(start + direction + enabledIndexes.length) % enabledIndexes.length]
      })
      return
    }
    if (event.key === 'Home' || event.key === 'End') {
      event.preventDefault()
      setActiveIndex(event.key === 'Home' ? enabledIndexes[0] : enabledIndexes.at(-1)!)
      return
    }
    if (event.key === 'Enter') {
      event.preventDefault()
      const option = filtered[activeIndex]
      if (option) select(option)
    }
  }

  const grouped = filtered.reduce<Array<{ name: string; options: ActionPickerOption[] }>>((result, option) => {
    const group = result.find((item) => item.name === option.group)
    if (group) group.options.push(option)
    else result.push({ name: option.group, options: [option] })
    return result
  }, [])

  return (
    <div ref={rootRef} className="action-picker">
      <button
        ref={triggerRef}
        id={id}
        type="button"
        role="combobox"
        className="action-picker-trigger"
        aria-label={label}
        aria-expanded={open}
        aria-controls={listboxId}
        aria-haspopup="listbox"
        aria-describedby={describedBy}
        disabled={disabled}
        onClick={() => open ? close(false) : openPicker()}
        onKeyDown={(event) => {
          if (event.key === 'ArrowDown' || event.key === 'ArrowUp' || event.key === 'Enter' || event.key === ' ') {
            event.preventDefault()
            openPicker()
            return
          }
          if (event.key.length === 1 && !event.metaKey && !event.ctrlKey && !event.altKey) {
            event.preventDefault()
            openPicker(event.key)
          }
        }}
      >
        <span className="action-picker-value"><strong>{selected?.label ?? (value || 'Choose an action')}</strong>{selectedPreviewDetail && <small>{selectedPreviewDetail}</small>}</span>
        <ChevronDownIcon aria-hidden="true" />
      </button>

      {open && (
        <div className={`action-picker-popover${placement.above ? ' opens-above' : ''}`} style={{ maxHeight: placement.maxHeight, left: placement.left, width: placement.width }}>
          <label className="action-picker-search" htmlFor={searchId}>
            <MagnifyingGlassIcon aria-hidden="true" />
            <span className="sr-only">Search {label.toLocaleLowerCase()}</span>
            <input
              ref={searchRef}
              id={searchId}
              type="search"
              role="searchbox"
              value={query}
              aria-label={`Search ${label.toLocaleLowerCase()}`}
              aria-controls={listboxId}
              aria-activedescendant={filtered[activeIndex] ? `${listboxId}-option-${filtered[activeIndex].value.replace(/[^a-zA-Z0-9_-]/g, '-')}` : undefined}
              placeholder="Search actions"
              onChange={(event) => {
                setQuery(event.target.value)
                setActiveIndex(0)
              }}
              onKeyDown={handleListKeyDown}
            />
          </label>
          <div ref={listRef} id={listboxId} className="action-picker-list" role="listbox" aria-label={`${label} choices`}>
            {grouped.map((group) => (
              <div key={group.name} className="action-picker-group" role="group" aria-label={group.name}>
                <div className="action-picker-group-label">{group.name}</div>
                {group.options.map((option) => {
                  const index = filtered.indexOf(option)
                  const selectedOption = option.value === value
                  const active = index === activeIndex
                  const optionId = `${listboxId}-option-${option.value.replace(/[^a-zA-Z0-9_-]/g, '-')}`
                  return (
                    <button
                      key={`${group.name}-${option.value}`}
                      id={optionId}
                      type="button"
                      role="option"
                      className={`${active ? 'action-picker-option is-active' : 'action-picker-option'}${option.disabled ? ' is-disabled' : ''}`}
                      aria-selected={selectedOption}
                      aria-disabled={option.disabled || undefined}
                      disabled={option.disabled}
                      onMouseMove={() => { if (!option.disabled) setActiveIndex(index) }}
                      onMouseDown={(event) => event.preventDefault()}
                      onClick={() => select(option)}
                    >
                      <span><strong>{option.label}</strong>{option.detail && <small>{option.detail}</small>}</span>
                      {selectedOption && <CheckIcon aria-hidden="true" />}
                    </button>
                  )
                })}
              </div>
            ))}
            {filtered.length === 0 && <div className="action-picker-empty" role="status">No matching actions</div>}
          </div>
        </div>
      )}
    </div>
  )
}
