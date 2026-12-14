import 'package:venera_netmatic/utils/translations.dart';

import 'nas_remote_client.dart';

String _localTime(DateTime time) {
  final t = time.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// Holder details in the UI language and local time.
String nasLockHolderText(NasLockInfo lock) {
  final parts = [
    if (lock.device != null) lock.device!,
    if (lock.platform != null) lock.platform!,
    if (lock.startedAt != null)
      'Started @a'.tlParams({'a': _localTime(lock.startedAt!)}),
    if (lock.heartbeatAt != null)
      'Last active @a'.tlParams({'a': _localTime(lock.heartbeatAt!)}),
  ];
  return parts.isEmpty ? 'Unknown device'.tl : parts.join(' · ');
}

/// A NAS sync error for people. Lock errors get a translated explanation;
/// other errors keep their original text.
String nasErrorText(Object error) {
  if (error is NasLockBusyError) {
    final holder = error.holder == null
        ? 'Unknown device'.tl
        : nasLockHolderText(error.holder!);
    return error.autoExpires
        ? 'Another device is writing to this NAS (@a). Try again after it finishes. If that device stopped, its lock expires 10 minutes after its last activity.'
              .tlParams({'a': holder})
        : 'This NAS library is locked by an interrupted or older client (@a). After making sure no other device is writing, use Unlock NAS library in Settings > Network > NAS Storage.'
              .tlParams({'a': holder});
  }
  if (error is NasLockLostError && error.indexCommitted) {
    return 'Another device took over the NAS write lock after this device updated the library index. The comics are in the index, but the app data backup may overlap the other device. Upload again if you need a current app data backup.'
        .tl;
  }
  if (error is NasLockLostError) {
    return 'Another device took over the NAS write lock while this device was not responding. The library index was not changed. Upload again so it includes these files.'
        .tl;
  }
  return error.toString();
}
