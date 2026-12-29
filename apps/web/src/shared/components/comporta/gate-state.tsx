import type { ReactNode } from 'react'

import { useTitleFocus } from '@/shared/hooks/use-title-focus'

import './comporta.css'

/** Estado de tela inteira: comporta fechada, o porquê e uma saída. */
export function GateState({ title, children, action }: { title: string; children: ReactNode; action: ReactNode }) {
  const titleRef = useTitleFocus()

  return (
    <section className="gate-state">
      <title>{`${title} · streamgate`}</title>
      <svg width="120" height="64" viewBox="0 0 120 64" aria-hidden="true">
        <path d="M4 32h40M76 32h40" stroke="#5E8A85" strokeWidth="3" strokeLinecap="round" strokeDasharray="2 9" />
        <rect x="55" y="4" width="10" height="56" rx="5" fill="var(--held)" />
        <path d="M48 6h24M48 58h24" stroke="var(--foreground)" strokeWidth="6" strokeLinecap="round" />
      </svg>
      <h1 ref={titleRef} tabIndex={-1} data-testid="page-title">{title}</h1>
      <p>{children}</p>
      {action}
    </section>
  )
}
