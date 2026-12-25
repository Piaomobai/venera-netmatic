# 使用云端 Mac 构建 iOS 和 macOS 版

**简体中文** | [English](cloud_mac_build.en.md)

不想在本机安装 Xcode 时，可以在 Grok Build 的云端 Mac 上构建。构建产物是未签名的 iOS IPA 和 macOS ZIP，文件名与内容同 [发布工作流](../.github/workflows/test-release.yml) 一致。

> Grok Build 的云端 Mac 仍是测试版，界面可能变化，以[官方说明](https://docs.grok.com/build/agents-window/cloud-agent/macos)为准。

## 适用平台

| 平台 | 构建方式 |
|---|---|
| iOS、macOS | 本文的云端 Mac，或发布工作流 |
| Windows、Linux、Android | [云主机构建](cloud_build.md)或发布工作流。签名密钥不要放进 Grok Build |
| Headless Docker | [Docker 部署文档](docker_headless.md) |

## 相关文件

- `.cursor/environment.json`：把云端环境设为 macOS，指定 Xcode 16.4（与发布工作流的 `macos-15` 相同），并运行安装脚本。Grok Build 沿用 Cursor 的目录名。云端不一定使用这里指定的版本，实际版本以构建日志开头的 `xcodebuild -version` 为准。
- `tool/cloud_mac_setup.sh`：安装 Flutter 3.47.3（核对 SHA-256）、Rust 和 Dart 依赖。可以重复运行。
- `tool/cloud_mac_build.sh`：构建并打包，结果放在 `cloud-dist/`。iOS 版固定用 `/Applications/Xcode-26.6.app` 构建，SDK 为 27 或更高时停止；macOS 版用云端默认的 Xcode。要换 iOS 用的 Xcode，设置 `IOS_DEVELOPER_DIR`。
- `tool/cloud_mac_env.sh`：两个脚本共用的版本号。升级 Flutter 时，与发布工作流的 `FLUTTER_VERSION` 一起修改。

## 准备

- 订阅方案须包含 Cloud Agents。官方列出的是 Premium 及以上、Teams、Enterprise；Free 和 Plus 不包含。
- 云端 Mac 从 Git 远端库拉取代码，需要授权 Grok Build 访问该库。它要求的权限包括推送分支和管理工作流，建议只授权一个不含历史记录、Actions 密钥和签名密钥的构建专用库。
- 官方说明写明，开启 Privacy Mode 的团队不能使用云端 Mac；个人账号是否受影响没有说明。

## 步骤

1. 打开 [Integrations](https://grok.com/dashboard/integrations)，在 GitHub 一栏点 **Connect**，授权时选 **Selected repositories**，只勾选要构建的库。GitHub 上的应用名称仍显示为 Cursor。
2. 在 Grok Build 新建 agent，把左上角的项目换成刚才授权的库，并选择含有上述文件的分支。
3. 点旁边的 **This Mac**，在 **Run on** 中选 **Cloud**，再点 Cloud 旁边的系统按钮，把 **Ubuntu** 改为 **macOS**。
4. 发送：

   ```text
   运行 bash tool/cloud_mac_setup.sh，然后运行 bash tool/cloud_mac_build.sh all。
   不要修改代码，不要提交、推送或创建 PR。
   如果失败，停下来并贴出最后 80 行日志。
   成功后列出 cloud-dist/ 中的文件和 SHA256SUMS.txt 的内容。
   ```

5. 在 agent 的 **Files** 标签中打开 `cloud-dist/`，下载 `.ipa` 和 `.zip`。

只构建一个平台时，把 `all` 换成 `ios` 或 `macos`。

## 取回安装包

网页的 Artifacts 标签目前不能下载 ZIP，[官方人员建议](https://forum.cursor.com/t/cloud-agent-sidebar-zip-download-missing-ticket-t-g14634/173491)把文件放在工作区，从 Files 标签下载，脚本因此输出到工作区内的 `cloud-dist/`。该目录已被 Git 忽略；如果 Files 标签没有显示它，让 agent 把文件复制到自己的 artifacts 目录，再用 [Cloud Agents API](https://docs.grok.com/build/agents-window/cloud-agent/api/endpoints) 下载：

```bash
# 在 Grok Build 控制台创建 API Key。以下命令会提示输入，不会写进命令历史。
read -rs GROK_KEY
curl -u "$GROK_KEY:" "https://api.cursor.com/v1/agents/<agent-id>/artifacts"
curl -u "$GROK_KEY:" "https://api.cursor.com/v1/agents/<agent-id>/artifacts/download?path=<上一步列出的 path>"
```

第二条命令返回 15 分钟内有效的下载地址。下载后运行 `shasum -a 256 <文件>`，与 `SHA256SUMS.txt` 核对。

## 安装

- iOS：IPA 未签名，需要用自己的方式签名后再安装。
- macOS：应用未公证，首次启动可能需要在“系统设置 → 隐私与安全性”中允许。

## 常见问题

- **Cloud 是灰色的**：当前项目没有连接 Git 库。先完成步骤 1 和 2，不要选个人文件夹作为项目。
- **没有 macOS 选项**：检查方案是否包含 Cloud Agents，以及是否开启了 Privacy Mode。
- **提示没有可用的机器**：测试期间云端 Mac 数量有限，稍后再试。
- **提示 iOS 平台未安装**：运行 `DEVELOPER_DIR=/Applications/Xcode-26.6.app/Contents/Developer xcodebuild -downloadPlatform iOS` 后重试（下载数 GB，不需要 Apple ID）。
- **提示找不到 Xcode**：云端镜像里的版本可能变了。按[官方说明](https://docs.grok.com/build/agents-window/cloud-agent/macos)在 `.cursor/environment.json` 指定一个 27 以下的版本，重新构建环境，再用 `IOS_DEVELOPER_DIR` 指向它。
- **iOS 版一直白屏**：2.8.9 用 iOS 27 SDK 构建时在 iOS 27 实机上会这样。请用当前脚本重新构建。
- **iOS 版一打开就闪退**：2.8.6 及更早版本用 Xcode 27（iOS 27 SDK）构建时会这样，请改用 2.8.7 或更新的代码。
- **安装脚本超时**：默认上限 90 分钟，可在环境设置的 **Install timeout** 中调整。

## 用完之后

在 [GitHub 的应用设置](https://github.com/settings/installations)中可以移除 Cursor 或缩小它能访问的库。官方说明，含代码的虚拟机快照在闲置 30 天后删除，不能手动提前删除。
