# OPDS server and remote libraries (Komga / Kavita / OPDS)

[简体中文](opds_and_remote_library.md) | **English**

Venera works with common comic readers and library servers in two directions:

| Direction | Feature | Use it for |
|---|---|---|
| Venera → other readers | **OPDS server**: publishes the local and NAS libraries as an OPDS catalog | Reading comics downloaded by Venera in readers such as KOReader (e-ink), Panels, Chunky, Librera, Moon+ Reader, and Kybook |
| Other libraries → Venera | **Remote libraries**: adds an OPDS catalog, Komga, or Kavita server as a comic source | Browsing, searching, reading, favoriting, and downloading comics managed by Komga/Kavita on a NAS from within Venera |

Both are available in the Android, iOS, macOS, Windows, and Linux GUI, and in the Headless CLI / HTTP API / Docker. Platform differences are noted in each section.

## Compatibility with existing downloads

- **No conversion needed**: the OPDS server reads the existing download directory structure directly (one folder per chapter, one image file per page). Comics downloaded with any old version, imported local comics, and comics synced back from a NAS can all be served to readers as they are.
- **CBZ packaged on the fly**: when a reader downloads a chapter, the server packs its images into a CBZ during the transfer (ZIP store mode, no recompression, no extra disk space) and includes `ComicInfo.xml` (title, series, number, author, tags, page count; if the comic has no author in its subtitle, an author from tags such as `作者:`/`Author:`/`Artist:` is used). Komga, Kavita, Panels, and Chunky all recognize it. The local header of every file states its CRC and size (no data descriptors), so readers that read ZIP files strictly in sequence, such as Android apps based on Java `ZipInputStream`, can open it too. For this, the server reads the images once to compute the CRC before sending, so there is a short pause before a large chapter starts downloading. The original files are not changed.
- **Page streaming**: OPDS-PSE (Page Streaming Extension) is supported, so KOReader, Chunky, and others can read page by page without downloading a whole chapter.
- **Comics downloaded from a remote library are ordinary local comics**: comics downloaded from Komga/Kavita/OPDS are stored in the regular local library format. You can read them offline, upload them to a NAS, and serve them to other readers through the OPDS server.
- Deleting a remote library only deletes the connection and its comic source. **Downloaded comics are kept.** If you add the same server again (same address and account), the comic source key stays the same, and history, favorites, and downloaded comics are linked again automatically.

## 1. OPDS server (serving Venera's libraries to other readers)

### Catalog structure

```
/opds                        Root (navigation)
├─ Local library (recent / A-Z)  /opds/local?sort=recent|name
│  ├─ Comic without chapters → is itself a book (CBZ download + PSE streaming)
│  └─ Comic with chapters → /opds/local/<id>, each downloaded chapter is a book
├─ NAS library (one per NAS connection)  /opds/nas-<connectionId>
│  └─ Each comic → /opds/nas-<connectionId>/<id>, one book per chapter
└─ Search (OpenSearch)       /opds/search?q=keyword (local + NAS libraries)
```

- The local library is searched by title, tags, author, and directory name, the same as local search in the app.
- The NAS library reads `_venera/library-index.json` written by NAS sync and caches the index for 5 minutes. Only synced chapters are listed. Reading page by page reuses one NAS connection, which is closed after 2 minutes without requests.
- There are 50 comics per page and 20 chapters per chapter list, paged with `next`/`previous` links.
- The service is read-only. It does not accept uploads, deletions, or changes, and responds only to GET/HEAD.
- After 10 wrong user names or passwords within 10 minutes from one client, that client is suspended for 5 minutes (429 is returned). A first request without credentials does not count. Behind a reverse proxy, clients are distinguished by the address the proxy forwards (the last entry of `X-Forwarded-For`, or `X-Real-IP`, or `Forwarded`), so one reader's mistakes do not affect others behind the same proxy. Make sure the proxy sets these headers (nginx example: `proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;`). Forwarded addresses can be forged, so each directly connecting address (such as the proxy itself) also has a shared limit: after 50 errors in total within 10 minutes, it is suspended as a whole for 5 minutes.
- Internal server errors return only "Internal server error", and the details go to the log. If a comic's folder is missing, that entry shows 0 pages and the rest of the catalog is not affected.

### Enabling it in the GUI (Android / iOS / macOS / Windows / Linux)

1. Open **Settings → Network → OPDS Server**.
2. Set the port (8081 by default), user name, and password (**a password is required**).
3. Turn on "Enable OPDS server". The page lists the catalog addresses usable on the same LAN, such as `http://192.168.1.20:8081/opds`.
4. You can turn off "Include NAS libraries" to publish only the local library.

Notes:

- The GUI service listens on all network interfaces for devices on the same LAN and uses HTTP Basic authentication. Do not expose the port directly to the internet; for access from outside, put it behind a reverse proxy with HTTPS.
- On Android and iOS the service is only guaranteed to run while Venera is in the foreground. In the background the system may suspend or close it; it restarts automatically when the app returns to the foreground. iOS may ask for "Local Network" permission the first time, which you must allow.
- The macOS app already has the network server entitlement (`com.apple.security.network.server`).
- On Windows the firewall may ask the first time whether to allow access on private networks, which you must allow.
- The settings are stored on this device only and are not synced with the WebDAV configuration.

### Enabling it in Headless / Docker

The worker has two options (or the corresponding environment variables):

| Option | Environment variable | Description |
|---|---|---|
| `--opds-listen PORT` or `HOST:PORT` | `VENERA_OPDS_LISTEN` | Listening address; with only a port, listens on all interfaces |
| `--opds-credentials-file PATH` | `VENERA_OPDS_CREDENTIALS_FILE` | JSON `{"username":"…","password":"…"}` for Basic authentication |
| — | `VENERA_OPDS_INCLUDE_NAS=false` | Do not publish NAS libraries |

A credentials file is required when listening on a non-loopback address; otherwise the worker refuses to start. When listening only on `127.0.0.1`, you can omit the password (for example, when a reverse proxy handles authentication).

On bare metal:

```bash
printf '{"username":"venera","password":"your-password"}' > /private/opds.json
chmod 600 /private/opds.json
./venera_netmatic --headless --json --data-dir /absolute/profile \
  service serve --socket /short/path/worker.sock \
  --opds-listen 0.0.0.0:8081 --opds-credentials-file /private/opds.json
```

The `ready` event in the startup output contains `"opds": "0.0.0.0:8081"`. The OPDS server runs in the worker process with read-only access to the data. It does not go through the command queue and does not affect the HTTP API's authentication or read-only tokens. It also works on Windows (paths are written differently in PowerShell).

Docker (an optional overlay file, off by default):

```bash
python3 tool/headless_setup.py --opds     # Generates .secrets/opds-credentials.json without printing it
cat .secrets/opds-credentials.json        # Shows the user name and password to enter in the reader
docker compose -f compose.yaml -f compose.opds.yaml up -d --wait
```

- By default it is published only on the host's `127.0.0.1:8081`. To let LAN devices connect, set `VENERA_OPDS_BIND=0.0.0.0` (or the host's LAN IP) in `.env`. `VENERA_OPDS_PORT` changes the host port, and `VENERA_OPDS_SECRET_FILE` specifies another credentials file.
- Credentials are mounted at `/run/secrets/opds_credentials` as a Compose secret and do not enter the image or logs.
- For access from the internet, use a reverse proxy with HTTPS (Basic authentication is plaintext over HTTP).

### Reader setup examples

| Reader | How to add it |
|---|---|
| KOReader | File manager → magnifier icon → OPDS catalog → `+`, then enter the catalog address `http://IP:8081/opds`, user name, and password. Long-press a book to choose page streaming (PSE) or downloading the CBZ |
| Panels (iOS/iPadOS) | Library → Connect Service → OPDS, then enter the address and account |
| Chunky (iPad) | Add Server → OPDS, then enter the address and account. Supports page streaming |
| Librera / Moon+ Reader (Android) | Network library / OPDS catalog → Add, then enter the address and account |

The cover shown in the reader comes from the comic's `cover` file, or from the first page if there is none.

## 2. Remote libraries (using Komga / Kavita / OPDS in Venera)

### Adding one

In the GUI: **Settings → Network → Remote Libraries**, or the "Remote Libraries" button on the **Comic Source** page → Add remote library.

| Type | Example address | Authentication |
|---|---|---|
| Komga | `http://192.168.1.10:25600` | API key (Komga 1.13+: Account settings → API Keys, recommended), or user name + password |
| Kavita | `http://192.168.1.10:5000` | Auth Key / API Key (User settings → Auth Keys; "API Key / OPDS" in older versions) |
| OPDS | Catalog address, such as Komga `http://IP:25600/opds/v1.2/catalog`, Calibre-Web `http://IP:8083/opds`, or Venera `http://IP:8081/opds` | Optional user name + password (Basic authentication) |

"Test connection" verifies the address and credentials and shows the libraries on the server (libraries in Komga/Kavita, or the sections of the OPDS root). After "Save", a new comic source with the connection's name appears immediately.

### What you can do

Once added, a remote library is an ordinary comic source, and all existing features work with it:

- **Explore page**: lists series by most recent update (the root entries for OPDS).
- **Category page**: each Komga/Kavita library (or OPDS root section) is a category that can be sorted by recently updated, recently added, or title.
- **Search**: single-source search, **aggregated search**, **multi-tag fuzzy search**, and "Filter by tags" on tag and category pages all include remote libraries (enable or disable them in the search settings like any other source). Komga uses full-text search, Kavita uses the server's search (a single page of results), and OPDS uses the OpenSearch declared by the catalog.
- **Details and reading**: a Komga series has one chapter per book. A Kavita series is expanded into chapters in the order of volumes, chapters, and specials. For an OPDS series (a navigation entry), its books are chapters, and subdirectories appear under the related comics. Tags show the author, genre, tags, publisher, language, and library.
- **History, favorites, and following updates**: the same as for other sources.
- **Downloads**: comics are downloaded to the local library in the regular format. You can then read them offline, upload them to a NAS, or serve them to other readers through the OPDS server.

### How pages are read

| Type | Page reading |
|---|---|
| Komga | `/api/v1/books/{id}/pages/{n}`; Komga extracts CBZ/CBR/PDF |
| Kavita | `/api/Reader/image` (including PDF page extraction) |
| OPDS (with PSE) | Reads page by page through the PSE link |
| OPDS (without PSE) | Downloads the book's CBZ/ZIP/7Z to the cache, extracts it, and reads it. The cache keeps only the 4 most recent books. EPUB, PDF, and CBR are not supported: a book offered only in these formats is not downloaded, and you are told so when you open it. If the type of a download link is unclear, the server's `Content-Type` decides, and an unsupported type stops before the body is downloaded |

Versions tested locally: **Komga 1.30.3** and **Kavita 0.9.1.4** (connection test, library categories, Chinese search, details, reading, and downloading, in both the GUI and Headless).

Kavita chapter names: when a volume has a single file, the name is "volume · title" (such as `Volume 1 · 第一话`, where the title comes from `<Title>` in `ComicInfo.xml`). When a volume has several chapters, it is "volume · chapter".

Komga uses the `POST /api/v1/series/list` and `/api/v1/books/list` endpoints available since 1.19 and falls back automatically to the deprecated GET endpoints on older versions. For Kavita, the Auth Key is first exchanged for a JWT (`/api/Plugin/authenticate`, compatible with 0.7/0.8), and `x-api-key` is sent as well (0.9+).

### Notes

- Reading progress is stored only in Venera and is not written back to the read status in Komga/Kavita.
- The connection configuration (address, user name, password, API key) is stored only in this device's settings. By project convention it is stored in plaintext so that Headless can provide it to AI. It is not synced with the WebDAV configuration.
- The comic source key is computed from type + address + user name (such as `komga_1a2b3c4d5e`) and does not depend on the connection name. Changing the address or user name creates a new comic source. The old source's history is kept, but its remote details can no longer be opened.
- The connection name is also the title of its Explore page, so it cannot be the same as that of another remote library or of an installed comic source's Explore page.
- When the "next page" link of an OPDS catalog points back to a page already read (some servers point the last page to itself or to the first page), the list is treated as finished and does not repeat forever.
- When a book without a cover (an OPDS entry with no image link) is downloaded to the local library, its first page is used as the cover.
- The ID of an OPDS book in a remote library contains the book's link (Kavita's OPDS links contain the API Key), which appears in the reading history data. To avoid this, connect to Kavita with the Kavita type instead of the OPDS type. Cover and page addresses stored by the Kavita type do not contain the API Key, which is attached only temporarily when requesting images. Addresses in connection error messages also keep only the host name.
- With `http://`, credentials are sent in plaintext. Use it only on a trusted LAN.
- If the server returns empty content or a web page (such as a login page or a reverse proxy error page) instead of an image, it is treated as a failure and not written to the cache or download directory.
- If a page after the first page of an OPDS series catalog fails to load, it is retried once. If it still fails, the books already read are shown, and the description says that the list is incomplete. Refresh to try again.
- An error is reported when an image or whole-book download receives no data for 2 minutes. If a download is interrupted, the unfinished cache is deleted.
- When an OPDS catalog is accessed through an https reverse proxy but its links are written as `http://` on the same host (the proxy does not forward `X-Forwarded-Proto`), https is used automatically and the credentials are still sent.

## 3. Headless commands

```bash
# List remote libraries (passwords and API keys are not returned)
./venera_netmatic --headless --json libraries list

# Add: the credential JSON is read from a file (mode must be 0600/0400) or stdin
echo '{"apiKey":"xxxxxxxx"}' | ./venera_netmatic --headless --json \
  libraries add komga HomeKomga http://192.168.1.10:25600 --credentials-stdin
echo '{"apiKey":"xxxxxxxx"}' | ./venera_netmatic --headless --json \
  libraries add kavita Kavita http://192.168.1.10:5000 --credentials-stdin
./venera_netmatic --headless --json \
  libraries add opds Calibre http://192.168.1.10:8083/opds    # A catalog that needs no authentication

# Test, refresh the library list, and remove (the argument is an id or sourceKey)
./venera_netmatic --headless --json libraries test komga_1a2b3c4d5e
./venera_netmatic --headless --json libraries refresh komga_1a2b3c4d5e
./venera_netmatic --headless --json libraries remove komga_1a2b3c4d5e
```

The credential JSON may contain `apiKey`, `username`, and `password`. When adding, the connection is tested first and saved only on success, and the `sourceKey` is returned. After that, every comic source command can use this key:

```bash
./venera_netmatic --headless --json search komga_1a2b3c4d5e 海贼王
./venera_netmatic --headless --json categories list komga_1a2b3c4d5e
./venera_netmatic --headless --json categories get komga_1a2b3c4d5e Comics --param <libraryId>
./venera_netmatic --headless --json comic get komga_1a2b3c4d5e <seriesId>
./venera_netmatic --headless --json multi-search 全彩 校园 --sources '["komga_1a2b3c4d5e"]'
./venera_netmatic --headless --json downloads add komga_1a2b3c4d5e <seriesId> --chapters '["<bookId>"]'
```

Over the HTTP API / MCP, `libraries list` is a read-only command (available to read-only tokens). `libraries test` (which accesses the server with the saved credentials) and `libraries add/refresh/remove` need a token with write access. Service mode does not accept `--credentials-file`/`--credentials-stdin` (the same security restriction as comic source login), so add servers that need authentication in one of these ways:

1. Add them in the GUI, then import the configuration into the worker with the data directory (see [Docker and the headless service](docker_headless.en.md#configure-comic-sources-and-nas));
2. Pause the worker and add them with a one-off CLI command, for example in Docker:

```bash
docker compose stop worker
docker compose run --rm -T --no-deps worker \
  libraries add komga HomeKomga http://komga:25600 --credentials-stdin < komga.json
docker compose start worker
```

`localhost` inside a container refers to the container itself. Use the LAN address of Komga/Kavita, or its service name in the same Compose network.

## 4. FAQ

- **The reader reports 401**: check the user name and password. After changing them in the GUI, tap "Apply".
- **The reader does not show the NAS library**: make sure a NAS sync has been run (which creates `_venera/library-index.json`) and "Include NAS libraries" is on.
- **Testing a remote library fails with "The server did not return JSON"**: the address is a web page or OPDS path. For the Komga/Kavita types, enter only the server's root address.
- **Testing a remote library fails with "The server rejected the credentials (HTTP 401)"**: for Komga, check the user name/password or API key. For Kavita, enter the Auth Key (User settings → Auth Keys), not the login password.
- **Kavita shows no authors or tags, and the series name is the folder name**: a Kavita library may not have metadata (ComicInfo) enabled by default. Enable it in Kavita's library settings and scan again. CBZ files exported by Venera's OPDS server contain the author (`<Writer>`), series, number, and tags in `ComicInfo.xml`.
- **401 for Kavita covers or images**: make sure the Auth Key has not expired (`/api/Plugin/authkey-expires`).
- **Opening a book in an OPDS remote library says "The server offers this book only in formats Venera cannot read"**: the book is available only as EPUB/PDF/CBR, which Venera does not support. Connect with the Komga/Kavita type instead, so that the server extracts the pages. Downloading such a book in Headless returns `unsupported_format` (not retryable).
- **With the OPDS server behind a reverse proxy, one person's wrong password suspends everyone**: the proxy does not forward the client address. Set `X-Forwarded-For` (or `X-Real-IP`) in the proxy; see the note above about 10 errors from one client.
