import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../data/models.dart';
import '../state/providers.dart';
import '../state/tts_controller.dart';
import '../theme.dart';
import 'tv_audio.dart';
import 'tv_platform.dart';
import 'tv_shell.dart' show tvChooseChapter;
import 'tv_widgets.dart';

void openTvReader(
  BuildContext context, {
  required int bookId,
  required int chapter,
  int? verse,
  bool play = false,
}) {
  Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) =>
          TvReader(bookId: bookId, chapter: chapter, verse: verse, play: play),
    ),
  );
}

class TvReader extends ConsumerStatefulWidget {
  const TvReader({
    super.key,
    required this.bookId,
    required this.chapter,
    this.verse,
    this.play = false,
  });
  final int bookId, chapter;
  final int? verse;
  final bool play;
  @override
  ConsumerState<TvReader> createState() => _TvReaderState();
}

class _TvReaderState extends ConsumerState<TvReader>
    with WidgetsBindingObserver {
  late int _bookId, _chapter;
  int _index = 0;
  int? _wantedVerse;
  List<Verse> _verses = const [];
  final _nodes = <int, FocusNode>{};
  final _verseScroll = ScrollController();
  final _viewportKey = GlobalKey();
  final _selection = <int>{};
  bool _selecting = false,
      _positionLoaded = false,
      _needsFocus = true,
      _audioBusy = false,
      _autoplay = false;
  SharedPreferences? _prefs;
  Timer? _saveTimer;
  late final VoidCallback _removeMedia;
  DateTime? _readingSince;
  @override
  void initState() {
    super.initState();
    _bookId = widget.bookId;
    _chapter = widget.chapter;
    _wantedVerse = widget.verse;
    _autoplay = widget.play;
    WidgetsBinding.instance.addObserver(this);
    _readingSince = DateTime.now();
    _removeMedia = TvPlatform.listen((command) async {
      if (!mounted) return;
      final ctrl = ref.read(ttsControllerProvider.notifier);
      if (command == 'pause') {
        await ctrl.pause();
        return;
      }
      if (command == 'stop') {
        await ctrl.stop();
        return;
      }
      if (ModalRoute.of(context)?.isCurrent != true) return;
      switch (command) {
        case 'play':
          await _play(playOnly: true);
        case 'toggle':
          await _play();
        case 'next':
          await ctrl.next();
        case 'previous':
          await ctrl.previous();
      }
    });
    _loadPosition();
  }

  Future<void> _loadPosition() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    if (!mounted) return;
    _prefs = prefs;
    try {
      final positions =
          json.decode(prefs.getString('tv_resume_verses') ?? '{}')
              as Map<String, dynamic>;
      _wantedVerse ??= positions['$_bookId:$_chapter'] as int?;
    } catch (_) {
      /* Reading still works if a position preference is malformed. */
    }
    setState(() => _positionLoaded = true);
    _visit();
    if (ref.read(keepAwakeProvider)) WakelockPlus.enable();
  }

  void _visit() {
    final book = ref
        .read(booksProvider)
        .valueOrNull
        ?.where((b) => b.id == _bookId)
        .firstOrNull;
    ref
        .read(readingProgressProvider.notifier)
        .visit(_bookId, _chapter, totalChapters: book?.chapterCount);
  }

  void _savePosition() {
    final prefs = _prefs;
    if (prefs == null || _verses.isEmpty) return;
    Map<String, dynamic> map;
    try {
      map =
          json.decode(prefs.getString('tv_resume_verses') ?? '{}')
              as Map<String, dynamic>;
    } catch (_) {
      map = {};
    }
    map['$_bookId:$_chapter'] = _verses[_index].verse;
    unawaited(prefs.setString('tv_resume_verses', json.encode(map)));
  }

  void _recordTime() {
    if (_readingSince == null || _prefs == null) return;
    final seconds = DateTime.now().difference(_readingSince!).inSeconds;
    _readingSince = null;
    if (seconds > 0) {
      unawaited(
        _prefs!.setInt(
          'reading_seconds',
          (_prefs!.getInt('reading_seconds') ?? 0) + seconds,
        ),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _readingSince = DateTime.now();
      ref.invalidate(tvVoiceProvider);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _savePosition();
      _recordTime();
    }
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _savePosition();
    _recordTime();
    _removeMedia();
    _verseScroll.dispose();
    WidgetsBinding.instance.removeObserver(this);
    for (final node in _nodes.values) {
      node.dispose();
    }
    WakelockPlus.disable();
    super.dispose();
  }

  Future<void> _play({bool force = false, bool playOnly = false}) async {
    if (_audioBusy || _verses.isEmpty) return;
    _audioBusy = true;
    try {
      await tvPlayVerse(
        context,
        ref,
        _bookId,
        _chapter,
        _verses,
        _index,
        force: force,
        playOnly: playOnly,
      );
    } finally {
      _audioBusy = false;
    }
  }

  void _changeChapter(int bookId, int chapter, {int? verse}) {
    _saveTimer?.cancel();
    _savePosition();
    for (final node in _nodes.values) {
      node.dispose();
    }
    _nodes.clear();
    setState(() {
      _bookId = bookId;
      _chapter = chapter;
      _wantedVerse = verse;
      _verses = const [];
      _index = 0;
      _needsFocus = true;
      _selecting = false;
      _selection.clear();
    });
    _visit();
  }

  void _focusVerse(int index) {
    if (_verses.isEmpty) return;
    final clamped = index.clamp(0, _verses.length - 1);
    _nodes[_verses[clamped].id]?.requestFocus();
  }

  bool _scrollLongVerse(int index, bool down) {
    final target = _nodes[_verses[index].id]?.context?.findRenderObject();
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (!_verseScroll.hasClients ||
        target is! RenderBox ||
        viewport is! RenderBox) {
      return false;
    }
    final top = target.localToGlobal(Offset.zero).dy;
    final viewTop = viewport.localToGlobal(Offset.zero).dy;
    final hidden = down
        ? top + target.size.height > viewTop + viewport.size.height + 4
        : top < viewTop - 4;
    if (!hidden) return false;
    final next =
        (_verseScroll.offset + viewport.size.height * (down ? .65 : -.65))
            .clamp(0.0, _verseScroll.position.maxScrollExtent);
    if (next == _verseScroll.offset) return false;
    _verseScroll.jumpTo(next);
    return true;
  }

  void _chooseChapter() {
    final book = ref
        .read(booksProvider)
        .valueOrNull
        ?.where((b) => b.id == _bookId)
        .firstOrNull;
    if (book != null) {
      tvChooseChapter(context, book, (c) => _changeChapter(_bookId, c));
    }
  }

  void _chapterStep(int delta) {
    final books = ref.read(booksProvider).valueOrNull ?? const <Book>[];
    final idx = books.indexWhere((b) => b.id == _bookId);
    if (idx < 0) return;
    var target = _chapter + delta;
    if (target > books[idx].chapterCount) {
      if (idx + 1 < books.length) _changeChapter(books[idx + 1].id, 1);
    } else if (target < 1) {
      if (idx > 0) {
        _changeChapter(books[idx - 1].id, books[idx - 1].chapterCount);
      }
    } else {
      _changeChapter(_bookId, target);
    }
  }

  Future<void> _actions() async {
    if (_verses.isEmpty) return;
    final ids = _selection.isEmpty ? [_verses[_index].id] : _selection.toList();
    final c = ChapterRef(_bookId, _chapter);
    final favorites = ref.read(chapterFavoritesProvider(c)).valueOrNull ?? {};
    final removeFavorites = ids.every(favorites.contains);
    final book = ref
        .read(booksProvider)
        .valueOrNull
        ?.where((b) => b.id == _bookId)
        .firstOrNull;
    final title = ids.length > 1
        ? '${ids.length} versículos'
        : '${book?.name} $_chapter:${_verses[_index].verseLabel}';
    await tvPanel<void>(context, title, [
      if (ids.length == 1)
        Text(
          _verses[_index].text,
          style: const TextStyle(
            fontFamily: 'CrimsonPro',
            fontSize: 29,
            height: 1.4,
          ),
        ),
      TvButton(
        label: 'Escuchar desde aquí',
        icon: Icons.play_arrow,
        onPressed: () {
          Navigator.pop(context);
          _play(force: true);
        },
      ),
      TvButton(
        label: removeFavorites ? 'Quitar de favoritos' : 'Guardar en favoritos',
        icon: Icons.favorite_border,
        onPressed: () async {
          Navigator.pop(context);
          await _mutate(() async {
            final repo = await ref.read(repositoryProvider.future);
            final id = await repo.favoritesId();
            if (removeFavorites) {
              await repo.removeVersesFromCollection(
                id,
                await repo.passageReferences(ids),
              );
            } else {
              await repo.addVersesToCollection(id, ids);
            }
          });
        },
      ),
      TvButton(
        label: 'Añadir a biblioteca',
        icon: Icons.playlist_add,
        onPressed: () {
          Navigator.pop(context);
          _addToLibrary(ids);
        },
      ),
      TvButton(
        label: 'Resaltar con color',
        icon: Icons.format_color_fill,
        onPressed: () {
          Navigator.pop(context);
          _highlight(ids);
        },
      ),
      TvButton(
        label: 'Quitar resaltado',
        icon: Icons.format_color_reset,
        onPressed: () {
          Navigator.pop(context);
          _mutate(() async {
            final repo = await ref.read(repositoryProvider.future);
            await repo.removeHighlights(await repo.passageReferences(ids));
          });
        },
      ),
      TvButton(
        label: _selecting
            ? 'Terminar selección'
            : 'Seleccionar varios versículos',
        icon: Icons.checklist,
        onPressed: () {
          Navigator.pop(context);
          setState(() {
            _selecting = !_selecting;
            if (_selecting) {
              _selection.add(_verses[_index].id);
            } else {
              _selection.clear();
            }
          });
        },
      ),
      TvButton(
        label: 'Compartir texto',
        icon: Icons.share_outlined,
        onPressed: () async {
          Navigator.pop(context);
          final text = _verses
              .where((v) => ids.contains(v.id))
              .map((v) => '${book?.name} $_chapter:${v.verseLabel}\n${v.text}')
              .join('\n\n');
          await Clipboard.setData(ClipboardData(text: text));
          try {
            await Share.share(text);
          } catch (_) {
            if (mounted) {
              tvMessage(
                context,
                'Texto copiado. No hay una aplicación para compartir disponible.',
              );
            }
          }
        },
      ),
    ]);
  }

  Future<void> _mutate(Future<void> Function() operation) async {
    try {
      await operation();
      if (!mounted) return;
      ref.invalidate(chapterFavoritesProvider(ChapterRef(_bookId, _chapter)));
      ref.invalidate(chapterHighlightsProvider(ChapterRef(_bookId, _chapter)));
      ref.invalidate(collectionsProvider);
      ref.invalidate(collectionVersesProvider);
      ref.invalidate(highlightCountsProvider);
      ref.invalidate(versesByColorProvider);
      ref.invalidate(savedVerseCountProvider);
      tvMessage(context, 'Guardado');
    } catch (_) {
      if (mounted) {
        tvMessage(context, 'No se pudo guardar. Vuelve a intentarlo.');
      }
    }
  }

  Future<void> _addToLibrary(List<int> ids) async {
    final collections = await ref.read(collectionsProvider.future);
    if (!mounted) return;
    await tvPanel<void>(context, 'Añadir a biblioteca', [
      for (final c in collections)
        TvButton(
          label: c.name,
          onPressed: () {
            Navigator.pop(context);
            _mutate(
              () async => (await ref.read(
                repositoryProvider.future,
              )).addVersesToCollection(c.id, ids),
            );
          },
        ),
      TvButton(
        label: 'Nueva biblioteca',
        icon: Icons.add,
        onPressed: () async {
          Navigator.pop(context);
          final name = await tvPrompt(context, 'Nueva biblioteca');
          if (name == null || name.isEmpty || !mounted) return;
          await _mutate(() async {
            final repo = await ref.read(repositoryProvider.future);
            final id = await repo.createCollection(name);
            await repo.addVersesToCollection(id, ids);
          });
        },
      ),
    ]);
  }

  void _highlight(List<int> ids) {
    final values = <int>{
      for (var i = 0; i < highlightSwatches.length; i++) i,
      ...ref.read(customHighlightsProvider),
    };
    tvPanel<void>(context, 'Color del resaltado', [
      for (final value in values)
        TvButton(
          label: highlightNameFor(value),
          icon: Icons.circle,
          onPressed: () {
            Navigator.pop(context);
            _mutate(
              () async => (await ref.read(
                repositoryProvider.future,
              )).setHighlight(ids, value),
            );
          },
        ),
      TvButton(
        label: 'Color personalizado (#RRGGBB)',
        onPressed: () async {
          Navigator.pop(context);
          final hex = await tvPrompt(
            context,
            'Color hexadecimal',
            initial: '#F2D34E',
          );
          if (hex == null || !mounted) return;
          if (!RegExp(r'^#?[0-9a-fA-F]{6}$').hasMatch(hex)) {
            tvMessage(
              context,
              'Escribe seis dígitos de color, por ejemplo #F2D34E.',
            );
            return;
          }
          final color = Color(
            0xFF000000 | int.parse(hex.replaceFirst('#', ''), radix: 16),
          );
          final value = await ref
              .read(customHighlightsProvider.notifier)
              .add(color);
          await _mutate(
            () async => (await ref.read(
              repositoryProvider.future,
            )).setHighlight(ids, value),
          );
        },
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final chapterRef = ChapterRef(_bookId, _chapter);
    final audio = ref.watch(ttsControllerProvider);
    final book = ref.watch(bookProvider(_bookId)).valueOrNull;
    final scale = ref.watch(fontScaleProvider);
    final lineHeight = ref.watch(lineHeightProvider);
    final highlights =
        ref.watch(chapterHighlightsProvider(chapterRef)).valueOrNull ?? {};
    final favorites =
        ref.watch(chapterFavoritesProvider(chapterRef)).valueOrNull ?? {};
    ref.listen(
      keepAwakeProvider,
      (_, value) => value ? WakelockPlus.enable() : WakelockPlus.disable(),
    );
    ref.listen(ttsControllerProvider, (_, value) {
      if (value.error != null && ModalRoute.of(context)?.isCurrent == true) {
        tvMessage(context, value.error!);
      }
    });
    return TvFrame(
      reader: true,
      child: !_positionLoaded
          ? const Center(child: CircularProgressIndicator())
          : ref
                .watch(chapterProvider(chapterRef))
                .when(
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (_, _) => TvButton(
                    label: 'No se pudo abrir el capítulo. Reintentar',
                    onPressed: () =>
                        ref.invalidate(chapterProvider(chapterRef)),
                  ),
                  data: (verses) {
                    _verses = verses;
                    if (_needsFocus && verses.isNotEmpty) {
                      _index = mathIndex(verses, _wantedVerse);
                      _needsFocus = false;
                      for (final v in verses) {
                        _nodes.putIfAbsent(
                          v.id,
                          () => FocusNode(
                            debugLabel: 'Versículo ${v.verseLabel}',
                          ),
                        );
                      }
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (!mounted) return;
                        _focusVerse(_index);
                        if (_autoplay) {
                          _autoplay = false;
                          _play();
                        }
                      });
                    }
                    if (verses.isEmpty) {
                      return const Center(
                        child: Text(
                          'No hay texto disponible para este capítulo.',
                        ),
                      );
                    }
                    final headings =
                        ref
                            .watch(chapterHeadingsProvider(chapterRef))
                            .valueOrNull ??
                        {};
                    return Column(
                      children: [
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 230,
                                child: SingleChildScrollView(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${book?.testament == 'OT' ? 'ANTIGUO' : 'NUEVO'} TESTAMENTO',
                                        style: TextStyle(
                                          fontSize: 16,
                                          letterSpacing: 1,
                                          color: colors.inkSoft,
                                        ),
                                      ),
                                      Text(
                                        book?.name ?? '',
                                        style: TextStyle(
                                          fontSize: 22,
                                          color: colors.inkSoft,
                                        ),
                                      ),
                                      ExcludeSemantics(
                                        child: Text(
                                          '$_chapter',
                                          style: TextStyle(
                                            fontFamily: 'CrimsonPro',
                                            fontSize: 120,
                                            height: 1.1,
                                            color: colors.accent,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        headings.values.firstOrNull ??
                                            book?.name ??
                                            '',
                                        style: TextStyle(
                                          fontFamily: 'CrimsonPro',
                                          fontSize: 36,
                                          height: 1.1,
                                          color: colors.ink,
                                        ),
                                      ),
                                      const SizedBox(height: 22),
                                      TvButton(
                                        label: 'Elegir capítulo',
                                        onPressed: _chooseChapter,
                                      ),
                                      const SizedBox(height: 14),
                                      Text(
                                        'Versículo ${verses[_index].verseLabel} de ${verses.last.endVerse ?? verses.last.verse}',
                                        style: TextStyle(
                                          fontSize: 18,
                                          color: colors.inkSoft,
                                        ),
                                      ),
                                      if (_selecting) ...[
                                        const SizedBox(height: 14),
                                        TvButton(
                                          label:
                                              'Acciones (${_selection.length})',
                                          onPressed: _actions,
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 28),
                              Expanded(
                                child: SingleChildScrollView(
                                  key: _viewportKey,
                                  controller: _verseScroll,
                                  child: Column(
                                    children: [
                                      for (var i = 0; i < verses.length; i++)
                                        Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                            4,
                                            4,
                                            4,
                                            16,
                                          ),
                                          child: TvButton(
                                            focusNode: _nodes[verses[i].id],
                                            alignAtStart: true,
                                            selected: _selection.contains(
                                              verses[i].id,
                                            ),
                                            onFocus: (focused) {
                                              if (focused) {
                                                setState(() => _index = i);
                                                _saveTimer?.cancel();
                                                _saveTimer = Timer(
                                                  const Duration(
                                                    milliseconds: 400,
                                                  ),
                                                  _savePosition,
                                                );
                                              }
                                            },
                                            onKey: (event) {
                                              if (event is! KeyDownEvent &&
                                                  event is! KeyRepeatEvent) {
                                                return KeyEventResult.ignored;
                                              }
                                              if (event.logicalKey ==
                                                  LogicalKeyboardKey.arrowUp) {
                                                if (_scrollLongVerse(
                                                  i,
                                                  false,
                                                )) {
                                                  return KeyEventResult.handled;
                                                }
                                                _focusVerse(i - 1);
                                                return KeyEventResult.handled;
                                              }
                                              if (event.logicalKey ==
                                                  LogicalKeyboardKey
                                                      .arrowDown) {
                                                if (_scrollLongVerse(i, true)) {
                                                  return KeyEventResult.handled;
                                                }
                                                if (i < verses.length - 1) {
                                                  _focusVerse(i + 1);
                                                  return KeyEventResult.handled;
                                                }
                                              }
                                              if (event.logicalKey ==
                                                  LogicalKeyboardKey
                                                      .arrowRight) {
                                                _chooseChapter();
                                                return KeyEventResult.handled;
                                              }
                                              if (event.logicalKey ==
                                                  LogicalKeyboardKey
                                                      .arrowLeft) {
                                                tvPanel<void>(
                                                  context,
                                                  'Navegación',
                                                  [
                                                    for (final item in [
                                                      ('home', 'Inicio'),
                                                      (
                                                        'search',
                                                        'Búsqueda rápida',
                                                      ),
                                                      ('books', 'Libros'),
                                                      ('saved', 'Guardados'),
                                                      ('settings', 'Ajustes'),
                                                    ])
                                                      TvButton(
                                                        label: item.$2,
                                                        onPressed: () {
                                                          Navigator.pop(
                                                            context,
                                                          );
                                                          tvNavigate(
                                                            context,
                                                            ref,
                                                            item.$1,
                                                          );
                                                        },
                                                      ),
                                                    TvButton(
                                                      label: 'Ayuda del mando',
                                                      onPressed: () {
                                                        Navigator.pop(context);
                                                        tvHelp(context);
                                                      },
                                                    ),
                                                  ],
                                                );
                                                return KeyEventResult.handled;
                                              }
                                              return KeyEventResult.ignored;
                                            },
                                            onPressed: () {
                                              _index = i;
                                              if (_selecting) {
                                                setState(() {
                                                  if (!_selection.add(
                                                    verses[i].id,
                                                  )) {
                                                    _selection.remove(
                                                      verses[i].id,
                                                    );
                                                  }
                                                });
                                              } else {
                                                _actions();
                                              }
                                            },
                                            child: Semantics(
                                              label:
                                                  '${book?.name} $_chapter:${verses[i].verseLabel}${favorites.contains(verses[i].id) ? ', favorito' : ''}${_selection.contains(verses[i].id) ? ', seleccionado' : ''}${audio.isFor(_bookId, _chapter) && audio.verse == verses[i].verse ? ', ${audio.status == TtsStatus.playing ? 'reproduciendo' : 'en pausa'}' : ''}',
                                              child: Row(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  SizedBox(
                                                    width: 36,
                                                    child: Text(
                                                      verses[i].verseLabel,
                                                      style: TextStyle(
                                                        fontSize: 18,
                                                        color: colors.accent,
                                                      ),
                                                    ),
                                                  ),
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Text(
                                                          verses[i].text,
                                                          style: TextStyle(
                                                            fontFamily:
                                                                'CrimsonPro',
                                                            fontSize:
                                                                32 * scale,
                                                            height:
                                                                (lineHeight *
                                                                        .75)
                                                                    .clamp(
                                                                      1.1,
                                                                      1.8,
                                                                    ),
                                                            color: colors.ink,
                                                            backgroundColor:
                                                                highlights
                                                                    .containsKey(
                                                                      verses[i]
                                                                          .id,
                                                                    )
                                                                ? highlightColorFor(
                                                                    highlights[verses[i]
                                                                        .id]!,
                                                                    Theme.of(
                                                                          context,
                                                                        ).brightness ==
                                                                        Brightness
                                                                            .dark,
                                                                  ).withValues(
                                                                    alpha: .3,
                                                                  )
                                                                : null,
                                                          ),
                                                        ),
                                                        if (audio.isFor(
                                                              _bookId,
                                                              _chapter,
                                                            ) &&
                                                            audio.verse ==
                                                                verses[i].verse)
                                                          Padding(
                                                            padding:
                                                                const EdgeInsets.only(
                                                                  top: 12,
                                                                ),
                                                            child: Text(
                                                              audio.status ==
                                                                      TtsStatus
                                                                          .playing
                                                                  ? '▶ REPRODUCIENDO'
                                                                  : '❚❚ EN PAUSA',
                                                              style: TextStyle(
                                                                fontSize: 17,
                                                                color: colors
                                                                    .accent,
                                                              ),
                                                            ),
                                                          ),
                                                        if (_selection.contains(
                                                          verses[i].id,
                                                        ))
                                                          const Text(
                                                            '✓ Seleccionado',
                                                            style: TextStyle(
                                                              fontSize: 18,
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
                                      Wrap(
                                        spacing: 16,
                                        runSpacing: 16,
                                        children: [
                                          TvButton(
                                            label: 'Capítulo anterior',
                                            onPressed: () => _chapterStep(-1),
                                          ),
                                          TvButton(
                                            label: 'Capítulo siguiente',
                                            onPressed: () => _chapterStep(1),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (audio.isActive)
                          Padding(
                            padding: const EdgeInsets.only(top: 14),
                            child: Wrap(
                              spacing: 12,
                              runSpacing: 12,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                TvButton(
                                  label: 'Anterior',
                                  icon: Icons.skip_previous,
                                  onPressed: () => ref
                                      .read(ttsControllerProvider.notifier)
                                      .previous(),
                                ),
                                TvButton(
                                  label: audio.status == TtsStatus.playing
                                      ? 'Pausar'
                                      : 'Reanudar',
                                  icon: audio.status == TtsStatus.playing
                                      ? Icons.pause
                                      : Icons.play_arrow,
                                  onPressed: () => ref
                                      .read(ttsControllerProvider.notifier)
                                      .toggle(),
                                ),
                                TvButton(
                                  label: 'Siguiente',
                                  icon: Icons.skip_next,
                                  onPressed: () => ref
                                      .read(ttsControllerProvider.notifier)
                                      .next(),
                                ),
                                TvButton(
                                  label:
                                      'Ir al audio ${audio.chapter}:${audio.verse}',
                                  onPressed: () => _changeChapter(
                                    audio.bookId!,
                                    audio.chapter!,
                                    verse: audio.verse,
                                  ),
                                ),
                                TvButton(
                                  label: 'Voz y velocidad',
                                  onPressed: () => tvVoicePanel(context, ref),
                                ),
                                TvButton(
                                  label: 'Detener',
                                  onPressed: () => ref
                                      .read(ttsControllerProvider.notifier)
                                      .stop(),
                                ),
                              ],
                            ),
                          ),
                      ],
                    );
                  },
                ),
    );
  }
}

int mathIndex(List<Verse> verses, int? wanted) {
  final index = verses.indexWhere(
    (v) =>
        wanted != null &&
        v.verse <= wanted &&
        wanted <= (v.endVerse ?? v.verse),
  );
  return index < 0 ? 0 : index;
}
