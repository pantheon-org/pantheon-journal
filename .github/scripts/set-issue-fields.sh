#!/usr/bin/env bash
#
# set-issue-fields.sh <issue> <Field>=<Option>... [Status=planned]
#
# Sets single-select issue fields (Priority, Effort, Readiness) on an issue the workflow just filed, so the issue passes
# `backlog check` (#717). One REST call per field, the same call issue-review-apply.sh makes for Readiness:
# POST repos/{repo}/issues/{n}/issue-field-values with the numeric field id and the option's name.
# `Status=planned` also moves the issue's native Status from the backlog category, or from no Status, to the repository's first
# status in the planned category (`Todo` by default), so the backlog page ranks it (#866, ADR-0072). It is written last, after every
# field, and never lowers a Status. A read or write that is refused or fails is a warning and the script exits 0: the issue stays
# filed, with whatever could be set.
#
# Env: GH_TOKEN (a token that may write issues), GH_REPO (owner/name), and the organisation's numeric field ids, which are account
#      settings passed by the workflow: PRIORITY_FIELD_ID, EFFORT_FIELD_ID, READINESS_FIELD_ID. A field whose id is not set is
#      skipped with a warning.
#
# Exit: 0 when every write was attempted (each failure a warning), 2 on a usage error.

set -euo pipefail

usage() {
  echo "usage: set-issue-fields.sh <issue> <Priority|Effort|Readiness>=<option>... [Status=planned]" >&2
  exit 2
}

: "${GH_REPO:?GH_REPO is needed}"
[ "$#" -ge 2 ] || usage
issue="$1"
shift
case "$issue" in '' | *[!0-9]*) usage ;; esac

# move_to_planned: moves the issue up to the first planned status. Every failure is a warning.
move_to_planned() {
  local query mutation statuses key planned target error errors
  errors="$(mktemp)"
  # shellcheck disable=SC2016 # GraphQL variables, not shell ones
  query='query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) {
    issue(number: $number) { id status { category { key } } } planningStatuses(first: 50) { nodes { id name category { key } } } } }'
  # shellcheck disable=SC2016 # GraphQL variables, not shell ones
  mutation='mutation($issue: ID!, $status: ID!) { setIssueStatus(input: {issueId: $issue, statusId: $status}) { issue { number } } }'
  if ! statuses="$(gh api graphql -f query="$query" -f owner="${GH_REPO%/*}" -f name="${GH_REPO#*/}" -F number="$issue" 2> "$errors")"; then
    echo "::warning::Could not read the Status of #$issue: $(cat "$errors")"
    rm -f "$errors"
    return 0
  fi
  rm -f "$errors"
  if ! key="$(jq -er '.data.repository.issue | select(.id) | .status.category.key // "none"' <<< "$statuses" 2> /dev/null)"; then
    echo "::warning::Could not read the Status of #$issue: the answer names no issue."
    return 0
  fi
  case "$key" in backlog | none) ;; *) return 0 ;; esac
  planned="$(jq -c '[.data.repository.planningStatuses.nodes[]? | select(.category.key == "planned")][0] // empty' <<< "$statuses")"
  if [ -z "$planned" ]; then
    echo "::warning::The repository has no status in the planned category; the Status of #$issue is unchanged."
    return 0
  fi
  target="$(jq -r '.name' <<< "$planned")"
  if ! error="$(gh api graphql -f query="$mutation" -f issue="$(jq -r '.data.repository.issue.id' <<< "$statuses")" \
    -f status="$(jq -r '.id' <<< "$planned")" 2>&1 > /dev/null)"; then
    echo "::warning::Could not set the Status of #$issue to $target: $error"
  fi
}

move_status=""
for pair in "$@"; do
  name="${pair%%=*}"
  value="${pair#*=}"
  [ "$name" != "$pair" ] && [ -n "$value" ] || usage
  case "$name" in
  Priority) id_var=PRIORITY_FIELD_ID ;;
  Effort) id_var=EFFORT_FIELD_ID ;;
  Readiness) id_var=READINESS_FIELD_ID ;;
  Status)
    [ "$value" = planned ] || usage
    move_status=1
    continue
    ;;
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
[ -z "$move_status" ] || move_to_planned
