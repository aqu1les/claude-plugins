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
