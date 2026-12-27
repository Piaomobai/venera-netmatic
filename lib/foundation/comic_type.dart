import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';

class ComicType {
  final int value;

  const ComicType(this.value);

  @override
  bool operator ==(Object other) => other is ComicType && other.value == value;

  @override
  int get hashCode => value.hashCode;

  String get sourceKey {
    if (this == local) {
      return "local";
    } else {
      // A comic can be restored from a NAS (or an older backup) before its
      // source script has been installed on this device.  Keep the type
      // addressable instead of throwing from the non-null assertion; callers
      // that need source functionality can still check [comicSource].
      return comicSource?.key ?? "$_unknownPrefix$value";
    }
  }

  ComicSource? get comicSource {
    if (this == local) {
      return null;
    } else {
      return ComicSource.fromIntKey(value);
    }
  }

  static const local = ComicType(0);

  /// Also takes the placeholder that [sourceKey] gives while the source is not
  /// installed, so the comic can still be found.
  factory ComicType.fromKey(String key) {
    if (key == "local") return local;
    final value = key.startsWith(_unknownPrefix)
        ? int.tryParse(key.substring(_unknownPrefix.length))
        : null;
    return ComicType(value ?? key.hashCode);
  }

  static const _unknownPrefix = "Unknown:";
}
