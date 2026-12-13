import 'dart:convert';

class RoutedConnection {
  const RoutedConnection._({
    required this.id,
    required this.process,
    required this.network,
    required this.destination,
    required this.outbound,
    required this.rule,
    required this.startedAt,
  });

  final String id;
  final String process;
  final String network;
  final String destination;
  final String outbound;
  final String rule;
  final DateTime? startedAt;

  String get processName => process.split(RegExp(r'[/\\]')).last;

  static List<RoutedConnection> decodeSnapshot(String json) {
    final data = jsonDecode(json);
    if (data is! Map<String, dynamic> || !data.containsKey('connections')) {
      throw const FormatException('Invalid connections snapshot');
    }
    final rows = data['connections'];
    // A nil slice may be encoded as null when the core has no connections.
    if (rows == null) return const [];
    if (rows is! List) throw const FormatException('Invalid connections list');
    return rows.map(_fromClash).whereType<RoutedConnection>().toList();
  }

  static RoutedConnection? _fromClash(Object? row) {
    if (row case {'id': final String id, 'metadata': final Map<String, dynamic> metadata} when id.isNotEmpty) {
      final network = _string(metadata['network']).toUpperCase();
      if (network != 'TCP' && network != 'UDP') return null;
      final host = _string(metadata['host']);
      final address = host.isEmpty ? _string(metadata['destinationIP']) : host;
      final port = switch (metadata['destinationPort']) {
        final int value => value.toString(),
        final String value => value,
        _ => '',
      };
      final destination = switch (address) {
        '' => '',
        _ when port.isEmpty => address,
        _ when address.contains(':') => '[$address]:$port',
        _ => '$address:$port',
      };
      // sing-box serializes the chain from the final hop back to the
      // outbound selected by the routing rule.
      final outbound = switch (row['chains']) {
        [..., final String tag] => tag,
        _ => '',
      };
      return RoutedConnection._(
        id: id,
        process: _string(metadata['processPath']),
        network: network,
        destination: destination,
        outbound: outbound,
        rule: _string(row['rule']),
        startedAt: DateTime.tryParse(_string(row['start'])),
      );
    }
    return null;
  }

  static String _string(Object? value) => value is String ? value : '';
}
