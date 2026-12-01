import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/app_update.dart';
import '../data/app_update_manifest.dart';
import '../screens/info_screen.dart';
import '../state/providers.dart';
import '../theme.dart';
import '../widgets/app_updates_screen.dart';
import '../widgets/bible_versions_sheet.dart';
import 'tv_audio.dart';
import 'tv_platform.dart';
import 'tv_widgets.dart';

class TvSettings extends ConsumerWidget {
  const TvSettings({super.key});
  Future<void> _backup(
    BuildContext context,
    WidgetRef ref,
    bool importing,
  ) async {
    try {
      final service = await ref.read(backupServiceProvider.future);
      if (!context.mounted) return;
      if (importing) {
        final raw = await TvPlatform.channel.invokeMethod<String>(
          'importBackup',
        );
        if (raw == null || !context.mounted) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Importar respaldo'),
            content: const Text(
              'Las colecciones se fusionarán y los ajustes del respaldo se aplicarán a este TV. ¿Continuar?',
            ),
            actions: [
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Importar'),
              ),
            ],
          ),
        );
        if (confirmed != true || !context.mounted) return;
        final summary = await service.import(raw);
        ref.invalidate(collectionsProvider);
        ref.invalidate(collectionVersesProvider);
        ref.invalidate(chapterFavoritesProvider);
        ref.invalidate(chapterHighlightsProvider);
        ref.invalidate(highlightCountsProvider);
        ref.invalidate(versesByColorProvider);
        ref.invalidate(savedVerseCountProvider);
        ref.invalidate(readingSecondsProvider);
        await ref.read(readingProgressProvider.notifier).load();
        await ref.read(themeModeProvider.notifier).load();
        await ref.read(fontScaleProvider.notifier).load();
        await ref.read(accentProvider.notifier).load();
        await ref.read(lineHeightProvider.notifier).load();
        await ref.read(keepAwakeProvider.notifier).load();
        await ref.read(customHighlightsProvider.notifier).load();
        if (context.mounted) tvMessage(context, summary);
      } else {
        final raw = await service.export();
        final saved = await TvPlatform.channel.invokeMethod<bool>(
          'exportBackup',
          raw,
        );
        if (saved == true && context.mounted) {
          tvMessage(context, 'Respaldo guardado en el destino elegido.');
        }
      }
    } on PlatformException catch (e) {
      if (context.mounted) {
        tvMessage(
          context,
          e.code == 'no_picker'
              ? 'Este TV no tiene un selector de archivos. Puedes usar la opción de portapapeles.'
              : 'No se pudo completar el respaldo. Revisa el archivo o el destino.',
        );
      }
    } catch (_) {
      if (context.mounted) {
        tvMessage(
          context,
          'No se pudo completar el respaldo. El archivo debe ser un respaldo válido de La Biblia.',
        );
      }
    }
  }

  Future<void> _clipboard(
    BuildContext context,
    WidgetRef ref,
    bool importing,
  ) async {
    try {
      final service = await ref.read(backupServiceProvider.future);
      if (!context.mounted) return;
      if (importing) {
        final raw = await tvPrompt(
          context,
          'Pega el respaldo JSON',
          multiline: true,
        );
        if (raw == null || raw.isEmpty || !context.mounted) return;
        await service.import(raw);
        ref.invalidate(collectionsProvider);
        ref.invalidate(collectionVersesProvider);
        ref.invalidate(chapterFavoritesProvider);
        ref.invalidate(chapterHighlightsProvider);
        ref.invalidate(highlightCountsProvider);
        ref.invalidate(versesByColorProvider);
        ref.invalidate(savedVerseCountProvider);
        ref.invalidate(readingSecondsProvider);
        await ref.read(readingProgressProvider.notifier).load();
        await ref.read(themeModeProvider.notifier).load();
        await ref.read(fontScaleProvider.notifier).load();
        await ref.read(accentProvider.notifier).load();
        await ref.read(lineHeightProvider.notifier).load();
        await ref.read(keepAwakeProvider.notifier).load();
        await ref.read(customHighlightsProvider.notifier).load();
        if (context.mounted) {
          tvMessage(
            context,
            'Respaldo importado. Vuelve al inicio para cargarlo.',
          );
        }
      } else {
        await Clipboard.setData(ClipboardData(text: await service.export()));
        if (context.mounted) {
          tvMessage(context, 'Respaldo copiado al portapapeles.');
        }
      }
    } catch (_) {
      if (context.mounted) {
        tvMessage(
          context,
          'No se pudo completar la operación de portapapeles.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final font = ref.watch(fontScaleProvider);
    final height = ref.watch(lineHeightProvider);
    final awake = ref.watch(keepAwakeProvider);
    final mode = ref.watch(themeModeProvider);
    return ListView(
      padding: const EdgeInsets.all(4),
      children: [
        Text('A tu manera.', style: Theme.of(context).textTheme.displayMedium),
        const SizedBox(height: 20),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            TvButton(
              label: 'Cambiar versión de la Biblia',
              icon: Icons.menu_book_outlined,
              onPressed: () => showBibleVersions(context, fullscreen: true),
            ),
            if (supportsAppUpdates && appUpdatesUrl.isNotEmpty)
              TvButton(
                label: 'Actualizaciones de la app',
                icon: Icons.system_update,
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(builder: (_) => const AppUpdatesScreen()),
                ),
              ),
          ],
        ),
        const SizedBox(height: 26),
        const Text(
          'Apariencia',
          style: TextStyle(fontFamily: 'CrimsonPro', fontSize: 32),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final item in [
              (ThemeMode.light, 'Claro'),
              (ThemeMode.dark, 'Oscuro'),
              (ThemeMode.system, 'Automático (TV oscuro)'),
            ])
              TvButton(
                label: item.$2,
                selected: mode == item.$1,
                onPressed: () =>
                    ref.read(themeModeProvider.notifier).setMode(item.$1),
              ),
          ],
        ),
        const SizedBox(height: 22),
        const Text(
          'Color de acento',
          style: TextStyle(fontFamily: 'CrimsonPro', fontSize: 30),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (var i = 0; i < accentPalettes.length; i++)
              TvButton(
                label: accentPalettes[i].name,
                selected: ref.watch(accentProvider) == i,
                onPressed: () => ref.read(accentProvider.notifier).set(i),
              ),
            TvButton(
              label: 'Personalizado',
              onPressed: () async {
                final hex = await tvPrompt(
                  context,
                  'Acento hexadecimal',
                  initial: '#8A5A2B',
                );
                if (hex == null || !context.mounted) return;
                if (!RegExp(r'^#?[0-9a-fA-F]{6}$').hasMatch(hex)) {
                  tvMessage(context, 'Escribe un color como #8A5A2B.');
                  return;
                }
                await ref
                    .read(accentProvider.notifier)
                    .setCustom(
                      Color(
                        0xFF000000 |
                            int.parse(hex.replaceFirst('#', ''), radix: 16),
                      ),
                    );
              },
            ),
          ],
        ),
        const SizedBox(height: 22),
        Text(
          'Tamaño de lectura: ${(font * 100).round()}%',
          style: const TextStyle(fontSize: 23),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            TvButton(
              label: 'Texto menor',
              onPressed: () =>
                  ref.read(fontScaleProvider.notifier).set(font - .2),
            ),
            TvButton(
              label: 'Texto mayor',
              onPressed: () =>
                  ref.read(fontScaleProvider.notifier).set(font + .2),
            ),
            TvButton(
              label: 'Tamaño normal',
              onPressed: () => ref.read(fontScaleProvider.notifier).set(1),
            ),
          ],
        ),
        const SizedBox(height: 22),
        Text(
          'Interlineado: ${height.toStringAsFixed(1)}',
          style: const TextStyle(fontSize: 23),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            TvButton(
              label: 'Más compacto',
              onPressed: () =>
                  ref.read(lineHeightProvider.notifier).set(height - .2),
            ),
            TvButton(
              label: 'Más separado',
              onPressed: () =>
                  ref.read(lineHeightProvider.notifier).set(height + .2),
            ),
            TvButton(
              label: awake
                  ? 'Pantalla encendida al leer: sí'
                  : 'Pantalla encendida al leer: no',
              selected: awake,
              onPressed: () => ref.read(keepAwakeProvider.notifier).set(!awake),
            ),
          ],
        ),
        const SizedBox(height: 22),
        TvButton(
          label: 'Voz, reproducción y velocidad',
          icon: Icons.volume_up_outlined,
          onPressed: () => tvVoicePanel(context, ref),
        ),
        const SizedBox(height: 14),
        TvButton(
          label: 'Ayuda del mando',
          icon: Icons.help_outline,
          onPressed: () => tvHelp(context),
        ),
        const SizedBox(height: 26),
        const Text(
          'Respaldo y restauración',
          style: TextStyle(fontFamily: 'CrimsonPro', fontSize: 32),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            TvButton(
              label: 'Guardar respaldo en archivo',
              onPressed: () => _backup(context, ref, false),
            ),
            TvButton(
              label: 'Importar archivo de respaldo',
              onPressed: () => _backup(context, ref, true),
            ),
            TvButton(
              label: 'Copiar respaldo',
              onPressed: () => _clipboard(context, ref, false),
            ),
            TvButton(
              label: 'Pegar respaldo',
              onPressed: () => _clipboard(context, ref, true),
            ),
          ],
        ),
      ],
    );
  }
}

/// Reuses the complete statistics page with a remote-scrollable reading surface.
class TvStatistics extends StatefulWidget {
  const TvStatistics({super.key});
  @override
  State<TvStatistics> createState() => _TvStatisticsState();
}

class _TvStatisticsState extends State<TvStatistics> {
  final _scroll = ScrollController();
  final _focus = FocusNode();
  @override
  void dispose() {
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _focus,
    autofocus: true,
    onKeyEvent: (_, e) {
      if (!_focus.hasPrimaryFocus ||
          !_scroll.hasClients ||
          (e is! KeyDownEvent && e is! KeyRepeatEvent)) {
        return KeyEventResult.ignored;
      }
      final down = e.logicalKey == LogicalKeyboardKey.arrowDown;
      final up = e.logicalKey == LogicalKeyboardKey.arrowUp;
      if (!up && !down) return KeyEventResult.ignored;
      final next = (_scroll.offset + (down ? 150 : -150)).clamp(
        0.0,
        _scroll.position.maxScrollExtent,
      );
      if (next == _scroll.offset) return KeyEventResult.ignored;
      _scroll.jumpTo(next);
      return KeyEventResult.handled;
    },
    child: InfoScreen(scrollController: _scroll),
  );
}
