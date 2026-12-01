import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/backup.dart';
import '../data/bible_editions.dart';
import '../data/bible_repository.dart';
import '../data/books.dart';
import '../data/database.dart';
import '../data/models.dart';
import '../theme.dart';

final databaseProvider = FutureProvider<BibleDatabase>((ref) async {
  final db = BibleDatabase();
  await db.open();
  ref.onDispose(db.close);
  return db;
});

final bibleLibraryRevisionProvider = StateProvider<int>((_) => 0);

final activeEditionProvider = FutureProvider<BibleEdition?>((ref) async {
  ref.watch(bibleLibraryRevisionProvider);
  final db = await ref.watch(databaseProvider.future);
  return BibleEditionStore(db.db).active();
});

final repositoryProvider = FutureProvider<BibleRepository>((ref) async {
  final db = await ref.watch(databaseProvider.future);
  final active = await ref.watch(activeEditionProvider.future);
  return BibleRepository(
    db.db,
    editionId: active?.id == BibleEdition.bundledId ? null : active?.id,
  );
});

final backupServiceProvider = FutureProvider<BackupService>((ref) async {
  final db = await ref.watch(databaseProvider.future);
  final prefs = await ref.read(sharedPrefsProvider.future);
  return BackupService(db.db, prefs);
});

final booksProvider = FutureProvider<List<Book>>((ref) async {
  final repo = await ref.watch(repositoryProvider.future);
  return repo.allBooks();
});

class ChapterRef {
  final int bookId;
  final int chapter;
  const ChapterRef(this.bookId, this.chapter);

  @override
  bool operator ==(Object other) =>
      other is ChapterRef && other.bookId == bookId && other.chapter == chapter;

  @override
  int get hashCode => Object.hash(bookId, chapter);
}

final chapterProvider = FutureProvider.family<List<Verse>, ChapterRef>((
  ref,
  c,
) async {
  final repo = await ref.watch(repositoryProvider.future);
  return repo.chapter(c.bookId, c.chapter);
});

final bookProvider = FutureProvider.family<Book, int>((ref, id) async {
  final repo = await ref.watch(repositoryProvider.future);
  return repo.book(id);
});

final chapterHeadingsProvider =
    FutureProvider.family<Map<int, String>, ChapterRef>((ref, c) async {
      final repo = await ref.watch(repositoryProvider.future);
      return repo.headingsFor(c.bookId, c.chapter);
    });

final searchQueryProvider = StateProvider<String>((ref) => '');

/// Alcance de la búsqueda: toda la Biblia, solo Antiguo o solo Nuevo.
enum SearchScope { all, oldT, newT }

final searchScopeProvider = StateProvider<SearchScope>(
  (ref) => SearchScope.all,
);

/// Si true, busca la frase exacta en vez de todas las palabras sueltas.
final searchPhraseProvider = StateProvider<bool>((ref) => false);

final searchResultsProvider = FutureProvider<List<SearchHit>>((ref) async {
  final q = ref.watch(searchQueryProvider);
  if (q.trim().length < 2) return const [];
  final scope = ref.watch(searchScopeProvider);
  final phrase = ref.watch(searchPhraseProvider);
  final repo = await ref.watch(repositoryProvider.future);
  final testament = switch (scope) {
    SearchScope.all => null,
    SearchScope.oldT => testamentOld,
    SearchScope.newT => testamentNew,
  };
  return repo.search(q, testament: testament, phrase: phrase);
});

// ---- Búsqueda por temas (índice curado, opcional) -------------------------

/// Índice de temas/pasajes (parábolas, temas populares, los diez mandamientos,
/// el fruto del Espíritu…). Es un extra sobre la búsqueda normal.
final topicsProvider = FutureProvider<List<Topic>>((ref) async {
  try {
    final raw = await rootBundle.loadString('assets/data/topics.json');
    final list = json.decode(raw) as List;
    return list
        .map((e) => Topic.fromJson(e as Map<String, dynamic>))
        .toList(growable: false);
  } catch (_) {
    return const []; // si el asset no está, simplemente no hay temas
  }
});

/// Devuelve los temas cuyo título/sinónimos contienen todas las palabras de la
/// consulta. Ordena por relevancia (coincidencia exacta primero).
///
/// Se llama en cada pulsación de tecla, así que solo normaliza la consulta: los
/// títulos y sinónimos ya vienen normalizados desde [Topic.fromJson].
List<Topic> matchTopics(String query, List<Topic> topics, {int limit = 5}) {
  final qn = topicNorm(query);
  final qTokens = topicTokens(qn);
  if (qTokens.isEmpty) return const [];

  final scored = <(int, Topic)>[];
  for (final t in topics) {
    var exact = false;
    var startsWith = false;
    for (final kn in t.normKeys) {
      if (kn == qn) exact = true;
      if (kn.startsWith(qn)) startsWith = true;
    }
    if (qTokens.every(t.tokens.contains)) {
      final score = exact ? 0 : (startsWith ? 1 : 2);
      scored.add((score, t));
    }
  }
  scored.sort(
    (a, b) =>
        a.$1 != b.$1 ? a.$1 - b.$1 : a.$2.title.length - b.$2.title.length,
  );
  return scored.take(limit).map((e) => e.$2).toList(growable: false);
}

final sharedPrefsProvider = FutureProvider<SharedPreferences>(
  (_) => SharedPreferences.getInstance(),
);

/// Lectura: último libro/capítulo, capítulos leídos por libro y días leídos.
class ReadingProgress {
  final int? lastBookId;
  final Map<int, int> chapters; // bookId -> último capítulo leído
  final Map<int, Set<int>> read; // bookId -> capítulos leídos
  final Set<String> days; // fechas "YYYY-MM-DD" con lectura
  final Map<String, int> visits; // "bookId:chapter" -> veces abierto
  final Map<int, String> completed; // bookId -> fecha en que se completó

  const ReadingProgress({
    this.lastBookId,
    this.chapters = const {},
    this.read = const {},
    this.days = const {},
    this.visits = const {},
    this.completed = const {},
  });

  int? get lastChapter => lastBookId == null ? null : chapters[lastBookId];

  int? chapterOf(int bookId) => chapters[bookId];

  int readCountFor(int bookId) => read[bookId]?.length ?? 0;

  int get totalRead => read.values.fold(0, (a, s) => a + s.length);

  /// Veces totales leídas por libro (contando relecturas).
  int visitsForBook(int bookId) {
    var n = 0;
    final prefix = '$bookId:';
    for (final e in visits.entries) {
      if (e.key.startsWith(prefix)) n += e.value;
    }
    return n;
  }
}

class ReadingProgressNotifier extends Notifier<ReadingProgress> {
  static const _lastBookKey = 'last_book';
  static const _chaptersKey = 'book_chapters';
  static const _readKey = 'read_chapters';
  static const _daysKey = 'read_days';
  static const _visitsKey = 'visit_counts';
  static const _completedKey = 'book_completed';

  @override
  ReadingProgress build() => const ReadingProgress();

  Future<void> load() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    final lastBook = prefs.getInt(_lastBookKey);

    final map = <int, int>{};
    final rawChapters = prefs.getString(_chaptersKey);
    if (rawChapters != null) {
      (json.decode(rawChapters) as Map<String, dynamic>).forEach(
        (k, v) => map[int.parse(k)] = v as int,
      );
    }

    final read = <int, Set<int>>{};
    final rawRead = prefs.getString(_readKey);
    if (rawRead != null) {
      (json.decode(rawRead) as Map<String, dynamic>).forEach((k, v) {
        read[int.parse(k)] = {for (final c in (v as List)) c as int};
      });
    }

    final days = (prefs.getStringList(_daysKey) ?? const []).toSet();

    final visits = <String, int>{};
    final rawVisits = prefs.getString(_visitsKey);
    if (rawVisits != null) {
      (json.decode(rawVisits) as Map<String, dynamic>).forEach(
        (k, v) => visits[k] = v as int,
      );
    }

    final completed = <int, String>{};
    final rawCompleted = prefs.getString(_completedKey);
    if (rawCompleted != null) {
      (json.decode(rawCompleted) as Map<String, dynamic>).forEach(
        (k, v) => completed[int.parse(k)] = v as String,
      );
    }

    state = ReadingProgress(
      lastBookId: lastBook,
      chapters: map,
      read: read,
      days: days,
      visits: visits,
      completed: completed,
    );
  }

  Future<void> visit(int bookId, int chapter, {int? totalChapters}) async {
    final today = _today();

    final chapters = Map<int, int>.from(state.chapters)..[bookId] = chapter;
    // Copia superficial y clona solo el libro que se toca: nada muta los demás
    // conjuntos, y esto corre justo al abrir el capítulo (mientras entra la
    // transición), así que cuanto menos trabajo, mejor.
    final read = Map<int, Set<int>>.from(state.read);
    read[bookId] = {...?read[bookId], chapter};
    final dayIsNew = !state.days.contains(today);
    final days = dayIsNew ? {...state.days, today} : state.days;
    final visits = Map<String, int>.from(state.visits);
    final vk = '$bookId:$chapter';
    visits[vk] = (visits[vk] ?? 0) + 1;

    // Snapshot: primera vez que se completa el libro.
    final justCompleted =
        totalChapters != null &&
        read[bookId]!.length >= totalChapters &&
        !state.completed.containsKey(bookId);
    final completed = justCompleted
        ? (Map<int, String>.from(state.completed)..[bookId] = today)
        : state.completed;

    state = ReadingProgress(
      lastBookId: bookId,
      chapters: chapters,
      read: read,
      days: days,
      visits: visits,
      completed: completed,
    );

    final prefs = await ref.read(sharedPrefsProvider.future);
    await prefs.setInt(_lastBookKey, bookId);
    await prefs.setString(
      _chaptersKey,
      json.encode(chapters.map((k, v) => MapEntry('$k', v))),
    );
    await prefs.setString(
      _readKey,
      json.encode(read.map((k, v) => MapEntry('$k', v.toList()))),
    );
    if (dayIsNew) await prefs.setStringList(_daysKey, days.toList());
    await prefs.setString(_visitsKey, json.encode(visits));
    // Solo cambia la primera vez que se termina un libro.
    if (justCompleted) {
      await prefs.setString(
        _completedKey,
        json.encode(completed.map((k, v) => MapEntry('$k', v))),
      );
    }
  }

  /// Reinicia todas las estadísticas de lectura.
  Future<void> reset() async {
    state = const ReadingProgress();
    final prefs = await ref.read(sharedPrefsProvider.future);
    for (final k in [
      _lastBookKey,
      _chaptersKey,
      _readKey,
      _daysKey,
      _visitsKey,
      _completedKey,
      'reading_seconds',
    ]) {
      await prefs.remove(k);
    }
  }

  String _today() {
    final n = DateTime.now();
    final m = n.month.toString().padLeft(2, '0');
    final d = n.day.toString().padLeft(2, '0');
    return '${n.year}-$m-$d';
  }
}

final readingProgressProvider =
    NotifierProvider<ReadingProgressNotifier, ReadingProgress>(
      ReadingProgressNotifier.new,
    );

// ---- Colecciones / playlists ----------------------------------------------

final collectionsProvider = FutureProvider<List<Collection>>((ref) async {
  final repo = await ref.watch(repositoryProvider.future);
  return repo.collections();
});

final collectionVersesProvider = FutureProvider.family<List<SavedVerse>, int>((
  ref,
  id,
) async {
  final repo = await ref.watch(repositoryProvider.future);
  return repo.versesIn(id);
});

/// Versículos del capítulo que ya están en Favoritos (para el toggle).
final chapterFavoritesProvider = FutureProvider.family<Set<int>, ChapterRef>((
  ref,
  c,
) async {
  final repo = await ref.watch(repositoryProvider.future);
  return repo.favoriteVerseIdsForChapter(c.bookId, c.chapter);
});

class ThemeModeNotifier extends Notifier<ThemeMode> {
  static const _key = 'theme_mode';

  @override
  ThemeMode build() => ThemeMode.system;

  Future<void> load() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    final v = prefs.getString(_key);
    state = switch (v) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  Future<void> setMode(ThemeMode mode) async {
    state = mode;
    final prefs = await ref.read(sharedPrefsProvider.future);
    await prefs.setString(_key, switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    });
  }

  Future<void> toggle() async {
    final next = switch (state) {
      ThemeMode.light => ThemeMode.dark,
      ThemeMode.dark => ThemeMode.system,
      ThemeMode.system => ThemeMode.light,
    };
    await setMode(next);
  }
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

class FontScaleNotifier extends Notifier<double> {
  static const _key = 'font_scale';
  static const minScale = 0.8;
  static const maxScale = 1.8;

  @override
  double build() => 1.0;

  Future<void> load() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    final v = prefs.getDouble(_key);
    if (v != null) state = v.clamp(minScale, maxScale);
  }

  Future<void> set(double v) async {
    final clamped = v.clamp(minScale, maxScale);
    if (clamped == state) return;
    state = clamped;
    final prefs = await ref.read(sharedPrefsProvider.future);
    await prefs.setDouble(_key, clamped);
  }
}

final fontScaleProvider = NotifierProvider<FontScaleNotifier, double>(
  FontScaleNotifier.new,
);

/// Interlineado (alto de línea) del texto de lectura. 1.9 = valor histórico.
class LineHeightNotifier extends Notifier<double> {
  static const _key = 'line_height';
  static const minHeight = 1.4;
  static const maxHeight = 2.4;

  @override
  double build() => 1.9;

  Future<void> load() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    final v = prefs.getDouble(_key);
    if (v != null) state = v.clamp(minHeight, maxHeight);
  }

  Future<void> set(double v) async {
    final clamped = v.clamp(minHeight, maxHeight);
    if (clamped == state) return;
    state = clamped;
    final prefs = await ref.read(sharedPrefsProvider.future);
    await prefs.setDouble(_key, clamped);
  }
}

final lineHeightProvider = NotifierProvider<LineHeightNotifier, double>(
  LineHeightNotifier.new,
);

/// Personalización del layout de lectura (alineación y disposición de
/// versículos). El interlineado vive aparte en [lineHeightProvider].
class ReaderLayout {
  final bool justify; // texto justificado
  final bool versePerLine; // un versículo por línea

  const ReaderLayout({this.justify = true, this.versePerLine = true});

  ReaderLayout copyWith({bool? justify, bool? versePerLine}) => ReaderLayout(
    justify: justify ?? this.justify,
    versePerLine: versePerLine ?? this.versePerLine,
  );
}

class ReaderLayoutNotifier extends Notifier<ReaderLayout> {
  static const _key = 'reader_layout';

  @override
  ReaderLayout build() => const ReaderLayout();

  Future<void> load() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    final raw = prefs.getString(_key);
    if (raw == null) return;
    final m = json.decode(raw) as Map<String, dynamic>;
    state = ReaderLayout(
      justify: m['justify'] as bool? ?? true,
      versePerLine: m['versePerLine'] as bool? ?? true,
    );
  }

  Future<void> _persist() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    await prefs.setString(
      _key,
      json.encode({
        'justify': state.justify,
        'versePerLine': state.versePerLine,
      }),
    );
  }

  Future<void> setJustify(bool v) async {
    state = state.copyWith(justify: v);
    await _persist();
  }

  Future<void> setVersePerLine(bool v) async {
    state = state.copyWith(versePerLine: v);
    await _persist();
  }
}

final readerLayoutProvider =
    NotifierProvider<ReaderLayoutNotifier, ReaderLayout>(
      ReaderLayoutNotifier.new,
    );

/// Historial de búsquedas recientes (las más nuevas primero, sin duplicados).
class RecentSearchesNotifier extends Notifier<List<String>> {
  static const _key = 'recent_searches';
  static const _max = 10;

  @override
  List<String> build() => const [];

  Future<void> load() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    state = prefs.getStringList(_key) ?? const [];
  }

  Future<void> add(String query) async {
    final t = query.trim();
    if (t.length < 2) return;
    final next = [
      t,
      ...state.where((e) => e.toLowerCase() != t.toLowerCase()),
    ].take(_max).toList();
    state = next;
    final prefs = await ref.read(sharedPrefsProvider.future);
    await prefs.setStringList(_key, next);
  }

  Future<void> clear() async {
    state = const [];
    final prefs = await ref.read(sharedPrefsProvider.future);
    await prefs.remove(_key);
  }
}

final recentSearchesProvider =
    NotifierProvider<RecentSearchesNotifier, List<String>>(
      RecentSearchesNotifier.new,
    );

/// Mantener la pantalla encendida mientras se lee.
class KeepAwakeNotifier extends Notifier<bool> {
  static const _key = 'keep_awake';

  @override
  bool build() => false;

  Future<void> load() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    state = prefs.getBool(_key) ?? false;
  }

  Future<void> set(bool v) async {
    state = v;
    final prefs = await ref.read(sharedPrefsProvider.future);
    await prefs.setBool(_key, v);
  }
}

final keepAwakeProvider = NotifierProvider<KeepAwakeNotifier, bool>(
  KeepAwakeNotifier.new,
);

// ---- Estadísticas ----------------------------------------------------------

final readingSecondsProvider = FutureProvider<int>((ref) async {
  final prefs = await ref.watch(sharedPrefsProvider.future);
  return prefs.getInt('reading_seconds') ?? 0;
});

final savedVerseCountProvider = FutureProvider<int>((ref) async {
  final repo = await ref.watch(repositoryProvider.future);
  return repo.savedVerseCount();
});

/// Acento activo: un índice de [accentPalettes] o, si supera
/// [kCustomColorFlag], un color libre empaquetado (ver [encodeCustomColor]).
/// Se conserva la clave antigua porque los valores 0..n siguen significando
/// lo mismo.
class AccentNotifier extends Notifier<int> {
  static const _key = 'accent_index';

  @override
  int build() => 0;

  Future<void> load() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    state = prefs.getInt(_key) ?? 0;
  }

  Future<void> set(int value) async {
    if (value == state) return;
    state = value;
    final prefs = await ref.read(sharedPrefsProvider.future);
    await prefs.setInt(_key, value);
  }

  Future<void> setCustom(Color color) => set(encodeCustomColor(color));
}

final accentProvider = NotifierProvider<AccentNotifier, int>(
  AccentNotifier.new,
);

/// Última pestaña del home (0 = Antiguo, 1 = Nuevo).
class TabIndexNotifier extends Notifier<int> {
  static const _key = 'home_tab';

  @override
  int build() => 0;

  Future<void> load() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    state = (prefs.getInt(_key) ?? 0).clamp(0, 1);
  }

  Future<void> set(int index) async {
    if (index == state) return;
    state = index;
    final prefs = await ref.read(sharedPrefsProvider.future);
    await prefs.setInt(_key, index);
  }
}

final tabIndexProvider = NotifierProvider<TabIndexNotifier, int>(
  TabIndexNotifier.new,
);

/// Posición de scroll por capítulo ("bookId:chapter" -> offset en píxeles).
class ScrollStore extends Notifier<Map<String, double>> {
  static const _key = 'scroll_offsets';

  @override
  Map<String, double> build() => {};

  Future<void> load() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    final raw = prefs.getString(_key);
    if (raw == null) return;
    final decoded = json.decode(raw) as Map<String, dynamic>;
    state = decoded.map((k, v) => MapEntry(k, (v as num).toDouble()));
  }

  double? offsetFor(int bookId, int chapter) => state['$bookId:$chapter'];

  Future<void> save(int bookId, int chapter, double offset) async {
    final key = '$bookId:$chapter';
    final current = state[key];
    // Se llama al desplazarse: si no cambia nada apreciable, no toca disco.
    if (offset <= 1) {
      if (current == null) return;
    } else if (current != null && (current - offset).abs() < 1) {
      return;
    }
    final map = Map<String, double>.from(state);
    if (offset <= 1) {
      map.remove(key);
    } else {
      map[key] = offset;
    }
    state = map;
    final prefs = await ref.read(sharedPrefsProvider.future);
    await prefs.setString(_key, json.encode(map));
  }
}

final scrollStoreProvider = NotifierProvider<ScrollStore, Map<String, double>>(
  ScrollStore.new,
);

// ---- Resaltado de versículos por color ------------------------------------

/// Mapa verseId -> color guardado (índice predefinido o color libre), para el
/// capítulo dado.
final chapterHighlightsProvider =
    FutureProvider.family<Map<int, int>, ChapterRef>((ref, c) async {
      final repo = await ref.watch(repositoryProvider.future);
      return repo.highlightsForChapter(c.bookId, c.chapter);
    });

/// Conteo de versículos por color: color guardado -> cantidad.
final highlightCountsProvider = FutureProvider<Map<int, int>>((ref) async {
  final repo = await ref.watch(repositoryProvider.future);
  return repo.highlightCounts();
});

final versesByColorProvider = FutureProvider.family<List<SavedVerse>, int>((
  ref,
  color,
) async {
  final repo = await ref.watch(repositoryProvider.future);
  return repo.versesByColor(color);
});

/// Colores libres que el usuario ya usó para resaltar, del más reciente al
/// más antiguo. Se guardan aparte de los resaltados para que sigan a mano en
/// el selector aunque no haya ningún versículo con ese color.
class CustomHighlightsNotifier extends Notifier<List<int>> {
  static const _key = 'custom_highlights';
  static const _max = 12;

  @override
  List<int> build() => const [];

  Future<void> load() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    final raw = prefs.getStringList(_key);
    if (raw == null) return;
    state = raw
        .map(int.tryParse)
        .whereType<int>()
        .where(isCustomColor)
        .toList(growable: false);
  }

  /// Añade (o reordena al frente) un color libre y devuelve su valor.
  Future<int> add(Color color) async {
    final value = encodeCustomColor(color);
    state = [
      value,
      ...state.where((v) => v != value),
    ].take(_max).toList(growable: false);
    await _save();
    return value;
  }

  /// Cambia un color guardado por otro (el llamador recolorea en la base los
  /// versículos que lo usaban). Devuelve el nuevo valor.
  Future<int> replace(int oldValue, Color color) async {
    final value = encodeCustomColor(color);
    final next = <int>[];
    for (final v in state) {
      final mapped = v == oldValue ? value : v;
      if (!next.contains(mapped)) next.add(mapped);
    }
    state = next;
    await _save();
    return value;
  }

  Future<void> remove(int value) async {
    if (!state.contains(value)) return;
    state = state.where((v) => v != value).toList(growable: false);
    await _save();
  }

  Future<void> clear() async {
    if (state.isEmpty) return;
    state = const [];
    await _save();
  }

  Future<void> _save() async {
    final prefs = await ref.read(sharedPrefsProvider.future);
    await prefs.setStringList(
      _key,
      state.map((v) => v.toString()).toList(growable: false),
    );
  }
}

final customHighlightsProvider =
    NotifierProvider<CustomHighlightsNotifier, List<int>>(
      CustomHighlightsNotifier.new,
    );
