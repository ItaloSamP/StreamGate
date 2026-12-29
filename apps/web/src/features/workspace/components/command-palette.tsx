import { useState, type KeyboardEvent } from 'react'
import { Link, useNavigate } from 'react-router-dom'

import { searchScreens, workspaceAreas, type WorkspaceRole } from '@/features/workspace/navigation'
import { Dialog } from '@/shared/components/ui/dialog'

export function CommandPalette({ role, onClose }: { role: WorkspaceRole; onClose: () => void }) {
  const navigate = useNavigate()
  const [query, setQuery] = useState('')
  const [active, setActive] = useState(0)
  const results = searchScreens(query, role)

  function handleKeyDown(event: KeyboardEvent<HTMLInputElement>) {
    if (event.key === 'Enter') {
      event.preventDefault()
      const target = results[active]
      if (!target) return
      onClose()
      navigate(target.route, { replace: true })
    } else if ((event.key === 'ArrowDown' || event.key === 'ArrowUp') && results.length) {
      event.preventDefault()
      const step = event.key === 'ArrowDown' ? 1 : -1
      setActive((current) => (current + step + results.length) % results.length)
    }
  }

  return (
    <Dialog label="Procurar uma tela" placement="top" onClose={onClose}>
      {(close) => (
        <>
          <div className="sg-palette-field">
            <input
              autoFocus
              role="combobox"
              aria-label="O que você procura"
              aria-expanded="true"
              aria-controls="sg-palette-results"
              aria-activedescendant={results[active] ? `sg-palette-${active}` : undefined}
              autoComplete="off"
              placeholder="Nome da tela"
              value={query}
              onChange={(event) => {
                setQuery(event.target.value)
                setActive(0)
              }}
              onKeyDown={handleKeyDown}
            />
            <button type="button" aria-label="Fechar a busca" onClick={close}>Esc</button>
          </div>
          <div id="sg-palette-results" role="listbox" aria-label="Telas" className="sg-palette-results">
            {results.map((screen, index) => (
              <Link
                key={screen.route}
                id={`sg-palette-${index}`}
                role="option"
                aria-selected={index === active}
                tabIndex={-1}
                to={screen.route}
                replace
                onClick={onClose}
              >
                <span>{screen.label}</span>
                <span>{workspaceAreas.find((area) => area.id === screen.area)?.label}</span>
              </Link>
            ))}
          </div>
          {results.length ? null : <p role="status">Nada encontrado para “{query}”. Tente o nome de uma tela.</p>}
        </>
      )}
    </Dialog>
  )
}
