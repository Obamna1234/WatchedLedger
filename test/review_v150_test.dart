// Fixes from the security and privacy review for 1.5.0
// (docs/reviews/v1.5.0.md). Made-up data only.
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
import 'package:watchedledger/data/covers/cover_cache.dart';
import 'package:watchedledger/data/db/database.dart';
import 'package:watchedledger/data/lookup/background_matcher.dart';
import 'package:watchedledger/data/lookup/json_read.dart';
import 'package:watchedledger/data/lookup/link_lookup.dart';
import 'package:watchedledger/data/lookup/lookup_service.dart';
import 'package:watchedledger/data/lookup/match_queue.dart';
import 'package:watchedledger/data/models.dart';
import 'package:watchedledger/features/match/match_page.dart';

http.Response _html(String body) => http.Response(body, 200,
    headers: {'content-type': 'text/html; charset=utf-8'});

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

void main() {
  testWidgets(
      'M1: private titles are not listed while private items are hidden',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final settings = SettingsController(db);
    await settle(tester, settings.load());
    // Offline: the queue lists everything without sending anything.
    await settle(tester, settings.setOfflineMode(true));
    final net = NetClient(isOffline: () => settings.offlineMode);
    final secretId = await settle(
        tester,
        db.addItem(
            category: MediaCategory.movie,
            status: ListStatus.todo,
            title: 'Secret Film Title'));
    final secret = (await settle(tester, db.itemById(secretId)))!;
    await settle(tester, db.updateItem(secret.copyWith(isPrivate: true)));
    await settle(
        tester,
        db.addItem(
            category: MediaCategory.movie,
            status: ListStatus.todo,
            title: 'Open Film Title'));
    final q = MatchQueue(
      db: db,
      lookup: LookupService(net),
      covers: CoverCache(net, Directory.systemTemp),
      net: net,
      settings: settings,
    );
    // Started while private items were shown…
    await settle(tester, q.start(await settle(tester, db.itemsToMatch())));
    expect(q.needYou, hasLength(2));

    // …then the app locked again.
    await tester.pumpWidget(AppScope(
      db: db,
      settings: settings,
      net: net,
      lookup: LookupService(net),
      covers: CoverCache(net, Directory.systemTemp),
      network: NetworkStatus(),
      matchQueue: q,
      showPrivate: false,
      child: const MaterialApp(home: MatchPage(start: false)),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Open Film Title'), findsOneWidget);
    expect(find.text('Secret Film Title'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  group('L1: sign-in pages are not saved as posts', () {
    LinkPreview? read(String title, String site, {String? url}) =>
        LinkLookup.readPreview(
            '<meta property="og:title" content="$title">'
            '${url == null ? '' : '<meta property="og:url" content="$url">'}',
            site: site);

    test('in their various forms', () {
      expect(read('Login • Instagram', 'instagram'), isNull);
      expect(read('Facebook - log in or sign up', 'facebook'), isNull);
      expect(read('Log in to Facebook', 'facebook'), isNull);
      expect(read('Sign up for BitChute', 'bitchute'), isNull);
      expect(
          read('Anything', 'instagram',
              url: 'https://www.instagram.com/accounts/login/'),
          isNull);
      expect(read('Anything', 'facebook', url: 'https://www.facebook.com/login/'),
          isNull);
      // A real post still comes through.
      expect(read('A cooking video | Facebook', 'facebook')?.title,
          'A cooking video');
    });
  });

  test('L3: reading a big hostile page is quick and finds the head tags', () {
    final head = '<head><meta property="og:title" content="Real title">'
        '</head>';
    final junk = '<meta ${'x' * 50}' * 60000; // ~3 MB of unclosed tags
    final watch = Stopwatch()..start();
    final p = LinkLookup.readPreview('$head$junk', site: 'facebook');
    watch.stop();
    expect(p?.title, 'Real title');
    expect(watch.elapsedMilliseconds, lessThan(1500));

    final noHead = '$junk<meta property="og:title" content="Late">';
    final watch2 = Stopwatch()..start();
    LinkLookup.readPreview(noHead, site: 'facebook');
    expect(watch2.elapsedMilliseconds, lessThan(1500));
  });

  test('L4: a web page counts as "everything" on mobile data', () async {
    var sent = 0;
    final net = NetClient(
      isOffline: () => false,
      // On mobile data with "lookups only".
      mayUseConnection: (p) => p == NetPurpose.lookup,
      inner: MockClient((_) async {
        sent++;
        return _html('<meta property="og:title" content="X">');
      }),
    );
    await expectLater(
        LinkLookup(net).lookup(Uri.parse('https://www.facebook.com/watch?v=1')),
        throwsA(isA<NotOnWifiException>()));
    expect(sent, 0);
  });

  group('L5: share-tracking parameters are never sent', () {
    String clean(String s) => LinkLookup.withoutTracking(Uri.parse(s)).toString();

    test('removed', () {
      expect(clean('https://youtu.be/abc?si=TRACK&t=42'),
          'https://youtu.be/abc?t=42');
      expect(clean('https://www.youtube.com/watch?v=abc&feature=share&pp=x'),
          'https://www.youtube.com/watch?v=abc');
      expect(clean('https://open.spotify.com/episode/1?si=TRACK&utm_source=x'),
          'https://open.spotify.com/episode/1');
      expect(clean('https://x.com/a/status/1?s=20&t=TRACK'),
          'https://x.com/a/status/1');
      expect(clean('https://www.tiktok.com/@a/video/1?is_from_webapp=1#x'),
          'https://www.tiktok.com/@a/video/1');
    });

    test('the oEmbed request carries the clean link', () {
      final e = LinkLookup.endpointFor(
          Uri.parse('https://x.com/a/status/1?s=20&t=TRACK'))!;
      expect(e.queryParameters['url'], 'https://x.com/a/status/1');
    });
  });

  test('L7: a web page address is never taken as a picture', () {
    expect(safeImageUrl('https://www.facebook.com/tr?id=1&ev=PageView'),
        isNull);
    expect(safeImageUrl('https://www.instagram.com/x.jpg'), isNull);
    expect(safeImageUrl('https://www.bitchute.com/x.jpg'), isNull);
    expect(safeImageUrl('https://publish.twitter.com/x.jpg'), isNull);
    expect(safeImageUrl('https://scontent.xx.fbcdn.net/v/a.jpg'), isNotNull);
    expect(safeImageUrl('https://static-3.bitchute.com/a.jpg'), isNotNull);
  });

  group('L6, L9: background jobs', () {
    late AppDatabase db;
    late SettingsController settings;
    late List<Uri> sent;
    late NetClient net;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      settings = SettingsController(db);
      await settings.load();
      sent = [];
      net = NetClient(
        isOffline: () => settings.offlineMode,
        inner: MockClient((r) async {
          sent.add(r.url);
          if (r.url.host == 'www.facebook.com') {
            return _html('<meta property="og:title" content="A video">');
          }
          return http.Response(jsonEncode({'pages': [], 'results': [],
              'search': []}), 200,
              headers: {'content-type': 'application/json'});
        }),
      );
    });
    tearDown(() => db.close());

    test('L9: only the exact placeholder is replaced', () async {
      final placeholder = await db.addItem(
          category: MediaCategory.video,
          status: ListStatus.todo,
          title: 'Link from facebook.com',
          link: 'https://www.facebook.com/watch?v=1',
          matchState: MatchState.manual);
      final typed = await db.addItem(
          category: MediaCategory.video,
          status: ListStatus.todo,
          title: 'Link From Facebook.com group',
          link: 'https://www.facebook.com/watch?v=2',
          matchState: MatchState.manual);
      await BackgroundMatcher(
        db: db,
        lookup: LookupService(net),
        covers: CoverCache(net, Directory.systemTemp),
        net: net,
        settings: settings,
      ).run();
      expect((await db.itemById(placeholder))!.title, 'A video');
      expect((await db.itemById(typed))!.title,
          'Link From Facebook.com group');
    });

    test('L9: links older than a month are left alone', () async {
      final id = await db.addItem(
          category: MediaCategory.video,
          status: ListStatus.todo,
          title: 'Link from facebook.com',
          link: 'https://www.facebook.com/watch?v=3',
          matchState: MatchState.manual);
      final item = (await db.itemById(id))!;
      await db.updateItem(item.copyWith(
          addedAt: DateTime.now().subtract(const Duration(days: 40))));
      await BackgroundMatcher(
        db: db,
        lookup: LookupService(net),
        covers: CoverCache(net, Directory.systemTemp),
        net: net,
        settings: settings,
      ).run();
      expect(sent.where((u) => u.host == 'www.facebook.com'), isEmpty);
    });

    test('L6: turning lookups off stops a running match job', () async {
      for (var i = 0; i < 12; i++) {
        await db.addItem(
            category: MediaCategory.movie,
            status: ListStatus.todo,
            title: 'zzqx title $i');
      }
      final q = MatchQueue(
        db: db,
        lookup: LookupService(net),
        covers: CoverCache(net, Directory.systemTemp),
        net: net,
        settings: settings,
      );
      var turnedOff = false;
      q.addListener(() {
        if (q.done >= 1 && !turnedOff) {
          turnedOff = true;
          settings.setLookupsEnabled(false).ignore();
        }
      });
      await q.start(await db.itemsToMatch());
      expect(q.done, lessThan(12));
      expect(q.needYou, hasLength(12), reason: 'nothing is lost');
    });
  });

  test('N2: a long title is never cut in the middle of an emoji', () {
    final t = LinkLookup.shortTitle('${'a' * 99}\u{1F600} and more words');
    expect(t, endsWith('…'));
    final units = t.codeUnits;
    final last = units[units.length - 2];
    expect(last >= 0xD800 && last <= 0xDBFF, isFalse,
        reason: 'no half of a surrogate pair before the …');
  });
}
