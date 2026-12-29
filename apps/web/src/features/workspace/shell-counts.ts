import { useEffect, useState } from 'react'

import { streamgateApi } from '@/shared/lib/streamgate-api'

const CHANGED = 'streamgate:shell-counts-changed'

/** Chame depois de uma ação que muda avisos ou quarentena, para a moldura não mostrar número velho. */
export function refreshShellCounts() {
  window.dispatchEvent(new Event(CHANGED))
}

/** `null` é "não sei" (carregando ou falhou), diferente de zero. */
export type ShellCounts = { unread: number | null; quarantine: number | null }

export function useShellCounts(pathname: string) {
  const [counts, setCounts] = useState<ShellCounts>({ unread: null, quarantine: null })

  useEffect(() => {
    let latest = 0

    async function load() {
      const request = ++latest
      const [unread, quarantine] = await Promise.allSettled([
        streamgateApi.listNotifications({ status: 'unread' }),
        streamgateApi.listQuarantine({ page: 1, per_page: 1 }),
      ])
      if (request !== latest) return
      setCounts({
        unread: unread.status === 'fulfilled' ? unread.value.meta?.pagination?.total_count ?? unread.value.data.length : null,
        quarantine: quarantine.status === 'fulfilled' ? quarantine.value.meta?.pagination?.total_count ?? quarantine.value.data.length : null,
      })
    }

    void load()
    window.addEventListener(CHANGED, load)

    return () => {
      latest = -1
      window.removeEventListener(CHANGED, load)
    }
  }, [pathname])

  return counts
}
