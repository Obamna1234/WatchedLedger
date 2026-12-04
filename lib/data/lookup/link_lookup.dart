import 'dart:convert';

import '../../core/net/net_client.dart';
import '../../core/sanitise.dart';
import '../models.dart';
import 'candidate.dart';
import 'json_read.dart';

/// Pasted links: asks the site's own public "oEmbed" endpoint for the
/// title, channel and thumbnail. Only the link itself is sent, only to the
/// site it points to, and no account or key is involved.
///
/// Facebook, Instagram and BitChute have no keyless oEmbed, so their page
/// is opened (like a browser would, without cookies) and its preview tags
/// read: the same title and picture a chat app shows for the link. They
/// often answer with a sign-in page instead; then the link is kept and the
/// title typed. X (Twitter) uses its public oEmbed: the post's text and
/// author, no picture.
class LinkLookup {
  LinkLookup(this.net);
  final NetClient net;

  /// A pasted link, if [text] is one (and nothing else).
  static Uri? asLink(String text) {
    final t = text.trim();
    if (t.contains(RegExp(r'\s'))) return null;
    final clean = cleanLink(t);
    return clean == null ? null : Uri.parse(clean);
  }

  static bool _on(Uri u, String domain) {
    final h = u.host.toLowerCase();
    return h == domain || h.endsWith('.$domain');
  }

  /// Share-tracking parameters that say who shared a link with whom; never
  /// passed on. (YouTube's "t" is a start time and stays, except on X where
  /// "s" and "t" identify the sharer.)
  static const Set<String> _tracking = {
    'si', 'fbclid', 'gclid', 'igsh', 'igshid', 'mibextid', 'feature', 'pp',
    'ref', 'ref_src', 'ref_url', 'share_id', 'utm_source', 'utm_medium',
    'utm_campaign', 'utm_term', 'utm_content', 'is_from_webapp', 'sender_device',
  };

  /// [link] without share-tracking parameters or a fragment.
  static Uri withoutTracking(Uri link) {
    final onX = _on(link, 'x.com') || _on(link, 'twitter.com');
    final keep = <String, String>{
      for (final MapEntry(:key, :value) in link.queryParameters.entries)
        if (!_tracking.contains(key.toLowerCase()) &&
            !key.toLowerCase().startsWith('utm_') &&
            !(onX && (key == 's' || key == 't')))
          key: value,
    };
    return Uri(
      scheme: link.scheme,
      host: link.host,
      port: link.hasPort ? link.port : null,
      path: link.path,
      queryParameters: keep.isEmpty ? null : keep,
    );
  }

  /// The site's oEmbed address for [link], or null if not supported.
  static Uri? endpointFor(Uri link) {
    final url = withoutTracking(link).toString();
    if (_on(link, 'youtube.com') || _on(link, 'youtu.be')) {
      return Uri.https('www.youtube.com', '/oembed', {'url': url, 'format': 'json'});
    }
    if (_on(link, 'vimeo.com')) {
      return Uri.https('vimeo.com', '/api/oembed.json', {'url': url});
    }
    if (_on(link, 'tiktok.com')) {
      return Uri.https('www.tiktok.com', '/oembed', {'url': url});
    }
    if (_on(link, 'dailymotion.com') || _on(link, 'dai.ly')) {
      return Uri.https('www.dailymotion.com', '/services/oembed',
          {'url': url, 'format': 'json'});
    }
    if (_on(link, 'spotify.com')) {
      return Uri.https('open.spotify.com', '/oembed', {'url': url});
    }
    if (_on(link, 'soundcloud.com')) {
      return Uri.https('soundcloud.com', '/oembed', {'url': url, 'format': 'json'});
    }
    if (_on(link, 'reddit.com') || _on(link, 'redd.it')) {
      return Uri.https('www.reddit.com', '/oembed', {'url': url});
    }
    if (_on(link, 'x.com') || _on(link, 'twitter.com')) {
      return Uri.https('publish.twitter.com', '/oembed',
          {'url': url, 'omit_script': '1', 'dnt': 'true'});
    }
    return null;
  }

  /// Sites whose own page is read for its preview tags (no oEmbed without
  /// an account). Returns the page to open, or null.
  static Uri? previewPageFor(Uri link) {
    if (link.scheme != 'https' || link.hasPort) return null;
    final h = link.host.toLowerCase();
    const pages = {
      'facebook.com', 'www.facebook.com', 'm.facebook.com',
      'web.facebook.com', 'fb.watch', 'www.fb.watch',
      'instagram.com', 'www.instagram.com',
      'bitchute.com', 'www.bitchute.com', 'old.bitchute.com',
    };
    if (!pages.contains(h)) return null;
    // Only the page itself: no tracking parameters sent back to the site.
    return Uri(
      scheme: 'https',
      host: h,
      path: link.path,
      queryParameters: _keepQuery(link),
    );
  }

  /// Facebook's watch pages need "v"; everything else drops its query.
  static Map<String, String>? _keepQuery(Uri link) {
    final v = link.queryParameters['v'];
    final story = link.queryParameters['story_fbid'];
    final id = link.queryParameters['id'];
    final keep = {
      'v': ?v,
      'story_fbid': ?story,
      if (story != null) 'id': ?id,
    };
    return keep.isEmpty ? null : keep;
  }

  /// Largest page read for preview tags. They sit in the page's head, but
  /// Facebook puts a lot before them.
  static const int maxPageBytes = 3 * 1024 * 1024;

  /// Which list a link belongs on, if it's obvious.
  static MediaCategory? categoryFor(Uri link) {
    if (_on(link, 'youtube.com') || _on(link, 'youtu.be') ||
        _on(link, 'vimeo.com') || _on(link, 'tiktok.com') ||
        _on(link, 'dailymotion.com') || _on(link, 'dai.ly') ||
        _on(link, 'facebook.com') || _on(link, 'fb.watch') ||
        _on(link, 'instagram.com') || _on(link, 'twitter.com') ||
        _on(link, 'x.com') || _on(link, 'reddit.com') ||
        _on(link, 'redd.it') || _on(link, 'threads.net') ||
        _on(link, 'threads.com') || _on(link, 'snapchat.com') ||
        _on(link, 'twitch.tv') || _on(link, 'rumble.com') ||
        _on(link, 'bilibili.com') || _on(link, 'kick.com')) {
      return MediaCategory.video;
    }
    if (_on(link, 'soundcloud.com') ||
        (_on(link, 'spotify.com') &&
            (link.path.contains('/show') || link.path.contains('/episode')))) {
      return MediaCategory.podcast;
    }
    return null;
  }

  /// Title, channel and thumbnail for [link], or null if the site isn't
  /// supported or has nothing. Throws [OfflineException] when offline.
  Future<LookupCandidate?> lookup(Uri link) async {
    final endpoint = endpointFor(link);
    if (endpoint == null) {
      final page = previewPageFor(link);
      return page == null ? null : _fromPage(link, page);
    }
    final Object? json;
    try {
      json = await net.getJson(endpoint);
    } on OfflineException {
      rethrow;
    } catch (_) {
      return null; // private / removed video, or site trouble
    }
    final m = asMap(json);
    // X's oEmbed has no title: the post's text is in its HTML.
    final title = str(m, 'title') ?? _postText(m?['html']);
    if (title == null || cleanTitle(title).isEmpty) return null;
    final thumb = m?['thumbnail_url'];
    return LookupCandidate(
      title: shortTitle(title),
      creator: str(m, 'author_name'),
      coverUrl: thumb is String ? safeImageUrl(thumb) : null,
      source: 'link',
      sourceId: link.toString(),
      link: link.toString(),
    );
  }

  Future<LookupCandidate?> _fromPage(Uri link, Uri page) async {
    final String html;
    try {
      // A whole web page, not a few KB: on mobile data only if you let
      // everything use it.
      final bytes = await net.getBytes(page,
          maxBytes: maxPageBytes,
          accept: 'text/html',
          purpose: NetPurpose.image);
      html = utf8.decode(bytes, allowMalformed: true);
    } on OfflineException {
      rethrow;
    } catch (_) {
      return null; // blocked, sign-in wall elsewhere, removed, too big
    }
    final preview = readPreview(html, site: _siteOf(link));
    if (preview == null) return null;
    return LookupCandidate(
      title: preview.title,
      creator: preview.creator,
      coverUrl: preview.image,
      source: 'link',
      sourceId: link.toString(),
      link: link.toString(),
    );
  }

  static String _siteOf(Uri link) {
    if (_on(link, 'instagram.com')) return 'instagram';
    if (_on(link, 'bitchute.com')) return 'bitchute';
    return 'facebook';
  }

  /// Titles longer than this (a whole caption) are cut at a word.
  static const int maxLinkTitle = 100;

  static String shortTitle(String raw) {
    final t = cleanTitle(raw.replaceAll(RegExp(r'\s+'), ' '));
    if (t.length <= maxLinkTitle) return t;
    // Cut on whole characters so an emoji is never split.
    final b = StringBuffer();
    for (final r in t.runes) {
      final ch = String.fromCharCode(r);
      if (b.length + ch.length > maxLinkTitle) break;
      b.write(ch);
    }
    final cut = b.toString();
    final space = cut.lastIndexOf(' ');
    return '${(space > 40 ? cut.substring(0, space) : cut).trim()}\u2026';
  }

  /// The text of an X post from its oEmbed HTML (the first paragraph).
  static String? _postText(Object? html) {
    if (html is! String || html.length > 20000) return null;
    final p = RegExp(r'<p[^>]*>([\s\S]*?)</p>').firstMatch(html)?.group(1);
    if (p == null) return null;
    final text = decodeEntities(p
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]*>'), ' '));
    final t = cleanTitle(text.replaceAll(RegExp(r'\s+'), ' '));
    return t.isEmpty ? null : t;
  }

  /// Reads a page's preview tags (Open Graph): title, picture and who
  /// posted it. Null if it's a sign-in page or has none.
  static LinkPreview? readPreview(String html, {required String site}) {
    final tags = <String, String>{};
    for (final tag in metaTags(html)) {
      final key = _attr(tag, 'property') ?? _attr(tag, 'name');
      final value = _attr(tag, 'content');
      if (key == null || value == null) continue;
      tags.putIfAbsent(key.toLowerCase(), () => decodeEntities(value));
      if (tags.length > 200) break;
    }
    // Sent to a sign-in page instead of the post.
    final pageUrl = tags['og:url'] ?? '';
    if (pageUrl.contains('/login') || pageUrl.contains('/accounts/')) {
      return null;
    }
    var title = tags['og:title'] ?? tags['twitter:title'];
    final description = tags['og:description'] ?? tags['description'];
    String? creator;
    if (title == null) return null;
    title = title.trim();
    if (_looksLikeSignIn.hasMatch(title)) return null;

    switch (site) {
      case 'instagram':
        // 'Name on Instagram: "caption"' or 'Name (@handle) • Instagram …'
        final on = RegExp(r'^(.{1,80}?) on Instagram: [\u0022\u201c](.*)[\u0022\u201d]\s*$',
                dotAll: true)
            .firstMatch(title);
        if (on != null) {
          creator = on.group(1);
          title = on.group(2)!.isEmpty ? 'Instagram post' : on.group(2)!;
        } else {
          final dot = RegExp(r'^(.{1,80}?)\s*[\u2022|]\s*Instagram')
              .firstMatch(title);
          if (dot != null) {
            creator = dot.group(1);
            final caption = description == null
                ? null
                : RegExp(r'[\u0022\u201c](.+)[\u0022\u201d]', dotAll: true)
                    .firstMatch(description)
                    ?.group(1);
            title = caption ?? 'Instagram post';
          }
        }
      case 'facebook':
        title = title.replaceFirst(RegExp(r'\s*\|\s*Facebook\s*$'), '');
        final by = RegExp(r'^(.*?)\s*\|\s*By\s+(.{1,80})$').firstMatch(title);
        if (by != null) {
          title = by.group(1)!;
          creator = by.group(2);
        }
        if (title.isEmpty && description != null) title = description;
      case 'bitchute':
        title = title.replaceFirst(RegExp(r'\s*[-|]\s*BitChute\s*$'), '');
    }
    final t = shortTitle(title);
    if (t.isEmpty || _signInPage.hasMatch(t)) return null;
    return LinkPreview(
      title: t,
      creator: creator == null || cleanTitle(creator).isEmpty
          ? null
          : cleanText(creator, maxLength: 80),
      image: safeImageUrl(tags['og:image'] ?? tags['twitter:image']),
    );
  }

  /// The `<meta …>` tags of a page's head, found in one pass (no
  /// backtracking regex over megabytes of page). Stops at `</head>` or
  /// after [maxHeadScan] characters.
  static const int maxHeadScan = 1024 * 1024;

  static Iterable<String> metaTags(String html) sync* {
    final lower = html.length > maxHeadScan
        ? html.substring(0, maxHeadScan).toLowerCase()
        : html.toLowerCase();
    final end = lower.indexOf('</head>');
    final limit = end < 0 ? lower.length : end;
    var i = 0;
    while (i < limit) {
      final start = lower.indexOf('<meta', i);
      if (start < 0 || start >= limit) return;
      final close = lower.indexOf('>', start);
      if (close < 0) return;
      if (close - start <= 2000) yield html.substring(start, close + 1);
      i = close + 1;
    }
  }

  /// Sign-in titles in any of the sites' forms ("Login • Instagram",
  /// "Facebook - log in or sign up").
  static final RegExp _looksLikeSignIn = RegExp(
      r'\b(?:log ?in|sign ?up|sign ?in)\b.{0,40}\b(?:facebook|instagram|'
      r'bitchute)\b|\b(?:facebook|instagram|bitchute)\b.{0,10}\b(?:log ?in|'
      r'sign ?up|sign ?in)\b',
      caseSensitive: false);

  /// What the sites show instead of the post when they want a sign-in.
  static final RegExp _signInPage = RegExp(
      r'^(?:facebook|instagram|bitchute|log ?in\b.*|sign ?up\b.*|'
      r'log into facebook.*|error|page not found|content not found|'
      r"this content isn't available.*)$",
      caseSensitive: false);

  static String? _attr(String tag, String name) {
    final m = RegExp(
      '\\b$name\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')',
      caseSensitive: false,
    ).firstMatch(tag);
    if (m == null) return null;
    return m.group(1) ?? m.group(2);
  }

  /// &amp; &quot; &#39; &#x1F600; and friends.
  static String decodeEntities(String s) {
    return s.replaceAllMapped(
        RegExp(r'&(#x[0-9a-fA-F]{1,6}|#[0-9]{1,7}|[a-zA-Z]{2,8});'), (m) {
      final e = m.group(1)!;
      int? code;
      if (e.startsWith('#x') || e.startsWith('#X')) {
        code = int.tryParse(e.substring(2), radix: 16);
      } else if (e.startsWith('#')) {
        code = int.tryParse(e.substring(1));
      } else {
        return switch (e) {
          'amp' => '&',
          'quot' => '"',
          'apos' => "'",
          'lt' => '<',
          'gt' => '>',
          'nbsp' => ' ',
          _ => m.group(0)!,
        };
      }
      if (code == null || code <= 0 || code > 0x10FFFF ||
          (code >= 0xD800 && code <= 0xDFFF)) {
        return '';
      }
      return String.fromCharCode(code);
    });
  }
}

/// What a page's preview tags say about it.
class LinkPreview {
  const LinkPreview({required this.title, this.creator, this.image});
  final String title;
  final String? creator;
  final String? image;
}
