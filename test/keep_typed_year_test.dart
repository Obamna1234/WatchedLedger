// Regression test (found by the "Update keeps the library" device test,
// 2026-12-29): a title saved with its year but not matched ("Heat", 1995)
// was looked up in the background as just "Heat" and filed under a 1972
// film of the same name, overwriting the year. Made-up data only.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watchedledger/core/net/net_client.dart';
import 'package:watchedledger/core/settings.dart';
import 'package:watchedledger/data/covers/cover_cache.dart';
import 'package:watchedledger/data/db/database.dart';
import 'package:watchedledger/data/lookup/background_matcher.dart';
import 'package:watchedledger/data/lookup/lookup_service.dart';
import 'package:watchedledger/data/lookup/match_queue.dart';
import 'package:watchedledger/data/models.dart';

http.Response _json(Object body) => http.Response(jsonEncode(body), 200,
    headers: {'content-type': 'application/json; charset=utf-8'});

/// Wikipedia knows "Heat" films from [years]; nothing else answers.
MockClient _services(List<int> years) => MockClient((r) async {
      final host = r.url.host;
      if (host == 'en.wikipedia.org' && r.url.path.endsWith('/search/title')) {
        final q = (r.url.queryParameters['q'] ?? '').toLowerCase();
        return _json({
          'pages': [
            if (q.contains('heat'))
              for (final y in years)
                {
                  'title': 'Heat ($y film)',
                  'key': 'Heat_(${y}_film)',
                  'description': '$y film by Someone Example',
                },
          ],
        });
      }
      if (host == 'en.wikipedia.org') {
        return _json({'extract': 'Heat is an American crime film.'});
      }
      if (host == 'itunes.apple.com') return _json({'results': <Object>[]});
      if (host == 'www.wikidata.org') return _json({'search': <Object>[]});
      return http.Response('', 404);
    });

Future<(AppDatabase, SettingsController, NetClient)> _rig(
    List<int> years) async {
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final settings = SettingsController(db);
  await settings.load();
  final net = NetClient(isOffline: () => false, inner: _services(years));
  return (db, settings, net);
}

Future<int> _heat1995(AppDatabase db) => db.addItem(
    category: MediaCategory.movie,
    status: ListStatus.todo,
    title: 'Heat',
    year: 1995);

void main() {
  test('the search for a saved title carries its year', () {
    expect(LookupService.queryFor('Heat', 1995), 'Heat 1995');
    expect(LookupService.queryFor('Heat', null), 'Heat');
    expect(LookupService.queryFor('Dune 2021', 2021), 'Dune 2021',
        reason: 'a year already in the title is not added twice');
  });

  test('background lookup files the film from the saved year', () async {
    final (db, settings, net) = await _rig([1972, 1995]);
    final id = await _heat1995(db);
    await BackgroundMatcher(
      db: db,
      lookup: LookupService(net),
      covers: CoverCache(net, Directory.systemTemp),
      net: net,
      settings: settings,
    ).run();
    final item = (await db.itemById(id))!;
    expect(item.year, 1995);
    expect(item.matchState, MatchState.matched);
  });

  test('background lookup never swaps in another year', () async {
    final (db, settings, net) = await _rig([1972]);
    final id = await _heat1995(db);
    await BackgroundMatcher(
      db: db,
      lookup: LookupService(net),
      covers: CoverCache(net, Directory.systemTemp),
      net: net,
      settings: settings,
    ).run();
    final item = (await db.itemById(id))!;
    expect(item.year, 1995, reason: 'the year you saved is kept');
    expect(item.matchState, MatchState.unmatched);
  });

  test('"Match them" never swaps in another year either', () async {
    final (db, settings, net) = await _rig([1972]);
    final id = await _heat1995(db);
    final q = MatchQueue(
      db: db,
      lookup: LookupService(net),
      covers: CoverCache(net, Directory.systemTemp),
      net: net,
      settings: settings,
    );
    await q.start(await db.itemsToMatch());
    expect(q.filed, 0);
    expect(q.needYou.single.item.id, id, reason: 'listed for you to choose');
    expect((await db.itemById(id))!.year, 1995);
  });
}
