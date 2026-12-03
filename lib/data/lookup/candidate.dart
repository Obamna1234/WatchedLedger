import 'package:drift/drift.dart' show Value;

import '../db/database.dart';
import '../models.dart';
import '../tags.dart';

/// One possible match returned by a lookup source.
class LookupCandidate {
  const LookupCandidate({
    required this.title,
    required this.source,
    required this.sourceId,
    this.year,
    this.genre = kUncategorised,
    this.extraGenres = const [],
    this.creator,
    this.coverUrl,
    this.pages,
    this.link,
  });

  final String title;
  final int? year;
  final String genre;

  /// Other genres the source gave (e.g. Comedy and Science Fiction for an
  /// Action series), so filters find it under each.
  final List<String> extraGenres;
  final String? creator;
  final String? coverUrl;

  /// Page count (books), when the source gives one.
  final int? pages;

  /// The pasted link this came from (online videos and the like).
  final String? link;

  /// Short source name, e.g. "itunes", "tvmaze", "openlibrary".
  final String source;
  final String sourceId;

  @override
  String toString() => 'LookupCandidate($title, $year, $source:$sourceId)';
}

/// Applies a chosen match to an existing item (used by "Look up details").
MediaItem applyCandidate(MediaItem item, LookupCandidate c, DateTime now) {
  final coverChanged = c.coverUrl != item.coverUrl;
  return item.copyWith(
    title: c.title,
    year: Value(c.year ?? item.year),
    genre: c.genre == kUncategorised ? item.genre : c.genre,
    extraGenres: c.genre == kUncategorised
        ? Value(item.extraGenres)
        : Value(encodeGenres(c.extraGenres)),
    creator: Value(c.creator ?? item.creator),
    coverUrl: Value(c.coverUrl ?? item.coverUrl),
    coverFile: coverChanged && c.coverUrl != null
        ? const Value(null)
        : Value(item.coverFile),
    pages: Value(c.pages ?? item.pages),
    link: Value(c.link ?? item.link),
    source: Value(c.source),
    sourceId: Value(c.sourceId),
    matchState: MatchState.matched,
    updatedAt: now,
  );
}

