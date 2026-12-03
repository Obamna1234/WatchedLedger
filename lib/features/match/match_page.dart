import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';

import '../../core/app_scope.dart';
import '../../core/net/net_client.dart';
import '../../core/sanitise.dart';
import '../../data/db/database.dart';
import '../../data/lookup/batch.dart';
import '../../data/lookup/candidate.dart';
import '../../data/lookup/lookup_service.dart';
import '../../data/models.dart';
import '../lookup/lookup_sheet.dart';

/// "Match uncategorised titles": looks up titles that were saved as typed
/// (for example after "Skip the rest" on an import) or have no genre. Clear
/// matches are filed straight away; the rest are listed so you can pick the
/// right one, save it as it is, or just leave it.
///
/// With [itemIds], only those items (from "select several → Look up").
class MatchPage extends StatefulWidget {
  const MatchPage({super.key, this.itemIds});

  final List<int>? itemIds;

  @override
  State<MatchPage> createState() => _MatchPageState();
}

class _Pending {
  _Pending(this.item, this.result);
  MediaItem item;
  final LookupResult? result;
}

enum _Phase { loading, lookingUp, review }

class _MatchPageState extends State<MatchPage> {
  _Phase _phase = _Phase.loading;
  List<MediaItem> _items = const [];
  final List<_Pending> _pending = [];
  int _done = 0;
  int _filed = 0;
  bool _stop = false;
  String? _note;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_start());
  }

  Future<void> _start() async {
    final scope = AppScope.of(context);
    final ids = widget.itemIds;
    final all = ids == null
        ? await scope.db.itemsToMatch()
        : [
            for (final id in ids) ?await scope.db.itemById(id),
          ];
    if (!mounted) return;
    _items = [
      for (final i in all)
        if (scope.isVisible(i) && i.category != MediaCategory.video) i,
    ];
    if (_items.isEmpty) {
      setState(() => _phase = _Phase.review);
      return;
    }

    final settings = scope.settings;
    if (settings.offlineMode) {
      _note = 'Offline mode is on. Turn it off in More to look these up.';
    } else if (!settings.lookupsEnabled) {
      _note = 'Lookups are off. Turn on "Look up titles automatically" in '
          'More to match these.';
    } else if (!scope.net.mayUse(NetPurpose.lookup)) {
      _note = "You're on mobile data. Connect to Wi-Fi, or allow lookups on "
          'mobile data in More, to match these.';
    }
    if (_note != null) {
      setState(() {
        _pending.addAll([for (final i in _items) _Pending(i, null)]);
        _phase = _Phase.review;
      });
      return;
    }

    setState(() => _phase = _Phase.lookingUp);
    var offline = false;
    await runInParallel<MediaItem>(
      _items,
      stop: () => _stop || offline || !mounted,
      (item) async {
        final query = item.typedTitle ?? item.title;
        LookupResult? result;
        try {
          result = await scope.lookup.search(query, item.category);
          final pick =
              LookupService.confidentMatch(query, result.candidates);
          if (pick != null) {
            final detailed = await scope.lookup.details(pick);
            if (await _apply(item.id, detailed,
                unchangedSince: item.updatedAt)) {
              _filed++;
              result = null;
            }
          }
        } on OfflineException {
          offline = true;
          return;
        } catch (_) {
          // Unreachable or broken answer: listed below to try by hand.
        }
        if (result != null || !_filedId(item.id)) {
          _pending.add(_Pending(item, result));
        }
        if (mounted) setState(() => _done++);
      },
    );
    if (!mounted) return;
    // Anything not reached (stopped, or the connection went) is listed too.
    final seen = {for (final p in _pending) p.item.id, ..._filedIds};
    for (final i in _items) {
      if (!seen.contains(i.id)) _pending.add(_Pending(i, null));
    }
    _pending.sort((a, b) => a.item.sortTitle.compareTo(b.item.sortTitle));
    setState(() => _phase = _Phase.review);
  }

  final Set<int> _filedIds = {};
  bool _filedId(int id) => _filedIds.contains(id);

  /// Saves [c] onto the item. Automatic matches ([unchangedSince] given)
  /// are skipped if the item was edited meanwhile, so nothing you typed in
  /// while this ran is overwritten.
  Future<bool> _apply(int id, LookupCandidate c,
      {DateTime? unchangedSince}) async {
    final db = AppScope.of(context).db;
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
    if (cover != null && mounted) {
      final covers = AppScope.of(context).covers;
      unawaited(covers.ensure(cover).then((name) async {
        if (name != null) await db.setCoverFile(id, name);
      }));
    }
    return true;
  }

  Future<void> _fix(_Pending p) async {
    final scope = AppScope.of(context);
    final choice = await showLookupSheet(
      context,
      category: p.item.category,
      query: p.item.typedTitle ?? p.item.title,
      initial: p.result,
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case PickedCandidate(:final candidate):
        final detailed = await scope.lookup.details(candidate);
        if (!mounted) return;
        await _apply(p.item.id, detailed);
      case SaveAsTyped(:final text):
        final title = tidyTitleCase(text);
        final fresh = await scope.db.itemById(p.item.id);
        if (fresh == null || title.isEmpty) return;
        await scope.db.updateItem(fresh.copyWith(
          title: title,
          matchState: MatchState.manual,
          updatedAt: DateTime.now(),
        ));
    }
    if (mounted) setState(() => _pending.remove(p));
  }

  /// Gives the titles still listed tidy capitals ("a bronx tale" →
  /// "A Bronx Tale"); ones with deliberate capitals are left alone.
  Future<void> _tidyRest() async {
    final db = AppScope.of(context).db;
    var changed = 0;
    for (final p in _pending) {
      final fresh = await db.itemById(p.item.id);
      if (fresh == null) continue;
      final tidy = tidyTitleCase(fresh.title);
      if (tidy == fresh.title || tidy.isEmpty) continue;
      final updated = fresh.copyWith(title: tidy, updatedAt: DateTime.now());
      await db.updateItem(updated);
      p.item = updated;
      changed++;
    }
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(changed == 0
            ? 'Nothing needed tidying.'
            : 'Tidied the capitals on $changed titles.')));
  }

  @override
  Widget build(BuildContext context) {
    return switch (_phase) {
      _Phase.loading => Scaffold(
          appBar: AppBar(title: const Text('Match titles')),
          body: const Center(child: CircularProgressIndicator()),
        ),
      _Phase.lookingUp => _progress(context),
      _Phase.review => _review(context),
    };
  }

  Widget _progress(BuildContext context) {
    final theme = Theme.of(context);
    final total = _items.length;
    return Scaffold(
      appBar: AppBar(title: const Text('Looking up titles')),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(value: total == 0 ? null : _done / total),
                const SizedBox(height: 16),
                Text('$_done of $total', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                Text('Filed so far: $_filed',
                    style: theme.textTheme.bodyMedium),
                const SizedBox(height: 24),
                TextButton(
                  onPressed: () => _stop = true,
                  child: const Text('Stop here'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _review(BuildContext context) {
    final theme = Theme.of(context);
    final header = _items.isEmpty
        ? 'Nothing to match: every title has its details.'
        : _note ??
            (_pending.isEmpty
                ? 'All done. $_filed titles were matched and filed.'
                : '$_filed matched and filed. ${_pending.length} need you: '
                    'tap one to pick the right match, or leave it as it is.');
    return Scaffold(
      appBar: AppBar(title: const Text('Match titles')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Text(header, style: theme.textTheme.bodyLarge),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: _pending.length,
                itemBuilder: (context, i) {
                  final p = _pending[i];
                  final n = p.result?.candidates.length ?? 0;
                  return ListTile(
                    leading: Icon(p.item.category.icon),
                    title: Text(p.item.title),
                    subtitle: Text(p.result == null
                        ? 'Tap to look it up'
                        : n == 0
                            ? 'No matches found. Tap to search differently'
                            : '$n possible matches. Tap to choose'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _note == null ? () => _fix(p) : null,
                  );
                },
              ),
            ),
            if (_pending.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _tidyRest,
                      icon: const Icon(Icons.text_fields),
                      label: const Text('Tidy capital letters'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Done'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
