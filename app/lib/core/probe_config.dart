import '../config/app_settings.dart';
import '../config/config_generator.dart';
import '../profiles/profile.dart';
import '../profiles/profile_stats.dart';

/// Loopback port of a check that is not the system proxy and not a TUN.
const probeListenPort = 47821;

class ProbePlan {
  const ProbePlan({required this.config, required this.tagById, required this.immediate});

  /// Null when every profile was rejected before the core could start.
  final Map<String, dynamic>? config;
  final Map<String, String> tagById;
  final Map<String, ProfileCheckState> immediate;
}

/// One sing-box document for a handful of real outbounds.
///
/// There is no TUN inbound, and the route ends at `direct`, so starting this
/// document does not capture the device. Clash delay still dials each outbound
/// with its own transport and detour chain.
ProbePlan buildProbePlan(
  List<Profile> profiles,
  AppSettings settings, {
  required List<Profile> all,
  ConfigGenerator generator = const ConfigGenerator(),
}) {
  final byId = {for (final profile in all) profile.id: profile};
  final outbounds = <Map<String, dynamic>>[];
  final tagById = <String, String>{};
  final immediate = <String, ProfileCheckState>{};
  var index = 0;
  for (final profile in profiles) {
    try {
      final built = _chain(profile, 'b$index', byId, generator, settings);
      tagById[profile.id] = 'b$index';
      outbounds.addAll(built);
      index++;
    } on ConfigException {
      immediate[profile.id] = ProfileCheckState.badConfig;
    }
  }
  outbounds.add({'type': 'direct', 'tag': 'direct'});
  if (tagById.isEmpty) return ProbePlan(config: null, tagById: tagById, immediate: immediate);
  return ProbePlan(
    config: {
      'log': {'level': 'error', 'timestamp': true},
      'dns': {
        'servers': [
          {'type': 'local', 'tag': 'dns-local'},
        ],
        'final': 'dns-local',
      },
      'inbounds': [
        {'type': 'mixed', 'tag': 'probe-in', 'listen': '127.0.0.1', 'listen_port': probeListenPort},
      ],
      'outbounds': outbounds,
      'route': {'final': 'direct', 'auto_detect_interface': true},
      'experimental': {
        'cache_file': {'enabled': false},
      },
    },
    tagById: tagById,
    immediate: immediate,
  );
}

List<Map<String, dynamic>> _chain(
  Profile first,
  String tag,
  Map<String, Profile> byId,
  ConfigGenerator generator,
  AppSettings settings,
) {
  final outbounds = <Map<String, dynamic>>[];
  final seen = <String>{};
  Profile? current = first;
  var hop = 0;
  var currentTag = tag;
  while (current != null) {
    if (!seen.add(current.id)) throw ConfigException('Цикл в цепочке профилей (detour)');
    final outbound = generator.outbound(current, currentTag, settings);
    Profile? next;
    if (current.detourId != null) {
      next = byId[current.detourId];
      if (next == null) throw ConfigException('Профиль для цепочки не найден');
      hop++;
      outbound['detour'] = '$tag-h$hop';
    }
    outbounds.add(outbound);
    current = next;
    currentTag = '$tag-h$hop';
  }
  return outbounds;
}
