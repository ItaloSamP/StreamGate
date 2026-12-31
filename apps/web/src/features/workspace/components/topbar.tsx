import { useEffect, useState } from 'react'
import { Link } from 'react-router-dom'

import { CommandPalette } from '@/features/workspace/components/command-palette'
import type { WorkspaceScreen } from '@/features/workspace/navigation'
import type { AuthUser } from '@/shared/lib/api/types'
import { isAdministrator } from '@/shared/lib/auth'
import { Dialog } from '@/shared/components/ui/dialog'

const roleLabels: Record<AuthUser['role'], string> = {
  owner: 'Proprietário',
  admin: 'Administrador',
  reviewer: 'Revisor',
  operator: 'Operador',
  service_account: 'Conta de serviço',
}

function unreadLabel(count: number | null) {
  if (count === null) return 'Avisos'
  if (count === 0) return 'Avisos, nenhum por ler'
  return `Avisos, ${count} ${count === 1 ? 'não lido' : 'não lidos'}`
}

type Panel = 'search' | 'about' | 'account'

export function Topbar({
  user,
  screen,
  unreadCount,
  onLogout,
}: {
  user: AuthUser
  screen?: WorkspaceScreen
  unreadCount: number | null
  onLogout: () => void
}) {
  const [panel, setPanel] = useState<Panel | null>(null)
  const dismiss = () => setPanel(null)
  const names = user.full_name.split(' ').filter(Boolean)
  const initials = names.slice(0, 2).map((name) => name[0].toUpperCase()).join('')
  const roleLabel = roleLabels[user.role]

  useEffect(() => {
    function handleKeyDown(event: KeyboardEvent) {
      if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 'k') {
        event.preventDefault()
        setPanel('search')
      }
    }

    document.addEventListener('keydown', handleKeyDown)
    return () => document.removeEventListener('keydown', handleKeyDown)
  }, [])

  return (
    <header className="sg-topbar">
      <span className="sg-wordmark">stream<span>|</span>gate</span>
      <button type="button" className="sg-pill sg-topbar-search" aria-haspopup="dialog" onClick={() => setPanel('search')}>
        Procurar uma tela<kbd>Ctrl K</kbd>
      </button>

      <div className="sg-topbar-actions">
        {screen ? (
          <button type="button" className="sg-pill sg-topbar-about" aria-label="Sobre esta tela" title="Sobre esta tela" aria-haspopup="dialog" onClick={() => setPanel('about')}>?</button>
        ) : null}
        <Link
          to="/notifications"
          className="sg-pill"
          aria-label={unreadLabel(unreadCount)}
        >
          <svg width="19" height="19" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" aria-hidden="true"><path d="M6 16V11a6 6 0 0112 0v5l2 2H4zM10 21h4" /></svg>
          {unreadCount ? <b className="sg-topbar-unread">{unreadCount > 99 ? '99+' : unreadCount}</b> : null}
        </Link>
        <Link to="/upload" className="sg-topbar-add" aria-label="Adicionar arquivos">
          <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14" /></svg>
          <span>Adicionar arquivos</span>
        </Link>
        <button
          type="button"
          data-testid="dashboard-user-menu-toggle"
          className="sg-pill sg-topbar-account"
          aria-label={`Sua conta: ${user.full_name}, ${roleLabel}`}
          aria-haspopup="dialog"
          aria-expanded={panel === 'account'}
          onClick={() => setPanel('account')}
        >
          <span className="sg-avatar" aria-hidden="true">{initials}</span>
          <span className="sg-topbar-who"><b>{names[0]}</b><span>{roleLabel}</span></span>
        </button>
      </div>

      {panel === 'search' ? <CommandPalette role={user.role} onClose={dismiss} /> : null}

      {panel === 'about' && screen ? (
        <Dialog label="Sobre esta tela" className="sg-about" onClose={dismiss}>
          {(close) => (
            <>
              <h2>{screen.label}</h2>
              <p>{screen.about.purpose}</p>
              <p><b>Como {roleLabel}:</b> {(isAdministrator(user.role) && screen.about.adminRole) || screen.about.role}</p>
              {screen.about.terms ? <p>{screen.about.terms}</p> : null}
              <button type="button" className="sg-close" onClick={close}>Fechar</button>
            </>
          )}
        </Dialog>
      ) : null}

      {panel === 'account' ? (
        <Dialog label="Sua conta" placement="menu" onClose={dismiss}>
          {(close) => (
            <>
              <div className="sg-menu-head"><b>{user.full_name}</b><span>{user.email}</span><span>{roleLabel}</span></div>
              <Link to="/settings" replace onClick={dismiss}>Configurações</Link>
              <button type="button" data-testid="dashboard-logout-action" onClick={onLogout}>Sair</button>
              <button type="button" onClick={close}>Fechar</button>
            </>
          )}
        </Dialog>
      ) : null}
    </header>
  )
}
