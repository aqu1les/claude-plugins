# shunt-haiku

Plugin do Claude Code que manda leitura de arquivos grandes e geração de boilerplate pro Haiku, economizando tokens do modelo principal.

Adaptado do [`shunt`](https://github.com/spotify/portal-ai-plugins/tree/main/plugins/shunt) do Spotify (Apache-2.0). O original delega pro AiKA via Spotify Portal; esta versão troca o backend por `claude -p --model haiku`, então funciona com qualquer conta do Claude Code.

## O que faz

- **Hooks (PreToolUse):** bloqueiam `Read` completo de arquivo com mais de 350 linhas e `cat`/`head`/`tail`/`less`/`more` direto nesses arquivos. Leitura com offset/limit e comandos com pipe ou redirecionamento passam.
- **`bulk-reader`:** `scripts/bulk-read --question "..." --paths a.ts b.ts` manda os arquivos pro Haiku e devolve só a resposta.
- **`code-writer`:** `scripts/code-write --spec "..." --reference ref.ts [--target out.ts]` gera código seguindo o padrão do arquivo de referência.

A chamada interna roda sem ferramentas, sem MCP, sem skills e sem salvar sessão, com `SHUNT_INNER=1` pra os hooks não dispararem nela. O gasto sai da conta ativa (`CLAUDE_CONFIG_DIR`).

## Instalar

```bash
claude plugin marketplace add aqu1les/claude-plugins
claude plugin install shunt-haiku@local
```

Requer `claude` e `jq` no PATH.

## Configuração

| Variável | Padrão | |
|---|---|---|
| `SHUNT_MIN_LINES` | `350` | limite de linhas pra bloquear |
| `SHUNT_MODEL` | `haiku` | modelo da delegação |
| `SHUNT_TIMEOUT_SECONDS` | `180` | timeout da chamada |
| `SHUNT_MAX_PAYLOAD_BYTES` | `600000` | tamanho máximo do pedido |

## Mudanças em relação ao original

- `scripts/lib/aika.sh` → `scripts/lib/haiku.sh` (backend `claude -p`).
- Prompts dos modos `bulk-reader` e `code-writer` embutidos no script.
- Hooks ignoram a chamada interna (`SHUNT_INNER`).
- Evals do original não incluídos.

## Vale a pena? (benchmark de 2026-12-15)

`evals/bench.sh` roda cada tarefa ponta a ponta no Opus 5.5 sem o plugin (base) e com o plugin (shunt), cada uma numa cópia isolada do workspace, sem outros plugins/hooks/MCP. Depois um juiz Opus dá nota às respostas às cegas (0-10). Foram 11 tarefas: as 4 de `evals/tasks.json` mais 7 num codebase privado Laravel/Vue (arquivos de 900-1500 linhas), 2 repetições por condição, 44 execuções no total.

| | base | shunt | Δ |
|---|---|---|---|
| custo total (preço de lista, Opus + Haiku) | $6.03 | $4.81 | **-20%** |
| custo do Haiku | — | $0.04 | |
| correção média (juiz) | 8.4 | 8.3 | -0.1 |
| completude média (juiz) | 9.0 | 8.6 | -0.4 |
| erros factuais apontados | 16 | 23 | +7 |
| tempo médio por tarefa | 25s | 40s | +57% |

O que se viu:

- **O Opus quase nunca delega.** Só 3 das 22 execuções com o plugin chamaram o `bulk-reader`. Nas outras, o hook bloqueou a leitura inteira e o Opus foi atrás do que precisava com `grep` e leituras parciais (offset/limit). Mesmo quando delegou, releu trechos pra conferir.
- **A economia vem do hook, não do Haiku.** O Haiku custou $0.04 nas 44 execuções.
- **Qualidade cai pouco, tempo sobe bastante.** Ler em pedaços perde um pouco de contexto (mais erros apontados) e gasta mais turnos.
- O número do shunt original (82-94%) compara o arquivo inteiro com o resumo em `chars/4`. Medido ponta a ponta, com overhead de sessão e releituras, a economia real fica perto de 20%.

Rode você mesmo: `bash evals/bench.sh all --reps 2` (gasta ~$2 de preço de lista na sua conta).
