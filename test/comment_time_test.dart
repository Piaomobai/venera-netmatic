import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/utils/comment_time.dart';

void main() {
  test('formats ISO 8601 comment times in local time', () {
    final utc = DateTime.utc(2026, 6, 13, 9, 2, 31);
    final local = utc.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    expect(
      formatCommentTime('2026-06-13T09:02:31.170Z'),
      '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}',
    );
  });

  test('keeps other formats unchanged', () {
    expect(formatCommentTime('3 天前'), '3 天前');
    expect(formatCommentTime('2026/06/13'), '2026/06/13');
    expect(formatCommentTime('Today'), 'Today');
  });
}
