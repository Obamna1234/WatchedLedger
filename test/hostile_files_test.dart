// Permanent download-safety tests: every fixture here is harmless and made
// up locally (no real network). If a future change loosens any of these
// rules, the build fails.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watchedledger/core/net/net_client.dart';
import 'package:watchedledger/core/net/safe_connect.dart';
import 'package:watchedledger/core/settings.dart';
import 'package:watchedledger/core/update/app_updater.dart';
import 'package:watchedledger/data/covers/cover_cache.dart';
import 'package:watchedledger/data/db/database.dart';
import 'package:watchedledger/data/transfer/samsung_notes.dart';
import 'package:watchedledger/data/transfer/zip_reader.dart';

const _repo = AppUpdater.repo;

/// A Windows program's first bytes, whatever the file is called.
final Uint8List _exe =
    Uint8List.fromList([0x4D, 0x5A, 0x90, 0x00, ...List.filled(60, 0)]);

/// A tiny JPEG-looking file.
final Uint8List _jpeg = Uint8List.fromList(
    [0xFF, 0xD8, 0xFF, 0xE0, 0, 16, 0x4A, 0x46, 0x49, 0x46, 0, 1, 1, 0]);

/// A body that never ends; records whether the reader gave up on it.
class _Endless {
  bool cancelled = false;
  int sent = 0;
  Stream<List<int>> get stream {
    late StreamController<List<int>> c;
    Timer? t;
    c = StreamController<List<int>>(
      onListen: () {
        t = Timer.periodic(Duration.zero, (_) {
          if (c.isPaused) return;
          c.add(Uint8List(64 * 1024));
          sent += 64 * 1024;
        });
      },
      onCancel: () {
        cancelled = true;
        t?.cancel();
      },
    );
    return c.stream;
  }
}

NetClient _net(MockClient inner) =>
    NetClient(isOffline: () => false, inner: inner);

/// A stored (uncompressed) ZIP with the given entries.
Uint8List _zip(Map<String, List<int>> files) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  void u16(BytesBuilder b, int v) => b.add([v & 0xff, (v >> 8) & 0xff]);
  void u32(BytesBuilder b, int v) =>
      b.add([v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]);
  for (final MapEntry(key: name, value: data) in files.entries) {
    final offset = out.length;
    final n = latin1.encode(name);
    u32(out, 0x04034b50);
    u16(out, 20);
    u16(out, 0);
    u16(out, 0); // stored
    u32(out, 0);
    u32(out, 0); // crc (not checked for stored data)
    u32(out, data.length);
    u32(out, data.length);
    u16(out, n.length);
    u16(out, 0);
    out.add(n);
    out.add(data);
    u32(central, 0x02014b50);
    u16(central, 20);
    u16(central, 20);
    u16(central, 0);
    u16(central, 0);
    u32(central, 0);
    u32(central, 0);
    u32(central, data.length);
    u32(central, data.length);
    u16(central, n.length);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0);
    u32(central, 0);
    u32(central, offset);
    central.add(n);
  }
  final cdOffset = out.length;
  final cd = central.takeBytes();
  out.add(cd);
  u32(out, 0x06054b50);
  u16(out, 0);
  u16(out, 0);
  u16(out, files.length);
  u16(out, files.length);
  u32(out, cd.length);
  u32(out, cdOffset);
  u16(out, 0);
  return out.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Only public internet addresses', () {
    InternetAddress a(String s) => InternetAddress(s);

    test('the phone, the home network and special ranges are refused', () {
      for (final s in [
        '127.0.0.1', '127.8.9.10', '0.0.0.0', '10.0.0.1', '172.16.0.1',
        '172.31.255.255', '192.168.1.1', '169.254.169.254', '100.64.0.1',
        '192.0.2.1', '198.51.100.7', '203.0.113.9', '198.18.0.1',
        '224.0.0.1', '255.255.255.255', '240.0.0.1',
        '::', '::1', 'fe80::1', 'fc00::1', 'fd12:3456::1', 'ff02::1',
        '2001:db8::1', '::ffff:127.0.0.1', '::ffff:10.0.0.1',
        '::ffff:169.254.169.254', '64:ff9b::7f00:1', '64:ff9b::a9fe:a9fe',
      ]) {
        expect(isPublicAddress(a(s)), isFalse, reason: s);
      }
    });

    test('ordinary internet addresses are allowed', () {
      for (final s in [
        '8.8.8.8', '1.1.1.1', '151.101.1.69', '172.32.0.1', '100.128.0.1',
        '2606:4700::1111', '2a00:1450:4009::200e', '::ffff:8.8.8.8',
        '64:ff9b::808:808', // an IPv6-only mobile network reaching 8.8.8.8
      ]) {
        expect(isPublicAddress(a(s)), isTrue, reason: s);
      }
    });

    test('an allowed name that resolves to the phone or LAN is refused',
        () async {
      for (final bad in ['127.0.0.1', '192.168.0.10', '169.254.169.254',
          '::1', '::ffff:10.1.2.3']) {
        await expectLater(
            publicOnlyConnect(Uri.parse('https://en.wikipedia.org/x'), null,
                null, lookup: (_) async => [InternetAddress(bad)]),
            throwsA(isA<BlockedRequestException>()),
            reason: bad);
      }
    });

    test('never through a proxy, and never plain http', () async {
      await expectLater(
          publicOnlyConnect(Uri.parse('https://en.wikipedia.org/x'),
              'proxy.example', 8080,
              lookup: (_) async => [InternetAddress('8.8.8.8')]),
          throwsA(isA<BlockedRequestException>()));
      await expectLater(
          publicOnlyConnect(Uri.parse('http://en.wikipedia.org/x'), null, null,
              lookup: (_) async => [InternetAddress('8.8.8.8')]),
          throwsA(isA<BlockedRequestException>()));
    });

    test('the real client refuses a name resolving to the phone', () async {
      final client = publicOnlyClient(
          lookup: (_) async => [InternetAddress.loopbackIPv4]);
      final net = NetClient(isOffline: () => false, inner: client);
      await expectLater(
          net.getBytes(Uri.parse('https://en.wikipedia.org/w/x')),
          throwsA(isA<BlockedRequestException>()));
      net.close();
    });
  });

  group('Redirects and addresses', () {
    test('a redirect to the phone, the LAN or another scheme is refused',
        () async {
      for (final target in [
        'https://127.0.0.1/', 'https://localhost/', 'https://192.168.1.1/x',
        'https://169.254.169.254/latest', 'http://en.wikipedia.org/x',
        'file:///etc/passwd', 'ftp://en.wikipedia.org/x',
        'https://en.wikipedia.org:8443/x', 'https://u:p@en.wikipedia.org/x',
      ]) {
        final net = _net(MockClient((r) async => r.url.path == '/start'
            ? http.Response('', 302, headers: {'location': target})
            : fail('followed a redirect to $target')));
        await expectLater(
            net.getBytes(Uri.parse('https://en.wikipedia.org/start')),
            throwsA(isA<BlockedRequestException>()),
            reason: target);
      }
    });
  });

  group('Size limits while streaming', () {
    test('an endless body stops at the limit', () async {
      final endless = _Endless();
      final net = _net(MockClient.streaming(
          (_, _) async => http.StreamedResponse(endless.stream, 200)));
      await expectLater(
          net.getBytes(Uri.parse('https://en.wikipedia.org/x')),
          throwsA(isA<http.ClientException>()));
      expect(endless.cancelled, isTrue);
      expect(endless.sent, lessThan(NetClient.maxJsonBytes + 512 * 1024));
    });

    test('a huge Content-Length is refused without reading the body',
        () async {
      final endless = _Endless();
      final net = _net(MockClient.streaming((_, _) async =>
          http.StreamedResponse(endless.stream, 200,
              contentLength: 50 * 1024 * 1024 * 1024)));
      await expectLater(
          net.getBytes(Uri.parse('https://en.wikipedia.org/x')),
          throwsA(isA<http.ClientException>()));
      expect(endless.sent, 0);
    });

    test('an endless body on a redirect or error is not read', () async {
      for (final status in [302, 404, 500]) {
        final endless = _Endless();
        final net = _net(MockClient.streaming((_, _) async =>
            http.StreamedResponse(endless.stream, status,
                headers: {'location': 'https://evil.example/'})));
        await expectLater(
            net.getBytes(Uri.parse('https://en.wikipedia.org/x')),
            throwsA(anything));
        expect(endless.sent, 0, reason: 'HTTP $status');
      }
    });
  });

  group('Covers are checked by content', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('wl_covers'));
    tearDown(() => dir.deleteSync(recursive: true));

    CoverCache covers(Uint8List body, {int? length}) => CoverCache(
        _net(MockClient.streaming((_, _) async => http.StreamedResponse(
            Stream.value(body), 200,
            contentLength: length ?? body.length))),
        dir);

    test('a program named like a picture is refused and not kept', () async {
      expect(
          await covers(_exe)
              .ensure('https://upload.wikimedia.org/poster.jpg'),
          isNull);
      expect(dir.listSync(), isEmpty, reason: 'no file, no .part');
    });

    test('an oversized picture is refused and not kept', () async {
      final big = Uint8List(NetClient.maxImageBytes + 1)
        ..setRange(0, _jpeg.length, _jpeg);
      expect(
          await covers(big).ensure('https://upload.wikimedia.org/big.jpg'),
          isNull);
      expect(await covers(big, length: 0)
              .ensure('https://upload.wikimedia.org/big2.jpg'),
          isNull);
      expect(dir.listSync(), isEmpty);
    });

    test('the server never picks the name or the extension', () async {
      final name = await covers(_jpeg)
          .ensure('https://upload.wikimedia.org/a/../../evil.exe');
      expect(name, isNotNull);
      expect(name, matches(RegExp(r'^[0-9a-f]{16}\.img$')));
      final files = dir.listSync();
      expect(files, hasLength(1));
      expect(files.single.parent.path, dir.path);
    });
  });

  group('Imported ZIP files are only read, never unpacked to disk', () {
    test('entries with ../ or absolute paths are never treated as the note',
        () {
      final zip = _zip({
        '../note.note': utf8.encode('x'),
        '/tmp/note.note': utf8.encode('x'),
        'a/../../note.note': utf8.encode('x'),
        r'..\note.note': utf8.encode('x'),
      });
      expect(readZipEntry(zip, 'note.note'), isNull);
      expect(() => readSamsungNote(zip),
          throwsA(isA<SamsungNotesException>()));
    });

    test('a huge declared size is refused before unpacking', () {
      final zip = _zip({'note.note': Uint8List(64)});
      // Rewrite the central directory's size field to 4 GB - 1.
      final d = ByteData.sublistView(zip);
      for (var i = zip.length - 22; i >= 0; i--) {
        if (d.getUint32(i, Endian.little) == 0x02014b50) {
          d.setUint32(i + 24, 0xFFFFFFFF, Endian.little);
          break;
        }
      }
      expect(() => readZipEntry(zip, 'note.note'),
          throwsA(isA<ZipException>()));
    });
  });

  group('App updates', () {
    late Directory tmp;
    late AppDatabase db;
    late SettingsController settings;
    final calls = <MethodCall>[];
    const channel = MethodChannel('watchedledger/update');

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('wl_upd');
      db = AppDatabase(NativeDatabase.memory());
      settings = SettingsController(db);
      await settings.load();
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'checkSignature' ? 'ok' : 'started';
      });
    });
    tearDown(() async {
      await db.close();
      tmp.deleteSync(recursive: true);
    });

    Map<String, Object?> release(String version, int size) => {
          'tag_name': 'v$version',
          'prerelease': false,
          'draft': false,
          'assets': [
            {
              'name': 'WatchedLedger-$version.apk',
              'size': size,
              'browser_download_url':
                  'https://github.com/$_repo/releases/download/v$version/'
                      'WatchedLedger-$version.apk',
            },
            {
              'name': 'SHA256SUMS.txt',
              'browser_download_url': 'https://github.com/$_repo/releases/'
                  'download/v$version/SHA256SUMS.txt',
            },
          ],
        };

    Future<String> sha(List<int> b) async => (await Sha256().hash(b))
        .bytes
        .map((x) => x.toRadixString(16).padLeft(2, '0'))
        .join();

    AppUpdater updater(List<int> file,
        {required int listed, int? length, String? sum}) {
      final net = NetClient(
        isOffline: () => settings.offlineMode,
        inner: MockClient.streaming((req, _) async {
          if (req.url.host == 'api.github.com') {
            return http.StreamedResponse(
                Stream.value(utf8.encode(jsonEncode(release('9.9.9', listed)))),
                200);
          }
          if (req.url.path.endsWith('SHA256SUMS.txt')) {
            return http.StreamedResponse(
                Stream.value(utf8.encode(
                    '${sum ?? await sha(file)}  WatchedLedger-9.9.9.apk\n')),
                200);
          }
          return http.StreamedResponse(Stream.value(file), 200,
              contentLength: length ?? file.length);
        }),
      );
      return AppUpdater(
        net: net,
        settings: settings,
        current: '1.0.0',
        isAndroid: true,
        downloadsDir: () async => tmp,
        channel: channel,
      );
    }

    File apkFile() => File('${tmp.path}/updates/WatchedLedger-9.9.9.apk');
    bool leftovers() =>
        Directory('${tmp.path}/updates').existsSync() &&
        Directory('${tmp.path}/updates').listSync().isNotEmpty;

    test('a program posing as the update is never installed', () async {
      final u = updater(_exe, listed: _exe.length);
      await u.check(force: true);
      await u.downloadAndInstall();
      expect(calls, isEmpty);
      expect(u.step, UpdateStep.failed);
      expect(leftovers(), isFalse);
    });

    test('a file bigger or smaller than the listed size is refused',
        () async {
      final apk = [0x50, 0x4B, 0x03, 0x04, ...List.filled(100, 7)];
      for (final listed in [apk.length - 1, apk.length + 1]) {
        final u = updater(apk, listed: listed, length: 0);
        await u.check(force: true);
        await u.downloadAndInstall();
        expect(calls, isEmpty, reason: 'listed $listed');
        expect(leftovers(), isFalse);
      }
    });

    test('a huge Content-Length is refused straight away', () async {
      final apk = [0x50, 0x4B, 0x03, 0x04, 1, 2, 3];
      final u = updater(apk, listed: apk.length, length: 1 << 40);
      await u.check(force: true);
      await u.downloadAndInstall();
      expect(calls, isEmpty);
      expect(apkFile().existsSync(), isFalse);
    });

    test('a release listing an absurd size is ignored', () {
      expect(
          AppUpdater.parseRelease(
              release('9.9.9', AppUpdater.maxApkBytes + 1)),
          isNull);
      expect(AppUpdater.parseRelease(release('9.9.9', 0)), isNull);
      expect(
          AppUpdater.parseRelease({
            ...release('9.9.9', 10),
            'assets': [
              {
                'name': 'WatchedLedger-9.9.9.apk',
                'size': '10',
                'browser_download_url': 'https://github.com/$_repo/releases/'
                    'download/v9.9.9/WatchedLedger-9.9.9.apk',
              },
            ],
          }),
          isNull);
    });

    test('an older or equal version is never offered', () {
      expect(AppUpdater.isNewer('1.0.0', '1.0.0'), isFalse);
      expect(AppUpdater.isNewer('0.9.9', '1.0.0'), isFalse);
      expect(AppUpdater.isNewer('1.0.1', '1.0.0'), isTrue);
    });

    test('a genuine-looking file still needs the checksum and the key',
        () async {
      final apk = [0x50, 0x4B, 0x03, 0x04, ...utf8.encode('fine')];
      final u = updater(apk, listed: apk.length);
      await u.check(force: true);
      await u.downloadAndInstall();
      expect([for (final c in calls) c.method], ['checkSignature', 'install']);
      expect(apkFile().existsSync(), isTrue);
      expect(File('${apkFile().path}.part').existsSync(), isFalse);
    });
  });

  group('Big downloads use a .part file', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('wl_part'));
    tearDown(() => tmp.deleteSync(recursive: true));
    final url = Uri.parse(
        'https://github.com/$_repo/releases/download/v1/WatchedLedger-1.apk');

    test('an endless download stops and leaves nothing behind', () async {
      final endless = _Endless();
      final net = _net(MockClient.streaming(
          (_, _) async => http.StreamedResponse(endless.stream, 200)));
      final into = File('${tmp.path}/a.apk');
      await expectLater(net.download(url, into, expectedBytes: 1024 * 1024),
          throwsA(isA<http.ClientException>()));
      expect(endless.cancelled, isTrue);
      expect(tmp.listSync(), isEmpty);
    });

    test('only a complete file gets its real name', () async {
      final net = _net(MockClient.streaming((_, _) async =>
          http.StreamedResponse(Stream.value([1, 2, 3]), 200)));
      final into = File('${tmp.path}/a.apk');
      await net.download(url, into, expectedBytes: 3);
      expect(into.readAsBytesSync(), [1, 2, 3]);
      expect(File('${into.path}.part').existsSync(), isFalse);
    });
  });
}
