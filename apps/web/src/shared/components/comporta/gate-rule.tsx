import './comporta.css'

export type GateStepState = 'passed' | 'warning' | 'held' | 'blocked' | 'running' | 'pending'

export type GateStep = {
  name: string
  info?: string
  state: GateStepState
  onSelect?: () => void
}

const stateText: Record<GateStepState, string> = {
  passed: 'passou',
  warning: 'passou com aviso',
  held: 'parou aqui',
  blocked: 'barrado aqui',
  running: 'em andamento',
  pending: 'não chegou aqui',
}

/** A régua da comporta: um portão por etapa. Aberto deixa passar; fechado, o arquivo fica apoiado nele. */
export function GateRule({ steps, label = 'Caminho do arquivo pela comporta' }: { steps: GateStep[]; label?: string }) {
  return (
    <div className="gate-rule">
      <ol aria-label={label}>
        {steps.map((step) => {
          const className = `gate-step gate-step--${step.state}`
          const body = (
            <>
              <span className="gate-channel" aria-hidden="true">
                <span className="gate-in" />
                <span className="gate-out" />
                <span className="gate-doors"><i /><i /></span>
                {step.state === 'held' || step.state === 'blocked' || step.state === 'running' ? <span className="gate-file" /> : null}
              </span>
              <span className="gate-text">
                <b>{step.name}</b>
                {step.info ? <small>{step.info}</small> : null}
                <span className="sr-only">, {stateText[step.state]}</span>
              </span>
            </>
          )

          return (
            <li key={step.name}>
              {step.onSelect
                ? <button type="button" className={className} onClick={step.onSelect}>{body}</button>
                : <div className={className}>{body}</div>}
            </li>
          )
        })}
      </ol>
    </div>
  )
}
