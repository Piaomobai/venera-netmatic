# Changelog

[简体中文](CHANGELOG.md) | **English**

## Unreleased

### Added

- **Built-in comic sources**: the app ships 111 comic sources (one of them is downloaded from its author when added). Open Comic Source, choose Built-in sources and add the ones you want; Headless, the HTTP API, MCP and Docker use `--builtin`. See [Built-in comic sources](doc/comic_source_collection.en.md) and [origins and rights](comic_sources/README.en.md).

### Fixes

- **SMB crash**: the app crashed when an SMB server stopped responding, for example when a phone left the home network while connected. It now reports a timeout, and works again after reconnecting.
- **Sync overwriting reading progress**: records read on this device and not yet uploaded were lost when another device's backup was downloaded. They are now kept and uploaded afterwards; see [Reading records on two devices](doc/webdav_sync.en.md#reading-records-on-two-devices).
- **Lost upload answer**: when a backup was stored but the answer was lost with the connection, uploads kept reporting a newer backup on the server, and the automatic download at the next start overwrote newer progress with it. The app now recognizes its own upload.
- **Leftovers on the server**: `*.venera.uploading` files from interrupted uploads were never removed.
- **Crash when a website is unreachable**: When a comic website did not answer the connection at all, the app exited after about 15 seconds. It now explains the problem and can retry.
- **First sync on a new device**: If the home page was being redrawn while data was downloaded from WebDAV, the whole interface froze until the app was restarted.
- **Network favorites**
  - When converting to or updating a local folder failed, the reason vanished after a moment. It now stays on the screen.
  - After a folder was created or deleted, or a comic added or removed, opening the list again within 5 seconds showed the previous content.
  - Removing a comic from one folder did not tell the source which folder it was.
  - Creating and deleting folders logs in again when the login has expired.
  - When the network favorites could not be read on the details page, the favorites panel was unusable. Local favorites now keep working and the network part can be retried.
- **Without the comic source**: After a source was removed, downloaded comics opened from favorites or history had no "Read" button, and adding them to favorites stored the wrong source.
- **Rankings**: When one ranking failed to load, the others could not be chosen. Categories whose value starts with "-" were reduced to the last one.
- **Categories**: A failure to load the options showed a spinner forever. The reason is now shown and it can be retried.
- **Explore pages**: Mixed pages lost their first comics, did not load the next page when the first one did not fill the screen, and were blank without content.
- **Search**: A search without results showed a blank page. It now says "No search results found".
- **Follow updates**: Updates were never found for sources that add the chapter after the date, such as MangaDex.
- **Reader**
  - The arrow keys stopped at the end of a chapter. They now go to the next or previous chapter, in the continuous modes too.
  - In horizontal continuous mode the progress stopped a few pages before the end of a chapter, and tapping did not reach the next chapter.
- **Comments**: Comments appeared twice, or a page that failed could not be retried.
- **Rating**: Submitting without dragging sent 0 instead of the rating on the screen.
- **Error messages**: When a website refused access, sent nothing or answered with a web page, only `SyntaxError` was shown. The answer of the website is now explained.
- **Cookie login**: "Invalid cookies" was shown when the website had an error. The actual reason is now shown.
- **Proxy settings**: A proxy with a prefix such as `socks5://` was shown as empty when the settings were opened again, and got a wrong format with a username.
- **Details page**: It did not open when the update date was not a date, such as "Today". The like count was off by one for comics already liked.
- **MangaDex**: titles were empty when the system language was neither Chinese nor English. English is now used.
- **Blank pages**: Searching the built-in sources without a match, or opening "Local" with no comics, showed a blank page. Both now say so.
- **Timeout message**: A website that did not answer was reported as a server too busy. The message now only says that no response arrived.
- **Website unreachable at start-up**: When a comic source's start-up request failed, built-in values were used until a restart (for example JM's list of domains). It is now tried again the next time the source is used after 5 minutes.
- **Status codes**: When a source script only reports a status code, such as CopyManga's 210, the website's own words are added.
- **Headless**: An unreachable comic source is reported with its host and reason, and `comic image` shrinks pictures wider or taller than 8000 pixels.

## 2.8.11

### Fixes

- **Restore local downloads**: restoring after the local library list was damaged numbered the comics anew in folder order, so favorites and history opened other comics and downloads became local comics; Headless `library restore` did the same. Comics now keep their id and source.
- **Reading history**: after returning from the reader, the history list could still show an earlier page.
- **Import**: a comic in the EhViewer downloads whose folder is gone now counts as a failed import.
- **Large pages**: through the resident service (HTTP API, MCP), reading a page of roughly 780 KB to 1.2 MB answered `result_too_large`; it is now returned.
- **AVIF images**: some AVIF files, such as those from hitomi.la, were not recognized: Headless `comic image` answered "not a recognizable image" and downloaded pages had no extension. They are now handled as AVIF, and MCP returns a text note for image types a client cannot display.
- **Sources with a broken page count**: a search failed altogether in Headless when the source computed a total page count that is not a number; it now counts as unknown.
- **Linux without a system language**: in Docker and other environments with no `LANG`, every MangaDex title was empty; such a system is now treated as English.
- **MangaDex**: searching and reading were stopped by MangaDex's bot challenge page, which refuses a User-Agent that imitates a browser; requests to MangaDex now carry the app's own name.
- **Imported comics**: in Headless, `comic get` and `comic chapters` (MCP `venera_comic`) answered "comic source not found" for a `local` comic; they now read the local library. A wrong chapter ID is reported as a wrong argument instead of a missing source.
- **Damaged databases**: with a damaged reading history, favorites, or local library list, the home page showed only a database error, and an emptied one was opened as brand-new data. The original is now renamed and kept, the app stays usable, and the home page offers to restore from WebDAV, restore local downloads, import a backup, or save the original.
- **Locked database, full storage**: the home page could not open in either case. It now opens, the original is left as it is, and a restart after resolving the cause brings everything back.
- **Sync**: while history or favorites are unavailable, WebDAV uploads, automatic sync, and the NAS app data backup are paused.
- **Damaged settings**: when the settings file is damaged and has no backup, the home page says that the defaults are in use and where the original is kept. An undamaged `implicitData.json` (sorting and grouping of the local page and so on) is left as it is.
- **Damaged download queue**: when the download queue file could not be read, no more downloads could be added, and every Headless command and the resident service failed to start. The original is now renamed and kept, the queue starts empty, and the home page and `data status` say so.
- **Headless with data it cannot open**: a locked or full-disk cookie or schedule database now returns `data_unavailable`; a damaged settings file without a backup now falls back to the defaults, keeping the original, instead of failing every command.
- **HTTP API**: when the request record cannot be written to disk, the response is 503 `persistence_failed`, not a bad request.
- **Comic folder**: when the record of the folder location cannot be read, the prompt says so; choose the folder again.
- **Accessibility**: the icon buttons of the side bar have names that screen readers can read.
- **Linux**: opening the reader no longer logs a battery exception on a system without a D-Bus system bus.
- **Follow updates**: while the favorites database was damaged or unavailable, the chosen follow-updates folder was cleared from the settings.
- **Search**: a multi-select search option without a default showed an error on the search page, and the default of a single-value option arrived wrapped in quotes.
- **Downloads**: "Move To First" on a task that had just finished raised an error.
- **Linux**: "Share" in the reader did nothing and now saves the file; text is copied to the clipboard when the system cannot share it.
- **Window size**: on a busy computer the size saved could be the one from before a change (1280x720 on Linux), and was used at the next launch.
- **Import**: the reason an import failed, such as a damaged archive, was covered by "Imported 0 comics".
- **Import**: importing from folders or EhViewer, or restoring local downloads, stopped at the first comic that could not be read or copied. That comic is now skipped, the others are imported, and the number of failures is shown.
- **Export**: exporting app data left a temporary file in the cache, and the loading dialog stayed open when the export failed.
- **Reader and interface**: long-press zoom, menu actions that finish after their page is closed, and covers that fail to load no longer leave unhandled exceptions.
- **Comic details page**: the like button told the comic source to unlike when liking, and the reverse. JM and Picacg in the known source list are not affected.

### New

- Headless commands `data status` and `data dismiss`; see [Damaged data and recovery](doc/data_recovery.en.md).
- **Headless management commands**, available in the CLI, HTTP API, MCP, and Docker; see [Headless management commands](doc/headless_manage.en.md):
  - Favorites: `favorites add/remove/move/find` and `favorites create-folder/delete-folder/rename-folder` change the same local favorites as the app.
  - Reading history: `history remove`.
  - Comic sources: `sources available` shows the source list with installed and update state; `sources install/update/remove` work by key. The HTTP API and MCP accept only keys from the list; `--url` is limited to the one-shot CLI.
  - Explore pages: `explore list/get`.
  - Comic pages: `comic pages` lists a chapter's images, and `comic image` returns one page, resized when too large; downloaded chapters are read from local files. The MCP tool `venera_comic_image` returns the picture itself, so AI models with vision can look at it.
  - Follow updates: `updates status` sums up comics with new chapters, never checked, due, or without their source; `updates mark-read` clears update marks; the `updatesubscribe` result now has `failures`, the comics that could not be checked.
- **Result notifications**: when a scheduled task fails or finishes, or follow updates find new chapters, a message can go to ntfy, Telegram, Bark, or a generic webhook. Set it at the top right of the scheduled task page on every platform, or with `notify get/set/test/clear` in Headless and Docker (the HTTP API and MCP take the address in `secrets`); the setting is not synced over WebDAV. See [Result notifications](doc/task_notify.en.md).
- **AI and API clients can log in**: comic source login, and adding a Komga, Kavita, or OPDS library that needs a password, work through the MCP `venera_command` tool or `/v1/commands`, with the password in `secrets`.
- **Login page**: when an AI needs to log in to a comic source, the gateway returns a one-time web link valid for 10 minutes. The account and password, or the cookies, are typed in the browser and never pass through the AI. MCP clients with URL mode elicitation ask directly whether to open it. See [Typing the password on a web page](doc/headless_auth.en.md#typing-the-password-on-a-web-page-when-an-ai-asks-to-log-in).
- **Read-only tokens**: the MCP tool list includes download queue queries and query commands, and `help` lists only the commands the token may use.
- **help**: over the resident service, `help` no longer lists the credential options that only a one-shot CLI accepts, and says which commands take `secrets`.
- **Headless account features**: scripts, the HTTP API and MCP can read and change account content on comic source websites: network favorites and their folders (`network-favorites`), comic and chapter comments (`comments`), comic likes and ratings (`comic like` / `unlike` / `rate`). `sources list` shows what each source supports. See [Headless account features](doc/headless_account.en.md). Write commands are never retried automatically; an unclear result returns `outcome_unknown`, so a comment is not posted twice.
- **Manage NAS and settings with AI**: Headless can add, change, and remove NAS connections, configure WebDAV sync, and read and write app and comic source settings. See [Headless settings commands](doc/headless_settings.en.md).
- **Headless local library and downloads**: scripts, the HTTP API and MCP can check disk space, delete, import and export (CBZ, PDF, EPUB) local comics, pause a single download and reorder the queue, clear reading history, manage image favorites, and sync one comic to NAS (`nas upload <connectionId> <source> <comicId>`). Commands that delete need `--yes`. See [Headless local library and downloads](doc/headless_library.en.md).

## 2.8.10+37 — 2026-12-25

### Fixes

- **White screen at launch**: a damaged image cache database kept the app on a blank screen (since 2.7.2, which indexed the cache at launch without handling failure). Startup no longer opens the cache; when reading or writing it fails, images come from the network, and a damaged cache database is replaced.
- **White screen at launch**: an empty or damaged settings file stopped startup forever.
- **Startup**: the app now starts when the cookie database cannot be opened; logins are not saved for that run (Headless still reports the error and exits).
- **Startup**: if startup fails or takes over 15 seconds, a diagnostic screen appears instead of a blank one. See [Startup and troubleshooting](doc/startup.en.md).
- **Settings**: once the synced copy of the settings was damaged, no later settings change was saved.
- **Local library**: if the chosen comic folder cannot be opened at launch, the app now says so, and choosing it again restores access even though it is not empty; nothing in it is overwritten or removed.

### Building

- The iOS cloud build is pinned to Xcode 26.6 and links the system SQLite directly.
- The Windows cloud build script is saved as UTF-8 with a BOM so that PowerShell 5.1 can parse it.
- The APK signing script now asks for the password when there is no `key.properties`, instead of exiting silently.

## 2.8.9+36 — 2026-12-24

### Fixes

- **Downloads**: canceling a whole-archive download now also removes the empty author and comic source folders it leaves behind (2.8.8 missed this case).

### Building

- Added scripts for [building the Windows, Linux, and Android versions](doc/cloud_build.en.md) on a cloud machine, and a script that signs the APKs on the computer holding the key and checks the certificate.

### Documentation

- Added download and install instructions to the README and updated the feature list.
- Tidied the README and documentation: removed outdated content and development notes, and removed the 2.7.2 fix acceptance checklist. No changes to the app itself.

## 2.8.8+35 — 2026-12-23

This version fixes two small problems in the interface on all platforms. Headless is unchanged: removing a download task there still keeps the downloaded files.

### Fixes

- **Downloads and local library**: canceling a download or deleting a comic now also removes the empty author and comic source folders it leaves behind.
- **Comic source settings**: when a source script replaces a setting with plain text (CopyManga does this), opening the comic source page no longer logs the same error over and over.

## 2.8.7+34 — 2026-12-23

This version fixes importing on macOS, the crash at launch on iOS 27, and other problems, and provides every document in both Chinese and English.

### Fixes

- **Importing and images on macOS**: fixed the endless spinner after choosing a folder when importing comics, "Copy Image" in the reader doing nothing, and the system proxy not being read (2.8.6 and some earlier versions are affected). If an import fails, the reason is shown instead of staying in the loading state.
- **iOS 27**: fixed the iOS version crashing at launch when built with Xcode 27 (iOS 27 SDK).
- **Logging out**: logging out of a comic source in the interface now really clears the cookies that source used; in 2.8.6 only Headless cleared them. `Network.deleteCookies` in source scripts also accepts a bare host. See [JavaScript API](doc/js_api.en.md).
- **Network favorites**: deleting a favorite on the network favorites page now passes its `favoriteId` to the comic source. See [Comic source development](doc/comic_source.en.md).
- **Comic source API**: `HtmlNode.toElement()` no longer always returns `null`.
- **Local library**: sorting by name is now ascending and follows numeric value (2 comes before 10).

### Interface

- A NAS that has never been synced shows "No synchronized comics on this NAS" instead of a technical error.
- The "Storage" card on the home page updates its count right after comics are imported or deleted.
- Copying an image shows "Copied", or a message if it fails.
- Setting the storage path to the current folder now explains that the folder is already the storage path.
- Added missing Simplified and Traditional Chinese translations for the language option, ranking options, DNS settings, debug page, and several buttons and messages, and fixed a typo in Traditional Chinese.

### Documentation and building

- Every document has a Simplified Chinese and an English version, and outdated content was corrected against the code. Help buttons in the app open the version for the interface language.
- Added scripts and instructions for [building the iOS and macOS versions on a cloud Mac](doc/cloud_mac_build.en.md).

## 2.8.6+33 — 2026-12-22

This version merges three batches of bug-hunting fixes (reading and downloads, NAS and sync, comic sources and Headless) with interface adjustments made after comparing with the original Venera. It takes effect on all platforms, and everything not related to the interface also applies to the Headless CLI, HTTP API, and Docker.

### Downloads

- **Automatic continuation**: after you cancel a task that is downloading or has failed, or after the current task fails, the next comic starts automatically. Failed tasks move to the end of the queue and are tried once more after the others finish. The queue still stops when the disk is full or you paused it manually. When a source rate-limits requests or requires login or verification, its other tasks are not requested next; only tasks from other sources continue. See [Download queue](doc/downloads.en.md).
- **Tasks whose comic source is not installed**: the download page and Headless `downloads list` show tasks whose comic source was removed, and you can remove them. They return to the queue after the source is installed again. Previously one such task prevented the whole queue from loading.
- **Whole-book downloads**: images inside subfolders of an archive are now recognized and read in order.
- **Integrity**: a comic without any images no longer counts as a successful download, and empty chapters are no longer marked as downloaded. A deleted download directory is recreated automatically. Canceling a task keeps chapters that were downloaded earlier. During short network drops, single images are retried at intervals.
- **Download location**: the save location can be remembered and changed on the "NAS Storage" page. If the remembered NAS cannot be reached, you are asked again. After a failed NAS upload you can choose "Keep on this device only", which changes all tasks bound for that NAS to local storage at once. See [Remembering the download location](doc/library_ui.en.md#remembering-the-download-location).

### Reading, local library, and favorites

- **Very long strips**: on Android, iOS, and macOS, images taller than the GPU texture limit are scaled down proportionally instead of being squashed. Extremely large images are shrunk before decoding to avoid running out of memory.
- **Reader and image cache**: actions no longer crash while a chapter is loading or after it failed to load. A saved page number out of range is corrected automatically. A downloaded chapter with missing files is read online instead. A cache write interrupted halfway no longer leaves a broken image, and images can still be shown when the disk is full. Image favorites read the correct local page.
- **Import and export**: images are sorted by numeric value, extensions are case-insensitive, and system files such as `.DS_Store` and `__MACOSX` are ignored. CBZ files with one folder per chapter are supported. Exports follow chapter order. Very long Chinese titles and titles containing `/` no longer make importing or saving fail. See [File recognition and sorting on import](doc/import_comic.en.md#file-recognition-and-sorting-on-import).
- **Favorites and history**: fixed moving to several favorite folders, folders whose names differ only in case or match a system table, and searching with several keywords. Refreshing history no longer overwrites newer reading progress.

### Search and comic sources

- **Preview with several sources**: when searching several comic sources at once, the preview scans only 3 pages per source by default (previously up to the "Pages per scan" limit, 20 by default). You can change it to 5 or 10 in Settings. Opening a source continues the scan. See [Preview scan pages with several sources](doc/multi_tag_search.en.md#preview-scan-pages-with-several-sources).
- **Offline and server failures**: in a multi-tag search, after 2 queries in a row to one source time out, lose the network, or return a server error, the remaining forms are not tried.
- **Search and filtering**: in continuous scrolling mode, a paused filter no longer keeps requesting the next page. Estimate requests stop after you leave the page. After a rate limit or a login or verification requirement, no more expansion queries are sent. The tag syntax `female:"big breasts$"` and the full-width minus sign and quotes of Chinese input methods are supported. Requiring and excluding the same tag is reported directly without sending requests. Aggregated searches are recorded in the search history. Tag completion supports full-width spaces as separators. Changing search options on the results page no longer affects the search page. See [Multi-tag search](doc/multi_tag_search.en.md).
- **Comic sources and login**: scripts missing fields such as `search`, `comic`, or `minAppVersion` can be loaded. Version numbers written as `1.0` or `v2` no longer cause errors. Reloading no longer registers a source twice. Corrupt or empty source data files are renamed to `.corrupt` and loading continues. A corrupt `cookie.db` is renamed and rebuilt. Script updates are written atomically, and a script that differs from the original source is rejected. Scripts that failed to load are listed and can be edited or deleted. Requests that expire at the same time log in again only once, with a 30-second pause after a failure. A 429, 5xx, or timeout during login is no longer treated as a wrong password that discards the saved account. 401 is no longer retried.
- **Request limiting**: an expired network cache entry sends only one GET (previously a HEAD and then a GET, which requested again right after a 429). Scheduled tasks and update checks share the per-source request queue and rate-limit cooldown with searches. After a source's `init` fails, it is not run again for 30 seconds. Logging out in the interface clears that source's Cookies.

### NAS, sync, and remote libraries

- **NAS (one NAS over several protocols)**: SMB can store comics whose file names contain `" * < > ? |`, and all protocols use the same stored names. See [SMB at home, WebDAV away](doc/webdav_sync.en.md#one-nas-over-two-protocols-smb-at-home-webdav-away).
- **NAS (SMB disconnection)**: fixed uploads that never ended when the server disappeared silently (for example, when the phone left the home network), which blocked every later NAS task until the app was restarted.
- **NAS (recovery after interruption)**: after the app restarts, a write lock left by this device is cleaned up immediately. The next upload deletes temporary files left by the interruption. Uploading again after an interruption no longer accumulates backup copies of files of the same size.
- **NAS (FTP/FTPS)**: fixed sync failing completely on servers without the `MLSD` command, such as vsftpd, and FTPS uploads always timing out. A built-in FTP client replaces `ftpconnect`, which makes syncing noticeably faster (the old client waited up to 300 ms extra per command), and FTPS data connections now verify certificates too. See [FTP and FTPS server requirements](doc/webdav_sync.en.md#ftp-and-ftps-server-requirements).
- **NAS (library index)**: fixed a problem where, after the connection dropped between the two rename steps that replace the index or manifest on FTP/SMB, the next sync treated the library as empty and lost other devices' comic entries.
- **NAS (full library sync)**: when individual comics are damaged (missing directory, missing pages, file names that cannot be stored on the NAS, directory conflicts), they are skipped and listed at the end while the rest sync normally, instead of the whole library failing. Headless `nas upload` returns `nas_partial`.
- **NAS (WebDAV)**: fixed uploads failing on servers such as WsgiDAV that return a non-200 status for `OPTIONS`, and occasional "Broken pipe" connection errors.
- **NAS (pages and chapters)**: page order and recognized image formats when reading from a NAS match the local library. Manually imported comics whose chapter folder names contain characters such as `?` and `:` can also be uploaded to a NAS.
- **NAS (other)**: two devices creating the same directory at the same time no longer causes an error. Wrong user name or password, connection failure, lack of space, missing permissions, and similar problems show readable messages.
- **Data sync**: fixed three problems: after importing an old app backup, the automatic download at the next start overwrote the restored content; downloading another device's backup cleared this device's device-specific reader settings; and after two devices uploaded at the same time, two backups of the same version appeared on the server and no device could sync afterwards. See [Multi-device sync and recovery](doc/webdav_sync.en.md).
- **Remote libraries**: fixed empty content or error web pages from the server being cached as images and written into downloads. An interrupted whole-book download no longer leaves half a file or pushes out other cached books, and the error message says that the download was interrupted. A server that stops responding is now reported after 2 minutes instead of 10. Also fixed: authentication failure when catalog links are written as http behind an https reverse proxy, memory exhaustion from abnormal page counts, empty Komga books, and the message shown when Kavita returns non-JSON. See [OPDS server and remote libraries](doc/opds_and_remote_library.en.md#notes).
- **Remote libraries (OPDS series)**: when one page of a catalog fails, the series can still be opened. The part already read is shown with a note that the list is incomplete.
- **OPDS server**: titles with control characters or other characters not allowed in XML no longer make the catalog or `ComicInfo.xml` unreadable for readers.

### Scheduled tasks and Headless

- **Scheduled tasks**: fixed tasks running repeatedly when daylight saving time ends, saving in the editor overwriting the run state, stopping a task resetting incremental download progress to zero, deleting a task not stopping its run, and tasks not running for a long time after the device clock was wrong. Requests to a comic source stop after a rate limit or repeated failures. On Android and iOS, no new tasks start while the app is in the background. Cron combinations of a `*/n` day of month with a day of week now match Vixie cron. When daylight saving time begins, Cron tasks that fall in the skipped period run right after the change. A corrupt task database is kept under another name and rebuilt. `logs.txt` is rotated above 10 MB. See [Scheduled tasks](doc/scheduled_tasks.en.md#run-rules).
- **Headless / HTTP API / MCP**: an MCP server with `--read-only` can no longer run write commands. Numbers, booleans, and other arguments passed by an AI are converted by type or rejected. Fixed encoding, BOM, and local proxy problems on Chinese Windows. A malformed `--filter` or misspelled argument is reported before the comic source is requested. Retrying right after canceling no longer returns "canceled". A read-only token can cancel only requests that it alone submitted. Corrupt state files are kept under another name and no longer prevent startup. See [Connecting AI to Headless](doc/headless_ai.en.md).
- **Download queue and argument parsing**: `downloads list` and `downloads status` support `--offset` and `--limit`, so a long queue no longer exceeds the service's response limit. `--help` and `--headless` after `--` are treated as ordinary text. The version reported by the MCP server matches the app.

### Interface

For usage, see [Local library, download location, and NAS pages](doc/library_ui.en.md).

- **NAS pages**: the comic library uses the app's standard title bar, comic cards, and dialogs. Cards support a long-press menu, and the details page has the same layout as the comic details page.
- **Storage management**: the list shows covers. Checkboxes appear only in multi-select mode, and single-item actions moved into the menu on the right.
- **Local page**: grouping by source can be turned off, and the group of manual imports is shown as "Local import".
- **Other**: the scheduled tasks icon was removed from the navigation bar (the home card remains). Multi-tag search options are collapsed into one "Search options" row. The task editor limits the form width and has more spacing. The scheduled tasks card no longer repeats "Never run". Traditional Chinese uses "新增" consistently.

## 2.8.5+32 — 2026-12-22

This version fixes problems found in the 2.8.4 code review and macOS testing. It takes effect on all platforms and Headless.

- **Picacg rankings**: the daily, weekly, and monthly rankings now show the view count within the ranking's period, instead of requesting each comic's details to check its likes. Picacg's ranking endpoint returns 0 likes for most comics, while view counts come with the ranking and are what it is based on. A whole ranking now needs a single request, so it rarely triggers the rate limit and no longer goes blank as a whole because of one timeout. Numbers from ten thousand up are abbreviated, and no number is shown if the view count is missing. Headless `ranking get --with-description` returns the full view count too. Picacg's search, category, latest, and random lists, its details page, and other comic sources are unchanged. See [Headless mode](doc/headless_doc.en.md#picacg-rankings-show-view-counts).
- **False NAS write lock reports**: when uploading over FTP, FTPS, or SMB, the device's own heartbeat refresh makes the lock information file disappear briefly. Previously, a check at exactly that moment wrongly reported that another device had taken over the write lock, or that the lock could not be read, and aborted the upload. Now it waits for the heartbeat to be written and reads again, and aborts only if the lock ID has changed or the lock information stays missing. If the connection drops during a heartbeat update, the lock information is restored automatically as long as it can be proved that this device moved it. Viewing the lock state no longer shows a normal lock as needing manual removal.
- **Retrying after a failed NAS upload**: when a dropped connection prevented the write lock from being released, uploading again in the same run cleans up this device's own lock directly, without waiting 10 minutes. Other devices' locks are not affected. See [Multi-device sync and recovery](doc/webdav_sync.en.md#write-conflicts-and-dropped-connections).
- **FTP disconnection**: after the server disconnects during an upload, the app no longer waits for a timeout on each command over the dead connection (previously it took about 4 minutes to report the error). Cleaning up temporary files and releasing the write lock reconnects once, and ends immediately if that fails. If the server keeps the connection but stops responding, an error is reported after 2 minutes without progress; previously it waited forever. Network errors are no longer treated as "remote file does not exist".
- **History covers**: local comics without a separate cover (which use the first page of the first chapter) are no longer blank in the history, including existing records. For comics that were downloaded from a comic source and later deleted, the cover is fetched from the source again.
- **Interface language**: the options at the top of the "Ranking" page use the translations that come with the comic source, for example the Chinese words for day, week, and month. When the system language is reported only as "Chinese", or the region is Singapore, Hong Kong, or Macau, the interface no longer falls back to English and shows Simplified or Traditional Chinese according to the system's script setting. Weekdays and check ranges in the task editor are shown in Chinese.
- **List pages**: leaving a comic list while it is loading no longer logs a null error.
- **Headless**: when the schedule JSON of a `scheduler` command is invalid, the error message explains why, for example that the interval is shorter than 5 minutes.

## 2.8.4+31 — 2026-12-20

- **Local library**: restoring local downloads skips the entire directory of a registered comic, so a comic without a separate cover is not split into several books. When you delete duplicate entries created by old versions, parent directories, subdirectories, and files under the same path that other entries still need are kept. See [Restoring local downloads](doc/import_comic.en.md#restore-local-downloads).
- **NAS**: the write lock is checked again after app data is packaged and before the remote manifest, index, and backup are replaced. If the lock is lost after the file manifest is uploaded but before the library index is committed, the comic is no longer shown as synced. See [Multi-device sync and recovery](doc/webdav_sync.en.md).
- **Comic sources**: fixed an error when QuickJS was released, caused by the registration expression returning script function references to Dart after repeated reloads.

## 2.8.3+30 — 2026-12-20

- **Picacg ranking cards**: for the daily, weekly, and monthly rankings on the Explore and category pages, the like counts of comics on screen are checked one by one against their details, keeping the server's ranking. Checked numbers are cached in memory for 5 minutes. A real 0 is shown normally, and the count is hidden temporarily when it cannot be checked. Search, ordinary categories, and the latest and random lists keep their original data.

## 2.8.2+29 — 2026-12-15

This version fixes the remaining problems from the code review (except the scheduled task module) and problems found when testing 2.8.1 on macOS. It takes effect on all platforms and Headless.

- **OPDS server**: behind a reverse proxy, failed logins are counted per client address forwarded by the proxy (the last entry of `X-Forwarded-For`, `X-Real-IP`, or `Forwarded`), so one reader's repeated mistakes no longer affect everyone behind the same proxy. Forwarded addresses can be forged, so each directly connecting address also has a shared limit (suspended for 5 minutes after 50 errors within 10 minutes). Downloaded CBZ files state the CRC and size in each file's local header and no longer use data descriptors, so readers that read strictly in sequence, such as those based on Java `ZipInputStream`, can open them too. See [OPDS server and remote libraries](doc/opds_and_remote_library.en.md).
- **Remote libraries**: when the "next page" link of an OPDS catalog points back to a page already read, the list ends instead of repeating forever or listing chapters twice. Books offered only as PDF/EPUB/CBR no longer fail after downloading; you are told when you open them, a download of unclear type is stopped by `Content-Type` before the body is read, and Headless returns the non-retryable `unsupported_format`. When a book without a cover is downloaded, its first page becomes the cover (previously it could not be downloaded because the cover download failed). A connection name cannot match the Explore page title of an installed comic source. Canceling in the reader or a download also cancels image requests to remote libraries.
- **Komga / Kavita testing**: remote libraries were tested against local Komga 1.30.3 and Kavita 0.9.1.4 servers (connection, categories, Chinese search, details, reading, and downloading, all passing in both the GUI and Headless). Improvements that came out of it: CBZ files exported by the OPDS server previously had no author (for comics downloaded from a comic source, the author is usually only in an `Author:` tag); the author tag is now written to `<Writer>` in `ComicInfo.xml` and to the author of the OPDS entry, so Komga/Kavita can recognize it. When a Kavita volume has a single file, the chapter name is shown as "volume · title" instead of just "Volume 1". Common errors when testing a remote library connection (rejected credentials, non-JSON responses, and so on) are shown in Chinese.
- **Quitting**: since 2.8.1, system close actions save progress first, but pressing Cmd+Q on macOS or choosing Quit from the menu or Dock while in the reader only closed the reader without quitting the app. It now quits directly, and reading progress is still saved. The close button in the reader (the red button, Alt+F4, and so on) still returns to the previous page first, as before.
- **Proxy**: when only a SOCKS proxy is enabled in macOS system settings, it is no longer used as an HTTP proxy (which made every request fail). Main network requests go through SOCKS5, and components that support only HTTP proxies (`dart:io` requests of some comic source scripts, archive downloads, and the desktop WebView) connect directly in this case. On Windows, the system proxy is chosen in the order HTTPS, HTTP, SOCKS, and proxy addresses may be host names or IPv6.
- **Headless smoke test**: by the 2.8.1 design, taking over an expired NAS write lock waits one heartbeat period (75 seconds), so the timeout of that step in the test script was extended.

## 2.8.1+28 — 2026-12-14

This version fixes problems found in the full code review of 2.7.6 (except scheduled tasks) and in the OPDS/remote library code added in 2.8.0. It takes effect on all platforms and Headless.

- **NAS / WebDAV**: ownership of the write lock is confirmed before writing the checkpoint manifest. If creation fails without a lock, the original error (permissions, space, network) is reported instead of a false "locked". If writing the lock information file fails, the lock is withdrawn. Missing lock information counts as a lost lock. When device clocks disagree, expiry is judged by when this device first saw the heartbeat, and one more heartbeat period is waited before taking over. If releasing the lock fails, the heartbeat is rewritten so that the lock expires on time. If the lock is taken over only after the library index was committed, an accurate message is shown. WebDAV has connection, read, and upload timeouts; paths are URL-encoded by segment (file names containing spaces, `#`, `%`, Chinese, and so on sync normally); directory requests end with `/`; a missing target directory is created when moving; and temporary files are cleaned up when automatic sync is off. See [Multi-device sync and recovery](doc/webdav_sync.en.md).
- **Comic sources and network**: the old version is kept when updating a comic source script fails or is canceled, and updating all continues past failures. A source that failed to initialize is retried the next time it is used, with no restart needed. WebView login no longer verifies repeatedly. Same-origin redirects keep Cookies set by the script, and body-related headers are removed when a POST becomes a GET. Downloads and image requests have an idle timeout. The JS thread pool is refilled automatically after a thread exits, with a 2-minute limit per task. Logs no longer record full JS messages. Cloudflare verification Cookies for domains such as `.co.uk` and `.com.tw` are no longer lost. Throttle waits can be canceled, and `Retry-After` is capped at 10 minutes. The cache entry is cleared when an image fails to decode.
- **Local library, import, and reader**: restoring local downloads finds comics one directory level deeper, and imported records use relative paths, so they still open after the storage path changes. A comic with only chapter directories uses the first image of the first chapter as its cover. Entry names are checked before a 7z archive is extracted. Chapters with the same name are no longer lost. Batch exports of comics with the same name no longer overwrite each other. File names handle control characters, Windows reserved names, and trailing periods. Pausing a download no longer causes a null error. When the cache has been cleared, saving or sharing an image in the reader downloads it again instead of crashing. See [Importing comics](doc/import_comic.en.md).
- **Search and filtering**: English tags are compared as whole words (`cat` no longer matches `catgirl`). Fuzzy matching no longer expands backwards to shorter tags. "Auto" and "Input order" filtering on category pages no longer verify non-tag categories such as "最新" (latest) and "排行榜" (rankings) as tags. Filtering on search results pages keeps the original search options. A failed page request shows a retryable error. The page count is no longer locked at "N / N" while a filter is paused. Searches in favorites and the local library handle `%`, `_`, and double quotes correctly. Simplified/Traditional conversion adds 髮, 乾, 裡, 著, and other characters. See [Multi-tag search](doc/multi_tag_search.en.md).
- **Headless / HTTP API / MCP**: the gateway parses commands exactly as the worker does, so a read-only token cannot use `--update-comic-by-id-type` to submit a write command. If the gateway loses the worker after a command was accepted, it returns 202 and the request ID instead of a retryable 503 (which could cause double execution). `stopping` and `busy` return 503 with `Retry-After`. Deleting a token file takes effect immediately. `headless_client.py` ends with exit code 2 on permanent errors such as 401/403/400. The worker creates the socket directory with mode `0700` and the socket with `0600`, and refuses directories writable by other users. Individual damaged records in the request log no longer prevent the worker from starting. See [Connecting AI to Headless](doc/headless_ai.en.md).
- **Platforms**: system close actions such as the macOS red button and Cmd+Q, and Alt+F4 and closing from the taskbar on Windows/Linux, save reading and download progress first. Custom storage paths on macOS/iOS store a bookmark and stay accessible after a restart. Choosing a folder on iOS starts security-scoped access, and no longer hangs when no window is found. The macOS Release allows Headless to listen on TCP, and listening errors other than the port are reported accurately. The macOS system proxy prefers the HTTPS proxy. Sharing text on a cold start works again. Choosing a folder named `cache` or similar on Android no longer deletes the app's own directory of that name.
- **OPDS and remote libraries (new in 2.8.0)**: Kavita cover and page addresses no longer contain the API Key (it is attached only when requesting images), and connection errors keep only the host name. Remote library credentials are not sent to other hosts on a redirect and are never downgraded to `http://`. Chapters of OPDS series can be downloaded (overlong chapter folder names use a hash). OPDS searches with `{startPage}` no longer skip pages. OPDS archives are written to disk while downloading, and extraction does not block the interface. Starting and stopping the OPDS server no longer overlap, it recovers automatically when a mobile app returns to the foreground, internal errors no longer return file paths, one comic's missing folder does not affect the whole catalog, and the service can be turned off even when the port field is invalid. See [OPDS server and remote libraries](doc/opds_and_remote_library.en.md).
- **CI**: the release workflow can run only from main, and checks that `lib/foundation/app.dart`, `windows/runner/Runner.rc`, and the build number match `pubspec.yaml`.

## 2.8.0+27 — 2026-12-14

- Added an OPDS server that publishes the local and NAS libraries as an OPDS 1.2 catalog (with OPDS-PSE page streaming, OpenSearch, and HTTP Basic authentication), so that readers such as KOReader, Panels, Chunky, and Librera can browse, stream, or download chapters directly. Downloads are packaged on the fly as CBZ with `ComicInfo.xml`, and existing comics (including those downloaded by old versions or imported) need no conversion. The service is read-only and off by default, and suspends an address for 5 minutes after 10 wrong passwords in a row. In the GUI, turn it on under "Settings → Network → OPDS Server" (Android, iOS, macOS, Windows, Linux; a password is required). Headless uses `service serve --opds-listen` (a credentials file is required when listening on a non-loopback address), and Docker uses the new `compose.opds.yaml` (published only on the host's 127.0.0.1 by default).
- Added remote libraries: Komga, Kavita, or any OPDS catalog can be added as a comic source ("Settings → Network → Remote Libraries" or the comic source page), with an Explore page, categories by library, search, aggregated search, multi-tag search and tag filtering, reading, favorites, history, and downloading to the local library. Deleting a connection keeps downloaded comics, and adding the same server again reuses the original comic source. Connection and OPDS server settings are stored on this device only and are not synced over WebDAV. Headless adds the `libraries list/test/add/refresh/remove` commands.
- The macOS Release adds the local network server entitlement, and iOS/macOS add a local network usage description.
- Documentation: added [OPDS server and remote libraries](doc/opds_and_remote_library.en.md).

## 2.7.6+26 — 2026-12-14

- CI: pushes and pull requests no longer trigger any workflow automatically, to save GitHub Actions minutes. Run `Analyze` and `Headless Docker` manually from the Actions page when needed; the manual release workflow still runs `Analyze` first. App features are the same as in 2.7.5.

## 2.7.5+25 — 2026-12-14

- Fixed a problem where, after its NAS write lock was taken over, the original writer kept uploading and finally overwrote the manifest, library index, and app data backup. The original writer now checks the heartbeat result before each file and confirms with the NAS once more before committing that the lock is still its own. If it finds the lock taken over, it stops immediately and does not delete the new device's lock. See [Multi-device sync and recovery](doc/webdav_sync.en.md#write-conflicts-and-dropped-connections).
- Fixed replacing an existing file over WebDAV always failing (`Precondition Failed`). On strict WebDAV servers such as Apache, when a file of the same name with different content already existed remotely (for example, after an interrupted upload, a lost manifest, or file corruption), NAS sync failed at the first such file. It now uses the directory listing to determine whether a file exists, on all platforms.
- When NAS sync fails because of a write lock, the graphical interface shows a Chinese message with the holding device and local time, and says whether to wait and retry or to unlock manually. The lock information in the unlock dialog also uses local time.
- Headless: `nas upload` returns `nas_locked` (retryable, `retryAfterMs` 60000) when another device holds the write lock, and `nas_unlock_required` when the lock comes from 2.7.2 or earlier and will not expire automatically. The same applies to the HTTP gateway and MCP; see [Headless CLI](doc/headless_doc.en.md#nas-and-webdav-sync).
- The mock WebDAV server in the Headless smoke test now behaves like Apache (412 when not overwriting, 404 for a file path with a trailing slash), and covers remote file replacement and both write lock errors.

## 2.7.4+24 — 2026-12-14

- NAS write locks expire automatically: while writing, the holding device refreshes a heartbeat every minute, and if it has not been updated for more than 10 minutes, the next device that writes takes over automatically, with no manual unlock. When the original holder finds that its lock was taken over, it stops and asks you to upload again. Locks left by 2.7.2 and earlier must still be removed manually. Headless `nas lock` adds `heartbeatAt`, `stale`, and `autoExpires`. See [Multi-device sync and recovery](doc/webdav_sync.en.md#write-conflicts-and-dropped-connections).

## 2.7.3+23 — 2026-12-14

- NAS write locks record the holding device, platform, and start time, and the error message shows the holding device when the lock cannot be acquired. A lock left when a device was killed during an upload can be removed by tapping the lock icon under "Settings → NAS Storage" and confirming. Headless adds `nas lock` (read-only) and `nas unlock --yes`, and the same commands work over the HTTP gateway and MCP. When an upload fails, the original error is reported first and no longer hidden by an error from releasing the lock. See [Multi-device sync and recovery](doc/webdav_sync.en.md#write-conflicts-and-dropped-connections).
- When a comic source request times out and the original request never ends, the source recovers automatically after being busy for at most 3 minutes, so a long-running Headless worker does not permanently lose that source.
- When closing the window of the desktop version, saving reading and download progress waits at most 5 seconds, so a stuck disk or network mount no longer prevents the window from closing.
- The fix acceptance checklist was renamed to `doc/review_2.7.2.md`, matching the version it covers.

## 2.7.2+22 — 2026-12-12

- NAS uses independent identifiers to match locally imported books, merges chapters of the same book, uses a cross-device write lock, and rejects downloads with missing pages or failed verification. Markers are reset after the target changes, and the details page keeps the option to download again. Full-library and single-book syncs share one transfer flow, which queries file sizes per directory and commits the manifest once.
- WebDAV separates saving, automatic, and manual operations. The revisions inside and outside a backup agree, repeated downloads report no change, and version conflicts keep copies. A failed restore can be rolled back, and progress is committed before leaving the reader and before exporting. See [Upgrading and recovery](doc/webdav_sync.en.md).
- Ranking tasks record favoriting and downloading separately, and count an item as processed only after it is durably queued. Downloads save progress per task and check existing pages on restart. Settings writes keep the previous copy, and the cache gains file lookup and expiry indexes.
- When Headless merges executions, every idempotency key is kept. After a timeout, unfinished requests to the same source are isolated, and canceled queued requests are never sent. Filter scans strictly follow the limit, and page mode supports continuing with `nextOffset`.
- Release builds reuse the checks of the same commit, lock dependencies, and catch uninitialized errors in test logs. The signing certificates of all four Android APKs are checked one by one before publishing.
- Before upgrading, back up comic files and app data separately, and pause writes and scheduled uploads from old clients. Account storage and the scope of the NAS app data backup are unchanged.

## 2.7.1+21 — 2026-12-10

- Headless: finished query results are no longer reused by default, so submitting the same query again always fetches the latest data. Identical queries that are still queued or running continue to share one request. For short-term reuse, set `VENERA_RESULT_CACHE_SECONDS` on the worker (0–600 seconds, default 0); see [Connecting AI to Headless](doc/headless_ai.en.md#concurrency-merging-and-result-retention).
- Headless: fixed the `exitCode` of finished query requests becoming empty after the worker's second restart.
- Docker: the worker image now includes `ai_filter.py` and `mcp_tools.py`, which the gateway depends on, fixing the service self-test in the container failing to start the gateway. The Headless Docker workflow now includes the AI gateway tests.
- Fixed the "Partial match" count when filtering on tag, category, and search results pages. When starting from "Auto" or "Input order", the match count included the current category but the total counted only the added tags, so filtering "全彩" by "连裤丝袜 处女" showed comics missing only "处女" as "Partial match 2/2". The total now always includes the current tag or category, giving 2/3, and both starting points give the same number for the same comic. Comics that match only the current tag or category are no longer listed. This applies to the graphical interface on all platforms.
- Headless: `--filter` results of `search`, `categories get`, and `tags search` add `filter.tagCount` (the total for partial matches), and `matchedTags` in `filter.partial` is computed the same way as in the graphical interface and no longer varies with `--start`. The current search term is split into tags the same way as in the graphical interface. The CLI, HTTP API, MCP, and Docker behave the same.
- "Auto" start for multi-tag search and tag filtering: the estimate now adds up the results of every form of a tag (Simplified/Traditional, synonyms) instead of looking only at the first. For example, Simplified "连裤丝袜" has only 1 page while Traditional "連褲絲襪" has 248; previously it was misjudged as the rarest and scanning started from it. The graphical interface on all platforms and Headless behave the same, and Headless also follows the "Queries per tag" setting.
- Preview rows of a multi-tag search with several sources show the comics already found while scanning, instead of waiting until the row is full.
- Tags with different namespaces that look the same on a comic card (for example "全彩" or "WEBTOON" appearing twice) are shown only once.
- Comment times in ISO format (such as `2026-06-13T09:02:31.170Z`) are shown in local time, such as `2026-06-13 17:02`, on the details page, the comments page, and in chapter comments in the reader.
- When there are no image favorites, an explanation is shown instead of a blank page.
- Fixed an error (`markAsRead`) when opening a comic in the reader without a "Follow Updates" favorites folder set.
- Scheduled tasks: app data exports, WebDAV uploads, and the app data backup included in NAS sync now contain scheduled tasks. A manual import replaces this device's tasks with the backup; WebDAV downloads and automatic sync restore them only when this device has no tasks. See [Scheduled tasks](doc/scheduled_tasks.en.md#backup-and-restore).
- Scheduled tasks page: type names, states, schedule descriptions (such as "every day at 08:00"), result summaries, relative times, and run history are all translated. The default name of a new task follows the selected type. If the folder given for an incremental download does not exist, you are told directly. The scheduled tasks and storage cards on the home page use the same outlined style as the other cards.
- Added about 150 missing Simplified and Traditional Chinese translations (scheduled tasks, error messages, and various buttons).
- Headless: in scan results with `--filter`, the list of partial matches is also limited by `--limit`, and the total is returned separately in `partialTotal`. `variants` of `multi-search` merges text and tag forms of the same name instead of listing them twice.
- Headless: when a schedule in `scheduler create/update` is invalid, the reason is explained with an example. If the favorites folder given for an incremental download does not exist, the command is rejected and lists the existing folders. Task results of `scheduler run` and `rundue` add `lastMessage` (for example, why a task was skipped).
- Headless: requests with an `Idempotency-Key` are no longer merged into an identical query in progress, so retrying with the same key always finds the original request. The documentation now states that under the macOS sandbox the worker socket must be placed in the app container directory.

## 2.7.0+20 — 2026-12-10

- Headless: the comic lists of `search`, `multi-search`, `ranking get`, `categories get`, and `tags search`, and the details returned by `comic get`, no longer include `description` by default, which reduces output size and the tokens an AI reads. Add `--with-description` when you need it. Neither searches nor details return comments (details contain only the number of comments). The CLI, HTTP API, and Docker behave the same.
- Added MCP access: `mcp_server.py` (stdio, for Claude Desktop, Claude Code, Cursor, and others) and `POST /mcp` on the gateway (Streamable HTTP), with tools for search, multi-tag search, rankings, categories, tags, details, the library, downloads, and request queries. See the new document [Connecting AI to Headless](doc/headless_ai.en.md).
- HTTP gateway: `POST /v1/commands` and `GET /v1/requests/<id>` support `?wait=seconds` to wait for the result. The `Idempotency-Key` header is supported, so resubmitting after a network interruption does not run twice (`headless_client.py --request-file` uses it automatically). 429 and 503 include `Retry-After`, and too many connections return 503 `overloaded` instead of being dropped.
- Failed results add `retryable` and `retryAfterMs`, separating errors that can be retried after waiting (rate limits, timeouts, network, busy) from those that need a correction or user action (not found, invalid arguments, login, Cloudflare). HTTP 429 from a comic source returns `rate_limited`.
- Comic source request throttling: all comic source reads (searches, rankings, categories, details, scans) are queued per source with an interval between them. After a 429, the source cools down for 5 seconds, doubling with consecutive rate limits up to 2 minutes, and `Retry-After` is followed. Errors that cannot succeed, such as 404, are no longer retried. This also applies to multi-tag search and tag filtering in the graphical interface on all platforms. `/v1/status` adds the throttling state of each source.
- Queue: identical read-only queries submitted through the API share one request while queued, running, or completed within the last 60 seconds. Multi-tag searches and filter scans take at most 2 query slots, so long scans cannot fill them all. Query slots can be adjusted with `VENERA_QUERY_SLOTS` and `VENERA_HEAVY_QUERY_SLOTS`. API results are kept for 15 minutes (up to 1000), and query results are kept in memory only and not written to the log. Job records keep only the most recent 200 finished jobs. Request log writes are merged to reduce disk writes.
- `multi-search` adds a time budget, `--scan-budget` (240 seconds by default): when it is used up, the results found so far are returned (`complete:false`) instead of an overall timeout. It returns a `searchId`; `--search-id` pages through results directly (without contacting the comic sources again), and `--resume` continues or reads more pages. The default execution limit is now 6 minutes.
- `--filter` of `search`, `categories get`, and `tags search` adds a scan mode: `--scan-pages`, `--limit`, `--start auto|input|current`, and `--scan-budget` read several pages in a row and filter them locally, like "Filter by tags" in the graphical interface, and return `filter.nextPage`/`nextCursor` for continuing.
- `help <command>` returns the arguments, option types, and descriptions of a single command. When an unsupported option is passed, the error message lists the available options.
- Windows supports the resident worker: `service serve --socket tcp://127.0.0.1:PORT` authenticates the gateway connection with an IPC key file (`--ipc-token-file`). Linux/macOS can use it too. `headless_client.py` works on Windows.
- Optional output rules (all off by default; output is unchanged by default): in addition to the existing tag list filtering, added replacing matches in all fields with `[hidden]`, excluding whole comics, blocking queries that contain listed words, a comic field allowlist, and read-only tokens. A `--config-file` profile file can set different rules for different tokens, and changes take effect automatically.
- The `headless/` directory of the Linux, macOS, and Windows release packages adds `ai_filter.py`, `mcp_tools.py`, `mcp_server.py`, `ai-profiles.example.json`, and `headless_ai.md`.

## 2.6.0+19 — 2026-12-09

- Multi-tag search and filtering on tag and category pages add "Start from": auto (estimates the number of results of each tag, searches online from the rarest, and filters the rest locally), input order, and current page (keeps the current list and sorting). For example, filtering the "全彩" category by "连裤丝袜 处女" now searches from "处女" instead of going through all of "全彩".
- Scanning no longer treats 20 pages in a row without a match as no results. It now scans at most the set number of pages (20, 50, or 100) and pauses with a yellow notice and "Continue scanning", which continues from where it paused.
- Added "Partial match": after scanning stops, comics that match only some of the tags are listed by number of matches, and their cards are marked in yellow, such as "Partial match 1/2". It can be turned off.
- Comics already found are shown while loading, without waiting for a full page, and a scan can be stopped at any time.
- Request protection for bulk scans: requests to one comic source are sent one at a time with an interval between them (0.3 seconds by default, adjustable), a 30-second timeout, and 2 retries with exponential backoff (Cloudflare verification and login errors are not retried). If it still fails, scanning pauses and suggests continuing later. Fetched source pages are cached, so changing or removing filter tags filters them again directly instead of requesting from page 1.
- The primary tag is also verified locally. When a comic has tags, its description is no longer compared, so a comic is not listed just because its description mentions "全彩".
- Added the built-in synonym group AI作画 = AI生成 = AI绘图 = AI绘画 = AI插画 = AI generated = AI art. Excluded tags are also compared against titles, so `-AI作画` also excludes comics whose title says "AI生成".
- Cards in filter results on category and tag pages show matching tags first. Duplicate tags are shown only once and are no longer highlighted twice.
- The content area of the filter dialog has a fixed height, so the "Confirm" button no longer moves when tags are added. With zero results, the progress message no longer appears both at the top and in the middle. Opening a single source from a multi-tag search uses the same search bar and back button as the single-source results page.
- Added "Settings → Explore → Multi-tag search and tag filter", which gathers the starting point, partial matches, pages per scan, and request interval.
- Headless: `multi-search` adds `--start auto|input`, `--partial`, and `--request-interval MS`, and returns the actual starting tag of each source. `--filter` results also contain partially matching comics.

## 2.5.0+18 — 2026-12-09

- Tag and category pages add "Filter by tags": after opening one by tapping a tag or category while reading, tap the funnel icon in the upper right to add tags to the current results (supporting Simplified/Traditional forms, synonyms, EhTag translations, fuzzy matching, and exclusion with `-`), for example opening "全彩" and then filtering by "连裤丝袜". The filter bar shows the tags as chips that can be removed individually, and the original search options and sorting are kept.
- Conflicts between tags and categories are handled automatically: a tag that is the same as the current tag or category, excludes it, or duplicates or contradicts an added tag is not added, and the reason is explained. If a comic source's list has no tags, scanning stops immediately with a message, and one tap switches to multi-tag fuzzy search.
- When a multi-tag fuzzy search covers several comic sources, results are shown as in aggregated search: a preview row per source that opens the source's full paginated results. With a single source, paginated results are shown directly.
- New filter pagination: each page has a fixed 20 comics and is fetched as you read. The page number shows "?" until the source ends, after which the exact total is shown and the next-page button is disabled. Jumping to a page not yet fetched fetches pages in order and stops at the last page if it goes too far. Pages already seen are not requested again. After an error, you can retry from where it stopped.
- Fixed the total page count from the source being ignored when a comic list reached an empty page, which left you on a blank page after jumping out of range.
- Headless: `search`, `tags search`, and `categories get` add `--filter '["tag"]'`, which applies the same local filtering and conflict checks to the current page of results and returns statistics and rejected terms in `data.filter`.
- Custom synonyms are now managed as a list under "Settings → Explore → Multi-tag search synonyms", where each group can be added, changed, and deleted individually and the built-in synonyms can be viewed. The "Synonyms" dialog in the search shows only the expansion of the current input and links to the settings.
- Fixed long titles of pop-up pages overflowing on narrow screens.

## 2.4.1+17 — 2026-12-09

- Fixed test Releases including Android APKs twice: publishing also downloaded the unsigned intermediate `app-*.apk` files. They are now removed before publishing, leaving only the signed APKs with version numbers, as in earlier Releases.

## 2.4.0+16 — 2026-12-09

- Multi-tag fuzzy search is merged into the original search page. After you tick "Multi-tag Fuzzy Search" (mutually exclusive with aggregated search), it uses the same search bar, selectable comic sources, options in the same style, and shared search history, with no separate input page.
- The results page now matches the single-source results page: a search bar at the top, a settings button, and a paginated or continuously scrolling list of cards. Matching tags on cards are highlighted and come first, sources are labeled, and the progress of each source is shown.
- The synonym dialog was redesigned: the expansion of the current input at the top, and below it the global custom synonym table that applies to all searches, with an explanation of its purpose.
- The default search target adds "Multi-tag Fuzzy Search". When a single-source search with several words finds nothing, switching to multi-tag fuzzy search is suggested.
- Fixed blank items in the search history, multi-tag searches not being written to the search history, and an interface error that could occur when progress was updated while results were loading.
- Added interface tests for the search page, results page, and synonym dialog at phone, tablet, and desktop widths.

## 2.3.3+15 — 2026-12-09

- Fixed restoring a `.venera` backup (WebDAV download or manual data import) failing with `Truncated archive entry` on all platforms since 2.1.3. Backups are written by zip_flutter with Zip64 data descriptors, and archive 4.0.7 read the file sizes incorrectly, so intact files were judged as truncated. Sizes are now verified against the central directory, with a regression test.
- When the mock WebDAV server in the Headless smoke test injects an upload failure, it now also intercepts the `.uploading` temporary file uploaded first, matching the flow of uploading a temporary file and then renaming it used since 2.1.3. All Headless Docker checks pass again.

## 2.3.2+14 — 2026-12-09

- Fixed the Windows test build failing: Git Bash in GitHub's `windows-2025` image no longer includes `unzip`. The build now checks for it first and installs it through Chocolatey, so the Flutter SDK can be extracted.

## 2.3.1+13 — 2026-12-09

- Fixed Headless mode hanging after startup on Linux / Docker, with no response to any command. Since 2.1.3 Headless no longer shows a window, so the Flutter engine never started. The view is now explicitly realized without showing a window to start the engine, and Docker `--self-test` works again.

## 2.3.0+12 — 2026-12-09

- Headless adds the `multi-search` command, so both the CLI and the HTTP API can run multi-tag fuzzy searches with the same expansion, concurrency control, and local verification logic as the GUI.
- Supports `--sources`, `--max-queries`, `--pages`, `--no-fuzzy`, `--synonyms`, and result pagination. Returns expanded terms, the state of each source, and merged results. When all sources fail, the error codes of single-source search are used.
- Added layout tests of the multi-tag search page at phone, tablet, and desktop widths, and Headless command tests.
- The documentation adds platform support and Headless usage.

## 2.2.1+11 — 2026-12-09

- Added usage instructions for [multi-tag fuzzy search](doc/multi_tag_search.en.md), covering input rules, local expansion, custom synonyms, online search, local verification, and settings, with a link in the README.

## 2.2.0+10 — 2026-12-09

- The search page adds a "Multi-tag Fuzzy Search" entry, where you can enter several tags at once (such as "全彩 连裤袜"), search the selected comic sources online, and merge and deduplicate the results.
- Keywords are expanded locally before searching: Simplified/Traditional conversion, built-in and custom synonyms, and EhTag Chinese-English translations, with optional fuzzy matching of tags that contain the keyword. Sources that support tag syntax automatically use their own tag format.
- For sources that cannot intersect several keywords, the first tag is searched and the others are verified locally against the tags and titles of the results. Exclusion with `-tag` is supported.
- Requests are scheduled under a global concurrency limit and run one after another within a comic source, to lower the risk of rate limiting. Progress, errors, and empty results are shown per source.
- Fixed debugging code left in the Simplified/Traditional conversion check, so Simplified-to-Traditional matching in local favorites search works again.

## 2.1.3+9 — 2026-12-04

- Improved document structure and command examples for readability.
- Fixed problems with Headless startup, the gateway, and download recovery, and improved stability across platforms.

## 2.1.2+8 — 2026-11-13

- Headless supports searching directly by a comic source's tag-tap rule, keeping pagination and filter options.
- Removed the default one-hour overall limit of ordinary download commands. Added worker-managed download sessions with background continuation, safe pausing, recovery after restarts, and a limited number of retries with backoff.
- More comics can be enqueued during downloads, repeated run requests reuse the existing request, and queryable stop reasons and redacted error categories are provided.
- Fixed incomplete chapter lists when pausing and resuming downloads, and problems with canceling requests and waiting for initialization.
- Added an HTTP client that can resume polling, included in the Linux Release package.

## 2.1.1+7 — 2026-11-10

- The HTTP gateway adds optional filtering of displayed comic tags, off by default, with lists of full tags and tag fragments.
- It can be switched with startup arguments and environment variables, keeps comics, order, and pagination, and works with both grouped and flat tags.
- The Linux Release includes the gateway script, example configuration, and deployment instructions, making AI access on bare metal easier.
- Added HTTP regression tests for the gateway, covering the switch, configuration precedence, tag matching, and authentication.

## 2.1.0+6 — 2026-11-03

- Added a Headless CLI and HTTP API for scripts and AI, with uniform JSON output and stable error codes.
- The API gateway and the Flutter worker are separate processes. The worker has exclusive use of the data directory and manages downloads and scheduled tasks in one place.
- Supports source account login, verification, logout, switching accounts, and authenticating again. Improved picacg automatic renewal and concurrent re-login, and fixed the detail endpoint returning an old 401 error.
- Opened up queries for search, rankings, categories, tag targets, details, chapters, the library, favorites, and history.
- Integrated the download queue, NAS/WebDAV sync, and scheduled tasks, with improved persistence, recovery, timeouts, cancellation, and safe completion.
- Raised the priority of interactive queries, reserved queue capacity for queries, and allowed NAS background work to be postponed.
- Provided Linux Docker/Compose deployment, ARM64 container verification, and a CI self-test entry point. Fixed macOS Headless window and focus problems.
- Hardened the data directory lock, credential input, log redaction, account file permissions, and atomic writes.
- Unified the versions of the app, packages, and Windows resources, fixing an internal version number that lagged behind.

Verification: 328 Flutter tests passed. A real picacg account completed 32 CLI checks and 13 API checks on macOS. Linux ARM64 passed 14 groups of account/query checks, 9 groups of CLI checks, 15 groups of service checks, and 8 groups of Compose checks. The real account configuration was cleaned up after testing.

The current runtime still depends on the Flutter desktop libraries, and an MCP adapter is not yet implemented. Other comic sources, target NAS protocols, and other architectures still need separate testing.
