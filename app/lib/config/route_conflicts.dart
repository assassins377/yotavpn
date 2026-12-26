import 'app_settings.dart';
import 'route_catalog.dart';
import 'route_rule.dart';

class RouteConflict {
  const RouteConflict({required this.ruleId, required this.message});

  /// Empty when the note is about the whole list rather than one rule.
  final String ruleId;
  final String message;
}

/// Reports problems in the saved list. Nothing is deleted.
List<RouteConflict> findRouteConflicts(List<RouteRule> rules) {
  final notes = <RouteConflict>[];
  final ordered = [...rules]..sort((a, b) {
    final byPriority = a.priority.compareTo(b.priority);
    return byPriority != 0 ? byPriority : a.id.compareTo(b.id);
  });
  for (final rule in rules) {
    notes.addAll(_invalid(rule));
  }
  for (var i = 0; i < ordered.length; i++) {
    for (var j = i + 1; j < ordered.length; j++) {
      final earlier = ordered[i];
      final later = ordered[j];
      if (!earlier.enabled || !later.enabled) continue;
      notes.addAll(_pair(earlier, later));
    }
  }
  notes.add(
    const RouteConflict(
      ruleId: '',
      message: categoryOverlapNote,
    ),
  );
  return notes;
}

final _privateNetworks = [
  '10.0.0.0/8',
  '172.16.0.0/12',
  '192.168.0.0/16',
  '127.0.0.0/8',
  '169.254.0.0/16',
  '100.64.0.0/10',
  'fc00::/7',
  'fe80::/10',
  '::1/128',
].map(IpPrefix.parse).toList(growable: false);

/// Warnings for rules a mandatory earlier rule will match first.
/// The saved rule is left as the user wrote it.
List<RouteConflict> findSystemShadows(
  AppSettings settings, {
  required bool android,
  required bool windowsTun,
}) {
  final notes = <RouteConflict>[];
  final exceptions = settings.directAppPaths.where(isWindowsExecutablePath).map((path) => path.toLowerCase()).toSet();
  final excluded = settings.androidSplit == AndroidSplit.exceptSelected;
  final included = settings.androidSplit == AndroidSplit.onlySelected;
  final hasDomainRule = settings.rules.any((rule) => rule.enabled && rule.condition.affectsDomainDns);
  final hasCategory = settings.ruDirect || settings.categories.any((choice) => choice.enabled);
  if (settings.routeMode.usesUserRules && hasDomainRule && hasCategory) {
    notes.add(
      const RouteConflict(
        ruleId: '',
        message: 'Свои правила домена проверяются раньше готовых списков. Большой номер приоритета этого не меняет.',
      ),
    );
  }
  for (final rule in settings.rules.where((rule) => rule.enabled)) {
    notes.addAll(_shadow(rule, settings, android: android, windowsTun: windowsTun, exceptions: exceptions, excluded: excluded, included: included));
  }
  return notes;
}

List<RouteConflict> _shadow(
  RouteRule rule,
  AppSettings settings, {
  required bool android,
  required bool windowsTun,
  required Set<String> exceptions,
  required bool excluded,
  required bool included,
}) {
  final notes = <RouteConflict>[];
  if (rule.condition == RouteCondition.androidPackage && rule.action == RouteAction.block) {
    notes.add(RouteConflict(ruleId: rule.id, message: 'Правило «${rule.name}» не заблокирует приложение: Android умеет только оставить его вне туннеля.'));
  }
  if (android && rule.condition == RouteCondition.androidPackage && rule.action == RouteAction.vpn && excluded && settings.effectiveAndroidPackages.isNotEmpty) {
    notes.add(RouteConflict(ruleId: rule.id, message: 'Правило «${rule.name}» не вернёт приложение в VPN: список исключений Android уже оставляет программы вне туннеля, а оба списка сразу платформа не принимает.'));
  }
  if (android && rule.condition == RouteCondition.androidPackage && rule.action == RouteAction.direct && included && settings.effectiveAndroidPackages.isNotEmpty) {
    notes.add(RouteConflict(ruleId: rule.id, message: 'Правило «${rule.name}» не исключит приложение: включён режим только выбранных приложений, а оба списка сразу Android не принимает.'));
  }
  if (!settings.enableIpv6 && (rule.condition == RouteCondition.ipv6 || _isIpv6Network(rule))) {
    notes.add(RouteConflict(
      ruleId: rule.id,
      message: 'Правило «${rule.name}» для IPv6 не сработает, пока поддержка IPv6 выключена. Семейство отсекается до ваших правил.',
    ));
  } else if (rule.action != RouteAction.direct) {
    final overlap = _privateOverlap(rule);
    if (overlap != null) {
      notes.add(RouteConflict(
        ruleId: rule.id,
        message: overlap == _PrivateOverlap.entire
            ? 'Правило «${rule.name}» не сработает для этих адресов: частные сети уходят напрямую раньше всех правил, чтобы VPN не зациклился.'
            : 'Часть адресов правила «${rule.name}» частная и уйдёт напрямую раньше. Остальные адреса правила сохраняются.',
      ));
    }
  }
  if (rule.condition == RouteCondition.portRange && rule.values.any((value) => _portCovers(value, 53))) {
    notes.add(RouteConflict(ruleId: rule.id, message: 'Правило «${rule.name}» не управляет портом 53: DNS перехватывается раньше, чтобы запросы не ушли мимо профиля.'));
  }
  if (settings.blockEncryptedDns && rule.condition == RouteCondition.portRange &&
      rule.action != RouteAction.block && rule.values.any((value) => _portCovers(value, 853))) {
    notes.add(RouteConflict(ruleId: rule.id, message: 'Порт 853 в правиле «${rule.name}» перекрыт блокировкой шифрованного DNS.'));
  }
  if (settings.blockQuic && (rule.condition == RouteCondition.udp || (rule.condition == RouteCondition.portRange && rule.values.any((value) => _portCovers(value, 443))))) {
    notes.add(RouteConflict(ruleId: rule.id, message: 'Правило «${rule.name}» не вернёт QUIC в туннель: протокол QUIC отклоняется раньше ваших правил.'));
  }
  if (windowsTun && rule.condition == RouteCondition.windowsProcess && rule.action != RouteAction.direct) {
    final shadowed = rule.values.where((path) => exceptions.contains(path.toLowerCase())).toList();
    if (shadowed.isNotEmpty) {
      notes.add(RouteConflict(ruleId: rule.id, message: 'Программа из правила «${rule.name}» уже стоит в исключениях Windows и уходит напрямую раньше этого правила.'));
    }
  }
  return notes;
}

enum _PrivateOverlap { entire, partial }

_PrivateOverlap? _privateOverlap(RouteRule rule) {
  if (rule.condition != RouteCondition.ipv4 && rule.condition != RouteCondition.ipv6 && rule.condition != RouteCondition.cidr) {
    return null;
  }
  var hit = false;
  var entire = true;
  for (final value in rule.values) {
    final IpPrefix prefix;
    try {
      prefix = switch (rule.condition) {
        RouteCondition.ipv4 => IpPrefix.parse('$value/32'),
        RouteCondition.ipv6 => IpPrefix.parse('$value/128'),
        _ => IpPrefix.parse(value),
      };
    } on FormatException {
      continue;
    }
    final covered = _privateNetworks.any((network) => network.contains(prefix));
    final overlaps = covered || _privateNetworks.any((network) => network.overlaps(prefix));
    if (overlaps) hit = true;
    if (!covered) entire = false;
  }
  if (!hit) return null;
  return entire ? _PrivateOverlap.entire : _PrivateOverlap.partial;
}

bool _isIpv6Network(RouteRule rule) {
  if (rule.condition != RouteCondition.cidr) return false;
  return rule.values.any((value) => value.contains(':'));
}

bool _portCovers(String value, int port) {
  final parts = value.split(':');
  if (parts.isEmpty || parts.length > 2) return false;
  final start = int.tryParse(parts[0]);
  final end = int.tryParse(parts.length == 2 ? parts[1] : parts[0]);
  if (start == null || end == null) return false;
  return port >= start && port <= end;
}

List<RouteConflict> _invalid(RouteRule rule) {
  try {
    for (final value in rule.values) {
      normalizeConditionValue(rule.condition, value);
    }
    if (rule.condition.needsValue && rule.values.isEmpty) {
      return [RouteConflict(ruleId: rule.id, message: 'В правиле «${rule.name}» нет значений.')];
    }
  } on FormatException catch (error) {
    return [RouteConflict(ruleId: rule.id, message: 'Правило «${rule.name}»: ${error.message}')];
  }
  return const [];
}

List<RouteConflict> _pair(RouteRule earlier, RouteRule later) {
  if (_sameMatch(earlier, later)) {
    if (earlier.action == later.action) {
      return [
        RouteConflict(
          ruleId: later.id,
          message: 'Правило «${later.name}» повторяет «${earlier.name}». Оба сохранены, в конфиг попадёт первое.',
        ),
      ];
    }
    return [
      RouteConflict(
        ruleId: later.id,
        message:
            'Правило «${later.name}» противоречит «${earlier.name}»: одно и то же условие, разные действия. Сработает более раннее.',
      ),
    ];
  }
  if (_earlierCovers(earlier, later)) {
    return [
      RouteConflict(
        ruleId: later.id,
        message:
            'Правило «${later.name}» перекрыто более ранним «${earlier.name}». Оно сохранится, но для совпавших адресов не сработает.',
      ),
    ];
  }
  if (earlier.condition == RouteCondition.cidr &&
      later.condition == RouteCondition.cidr &&
      earlier.action != later.action &&
      _cidrOverlap(earlier, later)) {
    return [
      RouteConflict(
        ruleId: later.id,
        message: 'Сети в «${earlier.name}» и «${later.name}» пересекаются, а действия разные.',
      ),
    ];
  }
  return const [];
}

bool _sameMatch(RouteRule a, RouteRule b) {
  if (a.condition != b.condition || a.values.length != b.values.length) return false;
  final left = [...a.values]..sort();
  final right = [...b.values]..sort();
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}

bool _earlierCovers(RouteRule earlier, RouteRule later) {
  if (earlier.condition == RouteCondition.domainSuffix &&
      (later.condition == RouteCondition.domain || later.condition == RouteCondition.domainSuffix)) {
    return later.values.every(
      (value) => earlier.values.any((suffix) => domainMatchesSuffix(value, suffix)),
    );
  }
  if (earlier.condition == RouteCondition.cidr &&
      (later.condition == RouteCondition.cidr ||
          later.condition == RouteCondition.ipv4 ||
          later.condition == RouteCondition.ipv6)) {
    return later.values.every((value) => earlier.values.any((cidr) => _contains(cidr, value, later.condition)));
  }
  return false;
}

bool _contains(String cidr, String value, RouteCondition later) {
  final network = IpPrefix.parse(cidr);
  if (later == RouteCondition.cidr) return network.contains(IpPrefix.parse(value));
  final host = later == RouteCondition.ipv4 ? '$value/32' : '$value/128';
  return network.contains(IpPrefix.parse(host));
}

bool _cidrOverlap(RouteRule a, RouteRule b) {
  for (final left in a.values) {
    for (final right in b.values) {
      if (IpPrefix.parse(left).overlaps(IpPrefix.parse(right))) return true;
    }
  }
  return false;
}
