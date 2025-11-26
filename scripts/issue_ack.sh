#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/common.sh
source "${SCRIPT_DIR}/common.sh"

cd "${REPO_ROOT}"

require_env ADO_PAT
require_env TARGET_PROJECT_NAME
require_env TARGET_WORK_ITEM_ID

echo "[INFO] Posting acknowledgment to work item ${TARGET_WORK_ITEM_ID}..."

# Build the note body with pipeline link if available
NOTE_BODY="👀 Got it! Copilot Coding task 🚀 started at $(date -Iseconds)."

if [ -n "${BUILD_BUILDURI:-}" ]; then
  NOTE_BODY="${NOTE_BODY}<br/><br/>---<br/><a href=\"${BUILD_BUILDURI}\">🔗 Copilot Coding Session</a>"
elif [ -n "${SYSTEM_TEAMFOUNDATIONCOLLECTIONURI:-}" ] && [ -n "${SYSTEM_TEAMPROJECT:-}" ] && [ -n "${BUILD_BUILDID:-}" ]; then
  PIPELINE_URL="${SYSTEM_TEAMFOUNDATIONCOLLECTIONURI}${SYSTEM_TEAMPROJECT}/_build/results?buildId=${BUILD_BUILDID}"
  NOTE_BODY="${NOTE_BODY}<br/><br/>---<br/><a href=\"${PIPELINE_URL}\">🔗 Copilot Coding Session</a>"
fi

if ! post_work_item_comment "${TARGET_WORK_ITEM_ID}" "${NOTE_BODY}" > /dev/null; then
  echo "[ERROR] Failed to post acknowledgment comment" >&2
  exit 1
fi

echo "[INFO] Acknowledgment posted successfully"

