// In-app updates (owner's choice, 2026-12-03): what is accepted from
// GitHub, when it asks, and that a download is checked before installing.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watchedledger/core/net/net_client.dart';
import 'package:watchedledger/core/settings.dart';
import 'package:watchedledger/core/update/app_updater.dart';
import 'package:watchedledger/data/db/database.dart';

const _repo = AppUpdater.repo;

Map<String, Object?> _release(String version,
        {bool prerelease = false, String? apkLink, int size = 3}) =>
    {
      'tag_name': 'v$version',
      'prerelease': prerelease,
      'draft': false,
      'assets': [
        {
          'name': 'WatchedLedger-$version.apk',
          'size': size,
          'browser_download_url': apkLink ??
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

  group('which releases are accepted', () {
    test('versions compare as numbers; a dev build never nags', () {
      expect(AppUpdater.isNewer('1.10.0', '1.9.2'), isTrue);
      expect(AppUpdater.isNewer('1.3.0', '1.3.0'), isFalse);
      expect(AppUpdater.isNewer('1.2.9', '1.3.0'), isFalse);
      expect(AppUpdater.isNewer('v2.0.0', '1.3.0'), isTrue);
      expect(AppUpdater.isNewer('1.4.0', 'dev'), isFalse);
    });

    test('a normal release with our APK and checksums', () {
      final r = AppUpdater.parseRelease(_release('1.4.0'))!;
      expect(r.version, '1.4.0');
      expect(r.apkName, 'WatchedLedger-1.4.0.apk');
      expect(r.pageUrl.toString(),
          'https://github.com/$_repo/releases/tag/v1.4.0');
    });

    test('betas, odd tags and links to anywhere else are ignored', () {
      expect(AppUpdater.parseRelease(_release('1.4.0', prerelease: true)),
          isNull);
      expect(AppUpdater.parseRelease({..._release('1.4.0'), 'tag_name': 'x'}),
          isNull);
      expect(
          AppUpdater.parseRelease(_release('1.4.0',
              apkLink: 'https://evil.example.com/WatchedLedger-1.4.0.apk')),
          isNull);
      expect(
          AppUpdater.parseRelease(_release('1.4.0',
              apkLink: 'https://github.com/someone/else/releases/download/'
                  'v1.4.0/WatchedLedger-1.4.0.apk')),
          isNull);
      expect(AppUpdater.parseRelease('nonsense'), isNull);
    });

    test('reads the checksum list the release workflow writes', () {
      final sums = '${'a' * 64}  WatchedLedger-1.4.0.apk\n'
          '${'b' * 64}  WatchedLedger-1.4.0.ipa\n';
      expect(AppUpdater.expectedSha256(sums, 'WatchedLedger-1.4.0.apk'),
          'a' * 64);
      expect(AppUpdater.expectedSha256(sums, 'other.apk'), isNull);
    });
  });

  group('checking and installing', () {
    late AppDatabase db;
    late SettingsController settings;
    late Directory tmp;
    final calls = <MethodCall>[];
    const channel = MethodChannel('test/update');

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      settings = SettingsController(db);
      await settings.load();
      tmp = Directory.systemTemp.createTempSync('wl_update');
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

    AppUpdater updater(Future<http.Response> Function(http.Request) handler,
        {bool offline = false}) {
      final net = NetClient(
          isOffline: () => offline, inner: MockClient(handler));
      return AppUpdater(
        net: net,
        settings: settings,
        current: '1.3.0',
        downloadsDir: () async => tmp,
        channel: channel,
        isAndroid: true,
      );
    }

    test('asks GitHub at most about once a day, and never offline', () async {
      var asked = 0;
      final u = updater((req) async {
        asked++;
        expect(req.url.toString(),
            'https://api.github.com/repos/$_repo/releases/latest');
        return _json(_release('1.4.0'));
      });
      final t = DateTime(2026, 12, 3, 9);
      expect((await u.check(now: t))?.version, '1.4.0');
      await u.check(now: t.add(const Duration(hours: 2)));
      expect(asked, 1, reason: 'not again the same day');
      await u.check(now: t.add(const Duration(days: 1)));
      expect(asked, 2);

      final off = updater((_) async => fail('nothing may be sent'),
          offline: true);
      expect(await off.check(force: true), isNull);
    });

    test('automatic checks can be switched off', () async {
      await settings.setUpdateChecks(false);
      final u = updater((_) async => fail('nothing may be sent'));
      expect(await u.check(), isNull);
    });

    test('a download that matches the checksum is installed', () async {
      final apk = [0x50, 0x4B, 0x03, 0x04, ...utf8.encode('pretend apk bytes')];
      final sha = (await Sha256().hash(apk))
          .bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      final u = updater((req) async {
        if (req.url.host == 'api.github.com') {
          return _json(_release('1.4.0', size: apk.length));
        }
        if (req.url.path.endsWith('SHA256SUMS.txt')) {
          return http.Response('$sha  WatchedLedger-1.4.0.apk\n', 200);
        }
        return http.Response.bytes(apk, 200);
      });
      await u.check(force: true);
      await u.downloadAndInstall();
      expect(u.problem, isNull);
      expect([for (final c in calls) c.method], ['checkSignature', 'install']);
      expect((calls.first.arguments as Map)['cert'],
          AppUpdater.releaseCertSha256);
    });

    test('a download that does not match is thrown away, not installed',
        () async {
      final tampered = [0x50, 0x4B, 0x03, 0x04, ...utf8.encode('tampered')];
      final u = updater((req) async {
        if (req.url.host == 'api.github.com') {
          return _json(_release('1.4.0', size: tampered.length));
        }
        if (req.url.path.endsWith('SHA256SUMS.txt')) {
          return http.Response('${'0' * 64}  WatchedLedger-1.4.0.apk\n', 200);
        }
        return http.Response.bytes(tampered, 200);
      });
      await u.check(force: true);
      await u.downloadAndInstall();
      expect(u.step, UpdateStep.failed);
      expect(u.problem, contains("doesn't match"));
      expect(calls, isEmpty, reason: 'never handed to the installer');
      expect(File('${tmp.path}/updates/WatchedLedger-1.4.0.apk').existsSync(),
          isFalse);
    });

    test('a download signed with another key is not installed', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'checkSignature' ? 'mismatch' : 'started';
      });
      final apk = [0x50, 0x4B, 0x03, 0x04, ...utf8.encode('other key')];
      final sha = (await Sha256().hash(apk))
          .bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      final u = updater((req) async {
        if (req.url.host == 'api.github.com') {
          return _json(_release('1.4.0', size: apk.length));
        }
        if (req.url.path.endsWith('SHA256SUMS.txt')) {
          return http.Response('$sha  WatchedLedger-1.4.0.apk\n', 200);
        }
        return http.Response.bytes(apk, 200);
      });
      await u.check(force: true);
      await u.downloadAndInstall();
      expect(u.problem, contains('signed'));
      expect([for (final c in calls) c.method], ['checkSignature']);
    });
  });
}
