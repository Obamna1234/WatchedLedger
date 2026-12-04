import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/app_scope.dart';
import '../../core/sanitise.dart';
import '../../data/lookup/match_queue.dart';
import '../../data/models.dart';
import '../lookup/lookup_sheet.dart';

/// "Match uncategorised titles": looks up titles that were saved as typed
/// (for example after "Skip the rest" on an import) or have no genre. Clear
/// matches are filed straight away; the rest are listed so you can pick the
/// right one, save it as it is, or just leave it.
///
/// The work runs in the background ([MatchQueue]): you can leave this page
/// and keep using the app; a bar at the top of the home screen shows how
/// far it has got and brings you back here.
///
/// With [itemIds], only those items (from "select several → Look up").
/// With [start] false, it only shows the job already running or finished.
class MatchPage extends StatefulWidget {
  const MatchPage({super.key, this.itemIds, this.start = true});

  final List<int>? itemIds;
  final bool start;

  @override
  State<MatchPage> createState() => _MatchPageState();
}

class _MatchPageState extends State<MatchPage> {
  MatchQueue? _queue;
  MatchQueue? _own; // screen tests run without the app's queue
  bool _loading = true;

  MatchQueue get queue => _queue!;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_queue != null) return;
    final scope = AppScope.of(context);
    _queue = scope.matchQueue ??
        (_own = MatchQueue(
          db: scope.db,
          lookup: scope.lookup,
          covers: scope.covers,
          net: scope.net,
          settings: scope.settings,
        ));
    unawaited(_begin());
  }

  @override
  void dispose() {
    _own?.stop();
    super.dispose();
  }

  Future<void> _begin() async {
    final scope = AppScope.of(context);
    if (widget.start && !queue.running) {
      final ids = widget.itemIds;
      final all = ids == null
          ? await scope.db.itemsToMatch()
          : [
              for (final id in ids) ?await scope.db.itemById(id),
            ];
      if (!mounted) return;
      final items = [
        for (final i in all)
          if (scope.isVisible(i)) i,
      ];
      unawaited(queue.start(items));
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _fix(MatchNeeded p) async {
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
        await queue.apply(p.item.id, detailed);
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
    queue.resolved(p);
  }

  /// Gives the titles still listed tidy capitals ("a bronx tale" →
  /// "A Bronx Tale"); ones with deliberate capitals are left alone.
  Future<void> _tidyRest() async {
    final scope = AppScope.of(context);
    final db = scope.db;
    var changed = 0;
    for (final p in queue.needYou) {
      if (!scope.isVisible(p.item)) continue;
      final fresh = await db.itemById(p.item.id);
      if (fresh == null) continue;
      final tidy = tidyTitleCase(fresh.title);
      if (tidy == fresh.title || tidy.isEmpty) continue;
      final updated = fresh.copyWith(title: tidy, updatedAt: DateTime.now());
      await db.updateItem(updated);
      p.item = updated;
      changed++;
    }
    queue.refresh();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(changed == 0
            ? 'Nothing needed tidying.'
            : 'Tidied the capitals on $changed titles.')));
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: const Text('Match titles')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    return ListenableBuilder(
      listenable: queue,
      builder: (context, _) =>
          queue.running ? _progress(context) : _review(context),
    );
  }

  Widget _progress(BuildContext context) {
    final theme = Theme.of(context);
    final total = queue.total;
    final done = queue.done;
    return Scaffold(
      appBar: AppBar(title: const Text('Finding details')),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    minHeight: 8,
                    value: total == 0 || done == 0 ? null : done / total,
                  ),
                ),
                const SizedBox(height: 16),
                Text('$done of $total', style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text('${queue.filed} filed so far',
                    style: theme.textTheme.bodyMedium),
                const SizedBox(height: 24),
                Text(
                  'This carries on while you use the rest of the app.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Text('Keep using the app'),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: queue.stop,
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
    final scope = AppScope.of(context);
    // Private titles stay out of sight while private items are hidden
    // (e.g. the app locked again after the job finished).
    final pending = [
      for (final p in queue.needYou)
        if (scope.isVisible(p.item)) p,
    ];
    final note = queue.note;
    final header = queue.total == 0 && pending.isEmpty
        ? 'Nothing to match: every title has its details.'
        : note ??
            (pending.isEmpty
                ? 'All done. ${queue.filed} titles were matched and filed.'
                : '${queue.filed} matched and filed. ${pending.length} need '
                    'you: tap one to pick the right match, or leave it as '
                    'it is.');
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
                itemCount: pending.length,
                itemBuilder: (context, i) {
                  final p = pending[i];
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
                    onTap: note == null ? () => _fix(p) : null,
                  );
                },
              ),
            ),
            if (pending.isNotEmpty)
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
                      onPressed: () {
                        queue.clear();
                        Navigator.of(context).maybePop();
                      },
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
