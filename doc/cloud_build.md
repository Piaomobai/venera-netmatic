# 在云主机上构建 Windows、Linux 和 Android 版

**简体中文** | [English](cloud_build.en.md)

不想在本机安装工具链，又不用发布工作流时，可以用 Grok Build 等云主机构建。iOS 和 macOS 版见[使用云端 Mac 构建](cloud_mac_build.md)。产物的内容与[发布工作流](../.github/workflows/test-release.yml)一致，都放在 `cloud-dist/`（已被 Git 忽略）。脚本不发布 Release，也不构建 Headless Docker 镜像（见 [Docker 部署文档](docker_headless.md)）。

| 脚本 | 运行环境 | 产物 |
|---|---|---|
| `tool/cloud_linux_build.sh` | Ubuntu 24.04 x86_64 | Linux x64 `tar.gz` |
| `tool/cloud_android_build.sh` | Ubuntu 24.04 x86_64 | 4 个**未签名** APK |
| `tool/cloud_win_build.ps1` | Windows x64 | 便携版 `zip` |
| `tool/sign_android_apks.sh` | 保管签名密钥的电脑 | 签名后的 APK |

## Linux

```bash
bash tool/cloud_linux_build.sh
```

缺少系统依赖时用 `apt` 安装（非 root 用户需要 `sudo`）。构建时 `sqlite3_flutter_libs` 会从 sqlite.org 下载源码，网络受限的环境要放行该域名。

## Android

```bash
ACCEPT_ANDROID_LICENSES=yes bash tool/cloud_android_build.sh
```

设置 `ACCEPT_ANDROID_LICENSES=yes` 表示你同意 [Android SDK 许可条款](https://developer.android.com/studio/terms)。需要访问 dl.google.com，并占用约 10 GB 磁盘。

云主机只产出未签名的 APK，**不要把密钥库上传上去**。把 4 个 APK 下载到保管密钥的电脑后签名：

```bash
bash tool/sign_android_apks.sh <密钥库文件> <APK 所在目录>
```

- 需要 Java 和 Android SDK build-tools（或用 `APKSIGNER` 指定 `apksigner`）。
- 密码从密钥库同目录的 `key.properties`（`storePassword`、`keyPassword`、`keyAlias`）读取；没有该文件时会提示输入。
- 签名后核对证书是否与历史正式版一致，不一致就删除产物并报错。

## Windows

在管理员 PowerShell 中运行：

```powershell
powershell -ExecutionPolicy Bypass -File tool\cloud_win_build.ps1 -InstallTools
```

`-InstallTools` 会在缺少时安装 Visual Studio 2022 Build Tools 和 NuGet，使用它表示你同意 Build Tools 的许可条款。首次安装耗时较长。若构建提示需要 symlink 支持，需在这台云主机上开启“开发者模式”。

## 校验

每个脚本在 `cloud-dist/` 生成 `SHA256SUMS-<平台>.txt`。下载后核对文件的 SHA-256。APK 签名后内容改变，以签名脚本的证书核对为准。
