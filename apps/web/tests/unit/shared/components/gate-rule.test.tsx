import { fireEvent, render, screen } from '@testing-library/react'
import { expect, it, vi } from 'vitest'

import { GateRule } from '@/shared/components/comporta/gate-rule'

it('says each state in words and only makes selectable steps buttons', () => {
  const onSelect = vi.fn()
  render(
    <GateRule
      steps={[
        { name: 'Chegou', info: '14:02', state: 'passed' },
        { name: 'Regras', info: 'retido', state: 'held', onSelect },
        { name: 'Disponível', state: 'pending' },
      ]}
    />,
  )

  expect(screen.getAllByRole('listitem').map((item) => item.textContent)).toEqual([
    'Chegou14:02, passou',
    'Regrasretido, parou aqui',
    'Disponível, não chegou aqui',
  ])
  fireEvent.click(screen.getByRole('button'))
  expect(onSelect).toHaveBeenCalledOnce()
})
