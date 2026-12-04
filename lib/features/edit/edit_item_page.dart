import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_scope.dart';
import '../../core/open_link.dart';
import '../../core/sanitise.dart';
import '../../data/db/database.dart';
import '../../data/genres.dart';
import '../../data/lookup/candidate.dart';
import '../../data/lookup/more_by.dart';
import '../../data/models.dart';
import '../../data/tags.dart';
import '../lookup/lookup_sheet.dart';
import '../lookup/remote_thumb.dart';
import '../more_by/more_by_page.dart';
import '../episodes/episodes_page.dart';
import 'edit_sections.dart';

/// What happened on the edit screen, so the list can offer Undo.
sealed class EditOutcome {
  const EditOutcome();
}

class EditSaved extends EditOutcome {
  const EditSaved(this.previous, this.updated);
  final MediaItem previous;
  final MediaItem updated;
}

class EditDeleteRequested extends EditOutcome {
  const EditDeleteRequested();
}

const int kMaxGenreLength = 40;

class EditItemPage extends StatefulWidget {
  const EditItemPage({super.key, required this.item});

  final MediaItem item;

  @override
  State<EditItemPage> createState() => _EditItemPageState();
}

class _EditItemPageState extends State<EditItemPage> {
  late final TextEditingController _title =
      TextEditingController(text: widget.item.title);
  late final TextEditingController _year =
      TextEditingController(text: widget.item.year?.toString() ?? '');
  late final TextEditingController _genre =
      TextEditingController(text: widget.item.genre);
  late List<String> _extraGenres = decodeGenres(widget.item.extraGenres);
  late final TextEditingController _creator =
      TextEditingController(text: widget.item.creator ?? '');
  late final TextEditingController _where =
      TextEditingController(text: widget.item.whereToWatch ?? '');
  late final TextEditingController _recommendedBy =
      TextEditingController(text: widget.item.recommendedBy ?? '');
  late List<String> _watchWith = decodeTags(widget.item.watchWith);
  late bool _upcoming = widget.item.upcoming;
  late bool _private = widget.item.isPrivate;
  late DateTime? _releaseDate = widget.item.releaseDate;
  late final TextEditingController _link =
      TextEditingController(text: widget.item.link ?? '');
  late final TextEditingController _note =
      TextEditingController(text: widget.item.note ?? '');

  late MediaCategory _category = widget.item.category;
  late ListStatus _status = widget.item.status;
  late int? _rating = widget.item.rating;
  late int? _season = widget.item.season;
  late int? _episode = widget.item.episode;
  late List<String> _tags = itemTags(widget.item);
  late bool _following = widget.item.following;
  late ProgressUnit? _progressUnit = widget.item.progressUnit;
  late int? _progressCurrent = widget.item.progressCurrent;
  late int? _progressTotal = widget.item.progressTotal ??
      (widget.item.progressUnit == null ? widget.item.pages : null);
  late DateTime? _completedAt = widget.item.completedAt;

  // Lookup data; changed by "Look up details".
  late String? _coverUrl = widget.item.coverUrl;
  late String? _coverFile = widget.item.coverFile;
  late String? _source = widget.item.source;
  late String? _sourceId = widget.item.sourceId;
  late MatchState _matchState = widget.item.matchState;

  final _formKey = GlobalKey<FormState>();

  @override
  void dispose() {
    _title.dispose();
    _year.dispose();
    _genre.dispose();
    _creator.dispose();
    _note.dispose();
    _link.dispose();
    _where.dispose();
    _recommendedBy.dispose();
    super.dispose();
  }

  String? _validateYear(String? raw) {
    final text = (raw ?? '').trim();
    if (text.isEmpty) return null;
    final year = int.tryParse(text);
    final max = DateTime.now().year + 10;
    if (year == null || year < 1000 || year > max) {
      return 'Enter a year between 1000 and $max';
    }
    return null;
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Check the field marked in red (it may be under '
              '"More details").')));
      return;
    }
    final now = DateTime.now();
    final previous = widget.item;

    final genre = cleanText(_genre.text, maxLength: kMaxGenreLength);
    final creator = cleanText(_creator.text);
    final note = cleanText(_note.text, maxLength: kMaxNoteLength);
    final isSeries = _category == MediaCategory.series;
    final hasProgress = (_category == MediaCategory.book ||
            _category == MediaCategory.audiobook) &&
        (_progressCurrent != null || _progressTotal != null);

    DateTime? completedAt;
    if (_status == ListStatus.done) {
      completedAt = _completedAt ?? now;
    }

    final updated = previous.copyWith(
      title: cleanTitle(_title.text),
      category: _category,
      status: _status,
      year: Value(int.tryParse(_year.text.trim())),
      genre: genre.isEmpty ? kUncategorised : genre,
      extraGenres: Value(encodeGenres([
        for (final g in _extraGenres)
          if (g.toLowerCase() != genre.toLowerCase()) g,
      ])),
      creator: Value(creator.isEmpty ? null : creator),
      rating: Value(_rating),
      note: Value(note.isEmpty ? null : note),
      link: Value(cleanLink(_link.text)),
      whereToWatch: Value(cleanPersonOrPlace(_where.text)),
      recommendedBy: Value(cleanPersonOrPlace(_recommendedBy.text)),
      watchWith: Value(encodeTags(_watchWith)),
      upcoming: _upcoming,
      isPrivate: _private,
      releaseDate: Value(_upcoming ? _releaseDate : null),
      season: Value(isSeries ? _season : null),
      episode: Value(isSeries ? _episode : null),
      completedAt: Value(completedAt),
      tags: Value(encodeTags(_tags)),
      following: _following,
      progressUnit: Value(hasProgress ? _progressUnitFor(_category, _progressUnit) : null),
      progressCurrent: Value(hasProgress ? _progressCurrent : null),
      progressTotal: Value(hasProgress ? _progressTotal : null),
      coverUrl: Value(_coverUrl),
      coverFile: Value(_coverFile),
      source: Value(_source),
      sourceId: Value(_sourceId),
      matchState: _matchState,
      updatedAt: now,
    );

    final scope = AppScope.of(context);
    await scope.db.updateItem(updated);
    final reminders = scope.reminders;
    if (reminders != null &&
        (updated.upcoming || previous.upcoming) &&
        updated.releaseDate != previous.releaseDate) {
      unawaited(reminders.run());
    }
    if (!mounted) return;
    Navigator.of(context).pop(EditSaved(previous, updated));
  }

  /// Episode ticks move the S/E counters; pick those up when coming back.
  Future<void> _openEpisodes() async {
    final db = AppScope.of(context).db;
    await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => EpisodesPage(item: widget.item)));
    final fresh = await db.itemById(widget.item.id);
    if (!mounted || fresh == null) return;
    setState(() {
      _season = fresh.season;
      _episode = fresh.episode;
      _following = fresh.following;
      _status = fresh.status;
      _completedAt = fresh.completedAt;
    });
  }

  Future<void> _lookUp() async {
    final choice = await showLookupSheet(
      context,
      category: _category,
      query: cleanTitle(_title.text),
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case PickedCandidate(:final candidate):
        final detailed = await AppScope.of(context).lookup.details(candidate);
        if (!mounted) return;
        setState(() => _applyCandidate(detailed));
      case SaveAsTyped(:final text):
        setState(() {
          _title.text = text;
          _matchState = MatchState.manual;
        });
    }
  }

  void _applyCandidate(LookupCandidate c) {
    _title.text = c.title;
    if (c.year != null) _year.text = '${c.year}';
    if (c.genre != kUncategorised) {
      _genre.text = c.genre;
      _extraGenres = c.extraGenres;
    }
    if (c.creator != null) _creator.text = c.creator!;
    if (c.coverUrl != null && c.coverUrl != _coverUrl) {
      _coverUrl = c.coverUrl;
      _coverFile = null; // the list will download the new cover
    }
    _source = c.source;
    _sourceId = c.sourceId;
    _matchState = MatchState.matched;
  }

  Future<void> _pickGenre() async {
    final inUse = await AppScope.of(context).db.genresInUse(_category);
    if (!mounted) return;
    final options = {...curatedGenres(_category), ...inUse}
        .where((g) => g != kUncategorised)
        .toList()
      ..sort(compareGenres);
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final g in options)
              ListTile(
                title: Text(g),
                trailing: g == _genre.text ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(context, g),
              ),
            ListTile(
              title: const Text(kUncategorised),
              onTap: () => Navigator.pop(context, kUncategorised),
            ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) setState(() => _genre.text = picked);
  }

  Future<void> _pickCompletedDate() async {
    final now = DateTime.now();
    final current = _completedAt;
    final picked = await showDatePicker(
      context: context,
      initialDate: (current == null || current.isAfter(now)) ? now : current,
      firstDate: DateTime(1900),
      lastDate: now,
    );
    if (picked != null && mounted) setState(() => _completedAt = picked);
  }

  Future<void> _confirmDelete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this title?'),
        content: Text('"${widget.item.title}" will be removed. '
            'You can undo straight afterwards.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    Navigator.of(context).pop(const EditDeleteRequested());
  }

  /// Under "More details" while it's folded: what's filled in there, or
  /// what can be.
  String _moreSummary(String creatorLabel) {
    final filled = [
      if (_creator.text.trim().isNotEmpty) creatorLabel,
      if (_category != MediaCategory.video && _link.text.trim().isNotEmpty)
        'link',
      if (_where.text.trim().isNotEmpty) 'where to watch',
      if (_recommendedBy.text.trim().isNotEmpty) 'recommended by',
      if (_watchWith.isNotEmpty) 'watch with',
      if (_upcoming) 'not out yet',
      if (_private) 'private',
      if (_tags.isNotEmpty) 'tags',
    ];
    if (filled.isEmpty) {
      return '$creatorLabel, link, where to watch, tags, diary…';
    }
    final text = filled.join(', ');
    return text[0].toUpperCase() + text.substring(1);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const gap = SizedBox(height: 16);
    final creatorLabel = switch (_category) {
      MediaCategory.movie => 'Director',
      MediaCategory.series => 'Creator',
      MediaCategory.book => 'Author',
      MediaCategory.audiobook => 'Author / narrator',
      MediaCategory.podcast => 'Host',
      MediaCategory.game => 'Developer',
      MediaCategory.video => 'Channel',
    };

    return Scaffold(
      appBar: AppBar(
        title: const Text('Edit'),
        actions: [
          IconButton(
            tooltip: 'Delete',
            icon: const Icon(Icons.delete_outline),
            onPressed: _confirmDelete,
          ),
          TextButton(onPressed: _save, child: const Text('Save')),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            Row(
              children: [
                _coverFile != null
                    ? ItemCover(
                        item: widget.item.copyWith(
                          coverFile: Value(_coverFile),
                          coverUrl: Value(_coverUrl),
                        ),
                        width: 60,
                        height: 84,
                      )
                    : RemoteThumb(
                        key: ValueKey(_coverUrl),
                        url: _coverUrl,
                        category: _category,
                        width: 60,
                        height: 84,
                      ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        switch (_matchState) {
                          MatchState.matched =>
                              'Matched${_source == null ? '' : ' via ${_sourceLabel(_source!)}'}',
                          MatchState.manual => 'Saved as typed',
                          MatchState.unmatched => 'Not looked up yet',
                        },
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 4),
                      OutlinedButton.icon(
                        onPressed: _lookUp,
                        icon: const Icon(Icons.travel_explore),
                        label: const Text('Look up details'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            gap,
            TextFormField(
              controller: _title,
              decoration: const InputDecoration(
                labelText: 'Title',
                border: OutlineInputBorder(),
              ),
              textCapitalization: TextCapitalization.words,
              inputFormatters: [
                LengthLimitingTextInputFormatter(kMaxTitleLength),
              ],
              validator: (v) =>
                  cleanTitle(v ?? '').isEmpty ? 'Title is required' : null,
            ),
            gap,
            Row(
              children: [
                Expanded(
                  child: DropdownButton<MediaCategory>(
                    isExpanded: true,
                    value: _category,
                    items: [
                      for (final c in MediaCategory.values)
                        DropdownMenuItem(
                          value: c,
                          child: Row(
                            children: [
                              Icon(c.icon, size: 20),
                              const SizedBox(width: 8),
                              Text(c.tabLabel),
                            ],
                          ),
                        ),
                    ],
                    onChanged: (c) {
                      if (c != null) setState(() => _category = c);
                    },
                  ),
                ),
                const SizedBox(width: 12),
                SizedBox(
                  width: 120,
                  child: TextFormField(
                    controller: _year,
                    decoration: const InputDecoration(
                      labelText: 'Year',
                      border: OutlineInputBorder(),
                    ),
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(4),
                    ],
                    validator: _validateYear,
                  ),
                ),
              ],
            ),
            gap,
            SegmentedButton<ListStatus>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: ListStatus.todo,
                  label: Text(_category.todoLabel),
                ),
                ButtonSegment(
                  value: ListStatus.done,
                  label: Text(_category.doneLabel),
                ),
              ],
              selected: {_status},
              onSelectionChanged: (s) => setState(() => _status = s.first),
            ),
            if (_status == ListStatus.done)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.event_available_outlined),
                title: Text(completedLabel(_category, _completedAt ?? DateTime.now())),
                subtitle: const Text('Tap to change the date'),
                onTap: _pickCompletedDate,
              ),
            gap,
            TextFormField(
              controller: _genre,
              decoration: InputDecoration(
                labelText: 'Genre',
                helperText: _extraGenres.isEmpty
                    ? null
                    : 'Also: ${_extraGenres.join(', ')}',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: 'Pick a genre',
                  icon: const Icon(Icons.list),
                  onPressed: _pickGenre,
                ),
              ),
              textCapitalization: TextCapitalization.words,
              inputFormatters: [
                LengthLimitingTextInputFormatter(kMaxGenreLength),
              ],
            ),
            gap,
            Text('Your rating', style: theme.textTheme.titleSmall),
            Row(
              children: [
                for (var star = 1; star <= 5; star++)
                  IconButton(
                    tooltip: '$star star${star == 1 ? '' : 's'}',
                    icon: Icon(
                      (_rating ?? 0) >= star ? Icons.star : Icons.star_border,
                      color: theme.colorScheme.primary,
                    ),
                    // Tapping the current rating again clears it.
                    onPressed: () => setState(
                      () => _rating = _rating == star ? null : star,
                    ),
                  ),
              ],
            ),
            gap,
            TextFormField(
              controller: _note,
              decoration: const InputDecoration(
                labelText: 'Note (one line, optional)',
                border: OutlineInputBorder(),
              ),
              inputFormatters: [
                LengthLimitingTextInputFormatter(kMaxNoteLength),
              ],
            ),
            if (_category == MediaCategory.book ||
                _category == MediaCategory.audiobook) ...[
              gap,
              ProgressEditor(
                key: ValueKey(_category),
                category: _category,
                unit: _progressUnit,
                current: _progressCurrent,
                total: _progressTotal,
                onChanged: (unit, current, total) => setState(() {
                  final switched = unit != _progressUnit;
                  _progressUnit = unit;
                  _progressCurrent = current;
                  _progressTotal = switched && unit == ProgressUnit.pages
                      ? widget.item.pages
                      : total;
                }),
              ),
            ],
            if (_category == MediaCategory.series) ...[
              gap,
              OutlinedButton.icon(
                icon: const Icon(Icons.format_list_numbered),
                label: Text(_following
                    ? 'Seasons & episodes (following)'
                    : 'Seasons & episodes'),
                onPressed: _openEpisodes,
              ),
              if (widget.item.source != 'tvmaze')
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Tick seasons and episodes by hand. Matching the show '
                    'with TVmaze ("Look up details") adds the real episode '
                    'list and "new episode" reminders.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              gap,
              Text('Progress', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _Counter(
                      label: 'Season',
                      value: _season,
                      onChanged: (v) => setState(() => _season = v),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _Counter(
                      label: 'Episode',
                      value: _episode,
                      onChanged: (v) => setState(() => _episode = v),
                    ),
                  ),
                ],
              ),
            ],
            // Videos live by their link, so it stays in view for them.
            if (_category == MediaCategory.video) ...[
              gap,
            TextFormField(
              controller: _link,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Link (optional)',
                hintText: 'https://…',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: 'Open link',
                  icon: const Icon(Icons.open_in_new),
                  onPressed: () => openLink(context, _link.text),
                ),
              ),
              validator: (v) => v == null || v.trim().isEmpty || cleanLink(v) != null
                  ? null
                  : 'That doesn\u2019t look like a web link',
              inputFormatters: [LengthLimitingTextInputFormatter(2000)],
            ),
            ],
            gap,
            Theme(
              // No divider lines above and below the fold-out.
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.zero,
                // Kept built while folded, so its fields are still checked
                // on Save.
                maintainState: true,
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                leading: const Icon(Icons.tune),
                title: const Text('More details'),
                subtitle: Text(_moreSummary(creatorLabel)),
                children: [
            TextFormField(
              controller: _creator,
              decoration: InputDecoration(
                labelText: '$creatorLabel (optional)',
                border: const OutlineInputBorder(),
              ),
              textCapitalization: TextCapitalization.words,
              inputFormatters: [
                LengthLimitingTextInputFormatter(kMaxTitleLength),
              ],
            ),
            ListenableBuilder(
              listenable: _creator,
              builder: (context, _) {
                final name = cleanText(_creator.text);
                if (!MoreByService.available(_category, name)) {
                  return const SizedBox.shrink();
                }
                return Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    icon: const Icon(Icons.person_search_outlined),
                    label: Text('More by ${MoreByService.primaryName(name)}'),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            MoreByPage(creator: name, category: _category),
                      ),
                    ),
                  ),
                );
              },
            ),
            if (_category != MediaCategory.video) ...[
            gap,
            TextFormField(
              controller: _link,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Link (optional)',
                hintText: 'https://…',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: 'Open link',
                  icon: const Icon(Icons.open_in_new),
                  onPressed: () => openLink(context, _link.text),
                ),
              ),
              validator: (v) => v == null || v.trim().isEmpty || cleanLink(v) != null
                  ? null
                  : 'That doesn\u2019t look like a web link',
              inputFormatters: [LengthLimitingTextInputFormatter(2000)],
            ),
            ],
            gap,
            WhereField(controller: _where),
            gap,
            TextFormField(
              controller: _recommendedBy,
              textCapitalization: TextCapitalization.words,
              inputFormatters: [LengthLimitingTextInputFormatter(60)],
              decoration: const InputDecoration(
                labelText: 'Recommended by (optional)',
                prefixIcon: Icon(Icons.record_voice_over_outlined),
                border: OutlineInputBorder(),
              ),
            ),
            gap,
            TagEditor(
              title: 'Watch with',
              hint: 'Add a name',
              icon: Icons.group_outlined,
              tags: _watchWith,
              suggestions: (db) => db.peopleInUse(),
              onChanged: (t) => setState(() => _watchWith = t),
            ),
            gap,
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.hourglass_top),
              title: const Text('Not out yet'),
              subtitle: Text(!_upcoming
                  ? 'Keeps it in a "Not out yet" group at the top.'
                  : _releaseDate == null
                      ? 'Tap the date to add when it comes out.'
                      : 'Expected ${_releaseDate!.day}/${_releaseDate!.month}/'
                          '${_releaseDate!.year}. With reminders on, the '
                          'phone reminds you that day.'),
              value: _upcoming,
              onChanged: (v) => setState(() => _upcoming = v),
            ),
            if (_upcoming)
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.event_outlined),
                  label: Text(_releaseDate == null
                      ? 'Add release date'
                      : 'Release date: ${_releaseDate!.day}/'
                          '${_releaseDate!.month}/${_releaseDate!.year}'),
                  onPressed: () async {
                    final now = DateTime.now();
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _releaseDate ?? now,
                      firstDate: DateTime(now.year - 1),
                      lastDate: DateTime(now.year + 10),
                    );
                    if (picked != null && mounted) {
                      setState(() => _releaseDate =
                          DateTime(picked.year, picked.month, picked.day, 9));
                    }
                  },
                ),
              ),
            Builder(builder: (context) {
              final lock = AppScope.of(context).lock;
              final lockOn = lock?.enabled ?? false;
              return SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.visibility_off_outlined),
                title: const Text('Private'),
                subtitle: Text(lockOn
                    ? 'Hidden until you choose "Show private items" in '
                        'More > App lock (needs your PIN). Never shown '
                        'in the widget or in shared folders.'
                    : 'Turn on the app lock first (More > App lock).'),
                value: _private,
                onChanged: lockOn || _private
                    ? (v) => setState(() => _private = v)
                    : null,
              );
            }),
            gap,
            TagEditor(
              tags: _tags,
              onChanged: (t) => setState(() => _tags = t),
            ),
            gap,
            DiarySection(
              item: widget.item,
              onRewatch: (date) => setState(() {
                _status = ListStatus.done;
                final c = _completedAt;
                if (c == null || date.isAfter(c)) _completedAt = date;
              }),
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

/// A − value + stepper. Going below 1 clears the value.
class _Counter extends StatelessWidget {
  const _Counter({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final int? value;
  final ValueChanged<int?> onChanged;

  @override
  Widget build(BuildContext context) {
    final v = value;
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            tooltip: 'Previous $label',
            icon: const Icon(Icons.remove),
            onPressed: v == null ? null : () => onChanged(v <= 1 ? null : v - 1),
          ),
          Text(v?.toString() ?? '–'),
          IconButton(
            tooltip: 'Next $label',
            icon: const Icon(Icons.add),
            onPressed: v != null && v >= 999
                ? null
                : () => onChanged((v ?? 0) + 1),
          ),
        ],
      ),
    );
  }
}

ProgressUnit _progressUnitFor(MediaCategory c, ProgressUnit? chosen) =>
    c == MediaCategory.audiobook
        ? ProgressUnit.minutes
        : (chosen == ProgressUnit.percent
            ? ProgressUnit.percent
            : ProgressUnit.pages);

String _sourceLabel(String source) => switch (source) {
      'itunes' => 'iTunes',
      'tvmaze' => 'TVmaze',
      'openlibrary' => 'Open Library',
      'googlebooks' => 'Google Books',
      'wikipedia' || 'wikipedia-game' => 'Wikipedia',
      'wikidata' => 'Wikidata',
      'link' => 'the link',
      _ => source,
    };
