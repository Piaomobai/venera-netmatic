# 漫画源合集

**简体中文** | [English](comic_source_collection.en.md)

[comic_sources/](../comic_sources/README.md) 收录了上游 `venera-app/venera-configs` 及各 fork 中实测可用的漫画源脚本，并在列表里标明每个脚本的来源。网站会改版、下线或限制地区，结果只代表测试当时、当时所用网络的情况。

## 添加到 App

本仓库是私有的，App 无法直接用仓库地址读取列表，可用下面任一方式。

**单个添加（所有平台）**：把需要的 `.js` 文件传到设备上，打开「漫画源」页 →「使用配置文件」，选择该文件。

**用列表添加（电脑与同一局域网的设备）**：在电脑上启动一个只提供本目录的临时网页服务器：

```bash
python3 -m http.server 18300 --bind 127.0.0.1 -d comic_sources
```

打开「漫画源」页 →「漫画源列表」，仓库地址填 `http://127.0.0.1:18300/index.json`，点「刷新」后逐个「添加」。手机要访问电脑时，把 `127.0.0.1` 换成电脑的局域网 IP（两处都要换），用完就关掉服务器。

**Headless CLI**：服务器运行时执行

```bash
"<App 可执行文件>" --headless --json sources install --url http://127.0.0.1:18300/copy_manga.js
```

`--url` 只能在本机 CLI 使用。HTTP API 与 Docker 通过设置里的仓库地址安装，见 [Headless CLI](headless_doc.md)。

## 更新时注意

合集里的脚本保持来源原样，脚本内的更新地址仍指向各自原仓库。App 按「仓库地址」里列表的版本号提示更新，用上游列表时，更新可能把可用的脚本换成不能用的版本。更新前请保留原文件。

## 重新测试与生成

测试工具在 `tool/source_audit/`。`manifest.json` 把每个第三方脚本固定到提交号与 SHA-256，每个脚本使用独立的空数据目录（没有账号和个人数据）。`--work` 必须位于 App 可访问的目录内（macOS 为 App 容器）。

```bash
python3 -I tool/source_audit/run_sources.py --app "<App 可执行文件>" --work "<工作目录>" --jobs 4
```

```bash
python3 -I tool/source_audit/build_bundle.py --results tool/source_audit/results.json --cache "<工作目录>/scripts" --out comic_sources
```

成人图库类的源只验证到页面列表：搜索结果无法控制，因此测试不下载图片，也不记录标题。

## 来源与许可

每个脚本的版权归原作者所有。下载来源、提交号、许可证和更早的出处见[合集列表](../comic_sources/README.md)。

- 只有 `NONO-ChisaKotegawa/venera-sources` 带开源许可证（MIT），其余来源（含上游 `venera-app/venera-configs`）没有许可证文件。上游 App 的 GPL-3.0 许可证属于另一个仓库。
- 移植自 keiyoushi/extensions-source 的部分（Apache-2.0）和内含的库（MIT）按各自许可证署名，原文在 `comic_sources/licenses/`。
- `LX7kM9/venera-configs` 声明原创源允许二次修改发布，不允许直接搬运，这类脚本只提供原文件地址。
- 公开分享列表时使用 `comic_sources/index_links.json`：每一项的地址指向原作者仓库的固定提交，不含脚本副本。用上面的本机服务器时，仓库地址填 `http://127.0.0.1:18300/index_links.json`；放到公开网址后填该网址。
