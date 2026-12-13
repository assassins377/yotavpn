import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/config/config_generator.dart';
import 'package:yotavpn/core/profile_check.dart';
import 'package:yotavpn/profiles/profile.dart';

void main() {
  const settings = AppSettings();
  final generator = ConfigGenerator();
  final profile = Profile(
    name: 'Private profile identifier',
    type: ProfileType.vless,
    server: 'private.example.org',
    port: 8443,
    uuid: '0a2d211f-033d-48b4-b626-7136c7771a10',
  );

  test('checks the selected endpoint and serializes a report without private details', () async {
    final result = await checkProfile(
      profile,
      settings,
      generator: generator,
      profiles: [profile],
      resolve: (host) async {
        expect(host, profile.server);
        return [InternetAddress.loopbackIPv4];
      },
      checkPort: (addresses, port) async {
        expect(addresses, [InternetAddress.loopbackIPv4]);
        expect(port, profile.port);
      },
    );
    expect(result.status, ProfileCheckStatus.reachable);
    expect(result.report, contains('vless'));
    for (final secret in [profile.name, profile.server, profile.port.toString(), profile.uuid]) {
      expect(result.report, isNot(contains(secret)));
    }
  });

  test('a link-local DNS result is never sent to the port checker', () async {
    final result = await checkProfile(
      profile,
      settings,
      profiles: [profile],
      generator: generator,
      resolve: (_) async => [InternetAddress('fe80::1')],
      checkPort: (_, _) async => fail('Link-local addresses never go to the network'),
    );
    expect(result.status, ProfileCheckStatus.reservedAddress);
  });

  test('checks the entry of a cascade and reports a TCP failure without raw socket details', () async {
    final entry = Profile(name: 'Entry', type: ProfileType.trojan, server: 'entry.example.org', port: 443);
    final exit = profile.copyWith(detourId: entry.id);
    final result = await checkProfile(
      exit,
      settings,
      profiles: [entry, exit],
      generator: generator,
      resolve: (host) async {
        expect(host, entry.server);
        return [InternetAddress.loopbackIPv4];
      },
      checkPort: (_, port) async {
        expect(port, entry.port);
        throw const SocketException('raw private details');
      },
    );
    expect(result.status, ProfileCheckStatus.portUnavailable);
    expect(result.report, isNot(contains('raw private')));
  });

  test('a DNS failure skips TCP and produces a safe report', () async {
    final result = await checkProfile(
      profile,
      settings,
      profiles: [profile],
      generator: generator,
      resolve: (_) async => throw SocketException(profile.server),
      checkPort: (_, _) async => fail('TCP is skipped'),
    );
    expect(result.status, ProfileCheckStatus.dnsFailed);
    expect(result.report, isNot(contains(profile.server)));
  });

  test('UDP profiles with port hopping check DNS without claiming a working tunnel', () async {
    final udp = Profile(
      name: 'Hysteria',
      type: ProfileType.hysteria2,
      server: 'udp.example.org',
      port: 443,
      serverPorts: ['4000:5000'],
    );
    final result = await checkProfile(
      udp,
      settings,
      profiles: [udp],
      generator: generator,
      resolve: (_) async => [InternetAddress.loopbackIPv4],
      checkPort: (_, _) async => fail('TCP is skipped'),
    );
    expect(result.status, ProfileCheckStatus.udpResolved);
  });

  test('a missing detour is detected before any lookup', () async {
    final incomplete = profile.copyWith(detourId: 'missing');
    final result = await checkProfile(
      incomplete,
      settings,
      profiles: [incomplete],
      generator: generator,
      resolve: (_) async => fail('Invalid configurations never go to the network'),
    );
    expect(result.status, ProfileCheckStatus.invalidConfig);
  });
}
