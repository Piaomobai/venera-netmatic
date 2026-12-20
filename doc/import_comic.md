# Import Comic

## Introduction

Venera supports importing comics from local files.
However, the comic files must be in a specific format.

## Restore Local Downloads

If you migrated the app and kept the local download folder but lost `local.db`,
you can restore the local database by scanning the current local path.

- Open `Local` -> `Import` -> `Restore local downloads`.
- The app scans the current local storage path and rebuilds entries.
- It does not copy files or add favorites.
- Duplicates (same title or directory) are skipped. Since 2.8.4 the scan
  skips the entire folder of a registered comic, even when the cover is
  inside its first chapter. The scan does not follow directory symlinks.
- Comics nested one level deeper (for example `local/<source>/<comic>`) are
  found as well.
- Entries are stored relative to the local storage path, so they keep working
  after the storage path is changed in Settings.

Make sure the local storage path in Settings points to the folder that contains
the downloaded comics before running this.

### Cleaning up chapter duplicates from older scans

If an existing book and its chapters appear as separate books, open the main
book to verify that it still contains those chapters. Select only the duplicate
entries and clear **Also remove files on disk** before confirming. Clear
**Remove local favorite and history** as well if you wish to keep those records.
Version 2.8.4 also protects directories shared with a book remaining in the
library. It does not remove existing duplicates automatically or restore files
already deleted.

If the database is missing and the book has no image at the root, import the
book folder directly using single-directory import. Recovery scanning cannot
reliably distinguish unregistered chapter folders from individual books.

## Comic Directory

A directory considered as a comic directory only if it follows one of the following two types of structure:

**Without Chapter**

```text
comic_directory
├── cover.[ext]
├── img1.[ext]
├── img2.[ext]
├── img3.[ext]
├── ...
```

**With Chapter**

```text
comic_directory
├── cover.[ext]
├── chapter1
│   ├── img1.[ext]
│   ├── img2.[ext]
│   ├── img3.[ext]
│   ├── ...
├── chapter2
│   ├── img1.[ext]
│   ├── img2.[ext]
│   ├── img3.[ext]
│   ├── ...
├── ...
```

The file name can be anything, but the extension must be a valid image extension.

The page order is determined by the file name. App will sort the files by name and display them in that order.

Cover image is optional.

If there is a file named `cover.[ext]` in the directory, it will be considered as the cover image.
Otherwise, the first image will be considered as the cover image.
A comic with chapters but no image in its root directory uses the first image
of the first chapter as the cover.

The name of directory will be used as comic title. And the name of chapter directory will be used as chapter title.

## Archive

Venera supports importing comics from archive files.

The archive file must follow [Comic Book Archive](https://en.wikipedia.org/wiki/Comic_book_archive_file) format.

Before a `.7z`/`.cb7` archive is extracted, its entry names are checked; an
archive containing absolute paths or `..` is rejected. Chapters with the same
title are kept as separate chapters.

Currently, Venera supports the following archive formats:
- `.cbz`
- `.cb7`
- `.zip`
- `.7z`
