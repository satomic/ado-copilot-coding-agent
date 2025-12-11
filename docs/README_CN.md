# Copilot Coding Agent for Azure DevOps

中文 | [English](/README.md)

一个由 GitHub Copilot CLI 和 Azure Pipelines 驱动的全自动代码智能体。该系统通过 Work Item 分配和 Pull Request 评论与指定审查人实现自主代码实现和代码审查。

## Demo 演示

- Work Item: [a python app for addition](https://dev.azure.com/nekoiru/agentic-azure-devops/_workitems/edit/12/)
- Pull Request: [Copilot Generated PR for work item #13](https://dev.azure.com/nekoiru/agentic-azure-devops/_git/repo-demo-02/pullrequest/18)


## 🏗️ 系统架构

```mermaid
graph TB
    subgraph "应用仓库（目标仓库）"
        A[Azure DevOps Work Item/PR] -->|Work Item 分配给 Copilot| C[Service Hook 触发]
        A[Azure DevOps Work Item/PR] -->|PR评论 @copilot-agent| C[Service Hook 触发]
    end
    
    subgraph "Webhook 服务"
        C -->|HTTP POST| D[Flask 服务]
        D -->|验证和提取| E[Pipeline 参数]
        E -->|触发| F[Azure DevOps API]
    end
    
    subgraph "Copilot 代码智能体仓库"
        F -->|启动 Pipeline| G[Azure Pipeline]
        G -->|Work Item Job| H[Work Item 工作流 Job]
        G -->|PR Comment Job| I[PR Comment 工作流 Job]
        G -->|PR Code Review Job| J[PR Code Review 工作流 Job]
        H -->|7 个 Tasks: ack → plan → create_pr → implement → finalize| K[Copilot CLI]
        I -->|1 个 Task: 处理评论| K
        J -->|1 个 Task: 代码审查| K
        K -->|生成代码| L[Git 提交和推送]
    end
    
    L -->|更新| A
    K -->|发布评论| A
    
    style D fill:#e1f5ff
    style G fill:#fff4e1
    style K fill:#e8f5e9
```

### 系统组件

1. **应用仓库**：你的应用代码仓库，实际开发发生的地方
2. **Webhook 服务**：基于 Flask 的中继服务，捕获 Azure DevOps Service Hook 事件
3. **Copilot 代码智能体仓库**：运行编码自动化的 Azure Pipeline 编排器

### 工作流概览

**Work Item 分配工作流**（完整自动化）：
```
Work Item 分配给 Copilot → Service Hook → 触发 Pipeline → 
确认 Work Item → 生成 TODO 计划 → 创建 PR → 
实现代码 → 推送变更 → 更新 PR 和 Work Item
```

**PR Comment 工作流**（快速更新）：
```
在 PR 中评论 @copilot-agent → Service Hook → 触发 Pipeline → 
确认 → 实现变更 → 推送到源分支 → 
发布总结评论
```

**PR Code Review 工作流**（代码审查）：
```
PR 中指定 Copilot 为 Reviewer → Service Hook → 触发 Pipeline → 
确认 → 克隆仓库 → 分析代码变更 → 
生成审查报告 → 发布审查评论
```

## 📋 前提条件

### 必需工具
- **Azure DevOps 组织和项目**（具有 API 访问权限）
- **Azure Pipelines**（用于 CI/CD 执行）
- **GitHub Copilot CLI** 访问权限和订阅
- **Docker**（可选，用于在容器中运行 webhook 服务）

### 必需权限
- **应用仓库**：Contributor 角色（接收 Service Hook 和创建 PR）
- **Copilot 代码智能体仓库**：Project Administrator 角色（配置 Pipelines）
- **Azure DevOps 个人访问令牌 (PAT)**，具有以下作用域：
  - `Code (Read & Write)`
  - `Work Items (Read & Write)`
  - `Build (Read & Execute)`

## 🚀 管理员设置指南

### 步骤 1：创建 Copilot 服务账号（可选但推荐）
> 建议为 Copilot 代码智能体创建一个专用的 Azure DevOps 用户账号，以便更好地管理权限和审计活动。当然你也可以使用现有账号，但不推荐这样做。

1. 创建一个名为 "Copilot" 或类似名称的新 Azure DevOps 账号
2. 为此账号生成个人访问令牌 (PAT)：
   - 前往 **User Security** → **Personal Access Tokens**
   - 点击 **New Token**
     ![pat-create-1](/images/pat-create-1.png)
   - 令牌名称：`copilot-automation`
   - 作用域：
     - `Code (Read & Write)`
     - `Work Items (Read & Write)`  
     - `Build (Read & Execute)`
   - 创建并安全保存令牌
     ![pat-create-2](/images/pat-create-2.png)
   

3. 为此用户授予适当的权限（选择其中一种方式）：
   - **方案 A（推荐用于组织级使用）**：设置为 Azure DevOps **Project Collection Administrator** 或项目 **Project Administrator**
     - 这样 Copilot 用户可以访问组织或项目下的所有仓库
     - 管理多个项目时更方便
   - **方案 B（推荐用于限定范围）**：将此用户添加为特定应用仓库的 **Contributor**
     - 更精细的权限控制，适合需要限制访问范围的场景
   - 此用户将被分配 Work Item 并创建 Pull Request

### 步骤 2：设置 Copilot 代码智能体仓库
> 使用 Copilot 用户操作

1. **导入此仓库到你的 Azure DevOps 中**
   - 使用步骤1中创建的 Copilot 用户，在 Azure DevOps 中导入仓库
   - 仓库地址：
     ```bash
     https://github.com/satomic/ado-copilot-coding-agent.git
     ```
     ![import-repo-1](/images/import-repo-1.png)
     ![import-repo-2](/images/import-repo-2.png)

2. **配置 Pipeline 变量组**
   
   前往 **Pipelines** → **Library** → **+ Variable group**，创建变量组 `copilot-agent-vars`：

   | 变量名 | 描述 | Secret |
   |--------|------|--------|
   | `ADO_PAT` | 个人访问令牌（来自步骤 1） | ✅ |
   | `GITHUB_TOKEN` | GitHub Copilot CLI 访问令牌，包含有效的 GitHub Copilot 订阅 | ✅ |

   ![ppl-vars](/images/ppl-vars.png)


   关于 `GITHUB_TOKEN`，这是一个启用了"Copilot Requests"权限的细粒度个人访问令牌：
   - 访问 https://github.com/settings/personal-access-tokens/new
   - 在"Permissions"下，点击"add permissions"，选择"Copilot Requests"
   - 生成你的令牌
     ![copilot-pat](/images/copilot-pat.png)


3. **创建 Azure Pipeline**
   - 前往 **Pipelines** → **New Pipeline**
   - 选择 **Azure Repos Git**
   - 选择你的 Copilot 代码智能体仓库
   - 选择 **Existing Azure Pipelines YAML file**
   - 选择 `/azure-pipelines.yml`
   - 保存 Pipeline，记下 **Pipeline Definition ID**, 可在 Pipeline URL 中找到。以下图的位置为例，ID 为 `3`。
   ![ppl-create](/images/ppl-create.png)
   ![ppl-def-id](/images/ppl-def-id.png)

4. **创建 Agent Pool**
   - 前往 **Project Settings** → **Agent Pools**
   - 创建一个新 Agent Pool，命名为 `copilot-coding-agent-runner`
     ![agent-pool-1](/images/agent-pool-1.png)
   - 添加一个新的自托管 Agent，按照提示下载并配置 Agent
     ![agent-pool-2](/images/agent-pool-2.png)
   - 以Linux为例，注意，不可以用`root`账户，认证方式用`PAT`
   - 确保 Agent 处于运行状态并连接成功，完整日志参考：
     ```
      azureuser@codingagent:~/myagent$ ./config.sh

      ___                      ______ _            _ _
      / _ \                     | ___ (_)          | (_)
      / /_\ \_____   _ _ __ ___  | |_/ /_ _ __   ___| |_ _ __   ___  ___
      |  _  |_  / | | | '__/ _ \ |  __/| | '_ \ / _ \ | | '_ \ / _ \/ __|
      | | | |/ /| |_| | | |  __/ | |   | | |_) |  __/ | | | | |  __/\__ \
      \_| |_/___|\__,_|_|  \___| \_|   |_| .__/ \___|_|_|_| |_|\___||___/
                                       | |
            agent v4.254.0             |_|          (commit c5c9b6f)


      >> End User License Agreements:

      Building sources from a TFVC repository requires accepting the Team Explorer Everywhere End User License Agreement. This step is not required for building sources from Git repositories.

      A copy of the Team Explorer Everywhere license agreement can be found at:
      /home/azureuser/myagent/license.html

      Enter (Y/N) Accept the Team Explorer Everywhere license agreement now? (press enter for N) > Y

      >> Connect:

      Enter server URL > https://ado.softrin.com/DefaultCollection
      Enter authentication type (press enter for PAT) > PAT
      Enter personal access token > ****************************************************
      Connecting to server ...

      >> Register Agent:

      Enter agent pool (press enter for default) > copilot-coding-agent-runner
      Enter agent name (press enter for codingagent) > coding-agent
      Scanning for tool capabilities.
      Connecting to the server.
      Successfully added the agent
      Testing agent connection.
      Enter work folder (press enter for _work) >
      2025-12-08 06:27:09Z: Settings Saved.
     ```
   - 安装服务
     ```bash
     sudo ./svc.sh install
     sudo ./svc.sh start
     sudo ./svc.sh status
     ```
     日志
      ```
      azureuser@codingagent:~/myagent$ sudo ./svc.sh install
      Input 'vsts.agent.ado.copilot-coding-agent-runner.coding-agent.service' is not an absolute file system path, escaping is likely not going to be reversible.
      Creating launch agent in /etc/systemd/system/vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service
      Run as user: azureuser
      Run as uid: 1000
      gid: 1000
      Created symlink /etc/systemd/system/multi-user.target.wants/vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service → /etc/systemd/system/vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service.
      azureuser@codingagent:~/myagent$ sudo ./svc.sh start
      Input 'vsts.agent.ado.copilot-coding-agent-runner.coding-agent.service' is not an absolute file system path, escaping is likely not going to be reversible.

      /etc/systemd/system/vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service
      ● vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service - Azure Pipelines Agent (ado.copilot-coding-agent-runner.coding-agent)
         Loaded: loaded (/etc/systemd/system/vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service; enabled; preset: enabled)
         Active: active (running) since Mon 2025-12-08 06:29:43 UTC; 16ms ago
         Main PID: 94521 (runsvc.sh)
            Tasks: 2 (limit: 38433)
         Memory: 644.0K (peak: 904.0K)
            CPU: 7ms
         CGroup: /system.slice/vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service
                  ├─94521 /bin/bash /home/azureuser/myagent/runsvc.sh
                  └─94530 ./externals/node20_1/bin/node --version

      Dec 08 06:29:43 codingagent systemd[1]: Started vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service - Azure Pipelines Agent (ado.cop…oding-agent).
      Dec 08 06:29:43 codingagent runsvc.sh[94521]: .path=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games:/usr/local/games:/snap/bin
      Hint: Some lines were ellipsized, use -l to show in full.
      azureuser@codingagent:~/myagent$ sudo ./svc.sh status
      Input 'vsts.agent.ado.copilot-coding-agent-runner.coding-agent.service' is not an absolute file system path, escaping is likely not going to be reversible.

      /etc/systemd/system/vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service
      ● vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service - Azure Pipelines Agent (ado.copilot-coding-agent-runner.coding-agent)
         Loaded: loaded (/etc/systemd/system/vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service; enabled; preset: enabled)
         Active: active (running) since Mon 2025-12-08 06:29:43 UTC; 4s ago
         Main PID: 94521 (runsvc.sh)
            Tasks: 23 (limit: 38433)
         Memory: 50.7M (peak: 50.8M)
            CPU: 2.943s
         CGroup: /system.slice/vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service
                  ├─94521 /bin/bash /home/azureuser/myagent/runsvc.sh
                  ├─94532 ./externals/node20_1/bin/node ./bin/AgentService.js
                  └─94540 /home/azureuser/myagent/bin/Agent.Listener run --startuptype service

      Dec 08 06:29:43 codingagent systemd[1]: Started vsts.agent.ado.copilot\x2dcoding\x2dagent\x2drunner.coding\x2dagent.service - Azure Pipelines Agent (ado.cop…oding-agent).
      Dec 08 06:29:43 codingagent runsvc.sh[94521]: .path=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games:/usr/local/games:/snap/bin
      Dec 08 06:29:43 codingagent runsvc.sh[94530]: v20.18.2
      Dec 08 06:29:43 codingagent runsvc.sh[94532]: Starting Agent listener with startup type: service
      Dec 08 06:29:43 codingagent runsvc.sh[94532]: Started listener process
      Dec 08 06:29:43 codingagent runsvc.sh[94532]: Started running service
      Dec 08 06:29:46 codingagent runsvc.sh[94532]: Scanning for tool capabilities.
      Dec 08 06:29:46 codingagent runsvc.sh[94532]: Connecting to the server.
      Hint: Some lines were ellipsized, use -l to show in full.
      ```
   

5. **配置 Copilot CLI 访问**
   
   我已经构建好 Docker 镜像 `satomic/copilot-cli:latest` 包含：
   - 已安装 GitHub Copilot CLI
   - 预配置的身份验证，读取 `GITHUB_TOKEN` 环境变量
   
   或者构建你自己的具有 Copilot CLI 访问权限的镜像。

### 步骤 3：部署 Webhook 服务

1. **创建 `.env` 文件**
   ```bash
   cat > .env << EOF
   ADO_ORG_URL=https://dev.azure.com/your-organization
   ADO_PROJECT=your-project-name
   ADO_PAT=你的个人访问令牌
   PIPELINE_DEFINITION_ID=你的 Pipeline Definition ID
   WEBHOOK_SECRET_TOKEN=
   COPILOT_AGENT_USERNAME=copilot
   COPILOT_AGENT_COMMIT_EMAIL=copilot@github.com
   COPILOT_AGENT_USER_ID=  # Copilot 用户的 Azure DevOps GUID
   LISTEN_HOST=0.0.0.0
   LISTEN_PORT=8080
   EOF
   ```
   - `ADO_ORG_URL`：你的 Azure DevOps 组织 URL
   - `ADO_PROJECT`：目标项目名称
   - `ADO_PAT`：步骤 1 中生成的个人访问令牌
   - `PIPELINE_DEFINITION_ID`：步骤 2 中创建的 Pipeline 的 Definition ID
   - `COPILOT_AGENT_USERNAME`：步骤 1 中创建的 Copilot 用户名，用于匹配 Work Item 分配人（System.AssignedTo newValue 必须以此为前缀），用于识别 PR 评论中的提及（例如 `@copilot` 或 `@<copilot>`）
   - `COPILOT_AGENT_USER_ID`：Copilot 用户的 GUID，用于识别 `@<USER-ID>` 格式的提及，详细说明请参考：[COPILOT_USER_ID_GUIDE](/docs/COPILOT_USER_ID_GUIDE.md)
   
   此配置确保：
   1. **Work Item 分配**：当 Work Item 分配给 Copilot 用户时触发
   2. **PR 评论处理**：只处理包含 `@copilot`、`@<copilot>` 或 `@<USER-ID>` 的评论
   3. **避免自我响应**：自动过滤 Copilot 自己发布的评论，防止无限循环

2. **使用 Docker 运行**
   ```bash
   docker run -itd \
     --name ado-copilot-coding-agent-hook \
     -p 8080:8080 \
     --env-file .env \
     --restart unless-stopped \
     satomic/ado-copilot-coding-agent-hook:latest
   ```

3. **源码运行（可选）**
   ```bash
   git clone https://github.com/satomic/ado-copilot-coding-agent.git
   cd ado-copilot-coding-agent/
   python3 main.py
   ```

4. **Hook 地址**
   得到 Webhook 服务的公网地址，例如
   - `http://your-server-ip:8080/webhook`

### 步骤 4：在应用项目中配置 Service Hooks
> 一般开发者如果想要使用 Copilot 代码智能体，只需在自己的应用项目中配置 Service Hook 即可，无需访问 Copilot 代码智能体仓库。

1. 前往你的 **Azure DevOps 项目** → **Project Settings** → **Service hooks**

2. **创建 Work Item Updated Hook**
   - 点击 **+** 创建订阅
   - 选择 **Web Hooks**
   - 触发器：**Work item updated**
   - URL：`http://your-server-ip:8080/webhook`
   - 点击 **Finish**

3. **创建 Pull Request Commented Hook**
   - 点击 **+** 创建订阅
   - 选择 **Web Hooks**
   - 触发器：**Pull request commented on**
   - URL：`http://your-server-ip:8080/webhook`
   - 点击 **Finish**

4. **创建 Pull Request Updated Hook（用于 Reviewer 审查）**
   - 点击 **+** 创建订阅
   - 选择 **Web Hooks**
   - 触发器：**Pull request updated**
   - URL：`http://your-server-ip:8080/webhook`
   - 点击 **Finish**
   - 说明：当 Copilot 用户被添加为 PR Reviewer 时触发代码审查

5. **测试 Service Hook**
   - 点击 **Test** 发送测试事件
   - 检查 webhook 服务日志是否成功接收
   - 验证 HTTP 200/202 响应

### 步骤 5：验证

1. **测试 Work Item 分配**
   - 在应用项目中创建测试 Work Item，并且关联目标代码仓库的某个分支
   - 将其分配给 Copilot 用户
   - 观察 Copilot 代码智能体仓库中的 Azure Pipeline 触发
   - 验证 PR 创建和代码实现
     ![workitem-assign](/images/workitem-assign.png)

2. **测试 PR Comment**
   - 在应用仓库中创建测试 PR
   - 评论：`@copilot add a hello world function`
   - 验证 pipeline 执行和代码变更

3. **测试 PR Code Review**
   - 在应用仓库中创建测试 PR
   - 在 PR 的 Reviewers 列表中添加 Copilot 用户
   - 观察 Copilot 代码智能体仓库中的 Azure Pipeline 触发
   - 验证代码审查评论发布到 PR

4. **检查日志**
   ```bash
   # Webhook 服务日志
   docker logs -f ado-copilot-coding-agent-hook
   
   # 检查保存的 webhook 有效载荷
   ls -la hooks/
   
   # 检查 pipeline 日志
   # 前往 Copilot 代码智能体仓库 → Pipelines → Runs
   ```

## 🔧 配置参考

### 中间文件（自动从 Git 排除）

执行过程中生成但从提交中排除的文件：
- `patch_raw.txt` - Copilot 原始输出
- `todo.md` / `todo_completed.md` - 任务清单
- `plan.json` - 执行计划
- `commit_msg.txt` - 生成的提交消息
- `pr_summary.txt` - 变更摘要

## 🐛 故障排除

### Service Hook 未触发

1. **检查 Service Hook 交付**
   - Azure DevOps 项目 → Project Settings → Service hooks
   - 查看订阅历史记录
   - 查找 2xx 状态码

2. **验证 webhook 服务**
   ```bash
   curl -X POST https://webhook.yourdomain.com/webhook \
     -H "Content-Type: application/json" \
     -d '{"test": true}'
   ```

### Pipeline 未触发

1. **验证 Pipeline Definition ID**
   - 确保 `.env` 中的 `PIPELINE_DEFINITION_ID` 正确
   - 在 Azure DevOps Pipelines 中查看 URL 获取正确的 ID

2. **检查 PAT 权限**
   - 确保 PAT 有 `Build (Read & Execute)` 权限
   - 确保 PAT 未过期

### Copilot CLI 错误

1. **验证 GITHUB_TOKEN**
   - 确保令牌有 Copilot Requests 权限
   - 确保 GitHub 账号有有效的 Copilot 订阅

2. **检查 Docker 镜像**
   - 确保使用最新的 `satomic/copilot-cli:latest` 镜像
   - 检查容器日志是否有认证错误

### Git 推送失败

1. **验证 ADO_PAT 权限**
   - 确保 PAT 有 `Code (Read & Write)` 权限
   - 确保 Copilot 用户有仓库的 Contributor 权限

2. **检查分支策略**
   - 某些分支可能有保护规则
   - 确保 Copilot 用户可以推送到目标分支
