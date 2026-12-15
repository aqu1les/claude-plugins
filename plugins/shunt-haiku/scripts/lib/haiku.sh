#!/bin/bash
# Delegação pro Haiku via `claude -p` (usa a conta/CLAUDE_CONFIG_DIR atual).
# Substitui o lib/aika.sh do spotify/shunt; mesma interface:
#   shunt_preflight, shunt_tmpfile <var>, shunt_invoke <modo> <arquivo-msg>

SHUNT_MODEL="${SHUNT_MODEL:-haiku}"
SHUNT_TIMEOUT_SECONDS="${SHUNT_TIMEOUT_SECONDS:-180}"
SHUNT_MAX_PAYLOAD_BYTES="${SHUNT_MAX_PAYLOAD_BYTES:-600000}"

SHUNT_PROMPT_BULK_READER="You are a precise code analyst. Read the provided files and answer the question concisely. Output structured bullets only. No greetings, no prose, no preambles, no summaries. Lead every bullet with the exact name, type, or line number. Use nested bullets for details. Skip anything the caller did not ask for."
SHUNT_PROMPT_CODE_WRITER="You generate code files based on a spec and reference files. Match the existing patterns, conventions, naming, and style exactly. Output only the code — no explanations, no markdown fences unless asked. If the spec is ambiguous, make reasonable choices that match the patterns in the reference code."

SHUNT_TMPFILES=()
shunt_tmpfile() {
  local f
  f=$(mktemp) || return 1
  SHUNT_TMPFILES+=("$f")
  trap 'rm -f "${SHUNT_TMPFILES[@]}"' EXIT
  printf -v "$1" '%s' "$f"
}

shunt_preflight() {
  command -v claude >/dev/null 2>&1 || { echo "Error: claude CLI não encontrado no PATH" >&2; return 1; }
  command -v jq >/dev/null 2>&1 || { echo "Error: jq não encontrado" >&2; return 1; }
}

shunt_invoke() {
  local mode_name="$1" message_file="$2" sys bytes out rc
  case "$mode_name" in
    bulk-reader) sys="$SHUNT_PROMPT_BULK_READER" ;;
    code-writer) sys="$SHUNT_PROMPT_CODE_WRITER" ;;
    *) echo "Error: modo desconhecido: $mode_name" >&2; return 1 ;;
  esac

  bytes=$(wc -c < "$message_file" | tr -d ' ')
  if [ "$bytes" -gt "$SHUNT_MAX_PAYLOAD_BYTES" ]; then
    echo "Error: pedido tem $bytes bytes (limite $SHUNT_MAX_PAYLOAD_BYTES). Mande menos arquivos ou aumente SHUNT_MAX_PAYLOAD_BYTES." >&2
    return 1
  fi

  # SHUNT_INNER: os hooks deste plugin não disparam dentro da chamada interna.
  # Sem tools, sem MCP, sem skills, sem sessão salva: só texto entra e sai.
  # --setting-sources project: não carrega plugins/hooks/settings do usuário
  # na chamada interna (corta ~6k tokens de contexto e evita hooks alheios).
  out=$(cd /tmp && SHUNT_INNER=1 timeout "$SHUNT_TIMEOUT_SECONDS" claude -p \
    --model "$SHUNT_MODEL" \
    --tools "" \
    --strict-mcp-config \
    --setting-sources project \
    --disable-slash-commands \
    --no-session-persistence \
    --output-format json \
    --system-prompt "$sys" < "$message_file" 2>/dev/null)
  rc=$?
  if [ "$rc" -eq 124 ]; then
    echo "Error: Haiku passou de ${SHUNT_TIMEOUT_SECONDS}s. Aumente SHUNT_TIMEOUT_SECONDS ou divida o trabalho." >&2
    return 1
  fi
  if ! printf '%s' "$out" | jq -e . >/dev/null 2>&1; then
    echo "Error: claude -p falhou (rc=$rc)" >&2; printf '%s\n' "$out" | head -20 >&2; return 1
  fi
  if [ "$(printf '%s' "$out" | jq -r '.is_error // false')" = "true" ]; then
    echo "Error: $(printf '%s' "$out" | jq -r '.result // .error // "erro desconhecido"')" >&2; return 1
  fi
  printf '%s\n' "$(printf '%s' "$out" | jq -r '.result')"
  if [ -n "${SHUNT_COST_LOG:-}" ]; then
    printf '%s' "$out" | jq -c --arg mode "$mode_name" '{mode: $mode, cost: .total_cost_usd, usage: .usage | {input_tokens, cache_creation_input_tokens, cache_read_input_tokens, output_tokens}, ms: .duration_ms}' >> "$SHUNT_COST_LOG"
  fi
  printf '%s' "$out" | jq -r '"[shunt: haiku | in=\((.usage.input_tokens // 0) + (.usage.cache_creation_input_tokens // 0) + (.usage.cache_read_input_tokens // 0)) out=\(.usage.output_tokens // 0) | $\(.total_cost_usd // 0)]"' >&2
}
