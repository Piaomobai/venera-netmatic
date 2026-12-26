import 'dart:async';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/network/app_dio.dart';

/// 任务结果推送（Webhook）。
///
/// 定时任务结束、追更检查发现新章节时，向用户配置的地址发送通知。
/// GUI 各平台与 Headless 共用同一份设置 `taskNotifyWebhook`，该设置不随
/// WebDAV 同步（地址中常含密钥，且多台设备同时推送会重复）。
///
/// 支持的格式：
/// - `generic`：POST JSON `{event, title, message, app, time, data}`；
/// - `ntfy`：地址为 `https://ntfy.sh/主题`，以 JSON 发布；
/// - `telegram`：地址为 `https://api.telegram.org/bot<TOKEN>`（可带
///   `/sendMessage`），另需 `chatId`；
/// - `bark`：地址为 `https://api.day.app/<KEY>`。
class WebhookNotifier {
  static const settingsKey = 'taskNotifyWebhook';

  static const formats = ['generic', 'ntfy', 'telegram', 'bark'];

  /// 可订阅的事件；未配置时默认推送失败与追更。
  static const events = ['taskFailed', 'taskSucceeded', 'updatesFound'];
  static const defaultEvents = ['taskFailed', 'updatesFound'];

  /// 测试可替换发送函数。
  static Future<void> Function(String url, Object body, Map<String, String>)?
  debugSender;

  static Map<String, dynamic>? get config {
    final value = appdata.settings[settingsKey];
    if (value is! Map) return null;
    return Map<String, dynamic>.from(value);
  }

  /// 校验并返回规范化的设置；无效时抛出带说明的 [ArgumentError]。
  static Map<String, dynamic> normalize({
    required String url,
    String format = 'generic',
    String? chatId,
    List<String>? subscribedEvents,
    bool enabled = true,
  }) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty) {
      throw ArgumentError('The webhook must be an http(s) address.');
    }
    if (!formats.contains(format)) {
      throw ArgumentError('Format must be one of ${formats.join(', ')}.');
    }
    if (format == 'telegram' && (chatId == null || chatId.trim().isEmpty)) {
      throw ArgumentError('Telegram needs a chat ID.');
    }
    if (format == 'ntfy' &&
        uri.pathSegments.where((s) => s.isNotEmpty).isEmpty) {
      throw ArgumentError('An ntfy address must end with the topic.');
    }
    final chosen = subscribedEvents ?? defaultEvents;
    final unknown = chosen.where((e) => !events.contains(e)).toList();
    if (unknown.isNotEmpty) {
      throw ArgumentError(
        'Unknown events: ${unknown.join(', ')}. Use ${events.join(', ')}.',
      );
    }
    return {
      'enabled': enabled,
      'url': url.trim(),
      'format': format,
      if (chatId != null && chatId.trim().isNotEmpty) 'chatId': chatId.trim(),
      'events': chosen.toSet().toList(),
    };
  }

  /// 不含地址密钥的设置摘要，供界面和 Headless 输出。
  static Map<String, dynamic> describe([Map<String, dynamic>? value]) {
    final c = value ?? config;
    if (c == null || c['url'] is! String) {
      return {'configured': false, 'availableEvents': events};
    }
    final uri = Uri.tryParse(c['url'] as String);
    return {
      'configured': true,
      'enabled': c['enabled'] != false,
      'format': c['format'] ?? 'generic',
      'host': uri?.host,
      'chatIdSet': c['chatId'] != null,
      'events': c['events'] ?? defaultEvents,
      'availableEvents': events,
    };
  }

  static bool wants(String event) {
    final c = config;
    if (c == null || c['enabled'] == false || c['url'] is! String) {
      return false;
    }
    final subscribed = c['events'];
    final list = subscribed is List
        ? subscribed.whereType<String>().toList()
        : defaultEvents;
    return list.contains(event);
  }

  static final Set<Future<bool>> _pending = {};

  /// 发送通知；未订阅该事件时直接返回 false。失败只记录日志，不影响任务。
  static Future<bool> notify(
    String event,
    String title,
    String message, {
    Map<String, dynamic>? data,
  }) {
    if (!wants(event)) return Future.value(false);
    final future = () async {
      try {
        await send(config!, event, title, message, data: data);
        return true;
      } catch (e, s) {
        Log.error('Webhook', 'Failed to send $event: $e', s);
        return false;
      }
    }();
    _pending.add(future);
    future.whenComplete(() => _pending.remove(future));
    return future;
  }

  /// 等待尚未发送完的通知（Headless 单次命令退出前调用）。
  static Future<void> flush({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_pending.isEmpty) return;
    try {
      await Future.wait(_pending.toList()).timeout(timeout);
    } catch (_) {}
  }

  /// 按设置发送一条通知，失败时抛出异常（用于“测试”按钮和命令）。
  static Future<void> send(
    Map<String, dynamic> c,
    String event,
    String title,
    String message, {
    Map<String, dynamic>? data,
  }) async {
    final url = c['url'] as String;
    final format = c['format'] as String? ?? 'generic';
    String target = url;
    Object body;
    switch (format) {
      case 'ntfy':
        final uri = Uri.parse(url);
        final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
        target = uri
            .replace(pathSegments: segments.take(segments.length - 1))
            .toString();
        if (!target.endsWith('/')) target = '$target/';
        body = {
          'topic': segments.last,
          'title': title,
          'message': message,
          'tags': [event == 'taskFailed' ? 'warning' : 'books'],
        };
      case 'telegram':
        target = url.endsWith('/sendMessage')
            ? url
            : '${url.replaceAll(RegExp(r'/+$'), '')}/sendMessage';
        body = {
          'chat_id': c['chatId'],
          'text': '$title\n$message',
          'disable_web_page_preview': true,
        };
      case 'bark':
        body = {'title': title, 'body': message, 'group': 'Venera Netmatic'};
      default:
        body = {
          'event': event,
          'title': title,
          'message': message,
          'app': 'Venera Netmatic',
          'version': App.version,
          'time': DateTime.now().toUtc().toIso8601String(),
          if (data != null) 'data': data,
        };
    }
    const headers = {'content-type': 'application/json; charset=utf-8'};
    final sender = debugSender;
    if (sender != null) {
      await sender(target, body, headers);
      return;
    }
    final Response<dynamic> res;
    try {
      res = await AppDio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 10),
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          headers: headers,
          validateStatus: (_) => true,
        ),
      ).post<dynamic>(target, data: body);
    } catch (e) {
      // The address holds a token; errors reach the log and API clients.
      final host = Uri.parse(target).host;
      throw Exception('$e'.replaceAll(target, host).replaceAll(url, host));
    }
    final status = res.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw Exception('Webhook returned HTTP $status');
    }
  }

  /// 定时任务结束。
  static Future<bool> taskFinished({
    required String taskId,
    required String taskName,
    required String type,
    required String state,
    String? message,
    String? error,
    Map<String, dynamic>? summary,
  }) {
    final failed = state == 'failed';
    if (!failed && state != 'success') return Future.value(false);
    final event = failed ? 'taskFailed' : 'taskSucceeded';
    final title = failed
        ? 'Venera Netmatic: $taskName failed'
        : 'Venera Netmatic: $taskName finished';
    final text = [?message, ?error].join('\n');
    return notify(
      event,
      title,
      text.isEmpty ? state : text,
      data: {
        'taskId': taskId,
        'taskName': taskName,
        'type': type,
        'state': state,
        'message': ?message,
        'error': ?error,
        'summary': ?summary,
      },
    );
  }

  /// 追更检查发现新章节。
  static Future<bool> updatesFound(String folder, List<String> titles) {
    if (titles.isEmpty) return Future.value(false);
    final shown = titles.take(10).join('\n');
    final more = titles.length > 10 ? '\n…+${titles.length - 10}' : '';
    return notify(
      'updatesFound',
      'Venera Netmatic: ${titles.length} updated in $folder',
      '$shown$more',
      data: {'folder': folder, 'count': titles.length, 'titles': titles},
    );
  }
}
