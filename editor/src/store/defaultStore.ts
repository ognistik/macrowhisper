import type { EditorStore } from '../model/types'
import { ApiStore } from './apiStore'
import { FixtureStore } from './fixtureStore'

/** Vite development is always an in-memory preview, on any available port. */
export function createDefaultStore(developmentMode = import.meta.env.DEV): EditorStore {
  return developmentMode
    ? new FixtureStore('populated', { writeDelayMs: 120 })
    : new ApiStore()
}
