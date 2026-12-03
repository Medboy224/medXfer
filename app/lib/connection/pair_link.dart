/// The pairing link of a QR code, and the network it may carry (WP-B.7, DISC-12): when one
/// device created its own access point, the QR code gives the other everything at once, the
/// network to join and the pairing. The core reads only its own fields (fp, a, p, s, exp) and
/// ignores the others; ws, wp, wt and wb are the application's.
library;

import 'dart:io' show InternetAddress, InternetAddressType;

import '../platform/hotspot.dart' show WifiBand;

/// The access point a link names: its name, passphrase, security (SoftApConfiguration:
/// 1 WPA2, 2 WPA3 transition, 3 WPA3) and band, when known.
class LinkNetwork {
  const LinkNetwork({required this.ssid, required this.passphrase, this.security = 1, this.band});

  final String ssid;

  /// A secret of the access point: shown on the QR code's screen, never logged.
  final String passphrase;
  final int security;

  /// A phone whose radio lacks it says so at once (WP-D.4): a phone at 2.4 GHz only does not
  /// see a network at 5 GHz, and Android only says it cannot find it (real test, 2 November 2026).
  final WifiBand? band;
}

class PairLink {
  const PairLink({required this.uri, this.network});

  /// Reads a scanned or pasted text; null when it is no medXfer pairing link.
  static PairLink? parse(String text) {
    final t = text.trim();
    final u = Uri.tryParse(t);
    if (u == null || u.scheme != 'medxfer' || u.host != 'v1' || u.path != '/pair') return null;
    final q = u.queryParameters;
    final ssid = q['ws'] ?? '';
    return PairLink(
      uri: t,
      network: ssid.isEmpty
          ? null
          : LinkNetwork(ssid: ssid, passphrase: q['wp'] ?? '', security: int.tryParse(q['wt'] ?? '') ?? 1, band: WifiBand.ofCode(q['wb'])),
    );
  }

  /// The core's link with network added: what the QR code of an access point shows.
  static String withNetwork(String uri, LinkNetwork n) {
    String e(String v) => Uri.encodeQueryComponent(v);
    return '$uri&ws=${e(n.ssid)}&wp=${e(n.passphrase)}&wt=${n.security}${n.band != null ? '&wb=${n.band!.code}' : ''}';
  }

  final String uri;
  final LinkNetwork? network;

  static final _fingerprint = RegExp(r'^[A-Z2-7]{52}$');
  static final _secret = RegExp(r'^[A-Za-z0-9_-]{22}$');

  /// Whether the core takes its own fields at [now] (pkg/pairing.Parse): a key fingerprint, an
  /// IPv4 address, a port, a 16-byte secret, an expiry to come. A network is joined only for a
  /// link the core then pairs with (#381, M-22).
  bool usableAt(DateTime now) {
    final q = Uri.tryParse(uri)?.queryParameters ?? const <String, String>{};
    final fp = (q['fp'] ?? '').replaceAll(RegExp(r'[-: \t]'), '').toUpperCase();
    final address = InternetAddress.tryParse(q['a'] ?? '');
    final port = int.tryParse(q['p'] ?? '') ?? 0;
    final expires = int.tryParse(q['exp'] ?? '');
    return _fingerprint.hasMatch(fp) &&
        address?.type == InternetAddressType.IPv4 &&
        port >= 1 &&
        port <= 65535 &&
        _secret.hasMatch(q['s'] ?? '') &&
        expires != null &&
        now.millisecondsSinceEpoch ~/ 1000 < expires;
  }
}
