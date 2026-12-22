import 'dart:async';

import 'package:flutter/material.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/context.dart';
import 'package:venera_netmatic/foundation/nas/nas_connection.dart';
import 'package:venera_netmatic/foundation/nas/nas_manager.dart';
import 'package:venera_netmatic/foundation/widget_utils.dart';
import 'package:venera_netmatic/utils/translations.dart';

class DownloadDestination {
  const DownloadDestination.local() : nasConnectionId = null;
  const DownloadDestination.nas(this.nasConnectionId);

  final String? nasConnectionId;
}

/// The remembered answer to "where should downloads go". It stays on this
/// device (it is not synced): a NAS reachable here may not be elsewhere.
const _rememberedKey = 'downloadDestination';

/// The remembered value that means "local storage".
const rememberedLocalDestination = 'local';

/// Tells whether a remembered connection answers; replaced in tests, where the
/// fake clock and real sockets do not mix.
@visibleForTesting
Future<void> Function(NasConnection) checkNasReachable = (connection) =>
    NasManager.instance.testConnection(connection);

/// null: ask every time. Otherwise [rememberedLocalDestination] or the id of
/// a NAS connection.
String? get rememberedDownloadDestination {
  final value = appdata.implicitData[_rememberedKey];
  return value is String && value.isNotEmpty ? value : null;
}

Future<void> rememberDownloadDestination(String? value) {
  if (value == null) {
    appdata.implicitData.remove(_rememberedKey);
  } else {
    appdata.implicitData[_rememberedKey] = value;
  }
  return appdata.writeImplicitData();
}

/// Where the next download goes, or null when the user cancelled.
///
/// A remembered NAS is checked first. While it cannot be reached the question
/// is asked again, so downloads do not silently queue up for an upload that
/// is going to fail.
Future<DownloadDestination?> selectDownloadDestination(
  BuildContext context,
) async {
  final manager = NasManager.instance;
  final connections = manager.connections;
  if (connections.isEmpty) return const DownloadDestination.local();

  String? unreachable;
  final remembered = rememberedDownloadDestination;
  if (remembered == rememberedLocalDestination) {
    return const DownloadDestination.local();
  }
  if (remembered != null) {
    final connection = manager.find(remembered);
    if (connection == null) {
      // The connection was deleted.
      await rememberDownloadDestination(null);
    } else {
      if (!context.mounted) return null;
      final reachable = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _NasCheckDialog(connection: connection),
      );
      if (reachable == null) return null;
      if (reachable) return DownloadDestination.nas(connection.id);
      unreachable = connection.name;
    }
  }
  if (!context.mounted) return null;

  var selected = unreachable == null ? manager.defaultConnectionId : null;
  var remember = false;
  return showDialog<DownloadDestination>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) => ContentDialog(
        title: 'Download destination'.tl,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (unreachable != null)
              Text(
                'Cannot reach @a right now. Choose where to save this time.'
                    .tlParams({'a': unreachable}),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ).paddingHorizontal(16).paddingBottom(8),
            Text(
              'NAS downloads keep a local copy for reading and recovery.'.tl,
            ).paddingHorizontal(16),
            const SizedBox(height: 8),
            RadioGroup<String?>(
              groupValue: selected,
              onChanged: (value) => setState(() => selected = value),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RadioListTile<String?>(
                    value: null,
                    title: Text('Local storage'.tl),
                  ),
                  for (final connection in connections)
                    RadioListTile<String?>(
                      value: connection.id,
                      title: Text(connection.name),
                      subtitle: Text(
                        '${connection.protocol.name.toUpperCase()} · '
                        '${connection.host}',
                      ),
                    ),
                ],
              ),
            ),
            const Divider(),
            CheckboxListTile(
              key: const Key('remember-destination'),
              value: remember,
              onChanged: (value) => setState(() => remember = value ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              title: Text('Remember my choice'.tl),
              subtitle: Text('Can be changed in the NAS storage settings'.tl),
            ),
          ],
        ),
        actions: [
          Button.filled(
            onPressed: () {
              if (remember) {
                unawaited(
                  rememberDownloadDestination(
                    selected ?? rememberedLocalDestination,
                  ),
                );
              }
              Navigator.pop(
                dialogContext,
                selected == null
                    ? const DownloadDestination.local()
                    : DownloadDestination.nas(selected),
              );
            },
            child: Text('Confirm'.tl),
          ),
        ],
      ),
    ),
  );
}

/// Pops true or false once the connection test ends, or null when closed.
class _NasCheckDialog extends StatefulWidget {
  const _NasCheckDialog({required this.connection});

  final NasConnection connection;

  @override
  State<_NasCheckDialog> createState() => _NasCheckDialogState();
}

class _NasCheckDialogState extends State<_NasCheckDialog> {
  static const _timeout = Duration(seconds: 10);

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    var reachable = false;
    try {
      await checkNasReachable(widget.connection).timeout(_timeout);
      reachable = true;
    } catch (_) {
      // Unreachable, refused or timed out: ask the user instead.
    }
    // Not current: the user already closed it.
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      Navigator.pop(context, reachable);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ContentDialog(
      title: 'Checking NAS connection'.tl,
      content: const LinearProgressIndicator()
          .paddingHorizontal(16)
          .paddingVertical(16),
    );
  }
}

Future<String?> selectNasConnection(BuildContext context) async {
  final manager = NasManager.instance;
  final connections = manager.connections;
  if (connections.isEmpty) {
    if (context.mounted) {
      context.showMessage(message: 'No NAS connections yet'.tl);
    }
    return null;
  }
  var selected = manager.defaultConnectionId;
  if (selected == null || !connections.any((item) => item.id == selected)) {
    selected = connections.first.id;
  }
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) => ContentDialog(
        title: 'Select NAS connection'.tl,
        content: RadioGroup<String>(
          groupValue: selected,
          onChanged: (value) {
            if (value != null) setState(() => selected = value);
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final connection in connections)
                RadioListTile<String>(
                  value: connection.id,
                  title: Text(connection.name),
                  subtitle: Text(
                    '${connection.protocol.name.toUpperCase()} · ${connection.host}',
                  ),
                ),
            ],
          ),
        ),
        actions: [
          Button.filled(
            onPressed: () => Navigator.pop(dialogContext, selected),
            child: Text('Confirm'.tl),
          ),
        ],
      ),
    ),
  );
}
