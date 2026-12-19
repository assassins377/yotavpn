import 'route_catalog.dart';
import 'route_rule.dart';

class RoutePreview {
  const RoutePreview({
    required this.action,
    required this.ruleLabel,
    required this.reason,
    required this.priority,
    required this.mode,
    required this.confirmedByCore,
    this.limitation,
  });

  final RouteAction action;
  final String ruleLabel;
  final String reason;
  final int? priority;
  final RouteMode mode;

  /// Static preview never claims the running core made this choice.
  final bool confirmedByCore;
  final String? limitation;
}

RoutePreview previewRoute(
  String query, {
  required RouteMode mode,
  required RouteAction customDefault,
  required bool enableIpv6,
  required bool android,
  required bool tun,
  required List<RouteRule> rules,
  required bool ruDirect,
}) {
  final text = query.trim().toLowerCase();
  if (text.isEmpty) {
    return RoutePreview(
      action: _fallback(mode, customDefault),
      ruleLabel: 'Запрос пуст',
      reason: 'Введите домен или IP-адрес.',
      priority: null,
      mode: mode,
      confirmedByCore: false,
    );
  }
  final v4 = _looksIp4(text);
  final v6 = text.contains(':');
  if (v6 && !enableIpv6) {
    return RoutePreview(
      action: RouteAction.block,
      ruleLabel: 'Системное правило IPv6',
      reason: android
          ? 'На Android IPv6 забирается в туннель и отклоняется, пока поддержка выключена.'
          : tun
          ? 'В TUN на компьютере выключенное семейство отсекает strict_route. Это описание механизма, не замер ядра.'
          : 'В системном прокси приложение не обещает перехват IPv6 у программ, которые идут мимо прокси.',
      priority: null,
      mode: mode,
      confirmedByCore: false,
      limitation: 'Результат статический.',
    );
  }
  if (v4 != null && _isPrivate4(v4) || v6 && _isPrivate6(text)) {
    return const RoutePreview(
      action: RouteAction.direct,
      ruleLabel: 'Локальная сеть',
      reason: 'Частные адреса уходят напрямую раньше пользовательских правил, чтобы не зациклить маршрут.',
      priority: null,
      mode: RouteMode.legacy,
      confirmedByCore: false,
    ).copy(mode);
  }
  if (mode == RouteMode.all || mode == RouteMode.legacy) {
    if (mode == RouteMode.legacy && ruDirect && _ruName(text)) {
      return RoutePreview(
        action: RouteAction.direct,
        ruleLabel: 'Российские сайты',
        reason: 'Имя заканчивается на .ru, .su или .рф. Свои правила проверяются раньше этого списка. Совпадения внутри geoip и geosite этот просмотр не видит.',
        priority: categoryPriority(ruleSetRu),
        mode: mode,
        confirmedByCore: false,
        limitation: 'Внешняя база не раскрыта.',
      );
    }
    return RoutePreview(
      action: RouteAction.vpn,
      ruleLabel: 'Маршрут по умолчанию',
      reason: mode == RouteMode.all
          ? 'Режим «весь трафик через VPN». Свои правила в этом режиме в конфиг не попадают.'
          : 'Пока режим не переключён, остальной трафик идёт через VPN.',
      priority: null,
      mode: mode,
      confirmedByCore: false,
      limitation: _dnsNote(RouteAction.vpn, tun),
    );
  }
  final ordered = [...rules.where((rule) => rule.enabled)]
    ..sort((a, b) => a.priority != b.priority ? a.priority.compareTo(b.priority) : a.id.compareTo(b.id));
  for (final rule in ordered) {
    final hit = _matches(rule, text, v4 != null, v6);
    if (hit == null) continue;
    return RoutePreview(
      action: rule.action,
      ruleLabel: rule.name,
      reason: hit,
      priority: rule.priority,
      mode: mode,
      confirmedByCore: false,
      limitation: _limit(rule, tun),
    );
  }
  if (ruDirect && mode != RouteMode.all && _ruName(text)) {
    return RoutePreview(
      action: RouteAction.direct,
      ruleLabel: 'Российские сайты',
      reason: 'Имя заканчивается на .ru, .su или .рф. Свои правила проверяются раньше этого списка. Совпадения внутри geoip и geosite этот просмотр не видит.',
      priority: categoryPriority(ruleSetRu),
      mode: mode,
      confirmedByCore: false,
      limitation: 'Внешняя база не раскрыта.',
    );
  }
  final fallback = _fallback(mode, customDefault);
  final unresolved = _unresolved(ordered);
  return RoutePreview(
    action: fallback,
    ruleLabel: 'Маршрут по умолчанию',
    reason: 'Ни одно статически проверяемое правило не совпало. ${_fallbackReason(mode, customDefault)}',
    priority: null,
    mode: mode,
    confirmedByCore: false,
    limitation: unresolved ?? _dnsNote(fallback, tun),
  );
}

extension on RoutePreview {
  RoutePreview copy(RouteMode mode) => RoutePreview(
    action: action,
    ruleLabel: ruleLabel,
    reason: reason,
    priority: priority,
    mode: mode,
    confirmedByCore: confirmedByCore,
    limitation: limitation,
  );
}

RouteAction _fallback(RouteMode mode, RouteAction customDefault) => switch (mode) {
  RouteMode.selected => RouteAction.direct,
  RouteMode.custom => customDefault,
  _ => RouteAction.vpn,
};

String _fallbackReason(RouteMode mode, RouteAction customDefault) => switch (mode) {
  RouteMode.selected => 'В режиме «только выбранное» остаток идёт напрямую.',
  RouteMode.custom when customDefault == RouteAction.direct => 'Свой режим оставляет остаток напрямую.',
  RouteMode.custom when customDefault == RouteAction.block => 'Свой режим отклоняет остаток силами sing-box.',
  _ => 'Остаток идёт через VPN.',
};

String? _matches(RouteRule rule, String text, bool v4, bool v6) {
  switch (rule.condition) {
    case RouteCondition.domain:
      if (!v4 && !v6 && rule.values.contains(text)) return 'Точное имя совпало со списком правила.';
      return null;
    case RouteCondition.domainSuffix:
      if (!v4 && !v6 && rule.values.any((suffix) => domainMatchesSuffix(text, suffix))) {
        return 'Имя совпало с доменом или его поддоменом.';
      }
      return null;
    case RouteCondition.domainKeyword:
      if (!v4 && !v6 && rule.values.any(text.contains)) return 'В имени есть ключевое слово правила.';
      return null;
    case RouteCondition.ipv4:
      if (v4 && rule.values.contains(text)) return 'Адрес IPv4 совпал.';
      return null;
    case RouteCondition.ipv6:
      if (v6 && rule.values.contains(_compact6(text))) return 'Адрес IPv6 совпал.';
      return null;
    case RouteCondition.cidr:
      final cidr = v4 ? '$text/32' : v6 ? '${_compact6(text)}/128' : null;
      if (cidr == null) return null;
      final host = IpPrefix.parse(cidr);
      if (rule.values.any((value) => IpPrefix.parse(value).contains(host))) return 'Адрес входит в сеть правила.';
      return null;
    case RouteCondition.portRange:
    case RouteCondition.tcp:
    case RouteCondition.udp:
    case RouteCondition.androidPackage:
    case RouteCondition.windowsProcess:
    case RouteCondition.linuxProcess:
    case RouteCondition.ruleSet:
      return null;
  }
}

String? _unresolved(List<RouteRule> rules) {
  final kinds = <String>{};
  for (final rule in rules) {
    if (!rule.enabled) continue;
    switch (rule.condition) {
      case RouteCondition.portRange:
      case RouteCondition.tcp:
      case RouteCondition.udp:
        kinds.add('порта или протокола');
      case RouteCondition.androidPackage:
      case RouteCondition.windowsProcess:
      case RouteCondition.linuxProcess:
        kinds.add('приложения');
      case RouteCondition.ruleSet:
        kinds.add('внешней базы');
      default:
        break;
    }
  }
  if (kinds.isEmpty) return null;
  return 'Есть правила по ${kinds.join(', ')}. Они могут выбрать другой маршрут, но по одному адресу это не видно.';
}

String? _limit(RouteRule rule, bool tun) {
  if (rule.condition == RouteCondition.ruleSet) return 'Внешняя база не раскрыта.';
  if (!rule.condition.affectsDomainDns && rule.action == RouteAction.vpn) {
    return 'Имя для такого правила могло разрешиться обычным DNS. Просмотр этого не проверяет.';
  }
  if (!tun && rule.action == RouteAction.vpn) {
    return 'Системный прокси не обещает этот маршрут программам, которые его не используют.';
  }
  return 'Результат статический, ядро его не подтверждало.';
}

String? _dnsNote(RouteAction action, bool tun) {
  if (!tun) return 'В системном прокси DNS программ мимо прокси приложение не контролирует.';
  if (action == RouteAction.vpn) return 'Имена этого маршрута sing-box спрашивает через DNS профиля.';
  return 'Результат статический, ядро его не подтверждало.';
}

bool _ruName(String text) =>
    !text.contains(':') &&
    (domainMatchesSuffix(text, 'ru') || domainMatchesSuffix(text, 'su') || domainMatchesSuffix(text, 'xn--p1ai'));

String? _looksIp4(String text) {
  final parts = text.split('.');
  if (parts.length != 4) return null;
  final bytes = <int>[];
  for (final part in parts) {
    final number = int.tryParse(part);
    if (number == null || number < 0 || number > 255) return null;
    bytes.add(number);
  }
  return bytes.join('.');
}

bool _isPrivate4(String text) {
  final bytes = text.split('.').map(int.parse).toList();
  final a = bytes[0];
  final b = bytes[1];
  if (a == 10 || a == 127) return true;
  if (a == 172 && b >= 16 && b <= 31) return true;
  if (a == 192 && b == 168) return true;
  if (a == 169 && b == 254) return true;
  return a == 100 && b >= 64 && b <= 127;
}

bool _isPrivate6(String text) {
  final compact = _compact6(text);
  if (compact == null) return false;
  return compact == '::1' || compact.startsWith('fc') || compact.startsWith('fd') || compact.startsWith('fe80:');
}

String? _compact6(String text) {
  try {
    return normalizeConditionValue(RouteCondition.ipv6, text);
  } on FormatException {
    return null;
  }
}
