# Copilot Coding Agent for Azure DevOps

中文 | [English](./README.md)

一个由 GitHub Copilot CLI 和 Azure Pipelines 驱动的全自动代码智能体。该系统通过 Work Item 分配和 Pull Request 评论与指定审查人实现自主代码实现和代码审查。

## Demo 演示

敬请期待...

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
     ![pat-create-1](images/pat-create-1.png)
   - 令牌名称：`copilot-automation`
   - 作用域：
     - `Code (Read & Write)`
     - `Work Items (Read & Write)`  
     - `Build (Read & Execute)`
   - 创建并安全保存令牌
     ![pat-create-2](images/pat-create-2.png)
   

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
     ![import-repo-1](images/import-repo-1.png)
     ![import-repo-2](images/import-repo-2.png)

2. **配置 Pipeline 变量组**
   
   前往 **Pipelines** → **Library** → **+ Variable group**，创建变量组 `copilot-agent-vars`：

   | 变量名 | 描述 | Secret |
   |--------|------|--------|
   | `ADO_PAT` | 个人访问令牌（来自步骤 1） | ✅ |
   | `GITHUB_TOKEN` | GitHub Copilot CLI 访问令牌，包含有效的 GitHub Copilot 订阅 | ✅ |

   ![ppl-vars](images/ppl-vars.png)


   关于 `GITHUB_TOKEN`，这是一个启用了"Copilot Requests"权限的细粒度个人访问令牌：
   - 访问 https://github.com/settings/personal-access-tokens/new
   - 在"Permissions"下，点击"add permissions"，选择"Copilot Requests"
   - 生成你的令牌
     ![copilot-pat](images/copilot-pat.png)


3. **创建 Azure Pipeline**
   - 前往 **Pipelines** → **New Pipeline**
   - 选择 **Azure Repos Git**
   - 选择你的 Copilot 代码智能体仓库
   - 选择 **Existing Azure Pipelines YAML file**
   - 选择 `/azure-pipelines.yml`
   - 保存 Pipeline，记下 **Pipeline Definition ID**, 可在 Pipeline URL 中找到。以下图的位置为例，ID 为 `3`。
   ![ppl-create](images/ppl-create.png)
   ![ppl-def-id](images/ppl-def-id.png)

4. **创建 Agent Pool**
   - 前往 **Project Settings** → **Agent Pools**
   - 创建一个新 Agent Pool，命名为 `copilot-coding-agent-runner`
     ![agent-pool-1](images/agent-pool-1.png)
   - 添加一个新的自托管 Agent，按照提示下载并配置 Agent
     ![agent-pool-2](images/agent-pool-2.png)
   - 以Linux为例，注意，不可以用`root`账户，认证方式用`PAT`
   - 确保 Agent 处于运行状态并连接成功
   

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
   - `COPILOT_AGENT_USERNAME`：步骤 1 中创建的 Copilot 用户名，用于匹配 Work Item 分配人（System.AssignedTo newValue 必须以此为前缀）
   - `COPILOT_AGENT_USER_ID`：Copilot 用户的 GUID，用于识别 `@<USER-ID>` 格式的提及
     - 使用 `python3 get_copilot_user_id.py` 获取
     - 详见 [COPILOT_USER_ID_GUIDE.md](./COPILOT_USER_ID_GUIDE.md)


   **关于 Copilot 用户名配置**：
   - `COPILOT_AGENT_USERNAME`：Copilot 代理的用户名，用于识别 PR 评论中的提及（例如 `@copilot` 或 `@<copilot>`）
   - `COPILOT_AGENT_USER_ID`：Copilot 用户的 Azure DevOps GUID（可选但推荐）
   - 此配置确保：
     1. **Work Item 分配**：当 Work Item 分配给 Copilot 用户时触发
     2. **PR 评论处理**：只处理包含 `@copilot`、`@<copilot>` 或 `@<USER-ID>` 的评论
     3. **避免自我响应**：自动过滤 Copilot 自己发布的评论，防止无限循环
   
   **获取 Copilot 用户 ID**：
   
   使用提供的辅助脚本自动获取（脚本会自动读取 `.env` 配置）：
   ```bash
   python3 get_copilot_user_id.py
   ```
   
   脚本会输出类似内容：
   ```
   ✅ Copilot User Found!
   User ID: e812a807-4726-692a-a191-8e643c43f075
   
   Add this to your .env file:
   COPILOT_AGENT_USER_ID=e812a807-4726-692a-a191-8e643c43f075
   ```
   
   详细说明请参考：[COPILOT_USER_ID_GUIDE.md](./COPILOT_USER_ID_GUIDE.md)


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
   - 在应用项目中创建测试 Work Item
   - 将其分配给 Copilot 用户
   - 观察 Copilot 代码智能体仓库中的 Azure Pipeline 触发
   - 验证 PR 创建和代码实现
     ![workitem-assign](images/workitem-assign.png)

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

## 📖 用户指南

### 开发者：使用 Work Item 分配

1. **在应用项目中创建 Work Item**
   ```markdown
   ## 需求
   - 实现用户认证
   - 添加密码哈希
   - 创建登录端点
   - 添加 JWT 令牌生成
   ```

2. **分配给 Copilot**
   - 在 Work Item 页面，将其分配给 "Copilot" 用户
   - 系统将自动开始工作

3. **跟踪进度**
   - Copilot 发布确认评论，附带 pipeline 链接
   - 创建包含 TODO 清单的 Pull Request
   - 自动实现代码
   - 最终评论通知完成

4. **审查和合并**
   - 在 PR 中审查生成的代码
   - 如需要可请求更改（见下方 PR Comment 用法）
   - 满意后批准并合并

### 开发者：使用 PR Comment 命令

**PR 评论处理逻辑**：

Webhook 服务会自动处理 Pull Request 评论事件（`ms.vss-code.git-pullrequest-comment-event`），基于以下规则：

1. **评论者验证**：
   - 评论者必须**不是** Copilot 代理本身
   - 检查评论作者的 `uniqueName` 字段，确保不包含 `COPILOT_AGENT_USERNAME` 配置的用户名
   - 这可防止 Copilot 响应自己的评论，避免无限循环

2. **提及验证**：
   - 评论内容必须包含 Copilot 代理的提及
   - 支持的格式（不区分大小写）：
     - `@copilot` - 标准提及格式
     - `@<copilot>` - Azure DevOps 角括号格式
     - `@COPILOT` - 大写变体
   - 提及可以在评论的任何位置

3. **自动触发**：
   - 当满足以上两个条件时，自动触发 Azure Pipeline 的 PR Comment 工作流
   - Pipeline 会：
     - 发布确认评论
     - 克隆 PR 的源分支
     - 实现请求的更改
     - 提交并推送到源分支
     - 发布完成摘要

**使用示例**：

1. **在现有 PR 中**，添加评论：
   ```
   @copilot 为登录函数添加错误处理
   ```
   或
   ```
   @<copilot> add unit tests for authentication
   ```

2. **支持的指令**
   - 添加功能：`@copilot 为认证添加单元测试`
   - 修复 bug：`@copilot 修复第 45 行的空指针异常`
   - 重构：`@copilot 重构用户服务以使用依赖注入`
   - 更新：`@copilot 将依赖项更新到最新版本`
   - 文档：`@copilot 增加 README 文档`
   
   **注意**：如果你在 Azure DevOps Web UI 中使用 @ 提及功能选择 Copilot 用户，
   系统会自动使用 `@<USER-ID>` 格式。为了让这种格式生效，请确保已配置 
   `COPILOT_AGENT_USER_ID` 环境变量。详见 [COPILOT_USER_ID_GUIDE.md](./COPILOT_USER_ID_GUIDE.md)

3. **Copilot 将会**：
   - 确认你的请求（发布 "👀 Got it!" 评论）
   - 实现更改
   - 提交并推送到 PR 分支
   - 发布更改摘要

**注意事项**：
- 每条评论只包含一个清晰的指令
- Copilot 的回复评论会被自动忽略
- 等待当前任务完成后再发出下一条指令
- 所有评论和操作都会记录在 Pipeline 日志中

### 开发者：使用 PR Reviewer 功能进行代码审查

**PR Reviewer 自动审查逻辑**：

当 Copilot 用户被添加为 Pull Request 的 Reviewer 时，系统会自动触发代码审查流程：

1. **自动触发**：
   - 在 PR 页面将 Copilot 用户添加到 Reviewers 列表
   - Webhook 服务会检测到 reviewer 变更事件
   - 自动触发 Azure Pipeline 的 PR Code Review 工作流

2. **审查过程**：
   - Pipeline 会发布确认评论
   - 克隆仓库并获取 PR 的代码变更
   - 使用 Copilot CLI 分析代码差异
   - 生成全面的代码审查报告

3. **审查内容**：
   Copilot 会关注以下方面：
   - **代码质量**：检查代码异味、反模式和最佳实践
   - **安全性**：识别潜在的安全漏洞
   - **性能**：查找性能问题或低效率
   - **测试**：评估变更是否可测试以及是否需要测试
   - **文档**：检查代码是否有良好的文档
   - **风格**：验证是否符合编码标准

4. **审查报告格式**：
   生成的审查报告包含以下部分：
   - 📋 **总结**：变更的简要概述
   - ✅ **优点**：做得好的地方
   - ⚠️ **发现的问题**：按严重程度列出问题（Critical/Major/Minor）
   - 💡 **建议**：改进建议
   - 🧪 **测试建议**：应该测试的内容

**使用示例**：

1. **在 PR 页面**：
   - 创建或打开一个 Pull Request
   - 点击 **Reviewers** 区域
   - 搜索并添加 "Copilot" 用户为 Reviewer

2. **Copilot 将会**：
   - 发布 "👀 Copilot Code Review started..." 确认评论
   - 分析 PR 中的所有代码变更
   - 生成详细的审查报告
   - 将审查报告作为评论发布到 PR

3. **查看审查结果**：
   - 在 PR 的评论中查看 Copilot 的审查报告
   - 根据建议进行代码改进
   - 可以通过 Pipeline 链接查看完整的审查日志

**注意事项**：
- 每个 PR 只需添加一次 Reviewer 即可触发审查
- 审查报告会自动发布为 PR 评论
- 如果需要重新审查，可以移除 Copilot 后重新添加为 Reviewer
- 审查过程不会修改代码，只提供审查意见

### 最佳实践

**编写有效的 Work Item 描述**：
- 明确具体的需求
- 包含验收标准
- 提供上下文和示例
- 使用检查清单处理多个任务

**使用 PR Comment 命令**：
- 每条评论一个清晰的指令
- 尽可能引用具体的文件/函数
- 简洁但描述性强
- 在发出下一条指令前等待完成

**代码审查**：
- 始终审查生成的代码
- 测试实现
- 检查安全问题
- 验证编码标准合规性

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

## 📄 许可证

MIT 许可证 - 详见 [LICENSE](LICENSE) 文件
