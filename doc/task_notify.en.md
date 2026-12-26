# Result notifications (webhook)

[简体中文](task_notify.md) | **English**

When a scheduled task ends or a follow-update check finds new chapters, Venera Netmatic can send a message to an address you set, for example to get the results of a Headless or Docker instance on a NAS or server on your phone. Four formats are supported: generic JSON, [ntfy](https://ntfy.sh/), Telegram bots, and Bark.

## Platforms

| Platform | How to set it up | When messages are sent |
|---|---|---|
| Windows, macOS, and Linux desktop | The bell button "Result notifications" at the top right of the scheduled task page | While the app is running, when a scheduled task ends or an update check finds new chapters |
| Android, iOS | Same | Same; scheduled tasks do not run while the system suspends the app in the background, so nothing is sent then |
| Headless CLI / `service serve` / Docker | The `notify set` command (also through the HTTP gateway) | Scheduled tasks in the worker, `scheduler run/rundue`, and `updatesubscribe` |

The setting is saved in `appdata.json` in the data directory under the key `taskNotifyWebhook`. It is not synced over WebDAV: the address usually contains a secret, and several devices sending at once would give you duplicates. The device (or Docker worker) where you set it is the one that sends.

## Events

| Event | Default | Content |
|---|---|---|
| `taskFailed` | On | A scheduled task failed (not when you stopped it) |
| `taskSucceeded` | Off | A scheduled task finished successfully (skipped runs are not sent) |
| `updatesFound` | On | An update check found new chapters; lists up to 10 titles |

A message that cannot be sent is only logged and does not affect the task result. Before a one-shot CLI command exits, it waits up to 15 seconds for messages that are still being sent.

## Setting it up in the app

1. Open the scheduled task page and tap the bell button "Result notifications" at the top right.
2. Enter the webhook address and choose the format; Telegram also needs the chat ID.
3. Choose the events to send, tap "Test" to confirm that the message arrives, and then "Save".

Saving an empty address turns notifications off. Turning off the "Enabled" switch pauses them and keeps the settings.

## Headless commands

```bash
# Show the settings (only the host name, never the full address)
notify get
# ntfy: the server address plus the topic
notify set --webhook https://ntfy.sh/my-venera-topic --format ntfy
# Telegram: https://api.telegram.org/bot<TOKEN>, plus --chat-id
notify set --webhook https://api.telegram.org/bot123456:ABC --format telegram --chat-id 987654321
# Bark: https://api.day.app/<KEY>
notify set --webhook https://api.day.app/YOUR_KEY --format bark
# Generic JSON with chosen events
notify set --webhook https://example.com/hook --events '["taskFailed","taskSucceeded","updatesFound"]'
# Change only the events, or pause, keeping the address and format
notify set --events '["taskFailed"]'
notify set --disabled
# Send a test message
notify test
# Remove the settings
notify clear
```

With Docker, submit them through the HTTP gateway, for example:

```bash
curl -s -H "Authorization: Bearer $(cat /private/api-token)" \
  -H 'Content-Type: application/json' \
  -d '{"args":["notify","set","--format","ntfy"],"secrets":{"webhook":"https://ntfy.sh/my-venera-topic"}}' \
  'http://127.0.0.1:8080/v1/commands?wait=10'
```

Over the HTTP API and MCP the address goes in `secrets`, and `--webhook` is refused, so the address is never written to the request records. To keep it out of the shell history in the one-shot CLI, put `{"webhook":"https://..."}` in a file and use `--credentials-file`, or pass it on standard input with `--credentials-stdin`.

`notify get` is a read command; `notify set`, `notify test`, and `notify clear` need a token that can write.

## Requests by format

Every request is a `POST` with content type `application/json` and a 10-second timeout; a 2xx response counts as success.

- **Generic JSON**: sent to the address as entered, with this body:

  ```json
  {
    "event": "taskFailed",
    "title": "Venera Netmatic: Daily ranking failed",
    "message": "Error message",
    "app": "Venera Netmatic",
    "version": "2.8.10",
    "time": "2026-12-10T08:00:00.000Z",
    "data": {"taskId": "...", "taskName": "Daily ranking", "type": "rankingMonitor", "state": "failed", "error": "...", "summary": {}}
  }
  ```

  For `updatesFound`, `data` is `{"folder", "count", "titles"}`.

- **ntfy**: the address is `https://server/topic`. The message is published as JSON to the server's root address, with the last segment of the address as `topic`, plus `title`, `message`, and a tag.
- **Telegram**: the address is `https://api.telegram.org/bot<TOKEN>` (with or without `/sendMessage`). Sends `chat_id` and `text`, with the title and the message on separate lines.
- **Bark**: the address is `https://api.day.app/<KEY>`. Sends `title` and `body`, in the group `Venera Netmatic`.

Requests follow the app's network settings (proxy, DNS overrides, and so on).

## Security

- Treat the webhook address like a password and do not share it. Neither `notify get` nor the gateway returns the full address.
- Messages include task names, error messages, and the titles of updated comics. Do not turn this on if that should not leave the device.
