import 'package:flutter/material.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/utils/multi_tag_search.dart';
import 'package:venera_netmatic/utils/opencc.dart';
import 'package:venera_netmatic/utils/tags_translation.dart';
import 'package:venera_netmatic/utils/translations.dart';

/// 多标签模糊线上搜索：本地扩展同义词/繁简/标签对照后，向各漫画源发起搜索，
/// 合并去重并在本地校验所有标签。
class MultiTagSearchPage extends StatefulWidget {
  const MultiTagSearchPage({super.key, this.initialText});

  final String? initialText;

  @override
  State<MultiTagSearchPage> createState() => _MultiTagSearchPageState();
}

class _MultiTagSearchPageState extends State<MultiTagSearchPage> {
  late final TextEditingController input;

  late List<ComicSource> availableSources;

  late Set<String> enabledSources;

  MultiTagQueryExpander? _expander;

  MultiTagSearchRunner? runner;

  List<MultiTagTermGroup> previewGroups = [];

  bool get fuzzy => appdata.settings['multiTagSearchFuzzy'] != false;

  int get maxQueries =>
      ((appdata.settings['multiTagSearchMaxQueries'] as num?) ?? 4)
          .toInt()
          .clamp(1, 8);

  int get pages => ((appdata.settings['multiTagSearchPages'] as num?) ?? 1)
      .toInt()
      .clamp(1, 3);

  String get customSynonyms =>
      (appdata.settings['multiTagSearchSynonyms'] as String?) ?? '';

  @override
  void initState() {
    super.initState();
    input = TextEditingController(text: widget.initialText?.trim() ?? '');
    var all = ComicSource.all()
        .where((e) => e.searchPageData != null)
        .map((e) => e.key)
        .toSet();
    var settings = (appdata.settings['searchSources'] as List?) ?? const [];
    availableSources = [
      for (var key in settings)
        if (all.contains(key)) ComicSource.find(key)!,
    ];
    enabledSources = availableSources.map((e) => e.key).toSet();
    updatePreview();
  }

  @override
  void dispose() {
    runner?.cancel();
    input.dispose();
    super.dispose();
  }

  MultiTagQueryExpander get expander {
    return _expander ??= MultiTagQueryExpander(
      toSimplified: OpenCC.traditionalToSimplified,
      toTraditional: OpenCC.simplifiedToTraditional,
      tagData: {
        'female': TagsTranslation.femaleTags,
        'male': TagsTranslation.maleTags,
        'mixed': TagsTranslation.mixedTags,
        'other': TagsTranslation.otherTags,
        'language': TagsTranslation.languageTranslations,
        'parody': TagsTranslation.parodyTags,
        'character': TagsTranslation.characterTranslations,
        'cosplayer': TagsTranslation.cosplayerTags,
        'artist': TagsTranslation.artistTags,
        'group': TagsTranslation.groupTags,
      },
      synonyms: [
        ...parseCustomSynonyms(customSynonyms),
        ...kBuiltinSearchSynonyms,
      ],
      enableFuzzy: fuzzy,
    );
  }

  void updatePreview() {
    previewGroups = expander.expandAll(splitMultiTagInput(input.text));
  }

  void search() {
    updatePreview();
    var groups = previewGroups;
    if (groups.where((g) => !g.excluded).isEmpty) {
      showToast(message: "Please enter at least one tag".tl, context: context);
      return;
    }
    var sources = availableSources
        .where((e) => enabledSources.contains(e.key))
        .map(MultiTagSourceAdapter.fromComicSource)
        .toList();
    if (sources.isEmpty) {
      showToast(message: "No Search Sources".tl, context: context);
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    runner?.cancel();
    var current = MultiTagSearchRunner(
      sources: sources,
      groups: groups,
      normalize: expander.normalize,
      options: MultiTagSearchOptions(
        maxQueriesPerTerm: maxQueries,
        pagesPerQuery: pages,
      ),
    );
    setState(() {
      runner = current;
    });
    current
        .run(
          onUpdate: () {
            if (mounted && runner == current) setState(() {});
          },
        )
        .then((_) {
          if (mounted && runner == current) setState(() {});
        });
  }

  void setSetting(String key, Object value) {
    appdata.settings[key] = value;
    appdata.saveData();
    _expander = null;
    setState(updatePreview);
  }

  void editSynonyms() {
    var controller = TextEditingController(text: customSynonyms);
    showDialog(
      context: context,
      builder: (context) {
        return ContentDialog(
          title: "Custom Synonyms".tl,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                "One group per line, separated by commas. Example: 连裤袜, 连裤丝袜, pantyhose"
                    .tl,
                style: ts.s12,
              ).paddingBottom(8),
              TextField(
                controller: controller,
                minLines: 5,
                maxLines: 12,
                decoration: const InputDecoration(border: OutlineInputBorder()),
              ),
            ],
          ).paddingHorizontal(16),
          actions: [
            FilledButton(
              onPressed: () {
                setSetting('multiTagSearchSynonyms', controller.text);
                context.pop();
              },
              child: Text("Save".tl),
            ),
          ],
        );
      },
    ).then((_) => controller.dispose());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SmoothCustomScrollView(
        slivers: [
          SliverAppbar(
            title: Text("Multi-tag Fuzzy Search".tl),
            actions: [
              Tooltip(
                message: "Custom Synonyms".tl,
                child: IconButton(
                  icon: const Icon(Icons.edit_note),
                  onPressed: editSynonyms,
                ),
              ),
            ],
          ),
          SliverToBoxAdapter(child: buildInput()),
          SliverToBoxAdapter(child: buildPreview()),
          SliverToBoxAdapter(child: buildOptions()),
          ...buildResults(),
          SliverPadding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(context).padding.bottom + 16,
            ),
          ),
        ],
      ),
    );
  }

  Widget buildInput() {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: input,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(updatePreview),
            onSubmitted: (_) => search(),
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              isDense: true,
              hintText:
                  "Enter tags separated by spaces, prefix - to exclude".tl,
            ),
          ),
        ),
        const SizedBox(width: 8),
        FilledButton.icon(
          onPressed: search,
          icon: const Icon(Icons.search),
          label: Text("Search".tl),
        ),
      ],
    ).paddingHorizontal(16).paddingVertical(8);
  }

  Widget buildPreview() {
    if (previewGroups.isEmpty) {
      return const SizedBox();
    }
    return ExpansionTile(
      title: Text("Expanded keywords".tl),
      subtitle: Text(
        previewGroups
            .map((g) => g.excluded ? '-${g.input}' : g.input)
            .join(' + '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      childrenPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var (i, g) in previewGroups.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  g.excluded
                      ? "${"Exclude".tl}: ${g.input}"
                      : i == 0 || previewGroups.take(i).every((e) => e.excluded)
                      ? "${"Primary".tl}: ${g.input}"
                      : "${"Filter".tl}: ${g.input}",
                  style: ts.s14.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (var v in g.variants)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: v.kind == MultiTagVariantKind.fuzzy
                              ? context.colorScheme.tertiaryContainer
                              : context.colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          v.tagRef != null ? v.tagRef.toString() : v.text,
                          style: ts.s12,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        Text(
          "The first tag is searched online with its expansions; other tags are checked locally against the tags and titles in the results."
              .tl,
          style: ts.s12.copyWith(color: context.colorScheme.outline),
        ).paddingBottom(8),
      ],
    );
  }

  Widget buildOptions() {
    return ExpansionTile(
      title: Text("Search Options".tl),
      subtitle: Text(
        "${enabledSources.length}/${availableSources.length} · ${"Queries per tag".tl} $maxQueries · ${"Pages".tl} $pages",
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      childrenPadding: const EdgeInsets.symmetric(horizontal: 16),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text("Fuzzy matching".tl),
          subtitle: Text("Also search tags that contain the keyword".tl),
          value: fuzzy,
          onChanged: (v) => setSetting('multiTagSearchFuzzy', v),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text("Queries per tag".tl),
          subtitle: Text(
            "More queries find more results but may be rate limited".tl,
          ),
          trailing: DropdownButton<int>(
            value: maxQueries,
            items: [
              for (var i = 1; i <= 8; i++)
                DropdownMenuItem(value: i, child: Text('$i')),
            ],
            onChanged: (v) {
              if (v != null) setSetting('multiTagSearchMaxQueries', v);
            },
          ),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text("Pages".tl),
          trailing: DropdownButton<int>(
            value: pages,
            items: [
              for (var i = 1; i <= 3; i++)
                DropdownMenuItem(value: i, child: Text('$i')),
            ],
            onChanged: (v) {
              if (v != null) setSetting('multiTagSearchPages', v);
            },
          ),
        ),
        Text("Search in".tl, style: ts.s14).paddingVertical(4),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var s in availableSources)
              OptionChip(
                text: s.name,
                isSelected: enabledSources.contains(s.key),
                onTap: () {
                  setState(() {
                    if (!enabledSources.remove(s.key)) {
                      enabledSources.add(s.key);
                    }
                  });
                },
              ),
          ],
        ).paddingBottom(12),
      ],
    );
  }

  Iterable<Widget> buildResults() sync* {
    var r = runner;
    if (r == null) return;
    var total = r.totalRequests;
    var finished = r.finishedRequests;
    var running = r.statuses.values.any(
      (s) =>
          s.state == MultiTagSourceState.loading ||
          s.state == MultiTagSourceState.waiting,
    );
    var results = r.results;
    yield SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (running)
            LinearProgressIndicator(
              value: total == 0 ? null : finished / total,
            ).paddingBottom(8),
          Text(
            running
                ? "Searching: @a/@b requests".tlParams({
                    'a': finished,
                    'b': total,
                  })
                : "@n results".tlParams({'n': results.length}),
            style: ts.s14,
          ).paddingBottom(4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [for (var s in r.statuses.values) buildSourceStatus(s)],
          ),
        ],
      ).paddingHorizontal(16).paddingVertical(8),
    );
    if (results.isEmpty && !running) {
      var skipped = r.statuses.values.fold(
        0,
        (a, b) => a + b.unverifiedSkipped,
      );
      yield SliverToBoxAdapter(
        child: Column(
          children: [
            Icon(
              Icons.search_off,
              size: 48,
              color: context.colorScheme.outline,
            ),
            const SizedBox(height: 8),
            Text(
              "No comics match all tags".tl,
              style: ts.s16,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              skipped > 0
                  ? "@n results were skipped because the source list does not include tags"
                        .tlParams({'n': skipped})
                  : "Try fewer tags, enable fuzzy matching or add synonyms".tl,
              style: ts.s12.copyWith(color: context.colorScheme.outline),
              textAlign: TextAlign.center,
            ),
          ],
        ).paddingAll(24),
      );
      return;
    }
    yield SliverGridComics(
      comics: results.map((e) => e.comic).toList(),
      badgeBuilder: (c) => ComicSource.find(c.sourceKey)?.name,
    );
  }

  Widget buildSourceStatus(MultiTagSourceStatus s) {
    var (icon, color) = switch (s.state) {
      MultiTagSourceState.waiting => (
        Icons.schedule,
        context.colorScheme.outline,
      ),
      MultiTagSourceState.loading => (Icons.sync, context.colorScheme.primary),
      MultiTagSourceState.done => (
        Icons.check_circle_outline,
        context.colorScheme.primary,
      ),
      MultiTagSourceState.error => (
        Icons.error_outline,
        context.colorScheme.error,
      ),
    };
    var error = s.errors.firstOrNull;
    if (error != null && error.startsWith("CloudflareException")) {
      error = "Cloudflare verification required".tl;
    }
    return Tooltip(
      message: error ?? '',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          border: Border.all(color: context.colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 4),
            Text("${s.source.name} ${s.matchedResults}", style: ts.s12),
          ],
        ),
      ),
    );
  }
}
