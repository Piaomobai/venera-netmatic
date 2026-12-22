import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/pages/nas_download_target_dialog.dart';
import 'package:venera_netmatic/utils/translations.dart';

/// Nothing listens on port 1, so this NAS is always "disconnected".
const _offlineNas = {
  'id': 'away',
  'name': 'Away NAS',
  'protocol': 'webdav',
  'host': 'http://127.0.0.1:1/dav',
};

void main() {
  late Directory root;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('download-destination-');
    App.dataPath = App.cachePath = root.path;
    App.isInitialized = true;
    Log.isMuted = true;
    AppTranslation.translations = {'zh_CN': {}, 'zh_TW': {}};
    await appdata.init();
    appdata.settings['nasConnections'] = [_offlineNas];
    appdata.settings['defaultNasConnectionId'] = 'away';
  });

  tearDownAll(() async {
    appdata.settings['nasConnections'] = [];
    await root.delete(recursive: true);
  });

  setUp(() {
    appdata.implicitData.remove('downloadDestination');
  });

  /// Opens the question from a button and returns what it answered.
  Future<List<DownloadDestination?>> ask(WidgetTester tester) async {
    final answers = <DownloadDestination?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                answers.add(await selectDownloadDestination(context)),
            child: const Text('download'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('download'));
    return answers;
  }

  /// Lets the connection test of a remembered NAS fail for real.
  Future<void> waitForDialog(WidgetTester tester) async {
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('Download destination').evaluate().isNotEmpty) return;
    }
    fail('the question was not asked');
  }

  testWidgets('a remembered local choice is used without asking', (
    tester,
  ) async {
    appdata.implicitData['downloadDestination'] = 'local';
    final answers = await ask(tester);
    await tester.pumpAndSettle();
    expect(answers.single!.nasConnectionId, isNull);
    expect(find.text('Download destination'), findsNothing);
  });

  testWidgets('a deleted remembered connection is asked about again', (
    tester,
  ) async {
    appdata.implicitData['downloadDestination'] = 'deleted';
    await tester.runAsync(() async {
      await ask(tester);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    expect(find.text('Download destination'), findsOneWidget);
    expect(rememberedDownloadDestination, isNull);
  });

  testWidgets('an unreachable remembered NAS asks again and offers local', (
    tester,
  ) async {
    appdata.implicitData['downloadDestination'] = 'away';
    late List<DownloadDestination?> answers;
    await tester.runAsync(() async => answers = await ask(tester));
    await waitForDialog(tester);
    await tester.pumpAndSettle();
    expect(find.textContaining('Cannot reach Away NAS'), findsOneWidget);

    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    // Local was preselected, and the remembered NAS is kept for next time.
    expect(answers.single!.nasConnectionId, isNull);
    expect(rememberedDownloadDestination, 'away');
  });

  testWidgets('a reachable remembered NAS is used without asking', (
    tester,
  ) async {
    final original = checkNasReachable;
    addTearDown(() => checkNasReachable = original);
    final checked = <String>[];
    checkNasReachable = (connection) async => checked.add(connection.id);
    appdata.implicitData['downloadDestination'] = 'away';

    final answers = await ask(tester);
    await tester.pumpAndSettle();
    expect(checked, ['away']);
    expect(answers.single!.nasConnectionId, 'away');
    expect(find.text('Download destination'), findsNothing);
  });
}
