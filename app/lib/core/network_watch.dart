import 'dart:async';
import 'dart:io';

/// Detect address changes locally, without DNS or contacting an external host.
class NetworkWatch {
  NetworkWatch(
    this.onChange, {
    Future<String> Function()? read,
    DateTime Function()? clock,
  }) : _read = read ?? _addresses,
       _clock = clock ?? DateTime.now;

  final void Function() onChange;
  final Future<String> Function() _read;
  final DateTime Function() _clock;
  Timer? _timer;
  String? _last;
  DateTime? _previous;
  int _epoch = 0;
  Completer<String?>? _pending;

  static Future<String> _addresses() async {
    final interfaces = await NetworkInterface.list(includeLinkLocal: false);
    final keys = [
      for (final nic in interfaces)
        for (final address in nic.addresses) '${nic.index}/${address.address}',
    ]..sort();
    return keys.join(',');
  }

  void setEnabled(bool enabled) {
    if (enabled == (_timer != null)) return;
    if (!enabled) {
      _cancelSample();
      _timer?.cancel();
      _timer = null;
      _previous = null;
      _last = null;
      return;
    }
    _timer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(sample()),
    );
    unawaited(sample());
  }

  void _cancelSample() {
    _epoch++;
    final pending = _pending;
    if (pending != null && !pending.isCompleted) pending.complete(null);
    _pending = null;
  }

  /// A read started before suspend may still be pending. Refresh addresses
  /// before asking the host to probe, so one resume never requests both checks.
  Future<void> resume(void Function() onUnchanged) async {
    if (_timer == null) {
      onUnchanged();
      return;
    }
    _cancelSample();
    await sample(onUnchanged: onUnchanged);
  }

  Future<void> sample({void Function()? onUnchanged}) async {
    if (_timer == null || _pending != null) return;
    final epoch = _epoch;
    final now = _clock();
    final gap =
        _previous != null &&
        now.difference(_previous!) >= const Duration(seconds: 15);
    final pending = Completer<String?>();
    _pending = pending;
    final deadline = Timer(const Duration(seconds: 4), () {
      if (!pending.isCompleted) pending.complete(null);
    });
    String? next;
    try {
      // A stuck enumeration after suspend must not block all future samples.
      unawaited(
        _read().then<void>(
          (value) {
            if (!pending.isCompleted) pending.complete(value);
          },
          onError: (Object _) {
            if (!pending.isCompleted) pending.complete(null);
          },
        ),
      );
      next = await pending.future;
    } catch (_) {
      // Enumeration failure is not evidence that the network went down.
    } finally {
      deadline.cancel();
      if (_epoch == epoch) _pending = null;
    }
    if (_epoch != epoch) return;
    // A periodic read cancelled by resume must not consume the sleep gap.
    _previous = now;
    final changed =
        next != null && next.isNotEmpty && _last != null && next != _last;
    if (next != null) _last = next;
    if (changed || (gap && next != '')) {
      onChange();
    } else if (next != '') {
      onUnchanged?.call();
    }
  }
}
