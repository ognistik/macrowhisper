import { useEffect, useState } from 'react'

export type RegexCheck = (pattern: string) => Promise<{ valid: boolean }>
export type RegexFeedback = { kind: 'invalid' | 'unverified'; message: string }
type RegexResult = 'valid' | 'invalid' | 'unverified'

function browserCannotParse(pattern: string): boolean {
  try {
    new RegExp(pattern)
    return false
  } catch {
    return true
  }
}

/** A browser parse failure is uncertainty, never proof of an Apple regex error. */
export function useRegexValidation(patterns: string[], check?: RegexCheck) {
  const [results, setResults] = useState<Map<string, RegexResult>>(() => new Map())
  const patternsKey = JSON.stringify([...new Set(patterns.filter(Boolean))])

  useEffect(() => {
    if (!check) return
    const pending = (JSON.parse(patternsKey) as string[]).filter((pattern) => !results.has(pattern))
    if (pending.length === 0) return
    let current = true
    const timer = setTimeout(() => {
      void Promise.all(pending.map(async (pattern) => {
        try {
          return { pattern, result: (await check(pattern)).valid ? 'valid' : 'invalid' } as const
        } catch {
          return { pattern, result: 'unverified' } as const
        }
      })).then((checked) => {
        if (!current) return
        setResults((previous) => {
          const next = new Map(previous)
          for (const { pattern, result } of checked) next.set(pattern, result)
          return next
        })
      })
    }, 250)
    return () => { current = false; clearTimeout(timer) }
  }, [patternsKey, check, results])

  return (pattern: string, browserWarning?: (pattern: string) => string | null): RegexFeedback | null => {
    if (!pattern) return null
    const result = results.get(pattern)
    if (result === 'invalid') {
      return { kind: 'invalid', message: 'Macrowhisper cannot parse this pattern. Check its brackets, groups, and escapes.' }
    }
    if (result === 'valid') return null
    if ((result === 'unverified' || !check) && (browserWarning ? browserWarning(pattern) !== null : browserCannotParse(pattern))) {
      return { kind: 'unverified', message: 'This pattern could not be checked here. Macrowhisper uses Apple regular expressions.' }
    }
    return null
  }
}
