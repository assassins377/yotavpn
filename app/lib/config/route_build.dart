import 'dart:convert';

import 'app_settings.dart';
import 'config_exception.dart';
import 'route_catalog.dart';
import 'route_rule.dart';

/// Route, DNS and the TUN inbound after user rules have been applied.
class BuiltRoute {
  const BuiltRoute({
    required this.route,
    required this.dns,
    required this.inbound,
    this.httpClients,
  });

  final Map<String, dynamic> route;
  final Map<String, dynamic> dns;
  final Map<String, dynamic> inbound;
  final List<Map<String, dynamic>>? httpClients;
}

/// Rule-sets the current settings actually need. Mode `all` needs none.
List<RuleSetSource> requiredRuleSets(AppSettings settings) {
  if (settings.routeMode == RouteMode.all) return const [];
  if (settings.routeMode == RouteMode.legacy) {
    final ru = categoryById(ruleSetRu);
    return settings.ruDirect && ru != null ? ru.sets : const [];
  }
  final sets = <RuleSetSource>[];
  final seen = <String>{};
  void addAll(List<RuleSetSource> sources) {
    for (final source in sources) {
      if (seen.add(source.tag)) sets.add(source);
    }
  }

  if (settings.ruDirect) addAll(categoryById(ruleSetRu)?.sets ?? const []);
  for (final choice in settings.categories) {
    if (!choice.enabled) continue;
    addAll(categoryById(choice.id)?.sets ?? const []);
  }
  for (final rule in settings.rules) {
    if (!rule.enabled || rule.condition != RouteCondition.ruleSet) continue;
    for (final id in rule.values) {
      addAll(categoryById(id)?.sets ?? const []);
    }
  }
  sets.sort((a, b) => a.tag.compareTo(b.tag));
  return sets;
}

bool isRuleSetFilePath(String path) {
  if (path.length < 5 || path.length > 4096) return false;
  if (path.contains('..') || path.contains('\n') || path.contains('\r') || path.contains('\x00')) return false;
  if (!path.toLowerCase().endsWith('.srs')) return false;
  if (RegExp(r'^(?:[A-Za-z]:\\|\\\\[^\\]+\\[^\\]+\\)').hasMatch(path)) return true;
  return path.startsWith('/');
}

/// Sing-box rules for every mode except [RouteMode.legacy].
BuiltRoute buildUserRouting({
  required AppSettings settings,
  required bool android,
  required bool windows,
  required bool linux,
  required Map<String, dynamic> inbound,
  required Map<String, String> ruleSetFiles,
  required bool localRuleSets,
}) {
  final tun = android || settings.mode == ConnectionMode.tun;
  final placed = <_Placed>[];
  if (settings.routeMode.usesUserRules) {
    _rejectUnsupported(settings, android: android, windows: windows, linux: linux, tun: tun);
    _applyAndroidPackages(inbound, settings, android: android);
    for (final rule in settings.rules) {
      if (!rule.enabled || rule.condition == RouteCondition.androidPackage) continue;
      final match = _match(rule);
      if (match == null) continue;
      placed.add(
        _Placed(
          _tierUser,
          rule.priority,
          rule.id,
          0,
          {...match, ..._action(rule.action)},
          rule.condition.affectsDomainDns ? _dnsAction(match, rule.action, rule) : null,
        ),
      );
    }
    for (final choice in settings.categories) {
      if (!choice.enabled) continue;
      final category = categoryById(choice.id);
      if (category == null || category.id == ruleSetRu) continue;
      _addCategory(placed, category, choice.action, categoryPriority(category.id));
    }
    if (settings.ruDirect) {
      _addRussian(placed, categoryPriority(ruleSetRu));
    }
  }
  placed.sort((a, b) {
    final byTier = a.tier.compareTo(b.tier);
    if (byTier != 0) return byTier;
    final byPriority = a.priority.compareTo(b.priority);
    if (byPriority != 0) return byPriority;
    final byTie = a.tie.compareTo(b.tie);
    if (byTie != 0) return byTie;
    return a.sub.compareTo(b.sub);
  });

  final directPaths = settings.directAppPaths.where(isWindowsExecutablePath).toList();
  // These stay ahead of every user rule. Sniff and the two DNS hijacks keep
  // name resolution inside the profile. The Android IPv6 reject closes the
  // family the user turned off. Private addresses stay direct so the tunnel
  // cannot route its own network back into itself. Saved Windows program
  // exceptions and an enabled QUIC block are user choices applied at this
  // same early level, so a later rule cannot undo them.
  final routeRules = <Map<String, dynamic>>[
    {'action': 'sniff'},
    {'protocol': 'dns', 'action': 'hijack-dns'},
    {'port': 53, 'action': 'hijack-dns'},
    if (android && !settings.enableIpv6) {'ip_version': 6, 'action': 'reject'},
    {'ip_is_private': true, 'outbound': 'direct'},
    if (windows && !android && tun && directPaths.isNotEmpty)
      {
        'process_path_regex': [for (final path in directPaths) '(?i)^${RegExp.escape(path)}\$'],
        'action': 'route',
        'outbound': 'direct',
      },
    if (settings.blockQuic) {'protocol': 'quic', 'action': 'reject'},
    ..._unique([for (final item in placed) item.route]),
  ];
  final dnsRules = _unique([
    for (final item in placed)
      if (item.dns != null) item.dns!,
  ]);
  if (settings.routeMode == RouteMode.custom && settings.customDefault == RouteAction.block) {
    routeRules.add({'action': 'reject'});
    dnsRules.add({'action': 'reject'});
  }

  final sets = settings.routeMode == RouteMode.all ? const <RuleSetSource>[] : requiredRuleSets(settings);
  final setObjects = <Map<String, dynamic>>[];
  for (final source in sets) {
    if (localRuleSets) {
      final path = ruleSetFiles[source.tag];
      if (path == null || !isRuleSetFilePath(path)) {
        throw ConfigException(
          'Список «${source.tag}» не загружен. Маршрут не заменён на «напрямую», подключение не собрано.',
        );
      }
      setObjects.add({'type': 'local', 'tag': source.tag, 'format': 'binary', 'path': path});
    } else {
      setObjects.add({'type': 'remote', 'tag': source.tag, 'format': 'binary', 'url': source.url});
    }
  }

  final defaultsDirect = settings.routeMode == RouteMode.selected ||
      (settings.routeMode == RouteMode.custom && settings.customDefault == RouteAction.direct);
  final findLinux = linux && tun && settings.routeMode.usesUserRules &&
      settings.rules.any((rule) => rule.enabled && rule.condition == RouteCondition.linuxProcess);
  final route = <String, dynamic>{
    'rules': routeRules,
    'final': defaultsDirect ? 'direct' : 'proxy',
    if ((windows && !android && tun) || findLinux) 'find_process': true,
    'auto_detect_interface': true,
    'default_domain_resolver': 'dns-local',
    if (setObjects.isNotEmpty) 'rule_set': setObjects,
    if (!localRuleSets && setObjects.isNotEmpty) 'default_http_client': 'rule-set-http',
  };
  final dns = <String, dynamic>{
    if (!settings.enableIpv6) 'strategy': 'ipv4_only',
    'servers': [
      {'type': 'https', 'tag': 'dns-remote', 'server': settings.dohServer, 'detour': 'proxy'},
      {'type': 'local', 'tag': 'dns-local'},
    ],
    'rules': dnsRules,
    'final': defaultsDirect ? 'dns-local' : 'dns-remote',
  };
  return BuiltRoute(
    route: route,
    dns: dns,
    inbound: inbound,
    httpClients: !localRuleSets && setObjects.isNotEmpty
        ? [
            {'tag': 'rule-set-http', 'detour': 'proxy'},
          ]
        : null,
  );
}

/// User rules are level 0. Categories are level 1 and cannot overtake them,
/// however large the user's priority number or the rule list becomes.
const _tierUser = 0;
const _tierCategory = 1;

class _Placed {
  _Placed(this.tier, this.priority, this.tie, this.sub, this.route, this.dns);

  final int tier;
  final int priority;
  final String tie;
  final int sub;
  final Map<String, dynamic> route;
  final Map<String, dynamic>? dns;
}

void _addRussian(List<_Placed> placed, int priority) {
  const suffixes = ['ru', 'su', 'xn--p1ai'];
  placed.add(
    _Placed(_tierCategory, priority, 'cat:ru', 0, {'domain_suffix': suffixes, 'outbound': 'direct'}, {
      'domain_suffix': suffixes,
      'server': 'dns-local',
    }),
  );
  placed.add(
    _Placed(_tierCategory, priority, 'cat:ru', 1, {
      'rule_set': ['geosite-ru', 'geoip-ru'],
      'outbound': 'direct',
    }, {
      'rule_set': ['geosite-ru'],
      'server': 'dns-local',
    }),
  );
}

void _addCategory(List<_Placed> placed, RouteCategory category, RouteAction action, int priority) {
  if (category.suffixes.isNotEmpty) {
    placed.add(
      _Placed(
        _tierCategory,
        priority,
        'cat:${category.id}',
        0,
        {'domain_suffix': category.suffixes, ..._action(action)},
        _dnsAction({'domain_suffix': category.suffixes}, action, null),
      ),
    );
  }
  if (category.sets.isEmpty) return;
  final tags = [for (final source in category.sets) source.tag];
  final domainTags = [for (final source in category.sets) if (source.domains) source.tag];
  placed.add(
    _Placed(
      _tierCategory,
      priority,
      'cat:${category.id}',
      1,
      {'rule_set': tags, ..._action(action)},
      domainTags.isEmpty ? null : _dnsAction({'rule_set': domainTags}, action, null),
    ),
  );
}

Map<String, dynamic> _action(RouteAction action) => switch (action) {
  RouteAction.vpn => {'action': 'route', 'outbound': 'proxy'},
  RouteAction.direct => {'action': 'route', 'outbound': 'direct'},
  RouteAction.block => {'action': 'reject'},
};

Map<String, dynamic> _dnsAction(Map<String, dynamic> match, RouteAction action, RouteRule? rule) {
  if (rule != null && rule.condition == RouteCondition.ruleSet) {
    final tags = <String>[];
    for (final id in rule.values) {
      final category = categoryById(id);
      if (category == null) continue;
      for (final source in category.sets) {
        if (source.domains && !tags.contains(source.tag)) tags.add(source.tag);
      }
    }
    if (tags.isEmpty) return {};
    match = {'rule_set': tags};
  }
  return switch (action) {
    RouteAction.vpn => {...match, 'server': 'dns-remote'},
    RouteAction.direct => {...match, 'server': 'dns-local'},
    RouteAction.block => {...match, 'action': 'reject'},
  };
}

Map<String, dynamic>? _match(RouteRule rule) {
  switch (rule.condition) {
    case RouteCondition.domain:
      return {'domain': rule.values};
    case RouteCondition.domainSuffix:
      return {'domain_suffix': rule.values};
    case RouteCondition.domainKeyword:
      return {'domain_keyword': rule.values};
    case RouteCondition.ipv4:
      return {'ip_cidr': [for (final value in rule.values) '$value/32']};
    case RouteCondition.ipv6:
      return {'ip_cidr': [for (final value in rule.values) '$value/128']};
    case RouteCondition.cidr:
      return {'ip_cidr': rule.values};
    case RouteCondition.portRange:
      return {'port_range': rule.values};
    case RouteCondition.tcp:
      return {'network': ['tcp']};
    case RouteCondition.udp:
      return {'network': ['udp']};
    case RouteCondition.windowsProcess:
      return {
        'process_path_regex': [for (final path in rule.values) '(?i)^${RegExp.escape(path)}\$'],
      };
    case RouteCondition.linuxProcess:
      return {'process_path': rule.values};
    case RouteCondition.ruleSet:
      final tags = <String>[];
      for (final id in rule.values) {
        final category = categoryById(id);
        if (category == null || category.id == ruleSetRu) {
          throw ConfigException('Правило «${rule.name}» ссылается на неизвестный список. Подключение не собрано.');
        }
        for (final source in category.sets) {
          if (!tags.contains(source.tag)) tags.add(source.tag);
        }
      }
      if (tags.isEmpty) return null;
      return {'rule_set': tags};
    case RouteCondition.androidPackage:
      return null;
  }
}

void _rejectUnsupported(
  AppSettings settings, {
  required bool android,
  required bool windows,
  required bool linux,
  required bool tun,
}) {
  for (final rule in settings.rules) {
    if (!rule.enabled) continue;
    if (rule.condition == RouteCondition.androidPackage) {
      if (!android) {
        throw ConfigException(
          'Правило «${rule.name}» задаёт приложение Android. На этой платформе оно не применяется. Подключение не запущено.',
        );
      }
      if (rule.action == RouteAction.block) {
        throw ConfigException(
          'Блокировка отдельного приложения Android недоступна: VpnService может только оставить его вне туннеля. Подключение не запущено.',
        );
      }
    }
    if (rule.condition == RouteCondition.windowsProcess && !(windows && !android && tun)) {
      throw ConfigException(
        'Правило «${rule.name}» указывает программу Windows. Системный прокси и другие платформы его не применяют. Действие не заменено на «напрямую», подключение не запущено.',
      );
    }
    if (rule.condition == RouteCondition.linuxProcess && !(linux && tun)) {
      throw ConfigException(
        'Правило «${rule.name}» указывает программу Linux. Системный прокси и другие платформы его не применяют. Действие не заменено на «напрямую», подключение не запущено.',
      );
    }
  }
}

void _applyAndroidPackages(Map<String, dynamic> inbound, AppSettings settings, {required bool android}) {
  if (!android) return;
  final include = settings.androidSplit == AndroidSplit.onlySelected
      ? [...settings.effectiveAndroidPackages]
      : <String>[];
  final exclude = settings.androidSplit == AndroidSplit.exceptSelected
      ? [...settings.effectiveAndroidPackages]
      : <String>[];
  for (final rule in settings.rules) {
    if (!rule.enabled || rule.condition != RouteCondition.androidPackage) continue;
    final target = rule.action == RouteAction.vpn ? include : exclude;
    for (final value in rule.values) {
      if (!target.contains(value)) target.add(value);
    }
  }
  if (include.isNotEmpty && exclude.isNotEmpty) {
    throw ConfigException(
      'Нельзя одновременно пропускать в туннель одни приложения и исключать другие. Android принимает только один список. Подключение не запущено.',
    );
  }
  inbound.remove('include_package');
  inbound.remove('exclude_package');
  if (include.isNotEmpty) inbound['include_package'] = include;
  if (exclude.isNotEmpty) inbound['exclude_package'] = exclude;
}

List<Map<String, dynamic>> _unique(List<Map<String, dynamic>> rules) {
  final seen = <String>{};
  final kept = <Map<String, dynamic>>[];
  for (final rule in rules) {
    if (rule.isEmpty) continue;
    if (seen.add(jsonEncode(rule))) kept.add(rule);
  }
  return kept;
}
