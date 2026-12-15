import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/network/proxy.dart';

void main() {
  test('system proxy strings are normalized', () {
    expect(parseSystemProxy(''), isNull);
    expect(parseSystemProxy('No Proxy'), isNull);
    expect(parseSystemProxy('127.0.0.1:7890'), '127.0.0.1:7890');
    expect(parseSystemProxy('proxy.lan:8080'), 'proxy.lan:8080');
    expect(parseSystemProxy('[::1]:8080'), '[::1]:8080');
    expect(parseSystemProxy('http://127.0.0.1:7890'), '127.0.0.1:7890');
    // macOS with only a SOCKS proxy.
    expect(
      parseSystemProxy('socks5h://127.0.0.1:1080'),
      'socks5h://127.0.0.1:1080',
    );
    // Windows per-scheme lists.
    expect(
      parseSystemProxy(
        'http=10.0.0.1:80;https=10.0.0.2:443;socks=10.0.0.3:1080',
      ),
      '10.0.0.2:443',
    );
    expect(parseSystemProxy('http=10.0.0.1:80'), '10.0.0.1:80');
    expect(parseSystemProxy('socks=10.0.0.3:1080'), 'socks5h://10.0.0.3:1080');
    expect(parseSystemProxy('ftp=10.0.0.4:21'), isNull);
    expect(parseSystemProxy('not a proxy'), isNull);
    expect(isSocksProxy('socks5h://127.0.0.1:1080'), isTrue);
    expect(isSocksProxy('127.0.0.1:7890'), isFalse);
  });
}
