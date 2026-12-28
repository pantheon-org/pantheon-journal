#!/usr/bin/env bash
#
# set-issue-fields.sh <issue> <Field>=<Option>...
#
# Sets single-select issue fields (Priority, Effort, Readiness) on an issue the workflow just filed, so the issue passes
# `backlog check` and, with Readiness `Ready`, is ranked on the backlog page (#717). One REST call per field, the same call
# issue-review-apply.sh makes for Readiness: POST repos/{repo}/issues/{n}/issue-field-values with the numeric field id and the
# option's name. A refused or failed write is a warning and the script exits 0: the issue stays filed, and `backlog check` names it.
#
# Env: GH_TOKEN (a token that may write issues), GH_REPO (owner/name), and the organisation's numeric field ids, which are account
#      settings passed by the workflow: PRIORITY_FIELD_ID, EFFORT_FIELD_ID, READINESS_FIELD_ID. A field whose id is not set is
#      skipped with a warning.
#
# Exit: 0 when every write was attempted (each failure a warning), 2 on a usage error.

set -euo pipefail

usage() {
  echo "usage: set-issue-fields.sh <issue> <Priority|Effort|Readiness>=<option>..." >&2
  exit 2
}

: "${GH_REPO:?GH_REPO is needed}"
[ "$#" -ge 2 ] || usage
issue="$1"
shift
case "$issue" in '' | *[!0-9]*) usage ;; esac

for pair in "$@"; do
  name="${pair%%=*}"
  value="${pair#*=}"
  [ "$name" != "$pair" ] && [ -n "$value" ] || usage
  case "$name" in
  Priority) id_var=PRIORITY_FIELD_ID ;;
  Effort) id_var=EFFORT_FIELD_ID ;;
  Readiness) id_var=READINESS_FIELD_ID ;;
  *)
    echo "unknown field: $name" >&2
    exit 2
    ;;
  esac
  id="${!id_var:-}"
  case "$id" in
  '' | *[!0-9]*)
    echo "::warning::$id_var is not set; $name left unset on #$issue."
    continue
    ;;
  esac
  payload="$(jq -cn --argjson id "$id" --arg value "$value" '{issue_field_values: [{field_id: $id, value: $value}]}')"
  if ! error="$(printf '%s' "$payload" | gh api -X POST "repos/$GH_REPO/issues/$issue/issue-field-values" --input - 2>&1 > /dev/null)"; then
    echo "::warning::Could not set $name to $value on #$issue: $error"
  fi
done
