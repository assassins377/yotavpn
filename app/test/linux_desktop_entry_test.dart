import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Parses `set(NAME "value")` from the Linux top-level CMakeLists.txt.
String _cmakeVar(String cmake, String name) {
  final m = RegExp('set\\($name\\s+"([^"]+)"\\)').firstMatch(cmake);
  expect(m, isNotNull, reason: '$name not found in linux/CMakeLists.txt');
  return m!.group(1)!;
}

/// Parses the [Desktop Entry] group of a .desktop file.
Map<String, String> _desktopEntry(String text) {
  final result = <String, String>{};
  var inEntry = false;
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('[')) {
      inEntry = line == '[Desktop Entry]';
      continue;
    }
    if (!inEntry) continue;
    final i = line.indexOf('=');
    if (i > 0) result[line.substring(0, i).trim()] = line.substring(i + 1).trim();
  }
  return result;
}

void main() {
  // Tests run with the package root (app/) as the working directory.
  final cmakeFile = File('linux/CMakeLists.txt');

  test('Linux .desktop template matches APPLICATION_ID, BINARY_NAME and icons', () {
    expect(cmakeFile.existsSync(), isTrue);
    final cmake = cmakeFile.readAsStringSync();
    final appId = _cmakeVar(cmake, 'APPLICATION_ID');
    final binary = _cmakeVar(cmake, 'BINARY_NAME');

    // The static file is replaced by a template configured by CMake.
    expect(
      File('linux/$appId.desktop').existsSync(),
      isFalse,
      reason: 'linux/$appId.desktop must be generated from the .desktop.in template',
    );
    final desktop = File('linux/$appId.desktop.in');
    expect(desktop.existsSync(), isTrue, reason: '${desktop.path} is missing');
    final entry = _desktopEntry(desktop.readAsStringSync());

    expect(entry['Type'], 'Application');
    expect(entry['Name'], isNotEmpty);
    // Exec is filled in by configure_file with the absolute installed binary path.
    expect(entry['Exec'], '@YOTAVPN_DESKTOP_EXEC@');
    expect(entry['Icon'], appId);
    expect(entry['StartupWMClass'], appId);
    expect(entry['Terminal'], 'false');
    expect(entry['Categories']!.split(';'), contains('Network'));

    // The binary is installed into <prefix> itself (Flutter bundle layout), so
    // Exec must point at <prefix>/<BINARY_NAME> rather than a PATH lookup.
    final normalized = cmake.replaceAll(RegExp(r'\s+'), ' ');
    expect(normalized, contains('install(TARGETS \${BINARY_NAME} RUNTIME DESTINATION "\${CMAKE_INSTALL_PREFIX}"'));
    expect(binary, 'yotavpn');

    // Every hicolor size ships an icon named after the Icon= key.
    final sizes = Directory('linux/icons/hicolor').listSync().whereType<Directory>().toList();
    expect(sizes, isNotEmpty);
    for (final dir in sizes) {
      expect(File('${dir.path}/apps/${entry['Icon']}.png').existsSync(), isTrue, reason: 'missing icon in ${dir.path}');
    }
  });

  test('Linux CMake generates the .desktop entry with Exec=<prefix>/<binary> and installs it', () {
    final cmake = cmakeFile.readAsStringSync();
    final normalized = cmake.replaceAll(RegExp(r'\s+'), ' ');
    expect(
      normalized,
      contains(
        'install(DIRECTORY "\${CMAKE_CURRENT_SOURCE_DIR}/icons/hicolor" '
        'DESTINATION "\${CMAKE_INSTALL_PREFIX}/share/icons"',
      ),
    );
    expect(normalized, contains('set(YOTAVPN_DESKTOP_EXEC "\${CMAKE_INSTALL_PREFIX}/\${BINARY_NAME}")'));
    expect(
      normalized,
      contains(
        'configure_file("\${CMAKE_CURRENT_SOURCE_DIR}/\${APPLICATION_ID}.desktop.in" '
        '"\${CMAKE_CURRENT_BINARY_DIR}/\${APPLICATION_ID}.desktop" @ONLY)',
      ),
    );
    expect(
      normalized,
      contains(
        'install(FILES "\${CMAKE_CURRENT_BINARY_DIR}/\${APPLICATION_ID}.desktop" '
        'DESTINATION "\${CMAKE_INSTALL_PREFIX}/share/applications"',
      ),
    );
    // The old static file must not be installed any more.
    expect(normalized, isNot(contains('install(FILES "\${CMAKE_CURRENT_SOURCE_DIR}/\${APPLICATION_ID}.desktop"')));
    // Paths with spaces are quoted for the Exec key.
    expect(normalized, contains('set(YOTAVPN_DESKTOP_EXEC "\\"\${YOTAVPN_DESKTOP_EXEC}\\"")'));
  });
}
