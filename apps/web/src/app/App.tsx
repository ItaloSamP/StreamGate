import { lazy, Suspense, type ReactNode } from 'react'
import { Navigate, Route, Routes } from 'react-router-dom'
import { Toaster } from 'sonner'

import { useAuth } from '@/features/auth/auth-context'
import { ProtectedRoute } from '@/features/auth/protected-route'
import { AppShell, NotFoundScreen } from '@/features/workspace/components/app-shell'

const AnalyticsPage = lazy(() => import('@/features/analytics/pages/AnalyticsPage').then(module => ({ default: module.AnalyticsPage })))
const AuditPage = lazy(() => import('@/features/operations/pages/AuditPage').then(module => ({ default: module.AuditPage })))
const DashboardPage = lazy(() => import('@/features/dashboard/pages/DashboardPage').then(module => ({ default: module.DashboardPage })))
const EventLogPage = lazy(() => import('@/features/operations/pages/EventLogPage').then(module => ({ default: module.EventLogPage })))
const ClickHousePage = lazy(() => import('@/features/analytics/pages/ExplorationPages').then(module => ({ default: module.ClickHousePage })))
const EtlExplorerPage = lazy(() => import('@/features/analytics/pages/ExplorationPages').then(module => ({ default: module.EtlExplorerPage })))
const JobsPage = lazy(() => import('@/features/uploads/pages/JobsPage').then(module => ({ default: module.JobsPage })))
const LandingPage = lazy(() => import('@/features/public/pages/LandingPage').then(module => ({ default: module.LandingPage })))
const AuditDetailPage = lazy(() => import('@/features/operations/pages/OperationalDetailPages').then(module => ({ default: module.AuditDetailPage })))
const DlqDetailPage = lazy(() => import('@/features/operations/pages/OperationalDetailPages').then(module => ({ default: module.DlqDetailPage })))
const JobDetailPage = lazy(() => import('@/features/operations/pages/OperationalDetailPages').then(module => ({ default: module.JobDetailPage })))
const QuarantineDetailPage = lazy(() => import('@/features/operations/pages/OperationalDetailPages').then(module => ({ default: module.QuarantineDetailPage })))
const LoginPage = lazy(() => import('@/features/auth/pages/LoginPage').then(module => ({ default: module.LoginPage })))
const NotificationsPage = lazy(() => import('@/features/operations/pages/NotificationsPage').then(module => ({ default: module.NotificationsPage })))
const OperationsPage = lazy(() => import('@/features/operations/pages/OperationsPage').then(module => ({ default: module.OperationsPage })))
const QuarantinePage = lazy(() => import('@/features/operations/pages/QuarantinePage').then(module => ({ default: module.QuarantinePage })))
const RegisterPage = lazy(() => import('@/features/auth/pages/RegisterPage').then(module => ({ default: module.RegisterPage })))
const ResetPasswordPage = lazy(() => import('@/features/auth/pages/ResetPasswordPage').then(module => ({ default: module.ResetPasswordPage })))
const SettingsPage = lazy(() => import('@/features/settings/pages/SettingsPage').then(module => ({ default: module.SettingsPage })))
const UploadPage = lazy(() => import('@/features/uploads/pages/UploadPage').then(module => ({ default: module.UploadPage })))

function SuspenseFallback() {
  return (
    <div className="flex h-screen w-full items-center justify-center">
      <p role="status" className="text-sm text-[var(--text-dim)]">Carregando…</p>
    </div>
  )
}

function UnknownRoute() {
  const { isAuthenticated } = useAuth()
  return isAuthenticated ? <ProtectedRoute><AppShell><NotFoundScreen /></AppShell></ProtectedRoute> : <Navigate to="/" replace />
}

function App() {
  const publicPage = (element: ReactNode) => <Suspense fallback={<SuspenseFallback />}>{element}</Suspense>

  return (
    <>
      <Routes>
        <Route path="/" element={publicPage(<LandingPage />)} />
        <Route path="/login" element={publicPage(<LoginPage />)} />
        <Route path="/register" element={publicPage(<RegisterPage />)} />
        <Route path="/reset-password" element={publicPage(<ResetPasswordPage />)} />
        <Route element={<ProtectedRoute><AppShell /></ProtectedRoute>}>
          <Route path="/dashboard" element={<DashboardPage />} />
          <Route path="/upload" element={<UploadPage />} />
          <Route path="/jobs" element={<JobsPage />} />
          <Route path="/jobs/:id" element={<JobDetailPage />} />
          <Route path="/analytics" element={<AnalyticsPage />} />
          <Route path="/clickhouse" element={<ClickHousePage />} />
          <Route path="/quarantine" element={<QuarantinePage />} />
          <Route path="/etl-explorer" element={<EtlExplorerPage />} />
          <Route path="/quarantine/dlq/:messageId" element={<DlqDetailPage />} />
          <Route path="/quarantine/:id" element={<QuarantineDetailPage />} />
          <Route path="/events" element={<EventLogPage />} />
          <Route path="/audit" element={<AuditPage />} />
          <Route path="/audit/:id" element={<AuditDetailPage />} />
          <Route path="/operations" element={<OperationsPage />} />
          <Route path="/notifications" element={<NotificationsPage />} />
          <Route path="/settings" element={<SettingsPage />} />
        </Route>
        <Route path="*" element={<UnknownRoute />} />
      </Routes>

      <Toaster
        closeButton
        richColors
        visibleToasts={1}
        position="top-right"
        theme="dark"
        toastOptions={{
          style: {
            background: 'var(--surface-3)',
            color: 'var(--foreground)',
            border: '1px solid var(--line-strong)',
          },
        }}
      />
    </>
  )
}

export default App
