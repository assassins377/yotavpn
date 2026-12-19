import 'dart:async';

import 'package:flutter/foundation.dart';

import '../profiles/profile.dart';
import '../profiles/profile_store.dart';
import '../profiles/subscription.dart';
import 'logs_controller.dart';
import 'mutation_gate.dart';
import 'profiles_controller.dart';

/// Subscription list, refresh, and the daily auto-update timer.
class SubscriptionsController extends ChangeNotifier {
  SubscriptionsController({
    required this.store,
    required this.gate,
    required this.profiles,
    required this.logs,
    required this.fetch,
    required this.isDisposed,
  });

  static const refreshInterval = Duration(hours: 24);

  final ProfileStore store;
  final MutationGate gate;
  final ProfilesController profiles;
  final LogsController logs;
  final Future<String> Function(Uri uri) fetch;
  final bool Function() isDisposed;

  List<ProfileSubscription> subscriptions = [];
  bool subscriptionsLoadFailed = false;
  final updatingSubscriptions = <String>{};
  final subscriptionErrors = <String, String>{};
  final pendingImports = <String, SubscriptionImport>{};
  final lastImports = <String, SubscriptionImport>{};
  Timer? _timer;

  void useLoaded(List<ProfileSubscription> value) {
    subscriptions = value;
    subscriptionsLoadFailed = false;
  }

  void failLoad() => subscriptionsLoadFailed = true;

  void publish() {
    if (!isDisposed()) notifyListeners();
  }

  void requireLoaded() {
    profiles.requireLoaded();
    if (subscriptionsLoadFailed) {
      throw const SubscriptionException(
        'Не удалось загрузить список подписок.',
      );
    }
  }

  SubscriptionImport? pendingFor(String id) => pendingImports[id];

  SubscriptionImport? lastImportFor(String id) => lastImports[id];

  Future<String> add(String text) async {
    final uri = subscriptionUri(text);
    final id = await gate.run(() async {
      requireLoaded();
      try {
        for (final existing in subscriptions) {
          if (await store.readSubscriptionUrl(existing.id) == uri.toString()) {
            return existing.id;
          }
        }
        final source = ProfileSubscription(id: Profile.newId(), host: uri.host);
        await store.writeSubscriptionUrl(source.id, uri.toString());
        try {
          await _save([...subscriptions, source]);
        } catch (_) {
          try {
            await store.deleteSubscriptionUrl(source.id);
          } catch (_) {
            // The URL remains protected and has no subscription referencing it.
          }
          rethrow;
        }
        return source.id;
      } catch (_) {
        throw const SubscriptionException(
          'Не удалось сохранить ссылку подписки.',
        );
      }
    });
    await refresh(id);
    return id;
  }

  Future<void> setAutoRefresh(String id, bool enabled) => gate.run(() async {
    requireLoaded();
    await _save([
      for (final item in subscriptions)
        item.id == id ? item.copyWith(autoRefresh: enabled) : item,
    ]);
  });

  /// [automatic] keeps the previous list when the body is only partly usable.
  /// A manual refresh stores that plan in [pendingImports] until the user
  /// confirms it. A network or storage failure never deletes profiles.
  Future<SubscriptionImport?> refresh(String id, {bool automatic = false}) async {
    await gate.ready();
    if (isDisposed() || !subscriptions.any((item) => item.id == id) || !updatingSubscriptions.add(id)) {
      return null;
    }
    subscriptionErrors.remove(id);
    pendingImports.remove(id);
    publish();
    try {
      requireLoaded();
      final url = await store.readSubscriptionUrl(id);
      if (url == null) {
        throw const SubscriptionException('Ссылка подписки недоступна в защищённом хранилище.');
      }
      final body = await fetch(subscriptionUri(url));
      return await gate.run(() async {
        if (isDisposed() || !subscriptions.any((item) => item.id == id)) return null;
        requireLoaded();
        final plan = planSubscriptionImport(id, profiles.profiles, body);
        lastImports[id] = plan;
        if (plan.partial && automatic) {
          subscriptionErrors[id] =
              'Автообновление не применено: неподдерживаемых ${plan.unsupported}, '
              'повреждённых ${plan.damaged}. Сохранён предыдущий список.';
          return plan;
        }
        if (plan.partial) {
          pendingImports[id] = plan;
          return plan;
        }
        await _apply(id, plan);
        return plan;
      });
    } catch (error) {
      if (subscriptions.any((item) => item.id == id)) {
        subscriptionErrors[id] = switch (error) {
          SubscriptionException(:final message) => message,
          ProfileStorageException(:final message) => message,
          _ => 'Не удалось обновить подписку.',
        };
      }
      return null;
    } finally {
      updatingSubscriptions.remove(id);
      publish();
    }
  }

  Future<void> applyPending(String id) => gate.run(() async {
    requireLoaded();
    final plan = pendingImports[id];
    if (plan == null || !subscriptions.any((item) => item.id == id)) return;
    await _apply(id, plan);
    pendingImports.remove(id);
  });

  void discardPending(String id) {
    if (pendingImports.remove(id) == null) return;
    if (subscriptions.any((item) => item.id == id)) {
      subscriptionErrors[id] = 'Обновление не применено. Сохранён предыдущий список.';
    }
    publish();
  }

  Future<void> _apply(String id, SubscriptionImport plan) async {
    await profiles.replaceSaved(plan.profiles);
    final updated = DateTime.now();
    await _save([for (final item in subscriptions) item.id == id ? item.copyWith(lastUpdated: updated) : item]);
    subscriptionErrors.remove(id);
  }

  Future<void> delete(String id) => gate.run(() async {
    requireLoaded();
    final remaining = profiles.profiles
        .where((profile) => profile.subscriptionId != id)
        .toList();
    await profiles.replaceSaved(removeMissingDetours(remaining));
    await _save(subscriptions.where((item) => item.id != id).toList());
    await store.deleteSubscriptionUrl(id);
    subscriptionErrors.remove(id);
    pendingImports.remove(id);
    lastImports.remove(id);
  });

  Future<void> updateDue() async {
    final cutoff = DateTime.now().subtract(refreshInterval);
    for (final item in subscriptions) {
      if (isDisposed()) return;
      if (item.autoRefresh && (item.lastUpdated?.isBefore(cutoff) ?? true)) {
        await refresh(item.id, automatic: true);
      }
    }
  }

  void schedule() {
    if (isDisposed() ||
        subscriptionsLoadFailed ||
        !subscriptions.any((source) => source.autoRefresh)) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(const Duration(minutes: 15), (_) {
      unawaited(updateDue());
    });
  }

  Future<void> _save(List<ProfileSubscription> items) async {
    await store.saveSubscriptions(items);
    subscriptions = items;
    schedule();
    publish();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
