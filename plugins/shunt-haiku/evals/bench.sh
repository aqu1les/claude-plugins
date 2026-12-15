#!/bin/bash
# Benchmark ponta a ponta: mesma tarefa num Claude sem plugin (base) e com
# shunt-haiku (shunt), N repetições cada, depois um juiz avalia às cegas.
#
# Uso:
#   bash evals/bench.sh run    [--tasks F] [--out D] [--reps N] [--jobs J] [--model M]
#   bash evals/bench.sh judge  [--tasks F] [--out D] [--judge-model M]
#   bash evals/bench.sh report [--out D]
#   bash evals/bench.sh all    (run + judge + report)
#
# Tarefas: JSON {"workspace": "<dir>", "tasks": [{id, kind, prompt, files}]}
#   kind: read (resposta em texto) | edit (altera arquivo) | write (cria arquivo)
#   workspace relativo ao arquivo de tarefas; files relativos ao workspace.
#
# Cada execução roda numa cópia do workspace, com --setting-sources project e
# --strict-mcp-config: nenhum plugin, hook ou MCP do usuário, só o shunt-haiku
# (via --plugin-dir) na condição shunt. Custo = total_cost_usd do modelo
# principal + soma das chamadas ao Haiku (SHUNT_COST_LOG). Usa a conta do
# CLAUDE_CONFIG_DIR atual.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

cmd="${1:-}"; shift || true
TASKS="$SCRIPT_DIR/tasks.json"
OUT="$SCRIPT_DIR/.bench"
REPS=2
JOBS=3
MODEL=opus
JUDGE_MODEL=opus

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tasks) TASKS="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --reps) REPS="$2"; shift 2 ;;
    --jobs) JOBS="$2"; shift 2 ;;
    --model) MODEL="$2"; shift 2 ;;
    --judge-model) JUDGE_MODEL="$2"; shift 2 ;;
    *) echo "argumento desconhecido: $1" >&2; exit 1 ;;
  esac
done
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"

workspace() {
  local ws; ws=$(jq -r '.workspace' "$TASKS")
  case "$ws" in /*) echo "$ws" ;; *) echo "$(dirname "$TASKS")/$ws" ;; esac
}

# ── run ──────────────────────────────────────────────────────────────

run_one() { # task_index cond rep
  local i="$1" cond="$2" rep="$3"
  local id prompt dir ws extra=()
  id=$(jq -r ".tasks[$i].id" "$TASKS")
  prompt=$(jq -r ".tasks[$i].prompt" "$TASKS")
  dir="$OUT/runs/$id/$cond-$rep"
  [ -f "$dir/result.json" ] && { echo "skip $id $cond-$rep"; return 0; }
  rm -rf "$dir"; mkdir -p "$dir"
  ws="$dir/ws"; cp -r "$(workspace)" "$ws"
  [ "$cond" = shunt ] && extra=(--plugin-dir "$PLUGIN_DIR")

  local t0=$SECONDS
  ( cd "$ws" && SHUNT_COST_LOG="$dir/haiku.jsonl" claude -p "$prompt" \
      --model "$MODEL" \
      --setting-sources project \
      --strict-mcp-config \
      --no-session-persistence \
      --allowedTools Read Grep Glob Skill Bash Edit Write \
      --output-format stream-json --verbose \
      "${extra[@]}" < /dev/null ) > "$dir/stream.jsonl" 2> "$dir/stderr.log"
  tail -1 "$dir/stream.jsonl" | jq -e 'select(.type=="result")' > "$dir/result.json" 2>/dev/null \
    || { echo "FALHOU $id $cond-$rep (ver $dir/stderr.log)"; rm -f "$dir/result.json"; return 1; }
  jq -r '.result' "$dir/result.json" > "$dir/answer.md"
  diff -ruN "$(workspace)" "$ws" > "$dir/changes.diff" 2>/dev/null
  # ferramentas usadas, em ordem
  jq -r 'select(.type=="assistant") | .message.content[]? | select(.type=="tool_use")
         | "\(.name) \(.input.command // .input.file_path // .input.skill // "" | tostring | .[0:160])"' \
    "$dir/stream.jsonl" > "$dir/tools.txt"
  echo "ok   $id $cond-$rep ($((SECONDS - t0))s)"
}
export -f run_one workspace
export TASKS OUT MODEL PLUGIN_DIR

do_run() {
  local n; n=$(jq '.tasks | length' "$TASKS")
  for ((i = 0; i < n; i++)); do
    for ((r = 1; r <= REPS; r++)); do
      for c in base shunt; do echo "$i $c $r"; done
    done
  done | xargs -P "$JOBS" -L 1 bash -c 'run_one "$0" "$1" "$2"'
}

# ── judge ────────────────────────────────────────────────────────────

JUDGE_SCHEMA='{"type":"object","properties":{"scores":{"type":"array","items":{"type":"object","properties":{
"label":{"type":"string"},
"correctness":{"type":"integer","minimum":0,"maximum":10},
"completeness":{"type":"integer","minimum":0,"maximum":10},
"errors":{"type":"array","items":{"type":"string"}},
"note":{"type":"string"}},"required":["label","correctness","completeness","errors","note"]}}},"required":["scores"]}'

do_judge() {
  local n ws; n=$(jq '.tasks | length' "$TASKS"); ws=$(workspace)
  for ((i = 0; i < n; i++)); do
    local id kind prompt tdir; id=$(jq -r ".tasks[$i].id" "$TASKS")
    kind=$(jq -r ".tasks[$i].kind" "$TASKS"); prompt=$(jq -r ".tasks[$i].prompt" "$TASKS")
    tdir="$OUT/runs/$id"; [ -d "$tdir" ] || continue
    [ -f "$tdir/judge.json" ] && { echo "skip judge $id"; continue; }

    local msg="$tdir/judge-prompt.md" map="$tdir/judge-map.txt" labels=(A B C D E F G H I J) k=0
    : > "$map"
    {
      echo "Você avalia respostas de assistentes de código. Abaixo estão os arquivos-fonte, a tarefa e várias respostas anônimas."
      echo "Para cada resposta dê correctness (0-10: tudo que afirma ou altera está certo segundo os arquivos? erros factuais, nomes/linhas inventados, código quebrado derrubam a nota) e completeness (0-10: cobre tudo que a tarefa pediu?). Liste cada erro factual concreto em errors. Seja rigoroso e consistente entre respostas."
      echo; echo "## Arquivos-fonte"
      jq -r ".tasks[$i].files[]" "$TASKS" | while read -r f; do
        printf '\n<file path="%s">\n' "$f"; cat -n "$ws/$f"; printf '</file>\n'
      done
      echo; echo "## Tarefa"; echo "$prompt"
      for run in $(ls "$tdir" | grep -E '^(base|shunt)-' | shuf); do
        [ -f "$tdir/$run/result.json" ] || continue
        local L=${labels[$k]}; k=$((k + 1)); echo "$L $run" >> "$map"
        echo; echo "## Resposta $L"
        echo "### Mensagem final"; cat "$tdir/$run/answer.md"
        if [ "$kind" != read ]; then echo "### Alterações nos arquivos (diff)"; cat "$tdir/$run/changes.diff"; fi
      done
    } > "$msg"

    ( cd /tmp && claude -p --model "$JUDGE_MODEL" --tools "" --setting-sources project --strict-mcp-config \
        --no-session-persistence --output-format json --json-schema "$JUDGE_SCHEMA" < "$msg" ) > "$tdir/judge-raw.json" 2>/dev/null
    if jq -e '.structured_output.scores' "$tdir/judge-raw.json" > /dev/null 2>&1; then
      jq '.structured_output' "$tdir/judge-raw.json" > "$tdir/judge.json"
      echo "judged $id"
    else
      echo "FALHOU judge $id"
    fi
  done
}

# ── report ───────────────────────────────────────────────────────────

do_report() {
  local rows="$OUT/rows.jsonl"; : > "$rows"
  for tdir in "$OUT"/runs/*/; do
    local id; id=$(basename "$tdir")
    for rdir in "$tdir"/base-* "$tdir"/shunt-*; do
      [ -f "$rdir/result.json" ] || continue
      local run label q haiku
      run=$(basename "$rdir")
      label=$(awk -v r="$run" '$2==r{print $1}' "$tdir/judge-map.txt" 2>/dev/null)
      q='null'
      [ -n "$label" ] && [ -f "$tdir/judge.json" ] && q=$(jq -c --arg l "$label" '.scores[] | select(.label==$l) | {correctness, completeness, errors: (.errors|length)}' "$tdir/judge.json")
      haiku=$( [ -s "$rdir/haiku.jsonl" ] && jq -s '{n: length, cost: (map(.cost) | add)}' "$rdir/haiku.jsonl" || echo '{"n":0,"cost":0}')
      jq -c --arg id "$id" --arg run "$run" --argjson q "${q:-null}" --argjson h "$haiku" '
        {id: $id, cond: ($run | split("-")[0]), run: $run,
         main_cost: .total_cost_usd, haiku_cost: $h.cost, haiku_calls: $h.n,
         cost: (.total_cost_usd + $h.cost),
         main_in: (.usage.input_tokens + .usage.cache_creation_input_tokens + .usage.cache_read_input_tokens),
         main_out: .usage.output_tokens, turns: .num_turns, secs: (.duration_ms / 1000),
         q: $q}' "$rdir/result.json" >> "$rows"
    done
  done

  jq -rs '
    def avg(f): (map(f) | map(select(. != null)) | if length == 0 then null else add / length end);
    def r(n): if . == null then "-" else (. * pow(10; n) | round / pow(10; n) | tostring) end;
    def pct(a; b): if a == null or b == null or a == 0 then "-" else (((b - a) / a * 100) | round | tostring) + "%" end;
    group_by(.id) | map(
      (map(select(.cond == "base"))) as $b | (map(select(.cond == "shunt"))) as $s |
      { id: .[0].id,
        bc: ($b | avg(.cost)), sc: ($s | avg(.cost)),
        bt: ($b | avg(.main_in)), st: ($s | avg(.main_in)),
        bs: ($b | avg(.secs)), ss: ($s | avg(.secs)),
        bq: ($b | avg(.q.correctness)), sq: ($s | avg(.q.correctness)),
        bk: ($b | avg(.q.completeness)), sk: ($s | avg(.q.completeness)),
        deleg: ($s | map(select(.haiku_calls > 0)) | length), sn: ($s | length) }
    ) as $t |
    "| tarefa | custo base | custo shunt | Δ custo | tokens Opus base | tokens Opus shunt | tempo base | tempo shunt | correção base | correção shunt | completude base | completude shunt | delegou |",
    "|---|---|---|---|---|---|---|---|---|---|---|---|---|",
    ($t[] | "| \(.id) | $\(.bc|r(3)) | $\(.sc|r(3)) | \(pct(.bc; .sc)) | \(.bt|r(0)) | \(.st|r(0)) | \(.bs|r(0))s | \(.ss|r(0))s | \(.bq|r(1)) | \(.sq|r(1)) | \(.bk|r(1)) | \(.sk|r(1)) | \(.deleg)/\(.sn) |"),
    "",
    ( { bc: ($t | map(.bc) | add), sc: ($t | map(.sc) | add),
        bq: ($t | map(.bq) | map(select(. != null)) | if length > 0 then add / length else null end),
        sq: ($t | map(.sq) | map(select(. != null)) | if length > 0 then add / length else null end) } |
      "**Total (média por tarefa somada):** base $\(.bc|r(3)) · shunt $\(.sc|r(3)) · Δ \(pct(.bc; .sc)) · correção média base \(.bq|r(1)) vs shunt \(.sq|r(1))")
  ' "$rows" | tee "$OUT/report.md"
}

case "$cmd" in
  run) do_run ;;
  judge) do_judge ;;
  report) do_report ;;
  all) do_run; do_judge; do_report ;;
  *) sed -n '2,12p' "$0"; exit 1 ;;
esac
