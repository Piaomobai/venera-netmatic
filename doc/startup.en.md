# Startup and troubleshooting

[简体中文](startup.md) | **English**

## The image cache is optional

Venera Netmatic reads comics from the network; the cache only saves downloading them again. Startup therefore does not open it. It opens when the first image needs it:

- When reading or writing the cache fails, images come straight from the network.
- A damaged cache database is deleted and created again.
- When no cache database can be opened (for example because of file permissions), the cache is only tracked in memory for that run.

You never need to reinstall because of the cache. Downloaded comics, favorites, and history are not stored in it.

## Damaged or unavailable data files

When the history, favorites, local library list, or settings file has a problem, the app still starts and says so on the home page. See [Damaged data and recovery](data_recovery.en.md).

## Startup diagnostic screen

If startup fails, or has not finished after 15 seconds, a diagnostic screen appears instead of a blank one. It lists the startup steps reached, what is still being waited for, and the errors logged. Press "复制 / Copy" and attach the text to your bug report. If startup was only slow, the app continues to the main page when it finishes.

The text may contain file paths on your device and comic source addresses, so read it before sending.

## Startup log (iOS only)

iOS also writes the startup steps to `venera-startup.log`, which helps when nothing appears on screen at all. Open the Files app and look in the Venera Netmatic folder under "On My iPhone". Each launch starts a new file.

## Headless

The Headless CLI, HTTP API, and Docker have no diagnostic screen; startup errors go to the terminal or container log. The cache behaves as in the graphical app.
