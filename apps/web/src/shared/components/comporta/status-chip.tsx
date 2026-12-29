import type { ReactNode } from 'react'

import './comporta.css'

export type StatusTone = 'ok' | 'held' | 'blocked' | 'info' | 'neutral'

/** O texto diz a situação; a cor só reforça. */
export function StatusChip({ tone, children }: { tone: StatusTone; children: ReactNode }) {
  return <span className={`status-chip status-chip--${tone}`}>{children}</span>
}
