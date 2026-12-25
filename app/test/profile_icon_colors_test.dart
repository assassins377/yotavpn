import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart'
    show PhosphorIconsFill, PhosphorIconsRegular;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yotavpn/core/fake_core_service.dart';
import 'package:yotavpn/profiles/profile_store.dart';
import 'package:yotavpn/profiles/secret_store.dart';
import 'package:yotavpn/ui/app_state.dart';
import 'package:yotavpn/ui/app_theme.dart';
import 'package:yotavpn/ui/profiles_screen.dart';

import 'support.dart';

Widget _app(AppState s, Brightness brightness) => MaterialApp(
  theme: buildTheme(brightness),
  home: ListenableBuilder(
    listenable: s,
    builder: (_, _) => Scaffold(body: ProfilesScreen(state: s)),
  ),
);

Finder _tile(String name) => find.widgetWithText(ListTile, name);

/// Colour an icon is actually painted with: its own colour or the inherited icon theme.
Color? _painted(WidgetTester tester, Finder icon) {
  final widget = tester.widget<Icon>(icon);
  return widget.color ?? IconTheme.of(tester.element(icon)).color;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets(
      'selected profile radio and favourite star are highlighted (${brightness.name})',
      (tester) async {
        tester.view.physicalSize = const Size(900, 2400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final s = await tester.runAsync(() async {
          final s = newState(
            ProfileStore(secrets: MemorySecretStore()),
            core: FakeCoreService(delay: Duration.zero),
          );
          await s.init();
          await s.importText('$linkA\n$linkB\n$linkC');
          await s.select(s.profiles.firstWhere((p) => p.name == 'A').id);
          return s;
        }) as AppState;
        await tester.pumpWidget(_app(s, brightness));
        await tester.pumpAndSettle();

        final radioColor = selectedProfileColor(brightness);
        final starColor = favoriteStarColor(brightness);

        // Selected profile A: radio mark in the selection colour.
        final selectedRadio = find.descendant(
          of: _tile('A'),
          matching: find.byIcon(PhosphorIconsRegular.radioButton),
        );
        expect(selectedRadio, findsOneWidget);
        expect(tester.widget<Icon>(selectedRadio).color, radioColor);

        // Unselected profiles keep the plain circle in the default (grey) colour.
        for (final name in ['B', 'C']) {
          final circle = find.descendant(
            of: _tile(name),
            matching: find.byIcon(PhosphorIconsRegular.circle),
          );
          expect(circle, findsOneWidget);
          expect(tester.widget<Icon>(circle).color, isNull);
          expect(_painted(tester, circle), isNot(radioColor));
        }

        // Stars start as grey outlines.
        for (final name in ['A', 'B', 'C']) {
          final star = find.descendant(
            of: _tile(name),
            matching: find.byIcon(PhosphorIconsRegular.star),
          );
          expect(star, findsOneWidget);
          expect(tester.widget<Icon>(star).color, isNull);
          expect(_painted(tester, star), isNot(starColor));
        }

        // Favourite B: filled gold star; the others stay outlines.
        await tester.runAsync(
          () => s.updateProfile(
            s.profiles.firstWhere((p) => p.name == 'B').id,
            favorite: true,
          ),
        );
        await tester.pumpAndSettle();
        final favStar = find.descendant(
          of: _tile('B'),
          matching: find.byIcon(PhosphorIconsFill.star),
        );
        expect(favStar, findsOneWidget);
        expect(tester.widget<Icon>(favStar).color, starColor);
        expect(starColor, isNot(radioColor));
        for (final name in ['A', 'C']) {
          expect(
            find.descendant(
              of: _tile(name),
              matching: find.byIcon(PhosphorIconsRegular.star),
            ),
            findsOneWidget,
          );
        }

        // Selecting B moves the coloured radio mark to B.
        await tester.runAsync(
          () => s.select(s.profiles.firstWhere((p) => p.name == 'B').id),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Icon>(
                find.descendant(
                  of: _tile('B'),
                  matching: find.byIcon(PhosphorIconsRegular.radioButton),
                ),
              )
              .color,
          radioColor,
        );
        final circleA = find.descendant(
          of: _tile('A'),
          matching: find.byIcon(PhosphorIconsRegular.circle),
        );
        expect(circleA, findsOneWidget);
        expect(tester.widget<Icon>(circleA).color, isNull);

        // Un-favourite B: back to a grey outline.
        await tester.runAsync(
          () => s.updateProfile(
            s.profiles.firstWhere((p) => p.name == 'B').id,
            favorite: false,
          ),
        );
        await tester.pumpAndSettle();
        final starB = find.descendant(
          of: _tile('B'),
          matching: find.byIcon(PhosphorIconsRegular.star),
        );
        expect(starB, findsOneWidget);
        expect(tester.widget<Icon>(starB).color, isNull);
      },
    );
  }

  test('highlight colours keep at least 3:1 contrast against the screen background', () {
    double lum(Color c) => c.computeLuminance();
    double contrast(Color a, Color b) {
      final la = lum(a), lb = lum(b);
      final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
      return (hi + 0.05) / (lo + 0.05);
    }

    for (final brightness in [Brightness.light, Brightness.dark]) {
      final bg = buildTheme(brightness).scaffoldBackgroundColor;
      expect(
        contrast(selectedProfileColor(brightness), bg),
        greaterThanOrEqualTo(3),
        reason: 'radio ${brightness.name}',
      );
      expect(
        contrast(favoriteStarColor(brightness), bg),
        greaterThanOrEqualTo(3),
        reason: 'star ${brightness.name}',
      );
    }
  });
}
