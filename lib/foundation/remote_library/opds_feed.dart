import 'package:xml/xml.dart';

/// OPDS 1.x (Atom) catalog parsing shared by the OPDS client and tests.
///
/// Only what a comic reader needs is kept: navigation links, acquisition
/// links, covers, the OPDS Page Streaming Extension (PSE) and search links.
const opdsPseNamespace = 'http://vaemendis.net/opds-pse/ns';
const opdsPseStreamRel = 'http://vaemendis.net/opds-pse/stream';
const opdsAcquisitionRel = 'http://opds-spec.org/acquisition';
const opdsImageRel = 'http://opds-spec.org/image';
const opdsThumbnailRel = 'http://opds-spec.org/image/thumbnail';

class OpdsLink {
  const OpdsLink({
    required this.href,
    this.rel = '',
    this.type = '',
    this.title = '',
    this.pseCount,
  });

  /// Absolute URL. PSE templates keep their `{pageNumber}` / `{maxWidth}`
  /// placeholders.
  final String href;
  final String rel;
  final String type;
  final String title;
  final int? pseCount;

  bool get isAtom => type.contains('application/atom+xml');

  bool get isAcquisition => rel.startsWith(opdsAcquisitionRel);

  bool get isPseStream => rel == opdsPseStreamRel;

  /// Whether this download can be read as a comic: a ZIP/CBZ or 7Z/CB7
  /// archive, judged by the MIME type and, for generic types, by the file
  /// extension. PDF, EPUB, RAR/CBR and similar books are skipped so they are
  /// not downloaded only to fail.
  bool get isComicArchive => isReadableArchive(type, href);
}

const _archiveTypes = ['cbz', 'zip', '7z', 'cb7'];
const _otherBookTypes = [
  'pdf',
  'epub',
  'rar',
  'cbr',
  'mobi',
  'kindle',
  'azw',
  'fb2',
  'djvu',
  'cbt',
  'tar',
  'text/',
  'html',
];

/// See [OpdsLink.isComicArchive]. [contentType] may be empty.
bool isReadableArchive(String contentType, String url) {
  final type = contentType.toLowerCase();
  // Other formats first: EPUB is `application/epub+zip`.
  if (_otherBookTypes.any(type.contains)) return false;
  if (_archiveTypes.any(type.contains)) return true;
  final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
  final dot = path.lastIndexOf('.');
  final slash = path.lastIndexOf('/');
  if (dot <= slash) return true; // No extension: try it.
  final ext = path.substring(dot + 1);
  if (_archiveTypes.contains(ext)) return true;
  return !_otherBookTypes.any((t) => t == ext || ext.startsWith(t));
}

class OpdsEntry {
  const OpdsEntry({
    required this.id,
    required this.title,
    this.authors = const [],
    this.summary = '',
    this.categories = const [],
    this.links = const [],
    this.updated,
  });

  final String id;
  final String title;
  final List<String> authors;
  final String summary;
  final List<String> categories;
  final List<OpdsLink> links;
  final String? updated;

  OpdsLink? get pseLink => links.where((l) => l.isPseStream).firstOrNull;

  /// Download links, best comic format first.
  List<OpdsLink> get acquisitionLinks {
    final result = links.where((l) => l.isAcquisition).toList();
    int score(OpdsLink l) {
      final type = l.type.toLowerCase();
      if (type.contains('cbz') || type.contains('zip')) return 0;
      if (type.contains('7z')) return 1;
      return 2;
    }

    result.sort((a, b) => score(a).compareTo(score(b)));
    return result;
  }

  bool get isBook => pseLink != null || acquisitionLinks.isNotEmpty;

  /// Link to a sub-catalog when this entry is a navigation entry.
  OpdsLink? get navigationLink {
    if (isBook) return null;
    return links
            .where(
              (l) =>
                  l.isAtom &&
                  (l.rel.isEmpty ||
                      l.rel == 'subsection' ||
                      l.rel == 'alternate' ||
                      l.rel.startsWith('http://opds-spec.org/sort') ||
                      l.rel.startsWith('http://opds-spec.org/featured') ||
                      l.rel.startsWith('http://opds-spec.org/recommended') ||
                      l.rel.startsWith('http://opds-spec.org/crawlable')),
            )
            .firstOrNull ??
        links.where((l) => l.isAtom).firstOrNull;
  }

  String? get image =>
      (links.where((l) => l.rel == opdsThumbnailRel).firstOrNull ??
              links.where((l) => l.rel == opdsImageRel).firstOrNull ??
              links
                  .where((l) => l.rel.startsWith('http://opds-spec.org/image'))
                  .firstOrNull)
          ?.href;
}

class OpdsFeed {
  const OpdsFeed({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.entries = const [],
    this.links = const [],
    this.icon,
  });

  final String id;
  final String title;
  final String subtitle;
  final List<OpdsEntry> entries;
  final List<OpdsLink> links;
  final String? icon;

  String? get nextUrl => links.where((l) => l.rel == 'next').firstOrNull?.href;

  /// Either an OpenSearch description URL or a direct Atom search template.
  OpdsLink? get searchLink {
    final search = links.where((l) => l.rel == 'search').toList();
    return search.where((l) => l.isAtom).firstOrNull ?? search.firstOrNull;
  }

  static OpdsFeed parse(String source, String baseUrl) {
    final XmlDocument document;
    try {
      document = XmlDocument.parse(source);
    } on XmlException catch (e) {
      throw FormatException('Not an OPDS catalog: ${e.message}');
    }
    final root = document.rootElement;
    if (root.localName != 'feed') {
      throw const FormatException('Not an OPDS catalog: missing <feed>');
    }
    final base = Uri.parse(baseUrl);
    return OpdsFeed(
      id: _text(root, 'id'),
      title: _text(root, 'title'),
      subtitle: _text(root, 'subtitle'),
      icon: _resolveOrNull(base, _text(root, 'icon')),
      links: _links(root, base),
      entries: [
        for (final element in _children(root, 'entry'))
          OpdsEntry(
            id: _text(element, 'id'),
            title: _text(element, 'title'),
            authors: [
              for (final author in _children(element, 'author'))
                if (_text(author, 'name').isNotEmpty) _text(author, 'name'),
            ],
            summary: _plain(
              _text(element, 'summary').isNotEmpty
                  ? _text(element, 'summary')
                  : _text(element, 'content'),
            ),
            categories: [
              for (final category in _children(element, 'category'))
                if ((category.getAttribute('label') ??
                        category.getAttribute('term') ??
                        '')
                    .trim()
                    .isNotEmpty)
                  (category.getAttribute('label') ??
                          category.getAttribute('term')!)
                      .trim(),
            ],
            updated: _text(element, 'updated').isEmpty
                ? null
                : _text(element, 'updated'),
            links: _links(element, base),
          ),
      ],
    );
  }

  static Iterable<XmlElement> _children(XmlElement parent, String name) =>
      parent.childElements.where((e) => e.localName == name);

  static String _text(XmlElement parent, String name) =>
      _children(parent, name).firstOrNull?.innerText.trim() ?? '';

  static String? _resolveOrNull(Uri base, String href) =>
      href.isEmpty ? null : resolveTemplate(base, href);

  static List<OpdsLink> _links(XmlElement parent, Uri base) => [
    for (final link in _children(parent, 'link'))
      if ((link.getAttribute('href') ?? '').isNotEmpty)
        OpdsLink(
          href: resolveTemplate(base, link.getAttribute('href')!),
          rel: link.getAttribute('rel') ?? '',
          type: link.getAttribute('type') ?? '',
          title: link.getAttribute('title') ?? '',
          pseCount: int.tryParse(
            link.getAttribute('count', namespace: opdsPseNamespace) ??
                link.attributes
                    .where((a) => a.localName == 'count')
                    .firstOrNull
                    ?.value ??
                '',
          ),
        ),
  ];

  /// Resolves [href] against [base] while keeping URI template placeholders
  /// such as `{pageNumber}` readable (Uri would percent-encode the braces).
  static String resolveTemplate(Uri base, String href) {
    final placeholders = <String, String>{};
    var index = 0;
    final protected = href.replaceAllMapped(RegExp(r'\{[^}]*\}'), (m) {
      final marker = 'venera-placeholder-${index++}';
      placeholders[marker] = m.group(0)!;
      return marker;
    });
    var uri = base.resolve(protected);
    // A reverse proxy that does not forward the scheme makes the server link
    // to itself over http, where the credentials are not sent.
    if (base.scheme == 'https' &&
        uri.scheme == 'http' &&
        uri.host == base.host &&
        (uri.port == 80 || uri.port == base.port)) {
      uri = uri.replace(scheme: 'https', port: base.port);
    }
    var resolved = uri.toString();
    placeholders.forEach((marker, value) {
      resolved = resolved.replaceAll(marker, value);
    });
    return resolved;
  }

  static String _plain(String text) => text
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Reads the Atom search template from an OpenSearch description document.
String? parseOpenSearchTemplate(String source, String baseUrl) {
  final XmlDocument document;
  try {
    document = XmlDocument.parse(source);
  } on XmlException {
    return null;
  }
  final urls = document.rootElement.childElements
      .where((e) => e.localName == 'Url')
      .toList();
  final url =
      urls
          .where(
            (e) =>
                (e.getAttribute('type') ?? '').contains('application/atom+xml'),
          )
          .firstOrNull ??
      urls.firstOrNull;
  final template = url?.getAttribute('template');
  if (template == null || template.isEmpty) return null;
  return OpdsFeed.resolveTemplate(Uri.parse(baseUrl), template);
}

/// Fills an OpenSearch or PSE URI template.
String fillUriTemplate(String template, Map<String, String> values) =>
    template.replaceAllMapped(RegExp(r'\{([^}?]+)\??\}'), (m) {
      final value = values[m.group(1)];
      return value == null ? '' : Uri.encodeQueryComponent(value);
    });
