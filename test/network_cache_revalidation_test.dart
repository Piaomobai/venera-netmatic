import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/network/cache.dart';

class _Server implements HttpClientAdapter {
  final methods = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    methods.add(options.method);
    return ResponseBody.fromString('too many requests', 429);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('an expired entry costs one request, also when rate limited', () async {
    final uri = Uri.parse('https://cache.example/list');
    final cache = NetworkCacheManager();
    addTearDown(cache.clear);
    cache.setCache(
      NetworkCache(
        uri: uri,
        requestHeaders: const {},
        responseHeaders: const {},
        data: 'old',
        time: DateTime.now().subtract(const Duration(minutes: 10)),
        size: 3,
      ),
    );
    final server = _Server();
    final dio = Dio(BaseOptions(validateStatus: (_) => true))
      ..httpClientAdapter = server
      ..interceptors.add(cache);
    final response = await dio.getUri<String>(uri);
    expect(response.statusCode, 429);
    expect(server.methods, ['GET']);
  });
}
