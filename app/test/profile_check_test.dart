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
  final publicAddress = InternetAddress('8.8.8.8');

  test('checks the selected endpoint and serializes a report without private details', () async {
    final result = await checkProfile(
      profile,
      settings,
      generator: generator,
      profiles: [profile],
      resolve: (host) async {
        expect(host, profile.server);
        return [publicAddress];
      },
      checkPort: (addresses, port) async {
        expect(addresses, [publicAddress]);
        expect(port, profile.port);
      },
    );
    expect(result.status, ProfileCheckStatus.reachable);
    expect(result.report, contains('vless'));
    for (final secret in [profile.name, profile.server, profile.port.toString(), profile.uuid]) {
      expect(result.report, isNot(contains(secret)));
    }
  });

  test('entry guidance for XHTTP and REALITY never copies server parameters', () async {
    final entry = Profile(
      name: 'Private entry', type: ProfileType.vless, server: 'hidden.example', port: 443,
      uuid: profile.uuid, transport: 'xhttp', security: 'reality', path: '/private-path',
      publicKey: 'private-value', shortId: '0123abcd', sni: 'sni.example',
    );
    final exit = profile.copyWith(detourId: entry.id);
    final result = await checkProfile(
      exit, settings, generator: generator, profiles: [exit, entry],
      resolve: (_) async => [publicAddress], checkPort: (_, _) async {},
    );
    for (final term in ['XHTTP', 'REALITY', 'SNI', 'Short ID']) {
      expect(result.report, contains(term));
    }
    for (final value in [entry.server, entry.path, entry.publicKey, entry.shortId, entry.sni, entry.uuid]) {
      expect(result.report, isNot(contains(value)));
    }
  });

  test('TCP diagnostics skip non-public addresses returned by DNS', () async {
    for (final host in [
      '127.0.0.1',
      '10.0.0.1',
      '172.31.255.255',
      '192.168.0.1',
      '169.254.169.254',
      '100.100.100.200',
      '0.0.0.0',
      '224.0.0.1',
      '198.18.0.1',
      '203.0.113.9',
      '::1',
      'fe80::1',
      'fc00::1',
      'fd00:ec2::254',
      '::ffff:127.0.0.1',
      '::ffff:192.168.1.1',
      '64:ff9b::a00:1',
      '2001:db8::1',
      'ff02::1',
    ]) {
      final result = await checkProfile(
        profile,
        settings,
        profiles: [profile],
        generator: generator,
        resolve: (_) async => [InternetAddress(host)],
        checkPort: (_, _) async => fail('Non-public addresses must be filtered'),
      );
      expect(result.status, ProfileCheckStatus.reservedAddress, reason: host);
    }
  });

  test('only public addresses reach the TCP checker when DNS returns a mixed set', () async {
    final publicIpv6 = InternetAddress('2606:4700::1111');
    final publicNat64 = InternetAddress('64:ff9b::808:808');
    final result = await checkProfile(
      profile,
      settings,
      profiles: [profile],
      generator: generator,
      resolve: (_) async => [InternetAddress.loopbackIPv4, publicAddress, publicIpv6, publicNat64],
      checkPort: (addresses, _) async => expect(addresses, [publicAddress, publicIpv6, publicNat64]),
    );
    expect(result.status, ProfileCheckStatus.reachable);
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
        return [publicAddress];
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
    expect(result.hint, contains('UDP'));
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
