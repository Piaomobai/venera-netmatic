# Import Comic

[简体中文](import_comic.md) | **English**

## Introduction

Venera supports importing comics from local files.
However, the comic files must be in a specific format.

## Import methods

Tap "Import" on the "Local" card of the home page, then choose a method:

| Method | What to select |
| --- | --- |
| Single Comic | The folder of one comic, see [Comic Directory](#comic-directory) |
| Multiple Comics | A directory that contains several comic folders |
| An archive file | One `cbz`, `zip`, `7z` or `cb7` file |
| Multiple archive files | A folder of archive files. Subfolders are not searched |
| EhViewer downloads | The `.db` database exported by EhViewer, then its download folder |
| Restore local downloads | Nothing. The current local storage path is scanned, see [Restore Local Downloads](#restore-local-downloads) |

- **Add to favorites**: also add the imported comics to the selected local favorite folder. "EhViewer downloads" and "Restore local downloads" do not have this option. An EhViewer import creates favorite folders whose names start with `(EhViewer)`, one per label.
- **Copy to app local path**: on by default. If you turn it off, the app reads the original folder, and moving or deleting that folder makes the comic unreadable. iOS and macOS do not have this option and always copy.
- **Comics with the same name**: folder imports skip a comic whose name already exists. Archive imports report that it already exists.

## Restore Local Downloads

If you migrated the app and kept the local download folder but lost `local.db`,
you can restore the local database by scanning the current local path.

- Open `Local` -> `Import` -> `Restore local downloads`.
- The app scans the current local storage path and rebuilds entries.
- It does not copy files or add favorites.
- Duplicates (same title or directory) are skipped. Since 2.8.4 the scan
  skips the entire folder of a registered comic, even when the cover is
  inside its first chapter. The scan does not follow directory symlinks.
- Comics nested in subfolders are found as well, up to two levels deeper, for
  example `local/<source>/<comic>` and `local/<source>/<author>/<comic>`.
- Entries are stored relative to the local storage path, so they keep working
  after the storage path is changed in Settings.

Make sure the local storage path in Settings points to the folder that contains
the downloaded comics before running this.

If the storage folder you set cannot be opened at launch (access was lost, an
external drive is not attached, or the folder was moved), the app says so and
uses the default folder for the time being. Choose the original folder again
under Settings -> App -> Set New Storage Path, even though it is not empty.
Nothing in it is overwritten or removed. Comics saved to the default folder in
the meantime are copied over, and the copies in the default folder are kept.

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

If there is an image in the root directory whose name starts with `cover`, it will be considered as the cover image.
Otherwise, the first image will be considered as the cover image.
A comic with chapters but no image in its root directory uses the first image
of the first chapter as the cover.

The name of directory will be used as comic title. And the name of chapter directory will be used as chapter title.

A chapter directory must not contain subfolders, otherwise the comic is not imported. Pack deeper structures into an archive and import that instead.

## Archive

Venera supports importing comics from archive files.

The archive file must follow [Comic Book Archive](https://en.wikipedia.org/wiki/Comic_book_archive_file) format.

Before an archive is extracted, its entry names are checked; an archive
containing absolute paths or `..` is rejected. Chapters with the same
title are kept as separate chapters.

Currently, Venera supports the following archive formats:
- `.cbz`
- `.cb7`
- `.zip`
- `.7z`

## File recognition and sorting on import

The following rules apply to folder imports, archive imports, reading local comics, and exporting:

- **Extensions are case-insensitive**: `IMG_01.JPG` and `book.CBZ` are both recognized. Supported image formats are
  `jpg`, `jpeg`, `jpe`, `png`, `webp`, `gif`, `bmp`, `avif`, and `heic` (the system components on Windows and Linux cannot decode HEIC,
  so such images cannot be displayed on those two platforms).
- **System files are ignored**: files and folders whose names start with `.` (such as `.DS_Store` and `._1.jpg`),
  `__MACOSX` in macOS archives, and non-image files such as text files and `Thumbs.db` are not treated as pages.
- **Sorting is numeric**: `p2` comes before `p10`, and `第9话` (chapter 9) comes before `第10话` (chapter 10).
- **Subfolders without images** (notes, attachments, and so on) do not become empty chapters.

### Archives with one folder per chapter

Besides the format exported by this app (images in one flat folder, with chapters recorded in `metadata.json`), you can also directly import
common archives with one folder per chapter:

```text
book.cbz
├── cover.jpg        (optional)
├── Chapter 1/
│   ├── 001.jpg
│   └── 002.jpg
└── Chapter 2/
    └── 001.jpg
```

Chapter names come from the folder names. The archive is split into chapters by folder only when there are no page images at its top level.
Extra single folders wrapped around the content are removed automatically.

### `metadata.json`

An archive can have a `metadata.json` at its top level that sets the title, author, tags and chapters:

```json
{
  "title": "Comic title",
  "author": "Author",
  "tags": ["tag1", "tag2"],
  "chapters": [
    {"title": "Chapter 1", "start": 1, "end": 20},
    {"title": "Chapter 2", "start": 21, "end": 45}
  ]
}
```

`start` and `end` are positions of the images sorted by file name, starting at 1 and including both ends. The cover is not counted. Leave out `chapters` if there are none. If the file is missing or cannot be parsed, the file name is used as the title.

A CBZ export writes both `metadata.json` and a `ComicInfo.xml` for other readers. `ComicInfo.xml` is not read on import.

### Chapter order on export

When exporting to CBZ, PDF, or EPUB, chapters follow the comic's chapter order, regardless of the order in which they were downloaded.
