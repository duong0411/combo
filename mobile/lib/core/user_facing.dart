/// Maps technical exceptions to short Vietnamese messages for end users.
String userFacingError(
  Object error, {
  String fallback = 'Có lỗi xảy ra. Vui lòng thử lại.',
}) {
  var raw = error.toString().trim();
  raw = raw.replaceFirst(RegExp(r'^Exception:\s*'), '');
  raw = raw.replaceFirst(RegExp(r'^StateError:\s*'), '');
  raw = raw.replaceFirst(RegExp(r'^ArgumentError:\s*'), '');

  final lower = raw.toLowerCase();
  if (lower.contains('socket') ||
      lower.contains('failed host lookup') ||
      lower.contains('network is unreachable') ||
      lower.contains('connection refused') ||
      lower.contains('connection reset') ||
      lower.contains('timed out') ||
      lower.contains('timeout') ||
      lower.contains('clientexception')) {
    return 'Không kết nối được máy chủ. Kiểm tra mạng rồi thử lại.';
  }
  if (lower.contains('handshake') || lower.contains('certificate')) {
    return 'Kết nối bảo mật thất bại. Kiểm tra mạng rồi thử lại.';
  }

  final looksTechnical = raw.contains('\n') ||
      raw.contains('Stack') ||
      raw.contains('#0 ') ||
      lower.contains('mqtt') ||
      lower.contains('ncnn') ||
      lower.contains('ffi') ||
      lower.contains('errno') ||
      lower.contains('os error') ||
      raw.length > 140;

  if (looksTechnical || raw.isEmpty) return fallback;
  return raw;
}
