import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/core/connection_controller.dart';
import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/daemon_core_service.dart';
import 'package:yotavpn/core/daemon_transport.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/proxy_controller.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';

/// In-process core still asks Windows to restart the window. The daemon does not.
class _DaemonCore extends FakeCoreService {
  _DaemonCore() : super(delay: Duration.zero);

  @override
  bool get elevatesWindowsTun => false;
}

class _UnusedTransport implements DaemonTransport {
  @override
  Future<DaemonLink> connect() async => throw const DaemonTransportException();
}

void main() {
  final profile = parseLink('hy2://pw@a.example.com:443#A');

  test('the daemon client does not elevate the Windows UI', () async {
    final core = DaemonCoreService(transport: _UnusedTransport());
    final inProcess = FakeCoreService();
    expect(core.elevatesWindowsTun, isFalse);
    expect(inProcess.elevatesWindowsTun, isTrue);
    await core.dispose();
    await inProcess.dispose();
  });

  test(
    'in-process TUN on a non-admin Windows session asks to restart',
    () async {
      final core = FakeCoreService(delay: Duration.zero);
      final controller = _controller(core, profile, elevated: false);
      expect(await controller.restartAsAdministrator(), isFalse);
      await controller.connect();
      expect(controller.needsWindowsElevation, isTrue);
      expect(
        controller.lastError,
        contains('Для Windows TUN нужны права администратора.'),
      );
      expect(core.lastConfig, isNull);
      expect(controller.status, CoreStatus.stopped);
      controller.dispose();
    },
  );

  test('daemon TUN connects without an administrator restart', () async {
    final core = _DaemonCore();
    final controller = _controller(core, profile, elevated: false);
    await controller.connect();
    await Future<void>.delayed(Duration.zero);
    expect(controller.needsWindowsElevation, isFalse);
    expect(controller.lastError, isNull);
    expect(core.lastConfig, isNotNull);
    expect(controller.status, CoreStatus.running);
    controller.dispose();
  });

  test('system proxy does not ask for administrator rights', () async {
    final core = FakeCoreService(delay: Duration.zero);
    final controller = _controller(
      core,
      profile,
      elevated: false,
      mode: ConnectionMode.systemProxy,
    );
    await controller.connect();
    await Future<void>.delayed(Duration.zero);
    expect(controller.needsWindowsElevation, isFalse);
    expect(core.lastConfig, isNotNull);
    controller.dispose();
  });

  test('user systemd units stay unprivileged and socket-activated', () {
    final service = _active('../packaging/linux/yotavpn.service').join('\n');
    final socket = _active('../packaging/linux/yotavpn.socket').join('\n');
    expect(service, contains('ExecStart=/usr/bin/yotavpnd run'));
    expect(service, contains('Restart=on-failure'));
    expect(service, contains('AmbientCapabilities=CAP_NET_ADMIN CAP_NET_RAW'));
    expect(service, isNot(contains('User=')));
    expect(service, isNot(contains('NoNewPrivileges')));
    expect(socket, contains('ListenStream=%t/yotavpn/control.sock'));
    expect(socket, contains('SocketMode=0600'));
    expect(socket, contains('DirectoryMode=0700'));
    expect(socket, contains('WantedBy=sockets.target'));
  });
}

List<String> _active(String path) =>
    File(path)
        .readAsStringSync()
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && !line.startsWith('#'))
        .toList();

ConnectionController _controller(
  CoreService core,
  Profile profile, {
  required bool elevated,
  ConnectionMode mode = ConnectionMode.tun,
}) {
  final settings = AppSettings(mode: mode, autoReconnect: false);
  return ConnectionController(
    core: core,
    proxy: ProxyController(NoopSystemProxy(), isAndroid: false, onLog: (_) {}),
    isAndroid: false,
    diagnosticsEnabled: false,
    ready: () async {},
    readConfiguration: () => (
      selected: profile,
      profiles: [profile],
      settings: settings,
      profilesLoadError: null,
      settingsLoadError: null,
    ),
    onChange: () {},
    onLog: (_) {},
    isWindows: true,
    isElevated: () => elevated,
  );
}
