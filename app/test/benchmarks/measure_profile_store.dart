// flutter test test/benchmarks/measure_profile_store.dart -r expanded
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';

int median(List<int> batch) => (batch..sort())[batch.length ~/ 2];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final size in [1000, 4096]) {
    test('catalog round trip with $size in-memory credentials', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final secrets = MemorySecretStore();
      final profiles = [
        for (var i = 0; i < size; i++)
          Profile(
            id: 'id$i',
            name: 'Сервер $i',
            type: ProfileType.vless,
            server: 's$i.example.org',
            port: 443,
            uuid: 'test-credential-$i',
            security: 'tls',
            sni: 's$i.example.org',
            subscriptionId: 'test',
          ),
      ];
      final store = ProfileStore(secrets: secrets);
      await store.saveProfiles(profiles);
      final raw = prefs.getString('profiles.v1')!;
      expect(raw, isNot(contains('test-credential-')));
      final writes = <int>[];
      final reads = <int>[];
      for (var run = 0; run < 6; run++) {
        final timer = Stopwatch()..start();
        final loaded = await store.loadProfiles();
        if (run > 0) reads.add(timer.elapsedMicroseconds);
        expect(loaded.length, size);
        expect(loaded.last.toJson(), profiles.last.toJson());
        timer.reset();
        await store.saveProfiles(loaded);
        if (run > 0) writes.add(timer.elapsedMicroseconds);
        expect(prefs.getString('profiles.v1'), raw);
      }
      // The high-water mark covers the entire test process, including Flutter.
      // ignore: avoid_print
      print(
        'size=$size json_bytes=${utf8.encode(raw).length} '
        'load_us=${median(reads)} save_us=${median(writes)} '
        'test_process_peak_mib=${(ProcessInfo.maxRss / 1048576).toStringAsFixed(1)}',
      );
    });
  }
}
