import 'dart:convert';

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
}
