import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';

import 'bible_editions.dart';
import 'books.dart';
import 'downloads.dart';

const bibleCatalogUrl = String.fromEnvironment('BIBLE_CATALOG_URL');

class CatalogEdition {
  CatalogEdition.fromJson(Map<String, dynamic> json, Uri base)
    : info = BibleEdition.fromJson(json),
      books = {
        for (final book in (json['books'] as List).cast<Map<String, dynamic>>())
          book['id'] as int: DownloadFile.fromJson(
            book,
            base,
            limit: 2 * 1024 * 1024,
          ),
      } {
    if (info.id == BibleEdition.bundledId ||
        books.length != (json['books'] as List).length ||
        books.length != canonicalBooks.length ||
        !canonicalBooks.every((book) => books.containsKey(book.id))) {
      throw const FormatException('El catálogo debe incluir los 66 libros');
    }
  }

  final BibleEdition info;
  final Map<int, DownloadFile> books;

  Map<int, DownloadFile> changedBooks(Map<int, String> installed) => {
    for (final entry in books.entries)
      if (installed[entry.key] != entry.value.digest) entry.key: entry.value,
  };

  Future<({int bytes, bool hasChanges})> estimate(Database db) async {
    final store = BibleEditionStore(db);
    final installed = await store.digests(info.id);
    final current = (await store.installed())
        .where((e) => e.id == info.id)
        .firstOrNull;
    final pending = await db.query(
      'pending_bible_books',
      columns: ['book_id', 'digest'],
      where: 'edition_id = ?',
      whereArgs: [info.id],
    );
    final available = {
      for (final row in pending) row['book_id'] as int: row['digest'],
    };
    final changed = changedBooks(installed);
    return (
      bytes: changed.entries.fold(
        0,
        (sum, book) =>
            sum +
            (available[book.key] == book.value.digest ? 0 : book.value.size),
      ),
      hasChanges:
          changed.isNotEmpty ||
          current?.name != info.name ||
          current?.credit != info.credit,
    );
  }
}

Future<List<CatalogEdition>> fetchBibleCatalog(String url) async {
  if (url.isEmpty) return const [];
  final client = http.Client();
  try {
    final uri = secureDownloadUri(url);
    final json = await downloadManifest(client, uri);
    final editions = (json['editions'] as List)
        .cast<Map<String, dynamic>>()
        .map((edition) => CatalogEdition.fromJson(edition, uri))
        .toList();
    if (editions.map((edition) => edition.info.id).toSet().length !=
        editions.length) {
      throw const FormatException('El catálogo contiene versiones duplicadas');
    }
    return editions;
  } finally {
    client.close();
  }
}

Future<void> installBibleEdition(
  Database db,
  CatalogEdition edition,
  void Function(int verifiedBooks, int totalBooks) progress, {
  http.Client? transport,
}) async {
  final store = BibleEditionStore(db);
  final changed = edition.changedBooks(await store.digests(edition.info.id));
  final client = transport ?? http.Client();
  final contents = <int, Map<int, Map<int, PassageText>>>{};
  try {
    for (final entry in changed.entries) {
      final book = entry.key;
      final file = entry.value;
      final rows = await db.query(
        'pending_bible_books',
        columns: ['payload'],
        where: 'edition_id = ? AND book_id = ? AND digest = ?',
        whereArgs: [edition.info.id, book, file.digest],
      );
      final cached = rows.firstOrNull?['payload'] as Uint8List?;
      final data = cached ?? await downloadBytes(client, file.uri, file.size);
      try {
        file.verify(data);
      } on FormatException {
        if (cached != null) {
          await db.delete(
            'pending_bible_books',
            where: 'edition_id = ? AND book_id = ?',
            whereArgs: [edition.info.id, book],
          );
        }
        rethrow;
      }
      contents[book] = await compute(_decodeBook, (book, data));
      if (cached == null) {
        await db.insert('pending_bible_books', {
          'edition_id': edition.info.id,
          'book_id': book,
          'digest': file.digest,
          'payload': data,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      progress(contents.length, changed.length);
    }
    await db.transaction((txn) async {
      final store = BibleEditionStore(txn);
      for (final book in contents.entries) {
        await store.replaceBook(
          edition.info.id,
          book.key,
          changed[book.key]!.digest,
          book.value,
        );
      }
      await store.saveEdition(edition.info);
      await txn.delete(
        'pending_bible_books',
        where: 'edition_id = ?',
        whereArgs: [edition.info.id],
      );
    });
  } finally {
    if (transport == null) client.close();
  }
}

Map<int, Map<int, PassageText>> _decodeBook((int, Uint8List) input) {
  final (id, bytes) = input;
  final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  final chapters = json['chapters'] as Map<String, dynamic>;
  if (json['bookId'] != id || chapters.isEmpty) {
    throw const FormatException('Libro descargado inválido');
  }
  if (!List.generate(
    chapters.length,
    (index) => '${index + 1}',
  ).every(chapters.containsKey)) {
    throw const FormatException('Libro descargado incompleto');
  }
  return {
    for (final chapter in chapters.entries)
      _number(chapter.key, 200): _decodeVerses(
        chapter.value as Map<String, dynamic>,
      ),
  };
}

Map<int, PassageText> _decodeVerses(Map<String, dynamic> verses) {
  if (verses.isEmpty) throw const FormatException('Capítulo vacío');
  final result = <int, PassageText>{};
  final occupied = <int>{};
  for (final verse in verses.entries) {
    final bounds = verse.key.split('-');
    final start = _number(bounds.first, 999);
    final end = _number(bounds.last, 999);
    if (bounds.length > 2 || (bounds.length == 2 && end <= start)) {
      throw const FormatException('Rango de versículos inválido');
    }
    for (var n = start; n <= end; n++) {
      if (!occupied.add(n)) {
        throw const FormatException('Versículos superpuestos');
      }
    }
    result[start] = (end: end, text: _verseText(verse.value as String));
  }
  return result;
}

int _number(String value, int max) {
  final number = int.tryParse(value);
  if (number == null || number < 1 || number > max || '$number' != value) {
    throw const FormatException('Referencia de versículo inválida');
  }
  return number;
}

String _verseText(String value) {
  if (value.trim().isEmpty) throw const FormatException('Versículo vacío');
  return value;
}
