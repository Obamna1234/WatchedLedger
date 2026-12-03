// Regression tests for the v1.4.0 security and privacy review
// (docs/reviews/v1.4.0.md, findings L1–L5, N1, N2 and N6).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watchedledger/core/net/net_client.dart';
import 'package:watchedledger/core/sanitise.dart';
import 'package:watchedledger/core/settings.dart';
import 'package:watchedledger/core/update/app_updater.dart';
import 'package:watchedledger/data/db/database.dart';
import 'package:watchedledger/data/models.dart';
import 'package:watchedledger/data/tags.dart';
import 'package:watchedledger/data/transfer/backup.dart';

const _repo = AppUpdater.repo;

Map<String, Object?> _release(String version) => {
      'tag_name': 'v$version',
      'prerelease': false,
      'draft': false,
      'assets': [
        {
          'name': 'WatchedLedger-$version.apk',
          'browser_download_url':
              'https://github.com/$_repo/releases/download/v$version/'
                  'WatchedLedger-$version.apk',
        },
        {
          'name': 'SHA256SUMS.txt',
          'browser_download_url':
              'https://github.com/$_repo/releases/download/v$version/SHA256SUMS.txt',
        },
      ],
    };

http.Response _json(Object body) => http.Response.bytes(
    utf8.encode(jsonEncode(body)), 200,
    headers: {'content-type': 'application/json'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('L1: GitHub is only for app updates', () {
    test('lookups and covers may not go to GitHub', () {
      final gh = Uri.parse('https://github.com/a/b.png');
      expect(NetClient.isAllowed(gh), isFalse);
      expect(NetClient.isAllowed(Uri.parse('https://api.github.com/x')),
          isFalse);
      expect(NetClient.isAllowed(gh, purpose: NetPurpose.update), isTrue);
    });

    test('updates may not go to lookup or image hosts', () {
      expect(
          NetClient.isAllowed(Uri.parse('https://en.wikipedia.org/x'),
              purpose: NetPurpose.update),
          isFalse);
      expect(
          NetClient.isAllowed(Uri.parse('https://upload.wikimedia.org/x'),
              purpose: NetPurpose.update),
          isFalse);
      expect(
          NetClient.isAllowed(Uri.parse('http://github.com/x'),
              purpose: NetPurpose.update),
          isFalse);
    });

    test('a cover link pointing at GitHub sends nothing', () async {
      var sent = 0;
      final net = NetClient(
          isOffline: () => false,
          inner: MockClient((_) async {
            sent++;
            return http.Response('', 200);
          }));
      await expectLater(
          net.getBytes(Uri.parse('https://github.com/x.png'),
              purpose: NetPurpose.image),
          throwsA(isA<BlockedRequestException>()));
      expect(sent, 0);
    });
  });

  group('the updater', () {
    late AppDatabase db;
    late SettingsController settings;
    late Directory tmp;
    final calls = <MethodCall>[];
    const channel = MethodChannel('test/update-review');

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      settings = SettingsController(db);
      await settings.load();
      tmp = Directory.systemTemp.createTempSync('wl_update_review');
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'checkSignature' ? 'ok' : 'started';
      });
    });

    tearDown(() async {
      await db.close();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    AppUpdater updater(http.Client inner,
        {bool Function(NetPurpose)? mayUseConnection}) {
      final net = NetClient(
        isOffline: () => settings.offlineMode,
        inner: inner,
        mayUseConnection: mayUseConnection,
      );
      return AppUpdater(
        net: net,
        settings: settings,
        current: '1.3.0',
        downloadsDir: () async => tmp,
        channel: channel,
        isAndroid: true,
      );
    }

    test('L2: no daily check on mobile data when only lookups may use it',
        () async {
      final u = updater(
          MockClient((_) async => fail('nothing may be sent')),
          mayUseConnection: (p) => p == NetPurpose.lookup);
      expect(await u.check(now: DateTime(2026, 12, 4)), isNull);
    });

    test('L5: nothing else starts while a download is running', () async {
      final release = Completer<void>();
      var asked = 0;
      final u = updater(MockClient.streaming((req, _) async {
        if (req.url.host == 'api.github.com') {
          asked++;
          return http.StreamedResponse(
              Stream.value(utf8.encode(jsonEncode(_release('1.4.0')))), 200);
        }
        if (req.url.path.endsWith('SHA256SUMS.txt')) {
          return http.StreamedResponse(
              Stream.value(utf8.encode('${'0' * 64}  WatchedLedger-1.4.0.apk\n')),
              200);
        }
        await release.future; // the APK download is held open here
        return http.StreamedResponse(Stream.value([1, 2, 3]), 200);
      }));
      await u.check(force: true);
      expect(asked, 1);
      final running = u.downloadAndInstall();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(u.busy, isTrue);
      await u.check(force: true);
      await u.downloadAndInstall();
      expect(asked, 1, reason: 'no check while downloading');
      release.complete();
      await running;
      expect(calls, isEmpty, reason: 'the checksum did not match');
    });

    test('N2: switching Offline mode on stops a running download', () async {
      final more = StreamController<List<int>>();
      final u = updater(MockClient.streaming((req, _) async {
        if (req.url.host == 'api.github.com') {
          return http.StreamedResponse(
              Stream.value(utf8.encode(jsonEncode(_release('1.4.0')))), 200);
        }
        if (req.url.path.endsWith('SHA256SUMS.txt')) {
          return http.StreamedResponse(
              Stream.value(utf8.encode('${'a' * 64}  WatchedLedger-1.4.0.apk\n')),
              200);
        }
        return http.StreamedResponse(more.stream, 200, contentLength: 100);
      }));
      await u.check(force: true);
      final running = u.downloadAndInstall();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      more.add([1, 2, 3]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await settings.setOfflineMode(true);
      more.add([4, 5, 6]);
      await running;
      unawaited(more.close());
      expect(u.busy, isFalse);
      expect(calls, isEmpty);
      expect(File('${tmp.path}/updates/WatchedLedger-1.4.0.apk').existsSync(),
          isFalse);
    });

    test('N2: a leftover download is removed when the app starts', () async {
      final old = File('${tmp.path}/updates/WatchedLedger-1.3.0.apk')
        ..createSync(recursive: true);
      final u = updater(MockClient((_) async => fail('nothing may be sent')));
      await u.cleanUp();
      expect(old.existsSync(), isFalse);
    });
  });

  group('N6: download safety rules', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('wl_dl'));
    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    final apkUrl = Uri.parse(
        'https://github.com/$_repo/releases/download/v1.4.0/WatchedLedger-1.4.0.apk');

    test('a redirect to another host is refused and nothing is saved',
        () async {
      final net = NetClient(
          isOffline: () => false,
          inner: MockClient((req) async {
            if (req.url.host == 'github.com') {
              return http.Response('', 302,
                  headers: {'location': 'https://evil.example.com/a.apk'});
            }
            return fail('must not reach ${req.url.host}');
          }));
      final into = File('${tmp.path}/a.apk');
      await expectLater(net.download(apkUrl, into),
          throwsA(isA<BlockedRequestException>()));
      expect(into.existsSync(), isFalse);
    });

    test('the allowed GitHub download redirect is followed', () async {
      final net = NetClient(
          isOffline: () => false,
          inner: MockClient((req) async {
            if (req.url.host == 'github.com') {
              return http.Response('', 302, headers: {
                'location':
                    'https://release-assets.githubusercontent.com/x/a.apk'
              });
            }
            return http.Response.bytes([1, 2, 3], 200);
          }));
      final into = File('${tmp.path}/a.apk');
      await net.download(apkUrl, into);
      expect(into.readAsBytesSync(), [1, 2, 3]);
    });

    test('a file over the size cap is deleted', () async {
      final net = NetClient(
          isOffline: () => false,
          inner: MockClient.streaming((req, _) async => http.StreamedResponse(
              Stream.fromIterable([List.filled(60, 1), List.filled(60, 1)]),
              200)));
      final into = File('${tmp.path}/a.apk');
      await expectLater(net.download(apkUrl, into, maxBytes: 100),
          throwsA(isA<http.ClientException>()));
      expect(into.existsSync(), isFalse);
    });

    test('a download cut short is deleted', () async {
      final net = NetClient(
          isOffline: () => false,
          inner: MockClient.streaming((req, _) async => http.StreamedResponse(
              Stream.value(List.filled(10, 1)), 200,
              contentLength: 50)));
      final into = File('${tmp.path}/a.apk');
      await expectLater(
          net.download(apkUrl, into), throwsA(isA<http.ClientException>()));
      expect(into.existsSync(), isFalse);
    });

    test('refused on mobile data unless everything may use it', () async {
      final net = NetClient(
          isOffline: () => false,
          mayUseConnection: (p) => p == NetPurpose.lookup,
          inner: MockClient((_) async => fail('nothing may be sent')));
      await expectLater(net.download(apkUrl, File('${tmp.path}/a.apk')),
          throwsA(isA<NotOnWifiException>()));
    });
  });

  group('L3: genres from backups and the other phone are cleaned', () {
    test('extra genres: text cleaned, short, no repeats, at most 6', () {
      final raw = jsonEncode([
        'Action\u0000‮',
        'Action',
        'x' * 500,
        kUncategorised,
        '',
        42,
        'A', 'B', 'C', 'D', 'E', 'F',
      ]);
      final out = decodeGenres(raw);
      expect(out.length, 6);
      expect(out.first, 'Action');
      expect(out[1].length, lessThanOrEqualTo(kMaxGenreLength));
      expect(out, isNot(contains(kUncategorised)));
      expect(decodeGenres('not json'), isEmpty);
      expect(decodeGenres('{"a":1}'), isEmpty);
    });

    test('a restored item gets a cleaned main genre and extras', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final id = await db.addItem(
          category: MediaCategory.movie,
          status: ListStatus.todo,
          title: 'Made Up Film');
      final json = (await db.itemById(id))!.toJson()
        ..['genre'] = 'Drama‮${'y' * 300}'
        ..['extraGenres'] = jsonEncode(['Comedy\u0007', 'Comedy']);
      final clean = cleanSnapshotItem(json)!;
      expect(clean.genre.length, lessThanOrEqualTo(kMaxGenreLength));
      expect(clean.genre, isNot(contains('‮')));
      expect(decodeGenres(clean.extraGenres), ['Comedy']);

      final blank = cleanSnapshotItem(
          (await db.itemById(id))!.toJson()..['genre'] = '   ')!;
      expect(blank.genre, kUncategorised);
    });
  });

  test('L4: "Match uncategorised titles" leaves hand-filled titles alone',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    Future<int> add(String t, MatchState s, String? genre) => db.addItem(
        category: MediaCategory.movie,
        status: ListStatus.todo,
        title: t,
        genre: genre,
        matchState: s);
    final skipped = await add('Skipped One', MatchState.unmatched, null);
    final typedNoGenre = await add('Typed No Genre', MatchState.manual, null);
    final handFilled = await add('Hand Filled', MatchState.manual, 'Horror');
    final matched = await add('Matched', MatchState.matched, 'Drama');
    final ids = {for (final i in await db.itemsToMatch()) i.id};
    expect(ids, containsAll([skipped, typedNoGenre]));
    expect(ids, isNot(contains(handFilled)));
    expect(ids, isNot(contains(matched)));
  });

  test('N1: Title Case never throws on unusual letters', () {
    for (final t in ['İstanbul ekspresi', 'ǅungla', 'straße der helden']) {
      expect(() => tidyTitleCase(t), returnsNormally);
      expect(tidyTitleCase(t), isNotEmpty);
    }
    expect(tidyTitleCase('a bronx tale'), 'A Bronx Tale');
  });
}
