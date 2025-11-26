# Copilot Coding Agent for Azure DevOps

[中文](./README_CN.md) | English

A fully automated coding agent powered by GitHub Copilot CLI and Azure DevOps Pipelines. This system enables autonomous code implementation through work item assignments and pull request comments.

## Demo & Example
**Demo videos** (Coming soon)

Setup:  
- Copilot Coding Agent for Azure DevOps - Setup Guide

How to use:  
- Copilot Coding Agent for Azure DevOps - How to use: Create a work item and assign it to Copilot
- Copilot Coding Agent for Azure DevOps - How to use: Let Copilot make updates in the PR via comments

## 🏗️ Architecture

```mermaid
graph TB
    subgraph "App Repository (Target Repo)"
        A[Azure DevOps Work Item/PR] -->|Work Item assign to Copilot| C[Webhook Trigger]
        A[Azure DevOps Work Item/PR] -->|PR comment @copilot-agent| C[Webhook Trigger]
    end
    
    subgraph "Webhook Service"
        C -->|HTTP POST| D[Flask Service]
        D -->|Validate & Extract| E[Pipeline Variables]
        E -->|Trigger| F[Azure DevOps API]
    end
    
    subgraph "Copilot Coding Agent Repo"
        F -->|Start Pipeline| G[Azure Pipeline]
        G -->|Work Item Job| H[Work Item Workflow Job]
        G -->|PR Comment Job| I[PR Comment Workflow Job]
        H -->|7 Tasks: ack → plan → create_pr → implement → finalize| J[Copilot CLI]
        I -->|1 Task: process comment| J
        J -->|Generate Code| K[Git Commit & Push]
    end
    
    K -->|Update| A
    J -->|Post Comments| A
    
    style D fill:#e1f5ff
    style G fill:#fff4e1
    style J fill:#e8f5e9
```

### System Components

1. **App Repository**: Your application code repository where development happens
2. **Webhook Service**: Flask-based relay service that captures Azure DevOps events
3. **Copilot Coding Agent Repository**: Pipeline orchestrator that runs the coding automation

### Workflow Overview

**Work Item Assignment Workflow** (Full automation):
```
Work Item assigned to Copilot → Webhook → Trigger Pipeline → 
Acknowledge Work Item → Generate TODO Plan → Create PR → 
Implement Code → Push Changes → Update PR & Work Item
```

**PR Comment Workflow** (Quick updates):
```
Comment @copilot-agent in PR → Webhook → Trigger Pipeline → 
Acknowledge → Implement Changes → Push to Source Branch → 
Post Summary Comment
```

## 📋 Prerequisites

### Required Tools
- **Azure DevOps Account** with API access
- **Azure DevOps Agent Pool** (Microsoft-hosted or self-hosted with Docker support)
- **GitHub Copilot CLI** access and subscription
- **Docker** (optional, for running webhook service in container)

### Required Permissions
- **App Repository**: Contribute permission (to push branches and create PRs)
- **Copilot Coding Agent Repository**: Build Administrator (to configure pipelines)
- **Azure DevOps Personal Access Token** with scopes:
  - `Code (Read & Write)`
  - `Work Items (Read & Write)`
  - `Build (Read & Execute)`

## 🚀 Administrator Setup Guide

### Step 1: Create Copilot Bot User (Optional but Recommended)
> Suggested to create a dedicated Azure DevOps user account for the Copilot agent for better permission management and activity auditing.

1. Create a new Azure DevOps account named "Copilot" or similar
2. Generate a Personal Access Token for this account:
   - Go to **User Settings** → **Personal Access Tokens**
   - Token name: `copilot-automation`
   - Scopes: Select `Full access` or at minimum:
     - `Code (Read & Write)`
     - `Work Items (Read & Write)`
     - `Build (Read & Execute)`
   - Save the token securely

3. Grant appropriate permissions to this user:
   - **Option A (Recommended for organization-wide use)**: Add to Project Collection Administrators
   - **Option B (Recommended for limited scope)**: Add as a member to specific projects with Contributor role

### Step 2: Setup Copilot Coding Agent Repository

1. **Import this repository to your Azure DevOps**
   - Create a new repository in Azure DevOps
   - Import from Git URL:
     ```
     https://github.com/satomic/ado-copilot-coding-agent.git
     ```
   - Set repository visibility to Private or Internal

2. **Configure Pipeline Variables**
   
   Create a new pipeline from `azure-pipelines.yml` and add the following variables:

   | Variable | Description | Secret |
   |----------|-------------|--------|
   | `ADO_PAT` | Personal access token (from Step 1) | ✅ |
   | `GITHUB_TOKEN` | GitHub Copilot CLI access token | ✅ |

   To generate the `GITHUB_TOKEN`:
   - Visit https://github.com/settings/personal-access-tokens/new
   - Under "Permissions," select "Copilot Requests"
   - Generate your token

3. **Setup Agent Pool**
   
   Ensure you have an agent pool configured with:
   - Docker support (for container jobs)
   - Access to Docker image: `satomic/copilot-cli:latest`

   You can use Microsoft-hosted agents (ubuntu-latest) which support container jobs.

4. **Configure Copilot CLI Access**
   
   The Docker image `satomic/copilot-cli:latest` includes:
   - GitHub Copilot CLI installed
   - Authentication pre-configured, reading the `GITHUB_TOKEN` environment variable

### Step 3: Deploy Webhook Service

1. **Create `.env` file**
   ```bash
   cat > .env << EOF
   ADO_ORG_URL=https://dev.azure.com/your-organization
   ADO_PROJECT=your-project-name
   ADO_PIPELINE_ID=your-pipeline-id
   ADO_PAT=your-personal-access-token
   PIPELINE_REF=main
   WEBHOOK_SECRET=your-webhook-secret
   TARGET_REPO_URL=https://dev.azure.com/your-org/your-project/_git/your-repo
   TARGET_REPO_NAME=your-repo-name
   COPILOT_AGENT_USERNAME=copilot-agent
   COPILOT_AGENT_COMMIT_EMAIL=copilot@github.com
   LISTEN_HOST=0.0.0.0
   LISTEN_PORT=8080
   EOF
   ```

   Configuration details:
   - `ADO_ORG_URL`: Your Azure DevOps organization URL (e.g., `https://dev.azure.com/myorg`)
   - `ADO_PROJECT`: The project where Copilot Coding Agent pipeline lives
   - `ADO_PIPELINE_ID`: Pipeline ID (found in pipeline URL or settings)
   - `ADO_PAT`: Personal Access Token with pipeline trigger permissions
   - `TARGET_REPO_URL`: The target app repository's clone URL
   - `TARGET_REPO_NAME`: Repository name for API calls

2. **Run with Docker**
   ```bash
   docker run -itd \
     --name ado-copilot-coding-agent-hook \
     -p 8080:8080 \
     --env-file .env \
     --restart unless-stopped \
     satomic/ado-copilot-coding-agent-hook:latest
   ```

3. **Run from source (optional)**
   ```bash
   git clone https://github.com/satomic/ado-copilot-coding-agent.git
   cd ado-copilot-coding-agent/
   pip install -r requirements.txt
   python3 main.py
   ```

4. **Hook URL**
   Obtain the public URL of the webhook service:
   - `http://your-server-ip:8080/webhook`

### Step 4: Configure Service Hooks in Azure DevOps

1. Go to your **Project Settings** → **Service hooks**

2. **Create Work Item Webhook**
   - Click **Create subscription**
   - Select **Web Hooks**
   - Event: **Work item updated**
   - Filters: Configure as needed (e.g., specific work item types)
   - URL: `http://your-server-ip:8080/webhook`
   - Basic authentication: Username and password matching your `WEBHOOK_SECRET`

3. **Create PR Comment Webhook**
   - Click **Create subscription**
   - Select **Web Hooks**
   - Event: **Pull request commented on**
   - URL: `http://your-server-ip:8080/webhook`
   - Basic authentication: Same as above

4. **Test the webhook**
   - Click **Test** to send a test payload
   - Check webhook service logs for successful reception

### Step 5: Verification

1. **Test Work Item Assignment**
   - Create a test work item (User Story, Bug, Task, etc.)
   - Assign it to the Copilot user
   - Watch the pipeline trigger
   - Verify PR creation and code implementation

2. **Test PR Comment**
   - Create a test PR
   - Comment: `@copilot-agent add a hello world function`
   - Verify pipeline execution and code changes

3. **Check Logs**
   ```bash
   # Webhook service logs
   docker logs -f ado-copilot-coding-agent-hook
   
   # Check saved webhook payloads
   ls -la hooks/
   
   # Check pipeline logs in Azure DevOps
   ```

## 📖 User Guide

### For Developers: Using Work Item Assignment

1. **Create a Work Item** in your Azure DevOps project
   ```markdown
   ## Requirements
   - Implement user authentication
   - Add password hashing
   - Create login endpoint
   - Add JWT token generation
   ```

2. **Assign to Copilot**
   - In the work item, assign it to the "Copilot" user
   - The system will automatically start working

3. **Track Progress**
   - Copilot posts an acknowledgment comment with pipeline link
   - A pull request is created with TODO checklist
   - Code is implemented automatically
   - Final comment notifies completion

4. **Review & Merge**
   - Review the generated code in the PR
   - Request changes if needed (see PR Comment usage below)
   - Approve and complete the PR when satisfied

### For Developers: Using PR Comment Commands

1. **In an Existing PR**, add a comment:
   ```
   @copilot-agent add error handling to the login function
   ```

2. **Supported Instructions**
   - Add features: `@copilot-agent add unit tests for authentication`
   - Fix bugs: `@copilot-agent fix the null pointer exception in line 45`
   - Refactor: `@copilot-agent refactor the user service to use dependency injection`
   - Update: `@copilot-agent update dependencies to latest versions`

3. **Copilot will**:
   - Acknowledge your request
   - Implement the changes
   - Commit and push to the PR branch
   - Post a summary of changes

### Best Practices

**Writing Effective Work Item Descriptions**:
- Be specific about requirements
- Include acceptance criteria
- Provide context and examples
- Use checklists for multiple tasks

**Using PR Comment Commands**:
- One clear instruction per comment
- Reference specific files/functions when possible
- Be concise but descriptive
- Wait for completion before next instruction

**Code Review**:
- Always review generated code
- Test the implementation
- Check for security issues
- Verify coding standards compliance

## 🔧 Configuration Reference

### Environment Variables

| Variable | Description | Required |
|----------|-------------|----------|
| `ADO_ORG_URL` | Azure DevOps organization URL | ✅ |
| `ADO_PROJECT` | Project name for the agent pipeline | ✅ |
| `ADO_PIPELINE_ID` | Pipeline ID to trigger | ✅ |
| `ADO_PAT` | Personal Access Token | ✅ |
| `GITHUB_TOKEN` | GitHub PAT with Copilot access | ✅ |
| `TARGET_REPO_URL` | Target repository clone URL | ✅ |
| `TARGET_REPO_NAME` | Target repository name | ✅ |
| `WEBHOOK_SECRET` | Secret for webhook authentication | ❌ |
| `COPILOT_AGENT_USERNAME` | Username to detect in assignments | ❌ |

### Intermediate Files (Auto-excluded from Git)

The following files are generated during execution but excluded from commits:
- `patch_raw.txt` - Raw Copilot output
- `todo.md` / `todo_completed.md` - Task checklists
- `plan.json` - Execution plan
- `commit_msg.txt` - Generated commit message
- `pr_summary.txt` - Change summary

## 🐛 Troubleshooting

### Webhook Not Triggering

1. **Check service hook delivery**
   - Project Settings → Service hooks → View recent deliveries
   - Look for successful HTTP responses

2. **Verify webhook service**
   ```bash
   curl -X POST http://webhook.yourdomain.com/webhook \
     -H "Content-Type: application/json" \
     -d '{"test": true}'
   ```

3. **Check authentication**
   - Ensure Basic Auth credentials match `WEBHOOK_SECRET`
   - Verify the webhook URL is accessible

### Pipeline Not Starting

1. **Check pipeline permissions**
   - Ensure the PAT has Build (Read & Execute) permission
   - Verify the pipeline ID is correct

2. **Check pipeline configuration**
   - Ensure all required parameters are defined
   - Verify variable group is linked if using one

### Code Not Being Generated

1. **Check Copilot CLI access**
   - Verify `GITHUB_TOKEN` has Copilot Requests permission
   - Check the container has network access

2. **Review pipeline logs**
   - Look for errors in the Copilot invocation step
   - Check for timeout issues (default 3600s)

## 📄 License

MIT License - See LICENSE file for details
   
