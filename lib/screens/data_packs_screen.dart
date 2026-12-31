import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../providers/app_providers.dart';
import '../services/data_pack_service.dart';
import '../theme/aion_theme.dart';
import '../widgets/aion_scaffold.dart';
import '../widgets/controller_legend_bar.dart';
import '../widgets/gamepad_focus_card.dart';

/// Lists the user's data packs and turns them on or off.
class DataPacksScreen extends ConsumerWidget {
  const DataPacksScreen({super.key});

  Future<void> _set(WidgetRef ref, DataPack pack, {required bool on}) async {
    await ref
        .read(databaseProvider)
        .setSetting(
          DataPackService.enabledSettingKey(pack.fileName),
          on ? pack.hash : '',
        );
    ref.invalidate(dataPacksProvider);
  }

  Future<void> _toggle(
    BuildContext context,
    WidgetRef ref,
    DataPack pack,
  ) async {
    if (pack.isEnabled) return _set(ref, pack, on: false);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => _ConfirmDialog(pack),
    );
    if (confirmed == true) await _set(ref, pack, on: true);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accent = Theme.of(context).colorScheme.primary;
    final root = ref.watch(rootRomPathProvider).value;
    final packs = ref.watch(dataPacksProvider).value ?? const <DataPack>[];
    final skipped =
        ref.watch(mergedConfigProvider).value?.skipped ?? const <String>[];
    void reload() => ref.invalidate(dataPacksProvider);

    return AionScaffold(
      title: 'Data Packs',
      legend: const [
        LegendPrompt(buttonLabel: 'A', actionLabel: 'Turn on / off'),
        LegendPrompt(buttonLabel: 'X', actionLabel: 'Reload'),
        LegendPrompt(buttonLabel: 'B', actionLabel: 'Back'),
      ],
      extraBindings: {
        const SingleActivator(LogicalKeyboardKey.gameButtonX): reload,
      },
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            margin: const EdgeInsets.only(bottom: 18),
            decoration: BoxDecoration(
              color: context.aion.card,
              borderRadius: BorderRadius.circular(10),
              border: const Border(
                left: BorderSide(color: Colors.orangeAccent, width: 4),
              ),
            ),
            child: Text(
              root == null
                  ? 'Select a root ROMs directory first.'
                  : 'Put .json packs in $root/${DataPackService.folderName}. '
                        'After turning on a pack that adds a system, rescan '
                        'your library.',
              style: const TextStyle(fontSize: 16),
            ),
          ),
          for (final message in skipped)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                message,
                style: const TextStyle(color: Colors.amberAccent),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: GamepadFocusCard(
              autofocus: true,
              accentColor: accent,
              onActivate: reload,
              child: const ListTile(
                title: Text('Reload packs', style: TextStyle(fontSize: 18)),
                trailing: Icon(Icons.refresh),
              ),
            ),
          ),
          const SectionLabel('Your packs'),
          if (packs.isEmpty)
            const Text(
              'No packs found.',
              style: TextStyle(color: Colors.white54),
            ),
          for (final pack in packs)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: GamepadFocusCard(
                accentColor: accent,
                // An invalid pack stays focusable so a controller can scroll
                // to its error; A re-reads the file.
                onActivate: pack.error == null
                    ? () => _toggle(context, ref, pack)
                    : reload,
                child: ListTile(
                  title: Text(pack.name, style: const TextStyle(fontSize: 18)),
                  subtitle: Text(
                    pack.error == null
                        ? '${pack.fileName} · Systems: ${pack.systems.length}'
                              ' · Emulators: ${pack.emulators.length}'
                        : '${pack.fileName}: ${pack.error}',
                    style: const TextStyle(color: Colors.white54),
                  ),
                  trailing: pack.error != null
                      ? const StatusChip('INVALID', Colors.redAccent)
                      : pack.isEnabled
                      ? const StatusChip('ON', Colors.greenAccent)
                      : const StatusChip('OFF', Colors.white54),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Shows what a pack adds or replaces before it is turned on.
class _ConfirmDialog extends ConsumerWidget {
  const _ConfirmDialog(this.pack);
  final DataPack pack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current =
        ref.watch(emulatorsConfigProvider).value?.map((e) => e.id).toSet() ??
        const <String>{};
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.gameButtonB): () =>
            Navigator.maybePop(context),
      },
      child: AlertDialog(
        title: Text('Turn on ${pack.name}?'),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'A pack chooses which apps receive your game files. Only turn '
              'on packs you trust.',
            ),
            const SizedBox(height: 12),
            // Replacements first: they change what an existing entry opens.
            for (final e in [
              ...pack.emulators.where((e) => current.contains(e.id)),
              ...pack.emulators.where((e) => !current.contains(e.id)),
            ])
              _row(
                '${current.contains(e.id) ? 'Replaces' : 'Adds'} emulator: '
                '${e.displayName}\n'
                'opens ${e.android!.packageName}'
                '${e.android!.activity == null ? '' : ' (${e.android!.activity})'}'
                '${e.android!.downloadUrl == null ? '' : '\ndownloads from ${e.android!.downloadUrl}'}',
              ),
            for (final s in pack.systems) _row('Adds system: ${s.name}'),
          ],
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Turn on'),
          ),
        ],
      ),
    );
  }

  /// Focusable so a controller can scroll through a long pack.
  Widget _row(String text) => GamepadFocusCard(
    borderRadius: BorderRadius.circular(8),
    onActivate: () {},
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Text(text),
    ),
  );
}
