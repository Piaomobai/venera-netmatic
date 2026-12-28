# Headless management commands

[简体中文](headless_manage.md) | **English**

This page covers the Headless commands that match management features in the app: favorites and favorite folders, reading history, installing and updating comic sources from the source list, explore pages, page images (letting AI look at a page), and the follow-update overview. For sending task results to a webhook, see [Result notifications](task_notify.en.md).

The commands work the same in the one-shot CLI (`--headless`) on Linux, macOS, and Windows, in the resident worker (`service serve`), and through the HTTP gateway, MCP tools, and Docker. They use the same data as the GUI: favorites go into the same database, installing a source follows the app's comic source page, and images load the way the reader loads them (including request headers and descrambling from the source script). Downloaded chapters are read directly from local files. Android and iOS have no Headless mode; use the app's interface there.

For the command format, output structure, exit codes, and other general rules, see [Headless CLI](headless_doc.en.md). The examples below leave out the executable; on Linux the full form is, for example, `./venera_netmatic --headless --json favorites add picacg 123 --folder Following`.

## Commands

| Command | Read/write | Description |
|---|---|---|
| `favorites add <sourceKey> <comicId>` | Write | Adds to a local favorite folder; `--folder NAME` (the app's "Quick Favorite" folder when omitted), `--create-folder` creates a missing folder |
| `favorites remove <sourceKey> <comicId>` | Write | Removes from `--folder`, or from every folder without `--folder` |
| `favorites move <sourceKey> <comicId>` | Write | Moves from `--folder` to `--to` |
| `favorites find <sourceKey> <comicId>` | Read | The favorite folders that contain this comic |
| `favorites create-folder <name>` | Write | Creates a folder |
| `favorites delete-folder <name>` | Write | Deletes a folder and the favorites in it (downloaded files are kept); needs `--yes`, otherwise returns `confirmation_required` |
| `favorites rename-folder <name> <newName>` | Write | Renames a folder |
| `history remove <sourceKey> <comicId>` | Write | Removes one reading history entry |
| `sources available` | Read | Reads the source list from the settings and marks what is installed, the installed version, and available updates; `--builtin` lists the sources shipped with the app instead; supports `--query/--offset/--limit` |
| `sources install <sourceKey>` | Write | Installs a source from the list by key, or a built-in one with `--builtin`; the one-shot CLI also accepts `--url URL` for a specific script |
| `sources update <sourceKey>` | Write | Updates one installed source (to update all of them, use `updatescript all`) |
| `sources remove <sourceKey>` | Write | Deletes the source script; favorites, history, and downloads are kept |
| `explore list <sourceKey>` | Read | Explore (home) pages of a source and how they are paged |
| `explore get <sourceKey> <title>` | Read | Reads one explore page; `--page N` or `--cursor VALUE`; `--with-description` returns descriptions |
| `comic pages <sourceKey> <comicId>` | Read | Image list of a chapter; `--chapter ID`, the first chapter when omitted |
| `comic image <sourceKey> <comicId>` | Read | Reads one page image and returns it as base64; `--chapter ID --page N --max-width PX`; the one-shot CLI can write a file with `--output FILE` |
| `updates status` | Read | Follow-update overview: new chapters, never checked, due for a check, source missing; `--folder/--only-new/--query/--offset/--limit` |
| `updates mark-read [<sourceKey> <comicId>]` | Write | Clears the "has updates" mark of one comic or the whole follow-updates folder; `--folder` |

A `sourceKey` of `local` means a comic imported on this device (the same `sourceKey` as in `library list`); `comic get`, `comic chapters`, `comic pages` and `comic image` then read the local library. `help <command>` also describes the arguments, for example `help favorites add`.

`comic image` returns the format the source serves. MCP returns image content for JPEG, PNG, GIF and WebP; for other formats, such as AVIF, MCP returns a text note, and `--output FILE` on the command line saves the page.

## Favorites and folders

```bash
# List the folders
favorites list
# Add to a folder, creating it if it does not exist
favorites add picacg 5f1a2b --folder Following --create-folder
# See which folders contain this comic
favorites find picacg 5f1a2b
# Move and remove
favorites move picacg 5f1a2b --folder Following --to Finished
favorites remove picacg 5f1a2b --folder Finished
favorites remove picacg 5f1a2b            # From every folder
# Manage folders
favorites create-folder Later
favorites rename-folder Later "To read"
favorites delete-folder "To read" --yes
```

- `favorites add` first reads the comic's details once and saves the title, author, cover, and tags from them, the same as tapping Favorite on the details page. When the folder is the app's follow-updates folder, the comic's update time is saved too, so that `updatesubscribe` and the app's update check can detect new chapters later.
- If the comic is already in the folder, the result is `status: skipped` and nothing is written again. `folders` in the result lists every folder that contains the comic after the operation.
- Folder names are 1–100 characters and cannot contain a double quote `"` or be a name the database reserves (`folder_order`, `folder_sync`, or anything starting with `sqlite_`). Names ignore the case of English letters: creating `abc` when `ABC` exists returns `already_exists`.
- When a deleted or renamed folder is set as the "Quick Favorite" or follow-updates folder, that setting is cleared or renamed with it.
- These are local favorites. For favorites kept in your account on the source's website (network favorites), see [Headless account features](headless_account.en.md).

## Reading history

```bash
history list --query keyword
history remove picacg 5f1a2b
```

## Installing or updating from the source list

```bash
# Sources that can be installed, with their update state
sources available
sources available --query picacg
# Install, update, and remove by key
sources install picacg
sources update picacg
sources remove picacg
# Built-in sources, no list address needed
sources available --builtin
sources install copy_manga --builtin
# One-shot CLI only: install the script at an address
sources install --url https://example.com/my_source.js
```

- The list address comes from the source list setting in the app (`comicSourceListUrl`), the same list as on the app's comic source page. The result of `sources available` includes `installed`, `installedVersion`, and `updateAvailable`, and refreshes the update notice in the app.
- Installing works the same as adding a source in the app: the source is added to the explore, category, favorites, and search pages. If it is already installed, the result is `status: skipped`; use `sources update` instead.
- When an update fails, the old script stays and the source does not disappear.
- Remote libraries (Komga, Kavita, OPDS) have no script, so `sources update/remove` returns `unsupported` for them; manage them with the `libraries` commands.
- To keep remote clients from installing arbitrary scripts, `service serve`, the HTTP gateway, and MCP accept only keys from the list or the built-in sources. `--url` is limited to the one-shot CLI.
- For how built-in sources are installed and updated, see [Built-in comic sources](comic_source_collection.en.md).
- Installing, updating, and removing reload the sources. The worker waits for running queries to finish and holds new ones until it is done (the same as `updatescript all`).

## Explore pages

```bash
explore list picacg
explore get picacg Home
explore get somesource Latest --page 2
```

- `explore list` returns the `title`, `type`, and `pagination` (`page`, `cursor`, or `none`) of each explore page.
- Pages with several sections (`singlePageWithMultiPart`) return `parts`. Each part has a `title`, `items`, and an optional `viewMore` target (in the same format as `target` of `tags resolve`, which you can pass on to `search` or `categories get`).
- Plain list pages return `items` with `maxPage` or `nextCursor`; mixed pages return `parts` page by page.
- As with search, descriptions are left out unless you add `--with-description`.

## Page images: letting AI look at a page

```bash
# Chapter list
comic chapters picacg 5f1a2b
# Images of a chapter (the first one without --chapter)
comic pages picacg 5f1a2b --chapter 3
# Read page 1; image.base64 in the result is the picture
comic image picacg 5f1a2b --chapter 3 --page 1
# Shrink to 800 pixels wide so the AI has less data to read
comic image picacg 5f1a2b --chapter 3 --page 1 --max-width 800
# One-shot CLI only: write a file instead of returning base64
comic image picacg 5f1a2b --page 1 --output /tmp/page1.png
```

- Chapters already downloaded to the local library are read from local files (`local: true`) without contacting the source; for comics imported on this device use the `sourceKey` `local`. Other chapters are requested from the source the way the reader does it, including request headers and descrambling from the source script, and with the same per-source throttling as other queries.
- `comic pages` returns `totalPages` and the `page` number of every page (online chapters also have the source's `imageKey`). The worker caches the image list of a chapter for 10 minutes, so calling `comic image` page by page does not request it again.
- `comic image` returns `mimeType`, `width`, `height`, `bytes`, `originalBytes`, `resized`, and `image: {mimeType, base64}`. An original over about 1.2 MB is shrunk (to at most 1600 pixels wide, and further if needed) and converted to PNG so that the result fits through the channel between worker and gateway; with `--max-width`, it is shrunk to that width. A picture wider or taller than 8000 pixels, such as a long webtoon strip, is also shrunk to fit within 8000 pixels, keeping its shape, because some AI models refuse larger pictures. If it is still too large, the result is `image_too_large`.
- The MCP tool `venera_comic_image` returns the picture as MCP image content, so AI clients with vision see the page directly; `venera_comic_pages` returns the page count.
- The gateway's output rules (hiding tags, leaving out whole comics, and so on) apply only to text fields. They do not check or cover image content, and a read-only token can read images too. If a client should not see comic images, do not let it use `comic image`.
- `--output` writes a file on this machine, so it is limited to the one-shot CLI; `service serve` and the HTTP gateway reject it.

## Follow-update overview

```bash
# Overview of the follow-updates folder (the one set in the app by default)
updates status
updates status --only-new
updates status --folder Following --query author --limit 20
# Check for updates (existing command); failures lists the comics that could not be checked
updatesubscribe
# Clear the "has updates" mark after reading
updates mark-read picacg 5f1a2b
updates mark-read                 # The whole folder
```

`summary` of `updates status` contains:

| Field | Meaning |
|---|---|
| `total` | Comics in the follow-updates folder |
| `withNewUpdates` | Comics with new chapters not yet marked as read |
| `neverChecked` | Comics never checked for updates |
| `due` | Comics last checked more than 1 day ago |
| `sourceMissing` | Comics whose source is not installed, so they cannot be checked (consider another source) |
| `oldestCheck` / `newestCheck` | Earliest and latest check time (UTC) |

The `state` of each comic is `updated`, `neverChecked`, `due`, `upToDate`, or `sourceMissing`; comics with new chapters come first. The result of `updatesubscribe` has a `failures` array with the `id`, `sourceKey`, `title`, and `error` of each comic that could not be checked this time, so you can retry them or switch sources.

## HTTP gateway and MCP

Over HTTP these work like every other command, for example:

```bash
curl -s -H "Authorization: Bearer $(cat /private/api-token)" \
  -H 'Content-Type: application/json' \
  -d '{"args":["favorites","add","picacg","5f1a2b","--folder","Following"]}' \
  'http://127.0.0.1:8080/v1/commands?wait=30'
```

The matching MCP tools:

| Tool | Command |
|---|---|
| `venera_sources` (`available: true`) | `sources available` |
| `venera_source_manage` | `sources install/update/remove` (write) |
| `venera_explore` | `explore list/get` |
| `venera_comic_pages` | `comic pages` |
| `venera_comic_image` | `comic image`, returned as image content |
| `venera_updates` | `updates status` |
| `venera_favorite` | `favorites add/remove/move` (write) |
| `venera_favorite_folder` | `favorites create-folder/delete-folder/rename-folder` (write) |

Commands without their own tool, such as `favorites find`, `history remove`, and `updates mark-read`, can be submitted with `venera_command`. A read-only token can run only read commands (marked "Read" in the table above), and write tools do not appear in its tool list.

## Queueing and concurrency

- Read commands (`sources available`, `explore`, `comic pages/image`, `favorites find`, `updates status`) are interactive queries. They can pass queued writes and run alongside other queries up to the limit.
- Writes to favorites, history, and update marks are single short database operations and do not block queries.
- Installing, updating, and removing sources need exclusive access: the worker waits for running queries to finish first.
- `comic image` and `sources install/update/available` have a default execution limit of 2 minutes; change it with `--timeout`.
