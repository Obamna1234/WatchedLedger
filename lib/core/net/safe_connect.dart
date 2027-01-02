import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'net_client.dart' show BlockedRequestException;

/// Looks up a host name (swappable in tests).
typedef HostLookup = Future<List<InternetAddress>> Function(String host);

/// True for an address on the public internet. Everything the app fetches
/// (lookups, covers, link previews, updates) is on the public internet, so
/// anything else is refused: the phone itself, the home network, link-local,
/// carrier-internal, multicast, reserved and documentation ranges.
bool isPublicAddress(InternetAddress address) {
  final b = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) return _publicV4(b);
  if (address.type != InternetAddressType.IPv6 || b.length != 16) {
    return false;
  }
  // ::ffff:a.b.c.d (IPv4-mapped) and 64:ff9b::a.b.c.d (NAT64, used by
  // IPv6-only mobile networks) carry an IPv4 address: judge that one.
  final mapped = _allZero(b, 0, 10) && b[10] == 0xff && b[11] == 0xff;
  final nat64 = b[0] == 0x00 &&
      b[1] == 0x64 &&
      b[2] == 0xff &&
      b[3] == 0x9b &&
      _allZero(b, 4, 12);
  if (mapped || nat64) return _publicV4(b.sublist(12));
  if (_allZero(b, 0, 16)) return false; // ::
  if (_allZero(b, 0, 15) && b[15] == 1) return false; // ::1
  if ((b[0] & 0xfe) == 0xfc) return false; // fc00::/7 unique local
  if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) return false; // fe80::/10
  if (b[0] == 0xfe && (b[1] & 0xc0) == 0xc0) return false; // fec0::/10
  if (b[0] == 0xff) return false; // multicast
  if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8) {
    return false; // 2001:db8::/32 documentation
  }
  if (_allZero(b, 0, 12)) return false; // ::a.b.c.d (deprecated)
  // Only the global unicast block 2000::/3 is public.
  return (b[0] & 0xe0) == 0x20;
}

bool _allZero(List<int> b, int from, int to) {
  for (var i = from; i < to; i++) {
    if (b[i] != 0) return false;
  }
  return true;
}

bool _publicV4(List<int> b) {
  if (b.length != 4) return false;
  final a0 = b[0], a1 = b[1], a2 = b[2];
  if (a0 == 0) return false; // 0.0.0.0/8
  if (a0 == 10) return false; // 10/8
  if (a0 == 127) return false; // loopback
  if (a0 == 100 && a1 >= 64 && a1 <= 127) return false; // 100.64/10 CGNAT
  if (a0 == 169 && a1 == 254) return false; // link-local
  if (a0 == 172 && a1 >= 16 && a1 <= 31) return false; // 172.16/12
  if (a0 == 192 && a1 == 168) return false; // 192.168/16
  if (a0 == 192 && a1 == 0 && (a2 == 0 || a2 == 2)) return false;
  if (a0 == 192 && a1 == 88 && a2 == 99) return false; // 6to4 relay
  if (a0 == 198 && (a1 == 18 || a1 == 19)) return false; // benchmarking
  if (a0 == 198 && a1 == 51 && a2 == 100) return false; // documentation
  if (a0 == 203 && a1 == 0 && a2 == 113) return false; // documentation
  if (a0 >= 224) return false; // multicast, reserved, broadcast
  return true;
}

/// An HTTPS-only client that checks the address each host name actually
/// resolves to, and only connects to public ones. The certificate is still
/// checked against the host name. No proxy is ever used, whatever the
/// environment says.
HttpClient publicOnlyHttpClient({
  HostLookup? lookup,
  Duration connectTimeout = const Duration(seconds: 12),
}) {
  final resolve = lookup ?? InternetAddress.lookup;
  final client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = connectTimeout;
  client.connectionFactory = (uri, proxyHost, proxyPort) => publicOnlyConnect(
      uri, proxyHost, proxyPort,
      lookup: resolve, connectTimeout: connectTimeout);
  return client;
}

/// Opens the connection for [publicOnlyHttpClient]: HTTPS only, never
/// through a proxy, and only to a public address that [uri]'s host name
/// resolves to. The TLS certificate is checked against the host name.
Future<ConnectionTask<Socket>> publicOnlyConnect(
  Uri uri,
  String? proxyHost,
  int? proxyPort, {
  HostLookup? lookup,
  Duration connectTimeout = const Duration(seconds: 12),
}) async {
  final resolve = lookup ?? InternetAddress.lookup;
  if (proxyHost != null) throw const BlockedRequestException('proxy');
  if (uri.scheme != 'https') {
    throw BlockedRequestException('${uri.scheme}://${uri.host}');
  }
  final host = uri.host;
  final port = uri.port == 0 ? 443 : uri.port;
  final found = await resolve(host);
  final public = [
    for (final a in found)
      if (isPublicAddress(a)) a,
  ];
  if (public.isEmpty) {
    throw BlockedRequestException('https://$host resolves to a non-public '
        'address');
  }
  ConnectionTask<Socket>? attempt;
  var cancelled = false;
  Future<Socket> open() async {
    Object? last;
    for (final address in public.take(4)) {
      if (cancelled) break;
      try {
        attempt = await Socket.startConnect(address, port);
        final socket = await attempt!.socket.timeout(connectTimeout);
        return await SecureSocket.secure(socket, host: host);
      } catch (e) {
        last = e;
      }
    }
    throw last ?? SocketException('Connection cancelled, host: $host');
  }

  return ConnectionTask.fromSocket(open(), () {
    cancelled = true;
    attempt?.cancel();
  });
}

/// The client every internet request goes through (see NetClient).
http.Client publicOnlyClient({HostLookup? lookup}) =>
    IOClient(publicOnlyHttpClient(lookup: lookup));

/// The client for phone-to-phone sync on the home network (plain HTTP to a
/// private address that NetClient has already checked). Never a proxy.
http.Client localNetworkClient() =>
    IOClient(HttpClient()..findProxy = ((_) => 'DIRECT'));
