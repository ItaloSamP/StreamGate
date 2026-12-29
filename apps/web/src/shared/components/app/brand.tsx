import type { ReactNode } from 'react'
import { CircleDot } from 'lucide-react'

import { cn } from '@/shared/lib/utils'

export function StreamGateMark() {
  return (
    <svg aria-hidden="true" width="44" height="44" viewBox="0 0 44 44" fill="none">
      <rect width="44" height="44" rx="13" fill="var(--released)" />
      <g fill="var(--ink-deep)">
        <path d="M20 9L11 13v18l9 4z" />
        <path d="M24 9l9 4v18l-9 4z" />
      </g>
      <g stroke="var(--ink-deep)" strokeWidth="3" strokeLinecap="round">
        <path d="M5 22h12" />
        <path d="M27 22h12" strokeDasharray="1 5" />
      </g>
    </svg>
  )
}

export function SectionLabel({ children }: { children: ReactNode }) {
  return (
    <div className="inline-flex items-center gap-2 text-[13px] text-[var(--text-faint)]">
      <CircleDot className="size-3 text-[var(--signal-teal)]" />
      {children}
    </div>
  )
}

export function ShellPanel({
  children,
  className,
}: {
  children: ReactNode
  className?: string
}) {
  return <div className={cn('panel-shell overflow-hidden', className)}>{children}</div>
}
