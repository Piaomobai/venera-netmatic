import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:venera_netmatic/foundation/cache_manager.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/utils/image.dart';
import 'package:venera_netmatic/network/user_agent.dart';

import 'app_dio.dart';

abstract class ImageDownloader {
  static Stream<ImageDownloadProgress> loadThumbnail(
    String url,
    String? sourceKey, [
    String? cid,
    CancelToken? cancelToken,
  ]) async* {
    // A comic, comment or avatar without a picture has an empty address. There
    // is nothing to request.
    if (url.trim().isEmpty) throw const NoImageUrlException();
    final cacheKey = "$url@$sourceKey${cid != null ? '@$cid' : ''}";
    final cache = await CacheManager().findCache(cacheKey);

    if (cache != null) {
      var data = await cache.readAsBytes();
      yield ImageDownloadProgress(
        currentBytes: data.length,
        totalBytes: data.length,
        imageBytes: data,
      );
      return;
    }

    var configs = <String, dynamic>{};
    if (sourceKey != null) {
      var comicSource = ComicSource.find(sourceKey);
      configs = (await comicSource?.getThumbnailLoadingConfig?.call(url)) ?? {};
    }
    configs['headers'] ??= {};
    if (configs['headers']['user-agent'] == null &&
        configs['headers']['User-Agent'] == null) {
      configs['headers']['user-agent'] = defaultUserAgent(
        (configs['url'] as String?) ?? url,
      );
    }

    if (((configs['url'] as String?) ?? url).startsWith('cover.') &&
        sourceKey != null) {
      var comicSource = ComicSource.find(sourceKey);
      if (comicSource != null) {
        var comicInfo = await comicSource.loadComicInfo!(cid!);
        yield* loadThumbnail(
          comicInfo.data.cover,
          sourceKey,
          null,
          cancelToken,
        );
        return;
      }
    }

    var dio = AppDio(
      BaseOptions(
        headers: Map<String, dynamic>.from(configs['headers']),
        method: configs['method'] ?? 'GET',
        responseType: ResponseType.stream,
      ),
    );

    String requestUrl = configs['url'] ?? url;
    if (requestUrl.startsWith('//')) {
      requestUrl = 'https:$requestUrl';
    }
    var req = await dio.request<ResponseBody>(
      requestUrl,
      data: configs['data'],
      cancelToken: cancelToken,
    );
    var stream = req.data?.stream ?? (throw "Error: Empty response body.");
    int? expectedBytes = req.data!.contentLength;
    if (expectedBytes == -1) {
      expectedBytes = null;
    }
    // A growable List<int> costs several bytes per byte; large webtoon strips
    // would briefly need many times their size.
    final builder = BytesBuilder(copy: false);
    await for (var data in stream) {
      builder.add(data);
      if (expectedBytes != null) {
        yield ImageDownloadProgress(
          currentBytes: builder.length,
          totalBytes: expectedBytes,
        );
      }
    }
    var buffer = builder.takeBytes();

    final onResponse = configs['onResponse'];
    if (onResponse is JSInvokable) {
      try {
        dynamic result = onResponse([buffer]);
        if (result is Future) result = await result;
        if (result is! List<int>) {
          throw "Error: Invalid onResponse result.";
        }
        buffer = result is Uint8List ? result : Uint8List.fromList(result);
      } finally {
        onResponse.free();
      }
    }

    _checkNotWebPage(buffer);
    await CacheManager().writeCache(cacheKey, buffer);
    yield ImageDownloadProgress(
      currentBytes: buffer.length,
      totalBytes: buffer.length,
      imageBytes: buffer,
    );
  }

  /// A server that answers with an error page or nothing and status 200 must
  /// not get that cached as the image, or saved into a download.
  static void _checkNotWebPage(Uint8List data) {
    if (data.isEmpty) throw "Error: Empty response body.";
    final head = data.length > 512 ? data.sublist(0, 512) : data;
    var i = 0;
    while (i < head.length &&
        const [9, 10, 13, 32, 0xEF, 0xBB, 0xBF].contains(head[i])) {
      i++;
    }
    if (i >= head.length || (head[i] != 0x3C && head[i] != 0x7B)) return;
    if (head.contains(0)) return;
    final text = String.fromCharCodes(head.sublist(i)).toLowerCase();
    if (text.startsWith('<!doctype html') ||
        text.startsWith('<html') ||
        text.startsWith('<head') ||
        text.startsWith('<body') ||
        text.startsWith('{')) {
      throw "Error: The server returned a web page instead of an image.";
    }
  }

  static final _loadingImages =
      <String, _StreamWrapper<ImageDownloadProgress>>{};

  /// Cancel all loading images.
  static void cancelAllLoadingImages() {
    for (var wrapper in _loadingImages.values) {
      wrapper.cancel();
    }
    _loadingImages.clear();
  }

  /// Load a comic image from the network or cache.
  /// The function will prevent multiple requests for the same image.
  static Stream<ImageDownloadProgress> loadComicImage(
    String imageKey,
    String? sourceKey,
    String cid,
    String eid,
  ) {
    final cacheKey = "$imageKey@$sourceKey@$cid@$eid";
    if (_loadingImages.containsKey(cacheKey)) {
      return _loadingImages[cacheKey]!.stream;
    }
    final stream = _StreamWrapper<ImageDownloadProgress>(
      _loadComicImage(imageKey, sourceKey, cid, eid),
      (wrapper) {
        _loadingImages.remove(cacheKey);
      },
    );
    _loadingImages[cacheKey] = stream;
    return stream.stream;
  }

  /// The bytes of a comic image, from the cache or downloaded again when the
  /// cache entry has been evicted (saving or sharing a page from the reader).
  static Future<Uint8List> comicImageBytes(
    String imageKey,
    String? sourceKey,
    String cid,
    String eid,
  ) async {
    await for (final progress in loadComicImage(
      imageKey,
      sourceKey,
      cid,
      eid,
    )) {
      if (progress.imageBytes != null) return progress.imageBytes!;
    }
    throw "Error: Empty response body.";
  }

  static Stream<ImageDownloadProgress> loadComicImageUnwrapped(
    String imageKey,
    String? sourceKey,
    String cid,
    String eid, {
    CancelToken? cancelToken,
  }) {
    return _loadComicImage(
      imageKey,
      sourceKey,
      cid,
      eid,
      cancelToken: cancelToken,
    );
  }

  static Stream<ImageDownloadProgress> _loadComicImage(
    String imageKey,
    String? sourceKey,
    String cid,
    String eid, {
    CancelToken? cancelToken,
  }) async* {
    final cacheKey = "$imageKey@$sourceKey@$cid@$eid";
    final cache = await CacheManager().findCache(cacheKey);

    if (cache != null) {
      var data = await cache.readAsBytes();
      yield ImageDownloadProgress(
        currentBytes: data.length,
        totalBytes: data.length,
        imageBytes: data,
      );
      return;
    }

    final bytesLoader = sourceKey == null
        ? null
        : ComicSource.find(sourceKey)?.imageBytesLoader;
    if (bytesLoader != null) {
      final data = await bytesLoader(
        imageKey,
        cid,
        eid,
        cancelToken: cancelToken,
      );
      if (cancelToken?.isCancelled ?? false) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: imageKey),
          reason: cancelToken!.cancelError?.message,
        );
      }
      _checkNotWebPage(data);
      await CacheManager().writeCache(cacheKey, data);
      yield ImageDownloadProgress(
        currentBytes: data.length,
        totalBytes: data.length,
        imageBytes: data,
      );
      return;
    }

    Future<Map<String, dynamic>?> Function()? onLoadFailed;

    var configs = <String, dynamic>{};
    if (sourceKey != null) {
      var comicSource = ComicSource.find(sourceKey);
      configs =
          (await comicSource!.getImageLoadingConfig?.call(
            imageKey,
            cid,
            eid,
          )) ??
          {};
    }
    var retryLimit = 5;
    while (true) {
      try {
        configs['headers'] ??= {
          'user-agent': defaultUserAgent(
            (configs['url'] as String?) ?? imageKey,
          ),
        };

        if (configs['onLoadFailed'] is JSInvokable) {
          onLoadFailed = () async {
            dynamic result = (configs['onLoadFailed'] as JSInvokable)([]);
            if (result is Future) {
              result = await result;
            }
            if (result is! Map<String, dynamic>) return null;
            return result;
          };
        }

        var dio = AppDio(
          BaseOptions(
            headers: configs['headers'],
            method: configs['method'] ?? 'GET',
            responseType: ResponseType.stream,
          ),
        );

        var req = await dio.request<ResponseBody>(
          configs['url'] ?? imageKey,
          data: configs['data'],
          cancelToken: cancelToken,
        );
        var stream = req.data?.stream ?? (throw "Error: Empty response body.");
        int? expectedBytes = req.data!.contentLength;
        if (expectedBytes == -1) {
          expectedBytes = null;
        }
        final builder = BytesBuilder(copy: false);
        await for (var data in stream) {
          builder.add(data);
          yield ImageDownloadProgress(
            currentBytes: builder.length,
            totalBytes: expectedBytes,
          );
        }
        Uint8List data = builder.takeBytes();

        final onResponse = configs['onResponse'];
        if (onResponse is JSInvokable) {
          try {
            dynamic result = onResponse([data]);
            if (result is Future) {
              result = await result;
            }
            if (result is List<int>) {
              data = result is Uint8List ? result : Uint8List.fromList(result);
            } else {
              throw "Error: Invalid onResponse result.";
            }
          } finally {
            onResponse.free();
          }
        }

        if (configs['modifyImage'] != null) {
          var newData = await modifyImageWithScript(
            data,
            configs['modifyImage'],
          );
          data = newData;
        }

        _checkNotWebPage(data);
        await CacheManager().writeCache(cacheKey, data);
        yield ImageDownloadProgress(
          currentBytes: data.length,
          totalBytes: data.length,
          imageBytes: data,
        );
        return;
      } catch (e) {
        if (cancelToken?.isCancelled == true) rethrow;
        if (retryLimit < 0 || onLoadFailed == null) {
          rethrow;
        }
        var newConfig = await onLoadFailed();
        (configs['onLoadFailed'] as JSInvokable).free();
        onLoadFailed = null;
        if (newConfig == null) {
          rethrow;
        }
        configs = newConfig;
        retryLimit--;
      } finally {
        if (onLoadFailed != null) {
          (configs['onLoadFailed'] as JSInvokable).free();
        }
      }
    }
  }
}

/// A wrapper class for a stream that
/// allows multiple listeners to listen to the same stream.
class _StreamWrapper<T> {
  final Stream<T> _stream;

  final List<StreamController> controllers = [];

  final void Function(_StreamWrapper<T> wrapper) onClosed;

  bool isClosed = false;

  _StreamWrapper(this._stream, this.onClosed) {
    _listen();
  }

  void _listen() async {
    try {
      await for (var data in _stream) {
        if (isClosed) {
          break;
        }
        for (var controller in controllers) {
          if (!controller.isClosed) {
            controller.add(data);
          }
        }
      }
    } catch (e) {
      for (var controller in controllers) {
        if (!controller.isClosed) {
          controller.addError(e);
        }
      }
    } finally {
      for (var controller in controllers) {
        if (!controller.isClosed) {
          controller.close();
        }
      }
    }
    controllers.clear();
    isClosed = true;
    onClosed(this);
  }

  Stream<T> get stream {
    if (isClosed) {
      throw Exception('Stream is closed');
    }
    var controller = StreamController<T>();
    controllers.add(controller);
    controller.onCancel = () {
      controllers.remove(controller);
    };
    return controller.stream;
  }

  void cancel() {
    for (var controller in controllers) {
      controller.close();
    }
    controllers.clear();
    isClosed = true;
  }
}

class ImageDownloadProgress {
  final int currentBytes;

  final int? totalBytes;

  final Uint8List? imageBytes;

  const ImageDownloadProgress({
    required this.currentBytes,
    required this.totalBytes,
    this.imageBytes,
  });
}

class NoImageUrlException implements Exception {
  const NoImageUrlException();

  @override
  String toString() => "Error: No image address.";
}
