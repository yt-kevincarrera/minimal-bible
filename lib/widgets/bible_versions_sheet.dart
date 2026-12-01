import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/bible_catalog.dart';
import '../data/bible_editions.dart';
import '../state/bible_downloads.dart';
import '../state/providers.dart';
import '../theme.dart';

class BibleVersionButton extends ConsumerWidget {
  const BibleVersionButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name =
        ref.watch(activeEditionProvider).valueOrNull?.name ??
        BibleEdition.bundled.name;
    final colors = context.appColors;
    return OutlinedButton(
      onPressed: () => showBibleVersions(context),
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.ink,
        backgroundColor: colors.surface,
        minimumSize: const Size(48, 48),
        side: BorderSide(color: colors.accent),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        alignment: Alignment.centerLeft,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, style: const TextStyle(fontWeight: FontWeight.w700)),
          Text(
            'Cambiar versión',
            style: Theme.of(
              context,
            ).textTheme.labelMedium?.copyWith(color: colors.inkSoft),
          ),
        ],
      ),
    );
  }
}

Future<void> showBibleVersions(
  BuildContext context, {
  bool fullscreen = false,
}) {
  if (fullscreen || MediaQuery.sizeOf(context).width >= 900) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => const Scaffold(body: _BibleVersions()),
        fullscreenDialog: true,
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * .88,
    ),
    builder: (_) => const _BibleVersions(),
  );
}

class _BibleVersions extends ConsumerWidget {
  const _BibleVersions();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final installed = ref.watch(installedEditionsProvider);
    final catalog = ref.watch(bibleCatalogProvider);
    final active = ref.watch(activeEditionProvider).valueOrNull;
    final installedIds = installed.valueOrNull?.map((e) => e.id).toSet() ?? {};
    final colors = context.appColors;
    final theme = Theme.of(context);

    return SafeArea(
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Versiones de la Biblia',
                      style: theme.textTheme.displayMedium,
                    ),
                  ),
                  TextButton(
                    autofocus: true,
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Cerrar'),
                  ),
                ],
              ),
              if (installed.isLoading && !installed.hasValue)
                const LinearProgressIndicator(),
              if (installed.hasError)
                const Text('No se pudieron leer las versiones instaladas.'),
              for (final edition
                  in installed.valueOrNull ?? const <BibleEdition>[])
                _EditionRow(
                  edition: edition,
                  subtitle: 'Disponible sin conexión',
                  action: edition.id == active?.id
                      ? Text(
                          'Activa',
                          style: TextStyle(
                            color: colors.inkSoft,
                            fontWeight: FontWeight.w700,
                          ),
                        )
                      : OutlinedButton(
                          onPressed: () => _select(context, ref, edition),
                          child: const Text('Usar'),
                        ),
                ),
              if (catalog.isLoading) ...[
                const SizedBox(height: 16),
                const LinearProgressIndicator(
                  semanticsLabel: 'Cargando catálogo',
                ),
              ],
              if (catalog.hasError)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('No se pudo abrir el catálogo'),
                  trailing: TextButton(
                    onPressed: () => ref.invalidate(bibleCatalogProvider),
                    child: const Text('Reintentar'),
                  ),
                ),
              if (catalog.hasValue && !catalog.isLoading) ...[
                if (catalog.value!.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Text(
                      'El catálogo de descargas todavía no está disponible.',
                    ),
                  )
                else ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Descargas',
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      TextButton(
                        onPressed: () => ref.invalidate(bibleCatalogProvider),
                        child: const Text('Buscar cambios'),
                      ),
                    ],
                  ),
                  for (final edition in catalog.value!)
                    _CatalogRow(
                      edition,
                      installed: installedIds.contains(edition.info.id),
                    ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _select(
    BuildContext context,
    WidgetRef ref,
    BibleEdition edition,
  ) async {
    await ref.read(bibleDownloadsProvider.notifier).select(edition);
    if (context.mounted) Navigator.of(context).pop();
  }
}

class _CatalogRow extends ConsumerWidget {
  const _CatalogRow(this.edition, {required this.installed});

  final CatalogEdition edition;
  final bool installed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final transfer = ref.watch(bibleDownloadsProvider);
    final estimate = ref
        .watch(bibleDownloadEstimateProvider(edition))
        .valueOrNull;
    final ownTransfer = transfer?.id == edition.info.id ? transfer : null;
    if (installed && estimate?.hasChanges != true && ownTransfer == null) {
      return const SizedBox.shrink();
    }
    final inProgress = ownTransfer != null && !ownTransfer.failed;
    final disabled = estimate == null || (transfer != null && !transfer.failed);
    final bytes = estimate?.bytes;
    final size = bytes == null || bytes == 0
        ? ''
        : ' · ${_downloadSize(bytes)}';
    final label = ownTransfer?.failed == true
        ? 'Reanudar'
        : installed
        ? 'Actualizar texto'
        : 'Descargar';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _EditionRow(
          edition: edition.info,
          subtitle:
              '${installed ? 'Cambios de texto' : 'Para leer sin conexión'}$size',
          action: inProgress
              ? const Text('Descargando')
              : FilledButton(
                  onPressed: disabled
                      ? null
                      : () async {
                          final finished = await ref
                              .read(bibleDownloadsProvider.notifier)
                              .download(edition);
                          if (finished && context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  '${edition.info.name} disponible sin conexión',
                                ),
                              ),
                            );
                          }
                        },
                  child: Text(label),
                ),
        ),
        if (inProgress)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: LinearProgressIndicator(
              value: ownTransfer.total > 0
                  ? ownTransfer.completed / ownTransfer.total
                  : null,
              semanticsLabel: 'Verificando libros de ${edition.info.name}',
              semanticsValue: ownTransfer.total > 0
                  ? '${ownTransfer.completed} de ${ownTransfer.total} libros'
                  : null,
            ),
          ),
        if (ownTransfer?.failed == true)
          Semantics(
            liveRegion: true,
            child: const Text(
              'Se interrumpió la descarga. Puedes retomarla desde el último libro verificado.',
            ),
          ),
      ],
    );
  }
}

class _EditionRow extends StatelessWidget {
  const _EditionRow({
    required this.edition,
    required this.subtitle,
    required this.action,
  });

  final BibleEdition edition;
  final String subtitle;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: context.appColors.divider)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(edition.name, style: theme.textTheme.titleMedium),
                      Text(subtitle, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                action,
              ],
            ),
            if (edition.credit.isNotEmpty)
              Text(edition.credit, style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}

String _downloadSize(int bytes) => bytes >= 1000000
    ? '${(bytes / 1000000).toStringAsFixed(1).replaceAll('.', ',')} MB'
    : '${(bytes / 1000).ceil()} kB';
