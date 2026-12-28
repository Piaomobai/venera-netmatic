import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:rhttp/rhttp.dart' as rhttp;
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/network/cache.dart';
import 'package:venera_netmatic/network/proxy.dart';

import '../foundation/app.dart';
import 'cloudflare.dart';
import 'cookie_jar.dart';

export 'package:dio/dio.dart';

class MyLogInterceptor implements Interceptor {
  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    Log.error(
      'Network',
      '${err.requestOptions.method} ${err.requestOptions.uri.host} '
          '${err.response?.statusCode ?? err.type.name}',
    );
    switch (err.type) {
      case DioExceptionType.badResponse:
        var statusCode = err.response?.statusCode;
        if (statusCode != null) {
          err = err.copyWith(
            message:
                "Invalid Status Code: $statusCode. "
                "${_getStatusCodeInfo(statusCode)}",
          );
        }
      case DioExceptionType.connectionTimeout:
        err = err.copyWith(message: "Connection Timeout");
      case DioExceptionType.receiveTimeout:
        err = err.copyWith(
          message:
              "Receive Timeout: "
              "The website did not answer. Check your network, or try again "
              "later.",
        );
      case DioExceptionType.unknown:
        if (err.toString().contains("Connection terminated during handshake")) {
          err = err.copyWith(
            message:
                "Connection terminated during handshake: "
                "This may be caused by the firewall blocking the connection "
                "or your requests are too frequent.",
          );
        } else if (err.toString().contains("Connection reset by peer")) {
          err = err.copyWith(
            message:
                "Connection reset by peer: "
                "The error is unrelated to app, please check your network.",
          );
        }
      default:
        {}
    }
    handler.next(err);
  }

  /// What the messages of this class say in words. Pages show these translated.
  static final explanations = <String>[
    ...errorMessages.values,
    "The website did not answer. Check your network, or try again later.",
    "This is server-side error, please try again later. "
        "Do not report this issue.",
    "This may be caused by the firewall blocking the connection "
        "or your requests are too frequent.",
    "The error is unrelated to app, please check your network.",
  ];

  static const errorMessages = <int, String>{
    400: "The Request is invalid.",
    401: "The Request is unauthorized.",
    403: "No permission to access the resource. Check your account or network.",
    404: "Not found.",
    429: "Too many requests. Please try again later.",
  };

  String _getStatusCodeInfo(int? statusCode) {
    if (statusCode != null && statusCode >= 500) {
      return "This is server-side error, please try again later. "
          "Do not report this issue.";
    } else {
      return errorMessages[statusCode] ?? "";
    }
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    Log.addLog(
      (response.statusCode != null && response.statusCode! < 400)
          ? LogLevel.info
          : LogLevel.error,
      "Network",
      'Response ${response.requestOptions.method} '
          '${response.realUri.host} ${response.statusCode}',
    );
    handler.next(response);
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    // Comic source scripts can send account tokens in headers, query strings
    // and bodies. Keep persistent logs free of request payloads and paths.
    Log.info('Network', '${options.method} ${options.uri.host}');
    options.connectTimeout = const Duration(seconds: 15);
    options.receiveTimeout = const Duration(seconds: 15);
    options.sendTimeout = const Duration(seconds: 15);
    handler.next(options);
  }
}

class AppDio with DioMixin {
  AppDio([BaseOptions? options]) {
    this.options = options ?? BaseOptions();
    httpClientAdapter = RHttpAdapter();
    if (App.isInitialized) {
      interceptors.add(CookieManagerSql(SingleInstanceCookieJar.instance!));
      interceptors.add(NetworkCacheManager());
      interceptors.add(CloudflareInterceptor());
      interceptors.add(MyLogInterceptor());
    }
  }

  static final Map<String, bool> _requests = {};

  @override
  Future<Response<T>> request<T>(
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    Options? options,
    ProgressCallback? onSendProgress,
    ProgressCallback? onReceiveProgress,
  }) async {
    final holdsSerialSlot = options?.headers?['prevent-parallel'] == 'true';
    if (holdsSerialSlot) {
      while (_requests.containsKey(path)) {
        await Future.delayed(const Duration(milliseconds: 20));
      }
      _requests[path] = true;
      options!.headers!.remove('prevent-parallel');
    }
    try {
      return await super.request<T>(
        path,
        data: data,
        queryParameters: queryParameters,
        cancelToken: cancelToken,
        options: options,
        onSendProgress: onSendProgress,
        onReceiveProgress: onReceiveProgress,
      );
    } finally {
      if (holdsSerialSlot) {
        _requests.remove(path);
      }
    }
  }
}

/// One request to the Rust client, which can be given up at any time.
///
/// The client aborts the whole app when a request is cancelled while it is
/// handing over a response or an error, and Dart cannot see that moment: a site
/// that never accepts the connection reaches the connect timeout just when the
/// caller stops waiting. So a request without an answer is only left alone at
/// first, and cancelled once an answer is no longer to be expected.
class _RhttpCall {
  _RhttpCall({
    required String method,
    required Uri uri,
    required rhttp.ClientSettings settings,
    required Map<String, String> headers,
    required Stream<Uint8List>? body,
  }) : _bodySent = body == null {
    response = rhttp.Rhttp.request(
      cancelToken: _token,
      method: rhttp.HttpMethod(method),
      url: uri.toString(),
      settings: settings,
      expectBody: rhttp.HttpExpectBody.stream,
      body: body == null ? null : rhttp.HttpBody.stream(_untilGivenUp(body)),
      headers: rhttp.HttpHeaders.rawMap(Map<String, String>.from(headers)),
    );
    response.then((_) => _answered = true, onError: (_) => _failed = true);
  }

  static const _grace = Duration(seconds: 30);

  /// A server does not answer an upload that has stopped halfway.
  static const _uploadGrace = Duration(seconds: 2);

  late final Future<rhttp.HttpResponse> response;
  final _token = rhttp.CancelToken();
  final _cancelled = Completer<void>();
  bool _bodySent;
  bool _answered = false;
  bool _failed = false;
  bool _givenUp = false;

  void giveUp() {
    if (_givenUp || _failed) return;
    _givenUp = true;
    if (_answered) {
      _cancelAfterDelivery();
      return;
    }
    final timer = Timer(_bodySent ? _grace : _uploadGrace, _cancel);
    response.then(
      (_) {
        timer.cancel();
        _cancelAfterDelivery();
      },
      onError: (_) {
        timer.cancel();
        if (!_cancelled.isCompleted) _cancelled.complete();
      },
    );
  }

  /// The client learns in the microtasks after the answer that it arrived.
  void _cancelAfterDelivery() => Timer.run(_cancel);

  void _cancel() {
    if (_cancelled.isCompleted) return;
    _cancelled.complete();
    unawaited(_token.cancel());
  }

  /// Sends nothing more of an upload that was given up. Ending the stream
  /// instead could make the server keep a truncated file.
  Stream<Uint8List> _untilGivenUp(Stream<Uint8List> body) async* {
    await for (final chunk in body) {
      if (_givenUp) {
        await _cancelled.future;
        return;
      }
      yield chunk;
    }
    if (_givenUp) await _cancelled.future;
    _bodySent = true;
  }
}

class RHttpAdapter implements HttpClientAdapter {
  Future<rhttp.ClientSettings> get settings async {
    var proxy = await getProxy();

    return rhttp.ClientSettings(
      proxySettings: proxy == null
          ? const rhttp.ProxySettings.noProxy()
          : rhttp.ProxySettings.proxy(proxy),
      redirectSettings: const rhttp.RedirectSettings.none(),
      timeoutSettings: const rhttp.TimeoutSettings(
        connectTimeout: Duration(seconds: 15),
        keepAliveTimeout: Duration(seconds: 60),
        keepAlivePing: Duration(seconds: 30),
      ),
      throwOnStatusCode: false,
      dnsSettings: rhttp.DnsSettings.static(overrides: _getOverrides()),
      tlsSettings: rhttp.TlsSettings(
        sni: appdata.settings['sni'] != false,
        verifyCertificates: appdata.settings['ignoreBadCertificate'] != true,
      ),
    );
  }

  static Map<String, List<String>> _getOverrides() {
    if (!appdata.settings['enableDnsOverrides'] == true) {
      return {};
    }
    var config = appdata.settings["dnsOverrides"];
    var result = <String, List<String>>{};
    if (config is Map) {
      for (var entry in config.entries) {
        if (entry.key is String && entry.value is String) {
          result[entry.key] = [entry.value];
        }
      }
    }
    return result;
  }

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.headers['User-Agent'] == null &&
        options.headers['user-agent'] == null) {
      options.headers['User-Agent'] = "venera/v${App.version}";
    }

    final clientSettings = await settings;
    final maxRedirects = options.followRedirects ? options.maxRedirects : 0;
    final redirects = <RedirectRecord>[];
    var currentUri = options.uri;
    var currentMethod = options.method;
    var hasStreamBody = requestStream != null;
    final currentHeaders = Map<String, String>.fromEntries(
      options.headers.entries.map(
        (e) => MapEntry(e.key, e.value.toString().trim()),
      ),
    );
    final sourceKey = options.extra['source_key'] as String?;

    var cancelled = false;
    _RhttpCall? current;
    cancelFuture?.then((_) {
      cancelled = true;
      current?.giveUp();
    });

    while (true) {
      if (cancelled) {
        throw DioException.requestCancelled(
          requestOptions: options,
          reason: null,
        );
      }
      final call = current = _RhttpCall(
        method: currentMethod,
        uri: currentUri,
        settings: clientSettings,
        headers: currentHeaders,
        body: hasStreamBody ? requestStream : null,
      );
      // Requests with a body get a longer header deadline that also covers
      // the upload, instead of none at all.
      final headerDeadline = hasStreamBody
          ? _atLeast(
              (options.sendTimeout ?? const Duration(seconds: 60)) +
                  (options.receiveTimeout ?? const Duration(seconds: 15)),
              const Duration(seconds: 60),
            )
          : options.receiveTimeout ?? const Duration(seconds: 15);
      final res = await call.response.timeout(
        headerDeadline,
        onTimeout: () {
          call.giveUp();
          throw DioException.receiveTimeout(
            timeout: headerDeadline,
            requestOptions: options,
          );
        },
      );
      if (res is! rhttp.HttpStreamResponse) {
        throw Exception("Invalid response type: ${res.runtimeType}");
      }
      var headers = <String, List<String>>{};
      for (var entry in res.headers) {
        var key = entry.$1.toLowerCase();
        headers[key] ??= [];
        headers[key]!.add(entry.$2);
      }

      final location = headers['location']?.firstOrNull;
      final isRedirectStatus = const {
        301,
        302,
        303,
        307,
        308,
      }.contains(res.statusCode);
      if (isRedirectStatus &&
          location != null &&
          redirects.length < maxRedirects) {
        final setCookies = headers['set-cookie'];
        if (setCookies != null && setCookies.isNotEmpty) {
          SingleInstanceCookieJar.instance?.saveFromResponseCookieHeader(
            currentUri,
            setCookies,
            sourceKey: sourceKey,
          );
        }
        final nextUri = currentUri.resolve(location);
        final nextMethod =
            (res.statusCode == 303 ||
                ((res.statusCode == 301 || res.statusCode == 302) &&
                    currentMethod.toUpperCase() == 'POST'))
            ? 'GET'
            : currentMethod;
        if (nextMethod != 'GET' && hasStreamBody) {
          return ResponseBody(
            _idleLimited(res.body, options, call),
            res.statusCode,
            statusMessage: _getStatusMessage(res.statusCode),
            isRedirect: redirects.isNotEmpty,
            redirects: redirects,
            headers: headers,
          );
        }
        try {
          await res.body.listen((_) {}).cancel();
        } catch (_) {}
        if (nextMethod == 'GET') {
          hasStreamBody = false;
          if (currentMethod.toUpperCase() != 'GET') {
            // The body is dropped, so its headers must go too; a kept
            // Content-Length makes the server wait for bytes never sent.
            currentHeaders.removeWhere((k, _) {
              final lower = k.toLowerCase();
              return lower == 'content-length' ||
                  lower == 'content-type' ||
                  lower == 'transfer-encoding';
            });
          }
        }
        final crossOrigin =
            nextUri.scheme != currentUri.scheme ||
            nextUri.host.toLowerCase() != currentUri.host.toLowerCase() ||
            nextUri.port != currentUri.port;
        // Cookies the script set by hand stay on same-origin redirects, as
        // reqwest's own redirect handling does; jar cookies win on conflicts
        // because the redirect may just have updated them.
        String? sentCookies;
        currentHeaders.removeWhere((k, v) {
          final lower = k.toLowerCase();
          if (lower == 'cookie') {
            sentCookies = v;
            return true;
          }
          // Credentials must not follow a redirect to another server.
          return crossOrigin &&
              const {
                'authorization',
                'proxy-authorization',
                'x-api-key',
              }.contains(lower);
        });
        final jarCookies = SingleInstanceCookieJar.instance
            ?.loadForRequestCookieHeader(nextUri, sourceKey: sourceKey);
        final merged = _mergeCookieHeaders(
          crossOrigin ? null : sentCookies,
          jarCookies,
        );
        if (merged.isNotEmpty) currentHeaders['cookie'] = merged;
        redirects.add(RedirectRecord(res.statusCode, currentMethod, nextUri));
        currentMethod = nextMethod;
        currentUri = nextUri;
        continue;
      }

      return ResponseBody(
        _idleLimited(res.body, options, call),
        res.statusCode,
        statusMessage: _getStatusMessage(res.statusCode),
        isRedirect: redirects.isNotEmpty,
        redirects: redirects,
        headers: headers,
      );
    }
  }

  static Duration _atLeast(Duration value, Duration minimum) =>
      value > minimum ? value : minimum;

  /// Dio leaves receive-idle limits to the adapter, so a stalled body would
  /// otherwise hang a reader image or a download slot forever.
  static Stream<Uint8List> _idleLimited(
    Stream<Uint8List> body,
    RequestOptions options,
    _RhttpCall call,
  ) {
    final idle = _atLeast(
      options.receiveTimeout ?? Duration.zero,
      const Duration(seconds: 30),
    );
    return body.timeout(
      idle,
      onTimeout: (sink) {
        call.giveUp();
        sink.addError(
          DioException.receiveTimeout(timeout: idle, requestOptions: options),
        );
        sink.close();
      },
    );
  }

  /// Joins two Cookie headers. Names in [override] replace those in [base].
  static String _mergeCookieHeaders(String? base, String? override) {
    final cookies = <String, String>{};
    for (final header in [base, override]) {
      if (header == null) continue;
      for (final part in header.split(';')) {
        final pair = part.trim();
        if (pair.isEmpty) continue;
        final eq = pair.indexOf('=');
        final name = eq < 0 ? pair : pair.substring(0, eq).trim();
        cookies[name] = pair;
      }
    }
    return cookies.values.join('; ');
  }

  static String _getStatusMessage(int statusCode) {
    return switch (statusCode) {
      200 => "OK",
      201 => "Created",
      202 => "Accepted",
      204 => "No Content",
      206 => "Partial Content",
      301 => "Moved Permanently",
      302 => "Found",
      400 => "Invalid Status Code 400: The Request is invalid.",
      401 => "Invalid Status Code 401: The Request is unauthorized.",
      403 =>
        "Invalid Status Code 403: No permission to access the resource. Check your account or network.",
      404 => "Invalid Status Code 404: Not found.",
      429 =>
        "Invalid Status Code 429: Too many requests. Please try again later.",
      _ => "Invalid Status Code $statusCode",
    };
  }
}
