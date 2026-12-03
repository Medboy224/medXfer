/// A DHCP server for the network a Windows computer creates (WP-C.2 of the J6c plan), when
/// Windows serves no addresses on its Wi-Fi Direct group: its connection sharing taken by
/// another card, or that card holding the sharing's address (WP-C.5; probe of 28 October:
/// `ip-config-unavailable` after 45 s). The app serves them then, the least RFC 2131 needs:
/// DISCOVER gets an OFFER, REQUEST an ACK or a NAK. No router, no DNS: the network carries
/// medXfer, not the Internet.
///
/// Bound to the group's own address, never to every interface: it answers no request from
/// another network the computer is on. Its range is the group's subnet, link-local
/// (169.254.0.0/16) when Windows gave the group nothing else; no administrator rights.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// Who got which address: one per device (its hardware address), within the server's subnet.
/// An address offered is held [offerHold], one granted [leaseTime] from its last request: then
/// free again, so that devices gone, or made up, do not keep the range full (#381, M-21).
class DhcpLeases {
  DhcpLeases({
    required this.server,
    required this.prefix,
    this.size = 200,
    this.wrap = false,
    this.offerHold = const Duration(minutes: 1),
    this.leaseTime = const Duration(hours: 1),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// The server's address, the group's.
  final InternetAddress server;
  final int prefix;

  /// How many addresses, after the server's.
  final int size;

  /// Whether to wrap around inside the subnet when the server's address is near the top.
  final bool wrap;

  final Duration offerHold, leaseTime;
  final DateTime Function() _now;

  final _byMac = <String, int>{};
  final _until = <String, DateTime>{};
  final _granted = <String>{};

  int get _serverInt => _toInt(server.rawAddress);
  int get _mask => prefix == 0 ? 0 : (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF;

  /// The subnet mask, for the clients.
  Uint8List get mask => _fromInt(_mask);

  void _expire() {
    final now = _now();
    for (final mac in [for (final e in _until.entries) if (!now.isBefore(e.value)) e.key]) {
      release(mac);
    }
  }

  /// The address [mac] has, or a free one, held for it [offerHold]; null once the range is full.
  int? leaseFor(String mac) {
    _expire();
    final had = _byMac[mac];
    if (had != null) {
      if (!_granted.contains(mac)) _until[mac] = _now().add(offerHold);
      return had;
    }
    final taken = _byMac.values.toSet();
    final net = _serverInt & _mask;
    final hostMask = ~_mask & 0xFFFFFFFF;
    final startHost = _serverInt & hostMask;
    for (var i = 1; i <= size; i++) {
      final a = wrap && hostMask > 0 ? (net | ((startHost + i) & hostMask)) : ((_serverInt + i) & 0xFFFFFFFF);
      final host = a & hostMask;
      // Not the subnet's own address, server, or broadcast, nor a .0/.255 some stacks refuse.
      if ((a & _mask) != net || host == 0 || host == hostMask || a == _serverInt) continue;
      if ((a & 0xFF) == 0 || (a & 0xFF) == 0xFF || taken.contains(a)) continue;
      _until[mac] = _now().add(offerHold);
      return _byMac[mac] = a;
    }
    return null;
  }

  /// [mac] asks for [address]: its own, or a free one of the range, is granted for [leaseTime].
  /// Refused, nothing is kept for it.
  bool grant(String mac, int address) {
    final fresh = !_byMac.containsKey(mac);
    if (leaseFor(mac) != address) {
      if (fresh) release(mac);
      return false;
    }
    _granted.add(mac);
    _until[mac] = _now().add(leaseTime);
    return true;
  }

  /// [mac] took another server's offer: the address it was offered, never one granted, is free.
  void declineOffer(String mac) {
    if (!_granted.contains(mac)) release(mac);
  }

  /// Frees [mac]'s address; with [address], only if it is the one [mac] has.
  void release(String mac, [int? address]) {
    if (address != null && _byMac[mac] != address) return;
    _byMac.remove(mac);
    _until.remove(mac);
    _granted.remove(mac);
  }
}

const _magic = [99, 130, 83, 99];
const _discover = 1, _offer = 2, _request = 3, _ack = 5, _nak = 6, _release = 7;

/// The answer to one DHCP request, or null: not a request for this server, or nothing to say.
/// [from]: the address the request came from; a RELEASE counts only from the address it frees.
Uint8List? answerDhcp(Uint8List q, DhcpLeases leases, {InternetAddress? from}) {
  if (q.length < 240 || q[0] != 1 || q[1] != 1 || q[2] != 6) return null; // a BOOTREQUEST, Ethernet
  if (q[236] != _magic[0] || q[237] != _magic[1] || q[238] != _magic[2] || q[239] != _magic[3]) return null;
  final options = _options(q.sublist(240));
  final type = options[53]?.firstOrNull;
  final mac = [for (final b in q.sublist(28, 34)) b.toRadixString(16).padLeft(2, '0')].join(':');
  final server = _toInt(leases.server.rawAddress);
  final serverId = options[54];
  if (serverId != null && serverId.length == 4 && _toInt(serverId) != server) {
    if (type == _request) leases.declineOffer(mac); // it chose another server
    return null;
  }
  int reply;
  int? yiaddr;
  switch (type) {
    case _discover:
      yiaddr = leases.leaseFor(mac);
      if (yiaddr == null) return null;
      reply = _offer;
    case _request:
      final asked = options[50];
      final wanted = asked != null && asked.length == 4 ? _toInt(asked) : _toInt(q.sublist(12, 16));
      if (leases.grant(mac, wanted)) {
        yiaddr = wanted;
        reply = _ack;
      } else {
        reply = _nak;
      }
    case _release:
      // RFC 2131: the client's address in ciaddr, sent from it. The hardware address alone is
      // anyone's to forge.
      final ciaddr = q.sublist(12, 16);
      if (from == null || from.rawAddress.length != 4 || _toInt(from.rawAddress) == _toInt(ciaddr)) leases.release(mac, _toInt(ciaddr));
      return null;
    default:
      return null;
  }
  final out = BytesBuilder()
    ..add([2, 1, 6, 0]) // BOOTREPLY, Ethernet, 6-byte hardware address, no hops
    ..add(q.sublist(4, 8)) // xid
    ..add([0, 0]) // secs
    ..add([0x80, 0]) // flags: broadcast, the client has no address yet
    ..add([0, 0, 0, 0]) // ciaddr
    ..add(yiaddr == null ? [0, 0, 0, 0] : _fromInt(yiaddr))
    ..add(leases.server.rawAddress) // siaddr
    ..add([0, 0, 0, 0]) // giaddr
    ..add(q.sublist(28, 44)) // chaddr
    ..add(Uint8List(192)) // sname, file
    ..add(_magic)
    ..add([53, 1, reply])
    ..add([54, 4, ...leases.server.rawAddress]);
  if (reply != _nak) {
    out
      ..add([51, 4, ..._fromInt(leases.leaseTime.inSeconds)])
      ..add([1, 4, ...leases.mask]);
  }
  out.add([255]);
  final bytes = out.toBytes();
  return bytes.length >= 300 ? bytes : (Uint8List(300)..setRange(0, bytes.length, bytes)); // BOOTP's least
}

Map<int, Uint8List> _options(Uint8List o) {
  final out = <int, Uint8List>{};
  var i = 0;
  while (i < o.length) {
    final code = o[i];
    if (code == 255) break;
    if (code == 0) {
      i++;
      continue;
    }
    if (i + 1 >= o.length) break;
    final len = o[i + 1];
    if (i + 2 + len > o.length) break;
    out[code] = o.sublist(i + 2, i + 2 + len);
    i += 2 + len;
  }
  return out;
}

int _toInt(List<int> b) => (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
Uint8List _fromInt(int v) => Uint8List.fromList([(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF]);

/// The server on its socket: requests on the group's address, port 67; answers broadcast to
/// port 68, the client having no address yet.
class DhcpServer {
  DhcpServer._(this._socket, this.leases);

  final RawDatagramSocket _socket;
  final DhcpLeases leases;

  static Future<DhcpServer> start(InternetAddress server, int prefix) async {
    final socket = await RawDatagramSocket.bind(server, 67);
    socket.broadcastEnabled = true;
    final s = DhcpServer._(socket, DhcpLeases(server: server, prefix: prefix, wrap: true));
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final d = socket.receive();
      if (d == null) return;
      final reply = answerDhcp(d.data, s.leases, from: d.address);
      if (reply != null) socket.send(reply, InternetAddress('255.255.255.255'), 68);
    });
    return s;
  }

  void close() => _socket.close();
}
