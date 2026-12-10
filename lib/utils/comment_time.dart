/// 评论时间：来源给出 ISO 8601 时间（例如 `2026-06-13T09:02:31.170Z`）时，
/// 转为本地时间并显示为 `2026-06-13 17:02`；其他格式（“3 天前”等）原样返回。
String formatCommentTime(String raw) {
  final text = raw.trim();
  if (!text.contains('T') && !RegExp(r'^\d{4}-\d{2}-\d{2} \d').hasMatch(text)) {
    return raw;
  }
  final time = DateTime.tryParse(text);
  if (time == null) return raw;
  final local = time.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}
