#!/usr/bin/env bash
set -euo pipefail

# The testing commit already passed QA; never rewrite it while opening the MR.
if [[ -n "${HVER_GITLAB_TOKEN:-}" ]]; then
  AUTH_HEADER="PRIVATE-TOKEN: ${HVER_GITLAB_TOKEN}"
elif [[ -n "${GITLAB_PERSONAL_ACCESS_TOKEN:-}" ]]; then
  AUTH_HEADER="PRIVATE-TOKEN: ${GITLAB_PERSONAL_ACCESS_TOKEN}"
else
  echo "ERROR: HVER_GITLAB_TOKEN or GITLAB_PERSONAL_ACCESS_TOKEN is required to create merge requests." >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq is required but not installed." >&2
  exit 1
fi

testing_sha="$(curl --fail --silent --show-error --header "${AUTH_HEADER}" \
  "${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/repository/branches/testing" | jq -er '.commit.id')"
if [[ "${testing_sha}" != "${CI_COMMIT_SHA}" ]]; then
  echo "ERROR: testing moved since this pipeline started; refusing to promote an untested commit." >&2
  exit 1
fi

echo "Checking for existing merge requests from testing to main."
MR_LIST="$(curl --fail --silent --show-error --header "${AUTH_HEADER}" "${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/merge_requests?state=opened&source_branch=testing&target_branch=main")"
if [[ "$(printf '%s' "${MR_LIST}" | jq -er 'type == "array"')" != "true" ]]; then
  echo "ERROR: Invalid merge request list returned by GitLab." >&2
  exit 1
fi
if [[ "$(printf '%s' "${MR_LIST}" | jq 'length')" -gt 0 ]]; then
  echo "Merge request already exists; no action taken."
  exit 0
fi

comparison="$(curl --fail --silent --show-error --header "${AUTH_HEADER}" \
  "${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/repository/compare?from=main&to=testing")"
if [[ "$(printf '%s' "${comparison}" | jq -er '.compare_timeout == false')" != "true" ]]; then
  echo "ERROR: GitLab could not complete the branch comparison." >&2
  exit 1
fi
if [[ "$(printf '%s' "${comparison}" | jq -er '.commits | if type == "array" then length else error("invalid commits") end')" -eq 0 ]]; then
  echo "No commits to promote from testing to main."
  exit 0
fi

select_random_user() {
  local -a candidates=("$@")
  if [[ ${#candidates[@]} -eq 0 ]]; then
    return 1
  fi

  if command -v shuf >/dev/null 2>&1; then
    printf "%s\n" "${candidates[@]}" | shuf -n1
  else
    local idx=$((RANDOM % ${#candidates[@]}))
    printf "%s\n" "${candidates[$idx]}"
  fi
}

lookup_user_id() {
  local username="$1" response id
  if ! response="$(curl --silent --show-error --fail --header "${AUTH_HEADER}" \
    "${CI_API_V4_URL}/users?username=${username}")" || ! id="$(printf '%s' "${response}" | jq -r 'if type == "array" then (.[0].id // empty) else empty end')"; then
    echo "WARNING: Unable to look up GitLab user '${username}'." >&2
    return 0
  fi
  printf '%s' "${id}"
}

CURRENT_MILESTONE_TITLE="${CURRENT_MILESTONE_TITLE:-Flaming}"
encoded_milestone="$(printf '%s' "${CURRENT_MILESTONE_TITLE}" | jq -s -R -r @uri)"
milestone_id=""
if ! milestone_response="$(curl --silent --show-error --fail --header "${AUTH_HEADER}" \
  "${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/milestones?state=active&search=${encoded_milestone}")" || \
  ! milestone_id="$(printf '%s' "${milestone_response}" | jq -r --arg title "${CURRENT_MILESTONE_TITLE}" \
    'if type == "array" then (first(.[] | select(.title == $title) | .id) // empty) else empty end')"; then
  echo "WARNING: Unable to query project milestones." >&2
  milestone_id=""
fi

if [[ -z "${milestone_id}" ]]; then
  echo "WARNING: Unable to find milestone '${CURRENT_MILESTONE_TITLE}'."
fi

current_hour=$((10#$(date +%H)))
current_day=$(date +%u) # 1 (Mon) .. 7 (Sun)

declare -a candidates
if [[ "${current_day}" -ge 1 && "${current_day}" -le 5 && "${current_hour}" -ge 8 && "${current_hour}" -lt 13 ]]; then
  candidates=(hks-borges hks-lugones hks-saer hks-bonelli hks-cortazar)
else
  candidates=(hks-cortazar hks-bonelli)
fi

assignee_username="$(select_random_user "${candidates[@]}")"
reviewer_username="$(select_random_user "${candidates[@]}")"

assignee_id=""
if [[ -n "${assignee_username}" ]]; then
  assignee_id="$(lookup_user_id "${assignee_username}")"
fi

reviewer_id=""
if [[ -n "${reviewer_username}" ]]; then
  reviewer_id="$(lookup_user_id "${reviewer_username}")"
fi

echo "Creating merge request testing -> main."
curl_args=(
  --fail
  --header "${AUTH_HEADER}"
  --data-urlencode source_branch=testing
  --data-urlencode target_branch=main
  --data-urlencode title="Automated promotion testing -> main (${CI_COMMIT_SHORT_SHA})"
  --data remove_source_branch=false
)

if [[ -n "${milestone_id}" ]]; then
  curl_args+=(--data "milestone_id=${milestone_id}")
fi

if [[ -n "${assignee_id}" ]]; then
  curl_args+=(--data "assignee_id=${assignee_id}")
fi

if [[ -n "${reviewer_id}" ]]; then
  curl_args+=(--data "reviewer_ids[]=${reviewer_id}")
fi

curl "${curl_args[@]}" \
  "${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/merge_requests"
