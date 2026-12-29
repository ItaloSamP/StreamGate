# Protótipo Comporta: como a demonstração guarda estado

1. `Base.dc.html` instala `window.sg` uma vez por página: ficha fictícia, estado da visita, sessão, papéis e trilha.
2. O estado fica em `localStorage` (chave `sg.visita`); se bloqueado, em `sessionStorage`, depois em `window.name`. Sobrevive a links, recarga e troca de pessoa; expira após 12 h parado.
3. Se nada guarda, as leituras funcionam, as ações respondem "Fora desta demonstração" e uma faixa avisa. Nunca há exceção.
4. A tela lê com `sg.arquivos()`, `sg.arquivo(id)` etc. e escreve só por ações (`sg.recusar`, `sg.criarLink`…). Cada ação devolve `{ok:true,…}` ou `{ok:false, erro}` e grava um registro na trilha.
5. Mudou algo, inclusive em outra aba ou quadro do canvas, toda tela aberta se redesenha.

## Receita de uma tela

```js
renderVals(){const sg=window.sg;if(!sg){(window.sgEspera=window.sgEspera||[]).push(this);return {};}
  return sg.porta(this,'Links')?{...this.tela(sg),pronto:true}:{};}
tela(sg){return {links:sg.links(), revogar:()=>{const r=sg.revogarLink('lnk_vagas');if(!r.ok)this.setState({err:r.erro});}};}
```

- O conteúdo fica em `<sc-if value="{{pronto}}">`. A base desenha sessão encerrada, sem acesso e não encontrado.
- `abrir(sg)` (opcional) devolve o estado inicial a partir do endereço. `cobre(sg)` (opcional) diz se a tela tem o detalhe daquele registro.
- Campo de classe roda antes de `sg` existir: lista que usa `sg` é `get lista(){…}`.
- Endereços: `sg.url('Arquivo',{id})`, `sg.ir(…)`, `sg.q('id')`. Parâmetros por tela em “Endereços”.
- Situação de arquivo: sempre `sg.sit(a)`, que devolve `[texto, tom]`. Texto repetido em mais de uma tela: `sg.TEXTOS`.
- Código do segundo fator: `123456`. Ação nova: `sg.mudar(fn, evento)`; peça ao responsável pela base se duas telas forem usá-la.
- Controle sem efeito real: ligue a uma ação ou marque `data-fora="1"`. Mensagem de sucesso sem mudança de estado é defeito.
- CSS de tela não estiliza classes da barra superior (`.tp`, `.pill`): o seletor da tela começa pela própria região.
- Contagem que aparece em mais de uma tela vem da base: `sg.passaram()`, `sg.naoLidos()`. Regra de entrada também: `sg.julgar(nome,mb,conj,canal)`.

Funções: porta, estadoDe, usar, atualizar, mudar, nao, exige, nome, pode, quemDecide, entrar, trocarPessoa, sair, reiniciar, q, url, ir, anotar, endereco, destinoDe, hora, sit, reexecutar, acao, arquivos, arquivo, retidos, barrados, decididos, conjuntos, conjunto, versao, mudaram, pastas, propostas, links, link, contas, convites, pessoas, regras, processos, processo, destinos, pendentesDe, situacaoDoDestino, trilha, totalDaTrilha, avisos, naoLidos, pedidosParaMim, meusPedidos, pedidoAberto, procurar, lembrar, lembrado, recusar, liberar, apagar, verificarDeNovo, receber, emitirEndereco, passaram, origem, julgar, criarConjunto, politica, propor, ativarProposta, recusarProposta, autorDaProposta, criarLink, enderecoDoLink, copiarLink, trocarLink, revogarLink, criarConta, trocarConta, revogarConta, assumirConta, convidar, reenviarConvite, removerConvite, mudarPapel, dadosReais, prazoReais, diaEm, criadoPor, removerPessoa, mudarRegras, reprocessar, reenviar, criarDestino, ler, guardar, resolver, pedir, responder, exportar.

## Provas

Rodam no runtime real (`usability/frozen/support-real.js`) e fecham o que abrem. Em `prototypes/comporta/provas`:

| Comando | Prova |
|---|---|
| `node telas.js 390 [foto]` | toda tela abre, sem erro de console, sem rolagem lateral, sem texto menor que 13 px |
| `node caminho.js 390 a` | recusar, ver na lista, na trilha e após recarregar; criar link; busca; reiniciar |
| `node caminho.js 390 b` | sair e voltar; endereço desconhecido; arquivo certo |
| `node caminho.js 390 c` | pular para o conteúdo, foco, "?" e seletor |
| `node acoes.js` | cada ação gera um registro; guarda bloqueada; quadros do canvas |
| `node estados.js` | fila, nova tentativa, apagando, reexecução sem segunda pessoa |
| `node papel.js bia 0` (0 a 3; também `ana`, `rafa`) | nada visível leva a tela negada; nenhum nome antigo |

Abaixo de 700 px as provas emulam um telefone (`L.ctx`): sem `<meta name="viewport">` a tela reprova. As rodadas 5 e 6 têm prova própria em `.specs/logs/design-r4/rodada5/rodada5.js` e `rodada6/rodada6.js`; `rodada6/suite.sh` roda tudo.

Um processo do navegador por vez em máquina com pouca memória.

## Peça da régua

`<dc-import name="Regua" etapas="{{lista}}">`, com cada etapa `{nome, info, e, go?, agora?}`. `e`: `ok`, `aviso`, `stop`, `bad`, `run`, `off`; `agora`: `abriu` ou `fechou` (anima uma vez). `caixa="1"` dá fundo escuro dentro de gaveta clara. Para um processamento ou entrega, `sg.regua(etapa, e, info, entrega)` monta a lista.

## Estados de tela (só para prototipar)

O seletor “Protótipo: estados” fica escondido. Para mostrá-lo, `?estados` no endereço ou Alt+Shift+E (vale para a visita, inclusive dentro de um quadro do canvas). O envio público não tem seletor: use `?estado=falha|expirou|limite|invalido|iniciando`. Todos os estados reunidos estão no quadro `Estados`.

Quem importa um catálogo de `UsarDado` (`window.sgCat`) faz o `dc-import` **fora** do `sc-if value="{{pronto}}"`, senão a tela espera para sempre.

## Endereços

| Tela | Parâmetros |
|---|---|
| Arquivo | `id`, `aba`, `volta=retidos` |
| Revisao | `id`, `acao` |
| Retidos | `id`, `aba` (`inf`, `nao`, `registros`, `decididos`), `f` (filtro) |
| Ingestao (Lista) | `sit`, `canal`, `c` (conjunto ou `nenhum`), `dia` (`hoje`, `ontem`), `q` |
| Envio | `c` ou `conj` |
| Links | `id`; `novo=1` com `conj` ou `c` |
| Conectores | `importar=1` com `conj` ou `c` |
| EnvioPublico | `k` (chave do link), ou a chave depois de `#` |
| Datasets | `filtro`, `ordem`, `visao`, `q` |
| Dataset, Comparar, Contrato | `c`, `v`, `aba`; Comparar usa `de`; Contrato usa `p`, `regra` |
| Analytics | `periodo`, `canal` |
| Desenvolvedor | `c`, `aba` |
| Operacoes | `id`, `f`, `etapa`, `aba=eventos` |
| Falhas | `id`, `f`, `etapa` |
| Avisos | `ver` (`alertas`, `pedidos`, `meus`, `arquivados`) |
| Webhooks | `id`, `novo=1` |
| Acesso | `aba` (`convites`, `papeis`, `sso`, `seguranca`), `pessoa` |
| Chaves | `conta`, `novo=1` |
| Cadastro | `convite=<e-mail>` |
| Auditoria | `q`, `de`, `ate`, `tipo`, `reg` |

## Dados da demonstração

Valem além da ficha em `.specs/docs/design-fixtures.md`. Mudou o formato do estado: suba `FICHA` em `Base`, e visitas antigas recomeçam.

- `E.org`: `limites` (`gb`, `guardado`, `arquivos`), `retencao` (dias), `exigeFator` (`{quem,quando}`). `receber` recusa o que estoura `limites.gb` ou `limites.arquivos`.
- Pessoa: além de `papel`, `reais`, `mfa`, `visto`, pode ter `suspensa`, `mail`, `fatorDesde`, `rec`, `recDe`, `semNote`. Suspensa não entra, não é escolhida na barra e não aparece como quem decide.
- Arquivo: `por` é quem enviou ou importou (link não tem). `seminsp` só vale depois de disponível.
- `E.conexoes` e `E.agendas`: conexões e importações automáticas. Na trilha, `connection.*` e `schedule.*`.
- Buscas de uma importação: as da visita em `agenda.buscas`, as anteriores em `antigas()` de `Conectores`; juntas, no máximo 30. Cada uma: `{q, por, ach, tra, fora, erro}`. `agenda.buscando` marca a busca em curso.
- Pasta livre: `S3P`, `DRV` e `DRF` em `Conectores`. No S3, `s3://obras-filial/laudos/` tem 23 arquivos e `s3://obras-filial/sensores/` passa de 10.000. A leitura é recusada até a conexão ser testada.
- Dado real: `reaisAte` (vazio é sem prazo), `reaisDe`, `reaisPor`, `reaisVenceu`. Leia por `sg.prazoReais(pessoa)`: `e` é `dono`, `ok`, `perto` (até 3 dias), `aberto`, `venceu` ou `nao`; `t` é o texto. `sg.dadosReais(id,dar,motivo,codigo,prazo)`: 7, 30, 90 ou 0; sem o argumento vale 30.
- Na ficha: Carla até 31/12; **Ana tem dado real até 27/12** (difere de `design-fixtures.md`, que diz “não”); Davi venceu em 22/12. O relógio é fixo: o vencimento não acontece durante a visita. No produto, quem nega é o servidor, pela data, a cada requisição.
- Quem deixa de ser Proprietário perde o dado real.
- `window.sgCat` (instalado por `UsarDado`): catálogo dos conjuntos para Dados, Comparar, Contrato e “Usar este dado” (`versoes`, `colunas`, `linhas`, `registros`, `comparar`, `regras`, `trecho`, `baixar`, `copiar`).
- Fila de falhas: 3 arquivos e 2 entregas. Processamentos conta só os 3 arquivos.

## Rodada 4: o que cada grupo entregou

| Grupo | Telas | Entrega |
|---|---|---|
| 1 Decidir | Retidos, Revisao, Arquivo, Auditoria | decidir, apagar, verificar de novo, exportar a trilha; origem de cada arquivo |
| 2 Agir | Palco, Operacoes, Falhas, Avisos, Webhooks | reprocessar, pedir e aprovar reexecução, resolver e arquivar avisos, criar, testar e reenviar webhooks; nova tentativa marcada fora da contagem de falhas |
| 3 Usar o dado | Datasets, Dataset, Comparar, Contrato, UsarDado, Analytics, Desenvolvedor | destinos, cadência, relatório, propor e ativar contrato, exportar |
| 4 Entrar arquivo | Ingestao, Envio, Links, EnvioPublico, Conectores | enviar, pedir por link (grava sem sessão), importar do Drive ou S3 |
| 5 Controlar e entrar | Acesso, Chaves, Regras, Consumo, Entrar, Cadastro, Estados | pessoas, convites, contas de serviço, regras, retenção e limites |

A base (`Base`, `Guarda`, `Rail`, `Topo`, `Abas`, `canvas.json`, este arquivo, `design-fixtures.md`, `context/DESIGN.md`) é compartilhada: mude nela só com as telas paradas.

As provas de cada grupo ficam em `.specs/logs/design-r4/g1` a `g5`.
