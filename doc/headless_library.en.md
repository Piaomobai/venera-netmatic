# Headless local library, download queue, history and image favorites

[简体中文](headless_library.md) | **English**

These commands let scripts and AI manage what is already on the device that runs Venera: downloaded and imported comics, the download queue, reading history and image favorites. They work through the CLI, the HTTP API (`/v1/commands`) and MCP, and the same way in Docker.

The examples below leave out the leading `venera_netmatic --headless --json`. `<source>` and `<comicId>` come from `library list`, `downloads list` or search results; for locally imported comics the source is `local`.

Commands that delete need `--yes` (`confirm=true` on MCP tools). Without it they return `confirmation_required` and say what would be deleted. Deleting cannot be undone.

## Disk space

```bash
# Total library size, image cache size, and comics from largest to smallest
library size --limit 20
library size --query keyword

# Size of each chapter of one comic
library size <source> <comicId>
```

`libraryBytes`, `cacheBytes` and `bytes` are in bytes; `libraryPath` is the library folder. A large library takes a while.

## Deleting downloaded comics

```bash
# Delete a whole comic and its files
library delete <source> <comicId> --yes

# Delete some chapters; chapter IDs come from library size <source> <comicId>
library delete <source> <comicId> --chapters '["1","2"]' --yes

# Remove from the library but keep the files
library delete <source> <comicId> --keep-files --yes
```

- Deleting a whole comic also deletes its entries in local favorites and reading history; `--keep-records` keeps them.
- A comic still in the download queue returns `download_queued`; remove it with `downloads remove` first.
- A folder shared with another comic is kept, and `directoryExists` is `true`.

## Importing comics

Paths are paths on **the machine that runs Venera**, also when you call through the HTTP API or MCP. With Docker, put the file into the worker's data volume first, for example:

```bash
docker compose cp ./comic.cbz worker:/data/comic.cbz
```

```bash
# One archive (CBZ, ZIP, 7Z, CB7), or a folder of archives
library import /path/comic.cbz
library import /path/archives

# A folder that is one comic (subfolders are chapters)
library import /path/one-comic --type folder
# A folder where each subfolder is a comic
library import /path/many-comics --type folders

# An EhViewer download folder and the database it exported
library import /path/download --ehviewer-db /path/export.db
```

| Option | Meaning |
|---|---|
| `--type` | `auto` (default), `archive`, `archives`, `folder`, `folders`. A directory with only subfolders may be one comic with chapters or many comics, so `auto` does not guess and you have to say |
| `--folder <name>` | Also add to this local favorites folder |
| `--no-copy` | Register the folder where it is instead of copying it. The comic stops opening if the folder is moved or deleted. `library delete` later deletes this original folder; add `--keep-files` to only take the comic out of the library |

A comic whose name is already in the library is skipped. When nothing was imported the status is `skipped`; when some items failed the result is `partial_failure` and `failed` lists the reasons.

If the library folder holds comic files that the library does not list (copied in by hand, for example), `library restore` adds them again, recovering ids and sources as described in [Restoring local downloads](data_recovery.en.md#restoring-local-downloads); comics that cannot be read are listed in `failed`, and the others are still added.

## Exporting CBZ, PDF, EPUB

```bash
library export <source> <comicId>                         # CBZ
library export <source> <comicId> --format pdf
library export <source> <comicId> --format epub --output /path/folder
```

- Files go to `exports/` in the data directory by default, named after the comic title; further files with the same name are numbered ` (2)`, ` (3)`. `path` in the result is where the file was written.
- `--output` takes a folder or a file name and works on the command line only; the HTTP API and MCP always write to `exports/`.
- An existing file returns `already_exists`; `--replace` overwrites it.
- The HTTP API does not serve exported files. With Docker, copy them out with `docker compose cp worker:<path> .`.

## Download queue: pausing one comic, reordering

```bash
downloads pause <source> <comicId>
downloads unpause <source> <comicId>

# top, bottom, up, down, or a position from 1
downloads move <source> <comicId> top
```

- A paused comic is skipped and the others keep downloading. If it is the one being downloaded it stops, keeping the pages it has. After `unpause` it continues from there.
- Moving does not interrupt the comic being downloaded; when it finishes, the next one is taken in the new order.
- The pause survives a restart. It applies to Headless only; the download queue in the graphical app does not know about it.
- These three commands run while a download is in progress, without waiting in line.

## Clearing reading history

```bash
history clear --yes                 # everything
history clear --unfavorited --yes   # keep records of comics in favorites folders
```

`history remove` deletes a single record, see [Headless management commands](headless_manage.en.md).

## Image favorites

Image favorites are single pages of online comics saved while reading.

```bash
image-favorites list --limit 20

# Pages count from 1; for comics with chapters pass the chapter ID (see comic chapters)
image-favorites add <source> <comicId> 3 --chapter <chapterId>

# Remove one page; without --page, every favorite of the comic or chapter, which needs --yes
image-favorites remove <source> <comicId> --chapter <chapterId> --page 3
image-favorites remove <source> <comicId> --yes
```

The first favorite of a chapter also records page 1 as its cover (`cover` is `true` in the result), as the graphical app does.

## Syncing one comic to NAS

```bash
nas upload <connectionId> <source> <comicId>
```

Without the last two arguments the whole library is synced. Connection IDs come from `nas list`. Everything else behaves like a full sync, see the [Headless guide](headless_doc.en.md).

## HTTP API and MCP

```bash
curl -s -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"args":["library","export","<source>","<comicId>","--format","epub"]}' \
  'http://127.0.0.1:8080/v1/commands?wait=60'
```

MCP tools:

| Tool | Actions |
|---|---|
| `venera_library_manage` | `size`, `delete`, `import`, `restore`, `export`, `clearHistory` |
| `venera_queue_item` | `pause`, `unpause`, `move` |
| `venera_image_favorites` | `list`, `add`, `remove` |

To sync one comic to NAS use `venera_command`, for example `{"args":["nas","upload","<connectionId>","<source>","<comicId>"]}`. A read-only token can only see disk space (`library size`) and image favorites (`image-favorites list`).

A caller with a read-write token can make Venera read the files at an import path and delete library content. Give it only to scripts and AI you trust.
