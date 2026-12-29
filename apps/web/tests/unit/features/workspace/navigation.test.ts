import { describe, expect, it } from 'vitest'

import { screenFor, screensOf, searchScreens, workspaceAreas } from '@/features/workspace/navigation'

const labels = (query: string, role: 'admin' | 'operator' = 'admin') => searchScreens(query, role).map((screen) => screen.label)

describe('workspace navigation', () => {
  it('resolves detail routes to their screen without matching look-alike paths', () => {
    expect(screenFor('/jobs/job_1')?.route).toBe('/jobs')
    expect(screenFor('/quarantine/dlq/0')?.route).toBe('/quarantine')
    expect(screenFor('/jobsite')).toBeUndefined()
  })

  it('hides admin screens from operators and sends them to the first one they can open', () => {
    expect(screensOf('gestao', 'operator').map((screen) => screen.route)).toEqual(['/settings'])
    expect(screensOf('gestao', 'admin').map((screen) => screen.route)).toEqual(['/audit', '/settings'])
    expect(labels('auditoria', 'operator')).toEqual([])
  })

  it('leaves no area without a screen for any role', () => {
    for (const area of workspaceAreas) expect(screensOf(area.id, 'operator').length).toBeGreaterThan(0)
  })

  it('finds screens without accents, by old name, and by label first', () => {
    expect(labels('analises')[0]).toBe('Análises')
    expect(labels('etl')).toEqual(['Percurso'])
    expect(labels('avisos')).toEqual(['Avisos'])
    expect(labels('inexistente')).toEqual([])
  })
})
