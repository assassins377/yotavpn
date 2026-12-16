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

  Future<void> add(String text) async {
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
  }

  Future<void> setAutoRefresh(String id, bool enabled) => gate.run(() async {
    requireLoaded();
    await _save([
      for (final item in subscriptions)
        item.id == id ? item.copyWith(autoRefresh: enabled) : item,
    ]);
  });

  Future<void> refresh(String id) async {
    await gate.ready();
    if (isDisposed() ||
        !subscriptions.any((item) => item.id == id) ||
        !updatingSubscriptions.add(id)) {
      return;
    }
    subscriptionErrors.remove(id);
    publish();
    try {
      requireLoaded();
      final url = await store.readSubscriptionUrl(id);
      if (url == null) {
        throw const SubscriptionException(
          'Ссылка подписки недоступна в защищённом хранилище.',
        );
      }
      final body = await fetch(subscriptionUri(url));
      await gate.run(() async {
        if (isDisposed() || !subscriptions.any((item) => item.id == id)) return;
        requireLoaded();
        final next = replaceSubscriptionProfiles(id, profiles.profiles, body);
        await profiles.replaceSaved(next);
        final updated = DateTime.now();
        await _save([
          for (final item in subscriptions)
            item.id == id ? item.copyWith(lastUpdated: updated) : item,
        ]);
      });
    } catch (error) {
      if (subscriptions.any((item) => item.id == id)) {
        subscriptionErrors[id] = error is SubscriptionException
            ? error.message
            : 'Не удалось обновить подписку.';
      }
    } finally {
      updatingSubscriptions.remove(id);
      publish();
    }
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
  });

  Future<void> updateDue() async {
    final cutoff = DateTime.now().subtract(refreshInterval);
    for (final item in subscriptions) {
      if (isDisposed()) return;
      if (item.autoRefresh && (item.lastUpdated?.isBefore(cutoff) ?? true)) {
        await refresh(item.id);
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
