import type { AuthUser } from '@/shared/lib/api/types'
import { isAdministrator } from '@/shared/lib/auth'

export type WorkspaceRole = AuthUser['role']

export type WorkspaceRoute =
  | '/dashboard'
  | '/quarantine'
  | '/upload'
  | '/etl-explorer'
  | '/analytics'
  | '/clickhouse'
  | '/jobs'
  | '/events'
  | '/operations'
  | '/audit'
  | '/settings'
  | '/notifications'

export type AreaId = 'inicio' | 'retidos' | 'arquivos' | 'analises' | 'operacao' | 'gestao'

export type WorkspaceScreen = {
  route: WorkspaceRoute
  label: string
  area: AreaId
  adminOnly?: boolean
  /** Outros nomes pelos quais a tela é procurada, inclusive os da v1. */
  keywords: string
  about: {
    purpose: string
    role: string
    adminRole?: string
    terms?: string
  }
}

export type WorkspaceArea = { id: AreaId; label: string; icon: string }

export const workspaceAreas: WorkspaceArea[] = [
  { id: 'inicio', label: 'Início', icon: 'M3 12h6M15 12h6M9 5v14M15 5v14' },
  { id: 'retidos', label: 'Retidos', icon: 'M12 3l8 4v5c0 5-4 8-8 9-4-1-8-4-8-9V7z' },
  { id: 'arquivos', label: 'Arquivos', icon: 'M12 4v11M7 10l5 5 5-5M4 20h16' },
  { id: 'analises', label: 'Análises', icon: 'M4 20V10M10 20V4M16 20v-7M21 20H3' },
  { id: 'operacao', label: 'Operação', icon: 'M4 6h10l6 6-6 6H4' },
  { id: 'gestao', label: 'Gestão', icon: 'M8 11V8a4 4 0 018 0v3M5 11h14v10H5z' },
]

/** A ordem é a das abas dentro de cada área; a primeira visível é o destino do menu. */
export const workspaceScreens: WorkspaceScreen[] = [
  {
    route: '/dashboard',
    label: 'Início',
    area: 'inicio',
    keywords: 'dashboard painel visao geral',
    about: {
      purpose: 'Mostra o que está entrando agora e o que precisa de atenção.',
      role: 'Você acompanha os seus arquivos e envia novos.',
      adminRole: 'Você acompanha a organização e trata os alertas.',
    },
  },
  {
    route: '/quarantine',
    label: 'Quarentena',
    area: 'retidos',
    keywords: 'retidos registros dlq fila de falhas',
    about: {
      purpose: 'Reúne os registros que não seguiram e o motivo de cada um.',
      role: 'Você vê os registros e o motivo.',
      adminRole: 'Você vê os registros e a fila de falhas.',
      terms: 'Registro em quarentena: linha separada por não cumprir as regras; o resto do arquivo segue.',
    },
  },
  {
    route: '/upload',
    label: 'Enviar',
    area: 'arquivos',
    keywords: 'upload adicionar arquivos link publico conector importar',
    about: {
      purpose: 'Envia arquivos do seu computador ou de um link público.',
      role: 'Você envia e acompanha a conferência.',
      adminRole: 'Você envia, importa por conector e acompanha a conferência.',
    },
  },
  {
    route: '/etl-explorer',
    label: 'Percurso',
    area: 'arquivos',
    keywords: 'etl explorer lineage linhagem',
    about: {
      purpose: 'Conta o caminho de um arquivo, da chegada ao resultado.',
      role: 'Você escolhe um processamento e vê cada etapa.',
    },
  },
  {
    route: '/analytics',
    label: 'Análises',
    area: 'analises',
    keywords: 'analytics volume metricas',
    about: {
      purpose: 'Resume volume e resultado dos processamentos por período.',
      role: 'Você acompanha tendências e filtra por período.',
    },
  },
  {
    route: '/clickhouse',
    label: 'Base analítica',
    area: 'analises',
    keywords: 'clickhouse warehouse atraso',
    about: {
      purpose: 'Mostra se a base de análise está em dia e de onde vêm os números.',
      role: 'Você confere a fonte e o atraso antes de confiar no número.',
      terms: 'Atraso: tempo entre o último evento e a sua chegada à base analítica.',
    },
  },
  {
    route: '/jobs',
    label: 'Processamentos',
    area: 'operacao',
    keywords: 'jobs execucoes fila',
    about: {
      purpose: 'Lista cada processamento e a situação dele.',
      role: 'Você acompanha e abre o detalhe do que falhou.',
    },
  },
  {
    route: '/events',
    label: 'Eventos',
    area: 'operacao',
    keywords: 'event log logs',
    about: {
      purpose: 'Mostra, em ordem de tempo, o que o sistema registrou.',
      role: 'Você filtra e segue um arquivo pelo identificador de rastreio.',
      terms: 'trace_id: identificador que liga os registros de um mesmo arquivo.',
    },
  },
  {
    route: '/operations',
    label: 'Ações seguras',
    area: 'operacao',
    adminOnly: true,
    keywords: 'operacoes seguras retry replay reprocessar resolver dlq',
    about: {
      purpose: 'Reprocessa, resolve ou reexecuta o que falhou.',
      role: 'Só um Administrador executa.',
      adminRole: 'Você executa, sempre com motivo.',
      terms: 'Repetir a mesma ação não duplica o efeito.',
    },
  },
  {
    route: '/audit',
    label: 'Auditoria',
    area: 'gestao',
    adminOnly: true,
    keywords: 'trilha registros governanca',
    about: {
      purpose: 'Guarda quem fez o quê e quando.',
      role: 'Só um Administrador consulta.',
      adminRole: 'Você consulta e filtra. Ninguém altera.',
    },
  },
  {
    route: '/settings',
    label: 'Configurações',
    area: 'gestao',
    keywords: 'membros convites conectores sso mfa seguranca organizacao',
    about: {
      purpose: 'Reúne organização, segurança e conexões.',
      role: 'Você vê o que está sob controle de um Administrador.',
      adminRole: 'Você cuida de membros, segurança e conectores.',
    },
  },
]

export const notificationsScreen: WorkspaceScreen = {
  route: '/notifications',
  label: 'Avisos',
  area: 'inicio',
  keywords: 'notificacoes alertas inbox regras canais',
  about: {
    purpose: 'Junta o que aconteceu e pede a sua atenção.',
    role: 'Você lê, arquiva e escolhe como quer ser avisado.',
    terms: 'Ler um aviso não resolve a causa.',
  },
}

const allScreens = [...workspaceScreens, notificationsScreen]

export function canOpen(screen: WorkspaceScreen, role: WorkspaceRole) {
  return !screen.adminOnly || isAdministrator(role)
}

export function screenFor(pathname: string) {
  return allScreens.find(({ route }) => pathname === route || pathname.startsWith(`${route}/`))
}

export function screensOf(area: AreaId, role: WorkspaceRole) {
  return workspaceScreens.filter((screen) => screen.area === area && canOpen(screen, role))
}

function normalize(value: string) {
  return value.normalize('NFD').replace(/\p{Diacritic}/gu, '').toLowerCase().trim()
}

export function searchScreens(query: string, role: WorkspaceRole) {
  const words = normalize(query).split(/\s+/).filter(Boolean)
  const visible = allScreens.filter((screen) => canOpen(screen, role))
  const matches = visible.filter((screen) => {
    const haystack = normalize(`${screen.label} ${screen.keywords}`)
    return words.every((word) => haystack.includes(word))
  })

  if (!words.length) return matches

  // Quem começa pelo nome da tela vem antes de quem só casa por sinônimo.
  const startsWithQuery = (screen: WorkspaceScreen) => Number(normalize(screen.label).startsWith(words[0]))
  return matches.sort((a, b) => startsWithQuery(b) - startsWithQuery(a))
}
