# PR 存在性检查功能

## 问题描述
当 work item assignment workflow 运行时，如果已经存在 PR 的情况下，create pull request 会报错：
```
[ERROR] API call failed with HTTP 409
TF401179: An active pull request for the source and target branch already exists.
```

## 解决方案
在创建 PR 之前检查是否已存在活动的 PR：
- 如果存在，则：
  1. 不创建新 PR
  2. 在 work item 中添加评论，说明 PR 已存在
  3. 提供 PR 链接
  4. 告知用户应该在 PR 中通过 comment 的方式更新 PR
  5. 终止后续的 workflow 步骤

## 修改内容

### 1. scripts/create_mr.sh
添加了 PR 存在性检查逻辑：

**主要功能：**
- 在创建 PR 之前，调用 Azure DevOps API 查询是否存在活动的 PR
- 查询条件：相同的源分支、目标分支、且状态为 active
- 如果存在：
  - 提取 PR 信息（ID、标题、URL）
  - 创建格式化的评论发送到 work item
  - 设置 `PR_ALREADY_EXISTS=true` 环境变量
  - 使用 `##vso[task.complete result=SucceededWithIssues;]` 标记任务完成但有提示
  - 返回 exit 0 停止脚本执行
- 如果不存在：继续创建新 PR

**评论内容包括：**
- ✅ 标题说明 PR 已存在
- PR 链接和详细信息
- 分支信息
- 📝 如何更新 PR 的说明（在 PR 中 mention copilot）
- 提示工作流已停止

### 2. azure-pipelines.yml
修改了 Work Item Workflow 中的步骤 6 和 7：

**Step 6: Implement tasks with Copilot**
```yaml
condition: and(succeeded(), ne(variables['PR_ALREADY_EXISTS'], 'true'))
```

**Step 7: Finalize - Update PR and Work Item**
```yaml
condition: and(succeeded(), ne(variables['PR_ALREADY_EXISTS'], 'true'))
```

这两个步骤只有在 `PR_ALREADY_EXISTS` 不为 `true` 时才会执行。

## 工作流程

### 场景 1: PR 不存在（正常流程）
1. Post acknowledgment to work item ✅
2. Generate plan with Copilot ✅
3. Load plan variables ✅
4. Create pull request ✅ (创建新 PR)
5. Load PR variables ✅
6. Implement tasks with Copilot ✅
7. Finalize - Update PR and Work Item ✅

### 场景 2: PR 已存在（新的处理）
1. Post acknowledgment to work item ✅
2. Generate plan with Copilot ✅
3. Load plan variables ✅
4. Create pull request ⚠️ (检测到已存在，发送评论，设置标志，退出)
5. Load PR variables ✅ (加载现有 PR 信息)
6. Implement tasks with Copilot ⏭️ (跳过)
7. Finalize - Update PR and Work Item ⏭️ (跳过)

## 用户体验

当用户第二次 assign copilot 到同一个 work item 时：

1. **Work Item 中会收到评论：**
   ```
   ✅ **Pull Request Already Exists**

   A pull request for this work item already exists:

   **PR #42**: [Copilot Generated PR for work item #9](https://dev.azure.com/org/project/_git/repo/pullrequest/42)

   **Branch**: `workitems/9` → `main`

   ---

   📝 **To update this PR**, please:
   1. Go to the PR page
   2. Mention @copilot in a comment with your instructions
   3. Copilot will automatically update the PR based on your feedback

   **Note**: The workflow has been stopped to avoid duplicate work. Please use PR comments for further updates.
   ```

2. **Pipeline 状态：** SucceededWithIssues（黄色警告标志）

3. **Pipeline 消息：** "Pull request already exists. Use PR comments to update."

## 技术细节

### API 调用
```bash
# 查询已存在的 PR
GET {org}/{project}/_apis/git/repositories/{repo}/pullrequests?
    searchCriteria.sourceRefName=refs/heads/{source_branch}&
    searchCriteria.targetRefName=refs/heads/{target_branch}&
    searchCriteria.status=active&
    api-version=7.1
```

### 环境变量
- `PR_ALREADY_EXISTS=true`：标记 PR 已存在，用于条件判断
- `NEW_PR_ID`：PR ID（无论是新创建还是已存在）
- `NEW_PR_URL`：PR URL（无论是新创建还是已存在）

## 测试建议

1. **首次 assign：** 验证正常创建 PR
2. **重复 assign：** 验证检测到已存在的 PR，并发送正确的评论
3. **验证跳过步骤：** 确认步骤 6 和 7 在 PR 已存在时不执行
4. **验证 PR comment 更新：** 在已存在的 PR 中 mention copilot，验证更新功能正常工作
