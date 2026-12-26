import '../profiles/profile.dart';
import '../profiles/profile_stats.dart';
import 'core_service.dart';

/// Shown when another profile cannot be measured without replacing the tunnel.
const probeTunnelLimitation =
    'Полная проверка другого профиля остановит текущий туннель. Отключите VPN и повторите. '
    'Открытый порт и ответ DNS не считаются работоспособностью VPN.';

class ProbeSample {
  const ProbeSample({
    required this.id,
    required this.outcome,
    required this.startedAt,
    required this.stamp,
    this.delayMs,
  });

  final String id;
  final ProfileCheckState outcome;
  final DateTime startedAt;
  final String stamp;
  final int? delayMs;
}

/// Measures one batch. The implementation may dial at most [profiles.length]
/// servers and must not start a core per profile.
typedef MeasureBatch = Future<List<ProbeSample>> Function(List<Profile> profiles, bool Function() cancelled);

/// User-requested checks. Nothing here runs at application start.
class ProfileProbe {
  ProfileProbe({required this.measure, this.parallelism = 3, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final MeasureBatch measure;
  int parallelism;
  final DateTime Function() _now;

  int _ticket = 0;
  Future<void>? _job;
  var running = false;
  var done = 0;
  var total = 0;
  String? limitation;
  final checking = <String>{};
  final _epochs = <String, int>{};

  bool isChecking(String id) => checking.contains(id);

  int epochOf(String id) => _epochs[id] ?? 0;

  /// A second call while a check is in progress joins that check.
  Future<void> check({
    required List<Profile> profiles,
    required Future<void> Function(List<ProbeSample> samples) apply,
    void Function()? onProgress,
  }) {
    final current = _job;
    if (current != null) return current;
    final ticket = ++_ticket;
    running = true;
    done = 0;
    total = profiles.length;
    limitation = null;
    late final Future<void> job;
    job = _run(ticket, profiles, apply, onProgress).whenComplete(() {
      if (identical(_job, job)) _job = null;
      if (ticket == _ticket) {
        running = false;
        checking.clear();
        onProgress?.call();
      }
    });
    _job = job;
    return job;
  }

  /// Cancellation is not a server failure. The in-flight batch stops applying.
  Future<void> cancel() async {
    _ticket++;
    running = false;
    checking.clear();
    await _job;
  }

  Future<void> _run(
    int ticket,
    List<Profile> profiles,
    Future<void> Function(List<ProbeSample> samples) apply,
    void Function()? onProgress,
  ) async {
    final width = parallelism.clamp(1, 8);
    try {
      for (var offset = 0; offset < profiles.length; offset += width) {
        if (ticket != _ticket) return;
        final batch = profiles.skip(offset).take(width).toList();
        for (final profile in batch) {
          _epochs[profile.id] = (_epochs[profile.id] ?? 0) + 1;
          checking.add(profile.id);
        }
        onProgress?.call();
        final startedEpochs = {for (final profile in batch) profile.id: _epochs[profile.id]!};
        List<ProbeSample> samples;
        try {
          samples = await measure(batch, () => ticket != _ticket);
        } on ProbeUnavailable {
          if (ticket == _ticket) {
            limitation = 'Не удалось запустить локальную проверку. Статистика непроверенных серверов сохранена.';
          }
          return;
        } catch (_) {
          if (ticket != _ticket) return;
          samples = [
            for (final profile in batch)
              ProbeSample(
                id: profile.id,
                outcome: ProfileCheckState.unavailable,
                startedAt: _now(),
                stamp: connectionStamp(profile),
              ),
          ];
        }
        if (ticket != _ticket) return;
        final accepted = [
          for (final sample in samples)
            if (startedEpochs[sample.id] == _epochs[sample.id]) sample,
        ];
        if (accepted.any((sample) => sample.outcome == ProfileCheckState.blocked)) {
          limitation = probeTunnelLimitation;
        }
        await apply(accepted);
        for (final profile in batch) {
          checking.remove(profile.id);
        }
        done += batch.length;
        onProgress?.call();
      }
    } finally {
      checking.clear();
    }
  }
}
