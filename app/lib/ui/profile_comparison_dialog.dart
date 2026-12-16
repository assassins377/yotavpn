import 'package:material_ui/material_ui.dart';

import '../core/masked_server_ip.dart';
import '../profiles/profile.dart';
import 'app_state.dart';

class ProfileComparisonDialog extends StatefulWidget {
  const ProfileComparisonDialog({super.key, required this.state});

  final AppState state;

  @override
  State<ProfileComparisonDialog> createState() => _ProfileComparisonDialogState();
}

class _ProfileComparisonDialogState extends State<ProfileComparisonDialog> {
  static const _parallelChecks = 4;

  late final _selected = <String>{if (widget.state.selected case final profile?) profile.id};
  final _results = <Profile, String>{};
  bool _checking = false;

  void _select(Profile profile, bool selected) {
    setState(() {
      if (selected) {
        _selected.add(profile.id);
      } else {
        _selected.remove(profile.id);
        _results.remove(profile);
      }
    });
  }

  Future<void> _check(Profile profile) async {
    String label;
    try {
      label = (await widget.state.checkProfileById(profile.id)).status.label;
    } catch (_) {
      label = 'Не удалось проверить профиль.';
    }
    if (mounted) setState(() => _results[profile] = label);
  }

  Future<void> _compare() async {
    final state = widget.state;
    final selected = state.profiles.where((p) => _selected.contains(p.id)).toList();
    if (_checking || !state.canCheckProfile || selected.length < 2) return;

    setState(() {
      _checking = true;
      _results.clear();
    });
    for (var offset = 0; offset < selected.length; offset += _parallelChecks) {
      if (!mounted || !state.canCheckProfile || ModalRoute.of(context)?.isCurrent == false) break;
      final batch = selected.skip(offset).take(_parallelChecks).where(state.profiles.contains);
      await Future.wait(batch.map(_check));
    }
    if (mounted) setState(() => _checking = false);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.state.comparisonListenable,
    builder: (context, _) {
      final profiles = widget.state.profiles;
      final available = widget.state.canCheckProfile;
      final selectedCount = profiles.where((p) => _selected.contains(p.id)).length;
      return AlertDialog(
        scrollable: true,
        title: const Text('Сравнение профилей'),
        content: SizedBox(
          width: 440,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 300),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_checking) const LinearProgressIndicator(semanticsLabel: 'Проверяем выбранные профили'),
                if (!available) const Text('Сейчас проверка профилей недоступна.'),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: profiles.length,
                    itemBuilder: (context, index) {
                      final profile = profiles[index];
                      final result = _results[profile];
                      return CheckboxListTile(
                        key: ValueKey(profile.id),
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(maskServerInLabel(profile.name, profile.server)),
                        subtitle: Text([profile.protocolLabel, ?result].join('\n')),
                        value: _selected.contains(profile.id),
                        onChanged: _checking || !available ? null : (checked) => _select(profile, checked == true),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Закрыть')),
          FilledButton(
            onPressed: available && !_checking && selectedCount >= 2 ? _compare : null,
            child: const Text('Проверить выбранные'),
          ),
        ],
      );
    },
  );
}
