import type {
  ActionConfig,
  ActionGroup,
  ConfigSnapshot,
  DefaultsConfig,
  Edit,
  EditRequest,
  EditorStore,
  FolderPickerPurpose,
  MutationResult,
  PinnedActionRef,
  ReadOnlyField,
  Revision,
  StoreListener,
} from '../model/types'
import { EditorStoreError } from '../model/types'
import { createActionEdits, deleteActionEdits, duplicateActionEdits, renameActionEdits } from './actionLifecycle'

export const API_SESSION_STORAGE_KEY = 'macrowhisper-editor-session'
/** Descriptive alias for embedders that do not need the API prefix. */
export const SESSION_STORAGE_KEY = API_SESSION_STORAGE_KEY
export const BOOTSTRAP_HEADER = 'X-Macrowhisper-Bootstrap'

const actionGroups: ActionGroup[] = ['inserts', 'urls', 'shortcuts', 'scriptsShell', 'scriptsAS']
const actionGroupSet = new Set<string>(actionGroups)
const unavailableRevision: Revision = {
  generation: 'unavailable',
  version: 0,
  fingerprint: 'unavailable',
}

type SessionExpiry = string | number | null

interface StoredSession {
  sessionToken: string
  expiresAt?: SessionExpiry
}

interface ApiDiskIssue {
  path?: unknown
  message?: unknown
  kind?: unknown
  rawValue?: unknown
}

interface ApiErrorPayload {
  code?: unknown
  path?: unknown
  message?: unknown
  issues?: unknown
}

interface PinnedActionsPayload {
  pins?: unknown
}

export interface ApiStoreOptions {
  /** Base URL for the daemon. Empty means same-origin relative API paths. */
  baseUrl?: string
  /** Injectable fetch implementation for tests and non-window consumers. */
  fetch?: typeof globalThis.fetch
  /** Alias retained for callers that prefer an explicit implementation name. */
  fetchImpl?: typeof globalThis.fetch
  /** Tab-scoped storage. No localStorage or cookie fallback is used. */
  sessionStorage?: Storage | null
  /** Alias for sessionStorage for consumers with a generic storage wrapper. */
  storage?: Storage | null
  /** Polling interval. Set to 0 to disable polling. */
  pollIntervalMs?: number
  /** Alias for pollIntervalMs. */
  pollInterval?: number
  /** Start authentication and the initial snapshot load in the constructor. */
  autoStart?: boolean
  /** Explicit bootstrap token, primarily useful for embedding the editor. */
  bootstrapToken?: string | null
  /** Storage key override for an application embedding the editor. */
  storageKey?: string
  /** Browser location/history seams used by tests. */
  location?: Pick<Location, 'hash' | 'href' | 'pathname' | 'search'>
  history?: Pick<History, 'replaceState'>
}

interface ResponseLike {
  ok: boolean
  status: number
  statusText?: string
  json?: () => Promise<unknown>
  text?: () => Promise<string>
}

function isRecord(value: unknown): value is Record<string, unknown> {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false
  const prototype = Object.getPrototypeOf(value)
  return prototype === Object.prototype || prototype === null
}

function cloneValue<T>(value: T): T {
  if (typeof structuredClone === 'function') return structuredClone(value)
  return JSON.parse(JSON.stringify(value)) as T
}

function sameSource(a: ConfigSnapshot, b: ConfigSnapshot): boolean {
  return a.path === b.path && a.revision.generation === b.revision.generation
}

function sameSnapshotRevision(a: ConfigSnapshot, b: ConfigSnapshot): boolean {
  return sameSource(a, b)
    && a.revision.version === b.revision.version
    && a.revision.fingerprint === b.revision.fingerprint
}

/** A response from an older request must not roll back a newer publication.
 * A source change is accepted only while the request's starting revision is
 * still current, since generations cannot be ordered against one another.
 */
function shouldPublishSnapshot(next: ConfigSnapshot, current: ConfigSnapshot, startedAt: ConfigSnapshot): boolean {
  if (sameSource(next, current)) {
    if (next.revision.version !== current.revision.version) return next.revision.version > current.revision.version
    return next.revision.fingerprint !== current.revision.fingerprint && sameSnapshotRevision(current, startedAt)
  }
  return sameSnapshotRevision(current, startedAt)
}

function initialSnapshot(status: 'loading' | 'disconnected', message: string): ConfigSnapshot {
  return {
    revision: cloneValue(unavailableRevision),
    schemaVersion: 0,
    path: '',
    defaults: {} as DefaultsConfig,
    inserts: {},
    urls: {},
    shortcuts: {},
    scriptsShell: {},
    scriptsAS: {},
    disk: { status: 'unavailable', message },
    runtime: { status, message },
  }
}

function responseHeaderValue(value: unknown): string | undefined {
  return typeof value === 'string' && value.trim() !== '' ? value : undefined
}

function parseRevision(value: unknown): Revision {
  if (!isRecord(value)) throw new Error('The configuration response has no revision.')
  const generation = responseHeaderValue(value.generation)
  const fingerprint = responseHeaderValue(value.fingerprint)
  const version = value.version
  if (
    generation === undefined
    || fingerprint === undefined
    || typeof version !== 'number'
    || !Number.isFinite(version)
    || !Number.isInteger(version)
    || version < 0
  ) {
    throw new Error('The configuration response has an invalid revision.')
  }
  return { generation, version, fingerprint }
}

function mapActionGroup(config: Record<string, unknown>, group: ActionGroup): Record<string, ActionConfig> {
  const value = config[group]
  if (!isRecord(value)) return {}
  return cloneValue(value) as Record<string, ActionConfig>
}

function parsePinnedActions(payload: unknown): PinnedActionRef[] {
  if (!isRecord(payload)) {
    throw new Error('The pinned actions response is malformed.')
  }
  const pinsValue = (payload as PinnedActionsPayload).pins
  if (!Array.isArray(pinsValue)) throw new Error('The pinned actions response is malformed.')
  const pins: unknown[] = pinsValue
  if (!pins.every((pin) => {
    if (!isRecord(pin)) return false
    return typeof pin.group === 'string'
      && actionGroupSet.has(pin.group)
      && typeof pin.name === 'string'
      && pin.name.trim() !== ''
      && !pin.name.includes('\u0000')
  })) {
    throw new Error('The pinned actions response contains an invalid action reference.')
  }
  return cloneValue(pins) as PinnedActionRef[]
}

function mapDefaults(config: Record<string, unknown>): DefaultsConfig {
  const value = config.defaults
  if (!isRecord(value)) return {} as DefaultsConfig
  // Do not fill defaults here. The daemon has already applied its canonical
  // decoding semantics, and an absent/nullable/empty value is meaningful to
  // the editor.
  return cloneValue(value) as DefaultsConfig
}

function issueMessage(issue: ApiDiskIssue): string | undefined {
  return typeof issue.message === 'string' && issue.message.trim() !== '' ? issue.message : undefined
}

function mapDiskIssues(value: unknown): ApiDiskIssue[] {
  if (!Array.isArray(value)) return []
  return value.filter(isRecord).map((issue) => ({
    path: issue.path,
    message: issue.message,
    kind: issue.kind,
    rawValue: issue.rawValue,
  }))
}

function readOnlyForLegacy(isLegacyOnDisk: boolean): ReadOnlyField[] | undefined {
  if (!isLegacyOnDisk) return undefined
  return [{ path: [], reason: 'This legacy configuration must be migrated before it can be edited here.' }]
}

/**
 * Convert the daemon's Codable ConfigurationSnapshot into the shape consumed
 * by the existing editor. This function intentionally copies values without
 * truthiness checks so null, false, 0, and empty strings survive a round trip.
 */
export function mapConfigurationSnapshot(payload: unknown): ConfigSnapshot {
  if (!isRecord(payload) || !isRecord(payload.config)) {
    throw new Error('The configuration response is malformed.')
  }

  let revision: Revision
  try {
    revision = parseRevision(payload.revision)
  } catch (error) {
    throw new Error(error instanceof Error ? error.message : 'The configuration response has an invalid revision.')
  }

  if (typeof payload.configPath !== 'string') throw new Error('The configuration response has no config path.')
  if (typeof payload.diskIsValid !== 'boolean') throw new Error('The configuration response has no disk validity.')
  if (typeof payload.isLegacyOnDisk !== 'boolean') throw new Error('The configuration response has no legacy state.')

  const issues = mapDiskIssues(payload.diskIssues)
  const issueMessages = issues.map(issueMessage).filter((message): message is string => message !== undefined)
  const diskMessage = issueMessages.length > 0 ? issueMessages.join(' ') : undefined
  const diskStatus = payload.diskIsValid ? 'valid' : 'invalid'
  const runtimeStatus = payload.diskIsValid ? 'connected' : 'fallback'
  const runtimeMessage = payload.diskIsValid
    ? payload.isLegacyOnDisk
      ? 'Connected to Macrowhisper. This legacy configuration is read-only until migration.'
      : 'Connected to Macrowhisper.'
    : 'Runtime is using fallback defaults while the configuration file is invalid.'

  const config = payload.config
  if (typeof config.configVersion !== 'number' || !Number.isInteger(config.configVersion) || config.configVersion < 0) {
    throw new Error('The configuration response has no valid schema version.')
  }
  const snapshot: ConfigSnapshot = {
    revision,
    schemaVersion: config.configVersion,
    path: payload.configPath,
    defaults: mapDefaults(config),
    inserts: mapActionGroup(config, 'inserts'),
    urls: mapActionGroup(config, 'urls'),
    shortcuts: mapActionGroup(config, 'shortcuts'),
    scriptsShell: mapActionGroup(config, 'scriptsShell'),
    scriptsAS: mapActionGroup(config, 'scriptsAS'),
    disk: { status: diskStatus, ...(diskMessage ? { message: diskMessage } : {}) },
    runtime: { status: runtimeStatus, message: runtimeMessage },
    isLegacy: payload.isLegacyOnDisk,
  }
  const readOnly = readOnlyForLegacy(payload.isLegacyOnDisk)
  if (readOnly) snapshot.readOnly = readOnly
  return snapshot
}

function extractBootstrapToken(hash: string | undefined): string | undefined {
  if (!hash) return undefined
  const fragment = hash.startsWith('#') ? hash.slice(1) : hash
  if (!fragment) return undefined

  // The CLI currently emits a named parameter. Accept a few descriptive
  // aliases so a packaged bootstrap page can evolve without breaking an older
  // editor bundle; a bare fragment remains useful for local embedding.
  const params = new URLSearchParams(fragment)
  for (const key of ['bootstrap', 'bootstrapToken', 'token', 'macrowhisperBootstrap']) {
    const token = params.get(key)
    if (token) return token
  }
  if (!fragment.includes('=') && !fragment.startsWith('/')) return decodeURIComponent(fragment)
  return undefined
}

function cleanBootstrapFragment(
  location: Pick<Location, 'hash' | 'href' | 'pathname' | 'search'> | undefined,
  history: Pick<History, 'replaceState'> | undefined,
): void {
  if (!location || !history) return
  const href = typeof location.href === 'string' ? location.href : ''
  const cleanHref = href.includes('#')
    ? href.slice(0, href.indexOf('#'))
    : `${location.pathname}${location.search}`
  try {
    history.replaceState(null, '', cleanHref)
  } catch {
    // A test seam or an embedded document may reject an absolute URL. The
    // relative path is still sufficient to remove the secret fragment.
    try {
      history.replaceState(null, '', `${location.pathname}${location.search}`)
    } catch {
      // Browsers that disallow history mutation leave the token in the
      // address bar, but it is never sent to the API as a query parameter.
    }
  }
}

function defaultLocation(): Pick<Location, 'hash' | 'href' | 'pathname' | 'search'> | undefined {
  if (typeof window === 'undefined') return undefined
  return window.location
}

function defaultHistory(): Pick<History, 'replaceState'> | undefined {
  if (typeof window === 'undefined') return undefined
  return window.history
}

function defaultStorage(): Storage | null {
  try {
    return typeof window !== 'undefined' ? window.sessionStorage : null
  } catch {
    return null
  }
}

function parseExpiry(value: unknown): SessionExpiry {
  if (typeof value === 'string' || typeof value === 'number') return value
  return null
}

function parseStoredSession(value: string | null): StoredSession | undefined {
  if (!value) return undefined
  try {
    const parsed: unknown = JSON.parse(value)
    if (isRecord(parsed) && typeof parsed.sessionToken === 'string' && parsed.sessionToken !== '') {
      return { sessionToken: parsed.sessionToken, expiresAt: parseExpiry(parsed.expiresAt) }
    }
  } catch {
    // Older versions may have stored only the opaque bearer token.
  }
  return value.trim() === '' ? undefined : { sessionToken: value }
}

function readStoredSession(storage: Storage | null, key: string): StoredSession | undefined {
  if (!storage) return undefined
  try {
    // The initial expiry is only a snapshot. Active requests extend the
    // server-side idle deadline, so let the daemon decide whether this tab's
    // bearer is still usable after a reload.
    return parseStoredSession(storage.getItem(key))
  } catch {
    return undefined
  }
}

function serverErrorCode(payload: unknown): string | undefined {
  if (!isRecord(payload)) return undefined
  const candidate = isRecord(payload.error) ? payload.error.code : payload.code
  return typeof candidate === 'string' ? candidate : undefined
}

function serverErrorDetails(payload: unknown): ApiErrorPayload {
  if (!isRecord(payload)) return {}
  const source = isRecord(payload.error) ? payload.error : payload
  return {
    code: source.code,
    path: source.path,
    message: source.message,
    issues: source.issues,
  }
}

const errorCodeMap: Record<string, 'validation' | 'stale' | 'conflict' | 'persistence' | 'disconnected'> = {
  malformedEdit: 'validation',
  invalidPath: 'validation',
  typeMismatch: 'validation',
  outOfRange: 'validation',
  validationFailed: 'validation',
  unknownKey: 'validation',
  unsupportedVersion: 'validation',
  staleRevision: 'stale',
  resourceMismatch: 'stale',
  invalidDiskState: 'validation',
  legacyConfiguration: 'validation',
  malformedPins: 'validation',
  invalidPins: 'validation',
  configChanged: 'conflict',
  updateFailed: 'persistence',
  persistenceFailed: 'persistence',
  encodingFailed: 'persistence',
}

function mappedErrorCode(code: string | undefined, status: number): 'validation' | 'stale' | 'conflict' | 'persistence' | 'disconnected' {
  if (code && errorCodeMap[code]) return errorCodeMap[code]
  if (status === 401 || status === 403) return 'disconnected'
  if (status === 408 || status === 429 || status === 502 || status === 503 || status === 504) return 'disconnected'
  if (status === 409) return 'stale'
  if (status === 400 || status === 404 || status === 405 || status === 415 || status === 422) return 'validation'
  if (status >= 500) return 'persistence'
  return 'disconnected'
}

function errorPath(value: unknown): string[] {
  return Array.isArray(value) && value.every((part) => typeof part === 'string')
    ? cloneValue(value) as string[]
    : []
}

function errorMessage(details: ApiErrorPayload, response: ResponseLike): string {
  if (details.code === 'bootstrapExpired') return 'This editor link has expired or was already used.'
  if (details.code === 'unauthorized') return 'This tab’s editor session is no longer valid.'
  if (typeof details.message === 'string' && details.message.trim() !== '') return details.message
  if (response.status === 401 || response.status === 403) return 'This tab’s editor session is no longer valid.'
  if (response.status >= 500) return 'Macrowhisper could not persist this configuration.'
  if (response.status === 409) return 'This configuration changed elsewhere. Reload before applying the edit.'
  return response.statusText ? `The editor request failed (${response.statusText}).` : 'The editor request failed.'
}

async function responseBody(response: ResponseLike): Promise<unknown> {
  if (typeof response.json === 'function') {
    try { return await response.json() } catch { /* fall through to text */ }
  }
  if (typeof response.text === 'function') {
    try {
      const text = await response.text()
      if (text.trim() !== '') return JSON.parse(text) as unknown
    } catch {
      // Non-JSON error bodies are mapped from their HTTP status below.
    }
  }
  return undefined
}

export class ApiStore implements EditorStore {
  private readonly listeners = new Set<StoreListener>()
  private readonly fetchImpl: typeof globalThis.fetch
  private readonly baseUrl: string
  private readonly storage: Storage | null
  private readonly storageKey: string
  private readonly pollIntervalMs: number
  private snapshot: ConfigSnapshot
  private sessionToken: string | null = null
  private sessionExpiresAt: SessionExpiry = null
  private bootstrapToken: string | undefined
  private mutationQueue: Promise<unknown> = Promise.resolve()
  private startPromise: Promise<ConfigSnapshot> | null = null
  private started = false
  private disposed = false
  private pollTimer: ReturnType<typeof setTimeout> | null = null
  private polling = false

  constructor(options: ApiStoreOptions = {}) {
    const browserLocation = options.location ?? defaultLocation()
    const browserHistory = options.history ?? defaultHistory()
    this.baseUrl = options.baseUrl ?? ''
    this.fetchImpl = options.fetchImpl ?? options.fetch ?? globalThis.fetch.bind(globalThis)
    this.storage = options.sessionStorage === undefined
      ? options.storage === undefined ? defaultStorage() : options.storage
      : options.sessionStorage
    this.storageKey = options.storageKey ?? API_SESSION_STORAGE_KEY
    this.pollIntervalMs = Math.max(0, options.pollIntervalMs ?? options.pollInterval ?? 5000)

    this.bootstrapToken = options.bootstrapToken ?? extractBootstrapToken(browserLocation?.hash)
    if (this.bootstrapToken) cleanBootstrapFragment(browserLocation, browserHistory)

    const stored = this.bootstrapToken ? undefined : readStoredSession(this.storage, this.storageKey)
    if (stored) {
      this.sessionToken = stored.sessionToken
      this.sessionExpiresAt = stored.expiresAt ?? null
    }
    const hasCredential = this.bootstrapToken !== undefined || this.sessionToken !== null
    this.snapshot = initialSnapshot(
      hasCredential ? 'loading' : 'disconnected',
      hasCredential
        ? 'Connecting to the local Macrowhisper editor…'
        : 'This tab has no active editor session.',
    )

    if (options.autoStart !== false) void this.start()
  }

  getSnapshot(): ConfigSnapshot {
    return cloneValue(this.snapshot)
  }

  subscribe(listener: StoreListener): () => void {
    this.listeners.add(listener)
    return () => this.listeners.delete(listener)
  }

  request(edits: Edit[]): EditRequest {
    return {
      expectedRevision: cloneValue(this.snapshot.revision),
      edits: cloneValue(edits),
    }
  }

  /** Start authentication, load the first snapshot, and begin polling. */
  start(): Promise<ConfigSnapshot> {
    if (this.disposed) {
      return Promise.reject(new EditorStoreError('disconnected', 'The editor store has been disposed.'))
    }
    if (this.startPromise) return this.startPromise
    this.started = true
    this.startPromise = this.initialize()
      .catch((error: unknown) => {
        this.markDisconnected(error instanceof Error ? error.message : 'The editor could not connect.')
        return this.getSnapshot()
      })
      .then((snapshot) => {
        if (!this.disposed && this.sessionToken && this.pollIntervalMs > 0) this.schedulePoll()
        return snapshot
      })
    return this.startPromise
  }

  /** Stop polling and ignore any response that completes after disposal. */
  dispose(): void {
    this.disposed = true
    if (this.pollTimer !== null) {
      clearTimeout(this.pollTimer)
      this.pollTimer = null
    }
  }

  /** Fetch and publish the current daemon snapshot on demand. */
  async refresh(): Promise<ConfigSnapshot> {
    await this.start()
    if (!this.sessionToken) throw new EditorStoreError('disconnected', 'The editor is not connected.')
    return this.fetchSnapshot(true)
  }

  async mutate(request: EditRequest): Promise<MutationResult> {
    let queuedRequest: EditRequest
    try {
      queuedRequest = cloneValue(request)
    } catch {
      return Promise.reject(new EditorStoreError('validation', 'A mutation must contain JSON-compatible values.'))
    }

    const operation = async (): Promise<MutationResult> => {
      await this.start()
      if (this.disposed) throw new EditorStoreError('disconnected', 'The editor store has been disposed.', [], queuedRequest)
      if (!this.sessionToken) {
        throw new EditorStoreError('disconnected', 'The editor is not connected. Open a fresh editor link to retry.', [], queuedRequest)
      }
      return this.submitMutation(queuedRequest)
    }
    const queued = this.mutationQueue.then(operation, operation)
    // A failed request must not poison later writes in this tab.
    this.mutationQueue = queued.then(() => undefined, () => undefined)
    return queued
  }

  async createAction(group: ActionGroup, name: string, action: ActionConfig): Promise<MutationResult> {
    return this.mutate(this.request(createActionEdits(this.snapshot, group, name, action)))
  }

  async duplicateAction(group: ActionGroup, sourceName: string, targetName: string): Promise<MutationResult> {
    return this.mutate(this.request(duplicateActionEdits(this.snapshot, group, sourceName, targetName)))
  }

  async renameAction(group: ActionGroup, sourceName: string, targetName: string): Promise<MutationResult> {
    const edits = renameActionEdits(this.snapshot, group, sourceName, targetName)
    if (edits.length === 0) {
      return { snapshot: this.getSnapshot(), request: this.request([]) }
    }
    return this.mutate(this.request(edits))
  }

  async deleteAction(group: ActionGroup, name: string): Promise<MutationResult> {
    return this.mutate(this.request(deleteActionEdits(this.snapshot, group, name)))
  }

  async chooseDirectory(purpose: FolderPickerPurpose): Promise<string | null> {
    if (!this.sessionToken) throw new EditorStoreError('disconnected', 'The editor is not connected.')
    let response: ResponseLike
    try {
      response = await this.fetchImpl(this.endpoint('/api/folder-picker'), {
        method: 'POST',
        headers: {
          Accept: 'application/json',
          Authorization: `Bearer ${this.sessionToken}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ purpose }),
        cache: 'no-store',
      }) as ResponseLike
    } catch {
      throw new EditorStoreError('disconnected', 'The local Macrowhisper folder picker could not be reached.')
    }
    if (!response.ok) throw await this.responseError(response)
    const started = await responseBody(response)
    if (!isRecord(started) || typeof started.operationID !== 'string' || started.operationID === '') {
      throw new EditorStoreError('persistence', 'The folder picker response was malformed.')
    }

    const operationID = encodeURIComponent(started.operationID)
    while (true) {
      if (this.disposed) throw new EditorStoreError('disconnected', 'The editor was closed before folder selection finished.')
      await new Promise((resolve) => setTimeout(resolve, 200))
      let statusResponse: ResponseLike
      try {
        statusResponse = await this.fetchImpl(this.endpoint(`/api/folder-picker/${operationID}`), {
          method: 'GET',
          headers: {
            Accept: 'application/json',
            Authorization: `Bearer ${this.sessionToken ?? ''}`,
          },
          cache: 'no-store',
        }) as ResponseLike
      } catch {
        throw new EditorStoreError('disconnected', 'The local Macrowhisper folder picker could not be reached.')
      }
      if (!statusResponse.ok) throw await this.responseError(statusResponse)
      const status = await responseBody(statusResponse)
      if (!isRecord(status) || typeof status.status !== 'string') {
        throw new EditorStoreError('persistence', 'The folder picker status was malformed.')
      }
      if (status.status === 'pending') continue
      if (status.status === 'cancelled') return null
      if (status.status === 'selected' && typeof status.path === 'string' && status.path !== '') return status.path
      if (status.status === 'failed') {
        throw new EditorStoreError('persistence', typeof status.message === 'string' ? status.message : 'The macOS folder picker could not be opened.')
      }
      throw new EditorStoreError('persistence', 'The folder picker status was malformed.')
    }
  }

  async revealConfiguration(): Promise<void> {
    if (!this.sessionToken) throw new EditorStoreError('disconnected', 'The editor is not connected.')
    let response: ResponseLike
    try {
      response = await this.fetchImpl(this.endpoint('/api/config/reveal'), {
        method: 'POST',
        headers: {
          Accept: 'application/json',
          Authorization: `Bearer ${this.sessionToken}`,
          'Content-Type': 'application/json',
        },
        cache: 'no-store',
      }) as ResponseLike
    } catch {
      throw new EditorStoreError('disconnected', 'Macrowhisper could not be reached to reveal the configuration.')
    }
    if (!response.ok) throw await this.responseError(response)
    const payload = await responseBody(response)
    if (!isRecord(payload) || payload.success !== true) {
      throw new EditorStoreError('persistence', 'The reveal response was malformed.')
    }
  }

  /** Load editor-only pins for the daemon's currently selected configuration. */
  async getPinnedActions(configPath = this.snapshot.path): Promise<PinnedActionRef[]> {
    await this.start()
    if (!this.sessionToken) throw new EditorStoreError('disconnected', 'The editor is not connected.')
    if (!configPath || this.snapshot.path !== configPath) {
      throw new EditorStoreError('conflict', 'The selected configuration changed before pinned actions could be loaded.')
    }
    let response: ResponseLike
    try {
      response = await this.fetchImpl(this.endpoint(`/api/config/pins?configPath=${encodeURIComponent(configPath)}`), {
        method: 'GET',
        headers: {
          Accept: 'application/json',
          Authorization: `Bearer ${this.sessionToken}`,
        },
        cache: 'no-store',
      }) as ResponseLike
    } catch {
      throw new EditorStoreError('disconnected', 'Macrowhisper could not be reached to load pinned actions.')
    }
    if (!response.ok) throw await this.responseError(response)
    if (this.snapshot.path !== configPath) throw new EditorStoreError('conflict', 'The selected configuration changed while pinned actions were loading.')
    try {
      return parsePinnedActions(await responseBody(response))
    } catch (error) {
      throw new EditorStoreError('persistence', error instanceof Error ? error.message : 'The pinned actions response was malformed.')
    }
  }

  /** Replace the complete editor-only pin list atomically on the daemon. */
  setPinnedActions(pins: PinnedActionRef[], configPath = this.snapshot.path): Promise<PinnedActionRef[]> {
    let queuedPins: PinnedActionRef[]
    try {
      queuedPins = parsePinnedActions({ pins: cloneValue(pins) })
    } catch {
      return Promise.reject(new EditorStoreError('validation', 'Pinned actions must contain valid groups and names.'))
    }

    const operation = async (): Promise<PinnedActionRef[]> => {
      await this.start()
      if (this.disposed) throw new EditorStoreError('disconnected', 'The editor store has been disposed.')
      if (!this.sessionToken) throw new EditorStoreError('disconnected', 'The editor is not connected.')
      if (!configPath || this.snapshot.path !== configPath) {
        throw new EditorStoreError('conflict', 'The selected configuration changed before pinned actions could be saved.')
      }

      let response: ResponseLike
      try {
        response = await this.fetchImpl(this.endpoint('/api/config/pins'), {
          method: 'PUT',
          headers: {
            Accept: 'application/json',
            Authorization: `Bearer ${this.sessionToken}`,
            'Content-Type': 'application/json',
          },
          body: JSON.stringify({ configPath, pins: cloneValue(queuedPins) }),
          cache: 'no-store',
        }) as ResponseLike
      } catch {
        throw new EditorStoreError('disconnected', 'Macrowhisper could not be reached to save pinned actions.')
      }
      if (!response.ok) throw await this.responseError(response)
      if (this.snapshot.path !== configPath) throw new EditorStoreError('conflict', 'The selected configuration changed while pinned actions were saving.')
      try {
        return parsePinnedActions(await responseBody(response))
      } catch (error) {
        throw new EditorStoreError('persistence', error instanceof Error ? error.message : 'The pinned actions response was malformed.')
      }
    }
    const queued = this.mutationQueue.then(operation, operation)
    this.mutationQueue = queued.then(() => undefined, () => undefined)
    return queued
  }

  /**
   * Run the daemon-owned, explicit configuration migration. The endpoint is
   * intentionally separate from normal edits so the browser cannot turn a
   * read-only legacy snapshot into an implicit write, and so this action is
   * available even when defaults.autoUpdateConfig is false.
   */
  async updateConfiguration(): Promise<ConfigSnapshot> {
    await this.start()
    if (!this.sessionToken) throw new EditorStoreError('disconnected', 'The editor is not connected.')
    let response: ResponseLike
    try {
      response = await this.fetchImpl(this.endpoint('/api/config/update'), {
        method: 'POST',
        headers: {
          Accept: 'application/json',
          Authorization: `Bearer ${this.sessionToken}`,
          'Content-Type': 'application/json',
        },
        cache: 'no-store',
      }) as ResponseLike
    } catch {
      throw new EditorStoreError('disconnected', 'Macrowhisper could not be reached to update the configuration.')
    }
    if (!response.ok) throw await this.responseError(response)

    // The current daemon returns the refreshed snapshot directly. Accept a
    // small success acknowledgement as well so an older daemon can perform a
    // second authenticated read after the migration.
    const body = await responseBody(response)
    if (isRecord(body) && isRecord(body.config)) {
      try {
        const snapshot = mapConfigurationSnapshot(body)
        if (!this.disposed) this.publishSnapshot(snapshot)
        return snapshot
      } catch (error) {
        throw new EditorStoreError('persistence', error instanceof Error ? error.message : 'The updated configuration response was malformed.')
      }
    }
    return this.fetchSnapshot(true)
  }

  /** Syntax-only check against the same regex engine used by action execution. */
  async validateRegex(pattern: string): Promise<{ valid: boolean }> {
    await this.start()
    if (!this.sessionToken) throw new EditorStoreError('disconnected', 'The editor is not connected.')
    let response: ResponseLike
    try {
      response = await this.fetchImpl(this.endpoint('/api/regex/validate'), {
        method: 'POST',
        headers: {
          Accept: 'application/json',
          Authorization: `Bearer ${this.sessionToken}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ pattern }),
        cache: 'no-store',
      }) as ResponseLike
    } catch {
      throw new EditorStoreError('disconnected', 'Macrowhisper could not check this pattern.')
    }
    if (!response.ok) throw await this.responseError(response)
    const body = await responseBody(response)
    if (!isRecord(body) || typeof body.valid !== 'boolean') {
      throw new EditorStoreError('persistence', 'The regex check returned an invalid response.')
    }
    return { valid: body.valid }
  }

  private async initialize(): Promise<ConfigSnapshot> {
    if (this.bootstrapToken) {
      const token = this.bootstrapToken
      this.bootstrapToken = undefined
      await this.exchangeBootstrapToken(token)
    }
    if (!this.sessionToken) {
      this.markDisconnected('This tab has no active editor session.')
      return this.getSnapshot()
    }
    return this.fetchSnapshot(true)
  }

  private endpoint(path: string): string {
    if (!this.baseUrl) return path
    return `${this.baseUrl.replace(/\/$/, '')}${path}`
  }

  private async exchangeBootstrapToken(token: string): Promise<void> {
    let response: ResponseLike
    try {
      response = await this.fetchImpl(this.endpoint('/api/session'), {
        method: 'POST',
        headers: {
          Accept: 'application/json',
          [BOOTSTRAP_HEADER]: token,
        },
        cache: 'no-store',
      }) as ResponseLike
    } catch {
      throw new EditorStoreError('disconnected', 'The local Macrowhisper editor could not be reached.')
    }
    if (!response.ok) throw await this.responseError(response)
    const body = await responseBody(response)
    if (!isRecord(body) || typeof body.sessionToken !== 'string' || body.sessionToken === '') {
      throw new EditorStoreError('disconnected', 'The local Macrowhisper session response was malformed.')
    }
    this.sessionToken = body.sessionToken
    this.sessionExpiresAt = parseExpiry(body.expiresAt)
    this.persistSession()
  }

  private async fetchSnapshot(publish: boolean): Promise<ConfigSnapshot> {
    if (!this.sessionToken) throw new EditorStoreError('disconnected', 'The editor is not connected.')
    const startedAt = this.snapshot
    let response: ResponseLike
    try {
      response = await this.fetchImpl(this.endpoint('/api/config'), {
        method: 'GET',
        headers: {
          Accept: 'application/json',
          Authorization: `Bearer ${this.sessionToken}`,
        },
        cache: 'no-store',
      }) as ResponseLike
    } catch {
      throw new EditorStoreError('disconnected', 'The local Macrowhisper editor could not be reached.')
    }
    if (!response.ok) throw await this.responseError(response)
    const body = await responseBody(response)
    let mapped: ConfigSnapshot
    try {
      mapped = mapConfigurationSnapshot(body)
    } catch (error) {
      throw new EditorStoreError('persistence', error instanceof Error ? error.message : 'The configuration response was malformed.')
    }
    if (publish && !this.disposed) {
      if (sameSnapshotRevision(mapped, this.snapshot) || shouldPublishSnapshot(mapped, this.snapshot, startedAt)) this.publishSnapshot(mapped)
      return this.getSnapshot()
    }
    return mapped
  }

  private async submitMutation(request: EditRequest): Promise<MutationResult> {
    const startedAt = this.snapshot
    let response: ResponseLike
    try {
      response = await this.fetchImpl(this.endpoint('/api/config/edits'), {
        method: 'POST',
        headers: {
          Accept: 'application/json',
          Authorization: `Bearer ${this.sessionToken ?? ''}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          expectedRevision: cloneValue(request.expectedRevision),
          edits: cloneValue(request.edits),
        }),
        cache: 'no-store',
      }) as ResponseLike
    } catch {
      throw new EditorStoreError('disconnected', 'The local Macrowhisper editor could not be reached.', [], request)
    }
    if (!response.ok) throw await this.responseError(response, request)
    const body = await responseBody(response)
    let snapshot: ConfigSnapshot
    try {
      snapshot = mapConfigurationSnapshot(body)
    } catch (error) {
      throw new EditorStoreError('persistence', error instanceof Error ? error.message : 'The configuration response was malformed.', [], request)
    }
    // A write can commit while a later poll observes a subsequent write.
    // Never publish the older write response or let callers treat it as the
    // current result. A matching poll may already have published this commit.
    if (!sameSource(snapshot, startedAt)
      || !sameSource(snapshot, this.snapshot)
      || snapshot.revision.version < this.snapshot.revision.version
      || (snapshot.revision.version === this.snapshot.revision.version && !sameSnapshotRevision(snapshot, this.snapshot))) {
      throw new EditorStoreError('stale', 'The configuration changed after this save. Review the current configuration before retrying.', [], request)
    }
    if (!this.disposed && !sameSnapshotRevision(snapshot, this.snapshot)) this.publishSnapshot(snapshot)
    return { snapshot, request: cloneValue(request) }
  }

  private async responseError(response: ResponseLike, request?: EditRequest): Promise<EditorStoreError> {
    const body = await responseBody(response)
    const details = serverErrorDetails(body)
    const code = serverErrorCode(body)
    const mapped = mappedErrorCode(code, response.status)
    if (mapped === 'disconnected' && (response.status === 401 || response.status === 403)) this.clearSession()
    return new EditorStoreError(mapped, errorMessage(details, response), errorPath(details.path), request)
  }

  private persistSession(): void {
    if (!this.storage || !this.sessionToken) return
    try {
      const value: StoredSession = {
        sessionToken: this.sessionToken,
        ...(this.sessionExpiresAt === null ? {} : { expiresAt: this.sessionExpiresAt }),
      }
      this.storage.setItem(this.storageKey, JSON.stringify(value))
    } catch {
      // A privacy-mode storage failure does not prevent the in-memory session.
    }
  }

  private clearSession(): void {
    this.sessionToken = null
    this.sessionExpiresAt = null
    if (!this.storage) return
    try { this.storage.removeItem(this.storageKey) } catch { /* storage is optional */ }
  }

  private publishSnapshot(next: ConfigSnapshot): void {
    if (this.disposed) return
    this.snapshot = cloneValue(next)
    const emitted = this.getSnapshot()
    for (const listener of this.listeners) {
      try { listener(emitted) } catch { /* observer failures cannot undo a commit */ }
    }
  }

  private markDisconnected(message: string): void {
    if (this.disposed) return
    const next = cloneValue(this.snapshot)
    next.runtime = { status: 'disconnected', message }
    if (next.disk.status === 'unavailable') next.disk = { status: 'unavailable', message }
    this.publishSnapshot(next)
  }

  private schedulePoll(): void {
    if (this.disposed || !this.started || !this.sessionToken || this.pollIntervalMs <= 0) return
    if (this.pollTimer !== null) clearTimeout(this.pollTimer)
    this.pollTimer = setTimeout(() => {
      this.pollTimer = null
      void this.pollOnce()
    }, this.pollIntervalMs)
  }

  private async pollOnce(): Promise<void> {
    if (this.disposed || this.polling || !this.sessionToken) return
    this.polling = true
    const startedAt = this.snapshot
    try {
      const next = await this.fetchSnapshot(false)
      if (!this.disposed && (shouldPublishSnapshot(next, this.snapshot, startedAt)
        || (sameSnapshotRevision(next, this.snapshot) && this.snapshot.runtime.status === 'disconnected'))) this.publishSnapshot(next)
    } catch (error) {
      if (!this.disposed && sameSnapshotRevision(this.snapshot, startedAt) && error instanceof EditorStoreError && error.code === 'disconnected') {
        this.markDisconnected(error.message)
      }
    } finally {
      this.polling = false
      this.schedulePoll()
    }
  }
}

export default ApiStore
