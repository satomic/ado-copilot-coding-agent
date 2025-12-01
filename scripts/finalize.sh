#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "${SCRIPT_DIR}/common.sh"

cd "${REPO_ROOT}"

require_env ADO_PAT
require_env TARGET_PROJECT_NAME
require_env TARGET_WORK_ITEM_ID
require_env NEW_PR_ID

echo "[INFO] Finalizing automation workflow..."

if [ ! -f repo-b/todo_completed.md ]; then
  echo "[WARN] todo_completed.md not found, using original todo.md"
  cp todo.md ./todo_completed.md
else
  cp repo-b/todo_completed.md ./todo_completed.md
fi

TODO_BODY="$(cat todo_completed.md)"

# Build updated PR description preserving pipeline and work item links
PR_DESC="## TODO
${TODO_BODY}

---
- Original work item: ${WORK_ITEM_URL:-unknown}"

if [ -n "${BUILD_BUILDURI:-}" ]; then
  PR_DESC="${PR_DESC}
- 🔗 Copilot Coding Session: ${BUILD_BUILDURI}"
elif [ -n "${SYSTEM_TEAMFOUNDATIONCOLLECTIONURI:-}" ] && [ -n "${SYSTEM_TEAMPROJECT:-}" ] && [ -n "${BUILD_BUILDID:-}" ]; then
  PIPELINE_URL="${SYSTEM_TEAMFOUNDATIONCOLLECTIONURI}${SYSTEM_TEAMPROJECT}/_build/results?buildId=${BUILD_BUILDID}"
  PR_DESC="${PR_DESC}
- 🔗 Copilot Coding Session: ${PIPELINE_URL}"
fi

echo "[INFO] Updating PR ${NEW_PR_ID} description..."

# Azure DevOps API base
API_BASE="${ADO_ORG_URL}/${TARGET_PROJECT_NAME}/_apis/git/repositories/${TARGET_REPO_NAME}"

# Update PR description
UPDATE_PR_URL="${API_BASE}/pullrequests/${NEW_PR_ID}?api-version=7.1"
UPDATE_PR_PAYLOAD=$(jq -n --arg description "$PR_DESC" '{"description": $description}')

if ! ado_api_call "PATCH" "${UPDATE_PR_URL}" "${UPDATE_PR_PAYLOAD}" > /dev/null; then
  echo "[ERROR] Failed to update PR description" >&2
  exit 1
fi

# Optionally add reviewer if we have the work item author info
# Note: In Azure DevOps, reviewers are added differently than in GitLab

echo "[INFO] Posting completion comment to work item ${TARGET_WORK_ITEM_ID}..."

COMPLETION_COMMENT="🤖 Copilot Coding completed, the latest TODO has been synced to [Pull Request](${NEW_PR_URL}) 👈"

if ! post_work_item_comment "${TARGET_WORK_ITEM_ID}" "${COMPLETION_COMMENT}" > /dev/null; then
  echo "[ERROR] Failed to post work item comment" >&2
  exit 1
fi

echo "[INFO] Finalization completed successfully"
echo "  PR: ${NEW_PR_URL}"
echo "  Work Item: ${WORK_ITEM_URL}"

