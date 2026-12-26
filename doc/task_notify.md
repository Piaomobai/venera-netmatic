# 任务结果推送（Webhook）

**简体中文** | [English](task_notify.en.md)

定时任务结束、追更检查发现新章节时，Venera Netmatic 可以向你设置的地址发送一条通知，适合把 NAS 或服务器上的 Headless/Docker 运行结果推送到手机。支持四种格式：通用 JSON、[ntfy](https://ntfy.sh/)、Telegram 机器人和 Bark。

## 适用平台

| 平台 | 设置方式 | 何时推送 |
|---|---|---|
| Windows、macOS、Linux 桌面版 | 定时任务页右上角的铃铛按钮“结果推送” | App 运行期间定时任务结束、追更检查发现新章节 |
| Android、iOS | 同上 | 同上；App 在后台被系统暂停时定时任务不会运行，也就不会推送 |
| Headless CLI / `service serve` / Docker | `notify set` 命令（也可通过 HTTP 网关提交） | worker 中的定时任务、`scheduler run/rundue`、`updatesubscribe` |

设置保存在数据目录的 `appdata.json` 中，键名 `taskNotifyWebhook`。它不随 WebDAV 同步：地址里通常包含密钥，而且多台设备同时推送会收到重复通知。在哪台设备（或哪个 Docker worker）上设置，就由哪台推送。

## 事件

| 事件 | 默认 | 内容 |
|---|---|---|
| `taskFailed` | 开 | 定时任务失败（不含手动停止） |
| `taskSucceeded` | 关 | 定时任务成功完成（跳过的运行不推送） |
| `updatesFound` | 开 | 追更检查发现新章节，列出最多 10 个作品名 |

推送失败只记录在日志中，不影响任务结果。单次 CLI 命令退出前最多等待 15 秒，让尚未发出的通知发送完。

## 在 App 中设置

1. 打开“定时任务”页面，点右上角铃铛按钮“结果推送”。
2. 填写 Webhook 地址，选择格式；Telegram 另需填写聊天 ID。
3. 勾选要推送的事件，按“测试”确认能收到，再按“保存”。

地址留空并保存即关闭推送；关闭“启用”开关可暂停推送并保留设置。

## Headless 命令

```bash
# 查看设置（不显示完整地址，只显示主机名）
notify get
# ntfy：地址为服务器加主题
notify set --webhook https://ntfy.sh/my-venera-topic --format ntfy
# Telegram：地址为 https://api.telegram.org/bot<TOKEN>，另需 --chat-id
notify set --webhook https://api.telegram.org/bot123456:ABC --format telegram --chat-id 987654321
# Bark：地址为 https://api.day.app/<KEY>
notify set --webhook https://api.day.app/YOUR_KEY --format bark
# 通用 JSON，并指定事件
notify set --webhook https://example.com/hook --events '["taskFailed","taskSucceeded","updatesFound"]'
# 只改事件或暂停，保留地址和格式
notify set --events '["taskFailed"]'
notify set --disabled
# 发送测试通知
notify test
# 删除设置
notify clear
```

Docker 中通过 HTTP 网关提交，例如：

```bash
curl -s -H "Authorization: Bearer $(cat /private/api-token)" \
  -H 'Content-Type: application/json' \
  -d '{"args":["notify","set","--format","ntfy"],"secrets":{"webhook":"https://ntfy.sh/my-venera-topic"}}' \
  'http://127.0.0.1:8080/v1/commands?wait=10'
```

通过 HTTP API、MCP 提交时，地址放在 `secrets` 里，不接受 `--webhook`；这样地址不会写进请求记录。单次 CLI 不想让地址出现在命令行历史时，可以把 `{"webhook":"https://…"}` 写入文件，改用 `--credentials-file`，或用 `--credentials-stdin` 从标准输入传入。

`notify get` 为只读命令；`notify set`、`notify test`、`notify clear` 需要可写 token。

## 各格式的请求

所有请求均为 `POST`，内容类型 `application/json`，超时 10 秒，返回 2xx 视为成功。

- **通用 JSON**：发送到所填地址，内容为

  ```json
  {
    "event": "taskFailed",
    "title": "Venera Netmatic: 每日排行 failed",
    "message": "错误信息",
    "app": "Venera Netmatic",
    "version": "2.8.10",
    "time": "2026-12-10T08:00:00.000Z",
    "data": {"taskId": "...", "taskName": "每日排行", "type": "rankingMonitor", "state": "failed", "error": "...", "summary": {}}
  }
  ```

  `updatesFound` 的 `data` 为 `{"folder", "count", "titles"}`。

- **ntfy**：地址 `https://服务器/主题`。以 JSON 发布到服务器根地址，`topic` 取地址最后一段，带 `title`、`message` 和标签。
- **Telegram**：地址为 `https://api.telegram.org/bot<TOKEN>`（也可直接写到 `/sendMessage`），发送 `chat_id` 与 `text`（标题与内容各一行）。
- **Bark**：地址 `https://api.day.app/<KEY>`，发送 `title`、`body`，分组为 `Venera Netmatic`。

请求经过 App 的网络设置（代理、DNS 覆盖等）。

## 安全提示

- Webhook 地址相当于密码，请勿分享；`notify get` 和网关返回结果都不包含完整地址。
- 推送内容包括任务名、错误信息和更新的作品名。不希望这些内容离开设备时请不要开启。
