import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:minimal_bible/data/bible_catalog.dart';
import 'package:minimal_bible/data/bible_editions.dart';
import 'package:minimal_bible/data/bible_repository.dart';
import 'package:minimal_bible/data/books.dart';
import 'package:minimal_bible/data/database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('opens the bundled Reina-Valera 1960 on a fresh database', () async {
    const text = 'Texto preinstalado de prueba';
    final verses = utf8.encode(
      jsonEncode({
        for (final book in canonicalBooks)
          book.jsonKey: {
            '1': {'1': text},
          },
      }),
    );
    final metadata = utf8.encode(
      jsonEncode({
        'id': 'reina-valera-1960',
        'name': 'Reina-Valera 1960',
        'credit': 'Crédito de prueba',
        'sha256': sha256.convert(verses).toString(),
      }),
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      final asset = utf8.decode(message!.buffer.asUint8List());
      final payload = switch (asset) {
        'assets/data/rv1960.json' => verses,
        'assets/data/edition.json' => metadata,
        _ => null,
      };
      return payload == null ? null : ByteData.sublistView(payload);
    });
    addTearDown(() {
      messenger.setMockMessageHandler('flutter/assets', null);
      rootBundle.evict('assets/data/rv1960.json');
      rootBundle.evict('assets/data/edition.json');
    });
    final database = BibleDatabase(databasePath: inMemoryDatabasePath);
    await database.open();
    addTearDown(database.close);

    final active = await BibleEditionStore(database.db).active();
    expect(active?.name, 'Reina-Valera 1960');
    expect(active?.credit, 'Crédito de prueba');
    expect(
      (await BibleRepository(database.db).chapter(1, 1)).single.text,
      text,
    );
  });

  test('resumes verified books and changes only the updated book', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler('flutter/assets', (_) async => null);
    addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));
    final database = BibleDatabase(databasePath: inMemoryDatabasePath);
    await database.open();
    addTearDown(database.close);
    final db = database.db;
    final store = BibleEditionStore(db);
    await db.insert('verses', {
      'id': 42,
      'book_id': 1,
      'chapter': 1,
      'verse': 1,
      'text': 'Texto original',
    });
    await store.registerBundledReferences();
    expect((await store.active())?.name, 'Reina-Valera 1960');
    final legacy = BibleRepository(db);
    await legacy.setHighlight([42], 3);
    final favorites = await legacy.favoritesId();
    await legacy.addVersesToCollection(favorites, [42]);

    final requests = <int>[];
    final contents = <int, List<int>>{};
    var interrupted = true;
    final client = MockClient((request) async {
      final book = int.parse(request.url.pathSegments.last);
      requests.add(book);
      if (interrupted && book == 3) return http.Response('', 503);
      return http.Response.bytes(contents[book]!, 200);
    });
    addTearDown(client.close);

    CatalogEdition catalog(String firstBook) {
      final books = <Map<String, Object>>[];
      for (var book = 1; book <= 66; book++) {
        final data = utf8.encode(
          jsonEncode({
            'bookId': book,
            'chapters': {
              '1': {'1': book == 1 ? firstBook : 'Texto del libro $book'},
            },
          }),
        );
        contents[book] = data;
        books.add({
          'id': book,
          'path': 'books/$book',
          'bytes': data.length,
          'sha256': sha256.convert(data).toString(),
        });
      }
      return CatalogEdition.fromJson({
        'id': 'example',
        'name': 'Versión de prueba',
        'credit': 'Crédito de prueba',
        'books': books,
      }, Uri.parse('https://example.test/bibles.json'));
    }

    final initial = catalog('Versículo descargado');
    await expectLater(
      installBibleEdition(db, initial, (_, _) {}, transport: client),
      throwsException,
    );
    expect(requests, [1, 2, 3]);
    expect((await store.installed()).map((edition) => edition.id), [
      BibleEdition.bundledId,
    ]);
    expect(
      (await initial.estimate(db)).bytes,
      lessThan(
        initial.books.values.fold<int>(0, (sum, book) => sum + book.size),
      ),
    );

    interrupted = false;
    requests.clear();
    await installBibleEdition(db, initial, (_, _) {}, transport: client);
    expect(requests, List.generate(64, (index) => index + 3));
    expect((await store.active())?.name, 'Reina-Valera 1960');
    await store.select(initial.info);
    expect((await store.active())?.name, initial.info.name);
    final edition = BibleRepository(db, editionId: initial.info.id);
    expect((await edition.chapter(1, 1)).single.id, 42);
    expect(
      (await edition.versesIn(favorites)).single.text,
      'Versículo descargado',
    );
    expect((await edition.versesByColor(3)).single.verseId, 42);
    expect(
      (await edition.search('versiculo')).single.text,
      'Versículo descargado',
    );
    expect((await legacy.chapter(1, 1)).single.text, 'Texto original');

    requests.clear();
    final updated = catalog('Versículo corregido');
    await installBibleEdition(db, updated, (_, _) {}, transport: client);
    expect(requests, [1]);
    expect(await edition.search('descargado'), isEmpty);
    expect(
      (await edition.search('corregido')).single.text,
      'Versículo corregido',
    );
    expect((await edition.versesIn(favorites)).single.verseId, 42);
    expect((await updated.estimate(db)).hasChanges, isFalse);
  });

  test(
    'preserves a saved interior reference while reading grouped verses',
    () async {
      final database = BibleDatabase(databasePath: inMemoryDatabasePath);
      await database.open();
      addTearDown(database.close);
      final db = database.db;
      final store = BibleEditionStore(db);
      final original = BibleRepository(db);
      final id = await store.ensureReference(1, 2, 2);
      final favorites = await original.favoritesId();
      await original.addVersesToCollection(favorites, [id]);
      await original.setHighlight([id], 3);

      const editionId = 'grouped';
      await db.transaction(
        (txn) => BibleEditionStore(txn).replaceBook(editionId, 1, 'digest', {
          2: {1: (end: 3, text: 'Pasaje agrupado')},
        }),
      );
      final grouped = BibleRepository(db, editionId: editionId);
      final verse = (await grouped.chapter(1, 2)).single;
      expect(verse.verseLabel, '1–3');
      expect(
        (await grouped.search('agrupado')).single.reference,
        'Génesis 2:1–3',
      );
      final saved = (await grouped.versesIn(favorites)).single;
      expect(saved.verseId, id);
      expect(saved.verseLabel, '1–3');
      expect(saved.text, verse.text);
      expect(
        (await grouped.versesByRefs([
          [1, 2, 2],
        ])).single.text,
        verse.text,
      );
      expect(await grouped.favoriteVerseIdsForChapter(1, 2), {verse.id});
      expect((await grouped.highlightsForChapter(1, 2))[verse.id], 3);
      expect((await original.versesIn(favorites)).single.verseId, id);
      expect(await grouped.passageReferences([verse.id]), contains(id));
    },
  );
  test(
    'upgrades an installed version 6 database with a selected edition',
    () async {
      final temp = await Directory.systemTemp.createTemp('bible-upgrade-');
      addTearDown(() => temp.delete(recursive: true));
      final path = '${temp.path}/bible.db';
      final before = BibleDatabase(databasePath: path);
      await before.open();
      final store = BibleEditionStore(before.db);
      const edition = BibleEdition('previous', 'Anterior', 'Crédito');
      await store.saveEdition(edition);
      await store.replaceBook(edition.id, 1, 'old', {
        1: {1: (end: 1, text: 'Texto instalado')},
      });
      await store.select(edition);
      final repo = BibleRepository(before.db, editionId: edition.id);
      final verse = (await repo.chapter(1, 1)).single;
      final fav = await repo.favoritesId();
      await repo.addVersesToCollection(fav, [verse.id]);
      await repo.setHighlight([verse.id], 4);
      await before.db.execute('DROP TABLE edition_range_members');
      await before.db.execute(
        'ALTER TABLE edition_verses DROP COLUMN end_verse',
      );
      await before.db.execute('PRAGMA user_version=6');
      await before.close();

      final after = BibleDatabase(databasePath: path);
      await after.open();
      addTearDown(after.close);
      expect((await BibleEditionStore(after.db).active())?.id, edition.id);
      final updated = BibleRepository(after.db, editionId: edition.id);
      expect((await updated.chapter(1, 1)).single.text, verse.text);
      expect((await updated.versesIn(fav)).single.verseId, verse.id);
      expect((await updated.highlightsForChapter(1, 1))[verse.id], 4);
    },
  );
}
