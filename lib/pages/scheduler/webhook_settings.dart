import 'package:flutter/material.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/notify/webhook_notifier.dart';
import 'package:venera_netmatic/utils/translations.dart';

/// 定时任务页的“结果推送”设置：与 Headless `notify set` 共用同一份设置。
Future<void> showWebhookSettings(BuildContext context) {
  return showDialog(
    context: context,
    builder: (context) => const _WebhookSettingsDialog(),
  );
}

class _WebhookSettingsDialog extends StatefulWidget {
  const _WebhookSettingsDialog();

  @override
  State<_WebhookSettingsDialog> createState() => _WebhookSettingsDialogState();
}

class _WebhookSettingsDialogState extends State<_WebhookSettingsDialog> {
  late final TextEditingController url;
  late final TextEditingController chatId;
  var format = 'generic';
  var enabled = true;
  var events = <String>{...WebhookNotifier.defaultEvents};
  String? error;
  var testing = false;

  static const _eventLabels = {
    'taskFailed': 'Task failed',
    'taskSucceeded': 'Task succeeded',
    'updatesFound': 'New chapters found',
  };

  static const _formatLabels = {
    'generic': 'Generic JSON',
    'ntfy': 'ntfy',
    'telegram': 'Telegram',
    'bark': 'Bark',
  };

  @override
  void initState() {
    super.initState();
    final c = WebhookNotifier.config;
    url = TextEditingController(text: c?['url'] as String? ?? '');
    chatId = TextEditingController(text: c?['chatId'] as String? ?? '');
    if (c != null) {
      format = c['format'] as String? ?? 'generic';
      enabled = c['enabled'] != false;
      final list = c['events'];
      if (list is List) events = list.whereType<String>().toSet();
    }
  }

  @override
  void dispose() {
    url.dispose();
    chatId.dispose();
    super.dispose();
  }

  Map<String, dynamic>? _build() {
    try {
      return WebhookNotifier.normalize(
        url: url.text,
        format: format,
        chatId: chatId.text,
        subscribedEvents: events.toList(),
        enabled: enabled,
      );
    } on ArgumentError catch (e) {
      setState(() => error = '${e.message}'.tl);
      return null;
    }
  }

  Future<void> _save() async {
    if (url.text.trim().isEmpty) {
      appdata.settings[WebhookNotifier.settingsKey] = null;
      await appdata.saveData();
      if (mounted) context.pop();
      return;
    }
    final value = _build();
    if (value == null) return;
    appdata.settings[WebhookNotifier.settingsKey] = value;
    await appdata.saveData();
    if (mounted) context.pop();
  }

  Future<void> _test() async {
    final value = _build();
    if (value == null) return;
    setState(() {
      testing = true;
      error = null;
    });
    try {
      await WebhookNotifier.send(
        value,
        'test',
        'Venera Netmatic',
        'Webhook test'.tl,
        data: {'test': true},
      );
      App.rootContext.showMessage(message: 'Test sent'.tl);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ContentDialog(
      title: 'Result notifications'.tl,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Send scheduled task results and new chapters to a webhook. Leave the address empty to turn it off.'
                .tl,
          ).paddingBottom(12),
          TextField(
            controller: url,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              label: Text('Webhook address'.tl),
              hintText: 'https://ntfy.sh/my-topic',
            ),
            onChanged: (_) => setState(() => error = null),
          ).paddingBottom(12),
          DropdownButtonFormField<String>(
            initialValue: format,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              label: Text('Format'.tl),
            ),
            items: [
              for (final f in WebhookNotifier.formats)
                DropdownMenuItem(value: f, child: Text(_formatLabels[f]!.tl)),
            ],
            onChanged: (v) => setState(() {
              format = v ?? 'generic';
              error = null;
            }),
          ).paddingBottom(12),
          if (format == 'telegram')
            TextField(
              controller: chatId,
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                label: Text('Telegram chat ID'.tl),
              ),
            ).paddingBottom(12),
          for (final e in WebhookNotifier.events)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: events.contains(e),
              title: Text(_eventLabels[e]!.tl),
              onChanged: (v) => setState(() {
                v == true ? events.add(e) : events.remove(e);
              }),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: enabled,
            title: Text('Enabled'.tl),
            onChanged: (v) => setState(() => enabled = v),
          ),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ).paddingHorizontal(16),
      actions: [
        Button.text(
          isLoading: testing,
          onPressed: _test,
          child: Text('Test'.tl),
        ),
        Button.filled(onPressed: _save, child: Text('Save'.tl)),
      ],
    );
  }
}
