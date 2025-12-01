#!/usr/bin/env python3
"""
Helper script to retrieve Copilot user ID from Azure DevOps.

Usage:
    python scripts/get_copilot_user_id.py

This script automatically loads configuration from .env file.
It uses the same configuration as the webhook service.
"""
import os
import sys
import base64
import requests
from pathlib import Path
from urllib.parse import urlparse


def _load_env_file(path: str = ".env") -> None:
    """Load environment variables from .env file."""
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


def _get_org_name(org_url: str) -> str:
    """Extract the Azure DevOps organization name from the org URL."""
    parsed = urlparse(org_url)
    # Prefer path segment (https://dev.azure.com/{org})
    path_parts = [part for part in parsed.path.split("/") if part]
    if path_parts:
        return path_parts[0]

    # Fallback for https://{org}.visualstudio.com
    host = parsed.netloc.split(":", 1)[0]
    if host.endswith(".visualstudio.com"):
        return host.split(".")[0]

    return host or org_url.rstrip("/")


def _resolve_storage_key(org_url: str, headers: dict, descriptor: str) -> str | None:
    """Convert a graph descriptor into the storage key used in webhook payloads."""
    if not descriptor:
        return None

    org_name = _get_org_name(org_url)
    storage_url = (
        f"https://vssps.dev.azure.com/{org_name}/_apis/graph/storagekeys/"
        f"{descriptor}?api-version=7.1-preview.1"
    )

    try:
        response = requests.get(storage_url, headers=headers, timeout=30)
    except requests.exceptions.RequestException as exc:  # pragma: no cover - network
        print(f"   ⚠️  Failed to resolve storage key: {exc}")
        return None

    if response.status_code != 200:
        print(
            f"   ⚠️  Storage key lookup failed (status {response.status_code}): "
            f"{response.reason}"
        )
        return None

    value = response.json().get("value")
    if value:
        print("   ✓ Storage key resolved from descriptor")
        return value

    print("   ⚠️  Storage key response missing 'value' field")
    return None


def get_user_id():
    """Retrieve user ID for the configured Copilot username."""
    
    # Get configuration from environment
    org_url = os.getenv("ADO_ORG_URL")
    pat = os.getenv("ADO_PAT")
    username = os.getenv("COPILOT_AGENT_USERNAME", "copilot")
    project = os.getenv("ADO_PROJECT", "")
    
    if not org_url:
        print("❌ Error: ADO_ORG_URL not found in .env file")
        print("   Please add: ADO_ORG_URL=https://dev.azure.com/your-org")
        return None
    
    if not pat:
        print("❌ Error: ADO_PAT not found in .env file")
        print("   Please add: ADO_PAT=your-personal-access-token")
        print("   Note: PAT needs 'User Profile (Read)' scope")
        return None

    org_name = _get_org_name(org_url)
    
    print(f"🔍 Searching for user: {username}")
    print(f"   Organization: {org_url}")
    print()
    
    # Create Basic Auth header
    auth_string = f":{pat}"
    auth_bytes = base64.b64encode(auth_string.encode()).decode()
    headers = {
        "Authorization": f"Basic {auth_bytes}",
        "Content-Type": "application/json"
    }
    
    # Try multiple API endpoints
    api_attempts = []
    
    # If project is specified, try project-specific APIs first
    if project:
        api_attempts.extend([
            {
                "name": f"Project Teams API ({project})",
                "url": f"{org_url}/{project}/_apis/teams?api-version=7.1",
                "value_key": "value",
                "user_key": None,
                "id_field": "id",
                "needs_team_members": True
            }
        ])
    
    # Add organization-level APIs
    api_attempts.extend([
        {
            "name": "Identities API (search)",
            "url": f"{org_url}/_apis/identities?searchFilter=General&filterValue={username}&api-version=7.1",
            "value_key": "value",
            "user_key": None,
            "id_field": "id",
            "needs_team_members": False
        },
        {
            "name": "User Entitlements API",
            "url": f"{org_url}/_apis/userentitlements?api-version=7.1-preview.3",
            "value_key": "members",
            "user_key": "user",
            "id_field": "id",
            "needs_team_members": False
        },
        {
            "name": "Graph Users API (vssps)",
            "url": f"https://vssps.dev.azure.com/{org_name}/_apis/graph/users?api-version=7.1-preview.1",
            "value_key": "value",
            "user_key": None,
            "id_field": "originId",
            "descriptor_field": "descriptor",
            "needs_team_members": False
        }
    ])
    
    for attempt in api_attempts:
        try:
            print(f"📡 Trying {attempt['name']}...")
            response = requests.get(attempt["url"], headers=headers, timeout=30)
            
            if response.status_code == 200:
                data = response.json()
                items = data.get(attempt["value_key"], [])
                
                # For team APIs, we need to fetch team members
                if attempt.get("needs_team_members") and items:
                    all_members = []
                    for team in items:
                        team_id = team.get("id")
                        members_url = f"{org_url}/_apis/projects/{project}/teams/{team_id}/members?api-version=7.1"
                        members_response = requests.get(members_url, headers=headers, timeout=30)
                        if members_response.status_code == 200:
                            members_data = members_response.json()
                            team_members = members_data.get("value", [])
                            all_members.extend([m.get("identity", m) for m in team_members])
                    items = all_members
                    if items:
                        print(f"   ✓ Found {len(items)} team members")
                
                if not items:
                    print(f"   ⚠️  No users returned")
                    continue
                
                if not attempt.get("needs_team_members"):
                    print(f"   ✓ Found {len(items)} items")
                
                # Search for matching user
                matching_users = []
                username_lower = username.lower()
                
                for item in items:
                    user = item.get(attempt["user_key"], item) if attempt["user_key"] else item
                    display_name = user.get("displayName", "").lower()
                    unique_name = user.get("uniqueName", "").lower()
                    principal_name = user.get("principalName", "").lower()
                    mail_address = user.get("mailAddress", "").lower()
                    
                    if (username_lower in display_name or 
                        username_lower in unique_name or
                        username_lower in principal_name or
                        username_lower in mail_address):
                        matching_users.append(user)
                
                if matching_users:
                    print(f"   ✓ Found {len(matching_users)} matching user(s)")
                    
                    if len(matching_users) > 1:
                        print()
                        print(f"⚠️  Found multiple matching users:")
                        for i, u in enumerate(matching_users, 1):
                            user_id = u.get("id") or u.get("originId")
                            print(f"   {i}. {u.get('displayName')} - {u.get('uniqueName', 'N/A')}")
                            print(f"      ID: {user_id}")
                        print()
                        print("💡 Using the first match")
                        print()
                    
                    user = matching_users[0]
                    user_id = user.get(attempt["id_field"]) or user.get("id")
                    descriptor_field = attempt.get("descriptor_field")
                    if descriptor_field:
                        descriptor_value = user.get(descriptor_field)
                        if descriptor_value:
                            print(
                                f"   🔁 Resolving descriptor to webhook-compatible ID..."
                            )
                            storage_key = _resolve_storage_key(
                                org_url, headers, descriptor_value
                            )
                            if storage_key:
                                user_id = storage_key
                            else:
                                print(
                                    "   ⚠️  Falling back to originId because "
                                    "storage key lookup failed"
                                )
                    
                    if not user_id:
                        print(f"   ⚠️  User found but ID field '{attempt['id_field']}' is missing")
                        continue
                    
                    # Success!
                    print()
                    print("=" * 70)
                    print("✅ Copilot User Found!")
                    print("=" * 70)
                    print(f"Display Name:    {user.get('displayName')}")
                    print(f"Unique Name:     {user.get('uniqueName') or user.get('principalName', 'N/A')}")
                    print(f"Mail Address:    {user.get('mailAddress', 'N/A')}")
                    print(f"User ID:         {user_id}")
                    print()
                    print("=" * 70)
                    print("📝 Configuration")
                    print("=" * 70)
                    print()
                    print("Add this to your .env file:")
                    print()
                    print(f"COPILOT_AGENT_USER_ID={user_id}")
                    print()
                    print("This allows the webhook to recognize mentions like:")
                    print(f"  @<{user_id}>")
                    print()
                    return user_id
                else:
                    print(f"   ⚠️  No matching users found")
            else:
                print(f"   ⚠️  Status {response.status_code}: {response.reason}")
        
        except requests.exceptions.RequestException as e:
            print(f"   ⚠️  Request failed: {e}")
        
        print()
    
    # All attempts failed
    print("=" * 70)
    print("❌ Could not retrieve user ID from Azure DevOps API")
    print("=" * 70)
    print()
    print("Possible reasons:")
    print("1. PAT token lacks required permissions")
    print("   - User Entitlements API requires: Member Entitlement Management (Read)")
    print("   - Graph API requires: Identity (Read)")
    print("   - Identities API requires: Identity (Read)")
    print()
    print("2. User does not exist in the organization")
    print(f"   - Check users at: {org_url}/_settings/users")
    print()
    print("3. API endpoints are not accessible")
    print("   - Verify network connectivity")
    print("   - Check if organization URL is correct")
    print()
    print("Please verify your configuration and try again.")
    return None


def main():
    print()
    print("🤖 Azure DevOps Copilot User ID Retriever")
    print("=" * 70)
    print()
    
    # Load .env file
    print("📁 Loading configuration from .env file...")
    _load_env_file()
    print()
    
    user_id = get_user_id()
    
    if user_id:
        sys.exit(0)
    else:
        print("❌ Failed to retrieve user ID")
        sys.exit(1)


if __name__ == "__main__":
    main()
