import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import 'books.dart';

typedef PassageText = ({int end, String text});

class BibleEdition {
  const BibleEdition(this.id, this.name, this.credit);

  static const bundledId = 'bundled';
  static const bundled = BibleEdition(bundledId, 'Reina-Valera 1960', '');

  final String id;
  final String name;
  final String credit;

  factory BibleEdition.fromJson(Map<String, dynamic> json) {
    final id = json['id'] as String;
    final name = json['name'] as String;
    final credit = json['credit'] as String;
    if (!RegExp(r'^[a-z0-9][a-z0-9-]{0,63}$').hasMatch(id) ||
        name.trim().isEmpty ||
        name.length > 120 ||
        credit.length > 2000) {
      throw const FormatException('Identificación de la versión inválida');
    }
    return BibleEdition(id, name, credit);
  }

  Map<String, Object> toJson() => {'id': id, 'name': name, 'credit': credit};
}

Future<BibleEdition> loadBundledEdition(String text) async {
  try {
    final raw = await rootBundle.loadString('assets/data/edition.json');
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (data['sha256'] != sha256.convert(utf8.encode(text)).toString()) {
      return BibleEdition.bundled;
    }
    final info = BibleEdition.fromJson(data);
    return BibleEdition(BibleEdition.bundledId, info.name, info.credit);
  } catch (_) {
    return BibleEdition.bundled;
  }
}

class BibleEditionStore {
  BibleEditionStore(this.db);

  final DatabaseExecutor db;

  static Future<void> createTables(DatabaseExecutor db) async {
    final batch = db.batch();
    batch.execute('''
      CREATE TABLE bible_editions (
        id TEXT PRIMARY KEY, name TEXT NOT NULL, credit TEXT NOT NULL
      )
    ''');
    batch.execute('''
      CREATE TABLE bible_selection (
        slot INTEGER PRIMARY KEY CHECK(slot = 1), edition_id TEXT NOT NULL
      )
    ''');
    batch.execute('''
      CREATE TABLE verse_references (
        id INTEGER PRIMARY KEY,
        book_id INTEGER NOT NULL, chapter INTEGER NOT NULL, verse INTEGER NOT NULL,
        UNIQUE(book_id, chapter, verse)
      )
    ''');
    batch.execute('''
      CREATE TABLE edition_books (
        edition_id TEXT NOT NULL, book_id INTEGER NOT NULL, digest TEXT NOT NULL,
        chapter_count INTEGER NOT NULL, PRIMARY KEY(edition_id, book_id)
      )
    ''');
    batch.execute('''
      CREATE TABLE edition_verses (
        id INTEGER PRIMARY KEY,
        edition_id TEXT NOT NULL, book_id INTEGER NOT NULL,
        reference_id INTEGER NOT NULL, text TEXT NOT NULL,
        UNIQUE(edition_id, book_id, reference_id)
      )
    ''');
    batch.execute('''
      CREATE VIRTUAL TABLE edition_fts USING fts5(
        text, content='edition_verses', content_rowid='id',
        tokenize='unicode61 remove_diacritics 2'
      )
    ''');
    batch.execute('''
      CREATE TRIGGER edition_verses_insert AFTER INSERT ON edition_verses BEGIN
        INSERT INTO edition_fts(rowid, text) VALUES (new.id, new.text);
      END
    ''');
    batch.execute('''
      CREATE TRIGGER edition_verses_delete AFTER DELETE ON edition_verses BEGIN
        INSERT INTO edition_fts(edition_fts, rowid, text)
          VALUES ('delete', old.id, old.text);
      END
    ''');
    batch.execute('''
      CREATE TABLE pending_bible_books (
        edition_id TEXT NOT NULL, book_id INTEGER NOT NULL, digest TEXT NOT NULL,
        payload BLOB NOT NULL, PRIMARY KEY(edition_id, book_id)
      )
    ''');
    for (final book in canonicalBooks) {
      batch.insert('books', {
        'id': book.id,
        'name': book.name,
        'abbr': book.abbr,
        'testament': book.testament,
        'chapter_count': 0,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    await batch.commit(noResult: true);
    await createRangeTables(db);
    await BibleEditionStore(db).registerBundledReferences();
  }

  static Future<void> createRangeTables(DatabaseExecutor db) async {
    await db.execute('ALTER TABLE edition_verses ADD COLUMN end_verse INTEGER');
    await db.execute('''
      CREATE TABLE edition_range_members (
        edition_id TEXT NOT NULL, book_id INTEGER NOT NULL,
        member_id INTEGER NOT NULL, start_id INTEGER NOT NULL,
        PRIMARY KEY(edition_id, book_id, member_id)
      )
    ''');
  }

  Future<void> registerBundledReferences() => db.execute('''
    INSERT OR IGNORE INTO verse_references(id, book_id, chapter, verse)
    SELECT id, book_id, chapter, verse FROM verses
  ''');

  Future<void> saveEdition(BibleEdition info) async {
    await db.insert(
      'bible_editions',
      info.toJson(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<BibleEdition>> installed() async {
    final rows = await db.query(
      'bible_editions',
      orderBy: 'name COLLATE NOCASE',
    );
    final editions = rows.map(BibleEdition.fromJson).toList();
    if (!editions.any((e) => e.id == BibleEdition.bundledId)) {
      final legacy = await db.rawQuery('SELECT 1 FROM verses LIMIT 1');
      if (legacy.isNotEmpty) editions.insert(0, BibleEdition.bundled);
    }
    return editions;
  }

  Future<BibleEdition?> active() async {
    final versions = await installed();
    final rows = await db.query('bible_selection', where: 'slot = 1');
    final id = rows.firstOrNull?['edition_id'];
    return versions.where((e) => e.id == id).firstOrNull ??
        versions.where((e) => e.id == BibleEdition.bundledId).firstOrNull;
  }

  Future<void> select(BibleEdition edition) async {
    if (!(await installed()).any((item) => item.id == edition.id)) {
      throw StateError('La versión todavía no está descargada');
    }
    await db.insert('bible_selection', {
      'slot': 1,
      'edition_id': edition.id,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Map<int, String>> digests(String edition) async {
    final rows = await db.query(
      'edition_books',
      where: 'edition_id = ?',
      whereArgs: [edition],
    );
    return {
      for (final row in rows) row['book_id'] as int: row['digest'] as String,
    };
  }

  Future<int> ensureReference(int book, int chapter, int verse) async {
    await db.insert(
      'verse_references',
      _reference(book, chapter, verse),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    final rows = await db.query(
      'verse_references',
      columns: ['id'],
      where: 'book_id = ? AND chapter = ? AND verse = ?',
      whereArgs: [book, chapter, verse],
    );
    return rows.single['id'] as int;
  }

  static Map<String, int> _reference(int book, int chapter, int verse) => {
    // Keeps new references outside the legacy ID range.
    'id': 100000000 + book * 1000000 + chapter * 1000 + verse,
    'book_id': book, 'chapter': chapter, 'verse': verse,
  };

  Future<void> replaceBook(
    String edition,
    int book,
    String digest,
    Map<int, Map<int, PassageText>> chapters,
  ) async {
    final refs = db.batch();
    for (final chapter in chapters.entries) {
      for (final part in chapter.value.entries) {
        for (var verse = part.key; verse <= part.value.end; verse++) {
          refs.insert(
            'verse_references',
            _reference(book, chapter.key, verse),
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
      }
    }
    await refs.commit(noResult: true);

    await db.delete(
      'edition_range_members',
      where: 'edition_id = ? AND book_id = ?',
      whereArgs: [edition, book],
    );
    await db.delete(
      'edition_verses',
      where: 'edition_id = ? AND book_id = ?',
      whereArgs: [edition, book],
    );
    final batch = db.batch();
    for (final chapter in chapters.entries) {
      for (final verse in chapter.value.entries) {
        batch.rawInsert(
          '''
          INSERT INTO edition_verses(edition_id, book_id, reference_id, text, end_verse)
          SELECT ?, book_id, id, ?, ? FROM verse_references
          WHERE book_id = ? AND chapter = ? AND verse = ?
        ''',
          [
            edition,
            verse.value.text,
            verse.value.end,
            book,
            chapter.key,
            verse.key,
          ],
        );
      }
    }
    batch.rawInsert(
      '''
      INSERT INTO edition_range_members(edition_id, book_id, member_id, start_id)
      SELECT t.edition_id, t.book_id, m.id, v.id
      FROM edition_verses t JOIN verse_references v ON v.id=t.reference_id
      JOIN verse_references m ON m.book_id=v.book_id AND m.chapter=v.chapter
        AND m.verse BETWEEN v.verse + 1 AND t.end_verse
      WHERE t.edition_id=? AND t.book_id=? AND t.end_verse>v.verse
    ''',
      [edition, book],
    );
    batch.insert('edition_books', {
      'edition_id': edition,
      'book_id': book,
      'digest': digest,
      'chapter_count': chapters.keys.reduce((a, b) => a > b ? a : b),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await batch.commit(noResult: true);
  }
}
