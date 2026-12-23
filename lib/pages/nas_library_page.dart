import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/image_provider/nas_cover_image.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/nas/nas_connection.dart';
import 'package:venera_netmatic/foundation/nas/nas_library.dart';
import 'package:venera_netmatic/foundation/nas/nas_manager.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/pages/reader/reader.dart';
import 'package:venera_netmatic/pages/nas_sync_progress.dart';
import 'package:venera_netmatic/pages/settings/settings_page.dart';
import 'package:venera_netmatic/utils/tags_translation.dart';
import 'package:venera_netmatic/utils/translations.dart';
import 'package:venera_netmatic/foundation/nas/nas_error_text.dart';

/// A browser for comics previously synchronized to a NAS, with optional local
/// import for offline reading.
class NasLibraryPage extends StatefulWidget {
  const NasLibraryPage({super.key});

  @override
  State<NasLibraryPage> createState() => _NasLibraryPageState();
}

class _NasLibraryPageState extends State<NasLibraryPage> {
  final _manager = NasManager.instance;
  List<_NasEntry> _comics = const [];
  String? _connectionId;
  String _query = '';
  bool _loading = false;
  Object? _error;

  NasConnection? get _connection => _manager.find(_connectionId);

  @override
  void initState() {
    super.initState();
    _manager.addListener(_onConnectionsChanged);
    _selectInitialConnection();
    _refresh();
  }

  @override
  void dispose() {
    _manager.removeListener(_onConnectionsChanged);
    super.dispose();
  }

  void _onConnectionsChanged() {
    final current = _connection;
    if (current == null) {
      _selectInitialConnection();
      _refresh();
    } else if (mounted) {
      setState(() {});
    }
  }

  void _selectInitialConnection() {
    final connections = _manager.connections;
    if (connections.isEmpty) {
      _connectionId = null;
      return;
    }
    _connectionId =
        _manager.find(_manager.defaultConnectionId)?.id ?? connections.first.id;
  }

  Future<void> _refresh() async {
    final connection = _connection;
    if (connection == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = null;
          _comics = const [];
        });
      }
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final comics = await NasLibraryService(connection).loadComics();
      // Older builds persisted only the source hash.  The NAS index has the
      // original key (or, for legacy indexes, the source folder), so use a
      // metadata refresh to repair those local rows without forcing the user
      // to download the comic again.
      for (final comic in comics) {
        LocalManager().setOriginalSourceKey(
          comic.id,
          comic.comicType,
          comic.resolvedSourceKey,
        );
      }
      final service = NasLibraryService(connection);
      final entries = [
        for (final comic in comics) _NasEntry(comic, service),
      ];
      if (mounted) setState(() => _comics = entries);
    } on NasIndexMissingError {
      // Nothing was synchronized to this NAS yet: an empty library.
      if (mounted) setState(() => _comics = const []);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openConnections() async {
    await context.to(() => const NasSettingsView());
    if (mounted) {
      _selectInitialConnection();
      await _refresh();
    }
  }

  Future<void> _fullSync() async {
    final connection = _connection;
    if (connection == null || _manager.isSyncing) return;
    try {
      final result = await _manager.syncAll(connection.id);
      if (mounted) {
        context.showMessage(
          message: 'NAS sync complete: @a uploaded, @b unchanged.'.tlParams({
            'a': result.uploadedFiles.toString(),
            'b': result.skippedFiles.toString(),
          }),
        );
        await _refresh();
      }
    } catch (e, s) {
      Log.error('NAS', 'NAS full sync failed: $e', s);
      if (mounted) {
        context.showMessage(
          message: 'NAS sync failed: @a'.tlParams({'a': nasErrorText(e)}),
        );
      }
    }
  }

  List<_NasEntry> get _visible {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return _comics;
    return _comics.where((entry) {
      final comic = entry.comic;
      return comic.title.toLowerCase().contains(query) ||
          comic.subtitle.toLowerCase().contains(query) ||
          comic.directory.toLowerCase().contains(query) ||
          comic.tags.any((tag) => tag.toLowerCase().contains(query));
    }).toList();
  }

  void _openDetail(_NasEntry entry, [int? heroID]) {
    context.to(
      () => NasComicDetailPage(
        comic: entry.comic,
        service: entry.service,
        heroID: heroID,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final connections = _manager.connections;
    final connection = _connection;
    final visible = _visible;
    return Scaffold(
      body: SmoothCustomScrollView(
        slivers: [
          SliverAppbar(
            title: Text('NAS Library'.tl),
            actions: [
              Button.icon(
                key: const Key('nas-library-full-sync'),
                tooltip: 'Full sync'.tl,
                icon: const Icon(Icons.cloud_sync_outlined),
                isLoading: _manager.isSyncing,
                onPressed: _fullSync,
              ),
              Button.icon(
                key: const Key('nas-library-refresh'),
                tooltip: 'Refresh'.tl,
                icon: const Icon(Icons.refresh),
                isLoading: _loading,
                onPressed: _refresh,
              ),
              Button.icon(
                key: const Key('nas-library-connections'),
                tooltip: 'Manage NAS connections'.tl,
                icon: const Icon(Icons.settings),
                onPressed: _openConnections,
              ),
            ],
          ),
          if (connections.isEmpty)
            _message(
              icon: Icons.cloud_off_outlined,
              title: 'No NAS connections yet'.tl,
              action: Button.filled(
                onPressed: _openConnections,
                child: Text('Add NAS connection'.tl),
              ),
            )
          else ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final item in connections)
                      OptionChip(
                        text:
                            '${item.name} · ${item.protocol.name.toUpperCase()}',
                        isSelected: item.id == connection?.id,
                        onTap: () {
                          if (item.id == _connectionId) return;
                          setState(() => _connectionId = item.id);
                          _refresh();
                        },
                      ),
                  ],
                ),
              ),
            ),
            if (_manager.isSyncing && _manager.progress != null)
              SliverToBoxAdapter(
                child: NasSyncProgressPanel(progress: _manager.progress!),
              ),
            if (_comics.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: TextField(
                    key: const Key('nas-library-search'),
                    onChanged: (value) => setState(() => _query = value),
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      isDense: true,
                      prefixIcon: const Icon(Icons.search),
                      hintText: 'Search'.tl,
                    ),
                  ),
                ),
              ),
            if (_loading)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              _message(
                icon: Icons.error_outline,
                title: 'Could not load the NAS library'.tl,
                detail: nasErrorText(_error!),
                action: Button.outlined(
                  onPressed: _refresh,
                  child: Text('Retry'.tl),
                ),
              )
            else if (_comics.isEmpty)
              _message(
                icon: Icons.collections_bookmark_outlined,
                title: 'No synchronized comics on this NAS'.tl,
                detail:
                    'Sync your local library to this NAS, then refresh this page.'
                        .tl,
              )
            else if (visible.isEmpty)
              _message(
                icon: Icons.search_off,
                title: 'Nothing matches this search'.tl,
              )
            else
              // The same grid as everywhere else, so the comic display mode
              // and tile size settings apply here too.
              SliverGridComics(
                comics: visible,
                showDefaultMenu: false,
                imageBuilder: (comic) => (comic as _NasEntry).image,
                onTap: (comic, heroID) =>
                    _openDetail(comic as _NasEntry, heroID),
                menuBuilder: (comic) {
                  final entry = comic as _NasEntry;
                  return [
                    MenuEntry(
                      icon: Icons.chrome_reader_mode_outlined,
                      text: 'Details'.tl,
                      onClick: () => _openDetail(entry),
                    ),
                    MenuEntry(
                      icon: Icons.menu_book_outlined,
                      text: 'Read from NAS'.tl,
                      onClick: () => context.toRoot(
                        () => NasComicReaderPage(
                          comic: entry.comic,
                          service: entry.service,
                        ),
                      ),
                    ),
                    MenuEntry(
                      icon: Icons.copy,
                      text: 'Copy Title'.tl,
                      onClick: () {
                        Clipboard.setData(ClipboardData(text: entry.title));
                        context.showMessage(message: 'Title copied'.tl);
                      },
                    ),
                  ];
                },
              ),
            const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
          ],
        ],
      ),
    );
  }

  /// Empty and error states, laid out like those of the other library pages.
  Widget _message({
    required IconData icon,
    required String title,
    String? detail,
    Widget? action,
  }) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 48, 16, 16),
      child: Column(
        children: [
          Icon(icon, size: 64, color: context.colorScheme.outline),
          const SizedBox(height: 16),
          Text(title, style: ts.s16, textAlign: TextAlign.center),
          if (detail != null) ...[
            const SizedBox(height: 8),
            SelectableText(detail, style: ts.s12, textAlign: TextAlign.center),
          ],
          if (action != null) ...[const SizedBox(height: 24), action],
        ],
      ),
    ),
  );
}

/// A NAS comic in the shape the app's comic grid takes.
class _NasEntry extends Comic {
  _NasEntry(this.comic, this.service)
    : super(
        comic.title,
        '',
        service.historyId(comic),
        comic.subtitle,
        comic.tags,
        '',
        comic.resolvedSourceKey,
        null,
        null,
      );

  final NasLibraryComic comic;
  final NasLibraryService service;

  ImageProvider? get image =>
      comic.cover.isEmpty ? null : NasCoverImageProvider(comic, service);
}

class NasComicDetailPage extends StatefulWidget {
  const NasComicDetailPage({
    required this.comic,
    required this.service,
    this.heroID,
    super.key,
  });

  final NasLibraryComic comic;
  final NasLibraryService service;
  final int? heroID;

  @override
  State<NasComicDetailPage> createState() => _NasComicDetailPageState();
}

class _NasComicDetailPageState extends State<NasComicDetailPage> {
  bool _downloading = false;
  int _downloadedFiles = 0;
  int _totalFiles = 0;
  String? _downloadPath;

  Future<void> _downloadToLocal() async {
    if (_downloading) return;
    setState(() {
      _downloading = true;
      _downloadedFiles = 0;
      _totalFiles = 0;
      _downloadPath = null;
    });
    try {
      await widget.service.downloadComic(
        widget.comic,
        onProgress: (completed, total, path) {
          if (!mounted) return;
          setState(() {
            _downloadedFiles = completed;
            _totalFiles = total;
            _downloadPath = path;
          });
        },
      );
      if (mounted) {
        context.showMessage(
          message: widget.service.lastDownloadVerified
              ? 'Comic downloaded locally'.tl
              : 'Downloaded without verification (legacy NAS library)'.tl,
        );
      }
    } catch (error, stack) {
      Log.error('NAS', 'Failed to download comic from NAS: $error', stack);
      if (mounted) {
        context.showMessage(
          message: 'NAS download failed: @a'.tlParams({
            'a': nasErrorText(error),
          }),
        );
      }
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final comic = widget.comic;
    final service = widget.service;
    final chapterCount = comic.chapters?.length ?? 0;
    final storedChapters = comic.downloadedChapters.length;
    final local = service.localCopy(comic);
    final isCloudSynced =
        local != null &&
        comic.revision != null &&
        local.downloadedChapters.toSet().containsAll(
          comic.downloadedChapters,
        ) &&
        NasManager.instance.isComicSynced(
          service.connection.id,
          local,
          revision: comic.revision,
        );
    final syncedAt = isCloudSynced
        ? NasManager.instance.lastSyncedAt(service.connection.id, local)
        : null;
    final sourceName = ComicSource.find(comic.resolvedSourceKey)?.name;
    return Scaffold(
      body: SmoothCustomScrollView(
        slivers: [
          // The title is right below, beside the cover.
          const SliverAppbar(title: SizedBox.shrink()),
          SliverToBoxAdapter(child: _header(sourceName)),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonal(
                          key: const Key('nas-comic-download-local'),
                          onPressed: _downloading ? null : _downloadToLocal,
                          child: Text(
                            'Download to local'.tl,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: FilledButton(
                          key: const Key('nas-comic-read'),
                          onPressed: () => context.toRoot(
                            () => NasComicReaderPage(
                              comic: comic,
                              service: service,
                            ),
                          ),
                          child: Text(
                            'Read from NAS'.tl,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_downloading)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    LinearProgressIndicator(
                      value: _totalFiles > 0
                          ? _downloadedFiles / _totalFiles
                          : null,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _totalFiles > 0
                          ? '@a/@b files · @c'.tlParams({
                              'a': _downloadedFiles.toString(),
                              'b': _totalFiles.toString(),
                              'c': _downloadPath ?? '',
                            })
                          : 'Preparing NAS download'.tl,
                      style: ts.s12,
                    ),
                  ],
                ),
              ),
            ),
          if (syncedAt != null)
            SliverToBoxAdapter(
              child: ListTile(
                leading: Icon(
                  Icons.cloud_done,
                  color: context.colorScheme.primary,
                ),
                title: Text('Last synced'.tl),
                subtitle: Text(
                  '${MaterialLocalizations.of(context).formatMediumDate(syncedAt)} '
                  '${TimeOfDay.fromDateTime(syncedAt).format(context)}',
                ),
              ),
            ),
          const SliverToBoxAdapter(child: Divider()),
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(title: Text('Information'.tl)),
                ..._tagRows(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    comic.hasChapters
                        ? '@a/@b chapters on NAS'.tlParams({
                            'a': storedChapters.toString(),
                            'b': chapterCount.toString(),
                          })
                        : 'Single file comic'.tl,
                    style: ts.s14,
                  ),
                ),
              ],
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.only(bottom: context.padding.bottom + 32),
          ),
        ],
      ),
    );
  }

  /// Cover beside the title, as on the comic details page.
  Widget _header(String? sourceName) {
    final comic = widget.comic;
    Widget cover = Container(
      height: 144,
      width: 144 * 0.72,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: context.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: context.colorScheme.outlineVariant,
            blurRadius: 1,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: comic.cover.isEmpty
          ? const Icon(Icons.menu_book_outlined, size: 42)
          : AnimatedImage(
              image: NasCoverImageProvider(comic, widget.service),
              width: double.infinity,
              height: double.infinity,
              fit: BoxFit.cover,
            ),
    );
    if (widget.heroID != null) {
      cover = Hero(tag: 'cover${widget.heroID}', child: cover);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          cover,
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(comic.title, style: ts.s18),
                if (comic.subtitle.isNotEmpty)
                  SelectableText(
                    comic.subtitle,
                    style: ts.s14,
                  ).paddingVertical(4),
                if (sourceName != null) Text(sourceName, style: ts.s12),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Tags grouped by namespace; `namespace:tag` is how they are stored.
  List<Widget> _tagRows() {
    final groups = <String, List<String>>{};
    for (final tag in widget.comic.tags) {
      final colon = tag.indexOf(':');
      final namespace = colon > 0 ? tag.substring(0, colon) : '';
      groups
          .putIfAbsent(namespace, () => [])
          .add(colon > 0 ? tag.substring(colon + 1) : tag);
    }
    final translate =
        App.locale.languageCode == 'zh' &&
        (ComicSource.find(
              widget.comic.resolvedSourceKey,
            )?.enableTagsTranslate ??
            false);
    const colors = [
      Colors.blue,
      Colors.cyan,
      Colors.red,
      Colors.pink,
      Colors.purple,
      Colors.indigo,
      Colors.teal,
    ];

    Widget chip(String text, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text),
    );

    var index = 0;
    return [
      for (final entry in groups.entries)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (entry.key.isNotEmpty)
              chip(
                entry.key.ts(widget.comic.resolvedSourceKey),
                context.useBackgroundColor(colors[index++ % colors.length]),
              ),
            for (final tag in entry.value)
              chip(
                translate
                    ? TagsTranslation.translationTagWithNamespace(
                        tag,
                        entry.key.toLowerCase(),
                      )
                    : tag,
                context.colorScheme.surfaceContainerLow,
              ),
          ],
        ).paddingHorizontal(16).paddingBottom(8),
    ];
  }
}

class NasComicReaderPage extends StatefulWidget {
  const NasComicReaderPage({
    required this.comic,
    required this.service,
    super.key,
  });

  final NasLibraryComic comic;
  final NasLibraryService service;

  @override
  State<NasComicReaderPage> createState() => _NasComicReaderPageState();
}

class _NasComicReaderPageState extends State<NasComicReaderPage> {
  late final NasLibrarySession _session;

  @override
  void initState() {
    super.initState();
    _session = widget.service.openSession();
  }

  @override
  Widget build(BuildContext context) {
    final comic = widget.comic;
    final type = comic.comicType;
    final id = widget.service.historyId(comic);
    final history = HistoryManager().find(id, type);
    final firstChapter = _firstDownloadedChapter(comic);
    final hasValidHistoryEp = history != null && history.ep >= 1;
    return Reader(
      type: type,
      cid: id,
      name: comic.title,
      chapters: comic.chapters,
      history:
          history ?? (History.fromModel(model: comic, ep: 0, page: 0)..id = id),
      initialChapter: hasValidHistoryEp ? history.ep : firstChapter.$1,
      initialChapterGroup: hasValidHistoryEp ? history.group : firstChapter.$2,
      initialPage: hasValidHistoryEp ? history.page : null,
      author: comic.subtitle,
      tags: comic.tags,
      externalImageListLoader: (chapterId) =>
          _session.imagePaths(comic, chapterId: chapterId),
      externalImageBytesLoader: (imageKey) async {
        final bytes = await _session.readComicFile(comic, imageKey);
        if (bytes == null || bytes.isEmpty) {
          throw StateError('NAS image not found: $imageKey');
        }
        return bytes;
      },
      externalImageCacheKey:
          '${widget.service.connection.id}:${comic.directory}',
      onExternalReaderDispose: _session.close,
    );
  }

  (int?, int?) _firstDownloadedChapter(NasLibraryComic comic) {
    final chapters = comic.chapters;
    if (chapters == null || comic.downloadedChapters.isEmpty) {
      return (null, null);
    }
    if (!chapters.isGrouped) {
      final ids = chapters.allChapters.keys.toList();
      final index = ids.indexWhere(comic.downloadedChapters.contains);
      return (index < 0 ? null : index + 1, null);
    }
    for (var groupIndex = 0; groupIndex < chapters.groupCount; groupIndex++) {
      final ids = chapters.getGroupByIndex(groupIndex).keys.toList();
      final chapterIndex = ids.indexWhere(comic.downloadedChapters.contains);
      if (chapterIndex >= 0) return (chapterIndex + 1, groupIndex + 1);
    }
    return (null, null);
  }
}
