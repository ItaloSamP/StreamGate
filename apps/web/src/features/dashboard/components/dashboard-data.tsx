type JobData = {
  id: string
  ext: string
  file: string
  progress: string
  duration: string
  status: string
  tone: string
  animated?: boolean
}

type UploadData = {
  name: string
  pct: string
  width: string
  animated?: boolean
}

type WorkerData = {
  name: string
  badge: string
  tone: string
  job: string
  width?: string
  active: boolean
  delay?: string
}

export const kpis = [
  { label: 'Jobs hoje', value: '148', sub: 'total do dia', tag: '+23', className: 'k1', tagTone: 'up' },
  { label: 'Concluidos', value: '131', sub: 'taxa de sucesso', tag: '88.5%', className: 'k2', tagTone: 'up' },
  { label: 'Em processo', value: '9', sub: 'ao vivo', tag: 'live', className: 'k3', tagTone: 'info' },
  { label: 'Falhos', value: '8', sub: 'requer atencao', tag: '+2', className: 'k4', tagTone: 'down' },
  { label: 'Quarentena', value: '7', sub: '43 registros', tag: 'revisar', className: 'k5', tagTone: 'warn' },
] as const

export const jobs: JobData[] = [
  { id: '#0441', ext: 'csv', file: 'vendas_q4.csv', progress: '67%', duration: '2m 14s', status: 'processing', tone: 'processing', animated: true },
  { id: '#0440', ext: 'json', file: 'logs_app.json', progress: '42%', duration: '1m 03s', status: 'processing', tone: 'processing', animated: true },
  { id: '#0439', ext: 'csv', file: 'catalog_sku.csv', progress: '100%', duration: '4m 22s', status: 'completed', tone: 'completed' },
  { id: '#0438', ext: 'csv', file: 'financeiro_q3.csv', progress: '100%', duration: '6m 11s', status: 'completed', tone: 'completed' },
  { id: '#0437', ext: 'json', file: 'users_export.json', progress: '100%', duration: '3m 44s', status: 'quarantined', tone: 'quarantined' },
  { id: '#0436', ext: 'csv', file: 'pedidos_batch.csv', progress: '34%', duration: '1m 58s', status: 'failed', tone: 'failed' },
  { id: '#0435', ext: 'parq', file: 'dados_raw.parquet', progress: '81%', duration: '5m 32s', status: 'processing', tone: 'processing', animated: true },
]

export const formatRows = [
  { label: 'CSV', jobs: '84', width: '72%', tone: 'var(--signal-blue)', pct: '56.8%' },
  { label: 'JSON', jobs: '38', width: '40%', tone: 'var(--signal-teal)', pct: '25.7%' },
  { label: 'Parquet', jobs: '18', width: '20%', tone: 'var(--signal-cyan)', pct: '12.2%' },
  { label: 'NDJSON', jobs: '5', width: '7%', tone: 'var(--signal-yellow)', pct: '3.4%' },
  { label: 'XLSX', jobs: '3', width: '4%', tone: 'var(--signal-red)', pct: '2.0%' },
] as const

export const uploads: UploadData[] = [
  { name: 'vendas_q4_2024_full.csv', pct: '67%', width: '67%', animated: true },
  { name: 'clientes_export_marco.json', pct: '100%', width: '100%' },
]

export const queue = [
  { pos: '1', name: 'transacoes_raw.parquet', size: '812 MB', eta: '~4m' },
  { pos: '2', name: 'relatorio_anual.csv', size: '234 MB', eta: '~2m' },
  { pos: '3', name: 'estoque_atual.json', size: '56 MB', eta: '~30s' },
] as const

export const eventRows = [
  { time: '14:32:07', tone: 'up', tag: 'upload.received', msg: 'JB-0441 - vendas_q4_2024_full.csv - 234 MB - MinIO OK' },
  { time: '14:31:52', tone: 'ok', tag: 'etl.batch.loaded', msg: 'JB-0438 - 18,432 records to ClickHouse - batch 4/4' },
  { time: '14:31:40', tone: 'ok', tag: 'etl.job.completed', msg: 'JB-0438 - financeiro_q3.xlsx - 0 erros - 6m 11s' },
  { time: '14:30:11', tone: 'warn', tag: 'etl.validation.failed', msg: 'JB-0437 - 7 records to quarentena - schema col[3]' },
  { time: '14:29:55', tone: 'up', tag: 'upload.received', msg: 'JB-0440 - logs_app_mar.json - 88 MB - MinIO OK' },
  { time: '14:28:03', tone: 'error', tag: 'etl.job.failed', msg: 'JB-0436 - network timeout - retry 3/3 exhausted' },
  { time: '14:26:44', tone: 'teal', tag: 'etl.batch.loaded', msg: 'JB-0435 - 44,100 records to ClickHouse - batch 2/3' },
  { time: '14:25:30', tone: 'ok', tag: 'etl.job.completed', msg: 'JB-0434 - catalog_sku_v2.csv - 3m 12s - idempotente' },
] as const

export const workers: WorkerData[] = [
  { name: 'worker-01', badge: 'ativo', tone: 'processing', job: 'JB-0441 - vendas_q4.csv - batch 3/7', width: '43%', active: true, delay: '.0s' },
  { name: 'worker-02', badge: 'ativo', tone: 'processing', job: 'JB-0440 - logs_app.json - batch 1/3', width: '28%', active: true, delay: '.4s' },
  { name: 'worker-03', badge: 'ativo', tone: 'processing', job: 'JB-0435 - dados_raw.parquet - batch 2/3', width: '67%', active: true, delay: '.8s' },
  { name: 'worker-04', badge: 'idle', tone: 'idle', job: 'Aguardando proximo job da fila', active: false },
]

export const heatmapRows = [
  ['rgba(127,200,188,.07)', 'rgba(127,200,188,.10)', 'rgba(127,200,188,.06)', 'rgba(127,200,188,.13)', 'rgba(127,200,188,.08)', 'rgba(127,200,188,.03)', 'rgba(127,200,188,.02)'],
  ['rgba(127,200,188,.05)', 'rgba(127,200,188,.08)', 'rgba(127,200,188,.04)', 'rgba(127,200,188,.06)', 'rgba(127,200,188,.09)', 'rgba(127,200,188,.02)', 'rgba(127,200,188,.01)'],
  ['rgba(127,200,188,.22)', 'rgba(127,200,188,.28)', 'rgba(127,200,188,.19)', 'rgba(127,200,188,.26)', 'rgba(127,200,188,.32)', 'rgba(127,200,188,.09)', 'rgba(127,200,188,.04)'],
  ['rgba(127,200,188,.52)', 'rgba(127,200,188,.58)', 'rgba(127,200,188,.47)', 'rgba(127,200,188,.50)', 'rgba(127,200,188,.65)', 'rgba(127,200,188,.18)', 'rgba(127,200,188,.06)'],
  ['rgba(127,200,188,.42)', 'rgba(127,200,188,.47)', 'rgba(127,200,188,.38)', 'rgba(127,200,188,.44)', 'rgba(127,200,188,.78)', 'rgba(127,200,188,.14)', 'rgba(127,200,188,.05)'],
  ['rgba(127,200,188,.32)', 'rgba(127,200,188,.36)', 'rgba(127,200,188,.28)', 'rgba(127,200,188,.40)', 'rgba(127,200,188,.48)', 'rgba(127,200,188,.11)', 'rgba(127,200,188,.03)'],
  ['rgba(127,200,188,.18)', 'rgba(127,200,188,.20)', 'rgba(127,200,188,.15)', 'rgba(127,200,188,.22)', 'rgba(127,200,188,.25)', 'rgba(127,200,188,.08)', 'rgba(127,200,188,.03)'],
  ['rgba(127,200,188,.09)', 'rgba(127,200,188,.12)', 'rgba(127,200,188,.07)', 'rgba(127,200,188,.10)', 'rgba(127,200,188,.09)', 'rgba(127,200,188,.03)', 'rgba(127,200,188,.01)'],
] as const

export const heatmapLabels = ['00-03', '03-06', '06-09', '09-12', '12-15', '15-18', '18-21', '21-24'] as const
