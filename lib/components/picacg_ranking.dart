import 'package:flutter/widgets.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/picacg_ranking_likes.dart';
import 'package:visibility_detector/visibility_detector.dart';

/// Opt in at the two leaderboard entry points. A normal Picacg list can have
/// exactly the same description, so the text alone must never trigger a fetch.
class PicacgRanking extends InheritedWidget {
  const PicacgRanking({super.key, required this.likes, required super.child});

  final PicacgRankingLikes likes;

  static Widget wrap(String sourceKey, String page, Widget child) {
    if (sourceKey != 'picacg' ||
        !const {'Picacg H24', 'Picacg D7', 'Picacg D30'}.contains(page)) {
      return child;
    }
    final source = ComicSource.find(sourceKey);
    if (source == null) return child;
    return PicacgRanking(
      likes: PicacgRankingLikes.forSource(source),
      child: child,
    );
  }

  static final _likesText = RegExp(r'^(?:\d+|undefined|null) likes$');

  static Widget card(
    BuildContext context,
    Comic comic,
    Widget Function(String? description) builder,
  ) {
    final scope = comic.sourceKey == 'picacg'
        ? context.dependOnInheritedWidgetOfExactType<PicacgRanking>()
        : null;
    if (scope == null || !_likesText.hasMatch(comic.description)) {
      return builder(comic.description);
    }
    return _RankingTile(
      key: ValueKey((scope.likes, comic.id)),
      likes: scope.likes,
      id: comic.id,
      builder: builder,
    );
  }

  @override
  bool updateShouldNotify(PicacgRanking oldWidget) => likes != oldWidget.likes;
}

class _RankingTile extends StatefulWidget {
  const _RankingTile({
    required super.key,
    required this.likes,
    required this.id,
    required this.builder,
  });

  final PicacgRankingLikes likes;
  final String id;
  final Widget Function(String? description) builder;

  @override
  State<_RankingTile> createState() => _RankingTileState();
}

class _RankingTileState extends State<_RankingTile> {
  final _detector = UniqueKey();
  VoidCallback? _unsubscribe;
  int? _count;
  bool _visible = false;
  bool _active = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _active =
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    _update();
  }

  void _update() {
    if (!_visible || !_active) {
      _unsubscribe?.call();
      _unsubscribe = null;
      return;
    }
    _unsubscribe ??= widget.likes.watch(widget.id, (count) {
      if (mounted && count != _count) setState(() => _count = count);
    });
  }

  void _onVisibility(VisibilityInfo info) {
    if (!mounted) return;
    _visible = info.visibleFraction > 0;
    _update();
  }

  @override
  void dispose() {
    _unsubscribe?.call();
    VisibilityDetectorController.instance.forget(_detector);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => VisibilityDetector(
    key: _detector,
    onVisibilityChanged: _onVisibility,
    child: widget.builder(_count == null ? null : '$_count likes'),
  );
}
