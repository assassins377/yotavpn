import 'package:yotavpn/config/app_settings.dart';
import 'package:yotavpn/profiles/profile.dart';

import 'dart:async';

import 'package:yotavpn/core/core_service.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

// Placeholder example.com links only.
const linkA = 'hy2://pw-a@a.example.com:443#A';
const linkB = 'hy2://pw-b@b.example.com:443?obfs=salamander&obfs-password=obfs-b#B';
const linkC = 'trojan://pw-c@c.example.com:443#C';

/// Secret store whose reads block until [release] — a slow keyring.
class GatedSecretStore extends MemorySecretStore {
  final gate = Completer<void>();
  void release() => gate.complete();

  @override
  Future<String?> read(String key) async {
    await gate.future;
    return super.read(key);
  }
}

/// ProfileStore whose profile/settings loading can be made to fail, to test the
/// "stored data exists but could not be read" paths.
class FlakyProfileStore extends ProfileStore {
  FlakyProfileStore({required super.secrets});
  bool failProfiles = false;
  bool failSettings = false;

  @override
  Future<List<Profile>> loadProfiles() async {
    if (failProfiles) throw StateError('storage unavailable');
    return super.loadProfiles();
  }

  @override
  Future<AppSettings> loadSettings() async {
    if (failSettings) throw StateError('settings unreadable');
    return super.loadSettings();
  }
}

AppState newState(ProfileStore store, {SystemProxy? proxy, CoreService? core}) => AppState(
  store: store,
  core: core ?? FakeCoreService(delay: Duration.zero),
  systemProxy: proxy ?? NoopSystemProxy(),
);

/// Persists [links] in a first "session" and returns the profile ids.
Future<List<String>> seedProfiles(MemorySecretStore secrets, String links) async {
  final s = newState(ProfileStore(secrets: secrets));
  await s.load();
  await s.importText(links);
  return s.profiles.map((p) => p.id).toList();
}

/// Waits (real time) until [cond] holds.
Future<void> waitFor(bool Function() cond, {int tries = 500}) async {
  for (var i = 0; i < tries && !cond(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  if (!cond()) throw StateError('condition not reached');
}

/// SystemProxy whose enable() blocks on [enableGate]; records the call order.
class ControlledProxy implements SystemProxy {
  final enableGate = Completer<void>();
  final calls = <String>[];
  bool enabled = false;
  Object? enableError;

  @override
  Future<void> enable(String host, int port) async {
    calls.add('enable:start');
    await enableGate.future;
    if (enableError != null) throw enableError!;
    enabled = true;
    calls.add('enable:done');
  }

  @override
  Future<void> disable() async {
    calls.add('disable');
    enabled = false;
  }

  @override
  Future<bool> recoverStale() async => false;
}
