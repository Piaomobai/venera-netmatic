# Local library, download location, and NAS pages

[简体中文](library_ui.md) | **English**

This page explains grouping on the Local page, storage management, remembering the download location, and the NAS library page. These are graphical interface features and behave the same on Android, iOS, macOS, Windows, and Linux. The Headless CLI, HTTP API, and Docker have no equivalent interface; downloading to a NAS there is still specified by the `--nas` option or the task configuration. See [Headless mode](headless_doc.en.md).

## Grouping on the Local page

The Local page groups comics by source by default. Comics you imported manually go into the "Local import" group.

To switch to a single ungrouped grid, open the Local page, tap the sort button in the upper right, turn off "Group by source", and tap "Confirm". The setting is stored on this device only and is not synced over WebDAV.

## Storage management

Each row shows the cover, title, size, number of chapters, and author.

| Action | Result |
|---|---|
| Tap a row | Start reading |
| Long-press a row | Enter multi-select mode |
| `⋯` on the right, or right-click | Open the menu: select, open folder, manage chapters, delete |

Checkboxes appear only in multi-select mode. In that mode, tap a row to select or deselect it. The top bar offers select all and delete. Tap the close button in the upper left (or use the system back action) to leave multi-select mode.

## Remembering the download location

Once you have added a NAS connection, the app asks where to save each download. Tick "Remember my choice" to stop being asked.

To change or clear the choice, open "Settings → Network → NAS Storage" and, under "Download destination" below the connection list, choose "Ask every time", "Local storage", or a connection. The setting is stored on this device only.

### When the NAS is unreachable

| Situation | Behavior |
|---|---|
| The remembered NAS cannot be reached when a download starts (after waiting up to 10 seconds) | You are asked again, with "Local storage" preselected. If you leave "Remember my choice" unticked, the remembered NAS is kept and used again next time |
| The remembered connection has been deleted | The choice is forgotten and you are asked again |
| The connection drops while a downloaded comic is being uploaded to the NAS | The task reports an error and moves to the end of the queue, and the queue continues with the next comic; see [Download queue](downloads.en.md#automatic-continuation). The comic does not appear on the Local page until the upload succeeds or is abandoned |

In the third case, the failed task's menu offers "Keep on this device only" (the top bar of the download page also offers it when the failed task is first in the queue). Choosing it changes every task bound for the same NAS, including those whose upload already failed, to be saved on this device only, and queues them again. Once the NAS is back, run a NAS sync to upload them. You can also leave it alone, wait for the NAS to come back, and tap "Start": the queue continues from the beginning, and comics that are already downloaded only have their upload retried.

Scheduled tasks and Headless use their own configured NAS and are not affected by the choice remembered here.

## NAS library page

- The buttons at the top are, in order, full sync, refresh, and manage NAS connections. If you have several connections, tap a connection tab to switch.
- Comics are laid out according to the comic display mode and tile size under "Settings → Appearance".
- Tap a card to open its details page, where you can read from the NAS or download to this device.
- Long-press a card (right-click on desktop) to open details, read from the NAS, or copy the title.

For adding and editing NAS connections, see [Multi-device sync and recovery](webdav_sync.en.md).
