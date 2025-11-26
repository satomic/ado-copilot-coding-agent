#!/usr/bin/env bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Azure DevOps API base URL (default to Azure DevOps Services)
export ADO_ORG_URL="${ADO_ORG_URL:-https://dev.azure.com}"

require_env() {
  local name="$1"
  if [[ -z "${!name:-}" ]]; then
    echo "Environment variable ${name} is required" >&2
    exit 1
  fi
}

# Helper function to make authenticated Azure DevOps API calls
ado_api_call() {
  local method="$1"
  local url="$2"
  local data="${3:-}"
  
  local auth_header
  auth_header="Authorization: Basic $(echo -n ":${ADO_PAT}" | base64)"
  
  if [ -n "$data" ]; then
    curl --silent --show-error --fail \
      --request "$method" \
      --header "$auth_header" \
      --header "Content-Type: application/json" \
      --data "$data" \
      "$url"
  else
    curl --silent --show-error --fail \
      --request "$method" \
      --header "$auth_header" \
      --header "Content-Type: application/json" \
      "$url"
  fi
}

# Helper function to post a comment to a work item
post_work_item_comment() {
  local work_item_id="$1"
  local comment_text="$2"
  
  local api_url="${ADO_ORG_URL}/${TARGET_PROJECT_NAME}/_apis/wit/workItems/${work_item_id}/comments?api-version=7.1-preview.4"
  local payload
  payload=$(jq -n --arg text "$comment_text" '{"text": $text}')
  
  ado_api_call "POST" "$api_url" "$payload"
}

# Helper function to post a comment to a PR
post_pr_comment() {
  local pr_id="$1"
  local comment_text="$2"
  local repo_name="${TARGET_REPO_NAME:-}"
  
  local api_url="${ADO_ORG_URL}/${TARGET_PROJECT_NAME}/_apis/git/repositories/${repo_name}/pullRequests/${pr_id}/threads?api-version=7.1"
  local payload
  payload=$(jq -n --arg text "$comment_text" '{
    "comments": [{"parentCommentId": 0, "content": $text, "commentType": 1}],
    "status": 1
  }')
  
  ado_api_call "POST" "$api_url" "$payload"
}
