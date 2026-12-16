import 'package:material_ui/material_ui.dart';
import 'package:phosphor_icons/phosphor_icons.dart' show PhosphorIconsRegular;

import '../core/core_service.dart';
import '../core/masked_server_ip.dart';
import 'app_state.dart';
import 'app_theme.dart';

class ProfilePickerSheet extends StatelessWidget {
  const ProfilePickerSheet({super.key, required this.state, required this.onManage});

  final AppState state;
  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: SizedBox(
      height: (104.0 + state.profiles.length * 62).clamp(
        190.0,
        (MediaQuery.sizeOf(context).height * .52).clamp(190.0, 420.0),
      ),
      child: ListenableBuilder(
        listenable: state.profilePickerListenable,
        builder: (context, _) {
          final theme = Theme.of(context);
          final scheme = theme.colorScheme;
          final profiles = state.profiles;
          final selectedId = state.selected?.id;
          final canSelect = !state.isLoadingProfiles && !state.hasProfilesLoadError;
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 6, 4),
                child: Row(
                  children: [
                    Expanded(child: Text('Серверы', style: theme.textTheme.titleMedium)),
                    IconButton(
                      tooltip: 'Закрыть',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(PhosphorIconsRegular.x, size: 19),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: profiles.isEmpty
                    ? const Center(child: Text('Профилей пока нет'))
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        itemCount: profiles.length,
                        itemBuilder: (context, index) {
                          final profile = profiles[index];
                          final selected = profile.id == selectedId;
                          final ping = state.status == CoreStatus.running && profile.id == state.activeProfile?.id
                              ? state.connectionDelayMs
                              : null;
                          return ListTile(
                            key: ValueKey('profile-choice-${profile.id}'),
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            selected: selected,
                            selectedColor: scheme.onSurface,
                            selectedTileColor: connectionAccent.withValues(alpha: .10),
                            title: Text(
                              maskServerInLabel(profile.name, profile.server),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(profile.protocolLabel),
                            leading: DecoratedBox(
                              decoration: BoxDecoration(
                                color: selected ? connectionAccent.withValues(alpha: .12) : scheme.surfaceContainerLow,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: SizedBox.square(
                                dimension: 30,
                                child: Icon(
                                  PhosphorIconsRegular.globeSimple,
                                  size: 16,
                                  color: selected ? connectionAccent : scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (ping != null) Text('$ping мс', style: theme.textTheme.labelSmall),
                                if (selected) ...[
                                  if (ping != null) const SizedBox(width: 6),
                                  const Icon(PhosphorIconsRegular.check, color: connectionAccent, size: 16),
                                ],
                              ],
                            ),
                            onTap: canSelect ? () => Navigator.of(context).pop(profile) : null,
                          );
                        },
                      ),
              ),
              const Divider(height: 1),
              TextButton(onPressed: onManage, child: const Text('Управление профилями')),
            ],
          );
        },
      ),
    ),
  );
}
