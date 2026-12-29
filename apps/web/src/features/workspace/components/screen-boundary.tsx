import { Component, type ReactNode } from 'react'

import { GateState } from '@/shared/components/comporta/gate-state'
import { Button } from '@/shared/components/ui/button'

/** Uma tela que quebra não derruba a moldura. Use com `key` por rota para tentar de novo ao navegar. */
export class ScreenBoundary extends Component<{ children: ReactNode }, { failed: boolean }> {
  state = { failed: false }

  static getDerivedStateFromError() {
    return { failed: true }
  }

  render() {
    if (!this.state.failed) return this.props.children

    return (
      <GateState title="Esta tela não abriu." action={<Button onClick={() => window.location.reload()}>Tentar de novo</Button>}>
        Os seus dados não foram alterados. Se continuar, avise um Administrador.
      </GateState>
    )
  }
}
