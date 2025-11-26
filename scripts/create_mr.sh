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

if [ -n "${BUILD_BUILDURI:-}" ]; then
  PR_DESC="${PR_DESC}
- [🔗 Copilot Coding Session](${BUILD_BUILDURI})"
elif [ -n "${SYSTEM_TEAMFOUNDATIONCOLLECTIONURI:-}" ] && [ -n "${SYSTEM_TEAMPROJECT:-}" ] && [ -n "${BUILD_BUILDID:-}" ]; then
  PIPELINE_URL="${SYSTEM_TEAMFOUNDATIONCOLLECTIONURI}${SYSTEM_TEAMPROJECT}/_build/results?buildId=${BUILD_BUILDID}"
  PR_DESC="${PR_DESC}
- [🔗 Copilot Coding Session](${PIPELINE_URL})"
fi

PR_TITLE="Copilot Generated PR for work item #${TARGET_WORK_ITEM_ID:-unknown}"

echo "[INFO] Creating pull request: ${PR_TITLE}..."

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

