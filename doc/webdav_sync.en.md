# Multi-device sync and recovery

[简体中文](webdav_sync.md) | **English**

The NAS library stores comic files. WebDAV data sync stores app state, including favorites, reading history, search history, settings, comic sources, and scheduled tasks. Even if both features use the same server, set up separate directories for them. You can configure just one of them and use only that feature.

**Before upgrading**, keep an app data export and a copy of the comic files from each device. App data packages do not contain the full set of comic images. Pause writes and scheduled uploads from old versions first, then upgrade the devices one at a time. Versions 2.7.1 and earlier have no write lock and may not correctly recognize backup files with revision numbers.

## Using the NAS library for the first time

1. Add a NAS connection in Settings, enter the server, account, and remote directory, and test the connection. Uploading needs permission to create, rename, and delete temporary files and directories.
2. On device A, upload one book first. On device B, open the NAS library, choose the same connection, and refresh. Read it from the NAS first, then tap "Download to local" to check it offline.
3. Compare the chapter list and spot-check the first and last pages. Once everything is correct, schedule a full library sync. A full scan uses the app's local library root directory; books imported from external paths must be uploaded individually.
4. Different devices with the same comic source can each upload different chapters of the same comic. The index merges chapters and does not delete remote records because one device lacks a chapter. If the same chapter has different content, keep copies and check where they came from first; the write lock cannot decide for you which version is correct.

### How comics with the same name or number are identified

Each device can assign local numeric IDs independently. New versions use a persistent UUID to identify locally imported books, and each device keeps its own mapping between UUIDs and local records. For old indexes, identity is inferred from the target library, path, and original record. If it cannot be confirmed that two books are the same, a download is saved separately or reports a conflict. When you hit a directory conflict, check the title and source first, then give the different books separate directories. Do not change IDs directly in the database.

On the command line, run the following queries first, then copy the current `sourceKey` and `id` from the output. When local books share a number, `id` in the list may be a UUID.

```sh
./venera_netmatic --headless --json nas list
./venera_netmatic --headless --json nas test CONNECTION_ID
./venera_netmatic --headless --json nas library CONNECTION_ID --limit 20
./venera_netmatic --headless --json nas download CONNECTION_ID SOURCE_KEY BOOK_ID
```

### How to tell whether a sync is complete

- "Last synced" is the result last recorded by the device. After you change the server, account, share name, or remote root directory, old markers become invalid. The details page always keeps the download action, so you can verify again and fill in local files.
- A download checks the content, the chapters recorded as downloaded in the index, the pages listed in the manifest, and the file digests. If only the cover exists, a listed file is missing, or verification fails, installation is aborted. For the CLI, see `data.result.verified` in a successful result.
- When an old library has no manifest, it can only be downloaded into a new local copy, and the result is `verified: false`. Upload again first from the device that has the original files. If a library already in the new format loses its manifest, restore `_venera/sync-manifest.json` and the matching index from a trusted snapshot, or upload again from a complete local copy into a new empty directory.
- An upload computes local SHA-256 digests, queries remote sizes per directory, and uses the manifest to skip unchanged files. A completed upload does not prove that the remote medium has no same-length corruption, and it cannot detect missing pages that neither the original files nor the manifest recorded. Before you remove your only local copy, download it on a second device and check it.

### Write conflicts and dropped connections

Before updating a library, every writer in the new version tries to create the `_venera/write.lock` directory exclusively, and writes `_venera/write.lock.json` next to it with the lock ID, the holding device's name, platform, start time, and latest heartbeat time. If creation fails, the upload is aborted, the original records are kept, and the error message includes the holding device. Wait for the other device to finish and try again, and check directory permissions. "Locked" is reported only when a lock really exists. If creation fails without a lock (for example, because of missing permissions, lack of space, or a network error), the original error is shown directly. If writing the lock information file fails, it is retried; if it still fails, the newly created lock is withdrawn and an error is reported, so no ownerless lock is left behind.

**Automatic expiry**: while writing, the holding device refreshes the heartbeat every minute over a separate connection, so a long upload is not mistaken for an interruption. If the heartbeat has not been updated for more than 10 minutes (for example, the device was killed by the system during an upload, crashed, lost power, or was offline for a long time), the next device that writes takes over the lock automatically and continues, with no manual action. It reads the lock information once more before taking over, and gives up if the lock was refreshed or replaced in the meantime. The original holder checks the heartbeat result before each file. Since 2.8.4, the write lock is checked again after app data has been packaged. After the manifest, index, and app data backup have been uploaded to temporary files, the client also verifies the lock with the NAS before replacing the real files. If it finds that the lock has changed hands or cannot verify ownership, it aborts the commit. Checking the lock and replacing the remote file are separate operations, so do not force an unlock while another device is still writing.

**Heartbeat gap on FTP, FTPS, and SMB**: these protocols cannot directly overwrite a file of the same name. Each heartbeat refresh first moves the old `write.lock.json` away and then puts the new one in place, so the lock information disappears briefly. Since 2.8.5, if a check finds that the lock directory still exists but the lock information is missing or unreadable, it waits for this device's heartbeat to finish and reads again, for up to about 10 seconds. If the lock ID now belongs to another device, or the lock directory is gone, the lock is treated as lost immediately. If the connection drops during a heartbeat update and the backup of the old lock information (`write.lock.json.venera-backup-*`) carries this device's lock ID, the lock information is restored automatically and the upload continues.

**Retrying after a dropped connection**: if an upload fails and the NAS cannot be reached, the lock stays on the NAS. When this device uploads again, it recognizes and removes the lock it left behind, without waiting 10 minutes. This also works after the app crashed or was killed by the system and reopened, and when connecting to the same library over a different protocol. Recognition is based on marker files under `nas_locks/` in the app data directory. While writing, the process holds a system file lock on that file, which is released automatically when the process ends. A GUI and a Headless process running at the same time do not remove each other's active write lock. Locks from other devices still follow the automatic expiry rules above. If the process is killed exactly between creating the lock directory and writing the lock information, you still have to unlock manually. After an FTP connection drops, cleanup reconnects only once and reports an error at once if that fails. An error is also reported when the server stops responding and a transfer makes no progress for 2 minutes. Temporary files that were not fully uploaded (their names contain `.venera-uploading-`) cannot be deleted while the server is offline. They are never treated as comic pages, and the next upload that holds the write lock automatically deletes such files in the metadata directory and the comic directories it touches. When uploading again after an interruption, remote files that are not recorded in the manifest and have the same size as the local file are overwritten directly, without another `.venera-backup-` copy.

When an SMB server stops responding (for example, your phone leaves the home network), an error is reported after 2 minutes without progress in a data transfer or 1 minute without a reply to a single command, and reconnecting is abandoned after 45 seconds without a response.

**What to do after losing the write lock**

- If the file manifest was written but the library index was not yet committed, the comic still needs to be synced. Keep the local originals and upload again after the other device finishes.
- If the lock was lost only after the library index was committed, the comic keeps its synced marker. The app data backup may not have been updated. Check the data version on each device first, then back up again from the version you want to keep.

Expiry is judged primarily by each device's own clock, so keep device clocks roughly accurate. If the lock's heartbeat time is clearly in the future (the devices' clocks disagree), the 10 minutes are counted from when this device first saw that heartbeat. Before taking over, a device waits one heartbeat period and confirms that the heartbeat has not changed. Locks left by 2.7.2 and earlier, and locks without an ID or time, do not expire automatically and must be removed manually.

To unlock immediately, or when a lock does not expire automatically:

1. Stop **all** writers and scheduled tasks, and make sure no upload is in progress.
2. In the app: under "Settings → Network → NAS Storage", tap the lock icon "Unlock NAS library" on the connection. The app first shows the holding device and start time, and removes the lock only after you confirm. It is not removed until NAS writes in progress on this device have finished.
3. In Headless: view the lock with `nas lock <connectionId>` first, then run `nas unlock <connectionId> --yes` once you are sure. Submit the same commands with `POST /v1/commands` over the HTTP gateway or `venera_command` over MCP. A read-only token can run only `nas lock`.
4. Upload again.

You can also remove the empty lock directory and `write.lock.json` by hand, but do not delete the whole `_venera`. The server must be able to refuse to create a directory that already exists. If releasing the lock fails after an upload finishes, the result reports an error, but the uploaded content has been committed. The device rewrites the lock information with the latest heartbeat and stops renewing it, so the lock expires automatically within 10 minutes. You can also remove it manually, or upload again from this device.

NAS sync still writes `_venera/app-data.venera`. It contains comic source state, which may include plaintext accounts or sessions. A WebDAV app backup may also contain Cookies. Treat backups, and shared directories from which these files can be read, as private data.

### One NAS over two protocols (SMB at home, WebDAV away)

Under "Settings → Network → NAS Storage", add an SMB connection and a WebDAV connection, and point the remote directory of both at the same folder on the NAS. An SMB path starts at the share name and a WebDAV path starts at the service address, so they are usually written differently. After adding them, open the NAS library of each connection. If the comic lists are the same, both point to the right place. If they point to different folders, they are two unrelated libraries.

The two connections share one library index, file manifest, and write lock. Comics uploaded over one protocol are only checked, not uploaded again, when you sync over the other. Reading history and downloaded local copies also match up. Keep in mind:

- The app does not switch connections automatically. Tap the star icon next to a connection to make it the default. "Sync to NAS" uses the default connection, and the download dialog preselects it. You can choose a connection directly at the top of the NAS library page.
- Scheduled tasks and queued download-to-NAS tasks always use the connection chosen when they were created. When you are away, tasks on the SMB connection fail; the local download is kept, and you can sync it over the other connection later.
- The synced marker is recorded per connection, so it may not appear until the first sync after switching.
- SMB does not allow `" * < > ? |` or control characters in file names. All protocols store them as private-use characters, following the macOS convention, and convert them back when reading and listing directories, so both protocols see the same files. In the NAS's file manager these characters may appear as boxes. Files that old versions uploaded with the original characters over WebDAV or FTP can still be read over the original protocol but not over SMB; upload them once more over SMB.

### Individual failures during a full library sync

When a full library sync (manual, scheduled, or Headless `nas upload`) meets a comic that itself has a problem, it skips that comic, continues with the others, and ends with an error listing the titles and reasons. This covers a missing or empty local directory, missing pages or cover, pages listed in the manifest that no longer exist on this device, file names with characters that cannot be written to the NAS such as `:`, and a directory conflict with another book on the NAS. Skipped comics do not show the synced marker, and their existing records on the NAS are unchanged. A scheduled task does not retry automatically in this case; repair or delete the listed comics first. Uploading a single book still reports that book's error directly.

For manually imported comics whose chapter folder names contain `: ? * " < > |`, these characters in the folder names are changed to `_` when uploading, and the chapter titles stay the same. After downloading from the NAS, the changed folder names are used too.

### Connection dropped while replacing the index

FTP and SMB cannot overwrite an existing file in one step, so the app first renames the old `library-index.json` or `sync-manifest.json` to `*.venera-backup-<timestamp>` and then puts the new file in place. If the connection drops exactly between the two steps, reading and the next upload automatically use the latest backup and do not treat the library as empty. Do not delete these backups in the `_venera` directory by hand unless the real file already exists.

### FTP and FTPS server requirements

The app uses passive mode. On servers that support `MLSD` it lists directories that way; otherwise (for example, vsftpd) it uses `LIST`. FTPS is explicit TLS (`AUTH TLS`), and certificates are verified on both the control and data connections. For a self-signed certificate, turn on ignoring certificate errors in the network settings.

When using vsftpd for FTPS, set this in `vsftpd.conf`:

```
require_ssl_reuse=NO
```

Otherwise the server refuses the data connection with `522 ... session reuse required`, because the app cannot reuse the TLS session of the control connection. Other servers that require TLS session reuse need that option turned off too.

## Using WebDAV data sync for the first time

1. On device A, enter the WebDAV address, user name, and password under "Settings → App → Data Sync". Prepare a dedicated directory that allows listing, uploading, downloading, and renaming with MOVE.
2. Turn off "Auto Sync Data" first. Choosing "Save" only saves the connection settings. Choosing "Upload" and continuing uploads once. If a remote backup already exists, decide which side to keep first, and do not let an empty device upload before that.
3. On device B, export its own app data first, then configure the same directory, choose "Download", and continue. Downloading replaces the corresponding history and favorites databases; it cannot automatically merge two sets of favorites. Reading records are the exception; see "Reading records on two devices" below. WebDAV restores scheduled tasks only if this device has none.
4. Compare a favorite you just added and the last page read. Downloading again should report that everything is up to date. Once confirmed, turn on automatic sync on each device as you need.

With automatic sync off, saving settings, searching, logging in to a comic source, and leaving the reader do not upload a WebDAV backup automatically. Manual upload, manual download, NAS tasks, and explicit command-line operations still work. A failed transfer from the settings page leaves automatic sync off; after fixing the error, check the switch.

```sh
./venera_netmatic --headless --json webdav up
./venera_netmatic --headless --json webdav down
```

If two devices happen to upload the same version at the same time, the one that confirms later deletes the file it just uploaded and reports an error, and only the other device's backup remains on the server. On that device, download first and then upload. Downloading replaces local history and favorites (reading records that were never uploaded are kept), so if you want to keep favorites you added on this device, export the app data first.

Importing an app backup manually, even a very old one, does not lower this device's sync version, so an automatic download at the next start does not overwrite what you just restored. The next upload uploads the restored data as a new version. Device-specific reader settings are stored on each device, and downloading another device's backup does not clear them.

`data.result.synchronized` returned by a command is `true` when the data was committed or applied, and `false` when no new version was applied. Conflicts and invalid packages return an error. New package names have the form `<day>-<version>-<uuid>.venera`, and the version and revision inside the package must match. The local version advances only after the upload is confirmed, and normal rotation keeps the 10 most recent recognizable backups.

### Reading records on two devices

A download does not overwrite what you read on this device since its last upload or download and never uploaded: the app puts those records back, the newer reading time wins for the same comic, and with automatic sync on they are uploaded right away. For example, progress made on your phone while the server was out of reach survives downloading your computer's backup at home.

- Only reading records are kept. Favorites and image favorites added offline, and changes such as deleting a history entry, still give way to the downloaded backup.
- This relies on `webdav_sync_state.json` in the app data directory (local to the device, neither uploaded nor part of backups). Until this device has uploaded to or downloaded from the current server and account, there is no such record and a download takes the server's history as it is.
- When an upload reached the server but its answer was lost with the connection, the app recognizes the backup as its own next time: it does not report a newer backup on the server, and does not overwrite later progress with it.
- An interrupted upload leaves a `*.venera.uploading` file on the server; ones more than two days old are deleted by the next successful upload.

### Old packages, conflicts, and recovery

| Situation | Recommended handling |
|---|---|
| Old `<day>-<version>.venera` whose inner version matches | Download normally. |
| The file name and the inner version disagree | Keep the original package and a local export, and import it manually in an isolated configuration directory or on a spare device to inspect it. Do not force an overwrite by renaming the file. |
| The remote is newer than this device | Export content that exists only on this device first, then download the remote and check it. |
| The same version has two different revisions | Pause automatic sync on every device and copy both to separate directories. Compare favorites and progress, choose one, and move the other out of the sync directory. If a device still holds a different revision, keep its export first, then reconfigure the connection or restore manually from the chosen package. |
| The history or favorites database is damaged or cannot be opened | Sync pauses. Follow the notice on the home page; see [Damaged data and recovery](data_recovery.en.md). |
| A restore was interrupted or the disk is full | Free up space and restart the app, so that the recovery log rolls back the unfinished installation. Do not remove `.restore-pending` in the configuration directory by hand. |

Importing an app backup manually replaces the existing scheduled tasks with those in the package. Before importing, wait for running tasks to finish and leave enough space for both the old and new data. Comic sources in the backup are loaded after the restore, so import only files from sources you trust.

## WebDAV connections and paths

- The WebDAV connection timeout is 30 seconds and the read timeout 120 seconds. For uploads, the send timeout is extended according to file size (at least 2 minutes, estimated at 32 KB/s), so a network interruption does not wait forever.
- Paths are URL-encoded segment by segment, so file names containing spaces, `#`, `?`, `%`, Chinese, and other characters upload and download correctly. Directory requests end with `/`, for servers that require this form.
- Moves and renames use a correctly encoded `Destination`. If the target's parent directory does not exist (HTTP 409), it is created once and the operation is retried. Other failures are reported and do not silently leave `*.venera.uploading` temporary files behind. Temporary files are also cleaned up after automatic sync is turned off.
