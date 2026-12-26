import type { ConfigSnapshot } from '../model/types'

// Mirrors the v3 persistence spelling in AppConfiguration.swift. Static
// script and URL text stays literal. Only complete replacement operands change.
function escapedAt(value: string, index: number): boolean {
  let count = 0
  while (index > 0 && value[--index] === '\\') count += 1
  return count % 2 !== 0
}

function validHead(head: string): boolean {
  let remaining = head.replace(/^(json:|raw:)/, '')
  if (/^(json:|raw:)/.test(remaining) || (/^xml:/i.test(remaining) && !remaining.startsWith('xml:'))) return false
  if (remaining.startsWith('xml:')) {
    const tag = /^xml:[A-Za-z0-9_]+/.exec(remaining)
    if (!tag) return false
    remaining = remaining.slice(tag[0].length)
    return remaining.startsWith('::') ? remaining.slice(2).trim() !== '' : remaining === ''
  }
  const key = /^[\p{L}\p{N}_.]+/u.exec(remaining)
  if (!key) return false
  remaining = remaining.slice(key[0].length)
  if (remaining.startsWith(':') && !remaining.startsWith('::')) {
    const transform = remaining.indexOf('::')
    if (transform < 0) return true
    remaining = remaining.slice(transform)
  }
  return remaining === '' || remaining.startsWith('::')
}

function rewriteContent(content: string): string {
  const parts: string[] = []
  let start = 0
  for (let index = 0; index + 1 < content.length; index += 1) {
    if (content[index] === '|' && content[index + 1] === '|' && !escapedAt(content, index)) {
      parts.push(content.slice(start, index))
      start = index + 2
      index += 1
    }
  }
  if (parts.length === 0) return content
  parts.push(content.slice(start))
  if (parts.length < 3 || !validHead(parts[0])) return content
  if (/^(?:(?:json|raw):)?xml:/.test(parts[0]) && parts.length % 2 === 0) return content
  for (let index = 2; index < parts.length; index += 2) {
    parts[index] = parts[index].replace(/(\\*)\n/g, (_match, slashes: string) => '\\'.repeat(slashes.length * 2 + 1) + 'n')
  }
  return parts.join('||')
}

export function canonicalizeReplacementNewlines(action: string): string {
  let output = ''
  let cursor = 0
  while (cursor < action.length) {
    if (action.slice(cursor, cursor + 2) !== '{{' || escapedAt(action, cursor)) {
      output += action[cursor++]
      continue
    }
    let close = cursor + 2
    while (close + 1 < action.length) {
      if (action.slice(close, close + 2) === '}}' && !escapedAt(action, close)) {
        if (action[close + 2] === '}') {
          close += 1
          continue
        }
        break
      }
      close += 1
    }
    if (close + 1 >= action.length || action.slice(close, close + 2) !== '}}') {
      output += action[cursor++]
      continue
    }
    output += '{{' + rewriteContent(action.slice(cursor + 2, close)) + '}}'
    cursor = close + 2
  }
  return output
}

/** Apply only after a successful fixture transaction, as the daemon does on save. */
export function canonicalizeChangedReplacements(candidate: ConfigSnapshot, original: ConfigSnapshot): void {
  for (const group of ['urls', 'shortcuts', 'scriptsShell', 'scriptsAS'] as const) {
    for (const [name, action] of Object.entries(candidate[group])) {
      const previous = Object.prototype.hasOwnProperty.call(original[group], name) ? original[group][name] : undefined
      if (action.action === previous?.action) continue
      action.action = canonicalizeReplacementNewlines(action.action)
    }
  }
}
