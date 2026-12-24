import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yotavpn/ui/settings_screen.dart';

// The Hysteria2 fields create horizontal Scrollables as they enter the
// viewport. Keep dragging the page even when its children change.
Finder get settingsScroll => find.descendant(
  of: find.byType(SettingsScreen),
  matching: find.byWidgetPredicate(
    (widget) => widget is Scrollable && widget.axisDirection == AxisDirection.down,
    description: 'vertical settings list',
  ),
);
