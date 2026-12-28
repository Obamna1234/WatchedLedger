import 'package:drift/drift.dart' show Value;

import '../../core/net/net_client.dart';
import '../../core/settings.dart';
import '../covers/cover_cache.dart';
import '../db/database.dart';
import '../models.dart';
import 'candidate.dart';
import 'link_lookup.dart';
import 'lookup_service.dart';

/// "Match later": when the connection allows it (e.g. back on Wi-Fi), looks
/// up titles that were saved as typed and downloads missing covers.
///
/// Only titles saved automatically (offline, mobile data, network error)
/// are retried, never ones the user chose to "save as typed". Each title
/// is retried at most every few days.
class BackgroundMatcher {
  BackgroundMatcher({
    required this.db,
    required this.lookup,
    required this.covers,
    required this.net,
    required this.settings,
    this.paused,
  });

  final AppDatabase db;
  final LookupService lookup;
  final CoverCache covers;
  final NetClient net;
  final SettingsController settings;

  /// True while "Match uncategorised titles" is running in the background,
  /// so the two never look up the same titles at once.
  final bool Function()? paused;

  static const Duration retryAfter = Duration(days: 3);

  bool _running = false;

  /// Safe to call often; does nothing if already running or not allowed.
  Future<void> run({DateTime? now}) async {
    if (_running || settings.offlineMode) return;
    _running = true;
    try {
      await _matchUnmatched(now ?? DateTime.now());
      await _previewLinks(now ?? DateTime.now());
      await _downloadCovers();
    } finally {
      _running = false;
    }
  }

  Future<void> _matchUnmatched(DateTime now) async {
    if (!settings.lookupsEnabled || !net.mayUse(NetPurpose.lookup)) return;
    final pending = await db.unmatchedToRetry(now.subtract(retryAfter));
    for (final item in pending) {
      if (!net.mayUse(NetPurpose.lookup) || (paused?.call() ?? false)) return;
      await db.markLookupAttempt(item.id, now);
      final query =
          LookupService.queryFor(item.typedTitle ?? item.title, item.year);
      final LookupResult result;
      try {
        result = await lookup.search(query, item.category);
      } on OfflineException {
        return;
      } catch (_) {
        continue;
      }
      final match = LookupService.confidentMatch(query, result.candidates);
      if (match == null) continue;
      final detailed = await lookup.details(match);
      // Re-read: the user may have edited or matched it meanwhile.
      final fresh = await db.itemById(item.id);
      if (fresh == null || fresh.matchState != MatchState.unmatched) continue;
      await db.updateItem(applyCandidate(fresh, detailed, DateTime.now()));
    }
  }

  /// Links saved as "Link from facebook.com" (offline, or the site said
  /// no): try again for a title and picture, every few days at most.
  Future<void> _previewLinks(DateTime now) async {
    // A web page can be big: Wi-Fi, or mobile data only for "everything".
    bool allowed() =>
        settings.lookupsEnabled &&
        !settings.offlineMode &&
        net.mayUse(NetPurpose.image);
    if (!allowed()) return;
    final links = LinkLookup(net);
    // Only links added in the last month, so a site that always says no
    // isn't asked forever.
    final pending = await db.linksToPreview(now.subtract(retryAfter),
        addedSince: now.subtract(const Duration(days: 30)));
    for (final item in pending) {
      if (!allowed()) return;
      // Exactly the placeholder the app wrote, never a title you typed.
      if (!_placeholder.hasMatch(item.title)) continue;
      final link = Uri.tryParse(item.link ?? '');
      if (link == null) continue;
      await db.markLookupAttempt(item.id, now);
      final LookupCandidate? found;
      try {
        found = await links.lookup(link);
      } on OfflineException {
        return;
      } catch (_) {
        continue;
      }
      if (found == null) continue;
      final fresh = await db.itemById(item.id);
      // Only if it still has the placeholder title you didn't change.
      if (fresh == null || fresh.title != item.title) continue;
      await db.updateItem(fresh.copyWith(
        title: found.title,
        creator: Value(fresh.creator ?? found.creator),
        coverUrl: Value(found.coverUrl),
        updatedAt: DateTime.now(),
      ));
    }
  }

  static final RegExp _placeholder = RegExp(r'^Link from [a-z0-9.-]+$');

  Future<void> _downloadCovers() async {
    if (!net.mayUse(NetPurpose.image)) return;
    for (final item in await db.missingCovers()) {
      if (!net.mayUse(NetPurpose.image)) return;
      final name = await covers.ensure(item.coverUrl!);
      if (name != null) await db.setCoverFile(item.id, name);
    }
  }
}
