# Built-in comic sources

[简体中文](comic_source_collection.md) | **English**

The app ships [a set of comic sources](../comic_sources/README.en.md): the scripts from upstream `venera-app/venera-configs` and its forks that passed a live test. Adding one needs no repository address and no download. Sites change, close or restrict regions, so the test results only describe the time of the test and the network it ran on.

Built in does not mean enabled: a new install has no comic source, and you add the ones you want. Sources you already installed, their settings and logins are never changed by the built-in copies.

## Adding sources in the app

The same on Android, iOS, macOS, Windows and Linux:

1. Open "Comic Source" and choose "Built-in sources".
2. Filter by name, key or origin repository in the search box.
3. Press "Add". A tick marks what is installed.

Entries marked "Downloaded from its author" are only a link to the author's file, so adding them needs a connection. To replace an installed source of the same key with the built-in copy, delete it first and add it here (favorites, history and downloads are kept).

"Source origins" opens [the list](../comic_sources/README.en.md) with the repository, commit and licence of every script.

## Headless CLI, HTTP API, MCP and Docker

```bash
sources available --builtin                # list built-in sources; --query filters
sources install copy_manga --builtin       # install one
sources update copy_manga                  # update
```

In the one-shot CLI this is `"<app executable>" --headless --json sources install copy_manga --builtin`. The HTTP API takes the same command arguments; with MCP, set `available: true, builtin: true` on `venera_sources`, or `action: install, builtin: true` on `venera_source_manage`. The Docker images carry the built-in sources too.

## Updating

A script added from the built-in list starts with the line `// venera-netmatic: bundled source`, and "Check updates" and `sources update` treat it like this:

- When a newer app brings a newer script, the app's copy is used.
- When the list at your repository address has a version newer than the app's copy, the script is downloaded from its own update address.
- Otherwise it stays on the app's copy, so a fix made by this project is not overwritten by the older file upstream.

Logins and source settings survive updates. If you edit a built-in script, an update replaces your changes; delete the marker line and the script updates like any other source.

## Packaging only licensed scripts

By default a build carries every built-in script. To ship only scripts with an open-source licence, run this first on the checkout you package:

```bash
python3 tool/source_audit/licensed_only.py
```

It deletes the scripts without such a licence and turns their entries into links to a pinned commit of the author's file, which the app downloads when the source is added. A script patched by this project that has no licence is replaced by the unpatched original. The command edits `comic_sources/` in place, so do not commit the result from your development checkout.

## Without the built-in list

`comic_sources/` also works as an ordinary source repository. Serve just this directory on your computer:

```bash
python3 -m http.server 18300 --bind 127.0.0.1 -d comic_sources
```

and set "Repo URL" in "Comic Source list" to `http://127.0.0.1:18300/index.json`. `index_links.json` is a list that only points at the authors' own files, with no copies.

## Testing and building again

The tools are in `tool/source_audit/`. `manifest.json` pins every third-party script to a commit and SHA-256, and each script gets its own empty data directory (no accounts, no personal data). `--work` must be inside a directory the app can access (the app container on macOS).

```bash
python3 -I tool/source_audit/run_sources.py --app "<app executable>" --work "<work directory>" --jobs 4
```

```bash
python3 -I tool/source_audit/build_bundle.py --results tool/source_audit/results.json --cache "<work directory>/scripts" --out comic_sources
```

Adult gallery sources are verified up to the page list only: their search results cannot be controlled, so the test downloads no images and records no titles.

## Origin and licence

Each script belongs to its authors. The repository, commit, licence and earlier origin of each are in [the list](../comic_sources/README.en.md). If a script infringes your rights, ask for its removal in [GitHub Issues](https://github.com/Piaomobai/venera-netmatic/issues), naming the script.

- `NONO-ChisaKotegawa/venera-sources` has an open-source licence (MIT); the other repositories, including upstream `venera-app/venera-configs`, have no licence file. The GPL-3.0 licence of the upstream app belongs to a different repository.
- Parts ported from keiyoushi/extensions-source (Apache-2.0) and bundled libraries (MIT) are credited under their licences; the texts are in `comic_sources/licenses/`.
- `LX7kM9/venera-configs` allows modified re-publication of its original sources but not direct copies, so those scripts are only linked.
