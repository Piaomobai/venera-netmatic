# Headless 漫画源登录

**简体中文** | [English](headless_auth.en.md)

账号操作由持有数据目录锁的 Flutter worker 执行。AI 和 API 网关不直接读写账号文件。密码登录及 Cookie 登录取决于源提供的能力，WebView/验证码交互返回 `interaction_required`。

## 准备与选源

将可信的漫画源 `.js` 放入 `<data-dir>/comic_source/`。使用常驻服务时，在放入脚本后启动或重启 worker。首次使用 picacg 只需要脚本，不需要事先在 GUI 登录。安装脚本意味着执行该脚本；API 不接受上传脚本、读取任意凭据文件或执行任意 JavaScript。

以下独立 CLI 示例从 Linux 发布包的 `bundle/` 目录运行。macOS 和 Windows 的程序路径见 [Headless CLI](headless_doc.md)。若 worker 已占用该数据目录，账号操作使用下文的 [常驻服务/API](#常驻服务api)。

```bash
./venera_netmatic --headless --json --data-dir /private/profile sources list
./venera_netmatic --headless --json --data-dir /private/profile sources status picacg
```

每条搜索、详情或下载命令中的 `sourceKey` 选择漫画源，不存在共享的“当前源”。`sources list` 的 `account` 对象列出登录方式、Cookie 字段顺序、是否支持远端校验和本地会话状态，不返回用户名、密码、Cookie 或 token。

## 首次登录

密码凭据格式：`{"username":"账号","password":"密码"}`。Cookie 格式：`{"cookies":["值1","值2"]}`，顺序对应 `cookieFields`。不接受密码命令行参数。

使用权限为 `0600` 或 `0400` 的私密 JSON 文件：

```bash
./venera_netmatic --headless --json --data-dir /private/profile \
  sources login picacg --credentials-file /private/picacg-login.json
```

也可以通过 `--credentials-stdin` 从标准输入读取 JSON，EOF 后提交。下例使用隐藏密码输入，不把密码写入 shell 历史或进程参数：

```python
import getpass, json, subprocess

credentials = {"username": input("账号: "), "password": getpass.getpass("密码: ")}
subprocess.run([
    "/absolute/path/to/venera_netmatic", "--headless", "--json",
    "--data-dir", "/private/profile", "sources", "login", "picacg",
    "--credentials-stdin",
], input=json.dumps(credentials), text=True, check=True)
```

macOS 的可执行文件位于应用包 `Contents/MacOS/Venera Netmatic`。沙盒构建的配置及凭据文件须放在应用容器可访问的位置。

picacg 登录后自动使用认证接口校验新 token。其他源若提供 `account.validateSession()`，同样自动校验；未提供的源返回 `unverified`，表示登录函数成功，但尚无独立远端校验。

## 失败、退出、换号与重试

```bash
# 查询本地状态，不发起远端登录
./venera_netmatic --headless --json --data-dir /private/profile sources status picacg
# 只校验当前会话，不自动续期
./venera_netmatic --headless --json --data-dir /private/profile sources verify picacg
# 使用已保存的账号密码重新认证
./venera_netmatic --headless --json --data-dir /private/profile sources reauth picacg
# 退出可以重复调用
./venera_netmatic --headless --json --data-dir /private/profile sources logout picacg
# 换号：先清除旧身份，再尝试新账号
./venera_netmatic --headless --json --data-dir /private/profile \
  sources login picacg --replace --credentials-file /private/other-account.json
```

同一个部署应始终使用相同的 `--data-dir`。已有账号时，不带 `--replace` 的登录返回 `already_logged_in`，保留旧会话。`--replace`、退出后登录或普通失败重试，一旦开始新的登录请求，失败后均保持退出状态，不恢复旧账号。凭据格式/权限错误、登录方式不支持及等待执行期间取消，不会清除原账号。

退出删除该源的账号、token、其他私有会话数据和已记录归属的 Cookie，清空网络缓存，保留源设置。漫画文件、本地书库、收藏、阅读记录、NAS 配置和任务数据库不受影响。Cookie 归属在源使用网络及 Cookie API 时记录并持久化；旧 GUI 配置中从未被该 worker 使用的 Cookie，仍依赖源自身的 logout 钩子清理。

| 状态/错误码 | 调用方应采取的动作 |
|---|---|
| `logged_out` | 提交新的凭据 |
| `unverified` | 本地有账号；如果 `canVerify` 为 true，调用 verify |
| `authenticated` | 最近登录、校验或续期成功；状态带最近校验时间，不保证未来请求仍有效 |
| `expired` / `authentication_required` | reauth；若无可复用密码，重新提交登录，或退出换号 |
| `authentication_failed` | 不自动反复重试；检查凭据后重新登录或换号 |
| `credentials_required` | 使用私密输入提交凭据；Cookie 会话不能用密码 reauth |
| `invalid_credentials` / `insecure_credentials` | 修正 JSON、字段顺序、大小或文件权限 |
| `already_logged_in` | 显式 logout 或 login --replace |
| `network_error` / `auth_rate_limited` | 检查连接或等待后显式重试，不在后台循环尝试密码 |
| `auth_invalid_response` | 检查源 API 地址、代理和脚本兼容性 |
| `interaction_required` | 在 GUI 完成人工交互后导入会话 |
| `source_cleanup_failed` | 本地凭据已清除，但脚本退出钩子失败；重启 worker 后重试 |
| `cleanup_required` | 当前 worker 已阻止继续使用清理失败的源；修复后重启 |
| `timeout` / `cancelled` / `queue_timeout` | 查询状态后决定是否重试；排队超时不会执行登录 |
| `interrupted` | worker 已重启；查询状态并重新提交，账号操作不会自动重放 |
| `persistence_failed` | 停止 worker，修复存储/权限并检查账号文件后再启动 |

登录和退出经过独占写队列，不会在下载传输执行到一半时换号。登录默认最多排队 30 秒；`--queue-timeout` 可在服务请求中覆盖。执行默认 60 秒，支持 `--timeout`。取消和超时是协作式的：已开始的账号脚本/网络请求先结束，再清理暂存 token，最后释放队列位置。源网络请求保留 15 秒传输期限；任意不结束的第三方 JS 无法被安全强杀，需要重启 worker。

已超时搜索对应的底层 JS Promise 也可能尚未结束。新账号操作会等这些调用结束，防止旧账号的自动续期随后覆盖新账号。

## 在网页上输入密码（AI 请求登录）

AI 客户端要登录漫画源时，网关生成一个登录网页。用户在浏览器里输入账号密码或 Cookie，内容直接交给网关和 worker，不进入 AI 对话。

1. AI 调用 MCP 工具 `venera_source_login`，参数为 `{"sourceKey":"picacg"}`。已经登录时返回 `alreadyLoggedIn`；换号加 `"replace": true`。
2. 返回 `loginUrl` 和 `loginId`，AI 把链接交给用户。声明支持网址式 elicitation 的客户端（MCP `2025-11-25`，例如 Claude Code）会直接询问是否打开这个网页；每个链接只询问一次，之后用同样参数调用会等待用户最多 20 秒并返回当前状态。
3. 用户在网页上输入并提交。页面显示登录结果，输错时可以在同一页重试。
4. AI 用 `{"loginId":"…"}` 再次调用（客户端自行打开网页时，用原来的参数重试），得到 `waiting`、`logging_in`、`logged_in`、`failed` 或 `expired`。

客户端没能打开网页时，AI 加 `"link": true` 取回链接文本。

链接的规则：

- 只对一个漫画源有效，10 分钟后过期（`--login-ttl` 或 `VENERA_LOGIN_TTL`，单位为秒）。
- 登录成功一次后失效；失败 5 次后失效。
- 同一个 token 对同一个漫画源只有一个有效链接。网关重启后链接全部失效，重新调用即可。
- 只读 token 不能生成链接；删除生成链接的 token 文件，链接随之失效。
- 拿到链接的人可以为这个漫画源提交账号，请只打开自己刚刚让 AI 生成的链接。

页面支持账号密码和 Cookie。只能通过 App 窗口内网页登录的漫画源返回 `interaction_required`。

不经过 MCP 时，可以用 HTTP API 生成和查询链接：

```http
POST /v1/login-links          {"sourceKey":"picacg","replace":false}
GET  /v1/login-links/<loginId>?wait=20
```

### 链接地址

浏览器打开的地址由 `--login-url`（或 `VENERA_LOGIN_URL`）决定，默认是 `http://127.0.0.1:<端口>`，适用于浏览器和网关在同一台机器。网关在 NAS 或另一台服务器上时，选一种方式：

- **SSH 隧道**（不需要改配置）：在浏览器所在的电脑运行 `ssh -L 8080:127.0.0.1:8080 用户@服务器`，直接打开默认链接。
- **HTTPS 反向代理**：`VENERA_LOGIN_URL=https://nas.example.com`。地址可以带路径前缀（如 `https://nas.example.com/venera`），代理需去掉前缀后转发。
- **可信局域网的 HTTP**：`VENERA_LOGIN_URL=http://192.168.1.10:8080`，并设置 `VENERA_LOGIN_ALLOW_HTTP=true`（或 `--login-allow-http`）。密码在网络上以明文传输，页面上会提示。不设置时网关拒绝生成链接（`insecure_login_url`）。

网关还需要监听浏览器能访问到的地址：直接运行时用 `--host 0.0.0.0`，Docker Compose 设置 `VENERA_API_BIND=0.0.0.0`（或服务器的局域网 IP）。这会让整个 API 在该网络上可访问，其他接口仍然需要 token。

## picacg 续期兼容

headless 为 picacg 提供源内的传输适配：API 返回 401 时合并并发重登，使用新 token 重试一次；如果其他请求已经换过 token，直接使用最新 token。搜索、详情、章节等调用因此共用续期流程，避免旧版详情脚本在重登成功后仍抛旧 401。重登被拒绝后标记 `expired`，等待显式操作，避免高频查询反复尝试错误密码。此适配只针对该源配置的 API 地址，不修改磁盘上的源脚本。

## 常驻服务/API

worker 已运行时，使用 API，而不是另开 CLI 抢占数据目录。

```http
POST /v1/source-auth
Authorization: Bearer <API密钥>
Content-Type: application/json

{"sourceKey":"picacg","action":"login","credentials":{"username":"账号","password":"密码"},"replace":false,"timeout":60,"queueTimeout":30}
```

返回 HTTP 202 和 request ID；通过 `GET /v1/requests/<id>` 等待结果，或 `POST /v1/requests/<id>/cancel` 取消。`action` 支持 `status`、`login`、`logout`、`verify`、`reauth`；只有 login 可携带 credentials/replace。其他动作只需 sourceKey/action，以及可选期限。

普通 `/v1/commands` 可提交状态、退出、校验和重认证命令。登录也可以走这里：`{"args":["sources","login","picacg"],"secrets":{"username":"账号","password":"密码"}}`，需要换号时在 `args` 加 `--replace`；MCP 用 `venera_command` 传同样的内容，见 [AI 接入 Headless](headless_ai.md#登录与需要密码的命令)。服务模式不读取 worker 本机的凭据文件。API 网关只在内存中转发凭据，worker 的请求日志只记录命令、源和期限。排队中的凭据在取消、过期、完成或关闭时释放；重启后未完成的账号操作标为 `interrupted`，必须显式重提。

为兼容源的自动重登，账号密码/token 保存在 worker 的源数据文件中，Cookie 保存在配置目录的 SQLite 中，均为明文、权限 `0600`；源目录权限 `0700`，写入采用临时文件原子替换。整个配置目录和备份应仅对部署账号开放，不能放进 Git、镜像、普通任务日志或交给 AI。API 密钥只交给可信客户端；远程连接应使用 TLS。
