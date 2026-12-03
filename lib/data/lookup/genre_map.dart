import '../../core/sanitise.dart';
import '../genres.dart';
import '../models.dart';

/// Maps a source's own genre names onto WatchedLedger's curated genres.
///
/// Movies and series: the source's own order decides the main genre (TVmaze
/// lists Peacemaker as "Action, Comedy, Science-Fiction", so it's Action), but
/// a broad "Drama" never beats something more specific, and Animation or
/// Documentary always win because they describe what the thing *is*. The
/// other genres are kept as extra genres.
///
/// Books and games: rules are checked in priority order across all of the
/// source's genres, so specific genres ("Science Fiction") beat broad ones.

typedef _Rule = (List<String> keywords, String genre);

const List<_Rule> _screenRules = [
  (['anime', 'animation', 'animated'], 'Animation'),
  (['documentar'], 'Documentary'),
  (['science fiction', 'sci fi', 'scifi'], 'Science Fiction'),
  (['fantasy'], 'Fantasy'),
  (['horror'], 'Horror'),
  (['thriller', 'suspense'], 'Thriller'),
  (['crime'], 'Crime'),
  (['myster'], 'Mystery'),
  (['war'], 'War'),
  (['western'], 'Western'),
  (['romance', 'romantic'], 'Romance'),
  (['comed', 'sitcom'], 'Comedy'),
  (['action'], 'Action'),
  (['superhero', 'super hero'], 'Action'),
  (['adventure'], 'Adventure'),
  (['family'], 'Family'),
  (['music'], 'Music'),
  (['histor'], 'History'),
  (['drama'], 'Drama'),
];

const List<_Rule> _seriesOnlyRules = [
  (['reality'], 'Reality'),
  (['children', 'kids'], 'Kids'),
  (['news'], 'News'),
  (['talk'], 'Talk'),
];

const List<_Rule> _bookRules = [
  (['young adult'], 'Young Adult'),
  (['juvenile', 'children'], "Children's"),
  (['graphic novel', 'comic'], 'Comics & Graphic Novels'),
  (['true crime'], 'True Crime'),
  (['science fiction', 'sci fi'], 'Science Fiction'),
  (['fantasy'], 'Fantasy'),
  (['historical fiction'], 'Historical Fiction'),
  (['horror'], 'Horror'),
  (['thriller', 'suspense'], 'Thriller'),
  (['mystery', 'detective', 'crime'], 'Mystery & Crime'),
  (['romance', 'love stor'], 'Romance'),
  (['biograph', 'autobiograph', 'memoir'], 'Biography & Memoir'),
  (['self help'], 'Self-Help'),
  (['business', 'economics'], 'Business'),
  (['philosoph'], 'Philosophy'),
  (['poetry'], 'Poetry'),
  (['travel'], 'Travel'),
  (['histor'], 'History'),
  (['science'], 'Science'),
  (['literary', 'classics'], 'Literary Fiction'),
  (['non fiction', 'nonfiction'], 'Non-fiction'),
  (['fiction'], 'Fiction'),
];

// Video game genres from Wikipedia's first sentence, most specific first.
const List<_Rule> _gameRules = [
  (['survival horror'], 'Horror'),
  (['first person shooter', 'third person shooter', 'shooter', 'fps'],
      'Shooter'),
  (['role playing', 'rpg'], 'Role-Playing'),
  (['action adventure'], 'Action-Adventure'),
  (['battle royale'], 'Shooter'),
  (['horror'], 'Horror'),
  (['survival'], 'Survival'),
  (['platform'], 'Platformer'),
  (['racing', 'kart'], 'Racing'),
  (['fighting', 'beat em up'], 'Fighting'),
  (['puzzle'], 'Puzzle'),
  (['strategy', 'tactics', 'tactical', '4x', 'moba'], 'Strategy'),
  (['simulation', 'simulator', 'management'], 'Simulation'),
  (['sports', 'football', 'soccer', 'basketball', 'golf', 'hockey'],
      'Sports'),
  (['party'], 'Party'),
  (['sandbox'], 'Sandbox'),
  (['adventure'], 'Adventure'),
  (['action'], 'Action'),
];

final RegExp _nonLetters = RegExp(r'[^a-z0-9]+');

String _normalise(String s) =>
    ' ${cleanText(s).toLowerCase().replaceAll(_nonLetters, ' ').trim()} ';

bool _hasKeyword(String normalised, String keyword) =>
    normalised.contains(' $keyword');

/// Returns a curated genre, the first raw genre (where sensible), or
/// [kUncategorised].
String mapGenre(MediaCategory category, Iterable<String> raw) {
  final all = mapGenres(category, raw);
  return all.isEmpty ? kUncategorised : all.first;
}

/// The main genre first, then any other genres the source gave (movies and
/// series only). Empty when nothing sensible was found.
List<String> mapGenres(MediaCategory category, Iterable<String> raw) {
  final names = [
    for (final r in raw)
      if (cleanText(r).isNotEmpty && r.toLowerCase() != 'podcasts')
        cleanText(r, maxLength: 40),
  ];
  if (names.isEmpty) return const [];
  final normalised = [for (final n in names) _normalise(n)];

  if (category == MediaCategory.movie || category == MediaCategory.series) {
    final rules = category == MediaCategory.series
        ? [..._seriesOnlyRules, ..._screenRules]
        : _screenRules;
    // Where each genre first appears, in the source's order.
    final firstAt = <String, int>{};
    for (var i = 0; i < normalised.length; i++) {
      for (final (keywords, genre) in rules) {
        for (final k in keywords) {
          final at = normalised[i].indexOf(' $k');
          if (at < 0) continue;
          final pos = i * 1000 + at;
          if (pos < (firstAt[genre] ?? 1 << 30)) firstAt[genre] = pos;
        }
      }
    }
    final ordered = firstAt.keys.toList()
      ..sort((a, b) => firstAt[a]!.compareTo(firstAt[b]!));
    if (ordered.isNotEmpty) {
      final main = ordered.firstWhere(
          (g) => g == 'Animation' || g == 'Documentary',
          orElse: () => ordered.firstWhere((g) => g != 'Drama',
              orElse: () => ordered.first));
      // The rest in the source's order, with the broad "Drama" last.
      return [
        main,
        for (final g in ordered)
          if (g != main && g != 'Drama') g,
        if (main != 'Drama' && ordered.contains('Drama')) 'Drama',
      ];
    }
    final curated = curatedGenres(category);
    for (final n in names) {
      for (final c in curated) {
        if (c.toLowerCase() == n.toLowerCase()) return [c];
      }
    }
    return [names.first];
  }

  // 1. Keyword rules in priority order.
  final rules = switch (category) {
    MediaCategory.book || MediaCategory.audiobook => _bookRules,
    MediaCategory.game => _gameRules,
    _ => const <_Rule>[],
  };
  for (final (keywords, genre) in rules) {
    for (final n in normalised) {
      if (keywords.any((k) => _hasKeyword(n, k))) return [genre];
    }
  }

  // 2. Exact (case-insensitive) match with a curated name.
  final curated = curatedGenres(category);
  for (final n in names) {
    for (final c in curated) {
      if (c.toLowerCase() == n.toLowerCase()) return [c];
    }
  }

  // 3. Book subjects are too messy to show raw; others are usually fine.
  if (category == MediaCategory.book || category == MediaCategory.audiobook) {
    return const [];
  }
  return [names.first];
}
