import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/profiles/link_parser.dart';
import 'package:yotavpn/profiles/profile.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';

const _uuid = '11111111-2222-3333-4444-555555555555';
const _secretValues = [_uuid, 'hy-pass-123', 'obfs-pass-456', 'trojan-pass-789'];

Profile _vless() => parseLink('vless://$_uuid@v.example.com:443?type=tcp&security=tls&sni=v.example.com#V');
Profile _hy2() => parseLink('hy2://hy-pass-123@h.example.com:443?obfs=salamander&obfs-password=obfs-pass-456#H');
Profile _trojan() => parseLink('trojan://trojan-pass-789@t.example.com:443?sni=t.example.com#T');

Future<String> _storedProfilesJson() async => (await SharedPreferences.getInstance()).getString('profiles.v1')!;

void _expectNoSecretsInPrefs(String json) {
  for (final v in _secretValues) {
    expect(json.contains(v), isFalse, reason: 'plaintext secret "$v" found in shared_preferences');
  }
  for (final e in (jsonDecode(json) as List).cast<Map<String, dynamic>>()) {
    for (final k in Profile.secretFields) {
      expect(e[k] ?? '', isEmpty, reason: '$k stored in shared_preferences');
    }
  }
}

class _TrackedSecrets extends MemorySecretStore {
  int writes = 0;
  int? failAfterWrite;

  @override
  Future<void> write(String key, String value) async {
    await super.write(key, value);
    if (++writes == failAfterWrite) throw StateError('late platform error');
  }
}

void main() {
  late MemorySecretStore secrets;
  late ProfileStore store;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    secrets = MemorySecretStore();
    store = ProfileStore(secrets: secrets);
  });

  group('Profile serialization', () {
    test('toPublicJson omits credentials, toJson round trip keeps them', () {
      final p = _hy2();
      expect(p.password, 'hy-pass-123');
      final pub = p.toPublicJson();
      for (final k in Profile.secretFields) {
        expect(pub.containsKey(k), isFalse);
      }
      expect(pub['server'], 'h.example.com');
      expect(Profile.fromJson(p.toJson()).obfsPassword, 'obfs-pass-456');
      final restored = Profile.fromJson(pub).withSecrets(p.secretsJson());
      expect([restored.password, restored.obfsPassword, restored.uuid], ['hy-pass-123', 'obfs-pass-456', '']);
    });
    test('secretsJson holds only non-empty credentials', () {
      expect(_vless().secretsJson(), {'uuid': _uuid});
      expect(parseLink('ss://YWVzLTEyOC1nY206cHc@s.example.com:8388#S').secretsJson().keys, ['password']);
    });
  });

  group('saving', () {
    test('shared_preferences gets metadata only, secure store gets credentials per profile', () async {
      final profiles = [_vless(), _hy2(), _trojan()];
      await store.saveProfiles(profiles);
      final json = await _storedProfilesJson();
      _expectNoSecretsInPrefs(json);
      expect(json, contains('h.example.com'));
      expect(jsonDecode(secrets.values[ProfileStore.secretKey(profiles[0].id)]!), {'uuid': _uuid});
      expect(jsonDecode(secrets.values[ProfileStore.secretKey(profiles[1].id)]!), {
        'password': 'hy-pass-123',
        'obfsPassword': 'obfs-pass-456',
      });
      expect(secrets.values.keys, everyElement(startsWith('yotavpn.profile.secrets.')));
      expect(store.warning, isNull);
    });

    test('profile without credentials gets no secret entry', () async {
      final empty = Profile.fromJson({..._hy2().toJson(), 'password': '', 'obfsPassword': ''});
      await store.saveProfiles([empty]);
      expect(secrets.values, isEmpty);
    });
  });

  group('loading', () {
    test('reconstructs full profiles with all secrets', () async {
      final profiles = [_vless(), _hy2(), _trojan()];
      await store.saveProfiles(profiles);
      final loaded = await ProfileStore(secrets: secrets).loadProfiles();
      expect(loaded.map((p) => p.toJson()), profiles.map((p) => p.toJson()));
      expect(loaded[1].obfsPassword, 'obfs-pass-456');
    });

    test('unreadable secure storage: profiles load without secrets, stored secrets are not deleted', () async {
      final profiles = [_hy2()];
      await store.saveProfiles(profiles);
      secrets.failReads = true;
      final broken = ProfileStore(secrets: secrets);
      final loaded = await broken.loadProfiles();
      expect(loaded.single.password, isEmpty);
      expect(broken.warning, isNotNull);
      // Renaming/saving while credentials were unreadable must not wipe them.
      await broken.saveProfiles([loaded.single.copyWith(name: 'renamed')]);
      secrets.failReads = false;
      final back = await ProfileStore(secrets: secrets).loadProfiles();
      expect(back.single.name, 'renamed');
      expect(back.single.password, 'hy-pass-123');
    });
  });

  group('migration of legacy plaintext profiles', () {
    Future<List<Profile>> seedLegacy() async {
      final legacy = [_vless(), _hy2()];
      SharedPreferences.setMockInitialValues({'profiles.v1': jsonEncode(legacy.map((p) => p.toJson()).toList())});
      expect((await _storedProfilesJson()).contains(_uuid), isTrue);
      return legacy;
    }

    test('secrets move to the secure store and are stripped from shared_preferences', () async {
      final legacy = await seedLegacy();
      final loaded = await store.loadProfiles();
      expect(loaded.map((p) => p.toJson()), legacy.map((p) => p.toJson()));
      _expectNoSecretsInPrefs(await _storedProfilesJson());
      expect(jsonDecode(secrets.values[ProfileStore.secretKey(legacy[0].id)]!), {'uuid': _uuid});
      expect(jsonDecode(secrets.values[ProfileStore.secretKey(legacy[1].id)]!)['obfsPassword'], 'obfs-pass-456');
      expect(store.warning, isNull);
      // A second load now reads from the secure store.
      final again = await ProfileStore(secrets: secrets).loadProfiles();
      expect(again.map((p) => p.toJson()), legacy.map((p) => p.toJson()));
    });

    test('if secure storage fails, nothing is lost: credentials stay in prefs and a warning is set', () async {
      final legacy = await seedLegacy();
      final before = await _storedProfilesJson();
      secrets.failWrites = true;
      final loaded = await store.loadProfiles();
      expect(loaded.map((p) => p.toJson()), legacy.map((p) => p.toJson()));
      expect(await _storedProfilesJson(), before);
      expect(store.warning, isNotNull);
      // Once storage works again, the next start migrates.
      secrets.failWrites = false;
      await ProfileStore(secrets: secrets).loadProfiles();
      _expectNoSecretsInPrefs(await _storedProfilesJson());
      expect(secrets.values, hasLength(2));
    });
  });

  group('updates and deletion', () {
    test('deleting a profile removes its secrets', () async {
      final a = _vless(), b = _hy2();
      await store.saveProfiles([a, b]);
      expect(secrets.values.keys, containsAll([ProfileStore.secretKey(a.id), ProfileStore.secretKey(b.id)]));
      await store.saveProfiles([b]);
      expect(secrets.values.containsKey(ProfileStore.secretKey(a.id)), isFalse);
      expect(secrets.values.containsKey(ProfileStore.secretKey(b.id)), isTrue);
      await store.saveProfiles([]);
      expect(secrets.values, isEmpty);
    });

    test('changing a password updates the secure store and never leaks into shared_preferences', () async {
      final p = _hy2();
      await store.saveProfiles([p]);
      final changed = Profile.fromJson({...p.toJson(), 'password': 'new-secret-999'});
      await store.saveProfiles([changed]);
      expect(jsonDecode(secrets.values[ProfileStore.secretKey(p.id)]!)['password'], 'new-secret-999');
      final json = await _storedProfilesJson();
      expect(json.contains('new-secret-999'), isFalse);
      _expectNoSecretsInPrefs(json);
      expect((await ProfileStore(secrets: secrets).loadProfiles()).single.password, 'new-secret-999');
    });

    test('one favorite and a reorder of 4096 profiles require no keyring writes', () async {
      final tracker = _TrackedSecrets();
      final large = ProfileStore(secrets: tracker);
      final template = _hy2().toJson();
      final profiles = [
        for (var i = 0; i < 4096; i++)
          Profile.fromJson({...template, 'id': 'id-$i', 'server': 's$i.example.org'}),
      ];
      await large.saveProfiles(profiles);
      expect(tracker.writes, profiles.length);
      tracker.writes = 0;
      profiles[0] = profiles.first.copyWith(favorite: true);
      await large.saveProfiles(profiles);
      await large.saveProfiles(profiles.reversed.toList());
      expect(tracker.writes, 0);
      expect((await large.loadProfiles()).last.favorite, isTrue);
      _expectNoSecretsInPrefs(await _storedProfilesJson());
    });

    test('a platform error after writing the second password undoes both changes', () async {
      final tracker = _TrackedSecrets();
      final catalog = ProfileStore(secrets: tracker);
      final first = _hy2();
      await catalog.saveProfiles([first]);
      final original = Map.of(tracker.values);
      tracker.failAfterWrite = tracker.writes + 2;
      final changed = Profile.fromJson({...first.toJson(), 'password': 'replacement'});
      await expectLater(catalog.saveProfiles([changed, _trojan()]), throwsA(isA<ProfileStorageException>()));
      expect(tracker.values, original);
      expect((await catalog.loadProfiles()).single.password, first.password);
      _expectNoSecretsInPrefs(await _storedProfilesJson());
    });

    test('a failed secure write does not create a plaintext catalogue', () async {
      secrets.failWrites = true;
      await expectLater(store.saveProfiles([_hy2()]), throwsA(isA<ProfileStorageException>()));
      expect(store.warning, contains('не сохранены'));
      expect((await SharedPreferences.getInstance()).getString('profiles.v1'), isNull);
      expect(secrets.values, isEmpty);
    });

    test('favorites and renames do not rewrite unchanged credentials after load', () async {
      await store.saveProfiles([_hy2(), _vless()]);
      final loaded = await store.loadProfiles();
      final original = Map.of(secrets.values);
      secrets.failWrites = true;
      await store.saveProfiles([loaded.last, loaded.first.copyWith(name: 'Local', favorite: true)]);
      expect(store.warning, isNull);
      expect(secrets.values, original);
      _expectNoSecretsInPrefs(await _storedProfilesJson());
      final restored = await ProfileStore(secrets: secrets).loadProfiles();
      expect(restored.last.favorite, isTrue);
      expect(restored.last.password, 'hy-pass-123');
    });

    test('an unavailable keyring leaves the saved password and metadata intact', () async {
      final profile = _hy2();
      await store.saveProfiles([profile]);
      final original = await _storedProfilesJson();
      final changed = Profile.fromJson({...profile.toJson(), 'name': 'New', 'password': 'replacement'});
      secrets.failWrites = true;
      await expectLater(store.saveProfiles([changed]), throwsA(isA<ProfileStorageException>()));
      expect(await _storedProfilesJson(), original);
      expect((await ProfileStore(secrets: secrets).loadProfiles()).single.password, profile.password);
      secrets.failWrites = false;
      await store.saveProfiles([changed]);
      expect(store.warning, isNull);
      expect((await store.loadProfiles()).single.password, 'replacement');
      _expectNoSecretsInPrefs(await _storedProfilesJson());
    });
  });
}
