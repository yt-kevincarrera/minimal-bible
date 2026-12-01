import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:minimal_bible/data/bible_editions.dart';
import 'package:minimal_bible/data/database.dart';
import 'package:minimal_bible/data/models.dart';
import 'package:minimal_bible/main.dart';
import 'package:minimal_bible/screens/home_screen.dart';
import 'package:minimal_bible/state/bible_downloads.dart';
import 'package:minimal_bible/state/providers.dart';
import 'package:minimal_bible/state/tts_audio_handler.dart';
import 'package:minimal_bible/state/tts_controller.dart';
import 'package:minimal_bible/tv/tv_audio.dart';
import 'package:minimal_bible/tv/tv_platform.dart';
import 'package:minimal_bible/tv/tv_reader.dart';
import 'package:minimal_bible/tv/tv_shell.dart';

const books = [
  Book(id: 1, name: 'Génesis', abbr: 'Gn', testament: 'OT', chapterCount: 50),
  Book(id: 19, name: 'Salmos', abbr: 'Sal', testament: 'OT', chapterCount: 150),
  Book(id: 43, name: 'Juan', abbr: 'Jn', testament: 'NT', chapterCount: 21),
];
const verses = [
  Verse(
    id: 1,
    bookId: 19,
    chapter: 23,
    verse: 1,
    text: 'Texto sintético del primer versículo.',
  ),
  Verse(
    id: 2,
    bookId: 19,
    chapter: 23,
    verse: 2,
    text: 'Texto sintético del segundo versículo.',
  ),
];

Future<void> boot(
  WidgetTester tester, {
  required bool tv,
  double scale = 1,
  bool longVerse = false,
}) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({});
  tester.binding.defaultBinaryMessenger.setMockMessageHandler(
    'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
    (_) async => const StandardMessageCodec().encodeMessage([null]),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        televisionProvider.overrideWithValue(tv),
        databaseProvider.overrideWith((ref) async => BibleDatabase()),
        activeEditionProvider.overrideWith((ref) async => BibleEdition.bundled),
        installedEditionsProvider.overrideWith(
          (ref) async => [BibleEdition.bundled],
        ),
        booksProvider.overrideWith((ref) async => books),
        bookProvider.overrideWith(
          (ref, id) async => books.firstWhere((b) => b.id == id),
        ),
        chapterProvider.overrideWith(
          (ref, chapter) async => longVerse
              ? [
                  verses.first,
                  Verse(
                    id: 2,
                    bookId: 19,
                    chapter: 23,
                    verse: 2,
                    text: List.filled(
                      100,
                      'Texto sintético extenso.',
                    ).join(' '),
                  ),
                ]
              : verses,
        ),
        chapterHeadingsProvider.overrideWith(
          (ref, chapter) async => {1: 'Título sintético'},
        ),
        chapterHighlightsProvider.overrideWith((ref, chapter) async => {}),
        chapterFavoritesProvider.overrideWith((ref, chapter) async => {}),
        ttsAudioHandlerProvider.overrideWithValue(TtsAudioHandler()),
        tvVoiceProvider.overrideWith(
          (ref) async => {'status': 'missing_engine'},
        ),
      ],
      child: MediaQuery(
        data: MediaQueryData(
          size: const Size(1280, 720),
          textScaler: TextScaler.linear(scale),
        ),
        child: const MinimalBibleApp(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Large TV text remains readable with remote scrolling inside long verses',
    (tester) async {
      await boot(tester, tv: true, scale: 2, longVerse: true);
      await tester.ensureVisible(find.text('Continuar leyendo'));
      await tester.tap(find.text('Continuar leyendo'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'Versículo 2');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'Versículo 2');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
  testWidgets('A wide mobile screen keeps the existing mobile shell', (
    tester,
  ) async {
    await boot(tester, tv: false);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(TvShell), findsNothing);
    expect(find.byType(TabBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('Native TV mode selects the separate shell and remote reader', (
    tester,
  ) async {
    await boot(tester, tv: true);
    expect(find.byType(TvShell), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);
    await tester.tap(find.text('Continuar leyendo'));
    await tester.pumpAndSettle();
    expect(find.byType(TvReader), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Versículo 1');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Versículo 2');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Escuchar desde aquí'), findsOneWidget);
    await tester.tap(find.text('Cerrar'));
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Versículo 2');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
  testWidgets('TV settings opens the same edition selector as mobile', (
    tester,
  ) async {
    await boot(tester, tv: true);
    await tester.tap(find.byTooltip('Ajustes'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cambiar versión de la Biblia'));
    await tester.pumpAndSettle();
    expect(find.text('Versiones de la Biblia'), findsOneWidget);
    expect(find.text('Reina-Valera 1960'), findsOneWidget);
    await tester.tap(find.text('Cerrar'));
    await tester.pumpAndSettle();
    expect(find.text('Cambiar versión de la Biblia'), findsOneWidget);
  });
  testWidgets('TV playback reports a missing voice instead of silent success', (
    tester,
  ) async {
    await boot(tester, tv: true);
    await tester.tap(find.text('Continuar leyendo'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Escuchar desde aquí'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Falta el motor de voz'), findsOneWidget);
    expect(find.text('Buscar servicio de voz en la tienda'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
