import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../profiles/profile.dart';

typedef GuardTarget = ({String host, int port});

GuardTarget? firstHop(Profile? profile, Profile? Function(Profile) next) {
  if (profile == null) return null;
  final seen = <String>{};
  var hop = profile;
  while (hop.detourId != null) {
    if (!seen.add(hop.id)) return null;
    final relay = next(hop);
    if (relay == null) return null;
    hop = relay;
  }
  final ip = InternetAddress.tryParse(hop.server);
  if (ip == null ||
      ip.type != InternetAddressType.IPv4 ||
      ip.address != hop.server ||
      ip.rawAddress.first == 0 ||
      ip.rawAddress.first >= 224 ||
      ip.isLoopback ||
      hop.port < 1 ||
      hop.port > 65535 ||
      hop.serverPorts.isNotEmpty) {
    return null;
  }
  return (host: ip.address, port: hop.port);
}

enum GuardPhase { off, starting, armed, stopping, failed, unknown }

class DesktopGuard extends ChangeNotifier {
  static const _channel = MethodChannel('io.yotavpn/windows');
  Timer? _timer;
  Process? _process;
  bool _closed = false;
  bool _reading = false;
  GuardTarget? target;
  GuardPhase phase = GuardPhase.off;
  bool get ownsSession => target != null;
  String get label => switch (phase) {
    GuardPhase.off => 'Запустить для активного TUN',
    GuardPhase.starting => 'Ожидание подтверждения системы…',
    GuardPhase.armed => 'Фильтр установлен · ${target!.host}:${target!.port}',
    GuardPhase.stopping => 'Снятие фильтра…',
    GuardPhase.failed => 'Нет подтверждения запуска. Проверьте права и TUN.',
    GuardPhase.unknown => 'Проверьте фильтр вручную. Состояние неизвестно.',
  };

  void _set(GuardPhase value) {
    if (_closed || phase == value) return;
    phase = value;
    notifyListeners();
  }

  void _end(GuardPhase value) {
    _timer?.cancel();
    _process = null;
    target = null;
    _set(value);
  }

  Future<void> start(GuardTarget endpoint) async {
    if (_closed || ownsSession) return;
    target = endpoint;
    _set(GuardPhase.starting);
    try {
      if (Platform.isWindows) {
        final ok = await _channel.invokeMethod<bool>(
          'guardStart',
          '${endpoint.host} ${endpoint.port}',
        );
        if (ok != true) {
          _end(GuardPhase.failed);
          return;
        }
        if (_closed) {
          await _channel.invokeMethod<int>('guardStop');
          return;
        }
        _timer = Timer.periodic(
          const Duration(seconds: 1),
          (_) => unawaited(_poll()),
        );
        await _poll();
      } else {
        final script = File(Platform.resolvedExecutable).parent.uri
            .resolve('yota-guard.py')
            .toFilePath();
        if (!await File(script).exists()) throw StateError('guard missing');
        final p = await Process.start('/usr/bin/pkexec', [
          '--disable-internal-agent',
          '/usr/bin/python3',
          '-I',
          script,
          '--ui',
          endpoint.host,
          endpoint.port.toString(),
        ]);
        if (_closed) {
          await p.stdin.close();
          return;
        }
        _process = p;
        unawaited(_observe(p));
        if (phase == GuardPhase.stopping) await p.stdin.close();
      }
    } catch (_) {
      _end(GuardPhase.failed);
    }
  }

  Future<void> _observe(Process p) async {
    unawaited(p.stderr.drain<void>());
    var unlocked = false;
    try {
      await for (final line
          in p.stdout.transform(utf8.decoder).transform(const LineSplitter())) {
        if (line == 'LOCKED' && phase == GuardPhase.starting) {
          _set(GuardPhase.armed);
        }
        if (line == 'Unlocked') unlocked = true;
      }
      await p.exitCode;
      _end(
        unlocked
            ? GuardPhase.off
            : phase == GuardPhase.starting
            ? GuardPhase.failed
            : GuardPhase.unknown,
      );
    } catch (_) {
      await p.stdin.close().catchError((_) {});
      _end(GuardPhase.unknown);
    }
  }

  Future<void> _poll() async {
    if (_reading || _closed) return;
    _reading = true;
    try {
      final code = await _channel.invokeMethod<int>('guardRead');
      if (code == 0) {
        _end(phase == GuardPhase.stopping ? GuardPhase.off : GuardPhase.failed);
      } else if (phase != GuardPhase.stopping) {
        _set(switch (code) {
          1 => GuardPhase.starting,
          2 => GuardPhase.armed,
          3 => GuardPhase.stopping,
          _ => GuardPhase.unknown,
        });
      }
    } catch (_) {
      _set(GuardPhase.unknown);
    } finally {
      _reading = false;
    }
  }

  Future<void> stop() async {
    if (!ownsSession || phase == GuardPhase.stopping) return;
    _set(GuardPhase.stopping);
    try {
      if (Platform.isWindows) {
        await _channel.invokeMethod<int>('guardStop');
      } else {
        await _process?.stdin.close();
      }
    } catch (_) {
      _set(GuardPhase.unknown);
    }
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    unawaited(stop());
    super.dispose();
  }
}
