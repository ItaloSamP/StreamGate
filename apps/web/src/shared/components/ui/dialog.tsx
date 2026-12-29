import { useEffect, useEffectEvent, useLayoutEffect, useRef, useState, type ReactNode } from 'react'

import { cn } from '@/shared/lib/utils'

function onDialogEntry() {
  return Boolean(window.history.state?.dialog)
}

/**
 * <dialog> nativo: prende o foco e o devolve a quem abriu. Monte para abrir, desmonte para fechar.
 *
 * Aberto, ocupa uma entrada do histórico: Voltar fecha o diálogo em vez de sair da tela.
 * Por isso, dentro dele, feche com o `close` recebido e navegue com `replace`.
 */
export function Dialog({
  label,
  placement = 'center',
  className,
  onClose,
  children,
}: {
  label: string
  placement?: 'center' | 'top' | 'menu' | 'sheet'
  className?: string
  onClose: () => void
  children: (close: () => void) => ReactNode
}) {
  const ref = useRef<HTMLDialogElement>(null)
  const [closing, setClosing] = useState(false)
  const handleBack = useEffectEvent(onClose)

  useLayoutEffect(() => {
    const dialog = ref.current
    dialog?.showModal()
    return () => dialog?.close()
  }, [])

  useEffect(() => {
    // O estado do roteador é preservado: para ele, continua sendo a mesma tela.
    if (!onDialogEntry()) window.history.pushState({ ...window.history.state, dialog: true }, '')

    const handlePopState = () => handleBack()
    window.addEventListener('popstate', handlePopState)
    return () => window.removeEventListener('popstate', handlePopState)
  }, [])

  function close() {
    if (closing) return
    setClosing(true)
    window.history.back()
  }

  return (
    <dialog
      ref={ref}
      aria-label={label}
      className={`sg-dialog sg-dialog--${placement}`}
      onCancel={(event) => {
        event.preventDefault()
        close()
      }}
      onClose={() => {
        // O navegador pode fechar sozinho no segundo Esc: o histórico e o estado acompanham.
        if (ref.current && !ref.current.open) close()
      }}
      onClick={(event) => {
        if (event.target === event.currentTarget) close()
      }}
    >
      <div className={cn('sg-dialog-body', className)}>{children(close)}</div>
    </dialog>
  )
}
