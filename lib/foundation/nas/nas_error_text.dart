import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:venera_netmatic/utils/translations.dart';

import 'ftp_client.dart';
import 'nas_manager.dart';
import 'nas_remote_client.dart';

/// A short explanation of the common NAS failures, or null for others.
String? _nasErrorReason(Object error) {
  final text = error.toString();
  final status = switch (error) {
    DioException(:final response) => response?.statusCode,
    FtpReplyException(:final code) => code,
    _ => null,
  };
  bool has(String pattern) => text.contains(pattern);
  if (status == 401 || status == 530 || has('STATUS_LOGON_FAILURE')) {
    return 'The NAS rejected the username or password.'.tl;
  }
  if (status == 403 || status == 553 || has('STATUS_ACCESS_DENIED')) {
    return 'The NAS account has no permission for this folder.'.tl;
  }
  if (status == 507 ||
      status == 452 ||
      status == 552 ||
      has('STATUS_DISK_FULL') ||
      has('No space left')) {
    return 'The NAS is out of space.'.tl;
  }
  if (has('STATUS_BAD_NETWORK_NAME')) {
    return 'The SMB share does not exist on this server.'.tl;
  }
  if (has('STATUS_OBJECT_NAME_INVALID')) {
    return 'A file name contains characters this NAS cannot store.'.tl;
  }
  if (error is HandshakeException || error is TlsException) {
    return 'The secure connection to the NAS failed. Check its certificate.'.tl;
  }
  if (error is SocketException ||
      error is TimeoutException ||
      error is DioException && error.type != DioExceptionType.badResponse ||
      has('Smb2ErrorType.connection') ||
      has('Can not resolve')) {
    return 'Could not connect to the NAS. Check the address, port and network.'
        .tl;
  }
  return null;
}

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
  if (error is NasPartialSyncError) {
    return '@a comics could not be synchronized, the others were: @b'.tlParams({
      'a': error.skipped.length,
      'b': error.summary,
    });
  }
  final reason = _nasErrorReason(error);
  // Keep the technical text for troubleshooting.
  return reason == null ? error.toString() : '$reason ($error)';
}
