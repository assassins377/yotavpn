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
