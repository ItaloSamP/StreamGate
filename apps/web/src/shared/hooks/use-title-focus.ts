import { useEffect, useRef } from 'react'
import { useLocation } from 'react-router-dom'

/** Depois de navegar, o foco vai ao título. Ao abrir direto, a primeira parada continua sendo "Pular para o conteúdo". */
export function useTitleFocus() {
  const { key, pathname } = useLocation()
  const titleRef = useRef<HTMLHeadingElement>(null)
  const seenPath = useRef(key === 'default' ? pathname : null)

  useEffect(() => {
    if (seenPath.current === pathname) return
    seenPath.current = pathname
    titleRef.current?.focus()
  }, [pathname])

  return titleRef
}
