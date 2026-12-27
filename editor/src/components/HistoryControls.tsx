import { useEffect } from 'react'
import { Cross2Icon } from '@radix-ui/react-icons'
import type { HistoryDirection, UndoHistory } from '../store/undoHistory'

interface Props {
  history: UndoHistory
  disabled: boolean
  onMove: (direction: HistoryDirection) => void
  notice: { message: string; error?: boolean } | null
  onDismiss: () => void
}

function ownsUndo(target: EventTarget | null) {
  return target instanceof Element && Boolean(target.closest(
    'input, textarea, [contenteditable]:not([contenteditable="false"]), dialog, [role="dialog"], [role="alertdialog"], [role="menu"]',
  ))
}

export function HistoryControls({ history, disabled, onMove, notice, onDismiss }: Props) {
  useEffect(() => {
    const handleHistory = (event: KeyboardEvent) => {
      if (disabled || event.defaultPrevented || event.repeat || event.isComposing || event.keyCode === 229) return
      if (!(event.metaKey || event.ctrlKey) || event.altKey || event.key.toLowerCase() !== 'z') return
      if (ownsUndo(event.target) || ownsUndo(document.activeElement)) return
      const direction = event.shiftKey ? 'redo' : 'undo'
      if (!history[direction].length) return
      event.preventDefault()
      onMove(direction)
    }
    document.addEventListener('keydown', handleHistory)
    return () => document.removeEventListener('keydown', handleHistory)
  }, [disabled, history, onMove])

  return <>
    <div className="history-controls" role="group" aria-label="Configuration history">
      {(['undo', 'redo'] as const).map((direction) => {
        const undo = direction === 'undo'
        const label = undo ? 'Undo' : 'Redo'
        const entry = history[direction].at(-1)
        const description = entry?.metadata?.label
        return <button key={direction} type="button" aria-label={label}
          aria-keyshortcuts={undo ? 'Meta+Z Control+Z' : 'Meta+Shift+Z Control+Shift+Z'}
          title={`${label}${description ? ' ' + description : ''} (${undo ? '⌘Z' : '⌘⇧Z'})`}
          disabled={disabled || !entry} onClick={() => onMove(direction)}>
          <svg viewBox="0 0 20 20" aria-hidden="true" focusable="false">
            <path d="M7.5 3.5 3 8l4.5 4.5M3 8h9a5 5 0 0 1 5 5v3" />
          </svg>
        </button>
      })}
    </div>
    {notice && <div className="history-notice" role={notice.error ? 'alert' : 'status'}>
      <span>{notice.message}</span>
      {notice.error && <button type="button" aria-label="Dismiss history error" onClick={onDismiss}><Cross2Icon aria-hidden="true" /></button>}
    </div>}
  </>
}
