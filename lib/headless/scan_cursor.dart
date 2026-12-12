import 'dart:convert';

import 'cli.dart';

/// Stateless continuation within a filtered source page. Ordinary source
/// cursors pass through unchanged. Only a split page needs a wrapper, which
/// can also represent the first page (whose source cursor is null).
class ScanCursor {
  const ScanCursor(this.source, this.offset);
  final String? source;
  final int offset;

  static const _prefix = 'vn-scan-1.';

  factory ScanCursor.parse(String? cursor) {
    if (cursor == null || !cursor.startsWith(_prefix)) {
      return ScanCursor(cursor, 0);
    }
    try {
      final bytes = base64Url.decode(cursor.substring(_prefix.length));
      final fields = jsonDecode(utf8.decode(bytes));
      if (fields case [String? source, int offset] when offset >= 0) {
        return ScanCursor(source, offset);
      }
    } on FormatException {
      // Report malformed tokens as CLI input errors.
    }
    throw const CliException(
      'invalid_arguments',
      'Invalid scan cursor. Use the previous filter.nextCursor unchanged.',
      exitCode: 2,
    );
  }

  String encode() {
    final cursor = source;
    if (offset == 0 &&
        cursor != null &&
        !cursor.startsWith(_prefix) &&
        !cursor.startsWith('--')) {
      return cursor;
    }
    return _prefix +
        base64Url.encode(utf8.encode(jsonEncode([source, offset])));
  }
}
