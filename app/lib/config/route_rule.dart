import 'dart:math';

import 'platform_rules.dart';
import 'route_catalog.dart';

/// How traffic that matched no user rule leaves the core.
///
/// [legacy] keeps the generator behaviour from before this stage.
/// The four modes the user picks are [all], [selected], [exclusions] and [custom].
enum RouteMode {
  legacy,
  all,
  selected,
  exclusions,
  custom;

  String get label => switch (this) {
    RouteMode.legacy => 'Как раньше',
    RouteMode.all => 'Весь трафик через VPN',
    RouteMode.selected => 'Только выбранное через VPN',
    RouteMode.exclusions => 'VPN с исключениями',
    RouteMode.custom => 'Свои правила',
  };

  bool get defaultIsDirect => this == RouteMode.selected;

  bool get usesUserRules =>
      this == RouteMode.selected || this == RouteMode.exclusions || this == RouteMode.custom;
}

enum RouteAction {
  vpn,
  direct,
  block;

  String get label => switch (this) {
    RouteAction.vpn => 'Через VPN',
    RouteAction.direct => 'Напрямую',
    RouteAction.block => 'Блокировать',
  };
}

enum RouteCondition {
  domain,
  domainSuffix,
  domainKeyword,
  ipv4,
  ipv6,
  cidr,
  portRange,
  tcp,
  udp,
  androidPackage,
  windowsProcess,
  linuxProcess,
  ruleSet;

  String get label => switch (this) {
    RouteCondition.domain => 'Точный домен',
    RouteCondition.domainSuffix => 'Домен и поддомены',
    RouteCondition.domainKeyword => 'Ключевое слово домена',
    RouteCondition.ipv4 => 'Адрес IPv4',
    RouteCondition.ipv6 => 'Адрес IPv6',
    RouteCondition.cidr => 'Сеть CIDR',
    RouteCondition.portRange => 'Диапазон портов',
    RouteCondition.tcp => 'Протокол TCP',
    RouteCondition.udp => 'Протокол UDP',
    RouteCondition.androidPackage => 'Приложение Android',
    RouteCondition.windowsProcess => 'Программа Windows',
    RouteCondition.linuxProcess => 'Программа Linux',
    RouteCondition.ruleSet => 'Готовый список',
  };

  bool get needsValue => switch (this) {
    RouteCondition.tcp || RouteCondition.udp => false,
    _ => true,
  };

  bool get affectsDomainDns => switch (this) {
    RouteCondition.domain ||
    RouteCondition.domainSuffix ||
    RouteCondition.domainKeyword ||
    RouteCondition.ruleSet => true,
    _ => false,
  };
}

const routeRuleLimit = 5000;
const routeValueLimit = 500;

const directDefaultWarning =
    'В этом режиме всё, что не попало в правила, идёт напрямую, мимо VPN.';

const blockDefaultWarning =
    'Остальной трафик sing-box отклоняет, только пока туннель запущен. '
    'Частные адреса и DNS по-прежнему обрабатываются системными правилами и этим режимом не перекрываются. '
    'Без отдельного Kill Switch после остановки программы система может выйти в сеть напрямую.';

final _idPattern = RegExp(r'^[0-9a-f]{16,32}$');

String newRouteRuleId([Random? random]) {
  final source = random ?? Random.secure();
  final bytes = List<int>.generate(8, (_) => source.nextInt(256));
  return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}

class RouteRule {
  const RouteRule({
    required this.id,
    required this.name,
    required this.enabled,
    required this.condition,
    required this.values,
    required this.action,
    required this.priority,
    this.description = '',
  });

  final String id;
  final String name;
  final bool enabled;
  final RouteCondition condition;
  final List<String> values;
  final RouteAction action;
  final int priority;
  final String description;

  RouteRule copyWith({
    String? name,
    bool? enabled,
    RouteCondition? condition,
    List<String>? values,
    RouteAction? action,
    int? priority,
    String? description,
  }) => RouteRule(
    id: id,
    name: name ?? this.name,
    enabled: enabled ?? this.enabled,
    condition: condition ?? this.condition,
    values: values ?? this.values,
    action: action ?? this.action,
    priority: priority ?? this.priority,
    description: description ?? this.description,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'enabled': enabled,
    'condition': condition.name,
    'values': values,
    'action': action.name,
    'priority': priority,
    if (description.isNotEmpty) 'description': description,
  };

  static RouteRule parse(Map<String, dynamic> json) {
    final id = json['id'];
    if (id is! String || !_idPattern.hasMatch(id)) {
      throw const FormatException('У правила нет устойчивого идентификатора.');
    }
    final name = json['name'];
    if (name is! String || name.trim().isEmpty || name.trim().length > 80) {
      throw const FormatException('Название правила должно быть от 1 до 80 символов.');
    }
    final condition = RouteCondition.values.asNameMap()[json['condition']];
    final action = RouteAction.values.asNameMap()[json['action']];
    if (condition == null || action == null) {
      throw const FormatException('Тип условия или действие правила неизвестны.');
    }
    final priority = json['priority'];
    if (priority is! int || priority < 0 || priority > 1000000) {
      throw const FormatException('Приоритет правила должен быть числом от 0 до 1000000.');
    }
    final description = json['description'] ?? '';
    if (description is! String || description.length > 200) {
      throw const FormatException('Описание правила длиннее 200 символов.');
    }
    if (json['enabled'] is! bool) {
      throw const FormatException('У правила не указано, включено ли оно.');
    }
    final rawValues = json['values'];
    if (rawValues is! List || rawValues.length > routeValueLimit) {
      throw const FormatException('Список значений правила пуст или слишком длинный.');
    }
    if (!condition.needsValue && rawValues.isNotEmpty) {
      throw FormatException('Для условия «${condition.label}» значения не задаются.');
    }
    if (condition.needsValue && rawValues.isEmpty) {
      throw FormatException('Укажите значение для условия «${condition.label}».');
    }
    final values = <String>[];
    final seen = <String>{};
    for (final raw in rawValues) {
      if (raw is! String) {
        throw const FormatException('Значение правила должно быть строкой.');
      }
      final value = normalizeConditionValue(condition, raw);
      if (!seen.add(value)) continue;
      values.add(value);
    }
    return RouteRule(
      id: id,
      name: name.trim(),
      enabled: json['enabled'] as bool,
      condition: condition,
      values: List.unmodifiable(values),
      action: action,
      priority: priority,
      description: description.trim(),
    );
  }
}

class CategoryChoice {
  const CategoryChoice({
    required this.id,
    required this.enabled,
    required this.action,
  });

  final String id;
  final bool enabled;
  final RouteAction action;

  Map<String, dynamic> toJson() => {
    'id': id,
    'enabled': enabled,
    'action': action.name,
  };

  static CategoryChoice parse(Map<String, dynamic> json) {
    final id = json['id'];
    if (id is! String || categoryById(id) == null || id == ruleSetRu) {
      throw const FormatException('Неизвестная категория списка. Российские сайты задаются отдельным переключателем.');
    }
    final action = RouteAction.values.asNameMap()[json['action']];
    if (action == null || json['enabled'] is! bool) {
      throw const FormatException('У категории не указаны действие и состояние.');
    }
    return CategoryChoice(id: id, enabled: json['enabled'] as bool, action: action);
  }
}

class MigratedRouting {
  const MigratedRouting({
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
}

/// Reads routing fields from a settings document.
///
/// A missing `routeMode` is inferred once. A second read of the saved document
/// sees the key and does not invent another copy of the same choice.
MigratedRouting migrateRouting(Map<String, dynamic> json) {
  final rules = _parseRuleList(json['rules']);
  final categories = _parseCategoryList(json['categories']);
  final ruDirect = json['ruDirect'] as bool? ?? false;
  final custom = RouteAction.values.asNameMap()[json['customDefault']] ?? RouteAction.vpn;
  if (json.containsKey('customDefault') && RouteAction.values.asNameMap()[json['customDefault']] == null) {
    throw const FormatException('Неизвестное действие маршрута по умолчанию.');
  }
  final RouteMode mode;
  if (!json.containsKey('routeMode')) {
    final apps = json['directAppPaths'] is List && (json['directAppPaths'] as List).isNotEmpty;
    final except = json['androidSplit'] == 'exceptSelected' &&
        json['androidPackages'] is List &&
        (json['androidPackages'] as List).isNotEmpty;
    mode = (ruDirect || apps || except) ? RouteMode.exclusions : RouteMode.all;
  } else {
    final parsed = RouteMode.values.asNameMap()[json['routeMode']];
    if (parsed == null) {
      throw const FormatException('Неизвестный режим маршрутизации.');
    }
    mode = parsed;
  }
  return MigratedRouting(
    mode: mode,
    customDefault: custom,
    rules: rules,
    categories: categories,
    ruDirect: ruDirect,
  );
}

List<RouteRule> _parseRuleList(Object? raw) {
  if (raw == null) return const [];
  if (raw is! List) throw const FormatException('Список правил повреждён.');
  if (raw.length > routeRuleLimit) {
    throw const FormatException('В настройках больше 5000 правил.');
  }
  final rules = <RouteRule>[];
  final ids = <String>{};
  for (final item in raw) {
    if (item is! Map) throw const FormatException('Запись правила повреждена.');
    final rule = RouteRule.parse(item.cast<String, dynamic>());
    if (!ids.add(rule.id)) {
      throw const FormatException('Два правила используют один идентификатор.');
    }
    rules.add(rule);
  }
  return List.unmodifiable(rules);
}

List<CategoryChoice> _parseCategoryList(Object? raw) {
  if (raw == null) return const [];
  if (raw is! List) throw const FormatException('Список категорий повреждён.');
  final choices = <CategoryChoice>[];
  final ids = <String>{};
  for (final item in raw) {
    if (item is! Map) throw const FormatException('Запись категории повреждена.');
    final choice = CategoryChoice.parse(item.cast<String, dynamic>());
    if (!ids.add(choice.id)) {
      throw const FormatException('Категория повторяется.');
    }
    choices.add(choice);
  }
  return List.unmodifiable(choices);
}

String normalizeConditionValue(RouteCondition condition, String raw) {
  final value = raw.trim();
  switch (condition) {
    case RouteCondition.domain:
    case RouteCondition.domainSuffix:
      return _domain(value, suffix: condition == RouteCondition.domainSuffix);
    case RouteCondition.domainKeyword:
      return _keyword(value);
    case RouteCondition.ipv4:
      final parsed = _ipv4(value);
      if (parsed == null) throw FormatException('«$value» не является адресом IPv4.');
      return parsed;
    case RouteCondition.ipv6:
      final parsed = _ipv6(value);
      if (parsed == null) throw FormatException('«$value» не является адресом IPv6.');
      return parsed;
    case RouteCondition.cidr:
      return _cidr(value);
    case RouteCondition.portRange:
      return _ports(value);
    case RouteCondition.tcp:
    case RouteCondition.udp:
      throw const FormatException('Для TCP и UDP значение не указывается.');
    case RouteCondition.androidPackage:
      if (!isAndroidPackageName(value)) {
        throw FormatException('«$value» не похоже на имя пакета Android.');
      }
      return value;
    case RouteCondition.windowsProcess:
      if (!isWindowsExecutablePath(value)) {
        throw FormatException('«$value» не является абсолютным путём к файлу .exe.');
      }
      return value;
    case RouteCondition.linuxProcess:
      if (!isLinuxExecutablePath(value)) {
        throw FormatException('«$value» не является абсолютным путём Linux.');
      }
      return value;
    case RouteCondition.ruleSet:
      if (categoryById(value) == null || value == ruleSetRu) {
        throw const FormatException('В правиле можно указать только известный готовый список.');
      }
      return value;
  }
}

String _domain(String value, {required bool suffix}) {
  var text = value.trim().toLowerCase();
  while (text.startsWith('.')) {
    text = text.substring(1);
  }
  while (text.endsWith('.')) {
    text = text.substring(0, text.length - 1);
  }
  if (text.isEmpty || text.length > 253 || text.contains('/') || text.contains(' ') || text.contains(':')) {
    throw FormatException('«$value» не является доменным именем.');
  }
  final host = Uri.tryParse('http://$text')?.host;
  if (host == null || host.isEmpty || host.contains('..') || host.startsWith('-') || host.endsWith('-')) {
    throw FormatException('«$value» не является доменным именем.');
  }
  if (_ipv4(host) != null || host.contains(':')) {
    throw FormatException('«$value» — это адрес, для него есть отдельное условие.');
  }
  final labels = host.split('.');
  if (labels.any((label) => label.isEmpty || label.length > 63)) {
    throw FormatException('«$value» не является доменным именем.');
  }
  if (!suffix && labels.length < 2) {
    throw FormatException('«$value» не является доменным именем.');
  }
  return host;
}

String _keyword(String value) {
  final text = value.trim().toLowerCase();
  if (text.isEmpty || text.length > 64 || RegExp(r'[\s/\\:*]').hasMatch(text)) {
    throw FormatException('Ключевое слово «$value» не подходит.');
  }
  return text;
}

String _ports(String value) {
  final match = RegExp(r'^(\d{1,5})(?::(\d{1,5}))?$').firstMatch(value.trim());
  if (match == null) throw FormatException('Диапазон портов «$value» не распознан.');
  final start = int.parse(match.group(1)!);
  final end = int.parse(match.group(2) ?? match.group(1)!);
  if (start < 1 || end > 65535 || start > end) {
    throw FormatException('Порты «$value» должны быть от 1 до 65535.');
  }
  return start == end ? '$start' : '$start:$end';
}

String? _ipv4(String value) {
  final parts = value.split('.');
  if (parts.length != 4) return null;
  final bytes = <int>[];
  for (final part in parts) {
    if (!RegExp(r'^\d{1,3}$').hasMatch(part)) return null;
    final number = int.parse(part);
    if (number > 255) return null;
    bytes.add(number);
  }
  return bytes.join('.');
}

String? _ipv6(String value) {
  final text = value.trim().toLowerCase();
  if (text.contains('%') || text.contains('.')) return null;
  final halves = text.split('::');
  if (halves.length > 2) return null;
  List<int> parseSide(String side) {
    if (side.isEmpty) return const [];
    final groups = side.split(':');
    if (groups.any((group) => !RegExp(r'^[0-9a-f]{1,4}$').hasMatch(group))) {
      throw FormatException('«$value» не является адресом IPv6.');
    }
    return groups.map((group) => int.parse(group, radix: 16)).toList();
  }

  try {
    final head = parseSide(halves.first);
    final tail = halves.length == 2 ? parseSide(halves[1]) : const <int>[];
    if (halves.length == 1 && head.length != 8) return null;
    if (halves.length == 2 && head.length + tail.length >= 8) return null;
    final missing = 8 - head.length - tail.length;
    final groups = [...head, ...List<int>.filled(missing < 0 ? 0 : missing, 0), ...tail];
    if (groups.length != 8) return null;
    return groups.map((group) => group.toRadixString(16)).join(':');
  } on FormatException {
    return null;
  }
}

String _cidr(String value) {
  final pieces = value.trim().split('/');
  if (pieces.length != 2) throw FormatException('«$value» не является сетью CIDR.');
  final prefix = int.tryParse(pieces[1]);
  final v4 = _ipv4(pieces[0]);
  if (v4 != null) {
    if (prefix == null || prefix < 0 || prefix > 32) {
      throw FormatException('Префикс IPv4 в «$value» должен быть от 0 до 32.');
    }
    return '$v4/$prefix';
  }
  final v6 = _ipv6(pieces[0]);
  if (v6 == null || prefix == null || prefix < 0 || prefix > 128) {
    throw FormatException('«$value» не является сетью CIDR.');
  }
  return '$v6/$prefix';
}

/// Bytes of an address and its prefix length, for overlap checks.
class IpPrefix {
  IpPrefix(this.bytes, this.prefix);

  final List<int> bytes;
  final int prefix;

  static IpPrefix parse(String cidr) {
    final pieces = cidr.split('/');
    if (pieces.length != 2) {
      throw FormatException('«$cidr» не является сетью CIDR.');
    }
    final prefix = int.tryParse(pieces[1]);
    final v4 = _ipv4(pieces[0]);
    if (v4 != null) {
      if (prefix == null || prefix < 0 || prefix > 32) {
        throw FormatException('Префикс IPv4 в «$cidr» должен быть от 0 до 32.');
      }
      return IpPrefix(v4.split('.').map(int.parse).toList(), prefix);
    }
    final v6 = _ipv6(pieces[0]);
    if (v6 == null || prefix == null || prefix < 0 || prefix > 128) {
      throw FormatException('«$cidr» не является сетью CIDR.');
    }
    final bytes = <int>[];
    for (final group in v6.split(':')) {
      final value = int.parse(group, radix: 16);
      bytes..add(value >> 8)..add(value & 0xff);
    }
    return IpPrefix(bytes, prefix);
  }

  bool overlaps(IpPrefix other) {
    if (bytes.length != other.bytes.length) return false;
    final bits = prefix < other.prefix ? prefix : other.prefix;
    var left = bits;
    for (var i = 0; i < bytes.length && left > 0; i++) {
      final take = left >= 8 ? 8 : left;
      final mask = take == 8 ? 0xff : (0xff << (8 - take)) & 0xff;
      if ((bytes[i] & mask) != (other.bytes[i] & mask)) return false;
      left -= take;
    }
    return true;
  }

  bool contains(IpPrefix other) => prefix <= other.prefix && overlaps(other);
}

bool domainMatchesSuffix(String host, String suffix) =>
    host == suffix || host.endsWith('.$suffix');

/// The mode a settings screen shows. [RouteMode.legacy] stays stored until the user picks one.
RouteMode displayedRouteMode({
  required RouteMode mode,
  required bool ruDirect,
  required bool hasDirectApps,
  required bool androidExcept,
}) {
  if (mode != RouteMode.legacy) return mode;
  if (ruDirect || hasDirectApps || androidExcept) return RouteMode.exclusions;
  return RouteMode.all;
}

/// Conditions the editor may offer. Hidden ones are not presented as working.
List<RouteCondition> editableConditions({
  required bool android,
  required bool windowsTun,
  required bool linuxTun,
}) => [
  RouteCondition.domain,
  RouteCondition.domainSuffix,
  RouteCondition.domainKeyword,
  RouteCondition.ipv4,
  RouteCondition.ipv6,
  RouteCondition.cidr,
  RouteCondition.portRange,
  RouteCondition.tcp,
  RouteCondition.udp,
  if (android) RouteCondition.androidPackage,
  if (windowsTun) RouteCondition.windowsProcess,
  if (linuxTun) RouteCondition.linuxProcess,
  RouteCondition.ruleSet,
];
