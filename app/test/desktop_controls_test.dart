import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/platform/desktop_guard.dart';
import 'package:yotavpn/platform/startup.dart';
import 'package:yotavpn/profiles/profile.dart';

void main() {
  Profile node(String host, {int port = 443, List<String> ports = const []}) =>
      Profile(
        type: ProfileType.vless,
        name: 'test',
        server: host,
        port: port,
        serverPorts: ports,
      );

  test('guard exposes only the first physical endpoint in a cascade', () {
    final first = node('192.0.2.1', port: 8443);
    final relay = node('192.0.2.2').copyWith(detourId: first.id);
    final exit = node('exit.example').copyWith(detourId: relay.id);
    expect(firstHop(exit, (p) => p.detourId == first.id ? first : relay), (
      host: '192.0.2.1',
      port: 8443,
    ));
    expect(firstHop(exit, (_) => null), isNull);
    expect(firstHop(exit, (_) => exit), isNull);
  });
  test('no broad, dynamic or invalid guard exceptions', () {
    for (final p in [
      node('localhost'),
      node('127.0.0.1'),
      node('::1'),
      node('0.0.0.0'),
      node('224.0.0.1'),
      node('192.0.2.1', port: 0),
      node('192.0.2.1', ports: ['80:90']),
    ]) {
      expect(firstHop(p, (_) => null), isNull);
    }
  });

  test(
    'XDG startup quotes paths, rejects injection and preserves foreign files',
    () async {
      final dir = await Directory.systemTemp.createTemp('startup-test');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/autostart/io.yotavpn.desktop');
      const exe = r'/opt/Example 100%/$test/yotavpn';
      expect(await LoginStartup.linux(file, exe, null), isFalse);
      expect(await LoginStartup.linux(file, exe, true), isTrue);
      expect(
        await file.readAsString(),
        contains(r'Exec="/opt/Example 100%%/\\$test/yotavpn"'),
      );
      expect(await LoginStartup.linux(file, exe, null), isTrue);
      expect(await LoginStartup.linux(file, exe, false), isFalse);
      expect(await file.exists(), isFalse);
      await file.writeAsString('foreign');
      await expectLater(LoginStartup.linux(file, exe, true), throwsStateError);
      await expectLater(LoginStartup.linux(file, exe, false), throwsStateError);
      await expectLater(
        LoginStartup.linux(file, '/bin/a\nExec=bad', true),
        throwsArgumentError,
      );
      expect(await file.readAsString(), 'foreign');
    },
    skip: !Platform.isLinux,
  );
}
