import 'package:flutter/foundation.dart';

/// For display-only listeners. Producers continue recording data while hidden.
/// A single pending bit replaces any number of intermediate UI updates.
abstract class WindowNotifier extends ChangeNotifier {
  bool _visible = true;
  bool _pending = false;

  bool get windowVisible => _visible;

  void setWindowVisible(bool value) {
    if (_visible == value) return;
    _visible = value;
    if (value && _pending) {
      _pending = false;
      super.notifyListeners();
    }
  }

  @override
  void notifyListeners() {
    if (_visible) {
      super.notifyListeners();
    } else {
      _pending = true;
    }
  }
}
