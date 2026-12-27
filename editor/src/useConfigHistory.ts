import { useCallback, useEffect, useRef, useState } from 'react'
import { isEditorStoreError } from './model/types'
import type { ConfigSnapshot, EditorStore, MutationResult } from './model/types'
import {
  completeHistoryMove, createUndoHistory, prepareHistoryMove, recordUndoTransaction, syncUndoHistory,
} from './store/undoHistory'
import type { HistoryDirection, HistoryMetadata, UndoHistory } from './store/undoHistory'

type Notice = { message: string; error?: boolean }

export function useConfigHistory(store: EditorStore) {
  const [history, setHistory] = useState(() => createUndoHistory(store.getSnapshot()))
  const [busy, setBusy] = useState(false)
  const [notice, setNotice] = useState<Notice | null>(null)
  const current = useRef(history)
  const writing = useRef(false)

  useEffect(() => {
    if (!notice || notice.error) return
    const timer = window.setTimeout(() => setNotice(null), 2600)
    return () => window.clearTimeout(timer)
  }, [notice])

  const publish = useCallback((next: UndoHistory) => {
    current.current = next
    setHistory(next)
  }, [])

  const reset = useCallback(() => {
    publish(createUndoHistory(store.getSnapshot()))
    setNotice(null)
  }, [publish, store])

  const sync = useCallback((snapshot: ConfigSnapshot) => {
    // Both stores notify subscribers before resolving a local mutation.
    // Reconcile that notification after recording the acknowledged write.
    if (writing.current) return
    const previous = current.current
    const next = syncUndoHistory(previous, snapshot)
    if (previous === next) return
    publish(next)
    if (previous.undo.length || previous.redo.length) {
      setNotice({ message: 'History cleared because the configuration changed elsewhere.' })
    }
  }, [publish])

  useEffect(() => {
    reset()
    return store.subscribe(sync)
  }, [reset, store, sync])

  const transact = useCallback(async (
    write: () => Promise<MutationResult>,
    accept: (history: UndoHistory, result: MutationResult) => UndoHistory,
  ) => {
    writing.current = true
    setNotice(null)
    try {
      const result = await write()
      publish(accept(current.current, result))
      return result
    } catch (error) {
      if (isEditorStoreError(error, 'conflict') || isEditorStoreError(error, 'stale')) reset()
      throw error
    } finally {
      writing.current = false
      sync(store.getSnapshot())
    }
  }, [publish, reset, store, sync])

  const track = useCallback((write: () => Promise<MutationResult>, metadata: HistoryMetadata) => {
    const before = store.getSnapshot()
    return transact(write, (previous, result) => recordUndoTransaction(previous, before, result, metadata))
  }, [store, transact])

  const move = async (direction: HistoryDirection) => {
    if (writing.current) return
    const snapshot = store.getSnapshot()
    sync(snapshot)
    const move = prepareHistoryMove(current.current, snapshot, direction)
    if (!move) return
    setBusy(true)
    try {
      await transact(() => store.mutate(move.request), (previous, result) => completeHistoryMove(previous, move, result))
      if (current.current[direction === 'undo' ? 'redo' : 'undo'].at(-1) !== move.entry) return
      setNotice({ message: `${direction === 'undo' ? 'Undid' : 'Redid'} ${move.entry.metadata?.label ?? 'change'}` })
      return move
    } catch (error) {
      const detail = error instanceof Error ? error.message : 'The change could not be saved.'
      setNotice({ message: `${direction === 'undo' ? 'Undo' : 'Redo'} failed. ${detail}`, error: true })
    } finally {
      setBusy(false)
    }
  }

  return { history, busy, notice, dismiss: () => setNotice(null), track, move, reset }
}
