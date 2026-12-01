import 'package:sqflite/sqflite.dart';

import 'models.dart';

// Compiladas una vez: se usan en cada búsqueda mientras se escribe.
final _reSpaces = RegExp(r'\s+');
final _reNotLetterOrDigit = RegExp(r'[^\p{L}\p{N}]', unicode: true);

class BibleRepository {
  BibleRepository(this._db, {this.editionId});
  final Database _db;
  final String? editionId;

  Future<List<Book>> allBooks() async {
    final rows = await _books();
    return rows.map(Book.fromRow).toList(growable: false);
  }

  Future<Book> book(int bookId) async {
    final rows = await _books(bookId);
    return Book.fromRow(rows.first);
  }

  Future<List<Map<String, Object?>>> _books([int? bookId]) {
    final filter = bookId == null ? '' : 'WHERE b.id = ?';
    final legacyFilter = bookId == null ? 'WHERE b.chapter_count > 0' : filter;
    final args = [?bookId];
    return editionId == null
        ? _db.rawQuery(
            'SELECT b.* FROM books b $legacyFilter ORDER BY b.id',
            args,
          )
        : _db.rawQuery(
            '''
          SELECT b.id, b.name, b.abbr, b.testament, e.chapter_count
          FROM books b JOIN edition_books e ON e.book_id = b.id AND e.edition_id = ?
          $filter ORDER BY b.id
        ''',
            [editionId, ...args],
          );
  }

  /// Títulos de sección por capítulo: verso -> título que lo introduce.
  Future<Map<int, String>> headingsFor(int bookId, int chapter) async {
    if (editionId != null) return const {};
    final rows = await _db.query(
      'headings',
      columns: ['verse', 'title'],
      where: 'book_id = ? AND chapter = ?',
      whereArgs: [bookId, chapter],
    );
    return {for (final r in rows) r['verse'] as int: r['title'] as String};
  }

  Future<List<Verse>> chapter(int bookId, int chapter) async {
    final rows = await _db.rawQuery(
      '''
      SELECT v.id, v.book_id, v.chapter, v.verse, $_endVerse AS end_verse, t.text
      FROM verse_references v $_textJoin
      WHERE v.book_id = ? AND v.chapter = ? ORDER BY v.verse
      ''',
      [..._editionArgs, bookId, chapter],
    );
    return rows.map(Verse.fromRow).toList(growable: false);
  }

  String get _endVerse => editionId == null ? 'NULL' : 't.end_verse';

  String get _memberJoin => editionId == null
      ? ''
      : '''
    LEFT JOIN edition_range_members m ON m.member_id=v.id AND m.book_id=v.book_id
      AND m.edition_id=?
  ''';

  String get _referenceJoin => editionId == null
      ? _textJoin
      : '''
    JOIN edition_verses t ON t.edition_id=? AND t.book_id=v.book_id
      AND t.reference_id=COALESCE(m.start_id,v.id)
  ''';

  String get _displayId =>
      editionId == null ? 'v.id' : 'COALESCE(m.start_id,v.id)';
  String get _startVerse => editionId == null
      ? 'v.verse'
      : '(SELECT verse FROM verse_references WHERE id=t.reference_id)';

  Future<List<int>> passageReferences(List<int> ids) async {
    if (editionId == null || ids.isEmpty) return ids;
    final members = await _db.query(
      'edition_range_members',
      columns: ['member_id'],
      where:
          "edition_id=? AND start_id IN (${List.filled(ids.length, '?').join(',')})",
      whereArgs: [editionId, ...ids],
    );
    return {...ids, for (final m in members) m['member_id'] as int}.toList();
  }

  List<String> get _editionArgs => [?editionId];

  String get _textJoin => editionId == null
      ? 'JOIN verses t ON t.book_id = v.book_id AND t.chapter = v.chapter AND t.verse = v.verse'
      : 'JOIN edition_verses t ON t.reference_id = v.id '
            'AND t.book_id = v.book_id AND t.edition_id = ?';

  /// Búsqueda de texto completo. Filtros opcionales:
  /// - [testament]: 'OT' / 'NT' para acotar al Antiguo o Nuevo Testamento.
  /// - [phrase]: true busca la frase exacta; false (por defecto) todas las
  ///   palabras en cualquier orden (con prefijo, como hasta ahora).
  Future<List<SearchHit>> search(
    String query, {
    int limit = 200,
    String? testament,
    bool phrase = false,
  }) async {
    final cleaned = query.trim();
    if (cleaned.isEmpty) return const [];
    final ftsQuery = phrase ? _toFtsPhrase(cleaned) : _toFtsQuery(cleaned);

    final selectedEdition = editionId;
    final fts = selectedEdition == null ? 'verses_fts' : 'edition_fts';
    final textJoin = selectedEdition == null
        ? 'JOIN verses t ON t.id = $fts.rowid JOIN verse_references v '
              'ON v.book_id = t.book_id AND v.chapter = t.chapter AND v.verse = t.verse'
        : 'JOIN edition_verses t ON t.id = $fts.rowid '
              'AND t.edition_id = ? JOIN verse_references v ON v.id = t.reference_id';
    final args = <Object?>[..._editionArgs, ftsQuery];
    var testamentFilter = '';
    if (testament != null) {
      testamentFilter = 'AND b.testament = ?';
      args.add(testament);
    }
    args.add(limit);

    final rows = await _db.rawQuery('''
      SELECT v.book_id, v.chapter, v.verse, $_endVerse AS end_verse, t.text,
             b.name AS book_name, b.abbr AS book_abbr,
             snippet($fts, 0, '<b>', '</b>', '…', 12) AS snippet
      FROM $fts
      $textJoin
      JOIN books  b ON b.id = v.book_id
      WHERE $fts MATCH ? $testamentFilter
      ORDER BY v.book_id, v.chapter, v.verse
      LIMIT ?
    ''', args);

    return rows
        .map(
          (r) => SearchHit(
            bookId: r['book_id'] as int,
            bookName: r['book_name'] as String,
            bookAbbr: r['book_abbr'] as String,
            chapter: r['chapter'] as int,
            verse: r['verse'] as int,
            endVerse: r['end_verse'] as int?,
            text: r['text'] as String,
            snippet: r['snippet'] as String,
          ),
        )
        .toList(growable: false);
  }

  List<String> _ftsTokens(String input) => input
      .split(_reSpaces)
      .where((t) => t.isNotEmpty)
      .map((t) => t.replaceAll(_reNotLetterOrDigit, ''))
      .where((t) => t.isNotEmpty)
      .toList();

  String _toFtsQuery(String input) {
    final tokens = _ftsTokens(input);
    if (tokens.isEmpty) return '""';
    return tokens.map((t) => '"$t"*').join(' ');
  }

  /// Frase exacta: las palabras deben aparecer juntas y en orden.
  String _toFtsPhrase(String input) {
    final tokens = _ftsTokens(input);
    if (tokens.isEmpty) return '""';
    return '"${tokens.join(' ')}"';
  }

  /// Carga versículos concretos por referencia ([[bookId, chapter, verse], …]),
  /// conservando el orden de entrada. Para los índices de temas.
  Future<List<SavedVerse>> versesByRefs(List<List<int>> refs) async {
    if (refs.isEmpty) return const [];
    final clause = List.filled(
      refs.length,
      '(v.book_id = ? AND v.chapter = ? AND v.verse = ?)',
    ).join(' OR ');
    final args = <Object?>[
      ..._editionArgs,
      ..._editionArgs,
      for (final r in refs) ...r,
    ];
    final rows = await _db.rawQuery('''
      SELECT v.id AS verse_id, v.book_id, v.chapter, v.verse, $_startVerse AS start_verse, $_endVerse AS end_verse, t.text,
             b.name AS book_name, b.abbr AS book_abbr, 0 AS added_at
      FROM verse_references v $_memberJoin $_referenceJoin
      JOIN books b ON b.id = v.book_id
      WHERE $clause
    ''', args);
    final byKey = {
      for (final r in rows)
        '${r['book_id']}:${r['chapter']}:${r['verse']}': SavedVerse.fromRow(r),
    };
    final out = <SavedVerse>[];
    for (final r in refs) {
      final v = byKey['${r[0]}:${r[1]}:${r[2]}'];
      if (v != null) out.add(v);
    }
    return out;
  }

  // ---- Colecciones / playlists --------------------------------------------

  Future<List<Collection>> collections() async {
    final rows = await _db.rawQuery('''
      SELECT c.id, c.name, c.is_favorites,
        (SELECT COUNT(*) FROM collection_verses cv
         WHERE cv.collection_id = c.id) AS verse_count
      FROM collections c
      ORDER BY c.is_favorites DESC, c.position ASC, c.id ASC
    ''');
    return rows.map(Collection.fromRow).toList(growable: false);
  }

  Future<int> favoritesId() async {
    final rows = await _db.query(
      'collections',
      columns: ['id'],
      where: 'is_favorites = 1',
      limit: 1,
    );
    if (rows.isNotEmpty) return rows.first['id'] as int;
    return _db.insert('collections', {
      'name': 'Favoritos',
      'is_favorites': 1,
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'position': 0,
    });
  }

  Future<int> createCollection(String name) async {
    final maxPos =
        Sqflite.firstIntValue(
          await _db.rawQuery(
            'SELECT COALESCE(MAX(position), 0) FROM collections',
          ),
        ) ??
        0;
    return _db.insert('collections', {
      'name': name.trim(),
      'is_favorites': 0,
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'position': maxPos + 1,
    });
  }

  Future<void> renameCollection(int id, String name) => _db.update(
    'collections',
    {'name': name.trim()},
    where: 'id = ? AND is_favorites = 0',
    whereArgs: [id],
  );

  Future<void> deleteCollection(int id) async {
    await _db.delete(
      'collection_verses',
      where: 'collection_id = ?',
      whereArgs: [id],
    );
    await _db.delete(
      'collections',
      where: 'id = ? AND is_favorites = 0',
      whereArgs: [id],
    );
  }

  Future<void> addVersesToCollection(
    int collectionId,
    List<int> verseIds,
  ) async {
    if (verseIds.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final batch = _db.batch();
    for (final vid in verseIds) {
      batch.rawInsert(
        'INSERT OR IGNORE INTO collection_verses(collection_id, verse_id, added_at) '
        'VALUES (?, ?, ?)',
        [collectionId, vid, now],
      );
    }
    await batch.commit(noResult: true);
  }

  /// Versículos de [bookId]/[chapter] que ya están en Favoritos.
  Future<Set<int>> favoriteVerseIdsForChapter(int bookId, int chapter) async {
    final rows = await _db.rawQuery(
      '''
      SELECT $_displayId AS verse_id
      FROM collection_verses cv
      JOIN collections c ON c.id = cv.collection_id AND c.is_favorites = 1
      JOIN verse_references v ON v.id = cv.verse_id
      $_memberJoin
      WHERE v.book_id = ? AND v.chapter = ?
    ''',
      [..._editionArgs, bookId, chapter],
    );
    return {for (final r in rows) r['verse_id'] as int};
  }

  Future<void> removeVersesFromCollection(
    int collectionId,
    List<int> verseIds,
  ) async {
    if (verseIds.isEmpty) return;
    final ph = List.filled(verseIds.length, '?').join(',');
    await _db.rawDelete(
      'DELETE FROM collection_verses WHERE collection_id = ? AND verse_id IN ($ph)',
      [collectionId, ...verseIds],
    );
  }

  Future<void> removeVerseFromCollection(int collectionId, int verseId) =>
      _db.delete(
        'collection_verses',
        where: 'collection_id = ? AND verse_id = ?',
        whereArgs: [collectionId, verseId],
      );

  Future<List<SavedVerse>> versesIn(int collectionId) async {
    final rows = await _db.rawQuery(
      '''
      SELECT v.id AS verse_id, v.book_id, v.chapter, v.verse, $_startVerse AS start_verse, $_endVerse AS end_verse,
             COALESCE(t.text, 'Versículo no disponible en esta versión') AS text,
             b.name AS book_name, b.abbr AS book_abbr, cv.added_at AS added_at
      FROM collection_verses cv
      JOIN verse_references v ON v.id = cv.verse_id
      $_memberJoin
      LEFT $_referenceJoin
      JOIN books  b ON b.id = v.book_id
      WHERE cv.collection_id = ?
      ORDER BY cv.added_at DESC, v.book_id, v.chapter, v.verse
    ''',
      [..._editionArgs, ..._editionArgs, collectionId],
    );
    return rows.map(SavedVerse.fromRow).toList(growable: false);
  }

  // ---- Resaltado por color -------------------------------------------------

  Future<Map<int, int>> highlightsForChapter(int bookId, int chapter) async {
    final rows = await _db.rawQuery(
      '''
      SELECT $_displayId AS verse_id, vh.color
      FROM verse_highlights vh
      JOIN verse_references v ON v.id = vh.verse_id
      $_memberJoin
      WHERE v.book_id = ? AND v.chapter = ?
    ''',
      [..._editionArgs, bookId, chapter],
    );
    return {for (final r in rows) r['verse_id'] as int: r['color'] as int};
  }

  Future<void> setHighlight(List<int> verseIds, int color) async {
    if (verseIds.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final batch = _db.batch();
    for (final vid in verseIds) {
      batch.insert('verse_highlights', {
        'verse_id': vid,
        'color': color,
        'added_at': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  /// Cambia de color todos los versículos resaltados con [from]. Se usa al
  /// editar un color libre de la paleta del usuario.
  Future<void> recolorHighlights(int from, int to) async {
    if (from == to) return;
    await _db.rawUpdate(
      'UPDATE verse_highlights SET color = ? WHERE color = ?',
      [to, from],
    );
  }

  Future<void> removeHighlights(List<int> verseIds) async {
    if (verseIds.isEmpty) return;
    final placeholders = List.filled(verseIds.length, '?').join(',');
    await _db.rawDelete(
      'DELETE FROM verse_highlights WHERE verse_id IN ($placeholders)',
      verseIds,
    );
  }

  /// Borra todos los datos del usuario: bibliotecas, favoritos y resaltados.
  /// Re-crea la biblioteca de Favoritos vacía.
  Future<void> wipeUserData() async {
    await _db.delete('collection_verses');
    await _db.delete('collections');
    await _db.delete('verse_highlights');
    await _db.insert('collections', {
      'name': 'Favoritos',
      'is_favorites': 1,
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'position': 0,
    });
  }

  Future<int> savedVerseCount() async {
    return Sqflite.firstIntValue(
          await _db.rawQuery(
            'SELECT COUNT(DISTINCT verse_id) FROM collection_verses',
          ),
        ) ??
        0;
  }

  Future<Map<int, int>> highlightCounts() async {
    final rows = await _db.rawQuery(
      'SELECT color, COUNT(*) AS n FROM verse_highlights GROUP BY color',
    );
    return {for (final r in rows) r['color'] as int: r['n'] as int};
  }

  Future<List<SavedVerse>> versesByColor(int color) async {
    final rows = await _db.rawQuery(
      '''
      SELECT v.id AS verse_id, v.book_id, v.chapter, v.verse, $_startVerse AS start_verse, $_endVerse AS end_verse,
             COALESCE(t.text, 'Versículo no disponible en esta versión') AS text,
             b.name AS book_name, b.abbr AS book_abbr, vh.added_at AS added_at
      FROM verse_highlights vh
      JOIN verse_references v ON v.id = vh.verse_id
      $_memberJoin
      LEFT $_referenceJoin
      JOIN books  b ON b.id = v.book_id
      WHERE vh.color = ?
      ORDER BY vh.added_at DESC, v.book_id, v.chapter, v.verse
    ''',
      [..._editionArgs, ..._editionArgs, color],
    );
    return rows.map(SavedVerse.fromRow).toList(growable: false);
  }
}
