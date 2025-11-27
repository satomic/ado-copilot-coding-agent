#!/usr/bin/env bash
set -euo pipefail

echo "[DEBUG] ===== Script Started: mr_update.sh ====="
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
require_env NEW_BRANCH_NAME
echo "[DEBUG] NEW_BRANCH_NAME: ${NEW_BRANCH_NAME}"
require_env TARGET_PR_ID
echo "[DEBUG] TARGET_PR_ID: ${TARGET_PR_ID}"
require_env PR_COMMENT_INSTRUCTION
echo "[DEBUG] PR_COMMENT_INSTRUCTION: ${PR_COMMENT_INSTRUCTION}"

echo "[DEBUG] Checking for copilot CLI..."
if ! command -v copilot >/dev/null; then
  echo "[ERROR] copilot CLI not found in PATH" >&2
  echo "[DEBUG] PATH: $PATH" >&2
  exit 1
fi
echo "[DEBUG] Copilot CLI found at: $(which copilot)"

echo "[INFO] Processing PR comment request..."
echo "[INFO] Instruction: ${PR_COMMENT_INSTRUCTION}"

# Post acknowledgment comment to PR
echo "[DEBUG] ===== Posting Acknowledgment ====="
echo "[INFO] Posting acknowledgment to PR ${TARGET_PR_ID}..."

NOTE_BODY="👀 Got it! Copilot Coding task 🚀 started at $(date -Iseconds)."

if [ -n "${BUILD_BUILDURI:-}" ]; then
  NOTE_BODY="${NOTE_BODY}<br/><br/>---<br/><a href=\"${BUILD_BUILDURI}\">🔗 Copilot Coding Session</a>"
  echo "[DEBUG] Using BUILD_BUILDURI for session link"
elif [ -n "${SYSTEM_TEAMFOUNDATIONCOLLECTIONURI:-}" ] && [ -n "${SYSTEM_TEAMPROJECT:-}" ] && [ -n "${BUILD_BUILDID:-}" ]; then
  PIPELINE_URL="${SYSTEM_TEAMFOUNDATIONCOLLECTIONURI}${SYSTEM_TEAMPROJECT}/_build/results?buildId=${BUILD_BUILDID}"
  NOTE_BODY="${NOTE_BODY}<br/><br/>---<br/><a href=\"${PIPELINE_URL}\">🔗 Copilot Coding Session</a>"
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

# Remove any existing username from netloc (e.g., "nekoiru@dev.azure.com" -> "dev.azure.com")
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
echo "[DEBUG] Original URL: ${TARGET_REPO_URL}"
echo "[DEBUG] Target directory: repo-b"

if [ -d repo-b ]; then
  echo "[DEBUG] Removing existing repo-b directory..."
  rm -rf repo-b
fi

echo "[DEBUG] Cloning repository..."
echo "[DEBUG] Git version: $(git --version)"

if ! GIT_TERMINAL_PROMPT=0 git clone "${AUTHED_URL}" repo-b 2>&1; then
  echo "[ERROR] Git clone command failed" >&2
  echo "[DEBUG] Clone attempted to: ${TARGET_REPO_URL}" >&2
  echo "[DEBUG] Current directory: $(pwd)" >&2
  ls -la
  exit 1
fi

if [ ! -d repo-b ]; then
  echo "[ERROR] Clone succeeded but repo-b directory not found" >&2
  echo "[DEBUG] Contents of current directory:"
  ls -la
  exit 1
fi

echo "[DEBUG] Repository cloned successfully to repo-b"

cd repo-b

echo "[DEBUG] Repository cloned, current directory: $(pwd)"
echo "[DEBUG] Available branches:"
git branch -a

echo "[INFO] Checking out source branch ${SOURCE_BRANCH}..."
echo "[DEBUG] Fetching branch ${SOURCE_BRANCH} from origin..."
if ! git fetch origin "${SOURCE_BRANCH}" 2>&1; then
  echo "[ERROR] Failed to fetch source branch ${SOURCE_BRANCH}" >&2
  echo "[DEBUG] Remote branches available:"
  git ls-remote --heads origin
  exit 1
fi

echo "[DEBUG] Checking out branch ${SOURCE_BRANCH}..."
if ! git checkout "${SOURCE_BRANCH}" 2>&1; then
  echo "[ERROR] Failed to checkout source branch ${SOURCE_BRANCH}" >&2
  echo "[DEBUG] Local branches:"
  git branch -a
  exit 1
fi

echo "[DEBUG] Successfully checked out ${SOURCE_BRANCH}"
echo "[DEBUG] Current branch: $(git branch --show-current)"

echo "[INFO] Building implementation prompt for Copilot..."

# Get repository context
REPO_FILES=$(find . -type f -not -path '*/.git/*' -not -path '*/node_modules/*' | head -50 | tr '\n' ', ')

IMPL_PROMPT="You are GitHub Copilot CLI acting as a coding agent.

Repository Context:
- Path: $(pwd)
- Branch: ${SOURCE_BRANCH}
- Base branch: ${TARGET_BRANCH}
- Sample files: ${REPO_FILES}

User Request:
${PR_COMMENT_INSTRUCTION}

Your job:
1. Analyze the repository structure
2. Implement the requested changes based on the user instruction above
3. Generate a unified diff patch with your changes
4. Enclose the patch in triple backticks with 'diff' language marker

Requirements:
- Produce working, tested code
- Follow existing code style and patterns
- Include necessary imports and dependencies
- Add inline comments for complex logic
- Check if there is an appropriate .gitignore file; if not, create one based on the current technology stack. If it already exists, update it to match the technology stack and ensure it includes these automation files: patch_raw.txt, todo.md, plan.json, commit_msg.txt, pr_summary.txt

Output format:
\`\`\`diff
[your unified diff here]
\`\`\`

Generate the implementation now."

echo "[INFO] Invoking Copilot for code generation (timeout: 3600s)..."
echo "[DEBUG] Copilot prompt length: ${#IMPL_PROMPT} characters"
echo "[DEBUG] Current working directory for Copilot: $(pwd)"
echo "[DEBUG] Files in current directory:"
ls -la

if timeout 3600 copilot -p "$IMPL_PROMPT" --allow-all-tools > patch_raw.txt 2>&1; then
  echo "[INFO] Copilot code generation completed"
  echo "[DEBUG] Raw output size: $(wc -c < patch_raw.txt) bytes"
  echo "[DEBUG] First 500 chars of output:"
  head -c 500 patch_raw.txt || true
  
  # Clean ANSI escape sequences and carriage returns
  sed -E 's/\x1B\[[0-9;]*[A-Za-z]//g' patch_raw.txt | tr -d '\r' > patch_clean.txt
  mv patch_clean.txt patch_raw.txt
  echo "[DEBUG] Cleaned output size: $(wc -c < patch_raw.txt) bytes"
else
  EXIT_CODE=$?
  echo "[ERROR] Copilot command failed!" >&2
  echo "[DEBUG] Exit code: ${EXIT_CODE}" >&2
  if [ $EXIT_CODE -eq 124 ]; then
    echo "[ERROR] Copilot timed out after 3600 seconds" >&2
  elif [ $EXIT_CODE -eq 127 ]; then
    echo "[ERROR] Copilot command not found" >&2
    echo "[DEBUG] PATH: $PATH" >&2
    echo "[DEBUG] Which copilot: $(which copilot || echo 'not found')" >&2
  else
    echo "[ERROR] Copilot failed with exit code ${EXIT_CODE}" >&2
  fi
  echo "[DEBUG] Output from failed command:"
  cat patch_raw.txt >&2
  exit 1
fi

echo "[INFO] Copilot execution completed, checking for changes..."

GIT_USER_NAME="${COPILOT_AGENT_USERNAME:-Copilot}"
GIT_USER_EMAIL="${COPILOT_AGENT_COMMIT_EMAIL:-copilot@github.com}"

git config user.name "${GIT_USER_NAME}"
git config user.email "${GIT_USER_EMAIL}"

echo "[DEBUG] ===== Change Detection Phase ====="
echo "[DEBUG] Current git status:"
git status

echo "[DEBUG] Checking for tracked file modifications..."
if ! git diff --quiet 2>/dev/null; then
  echo "[DEBUG] Found modified tracked files:"
  git diff --name-only
else
  echo "[DEBUG] No modified tracked files"
fi

if ! git diff --cached --quiet 2>/dev/null; then
  echo "[DEBUG] Found staged changes:"
  git diff --cached --name-only
else
  echo "[DEBUG] No staged changes"
fi

# Check if there are any changes (tracked modifications or untracked files)
HAS_CHANGES=false

if ! git diff --quiet 2>/dev/null || ! git diff --cached --quiet 2>/dev/null; then
  HAS_CHANGES=true
  echo "[DEBUG] HAS_CHANGES=true (tracked modifications or staged)"
fi

echo "[DEBUG] Listing untracked files..."
ALL_UNTRACKED=$(git ls-files --others --exclude-standard || true)
echo "[DEBUG] All untracked files:"
echo "${ALL_UNTRACKED:-<none>}"

# Exclude intermediate files from being tracked
UNTRACKED_FILES=$(git ls-files --others --exclude-standard | grep -v -E '(patch_raw\.txt|copilot\.patch|todo\.md|todo_completed\.md|plan\.json|commit_msg\.txt|commit_msg_raw\.txt|pr_summary\.txt|authed_repo_url\.txt|__pycache__|\.pyc$)' || true)

echo "[DEBUG] Untracked files to be added (after exclusions): ${UNTRACKED_FILES:-<none>}"

if [ -n "$UNTRACKED_FILES" ]; then
  HAS_CHANGES=true
  echo "[DEBUG] HAS_CHANGES=true (untracked files present)"
fi

echo "[DEBUG] Final HAS_CHANGES value: $HAS_CHANGES"

if [ "$HAS_CHANGES" = true ]; then
  echo "[INFO] ===== Changes detected, starting commit process ====="
  
  # Stage tracked file modifications
  echo "[DEBUG] Staging modified tracked files (git add -u)..."
  if git add -u 2>&1; then
    echo "[DEBUG] Successfully staged tracked files"
    echo "[DEBUG] Files staged by 'git add -u':"
    git diff --cached --name-only
  else
    echo "[ERROR] Failed to stage tracked files" >&2
    git status
    exit 1
  fi
  
  # Add new files except intermediate ones
  if [ -n "$UNTRACKED_FILES" ]; then
    echo "[DEBUG] Adding new files: $UNTRACKED_FILES"
    if echo "$UNTRACKED_FILES" | xargs -r git add 2>&1; then
      echo "[DEBUG] Successfully added untracked files"
    else
      echo "[ERROR] Failed to add new files" >&2
      exit 1
    fi
  else
    echo "[DEBUG] No untracked files to add"
  fi
  
  echo "[DEBUG] ===== All staged changes ====="
  git diff --cached --stat
  echo "[DEBUG] Detailed file list:"
  git diff --cached --name-only
  
  echo "[INFO] ===== Generating commit message with Copilot ====="
  COMMIT_MSG_PROMPT="Generate a concise conventional commit message for the following changes.
  
Changes summary:
$(git diff --cached --stat)

Requirements:
- Use conventional commit format (e.g., feat:, fix:, refactor:)
- Keep it under 72 characters
- Be descriptive but concise
- Output ONLY the commit message, no explanations or context
- Write the commit message to a file named 'commit_msg.txt'

Generate the commit message now."

  echo "[DEBUG] Invoking Copilot for commit message (timeout: 60s)..."
  if timeout 60 copilot -p "$COMMIT_MSG_PROMPT" --allow-all-tools 2>&1; then
    echo "[DEBUG] Copilot commit message generation completed"
  else
    echo "[WARN] Copilot commit message generation failed or timed out"
  fi
  
  # Read the commit message from the file created by Copilot
  if [ -f commit_msg.txt ]; then
    COMMIT_MSG=$(cat commit_msg.txt | tr -d '\r\n' | xargs)
    echo "[DEBUG] Read commit message from file: '$COMMIT_MSG'"
  else
    COMMIT_MSG=""
    echo "[DEBUG] No commit_msg.txt file found"
  fi
  
  if [ -z "$COMMIT_MSG" ]; then
    COMMIT_MSG="feat: apply updates from PR comment"
    echo "[WARN] Failed to generate commit message, using default"
  else
    echo "[INFO] Generated commit message: $COMMIT_MSG"
  fi
  
  echo "[DEBUG] ===== Committing changes ====="
  echo "[DEBUG] Commit message: '$COMMIT_MSG'"
  echo "[DEBUG] Git user: ${GIT_USER_NAME} <${GIT_USER_EMAIL}>"
  
  if git commit -m "$COMMIT_MSG" 2>&1; then
    echo "[DEBUG] Commit successful"
    echo "[DEBUG] Commit hash: $(git rev-parse HEAD)"
    echo "[DEBUG] Commit log:"
    git log -1 --stat
  else
    echo "[ERROR] Git commit failed" >&2
    echo "[DEBUG] Git status after failed commit:"
    git status
    echo "[DEBUG] Staged changes:"
    git diff --cached --stat
    exit 1
  fi
  
  echo "[INFO] ===== Pushing changes to ${SOURCE_BRANCH} ====="
  
  # Retry push up to 3 times
  PUSH_RETRY=0
  PUSH_MAX_RETRIES=3
  PUSH_SUCCESS=false
  
  while [ $PUSH_RETRY -lt $PUSH_MAX_RETRIES ]; do
    echo "[DEBUG] Push attempt $((PUSH_RETRY + 1))/$PUSH_MAX_RETRIES to origin/${SOURCE_BRANCH}..."
    echo "[DEBUG] Remote URL: $(git remote get-url origin | sed 's/:[^@]*@/:***@/')"
    
    PUSH_OUTPUT=$(git push origin "${SOURCE_BRANCH}" 2>&1) || PUSH_FAILED=true
    echo "$PUSH_OUTPUT"
    
    if [ "${PUSH_FAILED:-false}" = "false" ]; then
      PUSH_SUCCESS=true
      echo "[INFO] Push succeeded"
      echo "[DEBUG] Remote branch status:"
      git ls-remote origin "${SOURCE_BRANCH}"
      break
    else
      PUSH_RETRY=$((PUSH_RETRY + 1))
      echo "[WARN] Push failed with output:" >&2
      echo "$PUSH_OUTPUT" >&2
      if [ $PUSH_RETRY -lt $PUSH_MAX_RETRIES ]; then
        echo "[WARN] Retrying in 5 seconds..." >&2
        sleep 5
      fi
      PUSH_FAILED=false
    fi
  done
  
  if [ "$PUSH_SUCCESS" = false ]; then
    echo "[ERROR] Failed to push after $PUSH_MAX_RETRIES attempts" >&2
    git status
    git remote -v
    exit 1
  fi
  
  # Generate summary of changes
  echo "[INFO] Generating summary of changes..."
  
  SUMMARY_PROMPT="Generate a concise summary of the code changes that were made.
  
Changes:
$(git log --oneline -1)
$(git diff HEAD~1 --stat)

Requirements:
- Start with a brief one-line summary
- List key changes as bullet points
- Be clear and professional
- Output ONLY the summary, no extra context
- Write the summary to a file named 'pr_summary.txt'

Generate the summary now."

  timeout 60 copilot -p "$SUMMARY_PROMPT" --allow-all-tools 2>&1 || true
  
  # Read the summary
  if [ -f pr_summary.txt ]; then
    CHANGE_SUMMARY=$(cat pr_summary.txt)
  else
    CHANGE_SUMMARY="Applied requested changes: ${PR_COMMENT_INSTRUCTION}"
  fi
  
  # Post completion comment to PR with summary
  echo "[INFO] Posting completion comment to PR ${TARGET_PR_ID}..."
  
  COMPLETION_BODY="🤖 Copilot Coding completed! ✅<br/><br/><strong>Changes Applied:</strong><br/>${CHANGE_SUMMARY}<br/><br/><strong>Commit:</strong> <code>${COMMIT_MSG}</code>"

  if [ -n "${BUILD_BUILDURI:-}" ]; then
    COMPLETION_BODY="${COMPLETION_BODY}<br/><br/>---<br/><a href=\"${BUILD_BUILDURI}\">🔗 Copilot Coding Session</a>"
  elif [ -n "${SYSTEM_TEAMFOUNDATIONCOLLECTIONURI:-}" ] && [ -n "${SYSTEM_TEAMPROJECT:-}" ] && [ -n "${BUILD_BUILDID:-}" ]; then
    PIPELINE_URL="${SYSTEM_TEAMFOUNDATIONCOLLECTIONURI}${SYSTEM_TEAMPROJECT}/_build/results?buildId=${BUILD_BUILDID}"
    COMPLETION_BODY="${COMPLETION_BODY}<br/><br/>---<br/><a href=\"${PIPELINE_URL}\">🔗 Copilot Coding Session</a>"
  fi
  
  if ! post_pr_comment "${TARGET_PR_ID}" "${COMPLETION_BODY}" > /dev/null 2>&1; then
    echo "[WARN] Failed to post PR comment" >&2
  fi
else
  echo "[ERROR] No changes were generated by Copilot" >&2
  echo "[DEBUG] Final git status:"
  git status
  echo "[DEBUG] All files in directory:"
  ls -la
  
  # Post comment about no changes
  echo "[INFO] Posting no-changes comment to PR ${TARGET_PR_ID}..."
  
  NO_CHANGE_BODY="🤖 Copilot analyzed your request but determined no changes are needed.<br/><br/><strong>Request:</strong> ${PR_COMMENT_INSTRUCTION}"

  if [ -n "${BUILD_BUILDURI:-}" ]; then
    NO_CHANGE_BODY="${NO_CHANGE_BODY}<br/><br/>---<br/><a href=\"${BUILD_BUILDURI}\">🔗 Copilot Coding Session</a>"
  elif [ -n "${SYSTEM_TEAMFOUNDATIONCOLLECTIONURI:-}" ] && [ -n "${SYSTEM_TEAMPROJECT:-}" ] && [ -n "${BUILD_BUILDID:-}" ]; then
    PIPELINE_URL="${SYSTEM_TEAMFOUNDATIONCOLLECTIONURI}${SYSTEM_TEAMPROJECT}/_build/results?buildId=${BUILD_BUILDID}"
    NO_CHANGE_BODY="${NO_CHANGE_BODY}<br/><br/>---<br/><a href=\"${PIPELINE_URL}\">🔗 Copilot Coding Session</a>"
  fi
  
  if ! post_pr_comment "${TARGET_PR_ID}" "${NO_CHANGE_BODY}" > /dev/null 2>&1; then
    echo "[WARN] Failed to post PR comment" >&2
  fi
  
  exit 1
fi

cd "${REPO_ROOT}"
