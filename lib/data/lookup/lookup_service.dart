import '../../core/net/net_client.dart';
import '../../core/sanitise.dart';
import '../models.dart';
import 'candidate.dart';
import 'providers.dart';

/// "Dune 2021" / "Dune (2021)" → text "Dune", year 2021.
class ParsedQuery {
  const ParsedQuery(this.text, this.year);
  final String text;
  final int? year;

  static final RegExp _trailingYear =
      RegExp(r'^(.+?)[\s,]*[\(\[]?((?:18|19|20)\d{2})[\)\]]?$');

  factory ParsedQuery.parse(String raw) {
    final clean = cleanText(raw, maxLength: 120);
    final m = _trailingYear.firstMatch(clean);
    if (m != null) {
      final text = m.group(1)!.trim();
      final year = int.parse(m.group(2)!);
      // Keep titles that ARE a year ("1917") or end in one ("Blade Runner 2049")
      // intact when the remainder would be too short to search for.
      if (text.length >= 2 && year <= DateTime.now().year + 5) {
        return ParsedQuery(text, year);
      }
    }
    return ParsedQuery(clean, null);
  }

  /// Words people add that aren't part of the title: "peacemaker tv series
  /// foxtel" → "peacemaker". Only used when the full text finds nothing.
  static final RegExp _extras = RegExp(
      r'(?<![\p{L}\p{N}])(?:'
      r'tv\s*show|tv\s*series|mini-?series|the\s*series|series|tv|t\.v\.|show|'
      r'season\s*\d+|seasons?|s\d{1,2}(?:\s*e\d{1,3})?|episodes?(?:\s*\d+)?|ep\s*\d+|'
      r'movie|film|the\s*book|book|novel|audio\s*book|podcast|documentary|doco|'
      r'netflix|foxtel(?:\s*now)?|binge|stan|hbo(?:\s*max)?|disney\s*plus|disney\+?|'
      r'prime\s*video|amazon(?:\s*prime)?|apple\s*tv\+?|paramount\+?|hulu|youtube|'
      r'kayo|iview|sbs\s*on\s*demand|crunchyroll|on|watch'
      r')(?![\p{L}\p{N}+])',
      caseSensitive: false,
      unicode: true);

  /// [raw] without those extra words, or null if there were none (or
  /// nothing would be left).
  static String? withoutExtras(String raw) {
    final stripped = cleanText(raw.replaceAll(_extras, ' ')
        .replaceAll(RegExp(r'\s*[-–—|:,]\s*$'), ''));
    if (stripped.isEmpty || matchKey(stripped) == matchKey(raw)) return null;
    return stripped;
  }
}

class LookupResult {
  const LookupResult(this.candidates, this.sourcesTried,
      {this.error, this.failed = const [], this.why = const {}});
  final List<LookupCandidate> candidates;
  final List<String> sourcesTried;

  /// Sources that didn't answer (down, changed or unreachable).
  final List<String> failed;

  /// Why each of [failed] didn't answer (for the live lookup check).
  final Map<String, String> why;

  /// Last error from a source, if every source failed or returned nothing.
  final Object? error;

  bool get couldNotReach => candidates.isEmpty && error != null;
}

class LookupService {
  LookupService(this.net);
  final NetClient net;

  List<LookupProvider> chainFor(MediaCategory category) => switch (category) {
        // Apple's iTunes stopped answering movie searches (Nov 2026), so
        // Wikipedia comes first; iTunes stays as a fallback in case it
        // comes back.
        MediaCategory.movie => [
            WikipediaProvider(net, WikiKind.film),
            ItunesProvider(net, ItunesMedia.movie),
            WikidataProvider(net),
          ],
        MediaCategory.series => [
            TvmazeProvider(net),
            ItunesProvider(net, ItunesMedia.tvShow),
            WikidataProvider(net),
          ],
        MediaCategory.book => [
            OpenLibraryProvider(net),
            GoogleBooksProvider(net),
            WikidataProvider(net),
          ],
        MediaCategory.audiobook => [
            ItunesProvider(net, ItunesMedia.audiobook),
            OpenLibraryProvider(net),
            WikidataProvider(net),
          ],
        MediaCategory.podcast => [ItunesProvider(net, ItunesMedia.podcast)],
        // Wikipedia covers games on every console and copes with typos.
        MediaCategory.game => [
            WikipediaProvider(net, WikiKind.game),
            WikidataProvider(net),
          ],
        // Online videos are added by pasting their link (see LinkLookup).
        MediaCategory.video => const <LookupProvider>[],
      };

  /// Tries each source in turn until one returns results. If nothing is
  /// found, tries again without extra words ("tv series", "netflix",
  /// "season 2"…), then with the last word or two dropped. Whatever is found
  /// keeps its official title.
  /// Throws [OfflineException] if Offline mode is on.
  Future<LookupResult> search(String raw, MediaCategory category) async {
    var result = await _searchOnce(raw, category);
    if (result.candidates.isNotEmpty || result.couldNotReach) return result;
    for (final shorter in fallbackQueries(raw)) {
      final again = await _searchOnce(shorter, category);
      if (again.candidates.isNotEmpty) return again;
      if (again.couldNotReach) break;
      result = again;
    }
    return result;
  }

  /// The shorter searches to try, in order, when [raw] finds nothing.
  static List<String> fallbackQueries(String raw) {
    final out = <String>[];
    final base = ParsedQuery.withoutExtras(raw) ?? cleanText(raw);
    if (matchKey(base) != matchKey(raw)) out.add(base);
    // Then drop words from the end, keeping at least two words.
    var words = base.split(' ');
    for (var i = 0; i < 2 && words.length > 2; i++) {
      words = words.sublist(0, words.length - 1);
      out.add(words.join(' '));
    }
    return out;
  }

  Future<LookupResult> _searchOnce(String raw, MediaCategory category) async {
    final query = ParsedQuery.parse(raw);
    if (query.text.isEmpty) return const LookupResult([], []);
    final tried = <String>[];
    final failed = <String>[];
    final why = <String, String>{};
    Object? lastError;
    // If any source answered (even with nothing), it's "no matches", not
    // "couldn't reach".
    var answered = false;
    var found = <LookupCandidate>[];
    for (final provider in chainFor(category)) {
      tried.add(provider.displayName);
      try {
        found = await provider.search(query.text, category);
        answered = true;
        if (found.isNotEmpty) break;
      } on OfflineException {
        rethrow;
      } catch (e) {
        lastError = e;
        failed.add(provider.displayName);
        why[provider.displayName] = '$e';
      }
    }

    // iTunes doesn't forgive typos in podcast names. If nothing close came
    // back, ask Wikipedia how the show is really spelled and search again.
    if (category == MediaCategory.podcast && !_hasClose(query, found)) {
      try {
        final respelled = await _respellPodcast(query.text);
        if (respelled.isNotEmpty) found = [...respelled, ...found];
      } on OfflineException {
        rethrow;
      } catch (e) {
        lastError ??= e;
      }
    }

    if (found.isEmpty) {
      return LookupResult(const [], tried,
          error: answered ? null : lastError, failed: failed, why: why);
    }
    return LookupResult(rank(query, found), tried, failed: failed, why: why);
  }

  static bool _hasClose(ParsedQuery query, List<LookupCandidate> found) {
    final key = matchKey(query.text);
    return found.any((c) => matchKey(c.title).contains(key));
  }

  Future<List<LookupCandidate>> _respellPodcast(String text) async {
    final pages = await WikipediaProvider(net, WikiKind.podcast)
        .search(text, MediaCategory.podcast);
    if (pages.isEmpty) return const [];
    final fixed = pages.first.title;
    if (matchKey(fixed) == matchKey(text)) return const [];
    return ItunesProvider(net, ItunesMedia.podcast)
        .search(fixed, MediaCategory.podcast);
  }

  /// Fills in extra details for the result the user is about to save
  /// (e.g. a movie's genre from Wikipedia). Never fails: on any problem the
  /// candidate is returned as it was.
  Future<LookupCandidate> details(LookupCandidate c) async {
    try {
      return switch (c.source) {
        'wikipedia' => await WikipediaProvider(net, WikiKind.film).details(c),
        'wikipedia-game' =>
          await WikipediaProvider(net, WikiKind.game).details(c),
        _ => c,
      };
    } catch (_) {
      return c;
    }
  }

  /// Exact title matches first (and the right year first among those);
  /// otherwise the source's own order. Duplicates removed.
  static List<LookupCandidate> rank(
      ParsedQuery query, List<LookupCandidate> found) {
    final key = matchKey(query.text);
    int score(LookupCandidate c) {
      var s = 0;
      if (matchKey(c.title) == key) s += 2;
      if (query.year != null && c.year == query.year) s += 1;
      return s;
    }

    final seen = <String>{};
    final unique = [
      for (final c in found)
        if (seen.add('${matchKey(c.title)}|${c.year}|${c.creator}')) c,
    ];
    final indexed = unique.asMap().entries.toList()
      ..sort((a, b) {
        final byScore = score(b.value).compareTo(score(a.value));
        return byScore != 0 ? byScore : a.key.compareTo(b.key);
      });
    return [for (final e in indexed.take(12)) e.value];
  }

  /// The single result that is clearly what was typed, or null if the user
  /// should choose. Clear = the only exact title match (and the year matches
  /// when a year was typed).
  /// The search for a title already on your lists: with its year when it
  /// has one ("Heat 1995"), so a film of the same name from another year is
  /// never filed in its place.
  static String queryFor(String title, int? year) {
    if (year == null || ParsedQuery.parse(title).year != null) return title;
    return '$title $year';
  }

  static LookupCandidate? confidentMatch(
      String raw, List<LookupCandidate> candidates) {
    final exact = _confident(raw, candidates);
    if (exact != null) return exact;
    final stripped = ParsedQuery.withoutExtras(raw);
    return stripped == null ? null : _confident(stripped, candidates);
  }

  static LookupCandidate? _confident(
      String raw, List<LookupCandidate> candidates) {
    final query = ParsedQuery.parse(raw);
    final key = matchKey(query.text);
    var exact = [
      for (final c in candidates)
        if (matchKey(c.title) == key) c,
    ];
    if (query.year != null) {
      exact = [
        for (final c in exact)
          if (c.year == query.year) c,
      ];
    }
    return exact.length == 1 ? exact.first : null;
  }
}
