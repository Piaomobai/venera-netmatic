import 'package:flutter/material.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/data_recovery.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/pages/settings/settings_page.dart';
import 'package:venera_netmatic/utils/data_sync.dart';
import 'package:venera_netmatic/utils/import_comic.dart';
import 'package:venera_netmatic/utils/io.dart';
import 'package:venera_netmatic/utils/translations.dart';

/// Tells the user which of their data files is not in use, where the original
/// is, and how to get the data back.
class DataProblemsCard extends StatelessWidget {
  const DataProblemsCard({super.key});

  @override
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: ListenableBuilder(
        listenable: DataRecovery.instance,
        builder: (context, _) => Column(
          children: [
            for (final problem in DataRecovery.instance.problems)
              _Problem(problem, key: ValueKey((problem.file, problem.kind))),
          ],
        ),
      ),
    );
  }
}

String _nameOf(String file) => switch (file) {
  'history.db' => 'Reading history and image favorites'.tl,
  'local_favorite.db' => 'Favorites'.tl,
  'local.db' => 'Local library list'.tl,
  'appdata.json' => 'Settings'.tl,
  'downloading_tasks.json' => 'Download queue'.tl,
  _ => file,
};

class _Problem extends StatefulWidget {
  const _Problem(this.problem, {super.key});

  final DataProblem problem;

  @override
  State<_Problem> createState() => _ProblemState();
}

class _ProblemState extends State<_Problem> {
  bool busy = false;

  DataProblem get problem => widget.problem;

  bool get damaged => problem.kind == DataProblemKind.damaged;

  String get originalPath => FilePath.join(App.dataPath, problem.keptAs!);

  bool get webdavConfigured {
    final config = appdata.settings['webdav'];
    return config is List && config.length == 3;
  }

  bool get hasCopiesElsewhere =>
      webdavConfigured ||
      (appdata.settings['nasConnections'] as List).isNotEmpty;

  bool get synced => DataRecovery.syncedFiles.contains(problem.file);

  @override
  Widget build(BuildContext context) {
    final name = _nameOf(problem.file);
    final lines = <String>[
      if (problem.file == 'appdata.json')
        'The defaults are in use. To get your settings back, import a backup exported earlier.'
            .tl
      else if (problem.file == 'local.db' && damaged)
        'Your comic files are still there. Restore local downloads to list them again.'
            .tl
      else if (problem.file == 'downloading_tasks.json')
        'The queue is empty now. Add the downloads again.'.tl
      else if (damaged)
        'A new, empty one is in use. Restore it from a WebDAV backup or a file exported earlier.'
            .tl
      else
        switch (problem.kind) {
          DataProblemKind.busy =>
            'Another program is using the file. Close it, then restart the app.'
                .tl,
          DataProblemKind.diskFull =>
            'Storage is full. Free up space, then restart the app.'.tl,
          _ => 'Restart the app to try again.'.tl,
        },
      if (!damaged)
        'The file has not been changed. Changes made now are not saved.'.tl,
      if (synced && (!damaged || hasCopiesElsewhere))
        'WebDAV sync and NAS app data backup are paused.'.tl,
    ];
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(color: context.colorScheme.onErrorContainer),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              (damaged ? '@name could not be read' : '@name is unavailable')
                  .tlParams({'name': name}),
              style: ts.s16.bold,
            ),
            const SizedBox(height: 4),
            for (final line in lines) Text(line),
            if (problem.keptAs != null) ...[
              const SizedBox(height: 4),
              SelectableText(
                'The original file is kept as @path'.tlParams({
                  'path': originalPath,
                }),
              ),
            ],
            if (damaged) ...[const SizedBox(height: 8), actions()],
          ],
        ),
      ),
    );
  }

  Widget actions() {
    if (busy) {
      return const CircularProgressIndicator(
        strokeWidth: 2,
      ).fixWidth(20).fixHeight(20);
    }
    final canRestore =
        webdavConfigured &&
        DataRecovery.instance.restorable.contains(problem.file);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (canRestore)
          Button.filled(
            onPressed: restoreFromWebDav,
            child: Text('Restore from WebDAV'.tl),
          ),
        if (problem.file == 'local.db')
          Button.filled(
            onPressed: restoreLibrary,
            child: Text('Restore local downloads'.tl),
          )
        else if (problem.file != 'downloading_tasks.json')
          Button.outlined(
            onPressed: () {
              context.to(() => const SettingsPage(initialPage: 4));
            },
            child: Text('Import a backup'.tl),
          ),
        Button.outlined(
          onPressed: saveOriginal,
          child: Text('Save original file'.tl),
        ),
        Button.text(onPressed: dismiss, child: Text('Dismiss'.tl)),
      ],
    );
  }

  Future<void> run(Future<void> Function() action) async {
    setState(() => busy = true);
    try {
      await action();
    } catch (e, s) {
      Log.error('Data', e, s);
      App.rootContext.showMessage(message: e.toString());
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> restoreFromWebDav() => run(() async {
    final result = await DataSync().downloadData();
    if (result.error) {
      App.rootContext.showMessage(message: result.errorMessage!);
    } else {
      App.forceRebuild();
    }
  });

  Future<void> restoreLibrary() => run(() async {
    if (await const ImportComic().localDownloads()) {
      DataRecovery.instance.dismiss(problem.file);
    }
  });

  Future<void> saveOriginal() => run(() async {
    await saveFile(file: File(originalPath), filename: problem.keptAs!);
  });

  void dismiss() {
    if (!synced || !hasCopiesElsewhere) {
      DataRecovery.instance.dismiss(problem.file);
      return;
    }
    showConfirmDialog(
      context: context,
      title: _nameOf(problem.file),
      content:
          'Sync will resume, and the new data on this device will replace the copy on WebDAV and NAS.'
              .tl,
      onConfirm: () => DataRecovery.instance.dismiss(problem.file),
    );
  }
}
