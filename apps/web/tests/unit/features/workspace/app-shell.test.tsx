import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { BrowserRouter, Route, Routes } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'

import { AuthProvider } from '@/features/auth/auth-context'
import { WorkspacePageFrame } from '@/features/dashboard/components/workspace-page-frame'
import { AppShell } from '@/features/workspace/components/app-shell'
import { refreshShellCounts } from '@/features/workspace/shell-counts'
import { createStoredAuthSession, storeAuthSession } from '@/shared/lib/auth'

const user = { id: 'user_1', email: 'ana@example.com', full_name: 'Ana Costa', status: 'active' as const }

let unread = 1

function renderShell(path: string, role: 'owner' | 'admin' | 'reviewer' | 'operator', unavailable = false) {
  window.history.pushState(null, '', path)
  const session = { id: 'sess_1', token_type: 'Bearer', access_token: 'token_test', expires_at: '2099-01-01T00:00:00Z' }
  storeAuthSession(createStoredAuthSession({ remember: true, user: { ...user, role }, session }))

  global.fetch = vi.fn().mockImplementation((input: RequestInfo | URL) => {
    const url = String(input)
    const isCount = url.includes('/notifications') || url.includes('/quarantine')
    if (isCount && unavailable) return Promise.reject(new TypeError('offline'))
    const data = url.includes('/auth/me') ? { user: { ...user, role }, session } : []
    const meta = { pagination: { page: 1, per_page: 1, total_count: url.includes('/quarantine') ? 3 : unread, total_pages: 1 } }
    return Promise.resolve({ ok: true, status: 200, headers: new Headers({ 'content-type': 'application/json' }), json: async () => ({ data, meta }) } as Response)
  }) as typeof fetch

  return render(
    <AuthProvider>
      <BrowserRouter>
        <Routes>
          <Route element={<AppShell />}>
            <Route path="/dashboard" element={<WorkspacePageFrame pathname="/dashboard">painel</WorkspacePageFrame>} />
            <Route path="/jobs" element={<WorkspacePageFrame pathname="/jobs">lista</WorkspacePageFrame>} />
            <Route path="/audit" element={<p>trilha secreta</p>} />
            <Route path="/events" element={<Broken />} />
          </Route>
        </Routes>
      </BrowserRouter>
    </AuthProvider>,
  )
}

function Broken(): never {
  throw new Error('quebrou')
}

describe('AppShell', () => {
  beforeEach(() => {
    window.localStorage.clear()
    window.sessionStorage.clear()
    unread = 1
  })

  it('marks the current area and section and shows the counts in words', async () => {
    renderShell('/jobs', 'operator')

    const rail = screen.getByRole('navigation', { name: 'Principal' })
    expect(within(rail).getByRole('link', { name: 'Operação' })).toHaveAttribute('aria-current', 'page')
    expect(await within(rail).findByRole('link', { name: 'Retidos, 3 registros em quarentena nos últimos 7 dias, incluindo resolvidos' })).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Avisos, 1 não lido' })).toBeInTheDocument()

    const section = screen.getByRole('navigation', { name: 'Seção' })
    expect(within(section).getAllByRole('link').map((link) => link.textContent)).toEqual(['Processamentos', 'Eventos'])
  })

  it('does not claim zero when the counts are unavailable', async () => {
    renderShell('/jobs', 'operator', true)

    await waitFor(() => expect(vi.mocked(global.fetch).mock.calls.some(([url]) => String(url).includes('/notifications'))).toBe(true))
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 20)) })
    expect(screen.getByRole('link', { name: 'Avisos' })).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Retidos' })).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'Processamentos' })).toBeInTheDocument()
  })

  it('updates the counts after an action changes them', async () => {
    renderShell('/jobs', 'operator')
    expect(await screen.findByRole('link', { name: 'Avisos, 1 não lido' })).toBeInTheDocument()

    unread = 0
    act(() => refreshShellCounts())

    expect(await screen.findByRole('link', { name: 'Avisos, nenhum por ler' })).toBeInTheDocument()
  })

  it('closes the open dialog on Back and only then leaves the screen', async () => {
    renderShell('/dashboard', 'operator')
    fireEvent.click(screen.getByRole('link', { name: 'Operação' }))
    expect(await screen.findByRole('heading', { name: 'Processamentos' })).toBeInTheDocument()

    fireEvent.click(screen.getByRole('button', { name: 'Sobre esta tela' }))
    expect(screen.getByRole('dialog')).toBeInTheDocument()

    window.history.back()
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument())
    expect(screen.getByRole('heading', { name: 'Processamentos' })).toBeInTheDocument()

    window.history.back()
    expect(await screen.findByRole('heading', { name: 'Início' })).toBeInTheDocument()
  })

  it('leaves no dead Back step after closing a dialog or navigating from it', async () => {
    renderShell('/dashboard', 'operator')

    fireEvent.click(screen.getByRole('button', { name: /^Sua conta/ }))
    fireEvent.click(screen.getByRole('button', { name: 'Fechar' }))
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument())
    expect(window.history.state?.dialog).toBeUndefined()

    fireEvent.keyDown(document, { key: 'k', ctrlKey: true })
    fireEvent.click(screen.getByRole('option', { name: /Processamentos/ }))
    expect(await screen.findByRole('heading', { name: 'Processamentos' })).toBeInTheDocument()

    window.history.back()
    expect(await screen.findByRole('heading', { name: 'Início' })).toBeInTheDocument()
  })

  it('does not mount an admin screen for an operator', () => {
    renderShell('/audit', 'operator')

    expect(screen.getByRole('heading', { name: 'Você não tem acesso a esta tela.' })).toBeInTheDocument()
    expect(screen.queryByText('trilha secreta')).not.toBeInTheDocument()
  })

  it('recognizes the owner and opens the admin screens', () => {
    renderShell('/audit', 'owner')

    expect(screen.getByRole('button', { name: 'Sua conta: Ana Costa, Proprietário' })).toBeInTheDocument()
    expect(screen.getByText('trilha secreta')).toBeInTheDocument()
  })

  it('recognizes the reviewer and keeps the admin screens closed', () => {
    renderShell('/audit', 'reviewer')

    expect(screen.getByRole('button', { name: 'Sua conta: Ana Costa, Revisor' })).toBeInTheDocument()
    expect(screen.queryByText('trilha secreta')).not.toBeInTheDocument()
  })

  it('opens the search with Ctrl K, goes to the first match and focuses the new title', async () => {
    renderShell('/dashboard', 'operator')
    expect(screen.getByRole('heading', { name: 'Início' })).not.toHaveFocus()

    fireEvent.keyDown(document, { key: 'k', ctrlKey: true })
    const field = screen.getByRole('combobox')
    fireEvent.change(field, { target: { value: 'jobs' } })
    fireEvent.keyDown(field, { key: 'Enter' })

    await waitFor(() => expect(screen.getByRole('heading', { name: 'Processamentos' })).toHaveFocus())
    expect(screen.queryByRole('combobox')).not.toBeInTheDocument()
  })

  it('keeps the menu when a screen breaks', () => {
    const consoleError = vi.spyOn(console, 'error').mockImplementation(() => undefined)
    renderShell('/events', 'operator')

    expect(screen.getByRole('heading', { name: 'Esta tela não abriu.' })).toBeInTheDocument()
    expect(screen.getByRole('navigation', { name: 'Principal' })).toBeInTheDocument()
    consoleError.mockRestore()
  })
})
