import '../config/app_settings.dart';
import '../profiles/profile.dart';
import '../profiles/profile_stats.dart';

/// Profiles tried from one ranking pass. The next pass is a new group.
const smartCandidateLimit = 3;

/// How many such groups one connect operation may open.
const smartGroupLimit = 3;

/// Starts of the core during that operation, including the same-server retry.
const smartAttemptLimit = 12;

/// Wall clock for the whole operation. Fake time in tests uses the same clock.
const smartSearchBudget = Duration(minutes: 2);

class SmartPlan {
  const SmartPlan({required this.chain, required this.explanation});

  /// Best candidate first. Empty when the chosen source has nobody to try.
  final List<Profile> chain;
  final String explanation;

  Profile? get profile => chain.firstOrNull;
}

/// Deterministic order. A lower delay helps only inside one health band:
/// three consecutive errors outweigh any delay bonus.
int smartScore(Profile profile, ProfileCheckState state, DateTime now) {
  var score = switch (state) {
    ProfileCheckState.available => 1000000,
    ProfileCheckState.stale => 400000,
    ProfileCheckState.unchecked || ProfileCheckState.offline || ProfileCheckState.checking => 200000,
    ProfileCheckState.timeout => 80000,
    ProfileCheckState.unavailable => 0,
    ProfileCheckState.badConfig || ProfileCheckState.blocked => -100000,
  };
  final delay = profile.delayMs;
  if ((state == ProfileCheckState.available || state == ProfileCheckState.stale) && delay != null) {
    score += 20000 - delay.clamp(0, 20000);
  }
  final connected = profile.connectedAt;
  if (connected != null && !connected.isAfter(now)) {
    final ageHours = now.toUtc().difference(connected.toUtc()).inHours;
    if (ageHours >= 0 && ageHours < 48) score += 15000 - ageHours * 200;
  }
  return score - profile.consecutiveErrors * 80000;
}

bool inSmartSource(Profile profile, SmartConnectMode mode, String? subscriptionId, String? group) => switch (mode) {
  SmartConnectMode.manual => false,
  SmartConnectMode.subscription => subscriptionId != null && profile.subscriptionId == subscriptionId,
  SmartConnectMode.group => group != null && group.isNotEmpty && profile.customGroup == group,
  SmartConnectMode.favorites => profile.favorite,
};

SmartPlan chooseSmartPlan({
  required SmartConnectMode mode,
  required List<Profile> profiles,
  required Map<String, ProfileStat> stats,
  required DateTime now,
  String? subscriptionId,
  String? group,
  Set<String> exclude = const {},
  bool allowExperimental = false,
}) {
  final pool = profiles.where((profile) => inSmartSource(profile, mode, subscriptionId, group)).toList();
  final sourceName = switch (mode) {
    SmartConnectMode.subscription => 'выбранной подписке',
    SmartConnectMode.group => 'выбранной группе',
    SmartConnectMode.favorites => 'избранном',
    SmartConnectMode.manual => 'ручном режиме',
  };
  final eligible = [for (final profile in pool) if (!exclude.contains(profile.id)) profile];
  final waiting = [
    for (final profile in eligible)
      if (allowExperimental || !profile.experimentalTransport) profile,
  ];
  if (waiting.isEmpty) {
    if (!allowExperimental && eligible.any((profile) => profile.experimentalTransport)) {
      return const SmartPlan(chain: [], explanation: 'Экспериментальные профили не выбираются автоматически.');
    }
    final explanation = pool.isEmpty
        ? 'Нет профилей в $sourceName.'
        : 'В этом поиске больше нет кандидатов.';
    return SmartPlan(chain: const [], explanation: explanation);
  }
  final byId = {for (final profile in profiles) profile.id: profile};
  final ranked = [
    for (final profile in waiting)
      (
        profile: applyStat(profile, stats[profile.id], byId: byId),
        state: effectiveCheckState(profile, stats[profile.id], now, byId: byId),
      ),
  ];
  final usable = ranked.where((item) => item.state != ProfileCheckState.badConfig).toList();
  if (usable.isEmpty) {
    return const SmartPlan(chain: <Profile>[], explanation: 'Нет профиля с рабочей конфигурацией.');
  }
  final source = usable;
  source.sort((a, b) {
    final byScore = smartScore(b.profile, b.state, now).compareTo(smartScore(a.profile, a.state, now));
    if (byScore != 0) return byScore;
    final byDelay = _delay(a.profile).compareTo(_delay(b.profile));
    if (byDelay != 0) return byDelay;
    final byConnected = _connected(b.profile, now).compareTo(_connected(a.profile, now));
    if (byConnected != 0) return byConnected;
    return a.profile.id.compareTo(b.profile.id);
  });
  final chain = [for (final item in source.take(smartCandidateLimit)) item.profile];
  final chosen = source.first;
  final delay = chosen.profile.delayMs;
  final delayText = delay == null ? 'задержка ещё не измерялась' : 'задержка $delay мс';
  return SmartPlan(
    chain: chain,
    explanation:
        'Выбран «${chosen.profile.name}»: $delayText, ошибок подряд ${chosen.profile.consecutiveErrors}, '
        '${checkStateLabel(chosen.state)}. Учитываются работоспособность, свежесть, задержка, '
        'последнее успешное подключение и стабильность, а не только минимальная задержка.',
  );
}

int _delay(Profile profile) => profile.delayMs ?? 1 << 30;

int _connected(Profile profile, DateTime now) {
  final at = profile.connectedAt;
  return at == null || at.isAfter(now) ? 0 : at.millisecondsSinceEpoch;
}
