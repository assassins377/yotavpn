// Run explicitly with flutter test test/benchmarks/measure_profile_updates.dart.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/platform/system_proxy.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_stats.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';

class _Core extends FakeCoreService {
  _Core() : super(delay: Duration.zero);

  @override
  int get diagnosticsPort => 12345;
}

class _Store extends ProfileStore {
  _Store(int size)
      : catalog = [
          for (var i = 0; i < size; i++)
            Profile(id: 's$i', name: 'S$i', type: ProfileType.hysteria2, server: 's$i.example.org', port: 443),
        ],
        super(secrets: MemorySecretStore());

  final List<Profile> catalog;
  final writes = Stopwatch();
  int batches = 0;

  @override
  Future<List<Profile>> loadProfiles() async => catalog;

  @override
  Future<Map<String, ProfileStat>> loadStats() async {
    final at = DateTime.utc(2025);
    return {
      for (final p in catalog)
        p.id: ProfileStat(
          stamp: connectionStamp(p),
          state: ProfileCheckState.available,
          delayMs: 42,
          startedAt: at,
          checkedAt: at,
        ),
    };
  }

  @override
  Future<void> saveStats(Map<String, ProfileStat> stats) async {
    batches++;
    writes.start();
    await super.saveStats(stats);
    writes.stop();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final size in [1000, 4096]) {
    test('update 30 measured profiles in a catalog of $size', () async {
      SharedPreferences.setMockInitialValues({});
      final store = _Store(size);
      final core = _Core();
      final state = AppState(
        core: core,
        store: store,
        systemProxy: NoopSystemProxy(),
        diagnosticsEnabled: true,
        hasInternet: () async => true,
        measureTag: (_, _) async => 17,
      );
      addTearDown(() async {
        state.dispose();
        await core.dispose();
      });
      await state.load();
      await state.checkProfiles(state.profiles.take(3));
      final totals = <int>[];
      final writes = <int>[];
      for (var i = 0; i < 5; i++) {
        store.writes.reset();
        store.batches = 0;
        final timer = Stopwatch()..start();
        await state.checkProfiles(state.profiles.skip(3 + 30 * i).take(30));
        timer.stop();
        expect(store.batches, 10);
        expect(state.profiles[3 + 30 * i].delayMs, 17);
        expect(state.profiles.last.delayMs, 42);
        totals.add(timer.elapsedMilliseconds);
        writes.add(store.writes.elapsedMilliseconds);
      }
      totals.sort();
      writes.sort();
      // ignore: avoid_print
      print('catalog=$size elapsed_ms=$totals save_ms=$writes');
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
}
