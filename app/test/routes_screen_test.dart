import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yotavpn/core/core_diagnostics.dart';
import 'package:yotavpn/core/routed_connection.dart';
import 'package:yotavpn/ui/routes_screen.dart';
import 'package:yotavpn/ui/running_apps_dialog.dart';

const gamePath = r'C:\Games\Warface\Game.exe';
const browserPath = r'C:\Apps\Browser\Browser.exe';

final _game = {
  'id': 'game',
  'start': '2026-01-01T12:00:00Z',
  'metadata': {'processPath': gamePath, 'network': 'udp', 'destinationIP': '2001:db8::1', 'destinationPort': '64000'},
  'chains': ['direct'],
  'rule': 'process_path_regex=example => route(direct)',
};

final _browser = {
  'id': 'browser',
  'start': '2026-01-01T12:00:01Z',
  'metadata': {'processPath': browserPath, 'network': 'tcp', 'host': 'example.test', 'destinationPort': 443},
  'chains': ['hop-1', 'proxy'],
  'rule': 'final',
};

List<RoutedConnection> _snapshot(List<Object?> rows) =>
    RoutedConnection.decodeSnapshot(jsonEncode({'connections': rows}));

class _Diagnostics extends CoreDiagnostics {
  _Diagnostics() : super(port: 12345, secret: 'test');

  var rows = <Object?>[_game, _browser];
  var fail = false;
  var calls = 0;

  @override
  Future<List<RoutedConnection>> connections() async {
    calls++;
    if (fail) throw StateError('test failure');
    return _snapshot(rows);
  }
}

void main() {
  test('connection decoder keeps route selection and tolerates missing metadata', () {
    final rows = _snapshot([
      _game,
      _browser,
      {
        'id': 'unknown',
        'metadata': {'network': 'udp'},
      },
      {'id': 'invalid'},
    ]);

    expect(rows.map((row) => row.outbound), ['direct', 'proxy', '']);
    expect(rows.first.processName, 'Game.exe');
    expect(rows.first.destination, '[2001:db8::1]:64000');
    expect(rows[1].destination, 'example.test:443');
    expect(rows.last.processName, isEmpty);
    expect(RoutedConnection.decodeSnapshot('{"connections":null}'), isEmpty);
    expect(() => RoutedConnection.decodeSnapshot('{"connections":false}'), throwsFormatException);
  });

  testWidgets('routes retain observed connections and recover after a polling error', (tester) async {
    final diagnostics = _Diagnostics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: RoutesScreen(diagnostics: diagnostics)),
      ),
    );
    await tester.pump();
    expect(find.text('UDP · Напрямую · [2001:db8::1]:64000'), findsOneWidget);
    expect(find.text('TCP · Через VPN · example.test:443'), findsOneWidget);

    diagnostics.rows = [_browser];
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.tap(find.text('Game.exe'));
    await tester.pumpAndSettle();
    expect(find.text('Завершено'), findsOneWidget);
    expect(find.text('Исключение приложения'), findsOneWidget);

    diagnostics.fail = true;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Маршруты не обновляются. Повторяем запрос…'), findsOneWidget);
    expect(find.text('Game.exe'), findsOneWidget);
    diagnostics.fail = false;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Маршруты не обновляются. Повторяем запрос…'), findsNothing);

    await tester.enterText(find.byType(TextField), 'browse');
    await tester.pump();
    expect(find.text('Game.exe'), findsNothing);
    expect(find.text('Browser.exe'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    final calls = diagnostics.calls;
    await tester.pump(const Duration(seconds: 2));
    expect(diagnostics.calls, calls);
  });

  testWidgets('picker filters duplicates, keeps the full executable path and returns the selection', (tester) async {
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await showDialog<String>(
                  context: context,
                  builder: (context) => RunningAppsDialog(
                    selected: [browserPath.toUpperCase()],
                    loadPaths: () async => [
                      gamePath,
                      gamePath.toUpperCase(),
                      browserPath,
                      'relative.exe',
                      r'C:\test.dll',
                    ],
                  ),
                );
              },
              child: const Text('Выбрать'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Выбрать'));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsOneWidget);
    expect(find.text('Game.exe'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'warface');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Game.exe'));
    await tester.pumpAndSettle();
    expect(selected, gamePath);
  });
}
