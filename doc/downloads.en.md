# Download queue

[简体中文](downloads.md) | **English**

This page covers the graphical interface on Android, iOS, macOS, Windows, and Linux. For queue behavior in the Headless CLI, HTTP API, and Docker, see [the last section](#headless-cli-http-api-and-docker).

Open the download tasks from "N Tasks" on the home page. The queue downloads one comic at a time, and the task at the top is the current one.

## Automatic continuation

| Situation | Behavior |
|---|---|
| The current task finishes downloading | The next comic starts |
| You cancel the current task while it is downloading or after it failed | The next comic starts |
| You cancel the current task after pausing it manually | The queue stays paused |
| The current task fails (a chapter has no images, network error, expired login, and so on) | The failed task moves to the end of the queue and the next comic starts. It is tried once more after all other tasks finish. The queue stops when every remaining task has failed |
| The comic source rate-limits requests (HTTP 429), or requires login or Cloudflare verification | The failed task moves to the end of the queue. Other tasks from that source are not started automatically for 5 minutes, and tasks from other sources go first. If there are none, the queue stops; tap "Start" later or after fixing the login |
| Uploading to the NAS fails | The failed task moves to the end of the queue and the next comic starts. Downloaded content is kept, and starting the task again only retries the upload. You can also choose "Keep on this device only"; see [When the NAS is unreachable](library_ui.en.md#when-the-nas-is-unreachable) |
| The disk is full or the download directory is not writable | The queue stops. Fix the problem, then tap "Start" |

To retry one failed task, open its menu, choose "Move To First", and tap "Start".

## Tasks whose comic source was removed

After a comic source is removed, its tasks cannot download. They appear at the end of the list with a message that the comic source is not installed. Install the source again and the tasks return to the queue; tap "Start" to continue. Use the close button on the right to remove a task from the queue. Files already downloaded to the local library directory are kept.

## Whole-book (archive) downloads

Some comic sources provide a ZIP archive of the whole book. After extraction:

- If at least half of the images are at the top level, the book is installed as is, and images in subdirectories (thumbnails, bonus content, and so on) are not shown.
- If most images are in one subdirectory, they are moved to the top level of the comic directory with their file names unchanged.
- If most images are in subdirectories and spread over several of them, they are renumbered `0001.jpg`, `0002.jpg`, and so on, in natural order of directory and file name (`2` comes before `10`), and merged into one comic without chapters.
- If there is no `cover.*` at the top level, a `cover.*` from a subdirectory is used as the cover. `__MACOSX` and files whose names start with `.` are ignored.

## Headless CLI, HTTP API, and Docker

The queue advances through `downloads run` or a [managed download session](headless_doc.en.md#worker-managed-batch-downloads). Failed items stay in the queue; see that section for retry rules. Whole-book archives are handled the same way as in the graphical interface. Items whose comic source is not installed are listed by `downloads list` with the status `source_unavailable`, and can be removed with `downloads remove <source> <ID>`.
