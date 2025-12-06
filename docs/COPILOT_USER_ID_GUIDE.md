# 如何获取和配置 Copilot 用户 ID

## 问题说明

Azure DevOps 在 PR 评论中使用两种格式来提及用户：

1. **用户名格式**：`@copilot` 或 `@<copilot>`
2. **用户ID格式**：`@<E812A807-4726-692A-A191-8E643C43F075>`（用户的 GUID）

当用户在 Azure DevOps Web UI 中使用 `@` 提及功能时，系统会自动使用用户 ID 格式。

## 解决方案

配置 `COPILOT_AGENT_USER_ID` 环境变量，使 webhook 服务能够识别用户 ID 格式的提及。

## 方法 1：使用辅助脚本自动获取（推荐）

我们提供了一个自动化脚本来获取 Copilot 用户的 ID。脚本会自动读取 `.env` 文件中的配置。

### 步骤：

1. **确保 .env 文件已配置**：

确保你的 `.env` 文件包含以下配置：

```bash
ADO_ORG_URL=https://dev.azure.com/your-org
ADO_PAT=your-personal-access-token
COPILOT_AGENT_USERNAME=copilot
```

2. **运行脚本**：

```bash
python3 get_copilot_user_id.py
```

脚本会自动从 `.env` 文件加载配置，无需手动设置环境变量。

**工作原理**：
- 首先尝试调用 Azure DevOps User Entitlements API
- 如果 API 不可用（403/404），会自动回退到备用方案
- 备用方案：扫描 `hooks/` 目录中的 webhook 负载文件，从中提取用户 ID
- 这种方法特别适用于 PAT 权限受限的情况

3. **脚本输出示例**：

```
🤖 Azure DevOps Copilot User ID Retriever
======================================================================

📁 Loading configuration from .env file...

🔍 Searching for user: copilot
   Organization: https://dev.azure.com/your-org

📡 Calling Azure DevOps User Entitlements API...
⚠️  User Entitlements API not available, trying alternate approach...

💡 Alternative approach: Check recent webhook payloads
   Look in hooks/ directory for files containing 'copilot'

✅ Found user ID in webhook file: workitem-20251127T094737848088Z-443e8fd3b4.json

======================================================================
✅ Copilot User Found!
======================================================================
Display Name:    copilot
Unique Name:     copilot@example.onmicrosoft.com
User ID:         e812a807-4726-692a-a191-8e643c43f075

======================================================================
📝 Configuration
======================================================================

Add this to your .env file:

COPILOT_AGENT_USER_ID=e812a807-4726-692a-a191-8e643c43f075

This allows the webhook to recognize mentions like:
  @<e812a807-4726-692a-a191-8e643c43f075>
```

4. **更新 .env 文件**：

将输出中的 `COPILOT_AGENT_USER_ID` 配置添加到你的 `.env` 文件中。

5. **重启 webhook 服务**：

```bash
# 如果使用 Docker
docker restart ado-copilot-coding-agent-hook

# 如果直接运行
# 按 Ctrl+C 停止，然后重新启动
python main.py
```

## 方法 2：从 webhook 负载中手动提取

如果你已经收到了包含用户 ID 提及的 webhook 事件：

### 步骤：

1. **查看 hooks/ 目录**：

```bash
ls -la hooks/
cat hooks/workitem-20251127T100137920404Z-c6c2d48eb4.json
```

2. **找到 comment.content 字段**：

```json
{
  "resource": {
    "comment": {
      "content": "@<E812A807-4726-692A-A191-8E643C43F075> 增加readme"
    }
  }
}
```

3. **提取用户 ID**：

从 `@<...>` 中提取 GUID：`E812A807-4726-692A-A191-8E643C43F075`

4. **验证用户 ID**：

在同一个 webhook 负载中查找 `pullRequest.createdBy.id`：

```json
{
  "resource": {
    "pullRequest": {
      "createdBy": {
        "displayName": "copilot",
        "id": "e812a807-4726-692a-a191-8e643c43f075",
        "uniqueName": "copilot@example.onmicrosoft.com"
      }
    }
  }
}
```

确认这两个 ID 是否匹配（不区分大小写）。

5. **配置环境变量**：

```bash
# 添加到 .env 文件
COPILOT_AGENT_USER_ID=e812a807-4726-692a-a191-8e643c43f075
```

## 方法 3：使用 Azure DevOps REST API

### 使用 curl 直接查询：

```bash
ORG_URL="https://dev.azure.com/your-org"
PAT="your-pat-token"

# Base64 encode the PAT
AUTH=$(echo -n ":$PAT" | base64)

# Query users
curl -X GET "$ORG_URL/_apis/graph/users?api-version=7.1-preview.1" \
  -H "Authorization: Basic $AUTH" \
  -H "Content-Type: application/json" | jq '.value[] | select(.displayName | contains("copilot"))'
```

### 输出示例：

```json
{
  "displayName": "copilot",
  "principalName": "copilot@example.onmicrosoft.com",
  "mailAddress": "copilot@example.onmicrosoft.com",
  "originId": "e812a807-4726-692a-a191-8e643c43f075",
  ...
}
```

使用 `originId` 字段的值。

## 方法 4：从 Azure DevOps Web UI 获取

### 步骤：

1. **打开用户配置文件**：
   - 访问：`https://dev.azure.com/your-org/_settings/users`
   - 点击 Copilot 用户

2. **查看 URL**：
   - URL 格式：`https://dev.azure.com/your-org/_settings/users?subjectDescriptor=aad.xxx`
   - 或查看用户详细信息页面的 URL

3. **使用浏览器开发者工具**：
   - 打开开发者工具（F12）
   - 切换到 Network 标签
   - 刷新用户页面
   - 查找对用户 API 的请求
   - 在响应中找到用户 ID

## 完整配置示例

更新你的 `.env` 文件：

```bash
# Azure DevOps 配置
ADO_ORG_URL=https://dev.azure.com/your-org
ADO_PROJECT=your-project
ADO_PAT=your-pat-token
PIPELINE_DEFINITION_ID=123

# Copilot 代理配置
COPILOT_AGENT_USERNAME=copilot
COPILOT_AGENT_USER_ID=e812a807-4726-692a-a191-8e643c43f075  # 新增此行
COPILOT_AGENT_COMMIT_EMAIL=copilot@example.com

# Webhook 配置
WEBHOOK_SECRET=your-secret
LISTEN_HOST=0.0.0.0
LISTEN_PORT=8080
```

## 重启服务

配置完成后，重启 webhook 服务：

```bash
# 如果使用 Docker
docker restart ado-copilot-coding-agent-hook

# 如果直接运行
# 按 Ctrl+C 停止，然后重新启动
python main.py
```

## 验证配置

### 1. 检查日志

启动服务后，查看日志确认配置已加载：

```bash
docker logs ado-copilot-coding-agent-hook
```

### 2. 测试 PR 评论

在 PR 中添加评论：

```
@<E812A807-4726-692A-A191-8E643C43F075> 增加 README
```

或使用 Azure DevOps 的 @ 提及功能选择 Copilot 用户。

### 3. 检查 webhook 日志

查看是否成功识别：

```bash
tail -f logs/$(date +%Y-%m-%d).log
```

应该看到类似输出：

```
[INFO] Processing PR comment event: ms.vss-code.git-pullrequest-comment-event
[INFO] PR comment from System Administrator on PR #6: 增加 README
[DEBUG] Extracted PR comment vars project=your-project ...
```

## 支持的提及格式

配置 `COPILOT_AGENT_USER_ID` 后，系统支持以下所有格式（不区分大小写）：

- ✅ `@copilot`
- ✅ `@<copilot>`
- ✅ `@COPILOT`
- ✅ `@<COPILOT>`
- ✅ `@<e812a807-4726-692a-a191-8e643c43f075>`
- ✅ `@<E812A807-4726-692A-A191-8E643C43F075>`

## 常见问题

### Q: 用户 ID 是必需的吗？

A: 不是必需的，但**强烈推荐**配置。如果不配置：
- ✅ 可以识别：`@copilot`, `@<copilot>`
- ❌ 无法识别：`@<USER-ID>`（Azure DevOps Web UI 默认格式）

### Q: 用户 ID 会改变吗？

A: 用户 ID 是固定的 GUID，在用户生命周期内不会改变。

### Q: 大小写重要吗？

A: 不重要。系统会进行不区分大小写的匹配。

### Q: 可以同时支持多个用户吗？

A: 当前版本只支持一个 Copilot 代理。如需支持多个，需要部署多个 webhook 服务实例。

## 故障排除

### 问题：脚本找不到用户

**解决方案**：
1. 确认 `COPILOT_AGENT_USERNAME` 与 Azure DevOps 中的用户名匹配
2. 检查 PAT 权限（需要 User Profile (Read) 权限）
3. 确认用户存在于组织中

### 问题：提及仍然不被识别

**解决方案**：
1. 检查 `.env` 文件中的 `COPILOT_AGENT_USER_ID` 是否正确
2. 确认服务已重启
3. 查看 webhook 服务日志以获取详细错误信息
4. 验证 webhook 负载中的用户 ID 格式

### 问题：Azure DevOps API 返回 401/403

**解决方案**：
1. 重新生成 PAT 并确保包含正确的权限
2. 检查 PAT 是否过期
3. 确认用户有权限访问组织

---

**需要帮助？**

查看完整文档：
- [README_CN.md](./README_CN.md) - 完整设置指南
- [PR_COMMENT_IMPLEMENTATION.md](./PR_COMMENT_IMPLEMENTATION.md) - 实现细节
- [PR_COMMENT_QUICK_REFERENCE.md](./PR_COMMENT_QUICK_REFERENCE.md) - 快速参考
