#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "${SCRIPT_DIR}/common.sh"

cd "${REPO_ROOT}"

require_env ADO_PAT
require_env TARGET_PROJECT_NAME
require_env TARGET_REPO_NAME
require_env TARGET_BRANCH
require_env NEW_BRANCH_NAME

echo "[INFO] Creating pull request for branch ${NEW_BRANCH_NAME}..."

# Azure DevOps API base
API_BASE="${ADO_ORG_URL}/${TARGET_PROJECT_NAME}/_apis/git/repositories/${TARGET_REPO_NAME}"

echo "[INFO] Ensuring branch ${NEW_BRANCH_NAME} exists..."

# Get the commit ID of the target branch to create the new branch from
TARGET_REF_URL="${API_BASE}/refs?filter=heads/${TARGET_BRANCH}&api-version=7.1"
TARGET_REF_RESPONSE=$(ado_api_call "GET" "${TARGET_REF_URL}" || echo "{}")
TARGET_COMMIT_ID=$(echo "$TARGET_REF_RESPONSE" | jq -r '.value[0].objectId // empty')

if [ -z "$TARGET_COMMIT_ID" ]; then
  echo "[WARN] Could not get target branch commit ID, branch may already exist"
else
  # Create new branch
  CREATE_REF_URL="${API_BASE}/refs?api-version=7.1"
  CREATE_REF_PAYLOAD=$(jq -n \
    --arg name "refs/heads/${NEW_BRANCH_NAME}" \
    --arg newObjectId "$TARGET_COMMIT_ID" \
    --arg oldObjectId "0000000000000000000000000000000000000000" \
    '[{"name": $name, "newObjectId": $newObjectId, "oldObjectId": $oldObjectId}]')
  
  if ado_api_call "POST" "${CREATE_REF_URL}" "${CREATE_REF_PAYLOAD}" > /dev/null 2>&1; then
    echo "[INFO] Branch created"
  else
    echo "[INFO] Branch may already exist"
  fi
fi

TODO_BODY="$(cat todo.md)"

# Build PR description with pipeline link
PR_DESC="## TODO
${TODO_BODY}

---
- Original work item: ${WORK_ITEM_URL:-unknown}"

if [ -n "${BUILD_BUILDID:-}" ]; then
  # Construct pipeline URL from ADO_ORG_URL and TARGET_PROJECT_NAME
  PIPELINE_URL="${ADO_ORG_URL}/${TARGET_PROJECT_NAME}/_build/results?buildId=${BUILD_BUILDID}"
  PR_DESC="${PR_DESC}
- Copilot Coding Session: ${PIPELINE_URL}"
fi

PR_TITLE="Copilot Generated PR for work item #${TARGET_WORK_ITEM_ID:-unknown}"

echo "[INFO] Checking for existing pull requests..."

# Check if PR already exists for this source and target branch
CHECK_PR_URL="${API_BASE}/pullrequests?searchCriteria.sourceRefName=refs/heads/${NEW_BRANCH_NAME}&searchCriteria.targetRefName=refs/heads/${TARGET_BRANCH}&searchCriteria.status=active&api-version=7.1"
EXISTING_PR_RESPONSE=$(ado_api_call "GET" "${CHECK_PR_URL}" || echo '{"value":[]}')
EXISTING_PR_COUNT=$(echo "$EXISTING_PR_RESPONSE" | jq -r '.value | length')

if [ "$EXISTING_PR_COUNT" -gt 0 ]; then
  echo "[WARN] Active pull request already exists for branch ${NEW_BRANCH_NAME} -> ${TARGET_BRANCH}"
  
  # Extract PR details
  EXISTING_PR_ID=$(echo "$EXISTING_PR_RESPONSE" | jq -r '.value[0].pullRequestId')
  EXISTING_PR_TITLE=$(echo "$EXISTING_PR_RESPONSE" | jq -r '.value[0].title')
  EXISTING_PR_URL="${ADO_ORG_URL}/${TARGET_PROJECT_NAME}/_git/${TARGET_REPO_NAME}/pullrequest/${EXISTING_PR_ID}"
  
  echo "[INFO] Existing PR #${EXISTING_PR_ID}: ${EXISTING_PR_TITLE}"
  echo "[INFO] PR URL: ${EXISTING_PR_URL}"
  
  # Save PR info to pr.json for consistency with create flow
  echo "$EXISTING_PR_RESPONSE" | jq '.value[0]' > pr.json
  
  # Post comment to work item
  EXISTING_PR_COMMENT="✅ **Pull Request Already Exists**

A pull request for this work item already exists:

**PR #${EXISTING_PR_ID}**: [${EXISTING_PR_TITLE}](${EXISTING_PR_URL})

**Branch**: \`${NEW_BRANCH_NAME}\` → \`${TARGET_BRANCH}\`

---

📝 **To update this PR**, please:
1. Go to the [PR page](${EXISTING_PR_URL})
2. Mention **@${COPILOT_AGENT_USERNAME:-copilot}** in a comment with your instructions
3. Copilot will automatically update the PR based on your feedback

**Note**: The workflow has been stopped to avoid duplicate work. Please use PR comments for further updates."
  
  if [ -n "${TARGET_WORK_ITEM_ID:-}" ]; then
    echo "[INFO] Posting comment to work item #${TARGET_WORK_ITEM_ID}..."
    if post_work_item_comment "${TARGET_WORK_ITEM_ID}" "${EXISTING_PR_COMMENT}" > /dev/null; then
      echo "[INFO] Comment posted successfully"
    else
      echo "[WARN] Failed to post comment to work item" >&2
    fi
  fi
  
  # Create pr.env file for downstream steps
  echo "NEW_PR_ID=${EXISTING_PR_ID}" > pr.env
  echo "NEW_PR_URL=${EXISTING_PR_URL}" >> pr.env
  echo "PR_ALREADY_EXISTS=true" >> pr.env
  
  echo "[INFO] Workflow will be terminated to avoid duplicate work"
  echo "##vso[task.complete result=SucceededWithIssues;]Pull request already exists. Use PR comments to update."
  exit 0
fi

echo "[INFO] No existing pull request found. Creating new PR: ${PR_TITLE}..."

# Create Pull Request
CREATE_PR_URL="${API_BASE}/pullrequests?api-version=7.1"
CREATE_PR_PAYLOAD=$(jq -n \
  --arg sourceRefName "refs/heads/${NEW_BRANCH_NAME}" \
  --arg targetRefName "refs/heads/${TARGET_BRANCH}" \
  --arg title "$PR_TITLE" \
  --arg description "$PR_DESC" \
  '{
    "sourceRefName": $sourceRefName,
    "targetRefName": $targetRefName,
    "title": $title,
    "description": $description
  }')

if ! ado_api_call "POST" "${CREATE_PR_URL}" "${CREATE_PR_PAYLOAD}" > pr.json; then
  echo "[ERROR] Failed to create pull request" >&2
  exit 1
fi

echo "[INFO] Parsing pull request response..."
python3 <<'PY'
import json
import os
from pathlib import Path

data = json.loads(Path("pr.json").read_text(encoding="utf-8"))
pr_id = data.get("pullRequestId")
repo = data.get("repository", {})
project = repo.get("project", {}).get("name", os.environ.get("TARGET_PROJECT_NAME", ""))
repo_name = repo.get("name", os.environ.get("TARGET_REPO_NAME", ""))
org_url = os.environ.get("ADO_ORG_URL", "https://dev.azure.com")

if not pr_id:
    raise SystemExit("Pull request creation failed")

pr_url = f"{org_url}/{project}/_git/{repo_name}/pullrequest/{pr_id}"
Path("pr.env").write_text(f"NEW_PR_ID={pr_id}\nNEW_PR_URL={pr_url}\n", encoding="utf-8")
PY

echo "[INFO] Pull request created successfully"
echo "  PR ID: $(grep NEW_PR_ID= pr.env | cut -d= -f2)"
echo "  PR URL: $(grep NEW_PR_URL= pr.env | cut -d= -f2)"

