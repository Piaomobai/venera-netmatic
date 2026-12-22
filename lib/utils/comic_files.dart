/// Rules for the files inside a comic folder or archive: which of them are
/// pages, and in which order they are read.
library;

const comicImageExtensions = {
  'jpg',
  'jpeg',
  'jpe',
  'png',
  'webp',
  'gif',
  'bmp',
  'avif',
};

/// Files some systems and archivers add on their own, such as `.DS_Store`,
/// `._1.jpg` and `__MACOSX`.
bool isHiddenComicEntry(String name) =>
    name.startsWith('.') || name == '__MACOSX';

/// Whether the file called [name] is a comic image. Extensions are matched
/// regardless of case (`IMG_01.JPG`).
bool isComicImageFileName(String name) {
  if (isHiddenComicEntry(name)) return false;
  final dot = name.lastIndexOf('.');
  if (dot < 0) return false;
  final extension = name.substring(dot + 1).toLowerCase();
  if (comicImageExtensions.contains(extension)) return true;
  // Downloads are named by page number; a format that could not be recognized
  // is saved without an extension (`12.`).
  return extension.isEmpty && int.tryParse(name.substring(0, dot)) != null;
}

final _runs = RegExp(r'\d+|\D+');

/// Compares names so that numbers inside them sort by value: `p2` before
/// `p10`, `Chapter 9` before `Chapter 10`.
int compareNatural(String a, String b) {
  final left = _runs.allMatches(a).map((m) => m[0]!).toList();
  final right = _runs.allMatches(b).map((m) => m[0]!).toList();
  bool isNumber(String s) => s.codeUnitAt(0) >= 48 && s.codeUnitAt(0) <= 57;
  for (var i = 0; i < left.length && i < right.length; i++) {
    final x = left[i];
    final y = right[i];
    int result;
    if (isNumber(x) && isNumber(y)) {
      // Compared as digit strings: page names can exceed the integer range.
      final m = x.replaceFirst(RegExp(r'^0+'), '');
      final n = y.replaceFirst(RegExp(r'^0+'), '');
      result = m.length != n.length
          ? m.length.compareTo(n.length)
          : m.compareTo(n);
    } else {
      result = x.toLowerCase().compareTo(y.toLowerCase());
    }
    if (result != 0) return result;
  }
  if (left.length != right.length) return left.length - right.length;
  return a.compareTo(b);
}

/// Page order: by file name without its extension.
int compareComicPages(String a, String b) {
  String stem(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? name : name.substring(0, dot);
  }

  final result = compareNatural(stem(a), stem(b));
  return result != 0 ? result : compareNatural(a, b);
}
