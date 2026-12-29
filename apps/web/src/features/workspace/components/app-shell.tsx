import { Suspense, useRef, type ReactNode } from 'react'
import { Link, Outlet, useLocation, useNavigate } from 'react-router-dom'

import '@/features/workspace/shell.css'

import { useAuth } from '@/features/auth/auth-context'
import { Rail } from '@/features/workspace/components/rail'
import { ScreenBoundary } from '@/features/workspace/components/screen-boundary'
import { Topbar } from '@/features/workspace/components/topbar'
import { canOpen, screenFor, screensOf } from '@/features/workspace/navigation'
import { useShellCounts } from '@/features/workspace/shell-counts'
import { GateState } from '@/shared/components/comporta/gate-state'
import { Button } from '@/shared/components/ui/button'
import { showSingletonToast } from '@/shared/lib/toast'

export function AppShell({ children = <Outlet /> }: { children?: ReactNode }) {
  const { pathname } = useLocation()
  const navigate = useNavigate()
  const { session, logout } = useAuth()
  const mainRef = useRef<HTMLElement>(null)
  const counts = useShellCounts(pathname)

  if (!session) return null

  const { user } = session
  const screen = screenFor(pathname)
  const allowed = !screen || canOpen(screen, user.role)
  const tabs = screen ? screensOf(screen.area, user.role) : []

  async function handleLogout() {
    await logout()
    showSingletonToast('info', 'Sessão encerrada.')
    navigate('/', { replace: true })
  }

  return (
    <div className="sg-shell">
      <a
        className="sg-skip"
        href="#conteudo"
        onClick={(event) => {
          event.preventDefault()
          mainRef.current?.focus()
        }}
      >
        Pular para o conteúdo
      </a>
      <Rail role={user.role} currentArea={screen?.area} quarantineCount={counts.quarantine} />
      <div className="sg-column">
        <Topbar user={user} screen={screen} unreadCount={counts.unread} onLogout={handleLogout} />
        <main id="conteudo" ref={mainRef} tabIndex={-1} className="sg-main">
          {tabs.length > 1 && tabs.some((tab) => tab === screen) ? (
            <nav className="sg-tabs" aria-label="Seção">
              {tabs.map((tab) => (
                <Link key={tab.route} to={tab.route} aria-current={tab === screen ? 'page' : undefined}>{tab.label}</Link>
              ))}
            </nav>
          ) : null}
          {allowed ? (
            <ScreenBoundary key={pathname}>
              <Suspense fallback={<p role="status" className="sg-loading">Carregando…</p>}>{children}</Suspense>
            </ScreenBoundary>
          ) : (
            <GateState title="Você não tem acesso a esta tela." action={<Button asChild><Link to="/dashboard">Voltar ao Início</Link></Button>}>
              {screen?.label} é aberta só a Administradores. Se precisa dela, peça a um deles.
            </GateState>
          )}
        </main>
      </div>
    </div>
  )
}

export function NotFoundScreen() {
  return (
    <GateState title="Não encontramos esta página." action={<Button asChild><Link to="/dashboard">Voltar ao Início</Link></Button>}>
      O endereço pode estar incompleto ou ter mudado.
    </GateState>
  )
}
