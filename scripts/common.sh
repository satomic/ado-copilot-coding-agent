#!/usr/bin/env bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Azure DevOps API base URL (default to Azure DevOps Services)
# Remove trailing slash if present
export ADO_ORG_URL="${ADO_ORG_URL:-https://dev.azure.com}"
ADO_ORG_URL="${ADO_ORG_URL%/}"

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
  
  echo "[DEBUG] API Call: $method $url" >&2
  
  local response
  local http_code
  local tmp_file=""
  
  if [ -n "$data" ]; then
    # Write data to temp file to avoid shell escaping issues
    tmp_file=$(mktemp)
    echo "$data" > "$tmp_file"
    echo "[DEBUG] Request payload: $data" >&2
    
    response=$(curl --silent --show-error --write-out "\n%{http_code}" \
      --connect-timeout 30 \
      --max-time 60 \
      --request "$method" \
      --header "$auth_header" \
      --header "Content-Type: application/json; charset=utf-8" \
      --data-binary "@$tmp_file" \
      "$url" 2>&1)
    
    rm -f "$tmp_file"
  else
    response=$(curl --silent --show-error --write-out "\n%{http_code}" \
      --connect-timeout 30 \
      --max-time 60 \
      --request "$method" \
      --header "$auth_header" \
      --header "Content-Type: application/json; charset=utf-8" \
      "$url" 2>&1)
  fi
  
  local curl_exit_code=$?
  if [ $curl_exit_code -ne 0 ]; then
    echo "[ERROR] curl failed with exit code $curl_exit_code" >&2
    echo "[ERROR] curl output: $response" >&2
    return 1
  fi
  
  http_code=$(echo "$response" | tail -n1)
  body=$(echo "$response" | sed '$d')
  
  if [[ "$http_code" -ge 200 && "$http_code" -lt 300 ]]; then
    echo "$body"
    return 0
  else
    echo "[ERROR] API call failed with HTTP $http_code" >&2
    echo "[ERROR] Response: $body" >&2
    return 1
  fi
}

# Helper function to post a comment to a work item
post_work_item_comment() {
  local work_item_id="$1"
  local comment_text="$2"
  
  local api_url="${ADO_ORG_URL}/${TARGET_PROJECT_NAME}/_apis/wit/workItems/${work_item_id}/comments?api-version=7.0-preview.3"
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
