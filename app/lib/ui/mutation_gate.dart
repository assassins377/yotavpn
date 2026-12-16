/// Serializes profile, subscription and settings writes behind the latest load.
class MutationGate {
  MutationGate({required this.startLoad});

  /// Starts [AppState.load]. Called only when a mutation arrives before any load.
  final Future<void> Function() startLoad;

  Future<void>? loadFuture;
  Future<void>? initFuture;
  Future<void>? _queue;

  /// Waits for startup when it is running, otherwise for the newest load.
  Future<void> ready() async {
    await (initFuture ?? (loadFuture ??= startLoad()));
    final latest = loadFuture;
    if (latest != null) await latest;
  }

  /// Runs [action] after [ready], one mutation at a time.
  /// A failed action does not block the next one.
  Future<T> run<T>(Future<T> Function() action) {
    final task = (_queue ?? Future<void>.value()).then((_) async {
      await ready();
      return action();
    });
    _queue = task.then((_) {}, onError: (Object _) {});
    return task;
  }
}
