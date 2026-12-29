import * as React from 'react'

import { cn } from '@/shared/lib/utils'

export type InputProps = React.InputHTMLAttributes<HTMLInputElement> & {
  invalid?: boolean
}

export const Input = React.forwardRef<HTMLInputElement, InputProps>(
  ({ className, invalid = false, type = 'text', ...props }, ref) => (
    <input
      ref={ref}
      type={type}
      className={cn(
        'input-shell',
        invalid && 'border-[var(--blocked)]',
        className,
      )}
      aria-invalid={invalid || undefined}
      {...props}
    />
  ),
)

Input.displayName = 'Input'
