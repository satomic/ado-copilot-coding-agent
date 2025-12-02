"""Lightweight Azure DevOps work item webhook relay.

This Flask-based service listens for work item update events from repository B and
replays the payload into Azure DevOps's pipeline API so that repository A's
CI/CD pipeline can react to real-world work item activity.
"""
from __future__ import annotations

import base64
import hashlib
import json
import logging
import os
from collections import OrderedDict
from datetime import datetime
from pathlib import Path
from typing import Any, Dict

import requests
from flask import Flask, jsonify, request

def _load_env_file(path: str = ".env") -> None:
    """Populate os.environ from a dotenv-style file if present."""
    env_path = Path(path)
    if not env_path.exists():
        return

    for raw_line in env_path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue

        key, sep, value = line.partition("=")
        if not sep:
            continue
        key = key.strip()
        if not key:
            continue
        if key in os.environ:
            continue  # never override an explicitly provided value
        os.environ[key] = value.strip().strip('"').strip("'")


_load_env_file()


def _configure_logging() -> logging.Logger:
    logs_dir = Path("logs")
    logs_dir.mkdir(parents=True, exist_ok=True)

    log_file = logs_dir / f"{datetime.utcnow().strftime('%Y-%m-%d')}.log"
    debug_enabled = os.getenv("LOG_DEBUG", "false").lower() in {"1", "true", "yes", "on"}
    level = logging.DEBUG if debug_enabled else logging.INFO

    formatter = logging.Formatter("%(asctime)s [%(levelname)s] %(name)s: %(message)s")

    root_logger = logging.getLogger()
    root_logger.setLevel(level)
    for handler in list(root_logger.handlers):
        root_logger.removeHandler(handler)

    stream_handler = logging.StreamHandler()
    stream_handler.setFormatter(formatter)
    stream_handler.setLevel(level)

    file_handler = logging.FileHandler(log_file, encoding="utf-8")
    file_handler.setFormatter(formatter)
    file_handler.setLevel(level)

    root_logger.addHandler(stream_handler)
    root_logger.addHandler(file_handler)
    root_logger.debug("Logging configured (level=%s, file=%s)", logging.getLevelName(level), log_file)
    return logging.getLogger(__name__)


app = Flask(__name__)
logger = _configure_logging()

# Simple in-memory cache for deduplication (max 1000 items, LRU)
_processed_events: OrderedDict[str, float] = OrderedDict()
_MAX_CACHE_SIZE = 1000


def _mark_event_processed(event_key: str) -> bool:
    """Mark an event as processed. Returns True if it was already processed."""
    current_time = datetime.utcnow().timestamp()
    
    # Check if already processed (within last 5 minutes)
    if event_key in _processed_events:
        last_processed = _processed_events[event_key]
        if current_time - last_processed < 300:  # 5 minutes
            return True  # Already processed recently
    
    # Mark as processed
    _processed_events[event_key] = current_time
    _processed_events.move_to_end(event_key)  # Move to end (most recent)
    
    # Trim cache if too large
    while len(_processed_events) > _MAX_CACHE_SIZE:
        _processed_events.popitem(last=False)  # Remove oldest
    
    return False  # Not processed before


def _sanitize_headers(headers: Any) -> Dict[str, str]:
    sensitive = {"authorization", "x-hub-signature", "x-hub-signature-256"}
    sanitized: Dict[str, str] = {}
    for key, value in headers.items():
        sanitized[key] = "***" if key.lower() in sensitive else value
    return sanitized


class Settings:
    """Centralized runtime configuration with basic validation."""

    def __init__(self) -> None:
        # Azure DevOps Pipeline settings
        self.ado_org_url = self._require("ADO_ORG_URL")  # e.g., https://dev.azure.com/myorg
        self.ado_project = self._require("ADO_PROJECT")  # Project name
        self.ado_pipeline_id = self._require("PIPELINE_DEFINITION_ID")  # Pipeline ID to trigger
        self.ado_pat = self._require("ADO_PAT")  # Personal Access Token
        self.pipeline_ref = os.getenv("PIPELINE_REF", "main")
        
        # Webhook validation
        self.webhook_secret = os.getenv("WEBHOOK_SECRET")  # Optional: for Basic Auth or shared secret
        
        # Agent settings
        self.default_target_branch = os.getenv("FALLBACK_TARGET_BRANCH", "main")
        self.original_needs_max_chars = int(os.getenv("ORIGINAL_NEEDS_MAX_CHARS", "8192"))
        self.copilot_agent_username = os.getenv("COPILOT_AGENT_USERNAME", "copilot")
        self.copilot_agent_user_id = os.getenv("COPILOT_AGENT_USER_ID", "")  # Azure DevOps user GUID
        self.copilot_agent_commit_email = os.getenv("COPILOT_AGENT_COMMIT_EMAIL", "copilot@github.com")
        
        # Target repository settings (for the app repo)
        self.target_repo_org_url = os.getenv("TARGET_REPO_ORG_URL", self.ado_org_url)

    @staticmethod
    def _require(name: str) -> str:
        value = os.getenv(name)
        if not value:
            raise RuntimeError(f"Environment variable {name} is required")
        return value


settings = Settings()


def _validate_webhook() -> bool:
    """Validate Azure DevOps webhook request.
    
    Azure DevOps webhooks can use:
    1. Basic Authentication
    2. No authentication (not recommended)
    
    Returns:
        True if validation passes, False otherwise.
    """
    if not settings.webhook_secret:
        return True
    
    # Check for Basic Auth header
    auth_header = request.headers.get("Authorization")
    if auth_header and auth_header.startswith("Basic "):
        try:
            # Decode Basic Auth
            encoded = auth_header[6:]
            decoded = base64.b64decode(encoded).decode("utf-8")
            username, password = decoded.split(":", 1)
            if password == settings.webhook_secret:
                return True
        except Exception:
            pass
        logger.warning("Invalid Basic Auth credentials")
        return False
    
    # No authentication provided but secret is configured
    logger.warning("No authentication provided but WEBHOOK_SECRET is configured")
    return False


def _resolve_git_ref_to_repo_info(git_ref_url: str) -> Dict[str, str]:
    """Resolve Azure DevOps Git Ref URL to repository name and branch.
    
    The Git Ref URL from work item relations looks like:
    vstfs:///Git/Ref/{projectId}/{repoId}/GB{branchName}
    
    This function calls Azure DevOps API to get the actual repository details.
    
    Args:
        git_ref_url: The vstfs Git Ref URL from work item relation.
    
    Returns:
        Dictionary with 'repo_name', 'branch_name', 'project_name', and 'repo_url' keys.
    
    Raises:
        ValueError: If the URL format is invalid or API call fails.
    """
    # Parse the vstfs URL format: vstfs:///Git/Ref/{projectId}/{repoId}/GB{branchName}
    if not git_ref_url.startswith("vstfs:///Git/Ref/"):
        raise ValueError(f"Invalid Git Ref URL format: {git_ref_url}")
    
    # Extract components from URL
    # Example: vstfs:///Git/Ref/5f1340e4-4ead-4d08-8846-6417a8c4050b%2F5bf16e30-9fb4-45a3-a103-10a8f930c66c%2FGBmain
    # After removing prefix: 5f1340e4-4ead-4d08-8846-6417a8c4050b%2F5bf16e30-9fb4-45a3-a103-10a8f930c66c%2FGBmain
    path_part = git_ref_url.replace("vstfs:///Git/Ref/", "")
    
    # URL decode the path (convert %2F to /)
    import urllib.parse
    path_part = urllib.parse.unquote(path_part)
    
    # Split by / to get projectId, repoId, and branch reference
    parts = path_part.split("/")
    if len(parts) < 3:
        raise ValueError(f"Invalid Git Ref URL structure: {git_ref_url}")
    
    project_id = parts[0]
    repo_id = parts[1]
    branch_ref = parts[2]
    
    # Extract branch name from GB prefix (GB stands for Git Branch)
    if not branch_ref.startswith("GB"):
        raise ValueError(f"Invalid branch reference format: {branch_ref}")
    branch_name = branch_ref[2:]  # Remove "GB" prefix
    
    logger.debug(
        "Parsed Git Ref URL: project_id=%s repo_id=%s branch=%s",
        project_id,
        repo_id,
        branch_name
    )
    
    # Call Azure DevOps API to get repository details
    # GET https://dev.azure.com/{organization}/{project}/_apis/git/repositories/{repositoryId}?api-version=7.1
    api_url = f"{settings.ado_org_url}/{project_id}/_apis/git/repositories/{repo_id}?api-version=7.1"
    
    # Create Basic Auth header
    auth_string = f":{settings.ado_pat}"
    auth_bytes = base64.b64encode(auth_string.encode()).decode()
    
    headers = {
        "Authorization": f"Basic {auth_bytes}"
    }
    
    logger.debug("Fetching repository details from: %s", api_url)
    
    try:
        response = requests.get(api_url, headers=headers, timeout=10)
        response.raise_for_status()
        repo_data = response.json()
        
        repo_name = repo_data.get("name", "")
        project_name = repo_data.get("project", {}).get("name", "")
        repo_url = repo_data.get("remoteUrl", "")
        
        if not repo_name or not project_name:
            raise ValueError(f"Missing repository name or project name in API response: {repo_data}")
        
        logger.info(
            "Resolved Git Ref to: project=%s repo=%s branch=%s",
            project_name,
            repo_name,
            branch_name
        )
        
        return {
            "repo_name": repo_name,
            "branch_name": branch_name,
            "project_name": project_name,
            "repo_url": repo_url
        }
    except requests.RequestException as exc:
        logger.error("Failed to resolve Git Ref URL %s: %s", git_ref_url, exc)
        raise ValueError(f"Failed to resolve Git Ref URL: {exc}")


def _extract_pr_reviewer_variables(payload: Dict[str, Any]) -> Dict[str, str]:
    """Extract variables from PR reviewer added event for pipeline.
    
    Raises:
        ValueError: If required fields are missing or copilot-agent not added as reviewer.
    """
    resource = payload.get("resource", {})
    
    # In PR reviewer events, the PR info is directly in resource, not in resource.pullRequest
    pr_id = resource.get("pullRequestId", "")
    
    # Check if the event is about reviewer added/removed
    reviewers = resource.get("reviewers", [])
    if not reviewers:
        raise ValueError("No reviewers found in the event")
    
    # Check if Copilot agent was added as a reviewer
    copilot_added = False
    for reviewer in reviewers:
        unique_name = reviewer.get("uniqueName", "").lower()
        reviewer_id = reviewer.get("id", "").lower()
        
        # Check if copilot agent was added (not removed)
        vote = reviewer.get("vote", 0)  # 0 = no vote (just added), -10 = rejected, 10 = approved
        
        copilot_username_lower = settings.copilot_agent_username.lower()
        copilot_user_id_lower = settings.copilot_agent_user_id.lower()
        
        # Match by username or user ID
        is_copilot = (copilot_username_lower in unique_name) or (copilot_user_id_lower and reviewer_id == copilot_user_id_lower)
        
        if is_copilot and vote == 0:
            copilot_added = True
            break
    
    if not copilot_added:
        raise ValueError(f"{settings.copilot_agent_username} not added as reviewer")
    
    # Check deduplication
    event_key = f"pr_reviewer:{pr_id}"
    if _mark_event_processed(event_key):
        raise ValueError(f"PR #{pr_id} reviewer event already processed, ignoring duplicate")
    
    # Get repository and PR info directly from resource
    repository = resource.get("repository", {})
    source_branch = resource.get("sourceRefName", "").replace("refs/heads/", "")
    target_branch = resource.get("targetRefName", "").replace("refs/heads/", "")
    
    repo_url = repository.get("remoteUrl", "")
    project_name = repository.get("project", {}).get("name", "")
    repo_name = repository.get("name", "")
    
    pr_author = resource.get("createdBy", {})
    
    logger.info(
        "Copilot added as reviewer to PR #%s in %s/%s",
        pr_id,
        project_name,
        repo_name
    )
    
    variables = {
        "TRIGGER_TYPE": "pr_code_review",
        "TARGET_REPO_URL": repo_url,
        "TARGET_BRANCH": target_branch,
        "SOURCE_BRANCH": source_branch,
        "NEW_BRANCH_NAME": source_branch,
        "TARGET_PROJECT_NAME": project_name,
        "TARGET_REPO_NAME": repo_name,
        "TARGET_PR_ID": str(pr_id),
        "PR_TITLE": resource.get("title", ""),
        "PR_URL": f"{settings.target_repo_org_url}/{project_name}/_git/{repo_name}/pullrequest/{pr_id}",
        "PR_AUTHOR_ID": str(pr_author.get("id", "")),
        "PR_AUTHOR_NAME": pr_author.get("displayName", ""),
        "COPILOT_AGENT_USERNAME": settings.copilot_agent_username,
        "COPILOT_AGENT_COMMIT_EMAIL": settings.copilot_agent_commit_email,
    }
    
    missing = [k for k in ("TARGET_REPO_URL", "SOURCE_BRANCH", "TARGET_PR_ID") if not variables.get(k)]
    if missing:
        raise ValueError(f"Missing required PR/project fields: {', '.join(missing)}")
    
    logger.debug(
        "Extracted PR reviewer vars project=%s source_branch=%s target_branch=%s pr_id=%s",
        variables["TARGET_PROJECT_NAME"],
        variables["SOURCE_BRANCH"],
        variables["TARGET_BRANCH"],
        variables["TARGET_PR_ID"],
    )
    
    return variables


def _extract_pr_comment_variables(payload: Dict[str, Any]) -> Dict[str, str]:
    """Extract variables from PR comment event for pipeline.
    
    Raises:
        ValueError: If required fields are missing or copilot-agent not mentioned.
    """
    resource = payload.get("resource", {})
    comment = resource.get("comment", {})
    comment_content = comment.get("content", "")
    comment_id = comment.get("id", "")
    author = comment.get("author", {})
    author_unique_name = author.get("uniqueName", "").lower()
    
    pull_request = resource.get("pullRequest", {})
    pr_id = pull_request.get("pullRequestId", "")
    
    # Check 0: Deduplication - avoid processing the same comment twice
    # Azure DevOps may send duplicate webhook events for the same comment
    event_key = f"pr_comment:{pr_id}:{comment_id}"
    if _mark_event_processed(event_key):
        raise ValueError(f"Comment {comment_id} on PR #{pr_id} already processed, ignoring duplicate")
    
    # Check 1: Author should NOT be the copilot agent
    copilot_username_lower = settings.copilot_agent_username.lower()
    if copilot_username_lower in author_unique_name:
        raise ValueError(f"Comment author is {settings.copilot_agent_username}, ignoring self-comment")
    
    # Check 2: Copilot agent must be mentioned in the comment
    # Support multiple mention formats:
    # - @copilot (username)
    # - @<copilot> (username in brackets)
    # - @<USER-ID> (Azure DevOps user ID in brackets)
    agent_mentions = [
        f"@{settings.copilot_agent_username}",  # @copilot
        f"@<{settings.copilot_agent_username}>",  # @<copilot>
    ]
    
    # Add user ID mention format if configured
    if settings.copilot_agent_user_id:
        agent_mentions.append(f"@<{settings.copilot_agent_user_id}>")  # @<E812A807-...>
    
    comment_content_lower = comment_content.lower()
    is_mentioned = any(mention.lower() in comment_content_lower for mention in agent_mentions)
    
    if not is_mentioned:
        raise ValueError(f"{settings.copilot_agent_username} not mentioned in comment")
    
    repository = pull_request.get("repository", {})
    
    source_branch = pull_request.get("sourceRefName", "").replace("refs/heads/", "")
    target_branch = pull_request.get("targetRefName", "").replace("refs/heads/", "")
    
    # Get repository URL
    repo_url = repository.get("remoteUrl", "")
    project_name = repository.get("project", {}).get("name", "")
    repo_name = repository.get("name", "")
    
    # Extract instruction from comment (remove agent mention prefix)
    instruction = comment_content
    
    # Build list of all possible mention formats to remove
    mentions_to_remove = [
        f"@{settings.copilot_agent_username}",
        f"@<{settings.copilot_agent_username}>",
    ]
    if settings.copilot_agent_user_id:
        mentions_to_remove.append(f"@<{settings.copilot_agent_user_id}>")
    
    # Remove all mention formats (case-insensitive)
    for mention in mentions_to_remove:
        # Case-insensitive replacement
        instruction = instruction.replace(mention, "").replace(mention.lower(), "").replace(mention.upper(), "").strip()
    
    # Get author information
    pr_author = pull_request.get("createdBy", {})
    
    logger.info(
        "PR comment from %s on PR #%s: %s",
        author.get("displayName", "Unknown"),
        pr_id,
        instruction[:100] + "..." if len(instruction) > 100 else instruction
    )
    
    variables = {
        "TRIGGER_TYPE": "pr_comment",
        "PR_COMMENT_INSTRUCTION": instruction,
        "TARGET_REPO_URL": repo_url,
        "TARGET_BRANCH": target_branch,
        "SOURCE_BRANCH": source_branch,
        "NEW_BRANCH_NAME": source_branch,  # Work on existing source branch
        "TARGET_PROJECT_NAME": project_name,
        "TARGET_REPO_NAME": repo_name,
        "TARGET_PR_ID": str(pr_id),
        "PR_TITLE": pull_request.get("title", ""),
        "PR_URL": f"{settings.target_repo_org_url}/{project_name}/_git/{repo_name}/pullrequest/{pr_id}",
        "PR_AUTHOR_ID": str(pr_author.get("id", "")),
        "PR_AUTHOR_NAME": pr_author.get("displayName", ""),
        "COMMENT_AUTHOR_ID": str(author.get("id", "")),
        "COMMENT_AUTHOR_NAME": author.get("displayName", ""),
        "COPILOT_AGENT_USERNAME": settings.copilot_agent_username,
        "COPILOT_AGENT_COMMIT_EMAIL": settings.copilot_agent_commit_email,
    }
    
    missing = [k for k in ("TARGET_REPO_URL", "SOURCE_BRANCH", "TARGET_PR_ID") if not variables.get(k)]
    if missing:
        raise ValueError(f"Missing required PR/project fields: {', '.join(missing)}")
    
    logger.debug(
        "Extracted PR comment vars project=%s source_branch=%s target_branch=%s pr_id=%s",
        variables["TARGET_PROJECT_NAME"],
        variables["SOURCE_BRANCH"],
        variables["TARGET_BRANCH"],
        variables["TARGET_PR_ID"],
    )
    
    return variables


def _extract_work_item_variables(payload: Dict[str, Any]) -> Dict[str, str]:
    """Extract pipeline variables from Azure DevOps work item event.
    
    Raises:
        ValueError: If action is not allowed or required fields are missing.
    """
    resource = payload.get("resource", {})
    event_type = payload.get("eventType", "")
    
    # Get work item fields
    fields = resource.get("fields", {})
    revision = resource.get("revision", {})
    revision_fields = revision.get("fields", {}) if revision else fields
    
    # Determine the work item data source
    work_item_fields = revision_fields if revision_fields else fields
    
    # Check event type
    if "workitem.updated" not in event_type and "workitem.created" not in event_type:
        raise ValueError(f"Unsupported event type: {event_type}")
    
    # Check if System.AssignedTo field exists in the delta and matches expected prefix
    assignment_delta = resource.get("fields", {}).get("System.AssignedTo")
    if not isinstance(assignment_delta, dict):
        raise ValueError("System.AssignedTo field missing from webhook delta, ignoring event")

    new_assignee_raw = assignment_delta.get("newValue")
    if new_assignee_raw is None:
        raise ValueError("System.AssignedTo newValue missing, ignoring event")
    new_assignee_value = str(new_assignee_raw).strip()
    if not new_assignee_value:
        raise ValueError("System.AssignedTo newValue empty, ignoring event")

    assignee_prefix = settings.copilot_agent_username.strip().lower()
    if assignee_prefix and not new_assignee_value.lower().startswith(assignee_prefix):
        raise ValueError(
            "System.AssignedTo newValue does not start with expected prefix, ignoring event"
        )

    # Check if Copilot is assigned (supports legacy username-based matching)
    assigned_to = work_item_fields.get("System.AssignedTo", "")
    assigned_to_str = str(assigned_to) if assigned_to else ""
    is_copilot_assigned = settings.copilot_agent_username.lower() in assigned_to_str.lower()

    if not is_copilot_assigned:
        logger.info("%s not assigned, skipping pipeline trigger", settings.copilot_agent_username)
        raise ValueError(f"{settings.copilot_agent_username} not assigned, ignoring event")
    logger.info("%s assignment detected via prefix '%s'", settings.copilot_agent_username, assignee_prefix or "<any>")
    
    # Extract work item details
    # Note: resource.id is the revision ID, workItemId is the actual work item ID
    work_item_id = resource.get("workItemId", "") or resource.get("revision", {}).get("id", "") or resource.get("id", "")
    work_item_url = resource.get("_links", {}).get("html", {}).get("href", "") or resource.get("url", "")
    
    original_needs = work_item_fields.get("System.Description", "")
    if len(original_needs) > settings.original_needs_max_chars:
        suffix = "\n\n<!-- truncated -->"
        original_needs = original_needs[: settings.original_needs_max_chars - len(suffix)] + suffix
        logger.debug("Original needs truncated to %s chars", len(original_needs))
    
    # Get project and repository info from resource URL or payload
    resource_url = resource.get("url", "")
    project_name = ""
    
    # First try to get project name from work item fields (most reliable)
    project_name = work_item_fields.get("System.TeamProject", "")
    
    # If not found, try to extract project from the resource URL
    # Format: https://dev.azure.com/{org}/{project}/_apis/wit/workItems/{id}
    if not project_name and resource_url:
        parts = resource_url.split("/")
        for i, part in enumerate(parts):
            if part == "_apis" and i > 0:
                project_name = parts[i - 1]
                break
    
    # If still not found, try resourceContainers (but this only has ID, not name)
    if not project_name:
        resource_containers = payload.get("resourceContainers", {})
        project_container = resource_containers.get("project", {})
        project_name = project_container.get("name", "") or project_container.get("id", "")
    
    # Get target branch from work item fields or use default
    # Note: The branch from the Branch link will override this if available
    target_branch = work_item_fields.get("Custom.TargetBranch", "") or settings.default_target_branch
    
    # Extract repository and branch info from Branch link in relations
    target_repo_name = ""
    target_repo_url = ""
    branch_from_link = ""
    
    # Get relations from revision (preferred) or resource
    relations = revision.get("relations", []) if revision else resource.get("relations", [])
    
    if relations:
        # Look for Branch ArtifactLink
        for relation in relations:
            if relation.get("rel") == "ArtifactLink" and relation.get("attributes", {}).get("name") == "Branch":
                git_ref_url = relation.get("url", "")
                if git_ref_url:
                    try:
                        repo_info = _resolve_git_ref_to_repo_info(git_ref_url)
                        target_repo_name = repo_info["repo_name"]
                        target_repo_url = repo_info["repo_url"]
                        branch_from_link = repo_info["branch_name"]
                        project_name = repo_info["project_name"]  # Update project name from API
                        logger.info(
                            "Found Branch link: repo=%s branch=%s project=%s",
                            target_repo_name,
                            branch_from_link,
                            project_name
                        )
                        break
                    except ValueError as exc:
                        logger.warning("Failed to resolve Branch link: %s", exc)
    
    # Use branch from link if available, otherwise use default/custom field
    if branch_from_link:
        target_branch = branch_from_link
    
    # Fallback: Extract repository name from System.Tags (format: "repo:repo-name") if Branch link not found
    if not target_repo_name:
        logger.warning("No Branch link found in work item relations, falling back to System.Tags")
        tags = work_item_fields.get("System.Tags", "")
        if tags:
            for tag in tags.split(";"):
                tag = tag.strip()
                if tag.lower().startswith("repo:"):
                    target_repo_name = tag[5:].strip()
                    break
        
        # Build repository URL from org URL, project name, and repo name
        # Format: https://dev.azure.com/{org}/{project}/_git/{repo}
        if target_repo_name and project_name:
            target_repo_url = f"{settings.ado_org_url}/{project_name}/_git/{target_repo_name}"
            logger.debug("Constructed target repo URL from tags: %s", target_repo_url)
    
    variables = {
        "TRIGGER_TYPE": "work_item_assigned",
        "ORIGINAL_NEEDS": original_needs,
        "TARGET_REPO_URL": target_repo_url,
        "TARGET_BRANCH": target_branch,
        "TARGET_PROJECT_NAME": project_name,
        "TARGET_REPO_NAME": target_repo_name,
        "TARGET_WORK_ITEM_ID": str(work_item_id),
        "WORK_ITEM_TITLE": work_item_fields.get("System.Title", ""),
        "WORK_ITEM_URL": work_item_url,
        "WORK_ITEM_TYPE": work_item_fields.get("System.WorkItemType", ""),
        "WORK_ITEM_STATE": work_item_fields.get("System.State", ""),
        "COPILOT_AGENT_USERNAME": settings.copilot_agent_username,
        "COPILOT_AGENT_COMMIT_EMAIL": settings.copilot_agent_commit_email,
    }
    
    missing = [k for k in ("TARGET_REPO_URL", "TARGET_WORK_ITEM_ID") if not variables.get(k)]
    if missing:
        raise ValueError(f"Missing required work item/project fields: {', '.join(missing)}. Please configure TARGET_REPO_URL environment variable.")
    
    logger.debug(
        "Extracted vars work_item_id=%s project=%s branch=%s repo=%s",
        variables["TARGET_WORK_ITEM_ID"],
        variables["TARGET_PROJECT_NAME"],
        variables["TARGET_BRANCH"],
        variables["TARGET_REPO_URL"],
    )
    
    return variables


def _persist_payload(payload: Dict[str, Any]) -> Path:
    """Store the raw webhook payload under hooks/ for later inspection."""
    hooks_dir = Path("hooks")
    hooks_dir.mkdir(parents=True, exist_ok=True)

    timestamp = datetime.utcnow().strftime("%Y%m%dT%H%M%S%fZ")
    digest = hashlib.sha1(json.dumps(payload, sort_keys=True).encode()).hexdigest()[:10]
    hook_path = hooks_dir / f"workitem-{timestamp}-{digest}.json"
    hook_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    return hook_path


def _trigger_ado_pipeline(variables: Dict[str, str]) -> Dict[str, Any]:
    """Trigger Azure DevOps pipeline with the given variables.
    
    Returns:
        Response data from the pipeline trigger API.
    
    Raises:
        requests.RequestException: If the API call fails.
    """
    # Build pipeline trigger URL
    # POST https://dev.azure.com/{organization}/{project}/_apis/pipelines/{pipelineId}/runs?api-version=7.1
    trigger_url = f"{settings.ado_org_url}/{settings.ado_project}/_apis/pipelines/{settings.ado_pipeline_id}/runs?api-version=7.1"
    
    # Filter out empty string values to avoid Azure DevOps validation errors
    # Empty strings are not valid for YAML pipeline parameters
    filtered_variables = {k: v for k, v in variables.items() if v}
    
    # Build request body with runtime parameters
    # Azure DevOps API 7.1 for YAML pipelines with parameters
    # Reference: https://learn.microsoft.com/en-us/rest/api/azure/devops/pipelines/runs/run-pipeline
    body = {
        "templateParameters": filtered_variables
    }
    
    # Create Basic Auth header
    auth_string = f":{settings.ado_pat}"
    auth_bytes = base64.b64encode(auth_string.encode()).decode()
    
    headers = {
        "Content-Type": "application/json",
        "Authorization": f"Basic {auth_bytes}"
    }
    
    logger.debug(
        "Trigger URL=%s ref=%s variable_keys=%s",
        trigger_url,
        settings.pipeline_ref,
        sorted(variables.keys()),
    )
    
    response = requests.post(trigger_url, json=body, headers=headers, timeout=30)
    
    # Log response details before raising exception
    logger.debug("Response status: %s", response.status_code)
    if response.status_code >= 400:
        logger.error("Response body: %s", response.text)
    
    # Log a curl command for debugging network issues
    curl_body = json.dumps(body, ensure_ascii=False)
    curl_command = (
        f"curl -X POST '{trigger_url}' "
        f"-H 'Content-Type: application/json' "
        f"-H 'Authorization: Basic {auth_bytes}' "
        f"-d '{curl_body}'"
    )
    logger.debug("Equivalent curl command: %s", curl_command)
    response.raise_for_status()
    
    return response.json()


@app.post("/webhook")
def work_item_webhook() -> Any:
    """Handle Azure DevOps work item update events and PR comment events, triggering the CI pipeline."""
    # Validate webhook
    if not _validate_webhook():
        return jsonify({"status": "ignored", "reason": "Invalid webhook authentication"}), 401
    
    logger.debug("Incoming headers: %s", _sanitize_headers(request.headers))
    
    payload = request.get_json(silent=True)
    if not payload:
        logger.warning("Received request without JSON payload")
        return jsonify({"status": "error", "reason": "Expected JSON payload"}), 400
    
    saved_path = _persist_payload(payload)
    logger.info("Persisted webhook payload to %s", saved_path)
    
    # Determine event type from payload
    event_type = payload.get("eventType", "")
    
    try:
        # Check for PR reviewer event - handle both reviewer added and updated
        if event_type in ("git.pullrequest.updated", "ms.vss-code.git-pullrequest-updated"):
            # Check if this is a reviewer change event
            resource = payload.get("resource", {})
            if resource.get("reviewers"):
                logger.info("Processing PR reviewer event: %s", event_type)
                try:
                    vars_for_pipeline = _extract_pr_reviewer_variables(payload)
                except ValueError as exc:
                    # Not a copilot reviewer event, check for other PR events
                    logger.debug("Not a copilot reviewer event: %s", exc)
                    return jsonify({"status": "ignored", "reason": str(exc)}), 202
            else:
                logger.debug("PR updated event without reviewer changes, ignoring")
                return jsonify({"status": "ignored", "reason": "PR updated without reviewer changes"}), 202
        # Check for PR comment event - use exact eventType match
        elif event_type == "ms.vss-code.git-pullrequest-comment-event":
            logger.info("Processing PR comment event: %s", event_type)
            vars_for_pipeline = _extract_pr_comment_variables(payload)
        elif "workitem" in event_type.lower():
            logger.info("Processing work item event: %s", event_type)
            vars_for_pipeline = _extract_work_item_variables(payload)
        else:
            logger.debug("Ignoring event type: %s", event_type)
            return jsonify({"status": "ignored", "reason": f"Unsupported event type: {event_type}"}), 202
    except ValueError as exc:
        logger.info("Skipping event: %s", exc)
        return jsonify({"status": "ignored", "reason": str(exc)}), 202
    
    logger.info(
        "Triggering pipeline %s (ref=%s) for work item #%s",
        settings.ado_pipeline_id,
        settings.pipeline_ref,
        vars_for_pipeline.get("TARGET_WORK_ITEM_ID") or vars_for_pipeline.get("TARGET_PR_ID"),
    )
    
    try:
        body = _trigger_ado_pipeline(vars_for_pipeline)
    except requests.RequestException as exc:
        logger.exception("Pipeline trigger HTTP request failed")
        return jsonify({
            "status": "error",
            "reason": f"Pipeline trigger request failed: {exc}"
        }), 502
    
    return jsonify({
        "status": "queued",
        "pipeline_run_id": body.get("id"),
        "web_url": body.get("_links", {}).get("web", {}).get("href"),
        "state": body.get("state"),
    })


@app.get("/health")
def health_check() -> Any:
    """Health check endpoint."""
    return jsonify({"status": "healthy", "timestamp": datetime.utcnow().isoformat()})


def main() -> None:
    host = os.getenv("LISTEN_HOST", "0.0.0.0")
    port = int(os.getenv("LISTEN_PORT", "8080"))
    app.run(host=host, port=port)


if __name__ == "__main__":
    main()
