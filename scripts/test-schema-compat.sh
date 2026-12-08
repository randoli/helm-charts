#!/usr/bin/env bash
# Schema compatibility test for charts/randoli-agent/values.schema.json.
#
# The schema must not reject values the chart renders without it. For every
# case in scripts/schema-compat/cases.txt:
#
#   pass  The case must render WITHOUT a schema (helm template
#         --skip-schema-validation). If it does, it must also render WITH the
#         schema. A case whose baseline fails is reported as a broken case.
#   fail  The case must be rejected by schema validation (proves the schema
#         still checks something). The baseline is not required to render.
#
# Requires Helm >= 3.16 (--skip-schema-validation) and vendored subcharts
# (./scripts/build-subcharts.sh or `make subcharts`).
#
# Usage: scripts/test-schema-compat.sh [-v] [case-name-filter]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHART="$REPO_ROOT/charts/randoli-agent"
CASES_DIR="$REPO_ROOT/scripts/schema-compat"
CASES_FILE="$CASES_DIR/cases.txt"
# The kubescape subchart requires securityScans.kubescape-operator.ksNamespace
# to match the release namespace; render in the chart's default.
NAMESPACE="randoli-agents"
SCHEMA_ERR="values don't meet the specifications of the schema"

verbose=0
if [[ "${1:-}" == "-v" ]]; then verbose=1; shift; fi
filter="${1:-}"

if ! helm template --help 2>/dev/null | grep -q -- '--skip-schema-validation'; then
  echo "error: this Helm ($(helm version --short)) has no --skip-schema-validation; need Helm >= 3.16" >&2
  exit 2
fi
if ! compgen -G "$CHART/charts/*.tgz" >/dev/null; then
  echo "error: no vendored subcharts in $CHART/charts; run ./scripts/build-subcharts.sh first" >&2
  exit 2
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

render() { # render <outfile> <args...>
  local out="$1"; shift
  helm template compat "$CHART" --namespace "$NAMESPACE" "$@" >/dev/null 2>"$out"
}

total=0; failed=0
while IFS= read -r line || [[ -n "$line" ]]; do
  [[ -z "${line// }" || "$line" =~ ^[[:space:]]*# ]] && continue
  IFS='|' read -r expect name argstr <<<"$line"
  expect="$(echo "$expect" | xargs)"; name="$(echo "$name" | xargs)"
  [[ -n "$filter" && "$name" != *"$filter"* ]] && continue
  # Arguments are whitespace-separated (values must not contain spaces).
  # @file is a values file under scripts/schema-compat/.
  read -r -a raw <<<"$argstr"
  args=()
  for a in "${raw[@]+"${raw[@]}"}"; do
    if [[ "$a" == @* ]]; then args+=("$CASES_DIR/${a#@}"); else args+=("$a"); fi
  done
  total=$((total + 1))

  base_rc=0; render "$tmp/base" --skip-schema-validation "${args[@]+"${args[@]}"}" || base_rc=$?
  with_rc=0; render "$tmp/with" "${args[@]+"${args[@]}"}" || with_rc=$?

  status="ok"; detail=""
  case "$expect" in
    pass)
      if (( base_rc != 0 )); then
        status="BROKEN CASE"; detail="does not render even without the schema:"$'\n'"$(grep -v Warning "$tmp/base" | head -5)"
      elif (( with_rc != 0 )); then
        status="REGRESSION"; detail="renders without the schema but the schema rejects it:"$'\n'"$(grep -v Warning "$tmp/with" | head -8)"
      fi ;;
    fail)
      if (( with_rc == 0 )); then
        status="NOT REJECTED"; detail="expected the schema to reject this case, but it rendered"
      elif ! grep -q "$SCHEMA_ERR" "$tmp/with"; then
        status="WRONG FAILURE"; detail="failed, but not on schema validation:"$'\n'"$(grep -v Warning "$tmp/with" | head -5)"
      fi ;;
    *)
      status="BROKEN CASE"; detail="unknown expectation '$expect' (use pass|fail)" ;;
  esac

  if [[ "$status" == "ok" ]]; then
    (( verbose )) && printf 'ok    %-5s %s\n' "$expect" "$name"
  else
    failed=$((failed + 1))
    printf '%s  %-5s %s  [%s]\n%s\n\n' "$status" "$expect" "$name" "$argstr" "$(sed 's/^/    /' <<<"$detail")"
  fi
done <"$CASES_FILE"

echo "schema-compat: $((total - failed))/$total cases ok"
(( total > 0 )) || { echo "error: no cases matched" >&2; exit 2; }
(( failed == 0 ))
