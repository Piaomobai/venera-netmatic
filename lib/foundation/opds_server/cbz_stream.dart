import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// One file of a streamed CBZ. Either [file] (size known in advance) or
/// [load] (read when it is written) is set.
class CbzEntry {
  CbzEntry.file(this.name, File this.file) : load = null, bytes = null;

  CbzEntry.bytes(this.name, Uint8List this.bytes) : file = null, load = null;

  CbzEntry.lazy(this.name, Future<Uint8List> Function() this.load)
    : file = null,
      bytes = null;

  final String name;
  final File? file;
  final Uint8List? bytes;
  final Future<Uint8List> Function()? load;
}

/// Writes a ZIP (stored, no compression) while reading the source files, so
/// a chapter can be served as a CBZ without converting or copying the
/// downloaded images. Images are already compressed, so storing them costs
/// nothing in size and keeps the server light on phones.
///
/// Every local header carries the CRC and sizes (no data descriptor): many
/// readers, including Java's `ZipInputStream` used by several Android
/// apps, refuse stored entries whose sizes only follow the data. Files are
/// therefore read twice (once for the CRC, once to send), one at a time, so
/// memory stays at one read buffer. ZIP64 is not supported; a chapter larger
/// than 4 GiB is rejected.
class CbzStream {
  CbzStream(this.entries);

  final List<CbzEntry> entries;

  static const _maxSize = 0xFFFFFFFF;

  /// Total size when every entry has a known size, otherwise null.
  Future<int?> contentLength() async {
    var total = 22;
    for (final entry in entries) {
      final int size;
      if (entry.bytes != null) {
        size = entry.bytes!.length;
      } else if (entry.file != null) {
        size = await entry.file!.length();
      } else {
        return null;
      }
      final name = utf8.encode(entry.name).length;
      total += 30 + name + size + 46 + name;
    }
    if (total > _maxSize) {
      throw const FileSystemException('The archive is larger than 4 GiB');
    }
    return total;
  }

  Stream<List<int>> write() async* {
    final central = BytesBuilder(copy: false);
    var offset = 0;
    final now = DateTime.now();
    final dosTime = (now.hour << 11) | (now.minute << 5) | (now.second ~/ 2);
    final dosDate = ((now.year - 1980) << 9) | (now.month << 5) | now.day;
    for (final entry in entries) {
      final name = utf8.encode(entry.name);
      final crc = Crc32();
      var size = 0;
      Uint8List? data;
      if (entry.file != null) {
        await for (final chunk in entry.file!.openRead()) {
          crc.add(chunk);
          size += chunk.length;
        }
      } else {
        data = entry.bytes ?? await entry.load!();
        crc.add(data);
        size = data.length;
      }
      if (size > _maxSize) {
        throw const FileSystemException('The archive is larger than 4 GiB');
      }
      final checksum = crc.value;
      final header = ByteData(30)
        ..setUint32(0, 0x04034b50, Endian.little)
        ..setUint16(4, 20, Endian.little)
        ..setUint16(6, 0x0800, Endian.little) // UTF-8 names
        ..setUint16(8, 0, Endian.little) // stored
        ..setUint16(10, dosTime, Endian.little)
        ..setUint16(12, dosDate, Endian.little)
        ..setUint32(14, checksum, Endian.little)
        ..setUint32(18, size, Endian.little)
        ..setUint32(22, size, Endian.little)
        ..setUint16(26, name.length, Endian.little);
      yield header.buffer.asUint8List();
      yield name;
      if (data != null) {
        yield data;
      } else {
        // The file is sent as read the first time; a file that changed size
        // in between would corrupt the archive, so stop instead.
        var sent = 0;
        await for (final chunk in entry.file!.openRead(0, size)) {
          sent += chunk.length;
          yield chunk;
        }
        if (sent != size) {
          throw FileSystemException(
            'The file changed while it was sent',
            entry.file!.path,
          );
        }
      }
      final record = ByteData(46)
        ..setUint32(0, 0x02014b50, Endian.little)
        ..setUint16(4, 20, Endian.little)
        ..setUint16(6, 20, Endian.little)
        ..setUint16(8, 0x0800, Endian.little)
        ..setUint16(10, 0, Endian.little)
        ..setUint16(12, dosTime, Endian.little)
        ..setUint16(14, dosDate, Endian.little)
        ..setUint32(16, checksum, Endian.little)
        ..setUint32(20, size, Endian.little)
        ..setUint32(24, size, Endian.little)
        ..setUint16(28, name.length, Endian.little)
        ..setUint32(42, offset, Endian.little);
      central
        ..add(record.buffer.asUint8List())
        ..add(name);
      offset += 30 + name.length + size;
      if (offset > _maxSize) {
        throw const FileSystemException('The archive is larger than 4 GiB');
      }
    }
    final directory = central.takeBytes();
    final end = ByteData(22)
      ..setUint32(0, 0x06054b50, Endian.little)
      ..setUint16(8, entries.length, Endian.little)
      ..setUint16(10, entries.length, Endian.little)
      ..setUint32(12, directory.length, Endian.little)
      ..setUint32(16, offset, Endian.little);
    yield directory;
    yield end.buffer.asUint8List();
  }
}

class Crc32 {
  static final List<int> _table = List<int>.generate(256, (n) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    return c;
  });

  int _crc = 0xFFFFFFFF;

  void add(List<int> data) {
    var crc = _crc;
    for (final byte in data) {
      crc = _table[(crc ^ byte) & 0xFF] ^ (crc >> 8);
    }
    _crc = crc;
  }

  int get value => _crc ^ 0xFFFFFFFF;
}

/// Drops the characters XML 1.0 cannot contain, not even escaped. One such
/// title would make strict readers reject the whole document.
String xmlSafeText(String value) => String.fromCharCodes(
  value.runes.where(
    (c) =>
        c == 0x9 ||
        c == 0xA ||
        c == 0xD ||
        (c >= 0x20 && c < 0xD800) ||
        (c > 0xDFFF && c < 0xFFFE) ||
        c > 0xFFFF,
  ),
);

/// ComicInfo.xml (Anansi Project schema) read by Komga, Kavita, Panels,
/// Chunky and many other readers.
String comicInfoXml({
  required String title,
  String? series,
  String? number,
  String? writer,
  List<String> tags = const [],
  int? pageCount,
}) {
  String esc(String value) => const HtmlEscape(
    HtmlEscapeMode.element,
  ).convert(xmlSafeText(value)).replaceAll('"', '&quot;');
  final buffer = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="utf-8"?>')
    ..writeln(
      '<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" '
      'xmlns:xsd="http://www.w3.org/2001/XMLSchema">',
    )
    ..writeln('  <Title>${esc(title)}</Title>');
  if (series != null) buffer.writeln('  <Series>${esc(series)}</Series>');
  if (number != null) buffer.writeln('  <Number>${esc(number)}</Number>');
  if (writer != null && writer.isNotEmpty) {
    buffer.writeln('  <Writer>${esc(writer)}</Writer>');
  }
  if (tags.isNotEmpty) buffer.writeln('  <Tags>${esc(tags.join(', '))}</Tags>');
  if (pageCount != null) buffer.writeln('  <PageCount>$pageCount</PageCount>');
  buffer.writeln('</ComicInfo>');
  return buffer.toString();
}
