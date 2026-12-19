import 'dart:convert';

import 'route_catalog.dart';
import 'route_rule.dart';

const routeExchangeFormat = 'yotavpn-routes';
const routeExchangeVersion = 1;
const routeExchangeMaxBytes = 256 * 1024;

const _forbidden = {'password', 'uuid', 'obfspassword', 'token', 'subscription', 'secret', 'privatekey', 'publickey'};

class RouteDocument {
  const RouteDocument({
    required this.mode,
    required this.customDefault,
    required this.rules,
    required this.categories,
    required this.ruDirect,
  });

  final RouteMode mode;
  final RouteAction customDefault;
  final List<RouteRule> rules;
  final List<CategoryChoice> categories;
  final bool ruDirect;

  int get ruleCount => rules.length;
  int get enabledCategories => categories.where((choice) => choice.enabled).length;
}

class RouteExchangeException implements Exception {
  RouteExchangeException(this.message);
  final String message;
  @override
  String toString() => message;
}

String exportRoutes({
  required RouteMode mode,
  required RouteAction customDefault,
  required List<RouteRule> rules,
  required List<CategoryChoice> categories,
  required bool ruDirect,
}) {
  final document = <String, dynamic>{
    'format': routeExchangeFormat,
    'version': routeExchangeVersion,
    'routeMode': mode.name,
    'customDefault': customDefault.name,
    'ruDirect': ruDirect,
    'rules': [for (final rule in rules) rule.toJson()],
    'categories': [for (final choice in categories) choice.toJson()],
  };
  return const JsonEncoder.withIndent('  ').convert(document);
}

RouteDocument parseRouteDocument(String raw) {
  if (raw.length > routeExchangeMaxBytes) {
    throw RouteExchangeException('Файл правил больше 256 КиБ и не принят.');
  }
  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    throw RouteExchangeException('Файл правил не является JSON.');
  }
  if (decoded is! Map) {
    throw RouteExchangeException('Файл правил повреждён.');
  }
  final json = decoded.cast<String, dynamic>();
  _rejectSecrets(json);
  if (json['format'] != routeExchangeFormat) {
    throw RouteExchangeException('Это не файл правил YotaVPN.');
  }
  if (json['version'] != routeExchangeVersion) {
    throw RouteExchangeException('Версия файла правил не поддерживается.');
  }
  if (json.containsKey('routeMode') && RouteMode.values.asNameMap()[json['routeMode']] == null) {
    throw RouteExchangeException('В файле указан неизвестный режим.');
  }
  try {
    final migrated = migrateRouting(json);
    if (migrated.rules.length > routeRuleLimit) {
      throw const FormatException('В файле больше 5000 правил.');
    }
    return RouteDocument(
      mode: migrated.mode,
      customDefault: migrated.customDefault,
      rules: migrated.rules,
      categories: migrated.categories,
      ruDirect: migrated.ruDirect,
    );
  } on FormatException catch (error) {
    throw RouteExchangeException(error.message);
  }
}

void _rejectSecrets(Object? node) {
  if (node is Map) {
    for (final entry in node.entries) {
      if (_forbidden.contains(entry.key.toString().toLowerCase().replaceAll('_', ''))) {
        throw RouteExchangeException('Файл правил содержит запрещённое поле и отклонён.');
      }
      _rejectSecrets(entry.value);
    }
  } else if (node is List) {
    for (final item in node) {
      _rejectSecrets(item);
    }
  } else if (node is String && (node.contains('://') && node.contains('@') || node.startsWith('vless://') || node.startsWith('hy2://'))) {
    throw RouteExchangeException('Файл правил содержит ссылку и отклонён.');
  }
}

/// Names a reader can show before replacing or merging stored rules.
String describeRouteDocument(RouteDocument document) {
  final categoryNames = [
    for (final choice in document.categories)
      if (choice.enabled) categoryById(choice.id)?.title ?? choice.id,
  ];
  final categories = categoryNames.isEmpty ? 'категории не выбраны' : categoryNames.join(', ');
  return '${document.mode.label}. Правил: ${document.ruleCount}. $categories.';
}
