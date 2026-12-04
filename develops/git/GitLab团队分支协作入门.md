# GitLab 团队分支协作入门

适用场景：GitLab 项目已建好，目前只有 `main`，希望开发人员协作开发，由负责人审核后合入正式分支。本文介绍已有 GitLab 服务上的项目配置，不涉及安装 GitLab 服务器。

## 1. 推荐怎样协作

建议采用下面这套简单流程：

```text
main（稳定版本）
  └─ dev（开发集成）
       └─ feature/xxx（个人任务）

feature/xxx → MR 审核 → dev → 测试验收 → MR → main → 发布标签
```

MR 是 Merge Request，即“合并请求”。大家从 `dev` 创建各自的短期分支，通过 MR 合入 `dev`；负责人再把验收通过的 `dev` 合入 `main`。

这比所有人直接向 `dev` 推送更方便审核和排查问题。若项目很小、持续发布，也可以省掉长期 `dev`，直接采用“功能分支 → MR → main”；需要独立开发测试阶段时，再保留 `dev`。不必一开始引入复杂的完整 Git Flow。

这里的“禁止 main 提交”，准确说是**禁止直接推送到远程 main，只允许有权限的人通过 MR 合并**。本地仍能提交，GitLab 会在推送时执行权限检查。

## 2. 负责人首次设置

### 2.1 分配成员权限

进入项目的 **Manage → Members**（不同版本也可能显示为成员管理）：

| 人员 | 建议角色 | 职责 |
| --- | --- | --- |
| 普通开发人员 | Developer | 推送功能分支、提交 MR |
| 审核与发布负责人 | Maintainer | 审核、合并、维护分支规则 |
| 只需看代码的人 | Reporter | 查看代码 |

只给少数负责人 Maintainer；该角色能够修改保护规则，因此规则不能约束有管理权限的人主动修改设置。免费版可通过角色划分落实“负责人合并”；精确指定用户/组以及强制审批等功能需核对当前版本和套餐。

### 2.2 从 main 创建 dev

先确认 `main` 至少有一次提交，例如 README。负责人在 GitLab 项目的 **Code → Branches → New branch** 中填写：

- Branch name：`dev`
- Create from：`main`

也可在本地执行（以下地址和目录名按实际替换）：

```bash
git clone git@gitlab.example.com:team/project.git
cd project
git switch main
git pull --ff-only origin main
git switch -c dev
git push -u origin dev
```

网页和命令行二选一。若网页已经创建 `dev`，本地执行 `git fetch origin`，再执行 `git switch --track origin/dev` 即可。

### 2.3 保护 main 和 dev

进入 **Settings → Repository → Branch rules**，为 `main`、`dev` 分别添加或编辑规则。旧版界面可能叫 **Protected branches**。

| 设置 | main | dev（推荐） |
| --- | --- | --- |
| Allowed to merge | Maintainers | Maintainers |
| Allowed to push and merge | **No one** | **No one** |
| Allowed to force push | 关闭 | 关闭 |

这样开发人员可以推送 `feature/*`，但必须发 MR，由负责人合入 `dev` 和 `main`。特别注意：`Allowed to push and merge` 必须显式选择 `No one`，不要保留默认的 Maintainers，否则负责人仍可绕过 MR 直接推送。还要检查组级规则和通配符规则，避免其他匹配规则放宽权限。

若团队坚持先直接共用 `dev`，可仅将 `dev` 的推送权限改为 `Developers + Maintainers`；但这样进入 `dev` 的代码没有强制审核，不作为本文推荐配置。

可保留 `main` 为默认分支；默认分支不会强制大家在哪个分支开发，创建 MR 时仍要主动确认目标分支为 `dev`。

## 3. 每位开发人员准备环境

安装 Git，配置自己的提交身份：

```bash
git --version
git config --global user.name "张三"
git config --global user.email "zhangsan@example.com"
```

配置 GitLab SSH Key：先检查是否已有可用密钥；没有再运行 `ssh-keygen -t ed25519 -C "zhangsan@example.com"`，不要覆盖已有私钥。把 `.pub` 公钥内容加入 GitLab 个人设置的 **SSH Keys**，私钥留在本机。首次连接时通过可信渠道核对服务器主机指纹。

也可使用 HTTPS 克隆，按公司要求使用访问令牌和凭据管理器，不要将令牌写入仓库地址或文档。每人使用独立账号。

项目还应提供 README，写清运行环境版本、安装依赖、启动和测试命令；提交 `.gitignore`、依赖锁文件，按需统一 `.editorconfig` 和 `.gitattributes`。密码、真实 `.env`、私钥不要入库，可提供无秘密的 `.env.example`。

## 4. 每次开发怎么做

首次克隆后（已经克隆则从 `git fetch` 开始）：

```bash
git clone git@gitlab.example.com:team/project.git
cd project
git fetch origin
git switch -c feature/login origin/dev

# 修改代码并运行项目规定的检查
git status
git add path/to/changed-file
git commit -m "feat: 添加登录功能"
git push -u origin feature/login
```

`feature/login` 和文件路径换成实际名称；每个任务使用一个分支，不要反复运行同名创建命令。提交前检查差异，避免夹带无关文件。

在 GitLab 点击 **Create merge request**：

1. Source branch 选 `feature/login`，Target branch 选 **dev**。
2. 写明改了什么、如何验证，指定负责人审核。
3. 按反馈修改后继续提交并推送到同一功能分支，MR 会自动更新。
4. 负责人检查代码、测试结果和讨论，确认后合并；合并成功后可删除功能分支。

如果开发期间 `dev` 已更新，在工作区干净时同步：

```bash
git fetch origin
git switch feature/login
git merge origin/dev
# 若有冲突：编辑冲突文件，git add 对应文件，再 git commit
# 运行检查，通过后再推送
git push
```

不确定如何解决冲突时可用 `git merge --abort` 取消本次合并，再找相关作者确认。不要用强推覆盖其他人的历史。

## 5. 负责人如何合入 main

1. 确认 `dev` 中本次要发布的内容全部验收通过。若含未完成功能，应先处理，不能盲目整条合入。
2. 创建 MR：**Source = dev，Target = main**，列明发布内容和测试结果。
3. 负责人审核后合并；长期 `dev` 分支不要勾选“合并后删除源分支”。
4. 对 `dev → main` 建议采用保留提交关系的普通合并，不做 squash；如项目开启了强制 squash，应先调整或明确分支同步策略。
5. 在合并后的 `main` 提交上创建版本标签，例如 `v1.0.0`，再按项目发布流程部署。合并本身不等于已经部署。

若 `main` 因紧急修复新增提交，修复也从 `main` 创建 `hotfix/*` 并通过 MR 合入；随后再发 `main → dev` 的 MR，将修复同步回来，避免下次发布丢失修复。

## 6. 必要检查与注意事项

- **先验证权限**：用普通 Developer 测试功能分支能推送、`main`/`dev` 直接推送会被拒绝、MR 只能由负责人合并。不要只看配置页面就认为生效。
- **审核与合并不是一回事**：指定 Reviewer 不等于强制审批。需要“必须另一人批准”时，核对套餐并配置审批规则；免费版可先落实负责人审查后手动合并。
- **接入 CI 后再启用流水线门禁**：准备可用 Runner 和实际有效的 `.gitlab-ci.yml`，运行项目测试/构建，再配置流水线成功才能合并；没有流水线时盲目开启可能阻塞 MR。
- **明确部署边界**：`dev` 对应测试环境，`main`/版本标签对应生产发布；生产凭据按环境和权限管理，不暴露给不可信流水线。
- **不要为推送失败解除保护**：先检查当前分支、成员角色和远程地址；正常开发应推送功能分支再提 MR。

## 7. 官方参考

界面名称、权限及套餐可能随版本变化，配置时以实际 GitLab 为准。本文于 2026-12-02 对照以下官方说明整理：

- [保护分支及禁止直接推送](https://docs.gitlab.com/user/project/repository/branches/protected/)
- [保护规则、角色与权限](https://docs.gitlab.com/user/project/repository/branches/protection_rules/)
- [合并请求协作流程](https://docs.gitlab.com/user/project/merge_requests/authorization_for_merge_requests/)

更细的按目录审批方案，可继续阅读同目录的 [GitLab 目录级审批配置指南](GitLab目录级审批配置指南.md)。
