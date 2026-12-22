import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/nas/ftp_client.dart';

/// A small FTP server without `MLSD`, like vsftpd.
class _FtpServer {
  _FtpServer._(this._socket);

  final ServerSocket _socket;
  final files = <String, List<int>>{};
  final directories = <String>{'/'};

  /// Send half of a file and then nothing more.
  var freezeDownloads = false;

  int get port => _socket.port;

  static Future<_FtpServer> start() async {
    final server = _FtpServer._(await ServerSocket.bind('127.0.0.1', 0));
    // A client that gives up resets the connection.
    server._socket.listen(
      (control) => server._serve(control).catchError((_) {}),
    );
    return server;
  }

  Future<void> stop() => _socket.close();

  Future<void> _serve(Socket control) async {
    control.done.ignore();
    void reply(String line) => control.write('$line\r\n');
    var cwd = '/';
    String? renaming;
    ServerSocket? passive;
    Future<void> data(Future<void> Function(Socket) body) async {
      final accepted = passive!.first;
      reply('150 Opening data connection');
      final socket = await accepted;
      socket.done.ignore();
      await body(socket);
      await socket.close();
      await passive!.close();
      reply('226 Done');
    }

    String parent(String path) {
      final slash = path.lastIndexOf('/');
      return slash == 0 ? '/' : path.substring(0, slash);
    }

    reply('220-Welcome');
    reply('220 Ready');
    await for (final line
        in control
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      final space = line.indexOf(' ');
      final command = space < 0 ? line : line.substring(0, space);
      final value = space < 0 ? '' : line.substring(space + 1);
      switch (command) {
        case 'USER':
          reply('331 Password please');
        case 'PASS':
          reply(value == 'secret' ? '230 In' : '530 Login incorrect.');
        case 'TYPE':
          reply('200 OK');
        case 'CWD':
          if (directories.contains(value)) {
            cwd = value;
            reply('250 OK');
          } else {
            reply('550 No such directory');
          }
        case 'MKD':
          if (directories.contains(value) ||
              !directories.contains(parent(value))) {
            reply('550 Create directory operation failed.');
          } else {
            directories.add(value);
            reply('257 Created');
          }
        case 'RMD':
          reply(directories.remove(value) ? '250 OK' : '550 Failed');
        case 'DELE':
          reply(files.remove(value) != null ? '250 OK' : '550 Failed');
        case 'SIZE':
          final file = files[value];
          reply(file == null ? '550 No file' : '213 ${file.length}');
        case 'RNFR':
          renaming = value;
          reply(files.containsKey(value) ? '350 Ready' : '550 Failed');
        case 'RNTO':
          files[value] = files.remove(renaming)!;
          reply('250 OK');
        case 'PASV':
          passive = await ServerSocket.bind('127.0.0.1', 0);
          final port = passive.port;
          reply('227 Passive (10,0,0,9,${port >> 8},${port & 255})');
        case 'STOR':
          await data((socket) async {
            files[value] = await socket.expand((chunk) => chunk).toList();
          });
        case 'RETR':
          if (!files.containsKey(value)) {
            reply('550 Failed to open file.');
          } else {
            await data((socket) async {
              final bytes = files[value]!;
              if (!freezeDownloads) return socket.add(bytes);
              socket.add(bytes.sublist(0, bytes.length ~/ 2));
              await socket.drain<void>().catchError((_) {});
            });
          }
        case 'LIST':
          final prefix = cwd == '/' ? '/' : '$cwd/';
          bool inside(String path) =>
              path != '/' &&
              path.startsWith(prefix) &&
              !path.substring(prefix.length).contains('/');
          await data((socket) async {
            for (final path in directories.where(inside)) {
              socket.add(
                utf8.encode(
                  'drwxr-xr-x  2 0 0  4096 Jan 01 12:00 '
                  '${path.substring(prefix.length)}\r\n',
                ),
              );
            }
            for (final path in files.keys.where(inside)) {
              socket.add(
                utf8.encode(
                  '-rw-r--r--  1 ftp ftp  ${files[path]!.length} Dec  3  2025 '
                  '${path.substring(prefix.length)}\r\n',
                ),
              );
            }
          });
        case 'QUIT':
          reply('221 Bye');
          await control.close();
        default:
          reply('500 Unknown command.');
      }
    }
  }
}

void main() {
  late _FtpServer server;
  late FtpClient client;

  FtpClient connectAs(String password) => FtpClient(
    host: '127.0.0.1',
    port: server.port,
    username: 'reader',
    password: password,
    timeout: const Duration(seconds: 5),
  );

  setUp(() async {
    server = await _FtpServer.start();
    client = connectAs('secret');
    await client.connect();
  });
  tearDown(() async {
    await client.close();
    await server.stop();
  });

  test('stores, lists, reads and renames on a server without MLSD', () async {
    const directory = '/漫画 [1] {a}';
    await client.makeDirectory(directory);
    final data = Uint8List.fromList(List.generate(100000, (i) => i % 251));
    var sent = 0;
    await client.upload(
      '$directory/第 1 頁.jpg',
      Stream.value(data),
      data.length,
      onProgress: (done, _) => sent = done,
    );
    expect(sent, data.length);
    await client.makeDirectory('$directory/sub');

    final entries = await client.list(directory);
    expect(entries.map((e) => (e.name, e.isDirectory, e.size)), [
      ('sub', true, 4096),
      ('第 1 頁.jpg', false, data.length),
    ]);
    await client.rename('$directory/第 1 頁.jpg', '$directory/2.jpg');
    expect(await client.size('$directory/2.jpg'), data.length);
    expect(await client.download('$directory/2.jpg'), data);
    await client.delete('$directory/2.jpg');
    expect(await client.size('$directory/2.jpg'), isNull);
  });

  test('a refused command leaves the connection usable', () async {
    await expectLater(
      client.download('/none'),
      throwsA(isA<FtpReplyException>().having((e) => e.code, 'code', 550)),
    );
    await expectLater(client.list('/none'), throwsA(isA<FtpReplyException>()));
    expect(await client.directoryExists('/'), isTrue);
  });

  test('a wrong password is reported without repeating it', () async {
    await expectLater(
      connectAs('wrong-password').connect(),
      throwsA(
        isA<FtpReplyException>()
            .having((e) => e.code, 'code', 530)
            .having((e) => '$e', 'text', isNot(contains('wrong-password'))),
      ),
    );
  });

  test('a transfer that stops making progress fails', () async {
    server.files['/a.jpg'] = List.filled(1000, 1);
    server.freezeDownloads = true;
    final stalling = FtpClient(
      host: '127.0.0.1',
      port: server.port,
      username: 'reader',
      password: 'secret',
      stallTimeout: const Duration(milliseconds: 300),
    );
    addTearDown(stalling.destroy);
    await stalling.connect();
    await expectLater(
      stalling.download('/a.jpg'),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('names with line breaks cannot inject commands', () async {
    await expectLater(client.delete('/a\r\nDELE /b'), throwsFormatException);
  });

  test('parses MLSD and both common LIST formats', () {
    final mlsd = FtpClient.parseMlsdLine(
      'type=file;size=12;modify=20250101000000; a b.jpg',
    )!;
    expect((mlsd.name, mlsd.isDirectory, mlsd.size), ('a b.jpg', false, 12));
    expect(FtpClient.parseMlsdLine('type=cdir; .'), isNull);
    final dos = FtpClient.parseListLine(
      '01-02-26  03:04PM       <DIR> My Dir',
    )!;
    expect((dos.name, dos.isDirectory), ('My Dir', true));
    final dosFile = FtpClient.parseListLine('01-02-26  15:04   42 a.txt')!;
    expect((dosFile.name, dosFile.size), ('a.txt', 42));
    final noGroup = FtpClient.parseListLine(
      '-rw-r--r-- 1 owner 7 Jan  5 09:00  leading space',
    )!;
    expect((noGroup.name, noGroup.size), (' leading space', 7));
    expect(FtpClient.parseListLine('total 3'), isNull);
  });
}
