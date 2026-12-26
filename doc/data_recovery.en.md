# Damaged data and recovery

[简体中文](data_recovery.md) | **English**

When a data file is damaged or cannot be opened, Venera Netmatic still starts, and the home page says which data is affected, where the original is, and how to get it back. The original is never deleted or emptied.

| File | Name on the home page |
|---|---|
| `history.db` | Reading history and image favorites |
| `local_favorite.db` | Favorites |
| `local.db` | Local library list |
| `appdata.json` | Settings |
| `downloading_tasks.json` | Download queue |

The image cache is handled differently; see [Startup and troubleshooting](startup.en.md).

## Damaged files

When a database has become an empty file, its content cannot be read, or its tables have the wrong structure, the file is renamed to `<name>.damaged-<date-time>` in the app data folder and a new, empty one is used. The notice on the home page stays, also after restarting, until you restore the data or press "Dismiss".

Depending on the data, the notice has these buttons:

| Button | What it does |
|---|---|
| Restore from WebDAV | With WebDAV configured, brings the damaged history or favorites database back from the backup. Only damaged databases are replaced; settings and comic sources stay as they are |
| Restore local downloads | Scans the comic folder and lists the comics in the local library again, see [Restoring local downloads](#restoring-local-downloads). The comic files are not affected |
| Import a backup | Opens the app settings, where "Import App Data" reads a `.venera` backup exported earlier |
| Save original file | Saves the damaged original elsewhere, so that you can try to salvage it with SQLite tools |
| Dismiss | Keeps the new data and hides the notice |

When the settings file (`appdata.json`) is damaged but a backup copy of it exists, the copy is used and no notice appears. Without a usable copy the defaults apply (enter NAS connections, WebDAV and so on again, or import a backup), and the original is kept as `appdata.json.unreadable-<time>`.

When the download queue file holds nothing readable, it is renamed and kept too and the queue starts empty; add the downloads again. Its notice has only "Save original file" and "Dismiss".

## Restoring local downloads

The app also records the id, source, title, and chapters of every comic in the library in `local_index.json` in the app data folder. Restoring lists the comics from this record: favorites, history, and image favorites still open the same comic, downloads still belong to their comic source, and comics that were imported in place outside the storage folder are listed again too.

Without this record (for example when the file is lost), comics are matched by title: a comic gets its old id back when favorites and history know only one comic by that name and the library folder holds only one. For a download, the comic source must also be installed, and the source folder and author must agree. A comic with a shared name or no match is listed as a local comic with an id that favorites and history have never used.

Comics imported after the library list was damaged and before it is restored do not take the old ids either.

## Files that cannot be opened for now

When another program has locked a file, or storage is full, the file is left as it is:

- With full storage, the history, favorites, and library that can be read are shown as usual. A file locked by another program leaves its pages empty for the time being.
- Changes made to this data during this run are not saved.
- While the local library list cannot be opened, downloading, importing, and changing the storage location are unavailable.

Close the other program or free up space, then restart the app.

## Effect on sync

While the history or favorites database is damaged or cannot be opened, WebDAV uploads, automatic sync, and the app data backup that NAS sync writes are paused, so empty data does not replace the good copy stored there. Comics on the NAS keep syncing.

Sync resumes once the data is restored. "Dismiss" also resumes it; with WebDAV or a NAS configured it asks first, because the new data on this device will then replace the remote backup.

## Unreadable comic folder location

If the file that records the location of your comic folder is empty or damaged, the app asks you to choose the folder again after launch. Choose the same folder; the files in it are kept.

## Headless, HTTP API, MCP, and Docker

- When a database is locked, storage is full, or it cannot be opened for another reason, the command ends with exit code 3 and error code `data_unavailable` without changing anything. Run it again once that is resolved.
- A damaged file is renamed and kept, and the command continues with new, empty data (for a settings file with no usable copy, with the defaults, keeping the original as `appdata.json.unreadable-<time>`). Check with `data status`:

```bash
./venera_netmatic --headless --json data status
```

The `data` field of the result:

```json
{"syncPaused":true,"problems":[{"file":"history.db","kind":"damaged","original":"history.db.damaged-20261225-120000"}]}
```

- `webdav down` brings back only the damaged history or favorites database. While sync is paused, `webdav up` returns an error.
- If you do not need the data back, `data dismiss <file>` clears the record and resumes sync:

```bash
./venera_netmatic --headless --json data dismiss history.db
```

`data status` is a read-only command, so a read-only token may use it.
