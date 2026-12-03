import 'dart:convert';

import '../core/sanitise.dart';
import 'db/database.dart';
import 'models.dart';

const int kMaxTagLength = 40;
const int kMaxTagsPerItem = 20;
const int kMaxGenreLength = 40;

/// A tag as the user will see it: cleaned, no commas or semicolons
/// (those separate tags in CSV exports).
String cleanTag(String raw) =>
    cleanText(raw.replaceAll(RegExp('[,;#]'), ' '), maxLength: kMaxTagLength);

/// Tags stored on an item (JSON list in the `tags` column).
List<String> decodeTags(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return [
        for (final t in decoded)
          if (t is String && cleanTag(t).isNotEmpty) cleanTag(t),
      ];
    }
  } on FormatException {
    // Damaged value: treat as no tags.
  }
  return const [];
}

/// Cleans, de-duplicates (ignoring case) and encodes tags; null if none.
String? encodeTags(Iterable<String> tags) {
  final seen = <String>{};
  final out = <String>[];
  for (final t in tags) {
    final c = cleanTag(t);
    if (c.isEmpty || !seen.add(c.toLowerCase())) continue;
    out.add(c);
    if (out.length >= kMaxTagsPerItem) break;
  }
  return out.isEmpty ? null : jsonEncode(out);
}

List<String> itemTags(MediaItem i) => decodeTags(i.tags);

/// Extra genres are stored like tags: a small JSON list, or null if none.
String? encodeGenres(List<String> genres) {
  final clean = [
    for (final g in genres)
      if (cleanText(g, maxLength: kMaxGenreLength).isNotEmpty &&
          g.trim() != kUncategorised)
        cleanText(g, maxLength: kMaxGenreLength),
  ];
  return clean.isEmpty ? null : jsonEncode(clean.take(6).toList());
}

List<String> decodeGenres(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final v = jsonDecode(raw);
    if (v is! List) return const [];
    // Also read from backups and the other phone when syncing: cleaned,
    // short, and at most 6.
    final out = <String>[];
    for (final g in v) {
      if (g is! String) continue;
      final clean = cleanText(g, maxLength: kMaxGenreLength);
      if (clean.isEmpty || clean == kUncategorised || out.contains(clean)) {
        continue;
      }
      out.add(clean);
      if (out.length == 6) break;
    }
    return out;
  } catch (_) {
    return const [];
  }
}
