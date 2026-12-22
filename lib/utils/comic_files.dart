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
  'heic',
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

/// Where each file of an extracted archive is installed, as
/// `extracted path -> path in the comic folder`.
///
/// The reader only lists the top level of a comic folder, so when most pages are
/// in subfolders they are moved up: a single folder keeps its file names,
/// several are numbered in reading order. Otherwise the archive is unchanged,
/// so that a folder of thumbnails or extras does not end up between the pages.
Map<String, String> planArchiveLayout(List<String> relativePaths) {
  List<String> parts(String path) => path.split(RegExp(r'[/\\]'));
  bool isCover(String name) => name.toLowerCase().startsWith('cover.');
  final visible = [
    for (final path in relativePaths)
      if (!parts(path).any(isHiddenComicEntry)) path,
  ];
  final pages = visible.where((path) {
    final name = parts(path).last;
    return isComicImageFileName(name) && !isCover(name);
  }).toList();
  final nested = pages.where((path) => parts(path).length > 1).length;
  if (nested <= pages.length - nested) {
    return {for (final path in relativePaths) path: path};
  }

  pages.sort((a, b) {
    final left = parts(a);
    final right = parts(b);
    for (var i = 0; i < left.length - 1 && i < right.length - 1; i++) {
      final result = compareNatural(left[i], right[i]);
      if (result != 0) return result;
    }
    if (left.length != right.length) return left.length - right.length;
    return compareComicPages(left.last, right.last);
  });
  final folders = {
    for (final path in pages) (parts(path)..removeLast()).join('/'),
  };
  final width = pages.length.toString().length.clamp(4, 12);
  final layout = <String, String>{};
  for (var i = 0; i < pages.length; i++) {
    final name = parts(pages[i]).last;
    layout[pages[i]] = folders.length == 1
        ? name
        : '${'${i + 1}'.padLeft(width, '0')}'
              '${name.substring(name.lastIndexOf('.'))}';
  }
  final covers = visible.where((path) {
    final name = parts(path).last;
    return isComicImageFileName(name) && isCover(name);
  }).toList();
  if (covers.isNotEmpty && !covers.any((path) => parts(path).length == 1)) {
    covers.sort((a, b) => compareNatural(a, b));
    layout[covers.first] = parts(covers.first).last.toLowerCase();
  }
  for (final path in visible) {
    layout.putIfAbsent(path, () => path);
  }
  return layout;
}
