import 'dart:convert';
import 'dart:io' show File;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../build_info.dart';
import 'safe_connect.dart';

/// Thrown when Offline mode is on. Nothing was sent.
class OfflineException implements Exception {
  const OfflineException();
  @override
  String toString() => 'Offline mode is on';
}

/// Thrown when the phone is on mobile data and the "Use mobile data"
/// setting doesn't allow this kind of request. Nothing was sent.
class NotOnWifiException extends OfflineException {
  const NotOnWifiException();
  @override
  String toString() => 'Not on Wi-Fi';
}

/// What a request is for, so the mobile data setting can allow lookups
/// (tiny) while holding back cover images (bigger).
/// What a request is for, so the "Use mobile data" setting can decide.
/// [update] is downloading a new version of the app (tens of MB).
enum NetPurpose { lookup, image, update }

/// Thrown when a request is refused before sending (not HTTPS, or a host
/// that isn't on the allowlist).
class BlockedRequestException implements Exception {
  const BlockedRequestException(this.reason);
  final String reason;
  @override
  String toString() => 'Blocked request: $reason';
}

/// The ONLY way the app talks to the internet.
///
/// - Refuses everything while Offline mode is on.
/// - HTTPS only, to an allowlist of lookup/cover hosts (checked again on
///   every redirect).
/// - Sends just the app's name as User-Agent, no cookies. Wikipedia and
///   Wikidata also get the version and the app's GitHub page, because they
///   slow down apps that don't say who they are (see [userAgentFor]).
/// - Time-limited and size-capped so a bad server can't hang or flood us.
///
/// Every host here must also be listed on the in-app Privacy page and in
/// PRIVACY.md.
class NetClient {
  NetClient({
    required bool Function() isOffline,
    bool Function(NetPurpose purpose)? mayUseConnection,
    http.Client? inner,
    http.Client? local,
    Map<String, Duration> hostSpacing = const {},
    Future<void> Function(Duration wait)? sleep,
  })  : _isOffline = isOffline,
        _mayUseConnection = mayUseConnection ?? _always,
        // Internet requests only connect to public addresses; phone-to-phone
        // sync has its own client for the home network.
        _inner = inner ?? publicOnlyClient(),
        _local = local ?? inner ?? localNetworkClient(),
        _spacing = hostSpacing,
        _sleep = sleep ?? Future<void>.delayed;

  static bool _always(NetPurpose _) => true;

  final bool Function() _isOffline;
  final bool Function(NetPurpose purpose) _mayUseConnection;
  final http.Client _inner;
  final http.Client _local;
  final Map<String, Duration> _spacing;
  final Future<void> Function(Duration wait) _sleep;
  final Map<String, DateTime> _nextSlot = {};

  /// The gaps the app keeps between requests to the same free service, so
  /// looking up many titles at once never hammers it. TVmaze allows about
  /// 20 requests every 10 seconds.
  static const Map<String, Duration> politeSpacing = {
    'api.tvmaze.com': Duration(milliseconds: 550),
    'en.wikipedia.org': Duration(milliseconds: 100),
    'www.wikidata.org': Duration(milliseconds: 150),
    'itunes.apple.com': Duration(milliseconds: 300),
    'openlibrary.org': Duration(milliseconds: 250),
    'www.googleapis.com': Duration(milliseconds: 250),
  };

  /// How often a "too many requests" answer is retried, after a short wait.
  static const int _busyRetries = 2;

  static const Set<String> allowedHosts = {
    'itunes.apple.com',
    'api.tvmaze.com',
    'static.tvmaze.com',
    'openlibrary.org',
    'covers.openlibrary.org',
    'www.googleapis.com',
    'books.google.com',
    'books.googleusercontent.com',
    'en.wikipedia.org',
    'www.wikidata.org', // last-resort title search
    // Pasted links: title + thumbnail via each site's public oEmbed.
    'www.youtube.com',
    'vimeo.com',
    'www.tiktok.com',
    'www.dailymotion.com',
    'open.spotify.com',
    'soundcloud.com',
    'www.reddit.com',
    // X's oEmbed and the Facebook / Instagram / BitChute pages: [pageHosts].
  };

  /// Web pages read for a link's preview, and X's oEmbed. Never accepted
  /// as a picture address (see `safeImageUrl`).
  static const Set<String> pageHosts = {
    'publish.twitter.com',
    'facebook.com',
    'www.facebook.com',
    'm.facebook.com',
    'web.facebook.com',
    'fb.watch',
    'www.fb.watch',
    'instagram.com',
    'www.instagram.com',
    'bitchute.com',
    'www.bitchute.com',
    'old.bitchute.com',
  };

  /// App updates only: the newest release of this app on GitHub, and its
  /// files. Not allowed for lookups or covers, so a cover link can never
  /// point at GitHub.
  static const Set<String> updateHosts = {
    'api.github.com',
    'github.com',
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
  };

  /// Image CDNs that the services above redirect cover downloads to.
  static const List<String> allowedHostSuffixes = [
    '.mzstatic.com', // Apple artwork
    '.archive.org', // Open Library covers
    '.wikimedia.org', // Wikipedia images (upload.wikimedia.org)
    '.ytimg.com', // YouTube thumbnails
    '.vimeocdn.com', // Vimeo thumbnails
    '.tiktokcdn.com', // TikTok thumbnails
    '.tiktokcdn-us.com',
    '.dmcdn.net', // Dailymotion thumbnails
    '.scdn.co', // Spotify artwork
    '.spotifycdn.com',
    '.sndcdn.com', // SoundCloud artwork
    '.fbcdn.net', // Facebook pictures
    '.cdninstagram.com', // Instagram pictures
    '.bitchute.com', // BitChute thumbnails (static-3.bitchute.com)
  ];

  static const Duration timeout = Duration(seconds: 12);
  static const String userAgent = 'WatchedLedger';

  /// What Wikimedia's User-Agent policy asks for: name, version and where
  /// the app lives. Without it, lookups are limited to about 500 an hour.
  static const String wikimediaUserAgent =
      'WatchedLedger/$kAppVersion (https://github.com/Obamna1234/WatchedLedger)';

  /// The fuller name goes only to Wikipedia and Wikidata (owner's choice,
  /// 2026-12-04); every other service sees just "WatchedLedger".
  static String userAgentFor(String host) {
    final h = host.toLowerCase();
    return h == 'en.wikipedia.org' ||
            h == 'www.wikidata.org' ||
            h.endsWith('.wikimedia.org')
        ? wikimediaUserAgent
        : userAgent;
  }
  static const int maxJsonBytes = 2 * 1024 * 1024;
  static const int maxImageBytes = 4 * 1024 * 1024;
  static const int _maxRedirects = 3;

  bool get isOffline => _isOffline();

  /// True if a request for [purpose] would be allowed right now.
  bool mayUse(NetPurpose purpose) => !_isOffline() && _mayUseConnection(purpose);

  /// Whether [url] may be fetched for [purpose]. Update requests may only
  /// go to [updateHosts]; everything else only to the lookup and image hosts.
  static bool isAllowed(Uri url, {NetPurpose purpose = NetPurpose.lookup}) {
    if (url.scheme != 'https') return false;
    if (url.userInfo.isNotEmpty) return false;
    if (url.hasPort && url.port != 443) return false;
    final host = url.host.toLowerCase();
    if (purpose == NetPurpose.update) return updateHosts.contains(host);
    return allowedHosts.contains(host) ||
        pageHosts.contains(host) ||
        allowedHostSuffixes.any(host.endsWith);
  }

  /// Fetches [url] and returns the body, following up to 3 redirects.
  /// The whole fetch (redirects and body) must finish within [timeout].
  Future<Uint8List> getBytes(
    Uri url, {
    int maxBytes = maxJsonBytes,
    String accept = 'application/json',
    NetPurpose purpose = NetPurpose.lookup,
  }) async {
    for (var attempt = 0;; attempt++) {
      await _waitTurn(url.host.toLowerCase());
      try {
        return await _fetch(url, maxBytes, accept, purpose).timeout(timeout);
      } on _BusyException catch (busy) {
        // The service asked us to slow down: wait a little and try again.
        if (attempt >= _busyRetries) {
          throw http.ClientException('HTTP ${busy.status}', url);
        }
        // Everything waiting for this service waits too, not just this one.
        _holdHost(url.host.toLowerCase(), busy.retryAfter);
      }
    }
  }

  /// Keeps [politeSpacing] between requests to the same host, and honours
  /// a "slow down" from it ([_holdHost]).
  Future<void> _waitTurn(String host) async {
    final gap = _spacing[host] ?? Duration.zero;
    final now = DateTime.now();
    final next = _nextSlot[host];
    final at = next == null || next.isBefore(now) ? now : next;
    _nextSlot[host] = at.add(gap);
    final wait = at.difference(now);
    if (wait > Duration.zero) await _sleep(wait);
  }

  /// A host said it's busy: no request goes to it for [wait].
  void _holdHost(String host, Duration wait) {
    final until = DateTime.now().add(wait);
    final next = _nextSlot[host];
    if (next == null || next.isBefore(until)) _nextSlot[host] = until;
  }

  Future<Uint8List> _fetch(
      Uri url, int maxBytes, String accept, NetPurpose purpose) async {
    var current = url;
    for (var hop = 0; hop <= _maxRedirects; hop++) {
      if (_isOffline()) throw const OfflineException();
      if (!_mayUseConnection(purpose)) throw const NotOnWifiException();
      if (!isAllowed(current, purpose: purpose)) {
        throw BlockedRequestException('${current.scheme}://${current.host}');
      }
      final request = http.Request('GET', current)
        ..followRedirects = false
        ..headers['User-Agent'] = userAgentFor(current.host)
        ..headers['Accept'] = accept;
      final response = await _inner.send(request);
      final status = response.statusCode;

      if (status >= 300 && status < 400) {
        await _discard(response);
        final location = response.headers['location'];
        if (location == null) {
          throw http.ClientException('Redirect without a location', current);
        }
        current = current.resolve(location);
        continue;
      }
      if (status == 429 || status == 503) {
        await _discard(response);
        final seconds = int.tryParse(response.headers['retry-after'] ?? '');
        throw _BusyException(
            status,
            Duration(seconds: (seconds ?? 2).clamp(1, 10)));
      }
      if (status != 200) {
        await _discard(response);
        throw http.ClientException('HTTP $status', current);
      }
      final declared = response.contentLength;
      if (declared != null && declared > maxBytes) {
        await _discard(response);
        throw http.ClientException('Response too large', current);
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        builder.add(chunk);
        if (builder.length > maxBytes) {
          throw http.ClientException('Response too large', current);
        }
      }
      return builder.takeBytes();
    }
    throw http.ClientException('Too many redirects', url);
  }

  /// Phone-to-phone sync on the home network. Only plain addresses inside
  /// the private ranges (192.168.x.x, 10.x.x.x, 172.16-31.x.x) are allowed,
  /// and Offline mode blocks it like everything else. The body is already
  /// end-to-end encrypted by the caller.
  static bool isLocalSyncAddress(Uri url) {
    if (url.scheme != 'http' || url.path != '/sync') return false;
    if (url.hasQuery || url.hasFragment || url.userInfo.isNotEmpty) {
      return false;
    }
    final parts = url.host.split('.');
    if (parts.length != 4) return false;
    final n = [for (final p in parts) int.tryParse(p) ?? -1];
    if (n.any((x) => x < 0 || x > 255)) return false;
    return n[0] == 10 ||
        (n[0] == 192 && n[1] == 168) ||
        (n[0] == 172 && n[1] >= 16 && n[1] <= 31);
  }

  static const Duration localTimeout = Duration(seconds: 90);
  static const int maxLocalBytes = 64 * 1024 * 1024;

  Future<Uint8List> postLocal(Uri url, List<int> body) =>
      _postLocal(url, body).timeout(localTimeout);

  Future<Uint8List> _postLocal(Uri url, List<int> body) async {
    if (_isOffline()) throw const OfflineException();
    if (!isLocalSyncAddress(url)) {
      throw BlockedRequestException('${url.scheme}://${url.host}');
    }
    final request = http.Request('POST', url)
      ..followRedirects = false
      ..headers['User-Agent'] = userAgent
      ..headers['Content-Type'] = 'application/octet-stream'
      ..bodyBytes = body;
    final response = await _local.send(request);
    if (response.statusCode != 200) {
      await _discard(response);
      throw http.ClientException('HTTP ${response.statusCode}', url);
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      builder.add(chunk);
      if (builder.length > maxLocalBytes) {
        throw http.ClientException('Response too large', url);
      }
    }
    return builder.takeBytes();
  }

  /// Downloads a large file (a new version of the app) straight to [into],
  /// with the same rules as every other request: HTTPS only, allowed hosts
  /// only (re-checked on every redirect), Offline mode and the mobile data
  /// setting respected. Gives up if nothing arrives for 30 seconds or the
  /// file is bigger than [maxBytes]. With [expectedBytes], the file must be
  /// exactly that size. It is written to `<name>.part` and only renamed to
  /// [into] once complete; a partial file is deleted.
  Future<void> download(
    Uri url,
    File into, {
    int maxBytes = 200 * 1024 * 1024,
    int? expectedBytes,
    void Function(int received, int? total)? onProgress,
    bool Function()? cancelled,
  }) async {
    var current = url;
    for (var hop = 0; hop <= _maxRedirects; hop++) {
      if (_isOffline()) throw const OfflineException();
      if (!_mayUseConnection(NetPurpose.update)) {
        throw const NotOnWifiException();
      }
      if (!isAllowed(current, purpose: NetPurpose.update)) {
        throw BlockedRequestException('${current.scheme}://${current.host}');
      }
      await _waitTurn(current.host.toLowerCase());
      final request = http.Request('GET', current)
        ..followRedirects = false
        ..headers['User-Agent'] = userAgentFor(current.host)
        ..headers['Accept'] = 'application/octet-stream';
      final response = await _inner.send(request).timeout(timeout);
      final status = response.statusCode;
      if (status >= 300 && status < 400) {
        await _discard(response);
        final location = response.headers['location'];
        if (location == null) {
          throw http.ClientException('Redirect without a location', current);
        }
        current = current.resolve(location);
        continue;
      }
      if (status != 200) {
        await _discard(response);
        throw http.ClientException('HTTP $status', current);
      }
      final total = response.contentLength;
      final limit = expectedBytes ?? maxBytes;
      if (total != null &&
          (total > limit || (expectedBytes != null && total != expectedBytes))) {
        // Not read at all: the connection is simply dropped.
        throw http.ClientException('Unexpected file size', current);
      }
      final part = File('${into.path}.part');
      if (into.existsSync()) into.deleteSync();
      final sink = part.openWrite();
      var received = 0;
      try {
        await for (final chunk in response.stream
            .timeout(const Duration(seconds: 30))) {
          if (cancelled?.call() ?? false) {
            throw const DownloadCancelled();
          }
          received += chunk.length;
          if (received > limit) {
            throw http.ClientException('File too large', current);
          }
          sink.add(chunk);
          onProgress?.call(received, total);
        }
        await sink.close();
      } catch (_) {
        await sink.close().catchError((Object _) {});
        if (part.existsSync()) part.deleteSync();
        rethrow;
      }
      if ((total != null && received != total) ||
          (expectedBytes != null && received != expectedBytes)) {
        if (part.existsSync()) part.deleteSync();
        throw http.ClientException('Download was cut short', current);
      }
      part.renameSync(into.path);
      return;
    }
    throw http.ClientException('Too many redirects', url);
  }

  /// Fetches and decodes JSON. Returns `null` for an empty body.
  Future<Object?> getJson(Uri url,
      {int maxBytes = maxJsonBytes,
      NetPurpose purpose = NetPurpose.lookup}) async {
    final bytes = await getBytes(url, maxBytes: maxBytes, purpose: purpose);
    if (bytes.isEmpty) return null;
    return jsonDecode(utf8.decode(bytes, allowMalformed: true));
  }

  void close() {
    _inner.close();
    if (!identical(_local, _inner)) _local.close();
  }
}

/// Drops a response without reading its body, so a huge or endless body
/// costs nothing: cancelling the stream closes the connection.
Future<void> _discard(http.StreamedResponse response) =>
    response.stream.listen(null).cancel();

/// A service answered "too many requests" or "busy, try later".
class _BusyException implements Exception {
  const _BusyException(this.status, this.retryAfter);
  final int status;
  final Duration retryAfter;
}

/// The person stopped a download.
class DownloadCancelled implements Exception {
  const DownloadCancelled();
  @override
  String toString() => 'Download stopped';
}
