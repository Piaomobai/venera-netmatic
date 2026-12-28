import 'dart:convert';
import 'dart:io' as io;
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/bundled.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/network/app_dio.dart';
import 'package:venera_netmatic/network/cache.dart';
import 'package:venera_netmatic/network/cookie_jar.dart';
import 'package:venera_netmatic/pages/settings/settings_page.dart';
import 'package:venera_netmatic/pages/webview.dart';
import 'package:venera_netmatic/utils/doc_link.dart';
import 'package:venera_netmatic/utils/ext.dart';
import 'package:venera_netmatic/utils/io.dart';
import 'package:venera_netmatic/utils/translations.dart';

class ComicSourcePage extends StatelessWidget {
  const ComicSourcePage({super.key});

  static Future<void> update(
    ComicSource source, [
    bool showLoading = true,
  ]) async {
    final fromApp = await _shippedEntry(source);
    if (fromApp == null && !source.url.isURL) {
      if (showLoading) {
        App.rootContext.showMessage(message: "Invalid url config".tl);
        return;
      } else {
        throw Exception("Invalid url config");
      }
    }
    bool cancel = false;
    LoadingDialogController? controller;
    if (showLoading) {
      controller = showLoadingDialog(
        App.rootContext,
        onCancel: () => cancel = true,
        barrierDismissible: false,
      );
    }
    // Keep the source registered while downloading: a failed or cancelled
    // update must leave the installed version usable.
    String script;
    try {
      // Asking the source list takes a while, so it happens under the dialog.
      script = fromApp == null
          ? await _downloadScript(source.url)
          : await _bundledUpdate(source, fromApp);
    } catch (e) {
      if (cancel) return;
      controller?.close();
      if (showLoading) {
        App.rootContext.showMessage(message: e.toString());
        return;
      }
      rethrow;
    }
    if (cancel) return;
    controller?.close();
    Object? error;
    try {
      await installUpdate(source, script);
    } catch (e) {
      error = e;
    }
    if (showLoading) {
      App.forceRebuild();
    }
    if (error != null) {
      if (showLoading) {
        App.rootContext.showMessage(message: error.toString());
      } else {
        throw error;
      }
    }
  }

  /// The built-in entry [source] was installed from, or null when its script
  /// did not come from the app.
  static Future<Map<String, dynamic>?> _shippedEntry(ComicSource source) async {
    try {
      final entry = await BundledSources.find(source.key);
      if (entry == null || !BundledSources.isShipped(entry)) return null;
      final file = File(source.filePath);
      if (!await file.exists()) return null;
      return BundledSources.isMarked(await file.readAsString()) ? entry : null;
    } catch (e, s) {
      Log.error("Built-in sources", "$e\n$s");
      return null;
    }
  }

  static Future<String> _downloadScript(String url) async {
    final res = await AppDio().get<String>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        headers: {"cache-time": "no"},
      ),
    );
    if (res.data == null || (res.statusCode ?? 0) >= 400) {
      throw Exception("Failed to download $url: ${res.statusCode}");
    }
    return res.data!;
  }

  /// The script that updates a source installed from the app's copy. See
  /// [BundledSources.updateFrom].
  static Future<String> _bundledUpdate(
    ComicSource source,
    Map<String, dynamic> entry,
  ) async {
    final shipped = entry['version'] as String;
    Map<String, dynamic>? listed;
    try {
      listed = (await fetchSourceList()).firstWhereOrNull(
        (e) => e['key'] == source.key,
      );
    } catch (e) {
      // Offline, or no usable list: the app's copy is all there is.
      Log.warning("Update comic source", e.toString());
    }
    BundledUpdate choose(String? listedVersion) => BundledSources.updateFrom(
      installed: source.version,
      shipped: shipped,
      listed: listedVersion,
    );
    var update = choose(listed?['version']?.toString());
    if (update == BundledUpdate.download) {
      // The newer version is the one the list points to. The script's own url
      // can lead to another author's copy, or be missing.
      final url = resolveSourceUrl(
        appdata.settings['comicSourceListUrl'] as String,
        listed!,
      );
      final script = await _downloadScript(url ?? source.url);
      // A mirror can serve the new list with the old script, which must not
      // replace the app's copy.
      final version = BundledSources.versionOf(script);
      if (version == null || choose(version) == BundledUpdate.download) {
        return script;
      }
      update = choose(null);
    }
    return update == BundledUpdate.keep
        ? await File(source.filePath).readAsString()
        : await BundledSources.script(entry);
  }

  /// Newer versions the app itself ships for sources installed from it.
  static Future<Map<String, String>> bundledUpdates() async {
    final updates = <String, String>{};
    for (final source in ComicSource.all()) {
      final entry = await _shippedEntry(source);
      if (entry == null) continue;
      final version = entry['version'] as String;
      if (compareSemVer(version, source.version)) {
        updates[source.key] = version;
      }
    }
    return updates;
  }

  /// Installs an entry of the list shipped with the app: its own copy, or the
  /// author's file when the app only links to it.
  static Future<ComicSource> installBundled(Map<String, dynamic> entry) async {
    if (!BundledSources.isShipped(entry)) {
      return installFromUrl(entry['url'] as String);
    }
    return installFromScript(
      await BundledSources.script(entry),
      entry['fileName'] as String,
    );
  }

  /// Replaces [source] with a downloaded [script]. When the script is rejected
  /// the installed version stays in place and the error is thrown.
  static Future<void> installUpdate(ComicSource source, String script) async {
    try {
      // The parser rejects a key that is still registered.
      ComicSourceManager().remove(source.key);
      final parsed = await ComicSourceParser().parse(script, source.filePath);
      // A wrong URL must not swap in another source: the login, settings and
      // favorites of this one are bound to its key.
      if (parsed.key != source.key) {
        throw ComicSourceParseException(
          "The script is for a different source: @k".tlParams({
            "k": parsed.key,
          }),
        );
      }
      await ComicSourceParser.writeScript(source.filePath, script);
      ComicSourceManager().removeAvailableUpdate(source.key);
    } finally {
      // Reload from disk: the new script on success, the old one otherwise.
      await ComicSourceManager().reload();
    }
  }

  /// Returns the number of sources with updates, or -1 when the source list
  /// cannot be loaded.
  static Future<int> checkComicSourceUpdate() async {
    if (ComicSource.all().isEmpty) {
      return 0;
    }
    final bundled = await bundledUpdates();
    // Without the source list, what the app ships is still worth reporting.
    int withoutList() {
      if (bundled.isEmpty) return -1;
      ComicSourceManager().updateAvailableUpdates(bundled);
      return bundled.length;
    }

    final Map<String, String> versions;
    try {
      var res = await AppDio().get<String>(
        appdata.settings['comicSourceListUrl'],
        options: Options(responseType: ResponseType.plain),
      );
      if (res.statusCode != 200) {
        return withoutList();
      }
      versions = {
        for (final entry in parseSourceList(res.data!))
          entry['key'] as String: entry['version'] as String,
      };
    } catch (e, s) {
      Log.error("Check comic source update", "$e\n$s");
      return withoutList();
    }
    var updates = <String, String>{...bundled};
    for (var source in ComicSource.all()) {
      final version = versions[source.key];
      final shipped = updates[source.key];
      if (version != null &&
          compareSemVer(version, source.version) &&
          (shipped == null || compareSemVer(version, shipped))) {
        updates[source.key] = version;
      }
    }
    ComicSourceManager().updateAvailableUpdates(updates);
    return updates.length;
  }

  /// Parses a source list (`index.json`). Entries without a key, name or
  /// version are skipped; anything that is not a list throws.
  static List<Map<String, dynamic>> parseSourceList(String body) {
    final json = jsonDecode(body);
    if (json is! List) {
      throw const FormatException("Not a comic source list");
    }
    return [
      for (final entry in json)
        if (entry is Map &&
            entry['key'] is String &&
            entry['name'] is String &&
            entry['version'] != null)
          {
            ...Map<String, dynamic>.from(entry),
            'version': entry['version'].toString(),
          },
    ];
  }

  /// Where to download a source list entry from: its own `url`, or its
  /// `fileName` next to the list.
  static String? resolveSourceUrl(String listUrl, Map entry) {
    final url = entry["url"];
    if (url != null && url.toString().isURL) return url.toString();
    final fileName = entry["fileName"];
    if (fileName == null) return null;
    if (listUrl
        .replaceFirst("https://", "")
        .replaceFirst("http://", "")
        .contains("/")) {
      return listUrl.substring(0, listUrl.lastIndexOf("/") + 1) +
          fileName.toString();
    }
    return '$listUrl/$fileName';
  }

  /// Loads the source list configured in `comicSourceListUrl`.
  static Future<List<Map<String, dynamic>>> fetchSourceList() async {
    final listUrl = appdata.settings['comicSourceListUrl'];
    if (listUrl is! String || !listUrl.isURL) {
      throw Exception("Invalid comic source list url");
    }
    final res = await AppDio().get<String>(
      listUrl,
      options: Options(
        responseType: ResponseType.plain,
        headers: {"cache-time": "no"},
      ),
    );
    if (res.statusCode != 200 || res.data == null) {
      throw Exception("Failed to load comic source list: ${res.statusCode}");
    }
    return parseSourceList(res.data!);
  }

  /// Downloads a source script and installs it.
  static Future<ComicSource> installFromUrl(String url) async {
    final script = await _downloadScript(url);
    final fileName = url.split("/").lastWhere((e) => e.isNotEmpty);
    return installFromScript(script, fileName);
  }

  /// Installs a script and shows its explore, category, favorite and search
  /// pages.
  static Future<ComicSource> installFromScript(
    String js,
    String fileName,
  ) async {
    var comicSource = await ComicSourceParser().createAndParse(js, fileName);
    ComicSourceManager().add(comicSource);
    _addAllPagesWithComicSource(comicSource);
    return comicSource;
  }

  /// Deletes the script and hides its pages. Favorites, history and downloads
  /// are kept.
  static Future<void> uninstall(ComicSource source) async {
    var file = File(source.filePath);
    if (await file.exists()) await file.delete();
    ComicSourceManager().remove(source.key);
    ComicSourceManager().removeAvailableUpdate(source.key);
    _validatePages();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(body: const _Body());
  }
}

class _Body extends StatefulWidget {
  const _Body();

  @override
  State<_Body> createState() => _BodyState();
}

class _BodyState extends State<_Body> {
  var url = "";

  void updateUI() {
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    ComicSourceManager().addListener(updateUI);
  }

  @override
  void dispose() {
    super.dispose();
    ComicSourceManager().removeListener(updateUI);
  }

  @override
  Widget build(BuildContext context) {
    return SmoothCustomScrollView(
      slivers: [
        SliverAppbar(title: Text('Comic Source'.tl), style: AppbarStyle.shadow),
        buildCard(context),
        if (ComicSourceManager().loadErrors.isNotEmpty) buildLoadErrors(),
        for (var source in ComicSource.all().where((s) => !s.isBuiltin))
          _SliverComicSource(
            key: ValueKey(source.key),
            source: source,
            edit: edit,
            update: update,
            delete: delete,
          ),
        SliverPadding(padding: EdgeInsets.only(bottom: context.padding.bottom)),
      ],
    );
  }

  void delete(ComicSource source) {
    showConfirmDialog(
      context: App.rootContext,
      title: "Delete".tl,
      content: "Delete comic source '@n' ?".tlParams({"n": source.name}),
      btnColor: context.colorScheme.error,
      onConfirm: () async {
        try {
          await ComicSourcePage.uninstall(source);
        } catch (e) {
          App.rootContext.showMessage(message: e.toString());
          return;
        }
        App.forceRebuild();
      },
    );
  }

  void edit(ComicSource source) async {
    if (App.isDesktop) {
      try {
        final code = await Process.run("code", [
          source.filePath,
        ], runInShell: true);
        // Without VS Code the shell only reports an exit code.
        if (code.exitCode != 0) throw StateError("VS Code is not available");
        await showDialog(
          context: App.rootContext,
          builder: (context) => AlertDialog(
            title: Text("Reload Configs".tl),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text("Cancel".tl),
              ),
              TextButton(
                onPressed: () async {
                  Navigator.pop(context);
                  await ComicSourceManager().reload();
                  App.forceRebuild();
                },
                child: Text("Continue".tl),
              ),
            ],
          ),
        );
        return;
      } catch (e) {
        //
      }
    }
    editFile(source.filePath);
  }

  void editFile(String path) {
    context.to(
      () => _EditFilePage(path, () async {
        await ComicSourceManager().reload();
        if (mounted) setState(() {});
      }),
    );
  }

  void update(ComicSource source, [bool showLoading = true]) {
    ComicSourcePage.update(source, showLoading);
  }

  /// A script that fails to load would otherwise just disappear, with no way
  /// to fix or remove it in the app.
  Widget buildLoadErrors() {
    return SliverToBoxAdapter(
      child: Column(
        children: [
          for (var error in ComicSourceManager().loadErrors.entries)
            ListTile(
              leading: Icon(
                Icons.error_outline,
                color: context.colorScheme.error,
              ),
              title: Text("${"Failed to load".tl}: ${error.key}"),
              subtitle: Text(
                error.value,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: "Edit".tl,
                    onPressed: () => editFile(scriptPath(error.key)),
                    icon: const Icon(Icons.edit_note),
                  ),
                  IconButton(
                    tooltip: "Delete".tl,
                    onPressed: () => deleteBroken(error.key),
                    icon: const Icon(Icons.delete),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String scriptPath(String fileName) =>
      "${App.dataPath}/comic_source/$fileName";

  void deleteBroken(String fileName) {
    showConfirmDialog(
      context: App.rootContext,
      title: "Delete".tl,
      content: "Delete comic source '@n' ?".tlParams({"n": fileName}),
      btnColor: context.colorScheme.error,
      onConfirm: () async {
        try {
          await File(scriptPath(fileName)).delete();
        } catch (e) {
          Log.error("Delete comic source", e.toString());
        }
        await ComicSourceManager().reload();
      },
    );
  }

  Widget buildCard(BuildContext context) {
    return SliverToBoxAdapter(
      child: SizedBox(
        width: double.infinity,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text("Add comic source".tl),
              leading: const Icon(Icons.dashboard_customize),
            ),
            TextField(
              decoration: InputDecoration(
                hintText: "URL",
                border: const UnderlineInputBorder(),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                suffix: IconButton(
                  onPressed: () => handleAddSource(url),
                  icon: const Icon(Icons.check),
                ),
              ),
              onChanged: (value) {
                url = value;
              },
              onSubmitted: handleAddSource,
            ).paddingHorizontal(16).paddingBottom(8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  icon: Icon(Icons.article_outlined),
                  label: Text("Comic Source list".tl),
                  onPressed: () {
                    showPopUpWidget(
                      App.rootContext,
                      _ComicSourceList(handleAddSource),
                    );
                  },
                ),
                FilledButton.tonalIcon(
                  icon: const Icon(Icons.inventory_2_outlined),
                  label: Text("Built-in sources".tl),
                  onPressed: () {
                    showPopUpWidget(
                      App.rootContext,
                      _BundledSourceList(handleAddSource),
                    );
                  },
                ),
                FilledButton.tonalIcon(
                  icon: Icon(Icons.file_open_outlined),
                  label: Text("Use a config file".tl),
                  onPressed: _selectFile,
                ),
                FilledButton.tonalIcon(
                  icon: Icon(Icons.dns_outlined),
                  label: Text("Remote Libraries".tl),
                  onPressed: () {
                    showPopUpWidget(
                      App.rootContext,
                      const RemoteLibrarySettingsView(),
                    );
                  },
                ),
                FilledButton.tonalIcon(
                  icon: Icon(Icons.help_outline),
                  label: Text("Help".tl),
                  onPressed: help,
                ),
                _CheckUpdatesButton(),
              ],
            ).paddingHorizontal(12).paddingVertical(8),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _selectFile() async {
    final file = await selectFile(ext: ["js"]);
    if (file == null) return;
    try {
      var fileName = file.name;
      var bytes = await file.readAsBytes();
      var content = utf8.decode(bytes);
      await addSource(content, fileName);
    } catch (e, s) {
      App.rootContext.showMessage(message: e.toString());
      Log.error("Add comic source", "$e\n$s");
    }
  }

  void help() {
    launchUrlString(docUrl('comic_source'));
  }

  Future<void> handleAddSource(String url) async {
    url = url.trim();
    var splits = url.split("/");
    splits.removeWhere((element) => element == "");
    if (splits.isEmpty) {
      return;
    }
    var fileName = splits.last;
    bool cancel = false;
    var controller = showLoadingDialog(
      App.rootContext,
      onCancel: () => cancel = true,
      barrierDismissible: false,
    );
    try {
      var res = await AppDio().get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          headers: {"cache-time": "no"},
        ),
      );
      if (cancel) return;
      controller.close();
      await addSource(res.data!, fileName);
    } catch (e, s) {
      if (cancel) return;
      // The dialog cannot be dismissed, so a failed download must close it.
      controller.close();
      if (mounted) context.showMessage(message: e.toString());
      Log.error("Add comic source", "$e\n$s");
    }
  }

  Future<void> addSource(String js, String fileName) async {
    await ComicSourcePage.installFromScript(js, fileName);
    App.forceRebuild();
  }
}

class _ComicSourceList extends StatefulWidget {
  const _ComicSourceList(this.onAdd);

  final Future<void> Function(String) onAdd;

  @override
  State<_ComicSourceList> createState() => _ComicSourceListState();
}

class _ComicSourceListState extends State<_ComicSourceList> {
  List? json;
  bool changed = false;
  var controller = TextEditingController();

  void load() async {
    final listUrl = controller.text.trim();
    if (json != null) {
      setState(() {
        json = null;
      });
    }
    if (listUrl.isEmpty) {
      setState(() {
        json = [];
      });
      return;
    }
    var dio = AppDio();
    try {
      var res = await dio.get<String>(
        listUrl,
        options: Options(responseType: ResponseType.plain),
      );
      if (res.statusCode != 200) {
        throw "error";
      }
      final list = ComicSourcePage.parseSourceList(res.data!);
      if (mounted) {
        setState(() {
          json = list;
        });
      }
    } catch (e) {
      Log.error("Comic source list", e.toString());
      if (mounted) {
        context.showMessage(message: "Network error".tl);
        setState(() {
          json = [];
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    controller.text = appdata.settings['comicSourceListUrl'];
    load();
  }

  @override
  void dispose() {
    super.dispose();
    if (changed) {
      appdata.settings['comicSourceListUrl'] = controller.text;
      appdata.saveData();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopUpWidgetScaffold(title: "Comic Source".tl, body: buildBody());
  }

  Widget buildBody() {
    var currentKey = ComicSource.all().map((e) => e.key).toList();

    return ListView.builder(
      itemCount: (json?.length ?? 1) + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Container(
            margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            decoration: BoxDecoration(
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
                width: 0.6,
              ),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  leading: Icon(Icons.source_outlined),
                  title: Text("Repo URL".tl),
                ),
                TextField(
                  controller: controller,
                  decoration: InputDecoration(
                    hintText: "URL",
                    border: const UnderlineInputBorder(),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  onChanged: (value) {
                    changed = true;
                  },
                ).paddingHorizontal(16).paddingBottom(8),
                Text(
                  "The URL should point to a 'index.json' file".tl,
                ).paddingLeft(16),
                Text(
                  "Do not report any issues related to sources to App repo.".tl,
                ).paddingLeft(16),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () {
                        launchUrlString(docUrl('comic_source'));
                      },
                      child: Text("Help".tl),
                    ),
                    FilledButton.tonal(
                      onPressed: load,
                      child: Text("Refresh".tl),
                    ),
                    const SizedBox(width: 16),
                  ],
                ),
                const SizedBox(height: 16),
              ],
            ),
          );
        }

        if (index == 1 && json == null) {
          return Center(
            child: CircularProgressIndicator(
              strokeWidth: 2,
            ).fixWidth(24).fixHeight(24),
          );
        }

        index--;

        var key = json![index]["key"];
        var action = currentKey.contains(key)
            ? const Icon(Icons.check, size: 20).paddingRight(8)
            : Button.filled(
                child: Text("Add".tl),
                onPressed: () async {
                  // Relative entries belong to the list on screen, which is
                  // only saved to the settings when this page closes.
                  final url = ComicSourcePage.resolveSourceUrl(
                    controller.text.trim(),
                    json![index],
                  );
                  if (url == null) {
                    context.showMessage(message: "Invalid url config".tl);
                    return;
                  }
                  await widget.onAdd(url);
                  if (mounted) setState(() {});
                },
              ).fixHeight(32);

        var description = json![index]["version"];
        if (json![index]["description"] != null) {
          description = "$description\n${json![index]["description"]}";
        }

        return ListTile(
          title: Text(json![index]["name"]),
          subtitle: Text(description),
          trailing: action,
        );
      },
    );
  }
}

/// The sources shipped with the app. Each is added by hand; installed ones are
/// only marked, never replaced.
class _BundledSourceList extends StatefulWidget {
  const _BundledSourceList(this.onAddUrl);

  /// For the entries that only link to their author's file.
  final Future<void> Function(String) onAddUrl;

  @override
  State<_BundledSourceList> createState() => _BundledSourceListState();
}

class _BundledSourceListState extends State<_BundledSourceList> {
  List<Map<String, dynamic>>? entries;
  final search = TextEditingController();
  String? adding;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  void load() async {
    List<Map<String, dynamic>> list;
    try {
      list = await BundledSources.list();
    } catch (e, s) {
      Log.error("Built-in sources", "$e\n$s");
      list = const [];
    }
    if (mounted) setState(() => entries = list);
  }

  Future<void> add(Map<String, dynamic> entry) async {
    setState(() => adding = entry['key'] as String);
    try {
      if (BundledSources.isShipped(entry)) {
        await ComicSourcePage.installBundled(entry);
        App.forceRebuild();
      } else {
        await widget.onAddUrl(entry['url'] as String);
      }
    } catch (e, s) {
      Log.error("Add comic source", "$e\n$s");
      if (mounted) context.showMessage(message: e.toString());
    }
    if (mounted) setState(() => adding = null);
  }

  @override
  Widget build(BuildContext context) {
    return PopUpWidgetScaffold(
      title: "Built-in sources".tl,
      body: entries == null
          ? Center(
              child: const CircularProgressIndicator(
                strokeWidth: 2,
              ).fixWidth(24).fixHeight(24),
            )
          : buildList(entries!),
    );
  }

  Widget buildList(List<Map<String, dynamic>> all) {
    final installed = ComicSource.all().map((e) => e.key).toSet();
    final words = search.text.trim().toLowerCase();
    final shown = [
      for (final entry in all)
        if (words.isEmpty ||
            '${entry['name']} ${entry['key']} ${entry['description']}'
                .toLowerCase()
                .contains(words))
          entry,
    ];
    return ListView.builder(
      itemCount: shown.length + (shown.isEmpty ? 2 : 1),
      itemBuilder: (context, index) {
        if (index == 1 && shown.isEmpty) {
          return Center(
            child: Text("Nothing matches this search".tl),
          ).paddingVertical(48);
        }
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                decoration: InputDecoration(
                  hintText: "Search".tl,
                  prefixIcon: const Icon(Icons.search),
                  border: const UnderlineInputBorder(),
                ),
                controller: search,
                onChanged: (_) => setState(() {}),
              ).paddingHorizontal(16),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => launchUrlString(sourceOriginsUrl()),
                  child: Text("Source origins".tl),
                ),
              ).paddingHorizontal(8),
            ],
          );
        }
        final entry = shown[index - 1];
        final key = entry['key'] as String;
        final Widget action = installed.contains(key)
            ? const Icon(Icons.check, size: 20).paddingRight(8)
            : Button.filled(
                isLoading: adding == key,
                onPressed: () {
                  if (adding == null) add(entry);
                },
                child: Text("Add".tl),
              ).fixHeight(32);
        return ListTile(
          title: Text(entry['name'] as String),
          subtitle: Text(
            [
              '${entry['version']} · $key',
              '${entry['description']}',
              if (!BundledSources.isShipped(entry))
                "Downloaded from its author".tl,
            ].join('\n'),
          ),
          trailing: action,
        );
      },
    );
  }
}

void _validatePages() {
  List explorePages = appdata.settings['explore_pages'];
  List categoryPages = appdata.settings['categories'];
  List networkFavorites = appdata.settings['favorites'];

  var totalExplorePages = ComicSource.all()
      .map((e) => e.explorePages.map((e) => e.title))
      .expand((element) => element)
      .toList();
  var totalCategoryPages = ComicSource.all()
      .map((e) => e.categoryData?.key)
      .where((element) => element != null)
      .map((e) => e!)
      .toList();
  var totalNetworkFavorites = ComicSource.all()
      .map((e) => e.favoriteData?.key)
      .where((element) => element != null)
      .map((e) => e!)
      .toList();

  for (var page in List.from(explorePages)) {
    if (!totalExplorePages.contains(page)) {
      explorePages.remove(page);
    }
  }
  for (var page in List.from(categoryPages)) {
    if (!totalCategoryPages.contains(page)) {
      categoryPages.remove(page);
    }
  }
  for (var page in List.from(networkFavorites)) {
    if (!totalNetworkFavorites.contains(page)) {
      networkFavorites.remove(page);
    }
  }

  appdata.settings['explore_pages'] = explorePages.toSet().toList();
  appdata.settings['categories'] = categoryPages.toSet().toList();
  appdata.settings['favorites'] = networkFavorites.toSet().toList();

  appdata.saveData();
}

void _addAllPagesWithComicSource(ComicSource source) {
  var explorePages = appdata.settings['explore_pages'];
  var categoryPages = appdata.settings['categories'];
  var networkFavorites = appdata.settings['favorites'];
  var searchPages = appdata.settings['searchSources'];

  if (source.explorePages.isNotEmpty) {
    for (var page in source.explorePages) {
      if (!explorePages.contains(page.title)) {
        explorePages.add(page.title);
      }
    }
  }
  if (source.categoryData != null &&
      !categoryPages.contains(source.categoryData!.key)) {
    categoryPages.add(source.categoryData!.key);
  }
  if (source.favoriteData != null &&
      !networkFavorites.contains(source.favoriteData!.key)) {
    networkFavorites.add(source.favoriteData!.key);
  }
  if (source.searchPageData != null && !searchPages.contains(source.key)) {
    searchPages.add(source.key);
  }

  appdata.settings['explore_pages'] = explorePages.toSet().toList();
  appdata.settings['categories'] = categoryPages.toSet().toList();
  appdata.settings['favorites'] = networkFavorites.toSet().toList();
  appdata.settings['searchSources'] = searchPages.toSet().toList();

  appdata.saveData();
}

class _EditFilePage extends StatefulWidget {
  const _EditFilePage(this.path, this.onExit);

  final String path;

  final void Function() onExit;

  @override
  State<_EditFilePage> createState() => __EditFilePageState();
}

class __EditFilePageState extends State<_EditFilePage> {
  var current = '';
  var original = '';

  @override
  void initState() {
    super.initState();
    // A broken script may not even be valid UTF-8; it must still open.
    current = original = utf8.decode(
      File(widget.path).readAsBytesSync(),
      allowMalformed: true,
    );
  }

  @override
  void dispose() {
    if (current != original) {
      try {
        // Replace in one step, so an interrupted save keeps the old script.
        final temp = File('${widget.path}.tmp');
        temp.writeAsStringSync(current, flush: true);
        temp.renameSync(widget.path);
      } catch (e) {
        Log.error("Edit comic source", e.toString());
      }
    }
    widget.onExit();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: Appbar(title: Text("Edit".tl)),
      body: Column(
        children: [
          Container(height: 0.6, color: context.colorScheme.outlineVariant),
          Expanded(
            child: CodeEditor(
              initialValue: current,
              onChanged: (value) => current = value,
            ),
          ),
        ],
      ),
    );
  }
}

class _CheckUpdatesButton extends StatefulWidget {
  const _CheckUpdatesButton();

  @override
  State<_CheckUpdatesButton> createState() => _CheckUpdatesButtonState();
}

class _CheckUpdatesButtonState extends State<_CheckUpdatesButton> {
  bool isLoading = false;

  void check() async {
    setState(() {
      isLoading = true;
    });
    var count = await ComicSourcePage.checkComicSourceUpdate();
    if (!mounted) return;
    if (count == -1) {
      context.showMessage(message: "Network error".tl);
    } else if (count == 0) {
      context.showMessage(message: "No updates".tl);
    } else {
      showUpdateDialog();
    }
    setState(() {
      isLoading = false;
    });
  }

  void showUpdateDialog() async {
    var text = ComicSourceManager().availableUpdates.entries
        .map((e) {
          return "${ComicSource.find(e.key)?.name ?? e.key}: ${e.value}";
        })
        .join("\n");
    bool doUpdate = false;
    await showDialog(
      context: App.rootContext,
      builder: (context) {
        return ContentDialog(
          title: "Updates".tl,
          content: Text(text).paddingHorizontal(16),
          actions: [
            FilledButton(
              onPressed: () {
                doUpdate = true;
                context.pop();
              },
              child: Text("Update".tl),
            ),
          ],
        );
      },
    );
    if (doUpdate) {
      var loadingController = showLoadingDialog(
        context,
        message: "Updating".tl,
        withProgress: true,
      );
      int current = 0;
      int total = ComicSourceManager().availableUpdates.length;
      final failed = <String>[];
      var shouldUpdate = ComicSourceManager().availableUpdates.keys.toList();
      for (var key in shouldUpdate) {
        var source = ComicSource.find(key);
        try {
          if (source == null) throw StateError("Source $key not found");
          await ComicSourcePage.update(source, false);
        } catch (e) {
          failed.add("${source?.name ?? key}: $e");
        }
        current++;
        loadingController.setProgress(current / total);
      }
      loadingController.close();
      if (failed.isNotEmpty && context.mounted) {
        context.showMessage(message: failed.join("\n"));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return FilledButton.tonalIcon(
      icon: isLoading
          ? SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(Icons.update),
      label: Text("Check updates".tl),
      onPressed: check,
    );
  }
}

class _CallbackSetting extends StatefulWidget {
  const _CallbackSetting({required this.setting, required this.sourceKey});

  final MapEntry<String, Map<String, dynamic>> setting;

  final String sourceKey;

  @override
  State<_CallbackSetting> createState() => _CallbackSettingState();
}

class _CallbackSettingState extends State<_CallbackSetting> {
  String get key => widget.setting.key;

  String get buttonText => widget.setting.value['buttonText'] ?? "Click";

  String get title => widget.setting.value['title'] ?? key;

  bool isLoading = false;

  Future<void> onClick() async {
    var func = widget.setting.value['callback'];
    var result = func([]);
    if (result is Future) {
      setState(() {
        isLoading = true;
      });
      try {
        await result;
      } finally {
        setState(() {
          isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(title.ts(widget.sourceKey)),
      trailing: Button.normal(
        onPressed: onClick,
        isLoading: isLoading,
        child: Text(buttonText.ts(widget.sourceKey)),
      ).fixHeight(32),
    );
  }
}

class _SliverComicSource extends StatefulWidget {
  const _SliverComicSource({
    super.key,
    required this.source,
    required this.edit,
    required this.update,
    required this.delete,
  });

  final ComicSource source;

  final void Function(ComicSource source) edit;
  final void Function(ComicSource source) update;
  final void Function(ComicSource source) delete;

  @override
  State<_SliverComicSource> createState() => _SliverComicSourceState();
}

class _SliverComicSourceState extends State<_SliverComicSource> {
  ComicSource get source => widget.source;

  @override
  Widget build(BuildContext context) {
    var newVersion = ComicSourceManager().availableUpdates[source.key];
    bool hasUpdate =
        newVersion != null && compareSemVer(newVersion, source.version);

    return SliverMainAxisGroup(
      slivers: [
        SliverPadding(padding: const EdgeInsets.only(top: 16)),
        SliverToBoxAdapter(
          child: ListTile(
            title: Row(
              children: [
                Text(source.name, style: ts.s18),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: context.colorScheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    source.version,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                if (hasUpdate)
                  Tooltip(
                    message: newVersion,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: context.colorScheme.primaryContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        "New Version".tl,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  ).paddingLeft(4),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Tooltip(
                  message: "Edit".tl,
                  child: IconButton(
                    onPressed: () => widget.edit(source),
                    icon: const Icon(Icons.edit_note),
                  ),
                ),
                Tooltip(
                  message: "Update".tl,
                  child: IconButton(
                    onPressed: () => widget.update(source),
                    icon: const Icon(Icons.update),
                  ),
                ),
                Tooltip(
                  message: "Delete".tl,
                  child: IconButton(
                    onPressed: () => widget.delete(source),
                    icon: const Icon(Icons.delete),
                  ),
                ),
              ],
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: context.colorScheme.outlineVariant,
                  width: 0.6,
                ),
              ),
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Column(children: buildSourceSettings().toList()),
        ),
        SliverToBoxAdapter(child: Column(children: _buildAccount().toList())),
      ],
    );
  }

  Iterable<Widget> buildSourceSettings() sync* {
    // Try to get dynamic settings first (for getters), fall back to cached settings
    var settingsMap = source.getSettingsDynamic() ?? source.settings;

    if (settingsMap == null) {
      return;
    } else if (source.data['settings'] == null) {
      source.data['settings'] = {};
    }
    for (var item in settingsMap.entries) {
      var key = item.key;
      String type = item.value['type'];
      try {
        if (type == "select") {
          var current = source.data['settings'][key];
          if (current == null) {
            var d = item.value['default'];
            for (var option in item.value['options']) {
              if (option['value'] == d) {
                current = option['text'] ?? option['value'];
                break;
              }
            }
          } else {
            // A script update may drop the saved option; the setting has to
            // stay visible so it can be changed.
            for (var option in item.value['options']) {
              if (option['value'] == current) {
                current = option['text'] ?? current;
                break;
              }
            }
          }
          yield ListTile(
            title: Text((item.value['title'] as String).ts(source.key)),
            trailing: Select(
              current: (current ?? '').toString().ts(source.key),
              values: (item.value['options'] as List)
                  .map<String>(
                    (e) => ((e['text'] ?? e['value']) as String).ts(source.key),
                  )
                  .toList(),
              onTap: (i) {
                source.data['settings'][key] =
                    item.value['options'][i]['value'];
                source.saveData();
                setState(() {});
              },
            ),
          );
        } else if (type == "switch") {
          var current = source.data['settings'][key] ?? item.value['default'];
          yield ListTile(
            title: Text((item.value['title'] as String).ts(source.key)),
            trailing: Switch(
              value: current,
              onChanged: (v) {
                source.data['settings'][key] = v;
                source.saveData();
                setState(() {});
              },
            ),
          );
        } else if (type == "input") {
          var current =
              source.data['settings'][key] ?? item.value['default'] ?? '';
          yield ListTile(
            title: Text((item.value['title'] as String).ts(source.key)),
            subtitle: Text(
              current,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: IconButton(
              icon: const Icon(Icons.edit),
              onPressed: () {
                showInputDialog(
                  context: context,
                  title: (item.value['title'] as String).ts(source.key),
                  initialValue: current,
                  inputValidator: item.value['validator'] == null
                      ? null
                      : RegExp(item.value['validator']),
                  onConfirm: (value) {
                    source.data['settings'][key] = value;
                    source.saveData();
                    setState(() {});
                    return null;
                  },
                );
              },
            ),
          );
        } else if (type == "callback") {
          yield _CallbackSetting(setting: item, sourceKey: source.key);
        }
      } catch (e, s) {
        Log.error("ComicSourcePage", "Failed to build a setting\n$e\n$s");
      }
    }
  }

  final _reLogin = <String, bool>{};

  Iterable<Widget> _buildAccount() sync* {
    if (source.account == null) return;
    final bool logged = source.isLogged;
    if (!logged) {
      yield ListTile(
        title: Text("Log in".tl),
        trailing: const Icon(Icons.arrow_right),
        onTap: () async {
          await context.to(
            () => _LoginPage(config: source.account!, source: source),
          );
          source.saveData();
          setState(() {});
        },
      );
    }
    if (logged) {
      for (var item in source.account!.infoItems) {
        if (item.builder != null) {
          yield item.builder!(context);
        } else {
          yield ListTile(
            title: Text(item.title.tl),
            subtitle: item.data == null ? null : Text(item.data!()),
            onTap: item.onTap,
          );
        }
      }
      if (source.data["account"] is List) {
        bool loading = _reLogin[source.key] == true;
        yield ListTile(
          title: Text("Re-login".tl),
          subtitle: Text("Click if login expired".tl),
          onTap: () async {
            if (_reLogin[source.key] == true) return;
            if (source.data["account"] == null) {
              context.showMessage(message: "No data".tl);
              return;
            }
            setState(() {
              _reLogin[source.key] = true;
            });
            final List account = source.data["account"];
            var res = await source.account!.login!(account[0], account[1]);
            _reLogin[source.key] = false;
            if (!mounted) return;
            if (res.error) {
              context.showMessage(message: res.errorMessage!);
            } else {
              context.showMessage(message: "Success".tl);
            }
            setState(() {});
          },
          trailing: loading
              ? const SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh),
        );
      }
      yield ListTile(
        title: Text("Log out".tl),
        onTap: () {
          source.data["account"] = null;
          try {
            source.account?.logout();
          } catch (e, s) {
            // The script's hook must not keep the account saved.
            Log.error("ComicSourcePage", "Logout failed: $e\n$s");
          }
          // Otherwise requests keep sending the session cookies.
          try {
            SingleInstanceCookieJar.instance?.deleteForSource(source.key);
          } catch (e, s) {
            Log.error("ComicSourcePage", "Could not clear cookies: $e\n$s");
          }
          NetworkCacheManager().clear();
          source.saveData();
          ComicSourceManager().notifyStateChange();
          setState(() {});
        },
        trailing: const Icon(Icons.logout),
      );
    }
  }
}

class _LoginPage extends StatefulWidget {
  const _LoginPage({required this.config, required this.source});

  final AccountConfig config;

  final ComicSource source;

  @override
  State<_LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<_LoginPage> {
  String username = "";
  String password = "";
  bool loading = false;

  final Map<String, String> _cookies = {};

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: const Appbar(title: Text('')),
      body: Center(
        child: Container(
          padding: const EdgeInsets.all(16),
          constraints: const BoxConstraints(maxWidth: 400),
          child: AutofillGroup(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text("Login".tl, style: const TextStyle(fontSize: 24)),
                const SizedBox(height: 32),
                if (widget.config.cookieFields == null)
                  TextField(
                    decoration: InputDecoration(
                      labelText: "Username".tl,
                      border: const OutlineInputBorder(),
                    ),
                    enabled: widget.config.login != null,
                    onChanged: (s) {
                      username = s;
                    },
                    autofillHints: const [AutofillHints.username],
                  ).paddingBottom(16),
                if (widget.config.cookieFields == null)
                  TextField(
                    decoration: InputDecoration(
                      labelText: "Password".tl,
                      border: const OutlineInputBorder(),
                    ),
                    obscureText: true,
                    enabled: widget.config.login != null,
                    onChanged: (s) {
                      password = s;
                    },
                    onSubmitted: (s) => login(),
                    autofillHints: const [AutofillHints.password],
                  ).paddingBottom(16),
                for (var field in widget.config.cookieFields ?? <String>[])
                  TextField(
                    decoration: InputDecoration(
                      labelText: field,
                      border: const OutlineInputBorder(),
                    ),
                    obscureText: true,
                    enabled: widget.config.validateCookies != null,
                    onChanged: (s) {
                      _cookies[field] = s;
                    },
                  ).paddingBottom(16),
                if (widget.config.login == null &&
                    widget.config.cookieFields == null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.error_outline),
                      const SizedBox(width: 8),
                      Text("Login with password is disabled".tl),
                    ],
                  )
                else
                  Button.filled(
                    isLoading: loading,
                    onPressed: login,
                    child: Text("Continue".tl),
                  ),
                const SizedBox(height: 24),
                if (widget.config.loginWebsite != null)
                  TextButton(
                    onPressed: () {
                      if (App.isLinux) {
                        loginWithWebview2();
                      } else {
                        loginWithWebview();
                      }
                    },
                    child: Text("Login with webview".tl),
                  ),
                const SizedBox(height: 8),
                if (widget.config.registerWebsite != null)
                  TextButton(
                    onPressed: () =>
                        launchUrlString(widget.config.registerWebsite!),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.link),
                        const SizedBox(width: 8),
                        Text("Create Account".tl),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void login() {
    // Enter in the password field bypasses the loading button.
    if (loading) return;
    if (widget.config.login != null) {
      if (username.isEmpty || password.isEmpty) {
        showToast(
          message: "Cannot be empty".tl,
          icon: const Icon(Icons.error_outline),
          context: context,
        );
        return;
      }
      setState(() {
        loading = true;
      });
      widget.config.login!(username, password).then((value) {
        if (!mounted) return;
        if (value.error) {
          context.showMessage(message: value.errorMessage!);
          setState(() {
            loading = false;
          });
        } else {
          context.pop();
        }
      });
    } else if (widget.config.validateCookies != null) {
      setState(() {
        loading = true;
      });
      var cookies = widget.config.cookieFields!
          .map((e) => _cookies[e] ?? '')
          .toList();
      widget.config.validateCookies!(cookies).then(
        (value) {
          if (value) {
            widget.source.data['account'] = 'ok';
            widget.source.saveData();
            // Leaving during validation must not pop the page underneath.
            if (mounted) context.pop();
          } else if (mounted) {
            context.showMessage(message: "Invalid cookies".tl);
            setState(() {
              loading = false;
            });
          }
        },
        onError: (Object e) {
          if (!mounted) return;
          context.showMessage(message: e.toString());
          setState(() {
            loading = false;
          });
        },
      );
    }
  }

  void loginWithWebview() async {
    var url = widget.config.loginWebsite!;
    var title = '';
    bool success = false;
    // Navigation and title changes both validate; only the first may finish
    // the login, or the extra pops leave the settings page.
    bool validating = false;

    void validate(InAppWebViewController c) async {
      if (validating || success) return;
      if (widget.config.checkLoginStatus != null &&
          widget.config.checkLoginStatus!(url, title)) {
        validating = true;
        try {
          var cookies = (await c.getCookies(url)) ?? [];
          var localStorageItems = await c.webStorage.localStorage.getItems();
          var mappedLocalStorage = <String, dynamic>{};
          for (var item in localStorageItems) {
            if (item.key != null) {
              mappedLocalStorage[item.key!] = item.value;
            }
          }
          widget.source.data['_localStorage'] = mappedLocalStorage;
          await widget.source.saveData();
          SingleInstanceCookieJar.instance?.saveFromResponse(
            Uri.parse(url),
            cookies,
            sourceKey: widget.source.key,
          );
          success = true;
        } finally {
          validating = false;
        }
        widget.config.onLoginWithWebviewSuccess?.call();
        App.mainNavigatorKey?.currentContext?.pop();
      }
    }

    await context.to(
      () => AppWebview(
        initialUrl: widget.config.loginWebsite!,
        onNavigation: (u, c) {
          url = u;
          validate(c);
          return false;
        },
        onTitleChange: (t, c) {
          title = t;
          validate(c);
        },
      ),
    );
    if (success && mounted) {
      widget.source.data['account'] = 'ok';
      widget.source.saveData();
      context.pop();
    }
  }

  // for linux
  void loginWithWebview2() async {
    if (!await DesktopWebview.isAvailable()) {
      if (mounted) {
        context.showMessage(message: "Webview is not available".tl);
      }
      return;
    }

    var url = widget.config.loginWebsite!;
    var title = '';
    bool success = false;
    bool closed = false;
    bool validating = false;

    void onClose() {
      if (closed) return;
      closed = true;
      if (success && mounted) {
        widget.source.data['account'] = 'ok';
        widget.source.saveData();
        context.pop();
      }
    }

    void validate(DesktopWebview webview) async {
      if (validating || success) return;
      validating = true;
      try {
        if (widget.config.checkLoginStatus != null &&
            widget.config.checkLoginStatus!(url, title)) {
          var cookiesMap = await webview.getCookies(url);
          var cookies = <io.Cookie>[];
          cookiesMap.forEach((key, value) {
            final cookie = tryCreateCookie(key, value);
            if (cookie != null) cookies.add(cookie);
          });
          SingleInstanceCookieJar.instance?.saveFromResponse(
            Uri.parse(url),
            cookies,
            sourceKey: widget.source.key,
          );
          var localStorageJson = await webview.evaluateJavascript(
            "JSON.stringify(window.localStorage);",
          );
          var localStorage = <String, dynamic>{};
          try {
            var decoded = jsonDecode(localStorageJson ?? '');
            if (decoded is Map<String, dynamic>) {
              localStorage = decoded;
            }
          } catch (e) {
            Log.error(
              "ComicSourcePage",
              "Failed to parse localStorage JSON\n$e",
            );
          }
          widget.source.data['_localStorage'] = localStorage;
          await widget.source.saveData();
          success = true;
          widget.config.onLoginWithWebviewSuccess?.call();
          webview.close();
          onClose();
        }
      } finally {
        validating = false;
      }
    }

    var webview = DesktopWebview(
      initialUrl: widget.config.loginWebsite!,
      onTitleChange: (t, webview) {
        title = t;
        validate(webview);
      },
      onNavigation: (u, webview) {
        url = u;
        validate(webview);
      },
      onClose: onClose,
    );

    webview.open();
  }
}
