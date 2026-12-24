// Client safety limits, applied to imports and previously stored profiles alike.
String? xhttpRangeError(String padding, String post, String interval) {
  for (final (key, raw, min, max) in [
    ('xPaddingBytes', padding, 0, 65536),
    ('scMaxEachPostBytes', post, 1, 16 * 1024 * 1024),
    ('scMinPostsIntervalMs', interval, 0, 60000),
  ]) {
    if (raw.isEmpty) continue;
    final match = RegExp(r'^([0-9]+)(?:-([0-9]+))?$').firstMatch(raw);
    final from = int.tryParse(match?.group(1) ?? '');
    final to = int.tryParse(match?.group(2) ?? match?.group(1) ?? '');
    if (from == null || to == null || from < min || to < from || to > max) {
      return 'XHTTP · $key. Укажите целое число или диапазон по возрастанию от $min до $max.';
    }
  }
  return null;
}
