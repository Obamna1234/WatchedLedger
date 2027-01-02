import 'dart:async';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../build_info.dart';
import '../net/net_client.dart';
import '../settings.dart';

/// The newest normal (not beta) release on GitHub.
class ReleaseInfo {
  const ReleaseInfo({
    required this.version,
    required this.apkUrl,
    required this.apkName,
    required this.apkSize,
    required this.sumsUrl,
    required this.pageUrl,
  });

  final String version;
  final Uri apkUrl;
  final String apkName;

  /// The size GitHub lists for the .apk: the download must be exactly this.
  final int apkSize;
  final Uri sumsUrl;
  final Uri pageUrl;
}

enum UpdateStep { idle, checking, downloading, checkingFile, installing, failed }

/// In-app updates (owner's choice, 2026-12-03): about once a day, on Wi-Fi
/// and never in Offline mode, asks GitHub for the newest release of this
/// app. "Update" downloads the APK inside the app, checks it against the
/// release's SHA256SUMS.txt and that it is signed with the same key as the
/// installed app, then hands it to Android's own installer, which asks you.
///
/// Only the request itself leaves the phone (GitHub sees the phone's IP
/// address, as any website would). Nothing about your library is sent.
class AppUpdater extends ChangeNotifier {
  AppUpdater({
    required this.net,
    required this.settings,
    this.current = kAppVersion,
    Future<Directory> Function()? downloadsDir,
    MethodChannel? channel,
    bool? isAndroid,
  })  : _downloadsDir = downloadsDir,
        _channel = channel ?? const MethodChannel('watchedledger/update'),
        _isAndroid = isAndroid ?? (!kIsWeb && Platform.isAndroid);

  static const String repo = 'Obamna1234/WatchedLedger';

  /// The certificate every WatchedLedger release is signed with
  /// (PROGRESS.md, 2026-11-11).
  static const String releaseCertSha256 =
      '897b414075fe242f4a9d4b716229533a2e86625fc09473540714550fea2dbc7f';

  static const Duration checkEvery = Duration(hours: 20);

  final NetClient net;
  final SettingsController settings;
  final String current;
  final Future<Directory> Function()? _downloadsDir;
  final MethodChannel _channel;
  final bool _isAndroid;

  ReleaseInfo? _available;
  UpdateStep _step = UpdateStep.idle;
  double? _progress;
  String? _problem;
  bool _cancel = false;

  /// A newer release, if one was found.
  ReleaseInfo? get available => _available;
  UpdateStep get step => _step;

  /// Download progress from 0 to 1, when known.
  double? get progress => _progress;

  /// What went wrong, in plain words.
  String? get problem => _problem;

  /// Android can install the update itself; on iPhone it goes through
  /// AltStore / SideStore or the release page.
  bool get canInstallInApp => _isAndroid;

  void _set(UpdateStep step, {String? problem, double? progress}) {
    _step = step;
    _problem = problem;
    _progress = progress;
    notifyListeners();
  }

  /// "1.10.0" is newer than "1.9.2". A local "dev" build never is older.
  static bool isNewer(String latest, String current) {
    List<int>? parts(String v) {
      final m = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)$').firstMatch(v.trim());
      return m == null ? null : [for (var i = 1; i <= 3; i++) int.parse(m[i]!)];
    }

    final a = parts(latest), b = parts(current);
    if (a == null || b == null) return false;
    for (var i = 0; i < 3; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return false;
  }

  /// Reads GitHub's "latest release" answer. Anything unexpected (a beta,
  /// a draft, files that aren't exactly ours, links elsewhere) gives null.
  static ReleaseInfo? parseRelease(Object? json) {
    if (json is! Map) return null;
    if (json['prerelease'] == true || json['draft'] == true) return null;
    final tag = json['tag_name'];
    if (tag is! String) return null;
    final m = RegExp(r'^v(\d+\.\d+\.\d+)$').firstMatch(tag);
    if (m == null) return null;
    final version = m[1]!;
    final apkName = 'WatchedLedger-$version.apk';
    Uri? apk, sums;
    int? apkSize;
    final assets = json['assets'];
    if (assets is! List) return null;
    for (final a in assets) {
      if (a is! Map) continue;
      final name = a['name'];
      final link = a['browser_download_url'];
      if (name is! String || link is! String) continue;
      final uri = Uri.tryParse(link);
      if (uri == null || !_isOurDownload(uri, tag, name)) continue;
      if (name == apkName) {
        final size = a['size'];
        if (size is! int || size <= 0 || size > maxApkBytes) continue;
        apk = uri;
        apkSize = size;
      }
      if (name == 'SHA256SUMS.txt') sums = uri;
    }
    if (apk == null || sums == null || apkSize == null) return null;
    return ReleaseInfo(
      version: version,
      apkUrl: apk,
      apkName: apkName,
      apkSize: apkSize,
      sumsUrl: sums,
      pageUrl: Uri.https('github.com', '/$repo/releases/tag/$tag'),
    );
  }

  /// No app update is ever bigger than this.
  static const int maxApkBytes = 200 * 1024 * 1024;

  /// True if [head] starts like an Android package (a ZIP file).
  static bool looksLikeApk(List<int> head) =>
      head.length >= 4 &&
      head[0] == 0x50 &&
      head[1] == 0x4B &&
      head[2] == 0x03 &&
      head[3] == 0x04;

  static bool _isOurDownload(Uri uri, String tag, String name) =>
      uri.scheme == 'https' &&
      uri.host == 'github.com' &&
      !uri.hasPort &&
      uri.path == '/$repo/releases/download/$tag/$name';

  /// True while checking, downloading, checking the file or handing it to
  /// the installer. Nothing else starts meanwhile, so the checked file is
  /// the one installed.
  bool get busy =>
      _step == UpdateStep.checking ||
      _step == UpdateStep.downloading ||
      _step == UpdateStep.checkingFile ||
      _step == UpdateStep.installing;

  /// Asks GitHub for the newest release. Without [force], only if update
  /// checks are on, at most about once a day, and only on Wi-Fi (or on
  /// mobile data when everything may use it).
  Future<ReleaseInfo?> check({bool force = false, DateTime? now}) async {
    final at = now ?? DateTime.now();
    if (settings.offlineMode) {
      if (force) _set(UpdateStep.failed, problem: 'Offline mode is on.');
      return null;
    }
    if (!force) {
      final last = settings.lastUpdateCheck;
      if (!settings.updateChecks ||
          (last != null && at.difference(last) < checkEvery) ||
          !net.mayUse(NetPurpose.update)) {
        return _available;
      }
    }
    if (busy) return _available;
    _set(UpdateStep.checking);
    try {
      final json = await net.getJson(
          Uri.https('api.github.com', '/repos/$repo/releases/latest'),
          purpose: NetPurpose.update);
      await settings.setLastUpdateCheck(at);
      final release = parseRelease(json);
      _available =
          release != null && isNewer(release.version, current) ? release : null;
      _set(UpdateStep.idle);
    } on NotOnWifiException {
      _set(force ? UpdateStep.failed : UpdateStep.idle,
          problem: force
              ? "You're on mobile data. Connect to Wi-Fi to check."
              : null);
    } catch (_) {
      _set(force ? UpdateStep.failed : UpdateStep.idle,
          problem: force ? "Couldn't reach GitHub. Try again later." : null);
    }
    return _available;
  }

  void cancel() => _cancel = true;

  /// Removes a downloaded update left over from an earlier run (after it
  /// was installed, or abandoned). Called once when the app starts.
  Future<void> cleanUp() async {
    final dirFn = _downloadsDir;
    if (dirFn == null || busy) return;
    try {
      final dir = Directory('${(await dirFn()).path}/updates');
      if (busy) return; // an update started meanwhile
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {
      // Only a leftover file in the app's own cache; harmless.
    }
  }

  /// Downloads, checks and installs [available]. Android only.
  Future<void> downloadAndInstall() async {
    final release = _available;
    final dirFn = _downloadsDir;
    if (release == null || !_isAndroid || dirFn == null) return;
    if (busy) return;
    _cancel = false;
    _set(UpdateStep.downloading, progress: 0);
    final dir = Directory('${(await dirFn()).path}/updates');
    try {
      // Only ever our own download folder; older downloads are removed.
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      dir.createSync(recursive: true);

      final sumsBytes = await net.getBytes(release.sumsUrl,
          maxBytes: 64 * 1024,
          accept: 'text/plain',
          purpose: NetPurpose.update);
      final expected = expectedSha256(
          String.fromCharCodes(sumsBytes), release.apkName);
      if (expected == null) {
        throw const _UpdateProblem(
            "The release's checksum list doesn't include the app.");
      }

      final apk = File('${dir.path}/${release.apkName}');
      await net.download(
        release.apkUrl,
        apk,
        maxBytes: maxApkBytes,
        expectedBytes: release.apkSize,
        // Stops if Offline mode is switched on part way through.
        cancelled: () => _cancel || settings.offlineMode,
        onProgress: (got, total) {
          if (total != null && total > 0) {
            _progress = got / total;
            notifyListeners();
          }
        },
      );

      _set(UpdateStep.checkingFile);
      final head = await apk.openRead(0, 16).fold<List<int>>(
          <int>[], (all, chunk) => all..addAll(chunk));
      if (!looksLikeApk(head)) {
        apk.deleteSync();
        throw const _UpdateProblem(
            "The download isn't an Android app, so it was thrown away.");
      }
      final sink = Sha256().newHashSink();
      await for (final chunk in apk.openRead()) {
        sink.add(chunk);
      }
      sink.close();
      final actual = _hex((await sink.hash()).bytes);
      if (actual != expected) {
        apk.deleteSync();
        throw const _UpdateProblem(
            "The download doesn't match the release's checksum, so it was "
            'thrown away. Try again.');
      }

      final signed = await _channel.invokeMethod<String>(
          'checkSignature', {'path': apk.path, 'cert': releaseCertSha256});
      if (signed != 'ok') {
        apk.deleteSync();
        throw _UpdateProblem(signed == 'unreadable'
            ? "Couldn't read the download's signature, so it wasn't installed."
            : "The download isn't signed with the WatchedLedger key, so it "
                "wasn't installed.");
      }

      _set(UpdateStep.installing);
      final started =
          await _channel.invokeMethod<String>('install', {'path': apk.path});
      if (started == 'needsPermission') {
        _set(UpdateStep.failed,
            problem: 'Allow WatchedLedger to install apps (the switch Android '
                'just opened), then come back and tap Update again.');
        return;
      }
      _set(UpdateStep.idle);
    } on DownloadCancelled {
      _set(UpdateStep.idle);
    } on _UpdateProblem catch (p) {
      _set(UpdateStep.failed, problem: p.message);
    } on NotOnWifiException {
      _set(UpdateStep.failed,
          problem: "You're on mobile data. Connect to Wi-Fi, or allow "
              'everything on mobile data in More, to download the update.');
    } on OfflineException {
      _set(UpdateStep.failed, problem: 'Offline mode is on.');
    } catch (_) {
      _set(UpdateStep.failed,
          problem: "The download didn't finish. Check your connection and "
              'try again.');
    }
  }

  /// The SHA-256 listed for [fileName] in a `sha256sum` file, or null.
  static String? expectedSha256(String sums, String fileName) {
    for (final line in sums.split('\n')) {
      final m = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(\S+)\s*$').firstMatch(line);
      if (m != null && m[2] == fileName) return m[1]!.toLowerCase();
    }
    return null;
  }

  static String _hex(List<int> bytes) =>
      [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();
}

class _UpdateProblem implements Exception {
  const _UpdateProblem(this.message);
  final String message;
}
