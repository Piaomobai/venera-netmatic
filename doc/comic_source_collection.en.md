# Comic source collection

[简体中文](comic_source_collection.md) | **English**

[comic_sources/](../comic_sources/README.en.md) holds the comic source scripts from upstream `venera-app/venera-configs` and its forks that passed a live test, with the origin of every script listed. Sites change, close or restrict regions, so the results only describe the time of the test and the network it ran on.

## Adding sources to the app

This repository is private, so the app cannot read the list from the repository URL. Use one of these instead.

**One at a time (all platforms)**: copy the `.js` file to the device, open the "Comic Source" page, choose "Use a config file" and pick the file.

**From the list (this computer and devices on the same LAN)**: start a temporary web server that serves only this directory:

```bash
python3 -m http.server 18300 --bind 127.0.0.1 -d comic_sources
```

Open "Comic Source", then "Comic Source list", set "Repo URL" to `http://127.0.0.1:18300/index.json`, press "Refresh" and "Add" the ones you want. For a phone, replace `127.0.0.1` with the computer's LAN address in both places, and stop the server when done.

**Headless CLI**: while the server runs,

```bash
"<app executable>" --headless --json sources install --url http://127.0.0.1:18300/copy_manga.js
```

`--url` works in the local CLI only. The HTTP API and Docker install from the list configured in settings, see [Headless CLI](headless_doc.en.md).

## Updating

Scripts are kept exactly as published, so their update URL still points at their own repository. The app offers updates by the versions in the configured list; with the upstream list an update can replace a working script with one that does not work. Keep the original file before updating.

## Testing again and rebuilding

The tools are in `tool/source_audit/`. `manifest.json` pins every third-party script to a commit and SHA-256, and each script runs with its own empty data directory (no accounts, no personal data). `--work` must be somewhere the app can access (the app container on macOS).

```bash
python3 -I tool/source_audit/run_sources.py --app "<app executable>" --work "<work directory>" --jobs 4
```

```bash
python3 -I tool/source_audit/build_bundle.py --results tool/source_audit/results.json --cache "<work directory>/scripts" --out comic_sources
```

Adult gallery sources are verified up to the page list only: search results cannot be controlled, so the test downloads no images and records no titles.

## Sources and licences

Each script belongs to its authors. The [collection list](../comic_sources/README.en.md) gives the download source, commit, licence and earlier origin of each.

- Only `NONO-ChisaKotegawa/venera-sources` carries an open-source licence (MIT). The other sources, including upstream `venera-app/venera-configs`, have no licence file. The GPL-3.0 licence of the upstream App belongs to another repository.
- Parts ported from keiyoushi/extensions-source (Apache-2.0) and bundled libraries (MIT) are credited under their licences; the texts are in `comic_sources/licenses/`.
- `LX7kM9/venera-configs` allows modified re-publication of its original sources but not plain copies, so such a script is only listed by the address of the author's file.
- To share a list publicly, use `comic_sources/index_links.json`: every entry points at a pinned commit in the author's repository, with no copy of the script. With the local server above, enter `http://127.0.0.1:18300/index_links.json` as the repository URL; once hosted publicly, enter that address.
