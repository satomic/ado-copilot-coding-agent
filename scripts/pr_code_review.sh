#!/usr/bin/env bash
set -euo pipefail

echo "[DEBUG] ===== Script Started: pr_code_review.sh ====="
echo "[DEBUG] Bash version: ${BASH_VERSION}"
echo "[DEBUG] Working directory: $(pwd)"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
echo "[DEBUG] Script directory: ${SCRIPT_DIR}"

# shellcheck source=scripts/common.sh
source "${SCRIPT_DIR}/common.sh"
echo "[DEBUG] Sourced common.sh successfully"

cd "${REPO_ROOT}"
echo "[DEBUG] Changed to REPO_ROOT: ${REPO_ROOT}"

echo "[DEBUG] ===== Environment Variable Check ====="
require_env ADO_PAT
echo "[DEBUG] ADO_PAT: ${ADO_PAT:0:10}... (truncated)"
require_env TARGET_REPO_URL
echo "[DEBUG] TARGET_REPO_URL: ${TARGET_REPO_URL}"
require_env TARGET_BRANCH
echo "[DEBUG] TARGET_BRANCH: ${TARGET_BRANCH}"
require_env SOURCE_BRANCH
echo "[DEBUG] SOURCE_BRANCH: ${SOURCE_BRANCH}"
require_env TARGET_PR_ID
echo "[DEBUG] TARGET_PR_ID: ${TARGET_PR_ID}"
require_env TARGET_PROJECT_NAME
echo "[DEBUG] TARGET_PROJECT_NAME: ${TARGET_PROJECT_NAME}"
require_env TARGET_REPO_NAME
echo "[DEBUG] TARGET_REPO_NAME: ${TARGET_REPO_NAME}"
require_env PR_TITLE
echo "[DEBUG] PR_TITLE: ${PR_TITLE}"

echo "[DEBUG] Checking for copilot CLI..."
if ! command -v copilot >/dev/null; then
  echo "[ERROR] copilot CLI not found in PATH" >&2
  echo "[DEBUG] PATH: $PATH" >&2
  exit 1
fi
echo "[DEBUG] Copilot CLI found at: $(which copilot)"

echo "[INFO] Starting code review for PR #${TARGET_PR_ID}: ${PR_TITLE}"

# Post acknowledgment comment to PR
echo "[DEBUG] ===== Posting Acknowledgment ====="
echo "[INFO] Posting acknowledgment to PR ${TARGET_PR_ID}..."

NOTE_BODY="👀 Copilot Code Review started at $(date -Iseconds)..."

if [ -n "${BUILD_BUILDID:-}" ]; then
  # Construct pipeline URL from ADO_ORG_URL and TARGET_PROJECT_NAME
  PIPELINE_URL="${ADO_ORG_URL}/${TARGET_PROJECT_NAME}/_build/results?buildId=${BUILD_BUILDID}"
  NOTE_BODY="${NOTE_BODY}<br/><br/><a href=\"${PIPELINE_URL}\">Copilot Review Session</a>"
  echo "[DEBUG] Built pipeline URL: ${PIPELINE_URL}"
fi

echo "[DEBUG] Calling post_pr_comment..."
if ! post_pr_comment "${TARGET_PR_ID}" "${NOTE_BODY}" 2>&1; then
  echo "[WARN] Failed to post acknowledgment comment" >&2
else
  echo "[INFO] Acknowledgment posted successfully"
fi

echo "[DEBUG] ===== Repository Clone Phase ====="
echo "[DEBUG] Generating authenticated repository URL..."

if ! python3 <<'PY' > authed_repo_url.txt 2>&1
import os
from urllib.parse import quote, urlparse, urlunparse

token = os.environ["ADO_PAT"]
repo = os.environ["TARGET_REPO_URL"]
parsed = urlparse(repo)

# Remove any existing username from netloc
netloc = parsed.netloc
if '@' in netloc:
    netloc = netloc.split('@', 1)[1]

# Azure DevOps uses PAT as password with empty username or any username
netloc = f"pat:{quote(token, safe='')}@{netloc}"
authed = urlunparse((parsed.scheme, netloc, parsed.path, parsed.params, parsed.query, parsed.fragment))
print(authed)
PY
then
  echo "[ERROR] Failed to generate authenticated URL" >&2
  cat authed_repo_url.txt >&2
  exit 1
fi

AUTHED_URL="$(cat authed_repo_url.txt)"
echo "[DEBUG] Repository URL prepared (credentials hidden)"

if [ -d repo-review ]; then
  echo "[DEBUG] Removing existing repo-review directory..."
  rm -rf repo-review
fi

echo "[DEBUG] Cloning repository..."
if ! GIT_TERMINAL_PROMPT=0 git clone "${AUTHED_URL}" repo-review 2>&1; then
  echo "[ERROR] Git clone command failed" >&2
  exit 1
fi

echo "[DEBUG] Repository cloned successfully to repo-review"
cd repo-review

echo "[DEBUG] Fetching PR changes..."
# Fetch both branches
if ! git fetch origin "${SOURCE_BRANCH}" "${TARGET_BRANCH}" 2>&1; then
  echo "[ERROR] Failed to fetch branches" >&2
  exit 1
fi

# Checkout source branch
echo "[DEBUG] Checking out source branch ${SOURCE_BRANCH}..."
if ! git checkout "${SOURCE_BRANCH}" 2>&1; then
  echo "[ERROR] Failed to checkout source branch ${SOURCE_BRANCH}" >&2
  exit 1
fi

echo "[DEBUG] Getting diff between ${TARGET_BRANCH} and ${SOURCE_BRANCH}..."

# Get the diff stats
DIFF_STATS=$(git diff origin/"${TARGET_BRANCH}"...origin/"${SOURCE_BRANCH}" --stat 2>&1 || echo "Unable to generate diff stats")
echo "[DEBUG] Diff stats:"
echo "${DIFF_STATS}"

# Get list of changed files
CHANGED_FILES=$(git diff origin/"${TARGET_BRANCH}"...origin/"${SOURCE_BRANCH}" --name-only 2>&1 || echo "")
echo "[DEBUG] Changed files:"
echo "${CHANGED_FILES}"

# Get full diff (limited to avoid token overflow)
FULL_DIFF=$(git diff origin/"${TARGET_BRANCH}"...origin/"${SOURCE_BRANCH}" 2>&1 | head -n 500 || echo "Unable to generate diff")

# Count changes
NUM_FILES=$(echo "${CHANGED_FILES}" | grep -c . || echo 0)
echo "[INFO] Found ${NUM_FILES} changed file(s)"

# Build review prompt
REVIEW_PROMPT="You are GitHub Copilot CLI acting as a code reviewer.

Pull Request Information:
- Title: ${PR_TITLE}
- Source Branch: ${SOURCE_BRANCH}
- Target Branch: ${TARGET_BRANCH}
- Files Changed: ${NUM_FILES}

Changed Files:
${CHANGED_FILES}

Diff Summary:
${DIFF_STATS}

Full Diff (first 500 lines):
${FULL_DIFF}

Your Task:
Perform a comprehensive code review of this pull request. Focus on:

1. **Code Quality**: Check for code smells, anti-patterns, and best practices
2. **Security**: Identify potential security vulnerabilities
3. **Performance**: Look for performance issues or inefficiencies
4. **Testing**: Assess if changes are testable and if tests are needed
5. **Documentation**: Check if code is well-documented
6. **Style**: Verify adherence to coding standards

Output Format:
Generate a structured code review in markdown format with these sections:

### 📋 Summary
Brief overview of the changes

### ✅ Strengths
What was done well

### ⚠️ Issues Found
List any issues with severity (Critical/Major/Minor)

### 💡 Suggestions
Recommendations for improvement

### 🧪 Testing Recommendations
What should be tested

Write your review to a file named 'code_review.md'. Be constructive, specific, and provide actionable feedback.

Generate the code review now."

echo "[INFO] Invoking Copilot for code review (timeout: 600s)..."
echo "[DEBUG] Review prompt length: ${#REVIEW_PROMPT} characters"

if timeout 3600 copilot -p "$REVIEW_PROMPT" --allow-all-tools > review_raw.txt 2>&1; then
  echo "[INFO] Copilot code review completed"
  echo "[DEBUG] Raw output size: $(wc -c < review_raw.txt) bytes"
  
  # Clean ANSI escape sequences
  sed -E 's/\x1B\[[0-9;]*[A-Za-z]//g' review_raw.txt | tr -d '\r' > review_clean.txt
  mv review_clean.txt review_raw.txt
else
  EXIT_CODE=$?
  echo "[ERROR] Copilot review failed with exit code ${EXIT_CODE}" >&2
  if [ $EXIT_CODE -eq 124 ]; then
    echo "[ERROR] Copilot timed out after 3600 seconds" >&2
  fi
  cat review_raw.txt >&2
  exit 1
fi

# Read the code review
if [ -f code_review.md ]; then
  CODE_REVIEW=$(cat code_review.md)
  echo "[INFO] Code review generated successfully"
  echo "[DEBUG] Review length: ${#CODE_REVIEW} characters"
else
  echo "[WARN] code_review.md not found, using raw output"
  CODE_REVIEW=$(cat review_raw.txt)
fi

# Check if review is too long (Azure DevOps comment limit is ~150KB)
MAX_COMMENT_LENGTH=50000
if [ ${#CODE_REVIEW} -gt $MAX_COMMENT_LENGTH ]; then
  echo "[WARN] Review too long (${#CODE_REVIEW} chars), truncating to ${MAX_COMMENT_LENGTH} chars"
  CODE_REVIEW="${CODE_REVIEW:0:$MAX_COMMENT_LENGTH}

---
*Note: Review was truncated due to length. See pipeline artifacts for full review.*"
fi

# Post code review as PR comment
echo "[INFO] Posting code review to PR ${TARGET_PR_ID}..."

REVIEW_HEADER="🤖 **Copilot Code Review** 🔍

Generated at $(date -Iseconds)

---

"

REVIEW_BODY="${REVIEW_HEADER}${CODE_REVIEW}"

if [ -n "${BUILD_BUILDID:-}" ]; then
  PIPELINE_URL="${ADO_ORG_URL}/${TARGET_PROJECT_NAME}/_build/results?buildId=${BUILD_BUILDID}"
  REVIEW_BODY="${REVIEW_BODY}

---

<a href=\"${PIPELINE_URL}\">Copilot Review Session</a>"
fi

# Escape special characters for JSON
REVIEW_BODY_ESCAPED=$(echo "$REVIEW_BODY" | python3 -c 'import sys, json; print(json.dumps(sys.stdin.read()))')

echo "[DEBUG] Posting review comment..."
if ! post_pr_comment "${TARGET_PR_ID}" "${REVIEW_BODY}" 2>&1; then
  echo "[ERROR] Failed to post review comment" >&2
  echo "[DEBUG] Review content length: ${#REVIEW_BODY} chars"
  exit 1
else
  echo "[INFO] Code review posted successfully"
fi

# Save review to file for pipeline artifacts
cp code_review.md "${REPO_ROOT}/code_review_final.md" 2>/dev/null || echo "$CODE_REVIEW" > "${REPO_ROOT}/code_review_final.md"

cd "${REPO_ROOT}"

echo "[INFO] ===== Code Review Completed Successfully ====="
