import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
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
import '../widgets/add_to_playlist_sheet.dart';
import '../widgets/color_picker_sheet.dart';
import 'chapters_screen.dart';

class ReaderScreen extends ConsumerStatefulWidget {
  final int bookId;
  final int chapter;
  final int? verseToHighlight;

  const ReaderScreen({
    super.key,
    required this.bookId,
    required this.chapter,
    this.verseToHighlight,
  });

  @override
  ConsumerState<ReaderScreen> createState() => _ReaderScreenState();
}

class _VerseGestures {
  final LongPressGestureRecognizer longPress;
  final TapGestureRecognizer tap;
  _VerseGestures({required this.longPress, required this.tap});
  void dispose() {
    longPress.dispose();
    tap.dispose();
  }
}

/// Índice del último versículo cuya posición ([offsets], en píxeles de scroll y
/// en orden creciente) ya pasó por el borde superior del viewport, con [slack]
/// de margen. Se llama al desplazarse, así que va por búsqueda binaria en vez
/// de recorrer todos los versículos.
@visibleForTesting
int activeVerseIndex(List<double> offsets, double pixels, {double slack = 16}) {
  final limit = pixels + slack;
  var lo = 0, hi = offsets.length - 1, found = 0;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (offsets[mid] <= limit) {
      found = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return found;
}

class _ReaderScreenState extends ConsumerState<ReaderScreen> {
  final ScrollController _scroll = ScrollController();
  final Map<int, GlobalKey> _verseKeys = {}; // verse number -> key
  final Map<int, _VerseGestures> _gestures = {}; // verse id -> recognizers
  final Set<int> _selectedIds = {};
  bool _selectionMode = false;
  final Map<int, int> _rangeStarts = {};
  int? _activeHighlight;
  Timer? _highlightTimer;
  bool _resumeInit = false;
  bool _didInitialScroll = false;
  double? _resumeOffset;
  bool _showResume = false;
  ScrollStore? _scrollStore;
  Timer? _saveTimer;
  double? _pendingSave;
  double _lastSavedOffset = -1;

  // Navegador lateral de versículos.
  final GlobalKey _viewportKey = GlobalKey();
  List<int> _verseNumbers = const [];
  int? _previewVerse; // versículo bajo el dedo en la tira
  int? _activeVerse; // versículo actual según el scroll
  // El versículo activo se publica aparte para que al desplazarse solo se
  // repinte la tira lateral, sin reconstruir el capítulo entero.
  final ValueNotifier<int?> _railVerse = ValueNotifier<int?>(null);
  // Posición (en píxeles de scroll) de cada versículo, medida una sola vez por
  // layout: durante el scroll basta una búsqueda binaria.
  List<double> _verseOffsets = const [];
  double _offsetsExtent = -1; // maxScrollExtent con el que se midió
  double _offsetsScale = -1;
  double _offsetsLineHeight = -1;
  ReaderLayout? _offsetsLayout;
  int _lastActiveCalc = 0;
  SharedPreferences? _prefs;
  final DateTime _openedAt = DateTime.now();
  late final TtsController _ttsCtrl;
  int? _lastSpokenVerse;

  @override
  void initState() {
    super.initState();
    _activeHighlight = widget.verseToHighlight;
    _ttsCtrl = ref.read(ttsControllerProvider.notifier);
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollStore = ref.read(scrollStoreProvider.notifier);
      ref.read(sharedPrefsProvider.future).then((p) => _prefs = p);
      if (ref.read(keepAwakeProvider)) WakelockPlus.enable();
      final total = ref
          .read(booksProvider)
          .valueOrNull
          ?.where((b) => b.id == widget.bookId)
          .firstOrNull
          ?.chapterCount;
      ref
          .read(readingProgressProvider.notifier)
          .visit(widget.bookId, widget.chapter, totalChapters: total);
    });
  }

  /// Salta al versículo resaltado (búsqueda / "ir a cita") una sola vez, ya
  /// con los datos del capítulo cargados. No puede hacerse en initState porque
  /// el capítulo llega de forma asíncrona: en la primera apertura las keys de
  /// los versículos aún no existen y el scroll no encontraba el destino.
  void _maybeInitialScroll() {
    if (_didInitialScroll || _activeHighlight == null) return;
    _didInitialScroll = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollToVerse(_activeHighlight!);
      _highlightTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _activeHighlight = null);
      });
    });
  }

  void _onScroll() {
    // Oculta el botón "Continuar" cuando ya estás cerca de esa posición.
    if (_showResume &&
        _resumeOffset != null &&
        (_scroll.offset - _resumeOffset!).abs() < 80) {
      setState(() => _showResume = false);
    }
    // Guarda la posición para que el botón "Continuar" sea fiable aunque la
    // app se cierre de golpe, pero como mucho una vez por segundo: escribir en
    // disco (y codificar el JSON) mientras el dedo se mueve provoca tirones.
    _queueSave(_scroll.offset);
    _recomputeActiveVerse();
  }

  void _queueSave(double offset) {
    _pendingSave = offset;
    _saveTimer ??= Timer(const Duration(seconds: 1), _flushSave);
  }

  void _flushSave() {
    _saveTimer = null;
    final offset = _pendingSave;
    _pendingSave = null;
    if (offset == null || _scrollStore == null) return;
    if ((offset - _lastSavedOffset).abs() < 8) return;
    _lastSavedOffset = offset;
    _scrollStore!.save(widget.bookId, widget.chapter, offset);
  }

  /// Mide la posición de cada versículo dentro del contenido desplazable. Es
  /// O(nº de versículos), así que solo se rehace cuando cambia el layout
  /// (tamaño de letra, interlineado, ancho…), no en cada frame de scroll.
  void _measureVerseOffsets() {
    _verseOffsets = const [];
    if (!_scroll.hasClients) return;
    final vp = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (vp == null || !vp.attached) return;
    // Y global del contenido en el offset 0.
    final origin = vp.localToGlobal(Offset.zero).dy - _scroll.offset;
    final offsets = List<double>.filled(_verseNumbers.length, 0);
    for (var i = 0; i < _verseNumbers.length; i++) {
      final box =
          _verseKeys[_verseNumbers[i]]?.currentContext?.findRenderObject()
              as RenderBox?;
      if (box == null || !box.attached) return; // aún sin medir: se reintenta
      offsets[i] = box.localToGlobal(Offset.zero).dy - origin;
    }
    _verseOffsets = offsets;
    _offsetsExtent = _scroll.position.maxScrollExtent;
  }

  void _recomputeActiveVerse() {
    if (_previewVerse != null || _verseNumbers.isEmpty) return;
    if (!_scroll.hasClients) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastActiveCalc < 90) return; // throttle
    _lastActiveCalc = now;
    final pos = _scroll.position;
    if (_verseOffsets.length != _verseNumbers.length ||
        (_offsetsExtent - pos.maxScrollExtent).abs() > 1) {
      _measureVerseOffsets();
      if (_verseOffsets.length != _verseNumbers.length) return;
    }
    int active;
    // Al final del scroll los últimos versículos nunca llegan arriba; cuando
    // ya no se puede bajar más, marca el último como activo.
    if (pos.pixels >= pos.maxScrollExtent - 4) {
      active = _verseNumbers.last;
    } else {
      active = _verseNumbers[activeVerseIndex(_verseOffsets, pos.pixels)];
    }
    if (active != _activeVerse) {
      _activeVerse = active;
      _railVerse.value = active;
    }
  }

  void _jumpToVerse(int verse) {
    final ctx = _verseKeys[_rangeStarts[verse] ?? verse]?.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.12,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  void _scrollToVerse(int verse) {
    final ctx = _verseKeys[_rangeStarts[verse] ?? verse]?.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 350),
      alignment: 0.15,
      curve: Curves.easeOut,
    );
  }

  @override
  void dispose() {
    // Detiene la lectura en voz alta al salir de este capítulo.
    if (_ttsCtrl.isReadingChapter(widget.bookId, widget.chapter)) {
      _ttsCtrl.stop();
    }
    WakelockPlus.disable();
    _highlightTimer?.cancel();
    _saveTimer?.cancel();
    _scroll.removeListener(_onScroll);
    // Acumula el tiempo de lectura de este capítulo (con tope para no contar
    // sesiones olvidadas abiertas).
    final prefs = _prefs;
    if (prefs != null) {
      final secs = DateTime.now()
          .difference(_openedAt)
          .inSeconds
          .clamp(0, 3600);
      if (secs > 0) {
        prefs.setInt(
          'reading_seconds',
          (prefs.getInt('reading_seconds') ?? 0) + secs,
        );
      }
    }
    if (_scrollStore != null && _scroll.hasClients) {
      _scrollStore!.save(widget.bookId, widget.chapter, _scroll.offset);
    }
    for (final g in _gestures.values) {
      g.dispose();
    }
    _railVerse.dispose();
    _scroll.dispose();
    super.dispose();
  }

  (int, int)? _adjacent(List<Book> books, int dir) {
    final idx = books.indexWhere((b) => b.id == widget.bookId);
    if (idx < 0) return null;
    final cur = books[idx];
    if (dir > 0) {
      if (widget.chapter < cur.chapterCount) {
        return (widget.bookId, widget.chapter + 1);
      }
      if (idx == books.length - 1) return null;
      return (books[idx + 1].id, 1);
    } else {
      if (widget.chapter > 1) return (widget.bookId, widget.chapter - 1);
      if (idx <= 0) return null;
      final prev = books[idx - 1];
      return (prev.id, prev.chapterCount);
    }
  }

  void _swipeTo(List<Book> books, int dir) {
    final target = _adjacent(books, dir);
    if (target == null) return;
    Navigator.of(context).pushReplacement(
      chapterRoute(
        ReaderScreen(bookId: target.$1, chapter: target.$2),
        forward: dir > 0,
      ),
    );
  }

  void _ensureGestures(List<Verse> verses) {
    for (final v in verses) {
      _gestures.putIfAbsent(
        v.id,
        () => _VerseGestures(
          longPress: LongPressGestureRecognizer(
            duration: const Duration(milliseconds: 280),
          )..onLongPress = () => _enterSelection(v.id),
          tap: TapGestureRecognizer()..onTap = () => _toggleSelect(v.id),
        ),
      );
    }
  }

  void _enterSelection(int verseId) {
    setState(() {
      _selectionMode = true;
      _selectedIds.add(verseId);
    });
  }

  void _toggleSelect(int verseId) {
    setState(() {
      if (!_selectedIds.remove(verseId)) _selectedIds.add(verseId);
      if (_selectedIds.isEmpty) _selectionMode = false;
    });
  }

  void _exitSelection() {
    setState(() {
      _selectedIds.clear();
      _selectionMode = false;
    });
  }

  Future<void> _toggleFavorites() async {
    final ids = _selectedIds.toList();
    if (ids.isEmpty) return;
    final chapterRef = ChapterRef(widget.bookId, widget.chapter);
    final favSet =
        ref.read(chapterFavoritesProvider(chapterRef)).valueOrNull ??
        const <int>{};
    final allFav = ids.every(favSet.contains);
    final repo = await ref.read(repositoryProvider.future);
    final favId = await repo.favoritesId();
    if (allFav) {
      await repo.removeVersesFromCollection(
        favId,
        await repo.passageReferences(ids),
      );
    } else {
      await repo.addVersesToCollection(favId, ids);
    }
    ref.invalidate(collectionsProvider);
    ref.invalidate(collectionVersesProvider(favId));
    ref.invalidate(chapterFavoritesProvider(chapterRef));
    if (!mounted) return;
    _snack(allFav ? 'Quitado de Favoritos' : 'Guardado en Favoritos');
  }

  Future<void> _addToPlaylist() async {
    final ids = _selectedIds.toList();
    final name = await showAddToPlaylistSheet(context, ref, ids);
    if (name == null || !mounted) return;
    _snack('Añadido a "$name"');
  }

  String _buildSelectionText() {
    final chapter = ref.read(
      chapterProvider(ChapterRef(widget.bookId, widget.chapter)),
    );
    if (chapter.isLoading) return '';
    final verses = chapter.valueOrNull ?? const <Verse>[];
    final book = ref.read(bookProvider(widget.bookId)).valueOrNull;
    final selected = verses.where((v) => _selectedIds.contains(v.id)).toList()
      ..sort((a, b) => a.verse.compareTo(b.verse));
    if (selected.isEmpty || book == null) return '';
    final nums = selected.map((v) => v.verseLabel).toList();
    final ref0 = nums.length == 1
        ? '${book.name} ${widget.chapter}:${nums.first}'
        : '${book.name} ${widget.chapter}:${selected.first.verse}-${selected.last.endVerse ?? selected.last.verse}';
    // Incluye el número de cada versículo en el texto.
    final body = selected.map((v) => '${v.verseLabel} ${v.text}').join('\n');
    final edition = ref.read(activeEditionProvider).valueOrNull;
    return [
      body,
      '— $ref0${edition == null ? '' : ' (${edition.name})'}',
      if (edition != null && edition.credit.isNotEmpty) edition.credit,
    ].join('\n');
  }

  Future<void> _copySelection() async {
    final text = _buildSelectionText();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _snack('Copiado al portapapeles');
  }

  Future<void> _shareSelection() async {
    final text = _buildSelectionText();
    if (text.isEmpty) return;
    try {
      await Share.share(text);
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) _snack('Copiado al portapapeles');
    }
  }

  Future<void> _applyColor() async {
    final ids = _selectedIds.toList();
    final choice = await _showColorPicker();
    if (choice == null || !mounted) return;
    final repo = await ref.read(repositoryProvider.future);
    if (choice == -1) {
      await repo.removeHighlights(await repo.passageReferences(ids));
    } else {
      await repo.setHighlight(ids, choice);
    }
    ref.invalidate(
      chapterHighlightsProvider(ChapterRef(widget.bookId, widget.chapter)),
    );
    ref.invalidate(highlightCountsProvider);
    ref.invalidate(versesByColorProvider);
    if (!mounted) return;
    _snack(choice == -1 ? 'Color quitado' : 'Versículos resaltados');
  }

  /// Hoja de colores: los predefinidos (un toque, como siempre), los libres
  /// que ya guardó el usuario y el arcoíris para elegir uno nuevo.
  Future<int?> _showColorPicker() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = context.appColors;
    return showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Consumer(
            builder: (ctx, ref, _) {
              final customs = ref.watch(customHighlightsProvider);
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'COLOR',
                    style: Theme.of(ctx).textTheme.labelSmall?.copyWith(
                      color: colors.inkSoft,
                      letterSpacing: 1.6,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 16,
                    runSpacing: 14,
                    children: [
                      for (var i = 0; i < highlightSwatches.length; i++)
                        ColorDot(
                          color: highlightColorFor(i, isDark),
                          tooltip: highlightSwatches[i].name,
                          onTap: () => Navigator.pop(ctx, i),
                        ),
                      for (final value in customs)
                        ColorDot(
                          color: highlightColorFor(value, isDark),
                          tooltip: highlightNameFor(value),
                          onTap: () => Navigator.pop(ctx, value),
                        ),
                      ColorDot(
                        tooltip: 'Elegir otro color',
                        icon: Icons.add,
                        onTap: () => _pickFreeColor(ctx, ref),
                      ),
                      ColorDot(
                        color: colors.bg,
                        tooltip: 'Quitar color',
                        icon: Icons.format_color_reset_outlined,
                        iconColor: colors.inkSoft,
                        onTap: () => Navigator.pop(ctx, -1),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// Abre el selector libre y, si se elige un color, lo guarda en la paleta
  /// del usuario (para tenerlo a un toque la próxima vez) y lo aplica.
  Future<void> _pickFreeColor(BuildContext sheetContext, WidgetRef ref) async {
    final color = await showFreeColorPicker(
      sheetContext,
      title: 'COLOR LIBRE',
      initial: highlightSwatches.first.light,
      preview: (ctx, color) => HighlightPreview(color: color),
    );
    if (color == null) return;
    final value = await ref.read(customHighlightsProvider.notifier).add(color);
    if (sheetContext.mounted) Navigator.pop(sheetContext, value);
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          duration: const Duration(milliseconds: 1300),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final edition = ref.watch(activeEditionProvider).valueOrNull;
    final chapterAsync = ref.watch(
      chapterProvider(ChapterRef(widget.bookId, widget.chapter)),
    );
    final bookAsync = ref.watch(bookProvider(widget.bookId));
    final scale = ref.watch(fontScaleProvider);
    final lineHeight = ref.watch(lineHeightProvider);
    final layout = ref.watch(readerLayoutProvider);
    // Si cambia la tipografía o el diseño, las posiciones medidas ya no valen.
    if (scale != _offsetsScale ||
        lineHeight != _offsetsLineHeight ||
        layout != _offsetsLayout) {
      _offsetsScale = scale;
      _offsetsLineHeight = lineHeight;
      _offsetsLayout = layout;
      _verseOffsets = const [];
    }
    final headings = ref
        .watch(
          chapterHeadingsProvider(ChapterRef(widget.bookId, widget.chapter)),
        )
        .maybeWhen(data: (m) => m, orElse: () => const <int, String>{});
    final highlights = ref
        .watch(
          chapterHighlightsProvider(ChapterRef(widget.bookId, widget.chapter)),
        )
        .maybeWhen(data: (m) => m, orElse: () => const <int, int>{});
    final favoriteIds = ref
        .watch(
          chapterFavoritesProvider(ChapterRef(widget.bookId, widget.chapter)),
        )
        .maybeWhen(data: (s) => s, orElse: () => const <int>{});
    final allFavorited =
        _selectedIds.isNotEmpty && _selectedIds.every(favoriteIds.contains);
    final books = ref.watch(booksProvider).valueOrNull;
    final colors = context.appColors;

    final ttsState = ref.watch(ttsControllerProvider);
    final ttsHere = ttsState.isFor(widget.bookId, widget.chapter);
    final speakingVerse = ttsHere ? ttsState.verse : null;

    // Auto-scroll al versículo que se está leyendo y seguimiento del
    // auto-continuar: cuando la lectura salta de este capítulo al siguiente,
    // lleva el lector hasta allí para seguir el texto y el resaltado.
    ref.listen(ttsControllerProvider, (prev, next) {
      final wasHere = prev?.isFor(widget.bookId, widget.chapter) ?? false;
      if (wasHere &&
          next.isActive &&
          (next.bookId != widget.bookId || next.chapter != widget.chapter)) {
        final b = next.bookId!;
        final c = next.chapter!;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          Navigator.of(context).pushReplacement(
            chapterRoute(ReaderScreen(bookId: b, chapter: c), forward: true),
          );
        });
        return;
      }
      if (!next.isFor(widget.bookId, widget.chapter)) {
        _lastSpokenVerse = null;
        return;
      }
      final v = next.verse;
      if (v != null && v != _lastSpokenVerse) {
        _lastSpokenVerse = v;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToVerse(v);
        });
      }
    });

    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exitSelection();
      },
      child: Scaffold(
        appBar: _selectionMode
            ? AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: _exitSelection,
                ),
                title: Text(
                  '${_selectedIds.length} seleccionado'
                  '${_selectedIds.length == 1 ? '' : 's'}',
                ),
              )
            : AppBar(
                toolbarHeight: edition == null ? null : 68,
                title: bookAsync.maybeWhen(
                  data: (b) => InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _openChapters(b),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 4,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '${b.name}  ${widget.chapter}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (edition != null)
                                  Text(
                                    edition.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.labelSmall,
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.grid_view_outlined,
                            size: 18,
                            color: colors.inkSoft,
                          ),
                        ],
                      ),
                    ),
                  ),
                  orElse: () => const Text(''),
                ),
                actions: [
                  IconButton(
                    icon: Icon(
                      ttsHere
                          ? Icons.stop_circle_outlined
                          : Icons.volume_up_outlined,
                    ),
                    tooltip: ttsHere ? 'Detener lectura' : 'Leer en voz alta',
                    onPressed: () {
                      if (ttsHere) {
                        _ttsCtrl.stop();
                      } else {
                        final verses = chapterAsync.isLoading
                            ? null
                            : chapterAsync.valueOrNull;
                        if (verses != null) _startTts(verses);
                      }
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.tune),
                    tooltip: 'Opciones de lectura',
                    onPressed: _showReadingSheet,
                  ),
                  const SizedBox(width: 4),
                ],
              ),
        body: chapterAsync.when(
          skipLoadingOnReload: false,
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text('Error: $e')),
          data: (verses) {
            if (verses.isEmpty) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'Este capítulo no está disponible en la versión activa.',
                  ),
                ),
              );
            }
            _rangeStarts.clear();
            for (final v in verses) {
              _verseKeys.putIfAbsent(v.verse, () => GlobalKey());
              for (var n = v.verse + 1; n <= (v.endVerse ?? v.verse); n++) {
                _rangeStarts[n] = v.verse;
              }
            }
            _ensureGestures(verses);
            _verseNumbers = [for (final v in verses) v.verse];
            _maybeInitResume();
            _maybeInitialScroll();
            return Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      GestureDetector(
                        key: _viewportKey,
                        onHorizontalDragEnd: (_selectionMode || books == null)
                            ? null
                            : (d) {
                                final v = d.primaryVelocity ?? 0;
                                // Deslizar a la derecha → capítulo anterior;
                                // a la izquierda → siguiente.
                                if (v > 300) {
                                  _swipeTo(books, -1);
                                } else if (v < -300) {
                                  _swipeTo(books, 1);
                                }
                              },
                        child: Scrollbar(
                          controller: _scroll,
                          child: SingleChildScrollView(
                            controller: _scroll,
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 640,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    24,
                                    8,
                                    24,
                                    40,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      _ChapterText(
                                        book: bookAsync.asData?.value,
                                        verses: verses,
                                        headings: headings,
                                        highlights: highlights,
                                        verseKeys: _verseKeys,
                                        gestures: _gestures,
                                        selectedIds: _selectedIds,
                                        selectionMode: _selectionMode,
                                        highlightVerse: _activeHighlight,
                                        speakingVerse: speakingVerse,
                                        scale: scale,
                                        lineHeight: lineHeight,
                                        layout: layout,
                                      ),
                                      if (edition != null &&
                                          edition.credit.isNotEmpty)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 20,
                                          ),
                                          child: Text(
                                            edition.credit,
                                            style: Theme.of(
                                              context,
                                            ).textTheme.bodySmall,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (_showResume && !_selectionMode)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 16,
                          child: Center(child: _ResumePill(onTap: _resume)),
                        ),
                      if (!_selectionMode && _verseNumbers.length > 1)
                        Positioned(
                          top: 8,
                          bottom: 8,
                          right: 0,
                          // Aislada en su propia capa: al moverse el dedo por
                          // la tira no se repinta el texto del capítulo.
                          child: RepaintBoundary(
                            child: _VerseRail(
                              verses: _verseNumbers,
                              headings: headings,
                              activeVerse: _railVerse,
                              // Sin setState: la tira ya se pinta sola y así
                              // arrastrar no reconstruye la pantalla.
                              onPreview: (v) => _previewVerse = v,
                              onJump: (v) {
                                _previewVerse = null;
                                _jumpToVerse(v);
                              },
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (_selectionMode)
                  _SelectionBar(
                    favorited: allFavorited,
                    onCopy: _copySelection,
                    onShare: _shareSelection,
                    onFavorite: _toggleFavorites,
                    onColor: _applyColor,
                    onPlaylist: _addToPlaylist,
                  )
                else if (ttsHere)
                  _TtsBar(onStop: _ttsCtrl.stop)
                else
                  _Footer(bookId: widget.bookId, chapter: widget.chapter),
              ],
            );
          },
        ),
      ),
    );
  }

  void _maybeInitResume() {
    if (_resumeInit) return;
    _resumeInit = true;
    if (_activeHighlight != null) return;
    // Si llegamos aquí siguiendo la lectura en voz alta (auto-continuar), no
    // ofrezcas "Continuar donde lo dejé": el TTS ya está guiando la lectura.
    if (ref.read(ttsControllerProvider).isFor(widget.bookId, widget.chapter)) {
      return;
    }
    final off = ref
        .read(scrollStoreProvider.notifier)
        .offsetFor(widget.bookId, widget.chapter);
    if (off == null || off < 120) return;
    void tryShow(int attempt) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final max = _scroll.position.maxScrollExtent;
        if (max < 80) {
          // El contenido aún no se ha medido; reintenta unas pocas veces.
          if (attempt < 6) {
            Future.delayed(
              const Duration(milliseconds: 120),
              () => tryShow(attempt + 1),
            );
          }
          return;
        }
        setState(() {
          _resumeOffset = off.clamp(0.0, max);
          _showResume = true;
        });
      });
    }

    tryShow(0);
  }

  void _resume() {
    final target = _resumeOffset;
    if (target == null || !_scroll.hasClients) return;
    _scroll.animateTo(
      target.clamp(0.0, _scroll.position.maxScrollExtent),
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutCubic,
    );
    setState(() => _showResume = false);
  }

  void _openChapters(Book book) {
    // Reemplaza este lector por el selector de capítulos; al elegir uno, el
    // selector se reemplaza de nuevo por el lector. Así no se acumulan
    // pantallas de selección en la pila al saltar entre capítulos.
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => ChaptersScreen(book: book, replaceOnSelect: true),
      ),
    );
  }

  void _showReadingSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      // Sin fondo ni velo: así el capítulo se sigue viendo detrás y los
      // cambios (tamaño, interlineado, justificado) se notan en tiempo real
      // mientras el panel ocupa solo media pantalla.
      backgroundColor: Colors.transparent,
      barrierColor: Colors.transparent,
      builder: (_) => const _ReadingOptionsSheet(),
    );
  }

  Future<void> _startTts(List<Verse> verses) async {
    if (verses.isEmpty) return;
    // Si no hay voz en español instalada, ofrece ir a ajustes a instalarla.
    final hasVoice = await _ttsCtrl.spanishAvailable();
    if (!hasVoice) {
      if (mounted) await _promptInstallVoice();
      return;
    }
    // Arranca desde el versículo visible actualmente, si se conoce.
    final from = _activeVerse == null
        ? 0
        : verses.indexWhere((v) => v.verse == _activeVerse);
    await _ttsCtrl.start(
      widget.bookId,
      widget.chapter,
      verses,
      fromIndex: from < 0 ? 0 : from,
    );
  }

  Future<void> _promptInstallVoice() async {
    // En plataformas sin acceso a ajustes de voz, solo avisamos.
    if (!_ttsCtrl.canOpenVoiceSettings) {
      _snack('No hay una voz en español disponible para la lectura.');
      return;
    }
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Falta la voz en español'),
        content: const Text(
          'Tu teléfono no tiene una voz en español instalada para la lectura '
          'en voz alta. Puedes instalarla gratis desde los ajustes de '
          '“Texto a voz” del sistema.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Ahora no'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Abrir ajustes'),
          ),
        ],
      ),
    );
    if (go == true) await _ttsCtrl.openVoiceSettings();
  }
}

class _Block {
  final String? title;
  final List<Verse> verses = [];
  _Block(this.title);
}

class _ChapterText extends StatelessWidget {
  final Book? book;
  final List<Verse> verses;
  final Map<int, String> headings;
  final Map<int, int> highlights; // verseId -> color index
  final Map<int, GlobalKey> verseKeys;
  final Map<int, _VerseGestures> gestures;
  final Set<int> selectedIds;
  final bool selectionMode;
  final int? highlightVerse;
  final int? speakingVerse; // versículo que se está leyendo en voz alta
  final double scale;
  final double lineHeight;
  final ReaderLayout layout;

  const _ChapterText({
    required this.book,
    required this.verses,
    required this.headings,
    required this.highlights,
    required this.verseKeys,
    required this.gestures,
    required this.selectedIds,
    required this.selectionMode,
    required this.highlightVerse,
    required this.speakingVerse,
    required this.scale,
    required this.lineHeight,
    required this.layout,
  });

  List<_Block> _toBlocks() {
    final blocks = <_Block>[];
    _Block? current;
    for (final v in verses) {
      final title = headings[v.verse];
      if (title != null || current == null) {
        current = _Block(title);
        blocks.add(current);
      }
      current.verses.add(v);
    }
    return blocks;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.appColors;
    final isDark = theme.brightness == Brightness.dark;
    final chapterNum = verses.isNotEmpty ? verses.first.chapter : 0;

    final body = theme.textTheme.bodyLarge!.copyWith(
      fontSize: 19 * scale,
      height: lineHeight,
      letterSpacing: 0.1,
    );
    final numStyle = TextStyle(
      fontSize: 11 * scale,
      color: colors.accent,
      fontFeatures: const [FontFeature.tabularFigures()],
      height: 1.0,
      fontWeight: FontWeight.w700,
    );

    TextStyle? verseStyle(Verse v) {
      final selected = selectedIds.contains(v.id);
      final colorIdx = highlights[v.id];
      final speaking = speakingVerse == v.verse;
      if (!selected && colorIdx == null && !speaking) return null;
      // Selección: fondo de acento bien visible + subrayado sólido.
      // Lectura en voz: tinte de acento más suave en el versículo actual.
      // Resaltado de color (cuando NO está seleccionado): su tinte.
      Paint? bg;
      if (selected) {
        bg = Paint()
          ..color = colors.accent.withValues(alpha: isDark ? 0.34 : 0.24);
      } else if (speaking) {
        bg = Paint()
          ..color = colors.accent.withValues(alpha: isDark ? 0.26 : 0.16);
      } else if (colorIdx != null) {
        bg = Paint()
          ..color = highlightColorFor(
            colorIdx,
            isDark,
          ).withValues(alpha: isDark ? 0.45 : 0.40);
      }
      return TextStyle(
        background: bg,
        decoration: selected ? TextDecoration.underline : null,
        decorationColor: selected ? colors.accent : null,
        decorationThickness: selected ? 2.0 : null,
      );
    }

    final titleStyle = theme.textTheme.headlineSmall?.copyWith(
      fontSize: 18 * scale,
      fontWeight: FontWeight.w600,
      color: colors.accent,
      height: 1.3,
    );

    InlineSpan numberSpan(Verse v) {
      Widget number = Text(v.verseLabel, style: numStyle);
      if (highlightVerse != null &&
          highlightVerse! >= v.verse &&
          highlightVerse! <= (v.endVerse ?? v.verse)) {
        number = DecoratedBox(
          decoration: BoxDecoration(
            color: colors.accent.withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(3),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
            child: number,
          ),
        );
      }
      return WidgetSpan(
        alignment: PlaceholderAlignment.top,
        // La clave va en el Padding: es el ancla que se mide para saber por
        // dónde va el scroll y para saltar a un versículo.
        child: Padding(
          key: verseKeys[v.verse],
          padding: const EdgeInsets.only(right: 5, left: 2),
          child: number,
        ),
      );
    }

    final blocks = _toBlocks();

    // Cada bloque va en su propia capa (RepaintBoundary): al desplazarse, el
    // texto ya pintado solo se mueve, en vez de volver a pintarse entero en
    // cada frame — que es lo que hacía que el scroll se sintiera pesado.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RepaintBoundary(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 12),
              if (book != null)
                Text(
                  book!.name.toUpperCase(),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.inkSoft,
                    letterSpacing: 2.4,
                  ),
                ),
              const SizedBox(height: 6),
              Text(
                '$chapterNum',
                textAlign: TextAlign.center,
                style: theme.textTheme.displayLarge?.copyWith(
                  fontSize: 48,
                  color: colors.accent,
                  fontWeight: FontWeight.w400,
                ),
              ),
              const SizedBox(height: 4),
              Center(
                child: Container(width: 40, height: 2, color: colors.divider),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        for (final block in blocks) ...[
          if (block.title != null)
            RepaintBoundary(
              child: Padding(
                padding: const EdgeInsets.only(top: 18, bottom: 8),
                child: Text(block.title!, style: titleStyle),
              ),
            ),
          RepaintBoundary(
            child: RichText(
              textAlign: layout.versePerLine
                  ? TextAlign.left
                  : (layout.justify ? TextAlign.justify : TextAlign.left),
              text: TextSpan(
                style: body,
                children: [
                  for (final v in block.verses) ...[
                    numberSpan(v),
                    TextSpan(
                      text: v.text,
                      recognizer: selectionMode
                          ? gestures[v.id]?.tap
                          : gestures[v.id]?.longPress,
                      style: verseStyle(v),
                    ),
                    if (!layout.versePerLine)
                      const TextSpan(text: '  ')
                    else if (v == block.verses.last)
                      const TextSpan(text: '\n')
                    else
                      // Salto de verso + una línea vacía con letra pequeña:
                      // separa los versículos sin tocar el interlineado.
                      TextSpan(
                        text: '\n\n',
                        style: TextStyle(fontSize: 8 * scale, height: 1.0),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _ResumePill extends StatelessWidget {
  final VoidCallback onTap;
  const _ResumePill({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    return Material(
      color: colors.accent,
      borderRadius: BorderRadius.circular(24),
      elevation: 3,
      shadowColor: Colors.black26,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.south, size: 18, color: colors.bg),
              const SizedBox(width: 8),
              Text(
                'Continuar donde lo dejé',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: colors.bg,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SelectionBar extends StatelessWidget {
  final bool favorited;
  final VoidCallback onCopy;
  final VoidCallback onShare;
  final VoidCallback onFavorite;
  final VoidCallback onColor;
  final VoidCallback onPlaylist;
  const _SelectionBar({
    required this.favorited,
    required this.onCopy,
    required this.onShare,
    required this.onFavorite,
    required this.onColor,
    required this.onPlaylist,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.divider)),
        color: theme.scaffoldBackgroundColor,
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _Action(
                icon: Icons.copy_outlined,
                label: 'Copiar',
                tooltip: 'Copiar al portapapeles',
                onTap: onCopy,
              ),
              _Action(
                icon: Icons.ios_share,
                label: 'Compartir',
                tooltip: 'Compartir',
                onTap: onShare,
              ),
              _Action(
                icon: favorited ? Icons.favorite : Icons.favorite_border,
                label: favorited ? 'Quitar' : 'Favorito',
                tooltip: favorited
                    ? 'Quitar de Favoritos'
                    : 'Guardar en Favoritos',
                onTap: onFavorite,
              ),
              _Action(
                icon: Icons.brush_outlined,
                label: 'Color',
                tooltip: 'Resaltar con un color',
                onTap: onColor,
              ),
              _Action(
                icon: Icons.playlist_add,
                label: 'Biblioteca',
                tooltip: 'Añadir a una biblioteca',
                onTap: onPlaylist,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback onTap;
  const _Action({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    return Expanded(
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 22, color: colors.accent),
                const SizedBox(height: 4),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.ink,
                    fontSize: 11,
                    letterSpacing: 0,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Reproductor de la lectura en voz alta (sustituye al pie de navegación
/// mientras se lee el capítulo). Barra de progreso del capítulo, versículo
/// actual y controles: detener, anterior, reproducir/pausar, siguiente y
/// velocidad.
class _TtsBar extends ConsumerWidget {
  final VoidCallback onStop;
  const _TtsBar({required this.onStop});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    final st = ref.watch(ttsControllerProvider);
    final rate = ref.watch(ttsRateProvider);
    final ctrl = ref.read(ttsControllerProvider.notifier);
    final playing = st.status == TtsStatus.playing;

    final bookName = st.bookId == null
        ? ''
        : ref.watch(bookProvider(st.bookId!)).valueOrNull?.name ?? '';
    final position = st.total > 0
        ? '${st.index + 1} de ${st.total}'
        : '${st.verse ?? ''}';
    final title = [
      if (bookName.isNotEmpty) '$bookName ${st.chapter ?? ''}'.trim(),
    ].join();

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.divider)),
        color: theme.scaffoldBackgroundColor,
      ),
      child: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Progreso del capítulo por número de versículo.
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: st.progress,
                      minHeight: 3,
                      color: colors.accent,
                      backgroundColor: colors.divider,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 12, 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: RichText(
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          text: TextSpan(
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.inkSoft,
                            ),
                            children: [
                              if (title.isNotEmpty)
                                TextSpan(
                                  text: title,
                                  style: TextStyle(
                                    color: colors.ink,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              TextSpan(
                                text: title.isNotEmpty
                                    ? '  ·  versículo $position'
                                    : 'Versículo $position',
                              ),
                            ],
                          ),
                        ),
                      ),
                      _SpeedChip(rate: rate, onSelected: ctrl.setRate),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.stop),
                        tooltip: 'Detener',
                        color: colors.inkSoft,
                        onPressed: onStop,
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        icon: const Icon(Icons.skip_previous),
                        iconSize: 30,
                        tooltip: 'Versículo anterior',
                        color: colors.ink,
                        onPressed: ctrl.previous,
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        icon: Icon(
                          playing
                              ? Icons.pause_circle_filled
                              : Icons.play_circle_fill,
                        ),
                        iconSize: 46,
                        tooltip: playing ? 'Pausar' : 'Reanudar',
                        color: colors.accent,
                        onPressed: ctrl.toggle,
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        icon: const Icon(Icons.skip_next),
                        iconSize: 30,
                        tooltip: 'Versículo siguiente',
                        color: colors.ink,
                        onPressed: ctrl.next,
                      ),
                      const SizedBox(width: 4),
                      // Contrapeso invisible para centrar el play respecto al
                      // botón de detener de la izquierda.
                      const SizedBox(width: 48),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Pastilla de velocidad reutilizable (menú 0.5x–2x).
class _SpeedChip extends StatelessWidget {
  final double rate;
  final ValueChanged<double> onSelected;
  const _SpeedChip({required this.rate, required this.onSelected});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    return PopupMenuButton<double>(
      tooltip: 'Velocidad',
      initialValue: rate,
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final s in const [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
          PopupMenuItem(value: s, child: Text(_fmtRate(s))),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          border: Border.all(color: colors.divider),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.speed, size: 16, color: colors.accent),
            const SizedBox(width: 5),
            Text(
              _fmtRate(rate),
              style: theme.textTheme.labelLarge?.copyWith(color: colors.ink),
            ),
          ],
        ),
      ),
    );
  }
}

/// "1.25x", "1x", "0.5x" — sin ceros sobrantes.
String _fmtRate(double r) {
  final s = r
      .toStringAsFixed(2)
      .replaceAll(RegExp(r'0+$'), '')
      .replaceAll(RegExp(r'\.$'), '');
  return '${s}x';
}

class _ReadingOptionsSheet extends ConsumerWidget {
  const _ReadingOptionsSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scale = ref.watch(fontScaleProvider);
    final notifier = ref.read(fontScaleProvider.notifier);
    final keepAwake = ref.watch(keepAwakeProvider);
    final lineHeight = ref.watch(lineHeightProvider);
    final layout = ref.watch(readerLayoutProvider);
    final layoutN = ref.read(readerLayoutProvider.notifier);
    final theme = Theme.of(context);
    final colors = context.appColors;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.5,
      minChildSize: 0.32,
      maxChildSize: 0.92,
      snap: true,
      snapSizes: const [0.5, 0.92],
      builder: (context, scrollController) => _ReadingSheetFrame(
        controller: scrollController,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Opciones de lectura', style: theme.textTheme.titleMedium),
            const SizedBox(height: 18),
            Text(
              'TAMAÑO DE LETRA',
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.inkSoft,
                letterSpacing: 1.6,
              ),
            ),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colors.bg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.divider),
              ),
              child: Text(
                'Porque de tal manera amó Dios al mundo, que ha dado a su Hijo unigénito.',
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontSize: 19 * scale,
                  height: 1.6,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.text_decrease),
                  color: colors.ink,
                  tooltip: 'Reducir',
                  onPressed: () => notifier.set(scale - 0.1),
                ),
                Expanded(
                  child: Slider(
                    value: scale,
                    min: FontScaleNotifier.minScale,
                    max: FontScaleNotifier.maxScale,
                    divisions: 10,
                    activeColor: colors.accent,
                    inactiveColor: colors.divider,
                    label: '${(scale * 100).round()}%',
                    onChanged: notifier.set,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.text_increase),
                  color: colors.ink,
                  tooltip: 'Aumentar',
                  onPressed: () => notifier.set(scale + 0.1),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'INTERLINEADO',
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.inkSoft,
                letterSpacing: 1.6,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(Icons.format_line_spacing, color: colors.inkSoft),
                Expanded(
                  child: Slider(
                    value: lineHeight,
                    min: LineHeightNotifier.minHeight,
                    max: LineHeightNotifier.maxHeight,
                    divisions: 10,
                    activeColor: colors.accent,
                    inactiveColor: colors.divider,
                    label: lineHeight.toStringAsFixed(1),
                    onChanged: ref.read(lineHeightProvider.notifier).set,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'DISEÑO',
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.inkSoft,
                letterSpacing: 1.6,
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: Icon(
                Icons.format_align_justify,
                color: colors.inkSoft,
              ),
              title: const Text('Justificar texto'),
              value: layout.justify,
              onChanged: layout.versePerLine
                  ? null
                  : (v) => layoutN.setJustify(v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: Icon(Icons.format_line_spacing, color: colors.inkSoft),
              title: const Text('Un versículo por línea'),
              subtitle: Text(
                'Cada versículo en su propia línea, más separados',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.inkSoft,
                ),
              ),
              value: layout.versePerLine,
              onChanged: (v) => layoutN.setVersePerLine(v),
            ),
            const SizedBox(height: 4),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: Icon(Icons.lightbulb_outline, color: colors.inkSoft),
              title: const Text('Mantener pantalla encendida'),
              subtitle: Text(
                'Mientras lees, la pantalla no se apaga',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.inkSoft,
                ),
              ),
              value: keepAwake,
              onChanged: (v) {
                ref.read(keepAwakeProvider.notifier).set(v);
                WakelockPlus.toggle(enable: v);
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Marco del panel de opciones: superficie redondeada arriba, agarradera para
/// arrastrar y un degradado inferior que avisa cuando hay más opciones abajo.
class _ReadingSheetFrame extends StatefulWidget {
  final ScrollController controller;
  final Widget child;
  const _ReadingSheetFrame({required this.controller, required this.child});

  @override
  State<_ReadingSheetFrame> createState() => _ReadingSheetFrameState();
}

class _ReadingSheetFrameState extends State<_ReadingSheetFrame> {
  bool _atBottom = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onScroll);
    // Tras el primer layout ya se conoce si hay contenido para desplazar.
    WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll() {
    if (!mounted || !widget.controller.hasClients) return;
    final pos = widget.controller.position;
    final atBottom = pos.pixels >= pos.maxScrollExtent - 4;
    if (atBottom != _atBottom) setState(() => _atBottom = atBottom);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 16,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Agarradera para arrastrar el panel hacia arriba/abajo.
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 4),
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: colors.inkSoft.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Expanded(
            child: Stack(
              children: [
                SingleChildScrollView(
                  controller: widget.controller,
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  child: widget.child,
                ),
                // Degradado inferior: solo mientras se pueda seguir bajando.
                if (!_atBottom)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: Container(
                        height: 28,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              theme.scaffoldBackgroundColor.withValues(
                                alpha: 0,
                              ),
                              theme.scaffoldBackgroundColor,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Footer extends ConsumerWidget {
  final int bookId;
  final int chapter;
  const _Footer({required this.bookId, required this.chapter});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final booksAsync = ref.watch(booksProvider);
    final colors = context.appColors;
    final theme = Theme.of(context);
    return booksAsync.maybeWhen(
      data: (books) {
        final cur = books.firstWhere((b) => b.id == bookId);
        final prev = _previousChapter(books, cur, chapter);
        final next = _nextChapter(books, cur, chapter);
        return DecoratedBox(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: colors.divider)),
            color: theme.scaffoldBackgroundColor,
          ),
          child: SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: _NavButton(
                          label: prev == null
                              ? '—'
                              : (prev.$1.id == cur.id
                                    ? 'Cap. ${prev.$2}'
                                    : '${prev.$1.abbr} ${prev.$2}'),
                          icon: Icons.arrow_back,
                          onTap: prev == null
                              ? null
                              : () => _go(context, prev.$1.id, prev.$2, false),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _NavButton(
                          label: next == null
                              ? '—'
                              : (next.$1.id == cur.id
                                    ? 'Cap. ${next.$2}'
                                    : '${next.$1.abbr} ${next.$2}'),
                          icon: Icons.arrow_forward,
                          iconRight: true,
                          onTap: next == null
                              ? null
                              : () => _go(context, next.$1.id, next.$2, true),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
      orElse: () => const SizedBox.shrink(),
    );
  }

  void _go(BuildContext context, int b, int c, bool forward) {
    Navigator.of(context).pushReplacement(
      chapterRoute(
        ReaderScreen(bookId: b, chapter: c),
        forward: forward,
      ),
    );
  }

  (Book, int)? _previousChapter(List<Book> books, Book cur, int ch) {
    if (ch > 1) return (cur, ch - 1);
    final idx = books.indexOf(cur);
    if (idx <= 0) return null;
    final prev = books[idx - 1];
    return (prev, prev.chapterCount);
  }

  (Book, int)? _nextChapter(List<Book> books, Book cur, int ch) {
    if (ch < cur.chapterCount) return (cur, ch + 1);
    final idx = books.indexOf(cur);
    if (idx == books.length - 1) return null;
    final next = books[idx + 1];
    return (next, 1);
  }
}

class _NavButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool iconRight;
  final VoidCallback? onTap;
  const _NavButton({
    required this.label,
    required this.icon,
    this.iconRight = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    final enabled = onTap != null;
    final c = enabled ? colors.ink : colors.inkSoft.withValues(alpha: 0.4);
    final children = <Widget>[
      Icon(icon, size: 18, color: c),
      const SizedBox(width: 8),
      Flexible(
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelLarge?.copyWith(color: c),
        ),
      ),
    ];
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: iconRight ? children.reversed.toList() : children,
          ),
        ),
      ),
    );
  }
}

/// Tira vertical de navegación de versículos (derecha). Comprime todos los
/// versículos para caber siempre; al deslizar resalta con un efecto "lupa"
/// y muestra el título/número, y salta solo al soltar dentro de la tira.
class _VerseRail extends StatefulWidget {
  final List<int> verses;
  final Map<int, String> headings; // verso -> título (inicio de grupo)
  final ValueListenable<int?> activeVerse;
  final ValueChanged<int?> onPreview;
  final ValueChanged<int> onJump;

  const _VerseRail({
    required this.verses,
    required this.headings,
    required this.activeVerse,
    required this.onPreview,
    required this.onJump,
  });

  @override
  State<_VerseRail> createState() => _VerseRailState();
}

class _VerseRailState extends State<_VerseRail> {
  static const double _w = 38;
  double? _y;
  double _h = 0;

  int _indexAt(double y) => (y / _h * widget.verses.length)
      .clamp(0, widget.verses.length - 1)
      .floor();

  Offset _toLocal(BuildContext ctx, Offset global) {
    final box = ctx.findRenderObject() as RenderBox;
    return box.globalToLocal(global);
  }

  bool _inside(Offset local) =>
      _h > 0 &&
      local.dx >= -10 &&
      local.dx <= _w &&
      local.dy >= 0 &&
      local.dy <= _h;

  void _track(Offset local) {
    if (!_inside(local)) {
      if (_y != null) {
        setState(() => _y = null);
        widget.onPreview(null);
      }
      return;
    }
    final idx = _indexAt(local.dy);
    setState(() => _y = local.dy);
    widget.onPreview(widget.verses[idx]);
  }

  void _commit(Offset local) {
    if (_inside(local) && _y != null) {
      widget.onJump(widget.verses[_indexAt(local.dy)]);
    } else {
      widget.onPreview(null);
    }
    setState(() => _y = null);
  }

  /// Título del grupo (perícopa) al que pertenece el versículo previsualizado.
  String? _groupTitle(int verseNumber) {
    String? title;
    for (final v in widget.verses) {
      if (widget.headings.containsKey(v)) title = widget.headings[v];
      if (v == verseNumber) break;
    }
    return title;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final theme = Theme.of(context);

    final groupStarts = <int>{};
    for (var i = 0; i < widget.verses.length; i++) {
      if (widget.headings.containsKey(widget.verses[i])) groupStarts.add(i);
    }

    return LayoutBuilder(
      builder: (ctx, constraints) {
        _h = constraints.maxHeight;
        final previewVerse = _y != null ? widget.verses[_indexAt(_y!)] : null;
        final title = previewVerse != null ? _groupTitle(previewVerse) : null;

        return ValueListenableBuilder<int?>(
          valueListenable: widget.activeVerse,
          builder: (context, activeVerse, _) {
            int? activeIndex;
            if (_y != null) {
              activeIndex = _indexAt(_y!);
            } else if (activeVerse != null) {
              final i = widget.verses.indexOf(activeVerse);
              if (i >= 0) activeIndex = i;
            }

            return Semantics(
              slider: true,
              label: 'Navegador de versículos',
              value: activeVerse != null ? 'Versículo $activeVerse' : null,
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (e) => _track(_toLocal(ctx, e.position)),
                onPointerMove: (e) => _track(_toLocal(ctx, e.position)),
                onPointerUp: (e) => _commit(_toLocal(ctx, e.position)),
                onPointerCancel: (_) {
                  setState(() => _y = null);
                  widget.onPreview(null);
                },
                child: SizedBox(
                  width: _w,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: CustomPaint(
                          painter: _RailPainter(
                            count: widget.verses.length,
                            activeIndex: activeIndex,
                            previewY: _y,
                            groupStarts: groupStarts,
                            tickColor: colors.inkSoft.withValues(alpha: 0.45),
                            accent: colors.accent,
                          ),
                        ),
                      ),
                      if (previewVerse != null)
                        Positioned(
                          right: _w + 6,
                          top: (_y! - 24).clamp(0.0, _h - 48),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 230),
                            child: Material(
                              color: colors.surface,
                              elevation: 3,
                              shadowColor: Colors.black26,
                              borderRadius: BorderRadius.circular(10),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (title != null)
                                      Text(
                                        title,
                                        textAlign: TextAlign.right,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: colors.ink,
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                    Text(
                                      'Versículo $previewVerse',
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: colors.accent,
                                            letterSpacing: 0.4,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _RailPainter extends CustomPainter {
  final int count;
  final int? activeIndex;
  final double? previewY;
  final Set<int> groupStarts;
  final Color tickColor;
  final Color accent;

  _RailPainter({
    required this.count,
    required this.activeIndex,
    required this.previewY,
    required this.groupStarts,
    required this.tickColor,
    required this.accent,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (count == 0) return;
    final h = size.height;
    final w = size.width;
    final p = Paint()..strokeCap = StrokeCap.round;

    for (var i = 0; i < count; i++) {
      final cy = (i + 0.5) / count * h;
      var len = 9.0;
      if (previewY != null) {
        final d = (cy - previewY!).abs();
        len += 18 * math.exp(-(d * d) / (2 * 17 * 17)); // lupa
      }
      final isActive = i == activeIndex;
      if (isActive) {
        if (len < 22) len = 22;
        p
          ..color = accent
          ..strokeWidth = 2.6;
      } else if (groupStarts.contains(i)) {
        p
          ..color = accent.withValues(alpha: 0.55)
          ..strokeWidth = 2.0;
      } else {
        p
          ..color = tickColor
          ..strokeWidth = 1.4;
      }
      canvas.drawLine(Offset(w - len, cy), Offset(w - 2, cy), p);
    }
  }

  @override
  bool shouldRepaint(_RailPainter old) =>
      old.activeIndex != activeIndex ||
      old.previewY != previewY ||
      old.count != count ||
      old.accent != accent;
}

/// Transición de capítulo con dirección: siguiente entra desde la derecha,
/// anterior desde la izquierda.
Route<T> chapterRoute<T>(Widget page, {required bool forward}) {
  return PageRouteBuilder<T>(
    pageBuilder: (_, _, _) => page,
    transitionDuration: const Duration(milliseconds: 260),
    reverseTransitionDuration: const Duration(milliseconds: 200),
    transitionsBuilder: (_, animation, _, child) {
      final begin = forward ? const Offset(1, 0) : const Offset(-1, 0);
      return SlideTransition(
        position: animation.drive(
          Tween(
            begin: begin,
            end: Offset.zero,
          ).chain(CurveTween(curve: Curves.easeOutCubic)),
        ),
        child: child,
      );
    },
  );
}
