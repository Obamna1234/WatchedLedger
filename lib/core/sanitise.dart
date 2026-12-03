/// Input cleaning shared by every way text enters the app
/// (typing, pasting, imports, share-to-app and lookup responses).
library;

const int kMaxTitleLength = 300;
const int kMaxNoteLength = 200;

// C0/C1 control characters except tab/newline (those become spaces below).
final RegExp _control =
    RegExp(r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F]');

// Zero-width characters and bidirectional overrides ("Trojan Source" style
// tricks), plus the byte-order mark.
final RegExp _invisible =
    RegExp(r'[\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u2069\uFEFF]');

final RegExp _whitespace = RegExp(r'\s+');

/// Cleans a single line of user-visible text and caps its length.
String cleanText(String raw, {int maxLength = kMaxTitleLength}) {
  var s = raw.replaceAll(_control, ' ').replaceAll(_invisible, '');
  s = s.replaceAll(_whitespace, ' ').trim();
  if (s.length > maxLength) {
    // Cut on a whole character so emoji and other surrogate pairs never split.
    final b = StringBuffer();
    for (final r in s.runes) {
      final ch = String.fromCharCode(r);
      if (b.length + ch.length > maxLength) break;
      b.write(ch);
    }
    s = b.toString().trimRight();
  }
  return s;
}

String cleanTitle(String raw) => cleanText(raw);

const Set<String> _smallWords = {
  'a', 'an', 'and', 'as', 'at', 'but', 'by', 'de', 'for', 'from', 'in', //
  'into', 'nor', 'of', 'on', 'or', 'over', 'the', 'to', 'vs', 'with',
};
final RegExp _roman = RegExp(r'^(?:i{1,3}|iv|vi{0,3}|ix|xi{0,3})$');
final RegExp _hasLower = RegExp(r'\p{Ll}', unicode: true);
final RegExp _hasUpper = RegExp(r'\p{Lu}', unicode: true);
final RegExp _letterRun = RegExp(r"[\p{L}\p{N}']+", unicode: true);

/// A title someone typed in all lowercase ("a bronx tale") or ALL CAPS
/// becomes Title Case ("A Bronx Tale"). Titles with deliberate capitals
/// ("iCarly", "Spider-Man") are left exactly as typed.
String tidyTitleCase(String raw) {
  final s = cleanTitle(raw);
  final lower = !_hasUpper.hasMatch(s);
  final upper = !_hasLower.hasMatch(s);
  if (!(lower || upper) || !(_hasLower.hasMatch(s) || _hasUpper.hasMatch(s))) {
    return s;
  }
  // Lowercasing must keep every position in place (it does for almost
  // all text); if it wouldn't, leave the title as it is.
  if (s.toLowerCase().length != s.length) return s;
  final words = _letterRun.allMatches(s).toList();
  var i = 0;
  return s.toLowerCase().replaceAllMapped(_letterRun, (m) {
    final w = m.group(0)!;
    final first = i == 0;
    final last = i == words.length - 1;
    // After a colon or dash a new phrase starts ("Alien: the Director's Cut").
    final before = s.substring(0, m.start).trimRight();
    final startsPhrase = before.endsWith(':') || before.endsWith(' -');
    i++;
    if (_roman.hasMatch(w) && !first) return w.toUpperCase();
    if (!first && !last && !startsPhrase && _smallWords.contains(w)) return w;
    return w[0].toUpperCase() + w.substring(1);
  });
}

final RegExp _nonAlphanumeric = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final RegExp _leadingArticle = RegExp(r'^(the|a|an) ');

const Map<String, String> _fold = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a', //
  'ç': 'c', 'č': 'c', 'ć': 'c',
  'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ė': 'e', 'ę': 'e',
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i',
  'ñ': 'n', 'ń': 'n',
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'ō': 'o',
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u',
  'ý': 'y', 'ÿ': 'y',
  'š': 's', 'ś': 's', 'ž': 'z', 'ź': 'z', 'ż': 'z', 'ł': 'l',
  'æ': 'ae', 'œ': 'oe', 'ß': 'ss',
};

String _foldDiacritics(String s) {
  final b = StringBuffer();
  for (final r in s.runes) {
    final ch = String.fromCharCode(r);
    b.write(_fold[ch] ?? ch);
  }
  return b.toString();
}

/// Sort key: lower-case, accents folded, punctuation removed and a leading
/// "The/A/An" dropped, so "The Matrix" sorts under M.
String sortKey(String title) {
  var s = _foldDiacritics(cleanTitle(title).toLowerCase());
  s = s.replaceAll('&', ' and ');
  s = s.replaceAll(_nonAlphanumeric, ' ').trim();
  return s.replaceFirst(_leadingArticle, '');
}

/// Duplicate-detection key: the sort key with spaces removed, so
/// "Spider-Man", "Spiderman" and "spider man" all match.
String matchKey(String title) => sortKey(title).replaceAll(' ', '');

/// Case- and accent-insensitive search. Returns the [start, end) ranges in
/// the ORIGINAL [text] where [query] occurs, so they can be highlighted.
/// "amelie" finds "Amélie"; "ae" finds "Æon".
List<(int, int)> findMatches(String text, String query) {
  final q = _searchFold(cleanText(query, maxLength: 100)).$1;
  if (q.isEmpty || text.isEmpty) return const [];
  final (folded, starts, ends) = _searchFold(text);
  final out = <(int, int)>[];
  var from = 0;
  while (true) {
    final at = folded.indexOf(q, from);
    if (at < 0) break;
    out.add((starts[at], ends[at + q.length - 1]));
    from = at + q.length;
  }
  return out;
}

bool containsMatch(String? text, String query) =>
    text != null && findMatches(text, query).isNotEmpty;

/// Folded text plus, for every folded code unit, where its source character
/// starts and ends in the original string.
(String, List<int>, List<int>) _searchFold(String s) {
  final out = StringBuffer();
  final starts = <int>[];
  final ends = <int>[];
  var i = 0;
  for (final r in s.runes) {
    final ch = String.fromCharCode(r);
    final lower = ch.toLowerCase();
    final f = _fold[lower] ?? lower;
    for (var k = 0; k < f.length; k++) {
      starts.add(i);
      ends.add(i + ch.length);
    }
    out.write(f);
    i += ch.length;
  }
  return (out.toString(), starts, ends);
}

/// A web link that's safe to keep and open: http(s) only, with a host,
/// no user name/password, at most 2,000 characters. Anything else -> null.
String? cleanLink(String? raw) {
  if (raw == null) return null;
  final t = raw.trim();
  if (t.isEmpty || t.length > 2000) return null;
  final u = Uri.tryParse(t);
  if (u == null || !(u.scheme == 'https' || u.scheme == 'http')) return null;
  if (u.host.isEmpty || u.userInfo.isNotEmpty) return null;
  if (RegExp(r'[\s<>"]').hasMatch(t)) return null;
  return u.toString();
}

/// A short name like "Netflix" or "Meat Canyon" (or null).
String? cleanPersonOrPlace(String? raw) {
  if (raw == null) return null;
  final c = cleanText(raw, maxLength: 60);
  return c.isEmpty ? null : c;
}
