import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/utils/ext.dart';

String? _cachedProxy;

DateTime? _cachedProxyTime;

Future<String?> getProxy() async {
  if (_cachedProxyTime != null &&
      DateTime.now().difference(_cachedProxyTime!).inSeconds < 1) {
    return _cachedProxy;
  }
  String? proxy = await _getProxy();
  _cachedProxy = proxy;
  _cachedProxyTime = DateTime.now();
  return proxy;
}

Future<String?> _getProxy() async {
  if ((appdata.settings['proxy'] as String).removeAllBlank == "direct") {
    return null;
  }
  if (appdata.settings['proxy'] != "system") return appdata.settings['proxy'];

  String res;
  if (!App.isLinux) {
    const channel = MethodChannel("venera/method_channel");
    try {
      res = await channel.invokeMethod("getProxy");
    } catch (e) {
      return null;
    }
  } else {
    res = "No Proxy";
  }
  return parseSystemProxy(res);
}

/// Normalizes what the platform reports as the system proxy:
/// * `host:port` (an HTTP proxy, any platform),
/// * `socks5h://host:port` (macOS when only a SOCKS proxy is set),
/// * Windows lists such as `http=h:p;https=h:p;socks=h:p`, where the HTTPS
///   proxy is preferred, then HTTP, then SOCKS.
/// Returns null for no proxy or anything that is not a host and port.
@visibleForTesting
String? parseSystemProxy(String? value) {
  var res = value?.removeAllBlank ?? '';
  if (res.isEmpty || res == "NoProxy") return null;
  if (res.contains('=')) {
    final byScheme = <String, String>{};
    for (final part in res.split(';')) {
      final i = part.indexOf('=');
      if (i > 0) {
        byScheme[part.substring(0, i).toLowerCase()] = part.substring(i + 1);
      }
    }
    final socks = byScheme['socks'];
    final chosen =
        byScheme['https'] ??
        byScheme['http'] ??
        (socks == null ? null : 'socks5h://$socks');
    if (chosen == null) return null;
    res = chosen;
  }
  var scheme = '';
  final schemeEnd = res.indexOf('://');
  if (schemeEnd > 0) {
    scheme = res.substring(0, schemeEnd).toLowerCase();
    res = res.substring(schemeEnd + 3);
  }
  final hostPort = RegExp(r'^(\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]+):\d{1,5}$');
  if (!hostPort.hasMatch(res)) return null;
  if (scheme.startsWith('socks')) return 'socks5h://$res';
  return res;
}

/// The proxy for clients built on `dart:io` [HttpClient], which only speaks
/// HTTP proxies: a SOCKS proxy is skipped (direct connection) instead of
/// being sent HTTP requests it cannot answer.
Future<String?> getHttpProxy() async {
  final proxy = await getProxy();
  if (proxy == null || isSocksProxy(proxy)) return null;
  return proxy;
}

bool isSocksProxy(String proxy) => proxy.toLowerCase().startsWith('socks');
