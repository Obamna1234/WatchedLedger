import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';

import '../../core/net/net_client.dart';
import '../../core/settings.dart';
import '../covers/cover_cache.dart';
import '../db/database.dart';
import '../models.dart';
import 'batch.dart';
import 'candidate.dart';
import 'lookup_service.dart';

/// A title the queue couldn't file on its own: the user picks the match.
class MatchNeeded {
  MatchNeeded(this.item, this.result);
  MediaItem item;

  /// Null if it wasn't reached (stopped, or the connection went).
  final LookupResult? result;
}

/// "Match uncategorised titles", running in the background so the rest of
/// the app stays usable. One job at a time; the home screen shows its
/// progress in a slim bar at the top.
///
/// Clear matches are filed straight away. The rest wait in [needYou] until
/// the user picks the right match, saves them as they are, or dismisses
/// the list.
class MatchQueue extends ChangeNotifier {
  MatchQueue({
    required this.db,
    required this.lookup,
    required this.covers,
    required this.net,
    required this.settings,
    this.workers = 4,
  });

  final AppDatabase db;
  final LookupService lookup;
  final CoverCache covers;
  final NetClient net;
  final SettingsController settings;
  final int workers;

  bool _running = false;
  bool _stop = false;
  int _total = 0;
  int _done = 0;
  int _filed = 0;
  String? _note;
  final List<MatchNeeded> _needYou = [];
  final Set<int> _filedIds = {};

  bool get running => _running;
  int get total => _total;
  int get done => _done;
  int get filed => _filed;

  /// Why nothing could be looked up (offline, lookups off, mobile data).
  String? get note => _note;
  List<MatchNeeded> get needYou => List.unmodifiable(_needYou);

  /// Something to show: running, or finished with titles that need you.
  bool get hasNews => _running || _needYou.isNotEmpty;

  /// Why lookups can't run right now, or null if they can.
  String? whyNot() {
    if (settings.offlineMode) {
      return 'Offline mode is on. Turn it off in More to look these up.';
    }
    if (!settings.lookupsEnabled) {
      return 'Lookups are off. Turn on "Look up titles automatically" in '
          'More to match these.';
    }
    if (!net.mayUse(NetPurpose.lookup)) {
      return "You're on mobile data. Connect to Wi-Fi, or allow lookups on "
          'mobile data in More, to match these.';
    }
    return null;
  }

  /// Starts matching [items] (ignored while a job is running). Titles
  /// already waiting for you from an earlier job are replaced.
  Future<void> start(List<MediaItem> items) async {
    if (_running) return;
    final todo = [
      for (final i in items)
        if (i.category != MediaCategory.video) i,
    ];
    _needYou.clear();
    _filedIds.clear();
    _total = todo.length;
    _done = 0;
    _filed = 0;
    _stop = false;
    _note = todo.isEmpty ? null : whyNot();
    if (todo.isEmpty || _note != null) {
      _needYou.addAll([for (final i in todo) MatchNeeded(i, null)]);
      notifyListeners();
      return;
    }

    _running = true;
    notifyListeners();
    var offline = false;
    try {
      await runInParallel<MediaItem>(
        todo,
        workers: workers,
        stop: () =>
            _stop ||
            offline ||
            settings.offlineMode ||
            !settings.lookupsEnabled,
        (item) async {
          final query = LookupService.queryFor(
              item.typedTitle ?? item.title, item.year);
          LookupResult? result;
          try {
            result = await lookup.search(query, item.category);
            final pick =
                LookupService.confidentMatch(query, result.candidates);
            if (pick != null) {
              final detailed = await lookup.details(pick);
              if (await apply(item.id, detailed,
                  unchangedSince: item.updatedAt)) {
                _filed++;
                result = null;
              }
            }
          } on OfflineException {
            // Offline mode, or off Wi-Fi: the rest are listed below.
            offline = true;
            return;
          } catch (_) {
            // Unreachable or broken answer: listed to try by hand.
          }
          if (!_filedIds.contains(item.id)) {
            _needYou.add(MatchNeeded(item, result));
          }
          _done++;
          notifyListeners();
        },
      );
    } finally {
      // Anything not reached (stopped, or the connection went) is listed.
      final seen = {for (final p in _needYou) p.item.id, ..._filedIds};
      for (final i in todo) {
        if (!seen.contains(i.id)) _needYou.add(MatchNeeded(i, null));
      }
      _needYou.sort((a, b) => a.item.sortTitle.compareTo(b.item.sortTitle));
      _running = false;
      notifyListeners();
    }
  }

  /// Stops handing out new titles; the ones in flight finish.
  void stop() {
    if (_running) _stop = true;
  }

  /// Saves [c] onto the item. Automatic matches ([unchangedSince] given)
  /// are skipped if the item was edited meanwhile, so nothing you typed in
  /// while this ran is overwritten.
  Future<bool> apply(int id, LookupCandidate c,
      {DateTime? unchangedSince}) async {
    final fresh = await db.itemById(id);
    if (fresh == null) return false;
    if (unchangedSince != null && fresh.updatedAt != unchangedSince) {
      return false;
    }
    final updated = applyCandidate(fresh, c, DateTime.now())
        .copyWith(typedTitle: Value(fresh.typedTitle ?? fresh.title));
    await db.updateItem(updated);
    _filedIds.add(id);
    final cover = c.coverUrl;
    if (cover != null) {
      unawaited(covers.ensure(cover).then((name) async {
        if (name != null) await db.setCoverFile(id, name);
      }));
    }
    return true;
  }

  /// The user dealt with [p] (picked, saved as is): off the list.
  void resolved(MatchNeeded p) {
    if (_needYou.remove(p)) notifyListeners();
  }

  /// "Dismiss": forget the titles waiting; they stay on your lists as
  /// they are and can be matched again later.
  void clear() {
    if (_running) return;
    _needYou.clear();
    _note = null;
    _total = 0;
    notifyListeners();
  }

  /// After "Tidy capital letters": the list shows the new titles.
  void refresh() => notifyListeners();
}
