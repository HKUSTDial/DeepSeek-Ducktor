# DEVELOPMENT_LOG

### 决策：engines.dsh 上界从 `<0.3.0-0` 放宽到 `<0.4.0-0`，兼容 DSH 0.3.x
- 理由：运行中的 DSH 为 0.3.0-rc.2，旧上界按 SemVer 排除全部 0.3 预发布（0.3.0-rc.2 > 0.3.0-0），插件管理器以 `incompatible-version` 拒绝挂载。逐项核对 0.3.0-rc.2 中插件用到的宿主面均存在且签名未变：dsh-skill 的 `registerProvider(factory)`/`BUNDLED_SKILL_RANK`、dsh-llm 的 `createUserMessage`、`agent/pre-step` waterfall（payload 含 agent/turn/step/modelSelection）、`tools/pre-execute`、`webserver/index-inject`（table 仍为第一参数，Peer 为第二参数，只读 table 的监听方不受影响）、客户端 `sidebarRightTabs` 与 `sidebar.right.pane.tab` 槽、workspaceFiles Remote。故无需改代码，仅放宽声明；peerDependencies 中 dsh-llm/dsh-skill 的范围同步更新保持一致。
- 影响：package.json（engines.dsh、peerDependencies）；profile desktop 的 deepseek-ducktor bundle 需重新启用并完整重启 DSH 后生效。安装副本 link:D:/download/DeepSeek-Ducktor-main 与本仓库内容一致（仅行尾差异），已同步修改。