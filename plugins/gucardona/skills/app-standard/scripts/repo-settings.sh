#!/usr/bin/env bash
# Apply or check the standard settings of a repository and its `master` ruleset (see references/ops.md).
# Usage: repo-settings.sh apply|check owner/repo[:profile] ...      profiles: app (default), skills
# CHECKS="a;b;c" replaces the profile's required checks. Needs the GitHub CLI, logged in with admin on the repo.
set -euo pipefail
set -f # the check names have spaces and parentheses; never glob them

here=$(cd "$(dirname "$0")" && pwd)
template="$here/../assets/ruleset-master.json"
actions_app=15368 # GitHub Actions: pins each check, so no other app can satisfy it

profile_checks() {
  case "$1" in
    app) echo "zizmor;lint;vuln;web;e2e;build;backend;analyze (go, autobuild);analyze (javascript-typescript, none)" ;;
    skills) echo "validate" ;;
    *) echo "unknown profile: $1 (app or skills)" >&2; exit 2 ;;
  esac
}

settings="allow_auto_merge=true allow_merge_commit=true allow_squash_merge=false allow_rebase_merge=false delete_branch_on_merge=true allow_update_branch=true"

checks_json() { # "a;b" -> {"context":"a","integration_id":N},{...}
  local out="" c IFS=';'
  for c in $1; do out+="${out:+,}{\"context\":\"$c\",\"integration_id\":$actions_app}"; done
  printf '%s' "$out"
}

sorted() { printf '%s' "$1" | tr ';' '\n' | LC_ALL=C sort | paste -sd';' -; }

fails=0
verdict() { # name expected got
  if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected $2, got $3"; fails=$((fails + 1)); fi
}

ruleset_id() { gh api "repos/$1/rulesets" --jq '[.[]|select(.name=="master")|.id][0] // empty'; }

check() { # repo checks
  local repo=$1 checks=$2 kv id
  for kv in $settings; do verdict "${kv%%=*}" "${kv#*=}" "$(gh api "repos/$repo" --jq ".${kv%%=*}")"; done
  id=$(ruleset_id "$repo")
  if [[ -z "$id" ]]; then echo "FAIL ruleset master: missing"; fails=$((fails + 1)); return; fi
  local r="repos/$repo/rulesets/$id"
  verdict "ruleset enforcement" active "$(gh api "$r" --jq .enforcement)"
  verdict "ruleset strict" true "$(gh api "$r" --jq '[.rules[]|select(.type=="required_status_checks")|.parameters.strict_required_status_checks_policy][0]')"
  verdict "ruleset merge methods" merge "$(gh api "$r" --jq '[.rules[]|select(.type=="pull_request")|.parameters.allowed_merge_methods[]]|join(",")')"
  verdict "ruleset checks" "$(sorted "$checks")" "$(gh api "$r" --jq "[.rules[]|select(.type==\"required_status_checks\")|.parameters.required_status_checks[]|select(.integration_id==$actions_app)|.context]|sort|join(\";\")")"
}

apply() { # repo checks
  local repo=$1 checks=$2 id body
  # shellcheck disable=SC2046 # one -F per setting, on purpose
  gh api -X PATCH "repos/$repo" $(for kv in $settings; do printf -- '-F %s ' "$kv"; done) >/dev/null
  echo "set  settings of $repo"
  body=$(sed "s|__CHECKS__|$(checks_json "$checks")|" "$template")
  id=$(ruleset_id "$repo")
  if [[ -z "$id" ]]; then gh api -X POST "repos/$repo/rulesets" --input - <<<"$body" >/dev/null; echo "set  ruleset master created"
  else gh api -X PUT "repos/$repo/rulesets/$id" --input - <<<"$body" >/dev/null; echo "set  ruleset master updated"; fi
}

mode=${1:-}; shift || true
[[ "$mode" == apply || "$mode" == check ]] && (($#)) || { sed -n '2,4p' "$0" >&2; exit 2; }
for spec in "$@"; do
  repo=${spec%%:*}; profile=app; [[ "$spec" == *:* ]] && profile=${spec#*:}
  checks=${CHECKS:-$(profile_checks "$profile")}
  echo "== $repo ($profile)"
  "$mode" "$repo" "$checks"
done
((fails == 0))
