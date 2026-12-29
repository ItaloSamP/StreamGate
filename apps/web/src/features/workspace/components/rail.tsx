import { useState } from 'react'
import { Link } from 'react-router-dom'

import { screensOf, workspaceAreas, type AreaId, type WorkspaceRole } from '@/features/workspace/navigation'
import { StreamGateMark } from '@/shared/components/app/brand'
import { Dialog } from '@/shared/components/ui/dialog'

const PHONE_AREAS = 4

// A API ainda não filtra só os abertos: o texto diz exatamente o que o número conta.
function quarantineText(count: number) {
  return `${count} ${count === 1 ? 'registro' : 'registros'} em quarentena nos últimos 7 dias, incluindo resolvidos`
}

export function Rail({
  role,
  currentArea,
  quarantineCount,
}: {
  role: WorkspaceRole
  currentArea?: AreaId
  quarantineCount: number | null
}) {
  const [moreOpen, setMoreOpen] = useState(false)
  const areas = workspaceAreas
    .map((area) => ({ ...area, href: screensOf(area.id, role)[0]?.route }))
    .filter((area) => area.href)
  const overflow = areas.slice(PHONE_AREAS)

  return (
    <>
      <nav className="sg-rail" aria-label="Principal">
        <Link className="sg-rail-logo" to="/dashboard" aria-label="streamgate, ir ao Início">
          <StreamGateMark />
        </Link>
        {areas.map((area, index) => {
          const count = area.id === 'retidos' ? quarantineCount : 0
          return (
            <Link
              key={area.id}
              to={area.href}
              className={`sg-rail-item ${index >= PHONE_AREAS ? 'sg-rail-item--desk' : ''}`}
              aria-current={area.id === currentArea ? 'page' : undefined}
              aria-label={count ? `${area.label}, ${quarantineText(count)}` : undefined}
              title={count ? quarantineText(count) : undefined}
            >
              <svg width="21" height="21" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
                <path d={area.icon} />
              </svg>
              <span>{area.label}</span>
              {count ? <span className="sg-rail-count" aria-hidden="true">{count > 99 ? '99+' : count}</span> : null}
            </Link>
          )
        })}
        <button
          type="button"
          className="sg-rail-item sg-rail-more"
          aria-haspopup="dialog"
          aria-expanded={moreOpen}
          aria-current={overflow.some((area) => area.id === currentArea) ? 'true' : undefined}
          onClick={() => setMoreOpen(true)}
        >
          <svg width="21" height="21" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.4" strokeLinecap="round" aria-hidden="true">
            <path d="M5 12h.01M12 12h.01M19 12h.01" />
          </svg>
          <span>Mais</span>
        </button>
      </nav>

      {moreOpen ? (
        <Dialog label="Mais áreas" placement="sheet" onClose={() => setMoreOpen(false)}>
          {(close) => (
            <>
              {overflow.map((area) => (
                <Link key={area.id} to={area.href} replace onClick={() => setMoreOpen(false)}>{area.label}</Link>
              ))}
              <button type="button" onClick={close}>Fechar</button>
            </>
          )}
        </Dialog>
      ) : null}
    </>
  )
}
