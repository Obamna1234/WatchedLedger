// Stage 12 (owner's requests of 4 December): matching in the background
// with a bar at the top, Wikipedia's fuller app name, a shared "slow down",
// link previews for Facebook / Instagram / X / BitChute, "Add 'X'" from a
// search that found nothing, the import progress feed, the slate blue
// default theme and the simpler Edit screen. Made-up data only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watchedledger/core/app_scope.dart';
import 'package:watchedledger/core/net/net_client.dart';
import 'package:watchedledger/core/net/network_status.dart';
import 'package:watchedledger/core/settings.dart';
import 'package:watchedledger/core/theme.dart';
import 'package:watchedledger/data/covers/cover_cache.dart';
import 'package:watchedledger/data/db/database.dart';
import 'package:watchedledger/data/lookup/candidate.dart';
import 'package:watchedledger/data/lookup/link_lookup.dart';
import 'package:watchedledger/data/lookup/lookup_service.dart';
import 'package:watchedledger/data/lookup/match_queue.dart';
import 'package:watchedledger/data/models.dart';
import 'package:watchedledger/data/transfer/import_parsers.dart';
import 'package:watchedledger/data/transfer/import_plan.dart';
import 'package:watchedledger/features/add/quick_add_bar.dart';
import 'package:watchedledger/features/edit/edit_item_page.dart';
import 'package:watchedledger/features/match/match_banner.dart';

http.Response _json(Object body) => http.Response(jsonEncode(body), 200,
    headers: {'content-type': 'application/json; charset=utf-8'});

/// Wikipedia knows one film, "Heat" (1995); nobody knows anything else.
Future<http.Response> _services(http.Request r) async {
  final host = r.url.host;
  if (host == 'en.wikipedia.org' && r.url.path.endsWith('/search/title')) {
    final q = (r.url.queryParameters['q'] ?? '').toLowerCase();
    return _json({
      'pages': [
        if (q == 'heat')
          {
            'title': 'Heat (1995 film)',
            'key': 'Heat_(1995_film)',
            'description': '1995 film by Michael Mann',
          },
      ],
    });
  }
  if (host == 'en.wikipedia.org') {
    return _json({'extract': 'Heat is a 1995 American crime film.'});
  }
  if (host == 'itunes.apple.com') return _json({'results': <Object>[]});
  if (host == 'www.wikidata.org') return _json({'search': <Object>[]});
  return http.Response('', 404);
}

class _Rig {
  _Rig(this.db, this.settings, this.net, this.requests);
  final AppDatabase db;
  final SettingsController settings;
  final NetClient net;
  final List<http.Request> requests;

  LookupService get lookup => LookupService(net);
  CoverCache get covers => CoverCache(net, Directory.systemTemp);

  MatchQueue queue() => MatchQueue(
        db: db,
        lookup: lookup,
        covers: covers,
        net: net,
        settings: settings,
      );

  Future<int> add(String title,
          [MediaCategory c = MediaCategory.movie]) =>
      db.addItem(category: c, status: ListStatus.todo, title: title);
}

Future<_Rig> _rig() async {
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final settings = SettingsController(db);
  await settings.load();
  final requests = <http.Request>[];
  final net = NetClient(
    isOffline: () => settings.offlineMode,
    inner: MockClient((r) {
      requests.add(r);
      return _services(r);
    }),
  );
  return _Rig(db, settings, net, requests);
}

/// Waits for [future] by advancing the test clock.
Future<T> settle<T>(WidgetTester tester, Future<T> future) async {
  late T value;
  var done = false;
  Object? error;
  future.then((v) {
    value = v;
    done = true;
  }, onError: (Object e) {
    error = e;
    done = true;
  }).ignore();
  for (var i = 0; i < 200 && !done; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  if (error != null) throw error!;
  expect(done, isTrue, reason: 'timed out');
  return value;
}

Future<void> finish(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 10));
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  group('Wikipedia gets the fuller app name (owner chose 2026-12-04)', () {
    test('only Wikimedia hosts get the version and GitHub page', () {
      for (final host in [
        'en.wikipedia.org',
        'www.wikidata.org',
        'upload.wikimedia.org',
      ]) {
        final ua = NetClient.userAgentFor(host);
        expect(ua, startsWith('WatchedLedger/'));
        expect(ua, contains('(https://github.com/Obamna1234/WatchedLedger)'));
      }
      for (final host in [
        'itunes.apple.com',
        'api.tvmaze.com',
        'www.facebook.com',
        'api.github.com',
        'en.wikipedia.org.evil.example',
      ]) {
        expect(NetClient.userAgentFor(host), 'WatchedLedger', reason: host);
      }
    });

    test('the header really goes out that way', () async {
      final r = await _rig();
      await r.net.getJson(Uri.https('en.wikipedia.org',
          '/w/rest.php/v1/search/title', {'q': 'heat'}));
      await r.net.getJson(Uri.https('itunes.apple.com', '/search'));
      expect(r.requests[0].headers['User-Agent'],
          NetClient.wikimediaUserAgent);
      expect(r.requests[1].headers['User-Agent'], 'WatchedLedger');
    });
  });

  test('a "slow down" from a service holds every request to it', () async {
    var calls = 0;
    final waits = <Duration>[];
    final net = NetClient(
      isOffline: () => false,
      inner: MockClient((_) async {
        calls++;
        return calls == 1
            ? http.Response('', 429, headers: {'retry-after': '4'})
            : _json({'ok': true});
      }),
      // Pretend to wait, so the test is instant.
      sleep: (d) async => waits.add(d),
    );
    await net.getJson(Uri.https('en.wikipedia.org', '/a'));
    // A second lookup straight after also waits out the 4 seconds,
    // instead of hitting the busy service again at once.
    await net.getJson(Uri.https('en.wikipedia.org', '/b'));
    expect(waits, hasLength(2));
    for (final w in waits) {
      expect(w.inMilliseconds, inInclusiveRange(3000, 4000));
    }
    // A different service isn't held up.
    waits.clear();
    await net.getJson(Uri.https('itunes.apple.com', '/c'));
    expect(waits, isEmpty);
  });

  group('Match in the background', () {
    test('clear matches are filed, the rest wait for you', () async {
      final r = await _rig();
      final heat = await r.add('heat');
      await r.add('zzqx unknown');
      await r.add('Some clip', MediaCategory.video);
      final q = r.queue();
      var updates = 0;
      q.addListener(() => updates++);

      final video = (await r.db.select(r.db.items).get())
          .firstWhere((i) => i.category == MediaCategory.video);
      await q.start(await r.db.itemsToMatch() + [video]);

      expect(q.running, isFalse);
      expect(q.total, 2, reason: 'videos are matched by link instead');
      expect(q.done, 2);
      expect(q.filed, 1);
      expect(q.needYou.single.item.title, 'zzqx unknown');
      expect(q.hasNews, isTrue);
      expect(updates, greaterThan(2), reason: 'the bar follows along');
      final filed = (await r.db.itemById(heat))!;
      expect(filed.title, 'Heat');
      expect(filed.year, 1995);
      expect(filed.matchState, MatchState.matched);
      expect(filed.typedTitle, 'heat');

      q.clear();
      expect(q.hasNews, isFalse);
    });

    test('Offline mode: nothing is sent, all are listed with the reason',
        () async {
      final r = await _rig();
      await r.add('heat');
      await r.settings.setOfflineMode(true);
      final q = r.queue();
      await q.start(await r.db.itemsToMatch());
      expect(r.requests, isEmpty);
      expect(q.note, contains('Offline mode'));
      expect(q.needYou, hasLength(1));
      expect(q.running, isFalse);
    });

    test('turning Offline mode on stops it; the rest are listed', () async {
      final r = await _rig();
      for (var i = 0; i < 12; i++) {
        await r.add('zzqx title $i');
      }
      final q = r.queue();
      q.addListener(() {
        if (q.done == 2 && !r.settings.offlineMode) {
          unawaited(r.settings.setOfflineMode(true));
        }
      });
      await q.start(await r.db.itemsToMatch());
      expect(q.running, isFalse);
      expect(q.done, lessThan(12));
      expect(q.needYou, hasLength(12), reason: 'nothing is lost');
    });

    test('a title you edited meanwhile is not overwritten', () async {
      final r = await _rig();
      final id = await r.add('heat');
      final q = r.queue();
      const c = LookupCandidate(
          title: 'Heat', year: 1995, source: 'wikipedia', sourceId: 'x');
      expect(
          await q.apply(id, c, unchangedSince: DateTime(2000)), isFalse);
      expect((await r.db.itemById(id))!.title, 'heat');
      expect(await q.apply(id, c), isTrue);
      expect((await r.db.itemById(id))!.title, 'Heat');
    });

    test('a second start while one runs is ignored', () async {
      final r = await _rig();
      await r.add('heat');
      final q = r.queue();
      final items = await r.db.itemsToMatch();
      final first = q.start(items);
      await q.start(items);
      await first;
      expect(q.total, 1);
      expect(q.filed, 1);
    });

    testWidgets('the bar shows the result and can be dismissed',
        (tester) async {
      final r = await settle(tester, _rig());
      await settle(tester, r.add('heat'));
      await settle(tester, r.add('zzqx unknown'));
      final q = r.queue();
      final items = await settle(tester, r.db.itemsToMatch());
      await settle(tester, q.start(items));
      await tester.pumpWidget(AppScope(
        db: r.db,
        settings: r.settings,
        net: r.net,
        lookup: r.lookup,
        covers: r.covers,
        network: NetworkStatus(),
        child: MaterialApp(
          home: Scaffold(body: MatchBanner(queue: q)),
        ),
      ));
      expect(find.text('1 filed · 1 need you'), findsOneWidget);
      expect(find.text('Review'), findsOneWidget);
      await tester.tap(find.byTooltip('Dismiss'));
      expect(q.hasNews, isFalse);
      await finish(tester);
    });
  });

  group('Link previews', () {
    test('only the page, without tracking parameters', () {
      Uri? page(String s) => LinkLookup.previewPageFor(Uri.parse(s));
      expect(
          page('https://www.facebook.com/watch?v=123&fbclid=TRACK')
              .toString(),
          'https://www.facebook.com/watch?v=123');
      expect(page('https://www.instagram.com/reel/AbC/?igsh=TRACK').toString(),
          'https://www.instagram.com/reel/AbC/');
      expect(page('https://www.bitchute.com/video/xyz/').toString(),
          'https://www.bitchute.com/video/xyz/');
      expect(page('https://fb.watch/abc/').toString(), 'https://fb.watch/abc/');
      // Not these: other sites, plain http, odd ports, look-alikes.
      expect(page('https://evil.example/watch?v=1'), isNull);
      expect(page('http://www.facebook.com/x'), isNull);
      expect(page('https://www.facebook.com:8443/x'), isNull);
      expect(page('https://facebook.com.evil.example/x'), isNull);
      // YouTube etc. keep using their own preview service.
      expect(page('https://www.youtube.com/watch?v=1'), isNull);
    });

    test('Facebook: title, page name and picture', () {
      const html = '<html><head>'
          '<meta property="og:title" content="Funny cat compilation | By '
          'Some Pet Page | Facebook">'
          '<meta property="og:image" content="https://scontent.xx.fbcdn.net/'
          'v/t15/abc.jpg?stp=1&amp;oh=2">'
          '</head></html>';
      final p = LinkLookup.readPreview(html, site: 'facebook')!;
      expect(p.title, 'Funny cat compilation');
      expect(p.creator, 'Some Pet Page');
      expect(p.image,
          'https://scontent.xx.fbcdn.net/v/t15/abc.jpg?stp=1&oh=2');
    });

    test('Instagram: the caption, with who posted it', () {
      const html = '<meta content=\'Jo Example on Instagram: "Sunset at '
          'the beach &amp; more"\' property=\'og:title\' />'
          '<meta property="og:image" content="https://scontent-syd2-1.'
          'cdninstagram.com/v/p.jpg" />';
      final p = LinkLookup.readPreview(html, site: 'instagram')!;
      expect(p.title, 'Sunset at the beach & more');
      expect(p.creator, 'Jo Example');
      expect(p.image, startsWith('https://scontent-syd2-1.cdninstagram.com/'));
    });

    test('BitChute: the site name is dropped', () {
      const html = '<meta property="og:title" content="My test video - '
          'BitChute"><meta property="og:image" content="https://static-3.'
          'bitchute.com/live/cover_images/x.jpg">';
      final p = LinkLookup.readPreview(html, site: 'bitchute')!;
      expect(p.title, 'My test video');
      expect(p.image, isNotNull);
    });

    test('sign-in pages and empty pages give nothing', () {
      for (final t in [
        'Log in or sign up to view',
        'Facebook',
        'Instagram',
        'Log into Facebook',
      ]) {
        expect(
            LinkLookup.readPreview(
                '<meta property="og:title" content="$t">',
                site: 'facebook'),
            isNull,
            reason: t);
      }
      expect(LinkLookup.readPreview('<html></html>', site: 'facebook'),
          isNull);
    });

    test('hostile pages: no hidden characters, no pictures from elsewhere',
        () {
      const html = '<meta property="og:title" content="Nice&#x202E;txt.exe'
          '&#xD800; video">'
          '<meta property="og:image" content="https://evil.example/x.jpg">';
      final p = LinkLookup.readPreview(html, site: 'facebook')!;
      expect(p.title, isNot(contains('\u202E')));
      expect(p.title, contains('Nice'));
      expect(p.image, isNull);
    });

    test('a whole caption is cut at a word', () {
      final long = List.filled(60, 'word').join(' ');
      final t = LinkLookup.shortTitle(long);
      expect(t.length, lessThanOrEqualTo(LinkLookup.maxLinkTitle + 1));
      expect(t, endsWith('…'));
      expect(t, isNot(contains('wor…')));
    });

    test('the image servers are allowed, nothing else new', () {
      bool ok(String s) => NetClient.isAllowed(Uri.parse(s));
      expect(ok('https://scontent.xx.fbcdn.net/v/a.jpg'), isTrue);
      expect(ok('https://scontent.cdninstagram.com/a.jpg'), isTrue);
      expect(ok('https://static-3.bitchute.com/a.jpg'), isTrue);
      expect(ok('https://publish.twitter.com/oembed'), isTrue);
      expect(ok('https://fbcdn.net.evil.example/a.jpg'), isFalse);
      expect(ok('https://pbs.twimg.com.evil.example/a.jpg'), isFalse);
    });

    test('X: the post text and author from its public oEmbed', () async {
      final seen = <Uri>[];
      final net = NetClient(
        isOffline: () => false,
        inner: MockClient((r) async {
          seen.add(r.url);
          return _json({
            'author_name': 'Some One',
            'html': '<blockquote class="twitter-tweet"><p lang="en" '
                'dir="ltr">Hello &amp; welcome<br>to the show</p>&mdash; '
                'Some One</blockquote>',
          });
        }),
      );
      final c = (await LinkLookup(net)
          .lookup(Uri.parse('https://x.com/someone/status/123')))!;
      expect(seen.single.host, 'publish.twitter.com');
      expect(seen.single.queryParameters['dnt'], 'true');
      expect(c.title, 'Hello & welcome to the show');
      expect(c.creator, 'Some One');
      expect(c.link, 'https://x.com/someone/status/123');
    });

    test('Facebook: the page is opened as a web page, once', () async {
      final seen = <http.Request>[];
      final net = NetClient(
        isOffline: () => false,
        inner: MockClient((r) async {
          seen.add(r);
          return http.Response(
              '<meta property="og:title" content="A video | Facebook">', 200,
              headers: {'content-type': 'text/html; charset=utf-8'});
        }),
      );
      final c = (await LinkLookup(net).lookup(
          Uri.parse('https://www.facebook.com/watch?v=9&fbclid=TRACK')))!;
      expect(c.title, 'A video');
      expect(seen.single.url.toString(), 'https://www.facebook.com/watch?v=9');
      expect(seen.single.headers['Accept'], 'text/html');
      expect(seen.single.headers['User-Agent'], 'WatchedLedger');
      expect(seen.single.headers.containsKey('Cookie'), isFalse);
    });

    test('Offline mode: nothing is sent for a link', () async {
      var sent = 0;
      final net = NetClient(
        isOffline: () => true,
        inner: MockClient((_) async {
          sent++;
          return http.Response('', 200);
        }),
      );
      await expectLater(
          LinkLookup(net)
              .lookup(Uri.parse('https://www.instagram.com/p/AbC/')),
          throwsA(isA<OfflineException>()));
      expect(sent, 0);
    });
  });

  test('import: each title is reported as it is looked up', () async {
    final r = await _rig();
    final parsed = parseImport('heat\nzzqx unknown');
    final entries =
        await prepareImport(r.db, parsed.rows, MediaCategory.movie);
    final looked = <String>[];
    await lookupAll(r.lookup, entries, onLooked: (e) => looked.add(e.title));
    expect(looked, hasLength(2));
    expect(looked, contains('Heat'));
  });

  group('Slate blue is the default theme', () {
    test('saved by name; new values only at the end', () {
      expect(AppThemeMode.values.map((m) => m.name),
          ['system', 'light', 'dark', 'amoled', 'slate']);
      expect(AppThemeModeLabels.shown.first, AppThemeMode.slate);
      expect(AppThemeModeLabels.shown.toSet(), AppThemeMode.values.toSet());
    });

    test('nobody chose: slate; a saved choice is kept', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final s = SettingsController(db);
      await s.load();
      expect(s.themeMode, AppThemeMode.slate);
      await s.setThemeMode(AppThemeMode.light);
      final again = SettingsController(db);
      await again.load();
      expect(again.themeMode, AppThemeMode.light);
    });

    test('slate is soft blue-grey, light stays white, dark stays dark', () {
      final slate = AppThemeMode.slate.lightData().colorScheme;
      expect(slate.surface, isNot(Colors.white));
      expect(slate.surface.b, greaterThan(slate.surface.r),
          reason: 'a cool, blue-grey page');
      expect(AppThemeMode.light.lightData().colorScheme.surface,
          Colors.white);
      expect(AppThemeMode.dark.darkData().colorScheme.brightness,
          Brightness.dark);
      expect(AppThemeMode.amoled.darkData().scaffoldBackgroundColor,
          Colors.black);
      expect(AppThemeMode.slate.materialMode, ThemeMode.light);
    });
  });

  testWidgets('"Add \'Heat\' to Movies" from search adds and looks it up',
      (tester) async {
    final r = await settle(tester, _rig());
    await tester.pumpWidget(AppScope(
      db: r.db,
      settings: r.settings,
      net: r.net,
      lookup: r.lookup,
      covers: r.covers,
      network: NetworkStatus(),
      child: const MaterialApp(
        home: Scaffold(
          body: QuickAddBar(
              category: MediaCategory.movie, initialText: 'heat'),
        ),
      ),
    ));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final items = await settle(tester, r.db.select(r.db.items).get());
    expect(items.single.title, 'Heat');
    expect(items.single.matchState, MatchState.matched);
    await finish(tester);
  });

  testWidgets('Edit: the main fields first, the rest under "More details"',
      (tester) async {
    final r = await settle(tester, _rig());
    final id = await settle(tester, r.add('Heat'));
    final item = (await settle(tester, r.db.itemById(id)))!;
    await tester.binding.setSurfaceSize(const Size(400, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(AppScope(
      db: r.db,
      settings: r.settings,
      net: r.net,
      lookup: r.lookup,
      covers: r.covers,
      network: NetworkStatus(),
      child: MaterialApp(home: EditItemPage(item: item)),
    ));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Title'), findsOneWidget);
    expect(find.text('Your rating'), findsOneWidget);
    expect(find.text('More details'), findsOneWidget);
    // Folded: those fields aren't shown at all.
    expect(find.text('Director (optional)'), findsNothing);
    expect(find.text('Recommended by (optional)'), findsNothing);
    await tester.ensureVisible(find.text('More details'));
    await tester.pump();
    await tester.tap(find.text('More details'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.scrollUntilVisible(
        find.text('Director (optional)'), 200,
        scrollable: find.byType(Scrollable).first);
    // On screen now (folded, the finder skips them as offstage).
    expect(find.text('Director (optional)'), findsOneWidget);
    await tester.scrollUntilVisible(
        find.text('Recommended by (optional)'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Recommended by (optional)'), findsOneWidget);
    await finish(tester);
  });
}
