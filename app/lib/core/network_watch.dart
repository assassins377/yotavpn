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
  bool _reading = false;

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
      _epoch++;
      _reading = false;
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

  Future<void> sample() async {
    if (_timer == null || _reading) return;
    final epoch = _epoch;
    final now = _clock();
    final gap =
        _previous != null &&
        now.difference(_previous!) >= const Duration(seconds: 15);
    _previous = now;
    _reading = true;
    String? next;
    try {
      next = await _read();
    } catch (_) {
      // Enumeration failure is not evidence that the network went down.
    } finally {
      if (_epoch == epoch) _reading = false;
    }
    if (_epoch != epoch) return;
    final changed =
        next != null && next.isNotEmpty && _last != null && next != _last;
    if (next != null) _last = next;
    if (changed || (gap && next != '')) onChange();
  }
}
