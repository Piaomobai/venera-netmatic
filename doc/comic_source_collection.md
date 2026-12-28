# 内置漫画源

**简体中文** | [English](comic_source_collection.en.md)

App 自带 [一批漫画源](../comic_sources/README.md)，来自上游 `venera-app/venera-configs` 及各 fork 中实测可用的脚本，添加时不需要仓库地址，也不需要下载脚本。网站会改版、下线或限制地区，测试结果只代表测试当时、当时所用网络的情况。

内置不等于启用：新安装的 App 里没有任何漫画源，需要哪个添加哪个。已经安装的漫画源、它们的设置和登录状态不会被内置版本改动。

## 在 App 中添加

Android、iOS、macOS、Windows、Linux 相同：

1. 打开「漫画源」页，点「内置漫画源」。
2. 在顶部搜索框输入名称、key 或来源仓库筛选。
3. 点「添加」。打勾的是已经安装的。

标着「添加时从作者处下载」的项目，App 里只有作者原文件的地址，添加时需要联网。想把已经装好的同名源换成内置版本，先删除它再从这里添加（收藏、历史和下载保留）。

「来源与版权」按钮打开[来源列表](../comic_sources/README.md)，每个脚本的来源仓库、提交和许可证都在那里。

## Headless CLI、HTTP API、MCP 与 Docker

```bash
sources available --builtin                # 列出内置漫画源，--query 可筛选
sources install copy_manga --builtin       # 安装一个
sources update copy_manga                  # 更新
```

单次 CLI 的写法是 `"<App 可执行文件>" --headless --json sources install copy_manga --builtin`。HTTP API 传相同的命令参数；MCP 的 `venera_sources` 设 `available: true, builtin: true`，`venera_source_manage` 设 `action: install, builtin: true`。Docker 镜像同样带有内置漫画源。

## 更新

从内置列表添加的脚本，第一行记有 `// venera-netmatic: bundled source`，「检查更新」和 `sources update` 这样处理它：

- App 升级后带来了更新版本的脚本，用 App 里的版本更新。
- 仓库地址里的列表有比 App 自带版本还新的版本时，按脚本自己的更新地址下载。
- 其他情况保持 App 里的版本，本项目对脚本做的修补不会被原仓库的旧文件覆盖。

登录状态和源设置在更新时保留。自己编辑过内置脚本时，更新会换掉改动；删掉第一行的标记，这个脚本就按普通漫画源更新。

## 打包时只带有授权的脚本

默认打包带全部内置脚本。要让安装包只含有开源许可证的脚本，在打包用的副本上先运行：

```bash
python3 tool/source_audit/licensed_only.py
```

它删掉没有开源许可证的脚本，把对应项目改成指向原作者文件的固定提交地址，App 在添加时从那里下载。本项目修补过、又没有许可证的脚本会换成未修补的原文件。这一步直接改动 `comic_sources/`，不要在开发用的工作目录里提交结果。

## 不用内置功能时

`comic_sources/` 也可以当作普通的漫画源仓库使用。在本机开一个只提供本目录的网页服务器：

```bash
python3 -m http.server 18300 --bind 127.0.0.1 -d comic_sources
```

在「漫画源列表」把仓库地址填成 `http://127.0.0.1:18300/index.json`。`index_links.json` 是只指向原作者文件、不含脚本副本的列表。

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

脚本版权归原作者所有。下载来源、提交号、许可证和更早的出处见[来源列表](../comic_sources/README.md)。若侵权请联系删除：在 [GitHub Issues](https://github.com/Piaomobai/venera-netmatic/issues) 提出脚本名称。

- `NONO-ChisaKotegawa/venera-sources` 带开源许可证（MIT）；其余来源（含上游 `venera-app/venera-configs`）没有许可证文件。上游 App 的 GPL-3.0 许可证属于另一个仓库。
- 移植自 keiyoushi/extensions-source 的部分（Apache-2.0）和内含的库（MIT）按各自许可证署名，原文在 `comic_sources/licenses/`。
- `LX7kM9/venera-configs` 声明原创源允许二次修改发布，不允许直接搬运，这类脚本只提供原文件地址。
