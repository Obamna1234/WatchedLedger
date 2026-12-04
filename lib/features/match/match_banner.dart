import 'package:flutter/material.dart';

import '../../core/app_scope.dart';
import '../../data/lookup/match_queue.dart';
import 'match_page.dart';

/// The slim bar at the top of the home screen while titles are being
/// matched in the background ("Finding details · 120 of 850"), and after,
/// while some still need you. Tap it to see the details.
class MatchBanner extends StatelessWidget {
  const MatchBanner({super.key, required this.queue});

  final MatchQueue queue;

  void _open(BuildContext context) {
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => const MatchPage(start: false)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final running = queue.running;
    final total = queue.total;
    final done = queue.done;
    // Private titles aren't counted while private items are hidden.
    final scope = AppScope.of(context);
    final need = queue.needYou.where((p) => scope.isVisible(p.item)).length;
    final String text;
    if (running) {
      text = total == 0
          ? 'Finding details…'
          : 'Finding details · $done of $total';
    } else if (queue.note != null) {
      text = "Couldn't look up $need titles";
    } else {
      text = '${queue.filed} filed · $need need you';
    }

    return Material(
      color: scheme.secondaryContainer,
      child: InkWell(
        onTap: () => _open(context),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
              child: Row(
                children: [
                  if (running)
                    SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: scheme.onSecondaryContainer,
                      ),
                    )
                  else
                    Icon(Icons.auto_awesome,
                        size: 20, color: scheme.onSecondaryContainer),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSecondaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (running)
                    TextButton(
                      onPressed: () => _open(context),
                      child: const Text('Details'),
                    )
                  else ...[
                    TextButton(
                      onPressed: () => _open(context),
                      child: const Text('Review'),
                    ),
                    IconButton(
                      tooltip: 'Dismiss',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close),
                      onPressed: queue.clear,
                    ),
                  ],
                ],
              ),
            ),
            if (running)
              LinearProgressIndicator(
                minHeight: 3,
                value: total == 0 || done == 0 ? null : done / total,
              ),
          ],
        ),
      ),
    );
  }
}
