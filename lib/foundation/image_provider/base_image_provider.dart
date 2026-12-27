import 'dart:async' show Future, StreamController, scheduleMicrotask;
import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui show Codec;
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:venera_netmatic/foundation/cache_manager.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/network/images.dart';

abstract class BaseImageProvider<T extends BaseImageProvider<T>>
    extends ImageProvider<T> {
  const BaseImageProvider();

  static const int maxImagePixel = 2560 * 1440;

  static TargetImageSize _getTargetSize(int width, int height) {
    // ignore invalid size
    if (width <= 0 || height <= 0) {
      return TargetImageSize(width: width, height: height);
    }
    // ignore too wide or too tall image
    final imageRatio = width / height;
    if (imageRatio > 2 || imageRatio < 0.5) {
      return TargetImageSize(width: width, height: height);
    }
    // resize if too large
    if (width * height > maxImagePixel) {
      final ratio = sqrt(maxImagePixel / (width * height));
      return TargetImageSize(
        width: (width * ratio).round(),
        height: (height * ratio).round(),
      );
    }
    return TargetImageSize(width: width, height: height);
  }

  /// Above this many pixels an image is scaled down even when resizing is off:
  /// decoded at full size it takes hundreds of megabytes and the system kills
  /// the app. Saving and exporting still use the original file.
  static const int hugeImagePixel = 64 * 1000 * 1000;

  /// The largest side the Impeller renderer of Android, iOS and macOS can hold
  /// on current GPUs. It clamps width and height separately, so an image
  /// longer than this comes out squashed unless both are scaled down here.
  static const int maxTextureSide = 16384;

  static TargetImageSize capHugeImage(int width, int height, {int? maxSide}) {
    if (width <= 0 || height <= 0) {
      return TargetImageSize(width: width, height: height);
    }
    final limit =
        maxSide ??
        switch (defaultTargetPlatform) {
          TargetPlatform.android ||
          TargetPlatform.iOS ||
          TargetPlatform.macOS => maxTextureSide,
          // The desktop Skia renderer splits long images by itself.
          _ => null,
        };
    var ratio = 1.0;
    if (width * height > hugeImagePixel) {
      ratio = sqrt(hugeImagePixel / (width * height));
    }
    if (limit != null && max(width, height) * ratio > limit) {
      ratio = limit / max(width, height);
    }
    if (ratio == 1.0) {
      return TargetImageSize(width: width, height: height);
    }
    return TargetImageSize(
      width: (width * ratio).floor(),
      height: (height * ratio).floor(),
    );
  }

  @override
  ImageStreamCompleter loadImage(T key, ImageDecoderCallback decode) {
    final chunkEvents = StreamController<ImageChunkEvent>();
    final completer = MultiFrameImageStreamCompleter(
      codec: _loadBufferAsync(key, chunkEvents, decode),
      chunkEvents: chunkEvents.stream,
      scale: 1.0,
      informationCollector: () sync* {
        yield DiagnosticsProperty<ImageProvider>(
          'Image provider: $this \n Image key: $key',
          this,
          style: DiagnosticsTreeStyle.errorProperty,
        );
      },
    );
    // The page may be gone by the time loading fails. The failure is logged
    // below either way, so it is not an unhandled one.
    completer.addEphemeralErrorListener((_, _) {});
    return completer;
  }

  Future<ui.Codec> _loadBufferAsync(
    T key,
    StreamController<ImageChunkEvent> chunkEvents,
    ImageDecoderCallback decode,
  ) async {
    try {
      int retryTime = 1;

      bool stop = false;

      chunkEvents.onCancel = () {
        stop = true;
      };

      Uint8List? data;

      while (data == null && !stop) {
        try {
          data = await load(chunkEvents, () {
            if (stop) {
              throw const _ImageLoadingStopException();
            }
          });
        } on _ImageLoadingStopException {
          rethrow;
        } on NoImageUrlException {
          rethrow;
        } catch (e) {
          if (e.toString().contains("Invalid Status Code: 404")) {
            rethrow;
          }
          if (e.toString().contains("Invalid Status Code: 403")) {
            rethrow;
          }
          if (e.toString().contains("handshake")) {
            if (retryTime < 5) {
              retryTime = 5;
            }
          }
          retryTime <<= 1;
          if (retryTime > (1 << 3) || stop) {
            rethrow;
          }
          await Future.delayed(Duration(seconds: retryTime));
        }
      }

      if (stop) {
        throw const _ImageLoadingStopException();
      }

      if (data!.isEmpty) {
        throw Exception("Empty image data");
      }

      try {
        final buffer = await ImmutableBuffer.fromUint8List(data);
        return await decode(
          buffer,
          getTargetSize: enableResize
              ? _getResizedSize
              : (width, height) => capHugeImage(width, height),
        );
      } catch (e) {
        // Remove the bytes that failed to decode, so a retry downloads the
        // image again instead of reading the same broken cache entry.
        final cacheKey = this.cacheKey;
        if (cacheKey != null) await CacheManager().delete(cacheKey);
        if (data.length < 2 * 1024) {
          // data is too short, it's likely that the data is text, not image
          try {
            var text = const Utf8Codec(
              allowMalformed: false,
            ).decoder.convert(data);
            throw Exception("Expected image data, but got text: $text");
          } catch (e) {
            // ignore
          }
        }
        rethrow;
      }
    } on _ImageLoadingStopException {
      rethrow;
    } catch (e, s) {
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
      // Having no picture is not a failure worth a log entry.
      if (e is! NoImageUrlException) Log.error("Image Loading", e, s);
      rethrow;
    } finally {
      chunkEvents.close();
    }
  }

  Future<Uint8List> load(
    StreamController<ImageChunkEvent> chunkEvents,
    void Function() checkStop,
  );

  String get key;

  /// The disk cache key of the downloaded bytes, when this provider loads
  /// through the image cache. It differs from [key], which also identifies
  /// decode options such as resizing.
  String? get cacheKey => null;

  @override
  bool operator ==(Object other) {
    return other is BaseImageProvider<T> && key == other.key;
  }

  @override
  int get hashCode => key.hashCode;

  static TargetImageSize _getResizedSize(int width, int height) {
    final size = _getTargetSize(width, height);
    return capHugeImage(size.width ?? width, size.height ?? height);
  }

  @override
  String toString() {
    return "$runtimeType($key)";
  }

  bool get enableResize => false;
}

typedef FileDecoderCallback = Future<ui.Codec> Function(Uint8List);

class _ImageLoadingStopException implements Exception {
  const _ImageLoadingStopException();
}
