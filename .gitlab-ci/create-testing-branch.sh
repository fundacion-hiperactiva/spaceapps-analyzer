#!/usr/bin/env bash
set -euo pipefail

: "${CI_API_V4_URL:?CI_API_V4_URL is required}"
: "${CI_PROJECT_ID:?CI_PROJECT_ID is required}"
: "${CI_COMMIT_SHA:?CI_COMMIT_SHA is required}"
AUTH_HEADER="JOB-TOKEN: ${CI_JOB_TOKEN:-}"
if [[ -n "${GITLAB_PERSONAL_ACCESS_TOKEN:-}" ]]; then
  AUTH_HEADER="PRIVATE-TOKEN: ${GITLAB_PERSONAL_ACCESS_TOKEN}"
fi
endpoint="${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/repository/branches/testing"
status="$(curl --silent --output /dev/null --write-out '%{http_code}' --header "${AUTH_HEADER}" "${endpoint}")"
case "${status}" in
  404)
    echo "Creating testing from ${CI_COMMIT_SHA}."
    curl --silent --show-error --fail --request POST --header "${AUTH_HEADER}" \
      --data-urlencode branch=testing --data-urlencode "ref=${CI_COMMIT_SHA}" \
      "${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/repository/branches" >/dev/null
    ;;
  200)
    echo "Advancing testing only if it is an ancestor of ${CI_COMMIT_SHA}."
    if [[ "$(git rev-parse --is-shallow-repository)" == "true" ]]; then
      git fetch --unshallow origin
    fi
    git fetch origin +refs/heads/testing:refs/remotes/origin/testing
    if ! git merge-base --is-ancestor refs/remotes/origin/testing "${CI_COMMIT_SHA}"; then
      if [[ "${CI_COMMIT_BRANCH:-}" != "develop" ]]; then
        echo "ERROR: only develop can be promoted to testing." >&2
        exit 1
      fi
      current="$(git ls-remote origin refs/heads/develop | awk '{print $1}')"
      if [[ "${current}" != "${CI_COMMIT_SHA}" ]]; then
        echo "ERROR: develop moved since this pipeline; leave promotion to the newer pipeline." >&2
        exit 1
      fi
      list="$(curl --silent --show-error --fail --header "${AUTH_HEADER}" \
        "${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/merge_requests?state=opened&source_branch=develop&target_branch=testing")"
      if [[ "${list}" == *'"iid"'* ]]; then
        echo "A develop-to-testing merge request already exists."
        exit 0
      fi
      echo "testing diverged; creating a Gitflow merge request instead of rewriting history."
      curl --silent --show-error --fail --request POST --header "${AUTH_HEADER}" \
        --data-urlencode source_branch=develop --data-urlencode target_branch=testing \
        --data-urlencode "title=Promote develop to testing (${CI_COMMIT_SHORT_SHA:-unknown})" \
        --data remove_source_branch=false "${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/merge_requests" >/dev/null
      exit 0
    fi
    ssh_url="${CI_PROJECT_SSH_URL:-}"
    if [[ -z "${ssh_url}" && "${CI_SERVER_HOST:-}" == "git.opdo.group" ]]; then
      : "${CI_PROJECT_PATH:?CI_PROJECT_PATH is required for SSH promotion}"
      ssh_url="git@gitlab.opdo.group:${CI_PROJECT_PATH}.git"
    fi
    if [[ -z "${ssh_url}" ]]; then
      echo "ERROR: CI_PROJECT_SSH_URL is required to push testing." >&2
      exit 1
    fi
    git push "${ssh_url}" "${CI_COMMIT_SHA}:refs/heads/testing"
    ;;
  *)
    echo "ERROR: cannot inspect testing branch (HTTP ${status})." >&2
    exit 1
    ;;
esac
