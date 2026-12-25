import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/process_lock.dart';
import 'package:venera_netmatic/utils/startup_trace.dart';

/// Runs [init] and reports whether the app may continue. If it fails, or takes
/// longer than [patience], [show] puts a [StartupScreen] up, so the launch
/// screen is never the last thing the user sees. A slow start that does finish
/// still returns true.
Future<bool> initWithStartupScreen(
  Future<void> Function() init, {
  Duration patience = const Duration(seconds: 15),
  required void Function(Widget screen) show,
}) async {
  var shown = false;
  void showScreen() {
    if (shown) return;
    shown = true;
    show(const StartupScreen());
  }

  final watchdog = Timer(patience, () {
    StartupTrace.add('still waiting for: ${StartupTrace.pending.join(', ')}');
    showScreen();
  });
  try {
    await init();
    return true;
  } on AppBusyException {
    rethrow;
  } catch (e, s) {
    StartupTrace.add('startup failed: $e\n$s');
    showScreen();
    return false;
  } finally {
    watchdog.cancel();
  }
}

/// The steps so far and the errors logged, ready to copy into a bug report.
String startupReport() {
  final errors = Log.logs
      .where((log) => log.level == LogLevel.error)
      .take(20)
      .map((log) => '${log.title}: ${log.content}');
  return [
    'Venera Netmatic ${App.version}',
    ...StartupTrace.lines,
    if (StartupTrace.pending.isNotEmpty)
      'waiting for: ${StartupTrace.pending.join(', ')}',
    ...errors,
  ].join('\n');
}

/// Shown instead of a blank screen. It uses no settings, translations or app
/// theme, any of which may be what failed to load.
class StartupScreen extends StatefulWidget {
  const StartupScreen({super.key});

  @override
  State<StartupScreen> createState() => _StartupScreenState();
}

class _StartupScreenState extends State<StartupScreen> {
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    _refresh = Timer.periodic(const Duration(seconds: 2), (_) {
      setState(() {});
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final report = startupReport();
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '启动未能完成。请复制下面的内容反馈给开发者。\n'
                  'Startup did not finish. Please copy the text below into a '
                  'bug report.',
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: startupReport()));
                  },
                  child: const Text('复制 / Copy'),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: SingleChildScrollView(child: SelectableText(report)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
