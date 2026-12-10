import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:network_info_plus/network_info_plus.dart';

import 'api_endpoints.dart';

typedef LocalHubPeer = ({String ip, int port, String deviceId});

class LocalHubConflict implements Exception {
  const LocalHubConflict(this.peer);

  final LocalHubPeer peer;

  @override
  String toString() => 'A Main Cashier is already available at ${peer.ip}:${peer.port}';
}

class LocalHubNetwork {
  static const serviceName = 'Fujishka TablePro Local Hub';

  static Future<List<String>> localAddresses() async {
    final addresses = <String>{};
    try {
      final wifiIp = await NetworkInfo().getWifiIP();
      if (wifiIp != null && _isPrivateIPv4(wifiIp)) addresses.add(wifiIp);
    } catch (error) {
      debugPrint('Could not identify the Wi-Fi address: $error');
    }
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    for (final interface in interfaces) {
      addresses.addAll(
        interface.addresses.map((address) => address.address).where(_isPrivateIPv4),
      );
    }
    return addresses.toList();
  }

  static Future<LocalHubPeer?> findConflictingHost({
    required List<String> localIps,
    required String deviceId,
    required int port,
    String? configuredIp,
    int? configuredPort,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 550)
      ..findProxy = (_) => 'DIRECT';
    Future<({LocalHubPeer peer, bool starting, bool hasPriority})?> probe(
      String ip,
      int targetPort,
    ) async {
      if (localIps.contains(ip) && targetPort == port) return null;
      try {
        final response = await (() async {
          final request = await client.getUrl(
            Uri.http('$ip:$targetPort', ApiEndpoints.hubStatus),
          );
          final result = await request.close();
          if (result.statusCode != HttpStatus.ok) return null;
          final body = await utf8.decoder.bind(result).join();
          return jsonDecode(body);
        })().timeout(const Duration(milliseconds: 800));
        if (response is! Map ||
            response['success'] != true ||
            response['service'] != serviceName ||
            response['role'] != 'host') {
          return null;
        }
        final peerId = response['hostDeviceId'];
        if (peerId is! String || peerId.isEmpty) return null;
        final status = response['status'];
        if (status != 'starting' && status != 'online') return null;

        final order = peerId.compareTo(deviceId);
        final advertisedIp = response['hostIp'];
        final rankingIp = advertisedIp is String ? advertisedIp : ip;
        return (
          peer: (ip: ip, port: targetPort, deviceId: peerId),
          starting: status == 'starting',
          hasPriority: order < 0 ||
              (order == 0 && rankingIp.compareTo(localIps.first) < 0),
        );
      } catch (_) {
        return null;
      }
    }

    try {
      LocalHubPeer? firstCandidate;
      final otherCandidates = <LocalHubPeer>{};

      void rememberCandidate(LocalHubPeer peer, bool hasPriority) {
        if (!hasPriority) {
          otherCandidates.add(peer);
          return;
        }
        final current = firstCandidate;
        if (current == null || peer.deviceId.compareTo(current.deviceId) < 0) {
          firstCandidate = peer;
        }
      }

      if (configuredIp != null && _isPrivateIPv4(configuredIp)) {
        final configured = await probe(configuredIp, configuredPort ?? port);
        if (configured != null) {
          if (!configured.starting) return configured.peer;
          rememberCandidate(configured.peer, configured.hasPriority);
        }
      }

      final prefixes = {
        for (final ip in localIps) ip.substring(0, ip.lastIndexOf('.')),
      };
      final candidates = {
        for (var suffix = 1; suffix <= 254; suffix++)
          for (final prefix in prefixes) '$prefix.$suffix',
        ...await _wifiSubnetPeers(localIps),
      }..removeAll(localIps);
      final addresses = candidates.toList();
      const batchSize = 48;
      for (var i = 0; i < addresses.length; i += batchSize) {
        final results = await Future.wait(
          addresses
              .getRange(i, math.min(i + batchSize, addresses.length))
              .map((ip) => probe(ip, port)),
        );
        for (final result in results.nonNulls) {
          if (!result.starting) return result.peer;
          rememberCandidate(result.peer, result.hasPriority);
        }
      }
      if (firstCandidate != null) return firstCandidate;

      // A candidate may have already swept our IP before we bound the port.
      // Wait for candidates we outrank to withdraw, or defer if they remain.
      for (var attempt = 0; attempt < 3 && otherCandidates.isNotEmpty; attempt++) {
        final results = await Future.wait(
          otherCandidates.map((peer) => probe(peer.ip, peer.port)),
        );
        otherCandidates.clear();
        for (final result in results.nonNulls) {
          if (!result.starting || result.hasPriority) return result.peer;
          otherCandidates.add(result.peer);
        }
        if (otherCandidates.isNotEmpty && attempt < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
      }
      return otherCandidates.firstOrNull;
    } finally {
      client.close(force: true);
    }
  }

  static Future<Iterable<String>> _wifiSubnetPeers(List<String> localIps) async {
    try {
      final wifi = NetworkInfo();
      final ip = await wifi.getWifiIP();
      final mask = await wifi.getWifiSubmask();
      if (ip == null || !localIps.contains(ip) || mask == null) return const [];
      final maskAddress = InternetAddress.tryParse(mask);
      if (maskAddress?.type != InternetAddressType.IPv4) return const [];

      int value(InternetAddress address) =>
          address.rawAddress.fold(0, (number, byte) => (number << 8) | byte);

      final bits = value(maskAddress!);
      final hostBits = 0xFFFFFFFF ^ bits;
      // Bound the sweep and ignore non-contiguous or point-to-point masks.
      if (hostBits < 3 || hostBits > 1023 ||
          (hostBits & (hostBits + 1)) != 0) {
        return const [];
      }
      final network = value(InternetAddress(ip)) & bits;
      return List.generate(hostBits - 1, (index) {
        final address = network + index + 1;
        return [24, 16, 8, 0].map((shift) => (address >> shift) & 255).join('.');
      });
    } catch (_) {
      return const [];
    }
  }

  static bool _isPrivateIPv4(String ip) {
    final address = InternetAddress.tryParse(ip);
    if (address?.type != InternetAddressType.IPv4) return false;
    final bytes = address!.rawAddress;
    return bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
        (bytes[0] == 192 && bytes[1] == 168);
  }
}
