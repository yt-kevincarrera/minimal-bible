import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/models.dart';
import '../data/reference.dart';
import '../state/providers.dart';
import '../theme.dart';
import 'tv_reader.dart';
import 'tv_shell.dart' show tvChooseChapter;
import 'tv_widgets.dart';

class TvSearch extends ConsumerStatefulWidget {
  const TvSearch({super.key});
  @override
  ConsumerState<TvSearch> createState() => _TvSearchState();
}

class _TvSearchState extends ConsumerState<TvSearch> {
  final _query = TextEditingController();
  final _inputFocus = FocusNode();
  final _firstResult = FocusNode();
  Timer? _debounce;
  bool _filters = false;
  String _mode = 'all';
  @override
  void initState() {
    super.initState();
    _query.text = ref.read(searchQueryProvider);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    _inputFocus.dispose();
    _firstResult.dispose();
    super.dispose();
  }

  void _search(String value, {bool remember = false}) {
    _debounce?.cancel();
    if (remember) {
      ref.read(searchQueryProvider.notifier).state = value;
      ref.read(recentSearchesProvider.notifier).add(value);
      _firstResult.requestFocus();
    } else {
      _debounce = Timer(
        const Duration(milliseconds: 200),
        () => ref.read(searchQueryProvider.notifier).state = value,
      );
    }
  }

  void _recent(String query) {
    _query.text = query;
    _search(query, remember: true);
  }

  Future<void> _topic(Topic topic) async {
    try {
      final repo = await ref.read(repositoryProvider.future);
      final verses = await repo.versesByRefs(topic.refs);
      if (!mounted) return;
      await tvPanel<void>(context, topic.title, [
        for (final verse in verses)
          TvButton(
            label: '${verse.reference}\n${verse.text}',
            onPressed: () {
              Navigator.pop(context);
              openTvReader(
                context,
                bookId: verse.bookId,
                chapter: verse.chapter,
                verse: verse.verse,
              );
            },
          ),
      ]);
    } catch (_) {
      if (mounted) tvMessage(context, 'No se pudieron abrir los pasajes.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = ref.watch(searchQueryProvider);
    final books = ref.watch(booksProvider).valueOrNull ?? const <Book>[];
    final topics = ref.watch(topicsProvider).valueOrNull ?? const <Topic>[];
    final reference = parseReference(query, books);
    final matches = query.trim().length < 2
        ? const <Topic>[]
        : matchTopics(query, topics);
    final scope = ref.watch(searchScopeProvider);
    final phrase = ref.watch(searchPhraseProvider);
    final results = ref.watch(searchResultsProvider);
    final recent = ref.watch(recentSearchesProvider);
    var first = true;
    Widget resultButton({
      required String label,
      required VoidCallback onPressed,
    }) {
      final node = first ? _firstResult : null;
      first = false;
      return Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
        child: TvButton(label: label, focusNode: node, onPressed: onPressed),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Encuentra lo que buscas.',
          style: Theme.of(context).textTheme.displayMedium,
        ),
        const SizedBox(height: 20),
        TextField(
          controller: _query,
          focusNode: _inputFocus,
          autofocus: true,
          style: const TextStyle(fontSize: 26),
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: 'Jn 3:16, fe o ansiedad',
            suffixIcon: IconButton(
              tooltip: 'Limpiar búsqueda',
              icon: const Icon(Icons.close),
              onPressed: () {
                _query.clear();
                _search('', remember: true);
                _inputFocus.requestFocus();
              },
            ),
          ),
          onChanged: _search,
          onSubmitted: (v) => _search(v, remember: true),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final m in [
              ('all', 'Todo'),
              ('reference', 'Ir a cita'),
              ('text', 'Texto'),
              ('topics', 'Temas y pasajes'),
            ])
              TvButton(
                label: m.$2,
                selected: m.$1 == _mode,
                onPressed: () => setState(() => _mode = m.$1),
              ),
            TvButton(
              label: scope != SearchScope.all || phrase
                  ? 'Filtros activos'
                  : 'Filtros',
              icon: Icons.tune,
              selected: _filters,
              onPressed: () => setState(() => _filters = !_filters),
            ),
            TvButton(
              label: 'Cómo buscar',
              icon: Icons.help_outline,
              onPressed: () => tvPanel<void>(context, 'Citas, palabras y temas', [
                const Text(
                  'Puedes escribir Juan 3:16, Jn 3:16 o el nombre de un libro.\n\nLa búsqueda de texto no necesita tildes: jesus encuentra Jesús.\n\nUsa Frase exacta para buscar palabras consecutivas. Los filtros de testamento se aplican a los resultados de texto.\n\nTambién puedes buscar un tema, como ansiedad o la parábola del sembrador.',
                  style: TextStyle(fontSize: 23, height: 1.5),
                ),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final b in books)
                      Text(
                        '${b.abbr}: ${b.name}',
                        style: const TextStyle(fontSize: 19),
                      ),
                  ],
                ),
              ]),
            ),
          ],
        ),
        if (_filters) ...[
          const SizedBox(height: 14),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final s in [
                (SearchScope.all, 'Toda la Biblia'),
                (SearchScope.oldT, 'Antiguo'),
                (SearchScope.newT, 'Nuevo'),
              ])
                TvButton(
                  label: s.$2,
                  selected: scope == s.$1,
                  onPressed: () =>
                      ref.read(searchScopeProvider.notifier).state = s.$1,
                ),
              TvButton(
                label: 'Frase exacta: ${phrase ? 'sí' : 'no'}',
                selected: phrase,
                onPressed: () =>
                    ref.read(searchPhraseProvider.notifier).state = !phrase,
              ),
            ],
          ),
        ],
        const SizedBox(height: 18),
        Expanded(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (query.trim().length < 2) ...[
                  if (recent.isNotEmpty) ...[
                    Text(
                      'Búsquedas recientes',
                      style: TextStyle(
                        fontSize: 20,
                        color: context.appColors.inkSoft,
                      ),
                    ),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        for (final q in recent)
                          TvButton(
                            label: q,
                            icon: Icons.history,
                            onPressed: () => _recent(q),
                          ),
                        TvButton(
                          label: 'Borrar historial',
                          onPressed: () =>
                              ref.read(recentSearchesProvider.notifier).clear(),
                        ),
                      ],
                    ),
                    const SizedBox(height: 22),
                  ],
                  const Text(
                    'Explorar por temas',
                    style: TextStyle(fontFamily: 'CrimsonPro', fontSize: 30),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      for (final t in topics)
                        TvButton(label: t.title, onPressed: () => _topic(t)),
                    ],
                  ),
                ] else ...[
                  if (reference != null &&
                      (_mode == 'all' || _mode == 'reference'))
                    resultButton(
                      label:
                          'Ir a ${reference.book.name}${reference.chapter == null ? '' : ' ${reference.chapter}'}${reference.verse == null ? '' : ':${reference.verse}'} →',
                      onPressed: () {
                        ref.read(recentSearchesProvider.notifier).add(query);
                        if (reference.isBookOnly) {
                          tvChooseChapter(
                            context,
                            reference.book,
                            (c) => openTvReader(
                              context,
                              bookId: reference.book.id,
                              chapter: c,
                            ),
                          );
                        } else {
                          openTvReader(
                            context,
                            bookId: reference.book.id,
                            chapter: reference.chapter!,
                            verse: reference.verse,
                          );
                        }
                      },
                    ),
                  if (_mode == 'reference' && reference == null)
                    const Text(
                      'Escribe una cita como Jn 3:16 o el nombre de un libro.',
                      style: TextStyle(fontSize: 24),
                    ),
                  if (_mode == 'all' || _mode == 'topics') ...[
                    for (final topic in matches)
                      resultButton(
                        label: 'Tema · ${topic.title} →',
                        onPressed: () => _topic(topic),
                      ),
                    if (_mode == 'topics' && matches.isEmpty)
                      const Text(
                        'No se encontraron temas. Prueba otras palabras.',
                        style: TextStyle(fontSize: 24),
                      ),
                  ],
                  if (_mode == 'all' || _mode == 'text')
                    results.when(
                      loading: () =>
                          const Center(child: CircularProgressIndicator()),
                      error: (_, _) => TvButton(
                        label: 'No se pudo buscar. Reintentar',
                        onPressed: () => ref.invalidate(searchResultsProvider),
                      ),
                      data: (hits) => Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '${hits.length} resultados${hits.length == 200 ? ' (primeras coincidencias)' : ''}',
                            style: TextStyle(
                              fontSize: 18,
                              color: context.appColors.inkSoft,
                            ),
                          ),
                          const SizedBox(height: 12),
                          if (hits.isEmpty)
                            const Text(
                              'Prueba otras palabras o cambia los filtros.',
                              style: TextStyle(fontSize: 23),
                            ),
                          for (final hit in hits)
                            resultButton(
                              label: '${hit.reference}\n${hit.text}',
                              onPressed: () {
                                ref
                                    .read(recentSearchesProvider.notifier)
                                    .add(query);
                                openTvReader(
                                  context,
                                  bookId: hit.bookId,
                                  chapter: hit.chapter,
                                  verse: hit.verse,
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
