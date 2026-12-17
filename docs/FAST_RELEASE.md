# 一条命令发布

常规升级只需要在独立分支执行：

```bash
bash scripts/release-one-command.sh \
  --title "feat: 更新会员工作台" \
  --message "feat: update member workspace"
```

脚本会自动完成分支推送、创建 PR、等待 PR 检查、squash 合并和 main CI。它不会自动进入生产环境。

确认需要上线时使用：

```bash
bash scripts/release-one-command.sh \
  --title "feat: 更新会员工作台" \
  --message "feat: update member workspace" \
  --deploy
```

`--deploy` 仍然只调用受保护的 `deploy.yml`，并自动把成功的 main CI run ID 与完整 commit SHA 传入。服务器仍然只下载 GitHub Actions 构建包，不在服务器安装依赖或构建。
