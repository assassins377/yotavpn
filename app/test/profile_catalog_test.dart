import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_stats.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';

class _BatchStore extends MemorySecretStore implements BatchSecretStore {
  int batches = 0;
  int reads = 0;
  List<String> requested = [];

  @override
  Future<Map<String, String>> readMany(Iterable<String> keys) async {
    batches++;
    requested = keys.toList();
    if (failReads) throw StateError('locked fixture');
    return {for (final k in requested) k: ?values[k]};
  }

  @override
  Future<String?> read(String key) async {
    reads++;
    return super.read(key);
  }
}

Profile _fixture(String id) => Profile(
  id: id,
  name: 'Сервер $id',
  type: ProfileType.trojan,
  server: 'example.org',
  port: 443,
  password: 'pass-$id',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'Linux returns only requested entries and never caches the snapshot',
    () async {
      const backend = LinuxSecretStore();
      FlutterSecureStorage.setMockInitialValues({
        'requested': 'first',
        'unrelated': 'subscription',
      });
      expect(await backend.readMany(['requested', 'absent']), {
        'requested': 'first',
      });
      await backend.write('requested', 'second');
      expect(await backend.readMany(['requested']), {'requested': 'second'});
    },
  );

  test(
    'compact and legacy rows restore identical connections and metadata',
    () async {
      final secrets = _BatchStore();
      final store = ProfileStore(secrets: secrets);
      final rows = [
        for (final type in ProfileType.values)
          Profile(
            id: type.name,
            name: type.name,
            type: type,
            server: 'a.test',
            port: 443,
          ),
        Profile(
          id: 'all',
          name: 'Named',
          type: ProfileType.vless,
          server: 'b.test',
          port: 843,
          uuid: 'private-id',
          flow: 'vision',
          security: 'reality',
          sni: 's.test',
          fingerprint: 'chrome',
          publicKey: 'key',
          shortId: 'aa',
          alpn: ['h2'],
          transport: 'xhttp',
          serviceName: 'service',
          path: '/test',
          hostHeader: 'h.test',
          xhttpMode: 'packet-up',
          xPaddingBytes: '1-2',
          scMaxEachPostBytes: '1024',
          scMinPostsIntervalMs: '50',
          password: 'secret',
          obfs: 'salamander',
          obfsPassword: 'obfs-secret',
          insecure: true,
          serverPorts: ['10000:11000'],
          hopInterval: '10s',
          method: 'aes-128-gcm',
          plugin: 'test',
          pluginOpts: 'a=b',
          congestion: 'bbr',
          udpRelayMode: 'native',
          alterId: 3,
          cipher: 'auto',
          detourId: 'vless',
          subscriptionId: 'source',
          upMbps: 0,
          downMbps: 30,
          favorite: true,
          customGroup: 'custom',
          importedName: 'original',
          delayMs: 0,
          checkedAt: DateTime.utc(2025),
          connectedAt: DateTime.utc(2026),
          consecutiveErrors: 2,
        ),
        Profile(
          id: 'empty',
          name: '',
          type: ProfileType.vmess,
          server: 's.test',
          port: 1234,
          transport: '',
          security: '',
          importedName: '',
        ),
      ];
      final legacy = jsonEncode([
        for (final row in rows)
          row.toJson()..removeWhere((k, _) => Profile.secretFields.contains(k)),
      ]);
      for (final row in rows) {
        secrets.values[ProfileStore.secretKey(row.id)] = jsonEncode(
          row.secretsJson(),
        );
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('profiles.v1', legacy);
      final old = await store.loadProfiles();
      expect(prefs.getString('profiles.v1'), legacy);
      await store.saveProfiles(old);
      final compact = prefs.getString('profiles.v1')!;
      expect(compact.length, lessThan(legacy.length));
      for (final entry in jsonDecode(compact) as List) {
        for (final key in Profile.secretFields) {
          expect((entry as Map).containsKey(key), isFalse);
        }
      }
      final loaded = await store.loadProfiles();
      for (var i = 0; i < rows.length; i++) {
        expect(loaded[i].copyWith().toJson(), rows[i].toJson());
        expect(loaded[i].connectionKey, old[i].connectionKey);
        expect(connectionStamp(loaded[i]), connectionStamp(rows[i]));
      }
      final full = loaded.singleWhere((profile) => profile.id == 'all');
      final cleared = full.copyWith(
        clearSubscription: true,
        clearDelay: true,
        clearCheckedAt: true,
        clearConnectedAt: true,
        clearDetour: true,
        favorite: false,
        customGroup: '',
        consecutiveErrors: 0,
      );
      expect(cleared.importedName, isNull);
      expect(cleared.subscriptionId, isNull);
      expect(cleared.detourId, isNull);
      expect(cleared.delayMs, isNull);
      expect(cleared.checkedAt, isNull);
      expect(cleared.connectedAt, isNull);
      expect(cleared.favorite, isFalse);
      expect(cleared.consecutiveErrors, 0);
      expect(cleared.credentials, full.credentials);
    },
  );

  test(
    'one batch per load, including large catalogs, with no stale secrets',
    () async {
      final secrets = _BatchStore();
      final store = ProfileStore(secrets: secrets);
      final profiles = [for (var i = 0; i < 4096; i++) _fixture('id$i')];
      await store.saveProfiles(profiles);
      await store.writeSubscriptionUrl('test', 'https://example.org/private');
      expect((await store.loadProfiles()).last.password, 'pass-id4095');
      expect(secrets.batches, 1);
      expect(secrets.reads, 0);
      expect(
        secrets.requested,
        profiles.map((p) => ProfileStore.secretKey(p.id)),
      );
      secrets.values[ProfileStore.secretKey('id0')] = '{"password":"changed"}';
      expect((await store.loadProfiles()).first.password, 'changed');
      expect(secrets.batches, 2);
      expect(secrets.reads, 0);
      expect(
        (await SharedPreferences.getInstance()).getString('profiles.v1'),
        isNot(contains('pass-id')),
      );
    },
  );

  test(
    'locked batch keeps protected entries during rename, then recovers',
    () async {
      final secrets = _BatchStore();
      final store = ProfileStore(secrets: secrets);
      await store.saveProfiles([_fixture('a'), _fixture('b')]);
      secrets.failReads = true;
      final rows = await store.loadProfiles();
      expect(store.loadWarning, isNotNull);
      expect(rows.every((p) => !p.hasSecrets), isTrue);
      expect(secrets.reads, 0);
      await store.saveProfiles([
        rows.first.copyWith(name: 'Renamed'),
        rows.last,
      ]);
      secrets.failReads = false;
      final restored = await store.loadProfiles();
      expect(restored.first.name, 'Renamed');
      expect(restored.map((p) => p.password), ['pass-a', 'pass-b']);
      expect(store.loadWarning, isNull);
    },
  );

  test('one malformed entry preserves the others and is not erased', () async {
    final secrets = _BatchStore();
    final store = ProfileStore(secrets: secrets);
    await store.saveProfiles([_fixture('a'), _fixture('b')]);
    secrets.values[ProfileStore.secretKey('a')] = 'bad';
    final rows = await store.loadProfiles();
    expect(rows.first.password, '');
    expect(rows.last.password, 'pass-b');
    expect(store.loadWarning, isNotNull);
    await store.saveProfiles(rows);
    expect(secrets.values[ProfileStore.secretKey('a')], 'bad');
  });

  test(
    'single entry and inline migration do not read the entire store',
    () async {
      final secrets = _BatchStore();
      final store = ProfileStore(secrets: secrets);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'profiles.v1',
        jsonEncode([_fixture('a').toJson()]),
      );
      expect((await store.loadProfiles()).single.password, 'pass-a');
      expect(secrets.reads, 0);
      expect((await store.loadProfiles()).single.password, 'pass-a');
      expect(secrets.batches, 0);
      expect(secrets.reads, 1);
    },
  );
}
