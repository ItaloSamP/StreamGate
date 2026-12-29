import type { ReactNode } from 'react'

import '@/features/dashboard/components/dashboard-surface.css'

import { screenFor, type WorkspaceRoute } from '@/features/workspace/navigation'
import { useTitleFocus } from '@/shared/hooks/use-title-focus'

export function WorkspacePageFrame({
  pathname,
  title = screenFor(pathname)?.label,
  children,
  alertStrip,
}: {
  pathname: WorkspaceRoute
  title?: string
  children: ReactNode
  alertStrip?: ReactNode
}) {
  const titleRef = useTitleFocus()

  return (
    <>
      <title>{`${title} · streamgate`}</title>
      <h1 ref={titleRef} tabIndex={-1} data-testid="page-title" className="sg-page-title">{title}</h1>
      {alertStrip}
      {children}
    </>
  )
}
