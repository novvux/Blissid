// SPDX-License-Identifier: GPL-3.0-or-later

/// Lowercases, strips punctuation and collapses whitespace so titles from
/// YouTube, MusicBrainz and LRCLIB can be compared.
String normalizeForMatch(String input) {
  var value = input.toLowerCase();
  value = value.replaceAll(RegExp(r'[\u2010-\u2015]'), '-');
  value = value.replaceAll(RegExp(r'&'), ' and ');
  value = value.replaceAll(RegExp(r'\b(feat|ft|featuring)\.?\b'), ' ');
  value = value.replaceAll(RegExp(r'\b(official|video|audio|lyrics?|hd|hq|mv|m/v|visualizer|remaster(ed)?)\b'), ' ');
  value = value.replaceAll(RegExp(r'[^a-z0-9\u0400-\u04ff]+'), ' ');
  return value.trim().replaceAll(RegExp(r'\s+'), ' ');
}

Set<String> _tokens(String input) =>
    normalizeForMatch(input).split(' ').where((t) => t.isNotEmpty).toSet();

/// Token Jaccard similarity in 0..1.
double tokenSimilarity(String a, String b) {
  final left = _tokens(a);
  final right = _tokens(b);
  if (left.isEmpty && right.isEmpty) return 1;
  if (left.isEmpty || right.isEmpty) return 0;
  final intersection = left.intersection(right).length;
  final union = left.union(right).length;
  return intersection / union;
}

int levenshtein(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var previous = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 0; i < a.length; i++) {
    final current = List<int>.filled(b.length + 1, 0);
    current[0] = i + 1;
    for (var j = 0; j < b.length; j++) {
      final cost = a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1;
      final deletion = previous[j + 1] + 1;
      final insertion = current[j] + 1;
      final substitution = previous[j] + cost;
      current[j + 1] = deletion < insertion
          ? (deletion < substitution ? deletion : substitution)
          : (insertion < substitution ? insertion : substitution);
    }
    previous = current;
  }
  return previous[b.length];
}

/// 0..1 string similarity combining edit distance with token overlap.
double stringSimilarity(String a, String b) {
  final left = normalizeForMatch(a);
  final right = normalizeForMatch(b);
  if (left.isEmpty && right.isEmpty) return 1;
  if (left.isEmpty || right.isEmpty) return 0;
  final distance = levenshtein(left, right);
  final ratio = 1 - distance / (left.length > right.length ? left.length : right.length);
  return (ratio * 0.6 + tokenSimilarity(left, right) * 0.4).clamp(0.0, 1.0);
}

/// True when two durations are close enough to belong to the same recording.
bool durationWithin(int? aMs, int? bMs, int toleranceMs) {
  if (aMs == null || bMs == null || aMs <= 0 || bMs <= 0) return true;
  return (aMs - bMs).abs() <= toleranceMs;
}
