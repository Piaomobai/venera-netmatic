import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// The server answered a command with a refusal. The control connection is
/// still usable, unlike after any other error.
class FtpReplyException implements Exception {
  FtpReplyException(this.command, this.code, this.message);

  final String command;
  final int code;
  final String message;

  @override
  String toString() {
    final text = 'FTP $command failed: $code $message';
    // Dart cannot reuse the control connection's TLS session for data.
    return code == 522
        ? '$text (the server requires TLS session reuse; on vsftpd set '
              'require_ssl_reuse=NO)'
        : text;
  }
}

class FtpEntry {
  const FtpEntry(this.name, {required this.isDirectory, this.size});

  final String name;
  final bool isDirectory;
  final int? size;
}

typedef _Reply = ({int code, String message});

/// A passive-mode FTP and explicit FTPS client with the commands the NAS
/// storage needs. Commands must not overlap.
class FtpClient {
  FtpClient({
    required this.host,
    required this.port,
    required this.username,
    required this.password,
    this.secure = false,
    this.allowBadCertificate = false,
    this.timeout = const Duration(seconds: 30),
    this.stallTimeout = const Duration(minutes: 2),
  });

  final String host;
  final int port;
  final String username;
  final String password;

  /// Upgrade with AUTH TLS and protect the data connections as well.
  final bool secure;
  final bool allowBadCertificate;

  /// Limit for connecting and for the reply to a command.
  final Duration timeout;

  /// Limit for a transfer that makes no progress, including the time a slow
  /// NAS needs to confirm a finished file.
  final Duration stallTimeout;

  Socket? _control;
  StreamIterator<String>? _lines;
  var _hasMlsd = false;
  var _hasEpsv = true;

  Future<void> connect() async {
    var socket = await Socket.connect(host, port, timeout: timeout);
    _attach(socket);
    try {
      var reply = await _readReply('connect');
      if (reply.code == 120) reply = await _readReply('connect');
      if (reply.code != 220) {
        throw FtpReplyException('connect', reply.code, reply.message);
      }
      if (secure) {
        reply = await _send('AUTH TLS');
        if (reply.code != 234) {
          throw FtpReplyException('AUTH TLS', reply.code, reply.message);
        }
        _attach(await _upgrade(socket));
        await _expect('PBSZ 0');
        await _expect('PROT P');
      }
      reply = await _send('USER ${_argument(username)}');
      if (reply.code == 331) {
        reply = await _send('PASS ${_argument(password)}', name: 'PASS');
      }
      if (reply.code != 230 && reply.code != 202) {
        throw FtpReplyException('login', reply.code, reply.message);
      }
      final features = await _send('FEAT');
      if (features.code == 211) {
        final list = features.message.toUpperCase();
        _hasMlsd = list.contains('MLST');
        if (list.contains('UTF8')) await _send('OPTS UTF8 ON');
      }
      await _expect('TYPE I');
    } catch (_) {
      destroy();
      rethrow;
    }
  }

  /// Says goodbye and closes the connection, without waiting long for a
  /// server that no longer answers.
  Future<void> close() async {
    final socket = _control;
    if (socket == null) return;
    try {
      socket.write('QUIT\r\n');
      await socket.flush().timeout(const Duration(seconds: 2));
      await _lines!.moveNext().timeout(const Duration(seconds: 2));
    } catch (_) {
      // The connection is closed either way.
    }
    destroy();
  }

  void destroy() {
    _control?.destroy();
    _control = null;
    _lines = null;
  }

  Future<bool> directoryExists(String path) async =>
      (await _send('CWD ${_argument(path)}')).code == 250;

  Future<void> makeDirectory(String path) async =>
      _expect('MKD ${_argument(path)}');

  Future<void> removeDirectory(String path) async =>
      _expect('RMD ${_argument(path)}');

  Future<void> delete(String path) async => _expect('DELE ${_argument(path)}');

  Future<void> rename(String from, String to) async {
    final reply = await _send('RNFR ${_argument(from)}');
    if (reply.code != 350) {
      throw FtpReplyException('RNFR $from', reply.code, reply.message);
    }
    await _expect('RNTO ${_argument(to)}');
  }

  /// The size of the file at [path], or null when the server has no such
  /// file.
  Future<int?> size(String path) async {
    final reply = await _send('SIZE ${_argument(path)}');
    if (reply.code == 550) return null;
    if (reply.code != 213) {
      throw FtpReplyException('SIZE $path', reply.code, reply.message);
    }
    return int.tryParse(reply.message.trim());
  }

  /// Lists a directory. It is entered first, because several servers expand
  /// `[`, `{` or `*` in a listing argument as a pattern.
  Future<List<FtpEntry>> list(String path) async {
    await _expect('CWD ${_argument(path)}');
    if (_hasMlsd) {
      try {
        return _parse(await _receive('MLSD'), parseMlsdLine);
      } on FtpReplyException catch (error) {
        if (error.code != 500 && error.code != 502) rethrow;
        _hasMlsd = false;
      }
    }
    return _parse(await _receive('LIST'), parseListLine);
  }

  Future<Uint8List> download(String path) async => _receive(
    'RETR ${_argument(path)}',
    // Tells a TLS download when it is complete, see [_receive].
    length: secure ? await size(path) : null,
  );

  Future<void> upload(
    String path,
    Stream<List<int>> data,
    int length, {
    void Function(int sent, int total)? onProgress,
  }) async {
    var sent = 0;
    try {
      await _transfer('STOR ${_argument(path)}', (socket) async {
        await for (final chunk in data) {
          // Sent in pieces, so that the limit applies to progress and not to
          // the whole of a large buffer on a slow network.
          for (var start = 0; start < chunk.length; start += _pieceSize) {
            final end = math.min(start + _pieceSize, chunk.length);
            socket.add(
              chunk is Uint8List
                  ? Uint8List.sublistView(chunk, start, end)
                  : chunk.sublist(start, end),
            );
            await socket.flush().timeout(stallTimeout);
            sent += end - start;
            onProgress?.call(sent, length);
          }
        }
        // Read until the server closes its side before destroying the
        // socket. Closing with unread data, such as a TLS 1.3 session
        // ticket, resets the connection and the upload is reported failed.
        final drained = socket
            .drain<void>()
            .timeout(stallTimeout)
            .catchError((_) {});
        await socket.close().timeout(stallTimeout);
        await drained;
      });
    } on FtpReplyException catch (error) {
      // Dart closes TLS connections without a close_notify alert, which
      // vsftpd reports as a failed upload by default (strict_ssl_read_eof).
      // The bytes are authenticated by TLS, so a complete file is a success.
      if (!secure || error.code != 426 || await size(path) != length) rethrow;
    }
  }

  List<FtpEntry> _parse(Uint8List bytes, FtpEntry? Function(String) parse) => [
    for (final line in const LineSplitter().convert(
      utf8.decode(bytes, allowMalformed: true),
    ))
      if (parse(line) case final entry?) entry,
  ];

  Future<Uint8List> _receive(String command, {int? length}) async {
    final result = BytesBuilder(copy: false);
    await _transfer(command, (socket) async {
      if (!secure) {
        await socket.timeout(stallTimeout).forEach(result.add);
        return;
      }
      // Dart does not report the server's close_notify, and vsftpd waits for
      // ours before closing: both would wait until a timeout. Once the data
      // is complete, or nothing arrives for a while, close only the sending
      // side. The server then finishes, and data that was merely delayed is
      // still received.
      Timer? quiet;
      var closed = false;
      void close() {
        if (closed) return;
        closed = true;
        unawaited(socket.close().then((_) {}, onError: (_) {}));
      }

      void expectMore() {
        quiet?.cancel();
        if (length != null && result.length >= length) return close();
        final wait = length == null && result.isNotEmpty ? 100 : 500;
        quiet = Timer(Duration(milliseconds: wait), close);
      }

      try {
        expectMore();
        await socket.timeout(stallTimeout).forEach((chunk) {
          result.add(chunk);
          expectMore();
        });
      } finally {
        quiet?.cancel();
      }
    });
    return result.takeBytes();
  }

  /// Opens a passive data connection for [command] and runs [body] on it.
  Future<void> _transfer(
    String command,
    Future<void> Function(Socket data) body,
  ) async {
    final dataPort = await _passivePort();
    var socket = await Socket.connect(host, dataPort, timeout: timeout);
    try {
      final preliminary = await _send(command);
      if (preliminary.code != 125 && preliminary.code != 150) {
        throw FtpReplyException(command, preliminary.code, preliminary.message);
      }
      // Servers start the TLS handshake only once they accepted the command.
      // Handshaking right after connecting would wait for each other.
      if (secure) {
        try {
          socket = await _upgrade(socket);
        } on IOException {
          // The server may explain why, for example that it requires the
          // data connection to reuse the control connection's TLS session.
          socket.destroy();
          final reply = await _readReply(command);
          throw FtpReplyException(command, reply.code, reply.message);
        }
      }
      try {
        await body(socket);
      } on IOException {
        // The server dropped the data connection; its reply says why, such
        // as a full disk or a required TLS session reuse.
        socket.destroy();
        final reply = await _readReply(command);
        if (reply.code < 400) rethrow;
        throw FtpReplyException(command, reply.code, reply.message);
      }
      socket.destroy();
      final reply = await _readReply(command, limit: stallTimeout);
      if (reply.code != 226 && reply.code != 250) {
        throw FtpReplyException(command, reply.code, reply.message);
      }
    } finally {
      socket.destroy();
    }
  }

  /// The address of the control connection is used for data as well: servers
  /// behind NAT often advertise an unreachable one.
  Future<int> _passivePort() async {
    if (_hasEpsv) {
      final reply = await _send('EPSV');
      if (reply.code == 229) {
        final match = RegExp(r'\((.)\1\1(\d+)\1\)').firstMatch(reply.message);
        if (match != null) return int.parse(match[2]!);
      }
      _hasEpsv = false;
    }
    final reply = await _send('PASV');
    final match = RegExp(
      r'(\d+),(\d+),(\d+),(\d+),(\d+),(\d+)',
    ).firstMatch(reply.message);
    if (reply.code != 227 || match == null) {
      throw FtpReplyException('PASV', reply.code, reply.message);
    }
    return int.parse(match[5]!) * 256 + int.parse(match[6]!);
  }

  Future<SecureSocket> _upgrade(Socket socket) => SecureSocket.secure(
    socket,
    host: host,
    onBadCertificate: allowBadCertificate ? (_) => true : null,
  ).timeout(timeout);

  void _attach(Socket socket) {
    _control = socket;
    // Failures are reported by the reply that never arrives.
    socket.done.ignore();
    _lines = StreamIterator(
      socket
          .cast<List<int>>()
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter()),
    );
  }

  static const _pieceSize = 64 * 1024;

  Future<String> _readLine([Duration? limit]) async {
    final lines = _lines;
    if (lines == null) throw const SocketException('FTP connection closed');
    if (!await lines.moveNext().timeout(limit ?? timeout)) {
      throw const SocketException('FTP server closed the connection');
    }
    return lines.current;
  }

  Future<_Reply> _readReply(String command, {Duration? limit}) async {
    var line = await _readLine(limit);
    final code = line.length >= 3 ? int.tryParse(line.substring(0, 3)) : null;
    if (code == null) {
      throw SocketException('Unexpected FTP reply to $command: $line');
    }
    final text = StringBuffer(line.length > 4 ? line.substring(4) : '');
    if (line.length > 3 && line[3] == '-') {
      do {
        line = await _readLine();
        text.write('\n$line');
      } while (!line.startsWith('$code '));
    }
    // 421: the server is closing the control connection.
    if (code == 421) {
      throw SocketException('FTP server closed the session: $text');
    }
    return (code: code, message: text.toString());
  }

  /// Sends one command. [name] replaces it in errors, to keep a password out.
  Future<_Reply> _send(String command, {String? name}) async {
    final socket = _control;
    if (socket == null) throw const SocketException('FTP connection closed');
    socket.add(utf8.encode('$command\r\n'));
    await socket.flush().timeout(timeout);
    return _readReply(name ?? command);
  }

  Future<void> _expect(String command) async {
    final reply = await _send(command);
    if (reply.code ~/ 100 != 2) {
      throw FtpReplyException(command, reply.code, reply.message);
    }
  }

  static String _argument(String value) {
    if (value.contains('\r') || value.contains('\n')) {
      throw const FormatException('FTP names cannot contain line breaks');
    }
    return value;
  }

  /// One `MLSD` fact line, such as `type=file;size=12; name`.
  static FtpEntry? parseMlsdLine(String line) {
    final space = line.indexOf(' ');
    if (space < 0) return null;
    final facts = <String, String>{
      for (final fact in line.substring(0, space).split(';'))
        if (fact.contains('='))
          fact.substring(0, fact.indexOf('=')).toLowerCase(): fact.substring(
            fact.indexOf('=') + 1,
          ),
    };
    final name = line.substring(space + 1);
    final type = facts['type']?.toLowerCase();
    if (name == '.' || name == '..' || type == 'cdir' || type == 'pdir') {
      return null;
    }
    return FtpEntry(
      name,
      isDirectory: type == 'dir',
      size: int.tryParse(facts['size'] ?? ''),
    );
  }

  static final _unixLine = RegExp(
    r'^([-dlbcps])\S{9,}\s+\d+\s+(?:\S+\s+){0,2}(\d+)\s+'
    r'(?:[A-Z][a-z]{2}|\d{1,2}月)\s+\d{1,2}\s+(?:\d{1,2}:\d{2}|\d{4}) (.*)$',
  );
  static final _dosLine = RegExp(
    r'^\d{2}-\d{2}-\d{2,4}\s+\d{2}:\d{2}(?:[AP]M)?\s+(<DIR>|\d+) +(.*)$',
  );

  /// One `LIST` line in the Unix (`ls -l`) or DOS (IIS) format.
  static FtpEntry? parseListLine(String line) {
    final unix = _unixLine.firstMatch(line);
    if (unix != null) {
      final name = unix[3]!;
      if (name == '.' || name == '..' || unix[1] == 'l') return null;
      return FtpEntry(
        name,
        isDirectory: unix[1] == 'd',
        size: int.tryParse(unix[2]!),
      );
    }
    final dos = _dosLine.firstMatch(line);
    if (dos != null) {
      return FtpEntry(
        dos[2]!,
        isDirectory: dos[1] == '<DIR>',
        size: int.tryParse(dos[1]!),
      );
    }
    return null;
  }
}
