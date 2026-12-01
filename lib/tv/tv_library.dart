import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/models.dart';
import '../state/providers.dart';
import '../theme.dart';
import 'tv_reader.dart';
import 'tv_widgets.dart';

class TvLibrary extends ConsumerWidget {
  const TvLibrary({super.key});
  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    Collection? collection,
  ) async {
    final name = await tvPrompt(
      context,
      collection == null ? 'Nueva biblioteca' : 'Renombrar biblioteca',
      initial: collection?.name ?? '',
    );
    if (name == null || name.isEmpty || !context.mounted) return;
    try {
      final repo = await ref.read(repositoryProvider.future);
      if (collection == null) {
        await repo.createCollection(name);
      } else {
        await repo.renameCollection(collection.id, name);
      }
      ref.invalidate(collectionsProvider);
    } catch (_) {
      if (context.mounted) {
        tvMessage(context, 'No se pudo guardar la biblioteca.');
      }
    }
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    Collection c,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Borrar biblioteca'),
        content: Text(
          'Se borrará «${c.name}» y sus referencias guardadas. Los versículos seguirán en la Biblia.',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Borrar biblioteca'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      await (await ref.read(repositoryProvider.future)).deleteCollection(c.id);
      ref.invalidate(collectionsProvider);
    } catch (_) {
      if (context.mounted) {
        tvMessage(context, 'No se pudo borrar la biblioteca.');
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final collections = ref.watch(collectionsProvider);
    final counts = ref.watch(highlightCountsProvider).valueOrNull ?? {};
    return ListView(
      padding: const EdgeInsets.all(4),
      children: [
        Text(
          'Pasajes que te acompañan.',
          style: Theme.of(context).textTheme.displayMedium,
        ),
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.centerLeft,
          child: TvButton(
            label: 'Nueva biblioteca',
            icon: Icons.add,
            onPressed: () => _edit(context, ref, null),
          ),
        ),
        const SizedBox(height: 18),
        collections.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => TvButton(
            label: 'No se pudieron cargar las bibliotecas. Reintentar',
            onPressed: () => ref.invalidate(collectionsProvider),
          ),
          data: (items) => Column(
            children: [
              for (final c in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Row(
                    children: [
                      Expanded(
                        child: TvButton(
                          label: '${c.name} · ${c.verseCount} versículos',
                          icon: c.isFavorites
                              ? Icons.favorite_border
                              : Icons.library_books_outlined,
                          onPressed: () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => _TvSavedPage(collection: c),
                            ),
                          ),
                        ),
                      ),
                      if (!c.isFavorites) ...[
                        const SizedBox(width: 14),
                        TvButton(
                          label: 'Renombrar',
                          onPressed: () => _edit(context, ref, c),
                        ),
                        const SizedBox(width: 14),
                        TvButton(
                          label: 'Borrar',
                          onPressed: () => _delete(context, ref, c),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Text('Por color', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 14),
        Wrap(
          spacing: 14,
          runSpacing: 14,
          children: [
            for (final entry in counts.entries)
              TvButton(
                label: '${highlightNameFor(entry.key)} · ${entry.value}',
                icon: Icons.circle,
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => _TvSavedPage(color: entry.key),
                  ),
                ),
              ),
          ],
        ),
        if (counts.isEmpty)
          const Text(
            'Los versículos resaltados aparecerán aquí.',
            style: TextStyle(fontSize: 22),
          ),
      ],
    );
  }
}

class _TvSavedPage extends ConsumerWidget {
  const _TvSavedPage({this.collection, this.color});
  final Collection? collection;
  final int? color;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final values = collection != null
        ? ref.watch(collectionVersesProvider(collection!.id))
        : ref.watch(versesByColorProvider(color!));
    return TvFrame(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            collection?.name ?? highlightNameFor(color!),
            style: Theme.of(context).textTheme.displayMedium,
          ),
          const SizedBox(height: 20),
          Expanded(
            child: values.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (_, _) => TvButton(
                label: 'No se pudieron abrir los guardados. Reintentar',
                onPressed: () {
                  if (collection != null) {
                    ref.invalidate(collectionVersesProvider(collection!.id));
                  } else {
                    ref.invalidate(versesByColorProvider(color!));
                  }
                },
              ),
              data: (verses) => verses.isEmpty
                  ? const Center(
                      child: Text('Aún no hay versículos guardados aquí.'),
                    )
                  : SingleChildScrollView(
                      child: Column(
                        children: [
                          for (final group in groupByBatch(verses))
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  TvButton(
                                    label:
                                        '${group.reference}\n${group.verses.map((v) => v.text).join('\n')}',
                                    onPressed: () {
                                      final v = group.verses.first;
                                      openTvReader(
                                        context,
                                        bookId: v.bookId,
                                        chapter: v.chapter,
                                        verse: v.verse,
                                      );
                                    },
                                  ),
                                  const SizedBox(height: 9),
                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: TvButton(
                                      label: color == null
                                          ? 'Quitar de esta biblioteca'
                                          : 'Quitar resaltado',
                                      onPressed: () async {
                                        try {
                                          final repo = await ref.read(
                                            repositoryProvider.future,
                                          );
                                          if (collection != null) {
                                            await repo
                                                .removeVersesFromCollection(
                                                  collection!.id,
                                                  group.verseIds,
                                                );
                                          } else {
                                            await repo.removeHighlights(
                                              group.verseIds,
                                            );
                                          }
                                          ref.invalidate(collectionsProvider);
                                          ref.invalidate(
                                            collectionVersesProvider,
                                          );
                                          ref.invalidate(versesByColorProvider);
                                          ref.invalidate(
                                            highlightCountsProvider,
                                          );
                                          ref.invalidate(
                                            chapterFavoritesProvider,
                                          );
                                          ref.invalidate(
                                            chapterHighlightsProvider,
                                          );
                                          ref.invalidate(
                                            savedVerseCountProvider,
                                          );
                                        } catch (_) {
                                          if (context.mounted) {
                                            tvMessage(
                                              context,
                                              'No se pudo quitar. Vuelve a intentarlo.',
                                            );
                                          }
                                        }
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
