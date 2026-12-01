import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/models.dart';
import '../state/providers.dart';
import '../state/tts_controller.dart';
import '../theme.dart';
import 'tv_audio.dart';
import 'tv_library.dart';
import 'tv_platform.dart';
import 'tv_reader.dart';
import 'tv_search.dart';
import 'tv_settings.dart';
import 'tv_widgets.dart';

class TvShell extends ConsumerStatefulWidget {
  const TvShell({super.key});
  @override
  ConsumerState<TvShell> createState() => _TvShellState();
}

class _TvShellState extends ConsumerState<TvShell> with WidgetsBindingObserver {
  late final VoidCallback _removeMedia;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _removeMedia = TvPlatform.listen((command) async {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final state = ref.read(ttsControllerProvider);
      final ctrl = ref.read(ttsControllerProvider.notifier);
      switch (command) {
        case 'toggle':
        case 'play':
          if (state.isActive) {
            if (command == 'toggle') {
              await ctrl.toggle();
            } else if (state.status == TtsStatus.paused) {
              await ctrl.resume();
            }
          } else {
            _continueReading(play: true);
          }
        case 'pause':
          await ctrl.pause();
        case 'stop':
          await ctrl.stop();
        case 'next':
          await ctrl.next();
        case 'previous':
          await ctrl.previous();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) ref.invalidate(tvVoiceProvider);
  }

  @override
  void dispose() {
    _removeMedia();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _continueReading({bool play = false}) {
    final progress = ref.read(readingProgressProvider);
    final audio = ref.read(ttsControllerProvider);
    openTvReader(
      context,
      bookId: audio.isActive ? audio.bookId! : progress.lastBookId ?? 19,
      chapter: audio.isActive ? audio.chapter! : progress.lastChapter ?? 23,
      verse: audio.isActive ? audio.verse : null,
      play: play,
    );
  }

  @override
  Widget build(BuildContext context) {
    final section = ref.watch(tvSectionProvider);
    ref.listen(ttsControllerProvider, (_, next) {
      if (next.error != null && ModalRoute.of(context)?.isCurrent == true) {
        tvMessage(context, next.error!);
      }
    });
    return PopScope(
      canPop: section == 'home',
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) ref.read(tvSectionProvider.notifier).state = 'home';
      },
      child: TvFrame(
        child: switch (section) {
          'search' => const TvSearch(),
          'books' => const TvBooks(),
          'saved' => const TvLibrary(),
          'settings' => const TvSettings(),
          'stats' => const TvStatistics(),
          _ => _home(),
        },
      ),
    );
  }

  Widget _home() {
    final c = context.appColors;
    final progress = ref.watch(readingProgressProvider);
    final books = ref.watch(booksProvider).valueOrNull ?? const <Book>[];
    final book = books
        .where((b) => b.id == (progress.lastBookId ?? 19))
        .firstOrNull;
    final chapter = progress.lastChapter ?? (book?.id == 19 ? 23 : 1);
    final pastoral = book?.id == 19 && chapter == 23;
    return ListView(
      padding: const EdgeInsets.all(4),
      children: [
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: c.surface,
            border: Border.all(color: c.divider),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Stack(
            children: [
              Positioned.fill(
                left: MediaQuery.sizeOf(context).width * .35,
                child: CustomPaint(painter: TvLandscape(c.accent)),
              ),
              Padding(
                padding: const EdgeInsets.all(30),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      progress.lastBookId == null
                          ? 'UN MOMENTO CON LA PALABRA'
                          : 'CONTINÚA DONDE LO DEJASTE',
                      style: TextStyle(
                        fontSize: 17,
                        letterSpacing: 2,
                        color: c.accent,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      pastoral
                          ? 'Nada me\nfaltará.'
                          : '${book?.name ?? 'La Biblia'}\nCapítulo $chapter',
                      style: TextStyle(
                        fontFamily: 'CrimsonPro',
                        fontSize: 70,
                        height: .98,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      '${book?.name ?? 'Salmos'} $chapter${pastoral ? ' · Jehová es mi pastor' : ''}',
                      style: TextStyle(
                        fontFamily: 'CrimsonPro',
                        fontSize: 27,
                        color: c.inkSoft,
                      ),
                    ),
                    const SizedBox(height: 22),
                    Wrap(
                      spacing: 16,
                      runSpacing: 16,
                      children: [
                        TvButton(
                          label: 'Continuar leyendo',
                          icon: Icons.arrow_forward,
                          primary: true,
                          autofocus: true,
                          onPressed: _continueReading,
                        ),
                        TvButton(
                          label: 'Escuchar',
                          icon: Icons.play_arrow_outlined,
                          onPressed: () => _continueReading(play: true),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 25),
        Text(
          'Tu espacio de lectura',
          style: TextStyle(
            fontFamily: 'CrimsonPro',
            fontSize: 32,
            color: c.ink,
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 16,
          runSpacing: 16,
          children: [
            for (final item in [
              ('books', 'Explorar la Biblia', Icons.menu_book_outlined),
              ('saved', 'Tus guardados', Icons.bookmark_border),
              ('stats', 'Tu lectura', Icons.insights_outlined),
            ])
              TvButton(
                label: item.$2,
                icon: item.$3,
                onPressed: () =>
                    ref.read(tvSectionProvider.notifier).state = item.$1,
              ),
          ],
        ),
      ],
    );
  }
}

class TvBooks extends ConsumerStatefulWidget {
  const TvBooks({super.key});
  @override
  ConsumerState<TvBooks> createState() => _TvBooksState();
}

class _TvBooksState extends ConsumerState<TvBooks> {
  String? _testament;
  @override
  Widget build(BuildContext context) => ref
      .watch(booksProvider)
      .when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => const Text('No se pudieron cargar los libros.'),
        data: (books) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Una biblioteca. Toda la Palabra.',
              style: Theme.of(context).textTheme.displayMedium,
            ),
            const SizedBox(height: 22),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final item in [
                  (null, 'Todos'),
                  ('OT', 'Antiguo Testamento'),
                  ('NT', 'Nuevo Testamento'),
                ])
                  TvButton(
                    label: item.$2,
                    selected: _testament == item.$1,
                    onPressed: () => setState(() => _testament = item.$1),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            Expanded(
              child: LayoutBuilder(
                builder: (_, size) {
                  final columns = math.max(2, (size.maxWidth / 260).floor());
                  final filtered = books
                      .where(
                        (b) => _testament == null || b.testament == _testament,
                      )
                      .toList();
                  // Intrinsic row heights let enlarged text wrap rather than clip in a grid.
                  return SingleChildScrollView(
                    child: Column(
                      children: [
                        for (var i = 0; i < filtered.length; i += columns)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 14),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (var j = 0; j < columns; j++)
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.only(right: 14),
                                      child: i + j >= filtered.length
                                          ? const SizedBox()
                                          : TvButton(
                                              label:
                                                  '${filtered[i + j].name}\n${filtered[i + j].chapterCount} capítulos',
                                              onPressed: () => tvChooseChapter(
                                                context,
                                                filtered[i + j],
                                                (chapter) => openTvReader(
                                                  context,
                                                  bookId: filtered[i + j].id,
                                                  chapter: chapter,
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
                },
              ),
            ),
          ],
        ),
      );
}

Future<void> tvChooseChapter(
  BuildContext context,
  Book book,
  ValueChanged<int> onChoose,
) => tvPanel<void>(context, book.name, [
  Text(
    'Elige un capítulo · ${book.chapterCount} capítulos',
    style: const TextStyle(fontSize: 21),
  ),
  Wrap(
    spacing: 12,
    runSpacing: 12,
    children: [
      for (var chapter = 1; chapter <= book.chapterCount; chapter++)
        TvButton(
          label: '$chapter',
          onPressed: () {
            Navigator.pop(context);
            onChoose(chapter);
          },
        ),
    ],
  ),
]);

class TvLandscape extends CustomPainter {
  const TvLandscape(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 600, size.height / 360);
    final stroke = Paint()
      ..color = color.withValues(alpha: .25)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    canvas.drawCircle(const Offset(460, 85), 48, stroke);
    canvas.drawCircle(
      const Offset(460, 85),
      60,
      Paint()..color = color.withValues(alpha: .035),
    );
    for (var i = 0; i < 9; i++) {
      final y = 220.0 + i * 12;
      canvas.drawPath(
        Path()
          ..moveTo(-50, y + 40)
          ..cubicTo(100, y - 10, 110, y - 25, 220, y + 15)
          ..cubicTo(340, y + 30, 350, y - 55, 450, y - 10)
          ..cubicTo(540, y + 30, 570, y - 10, 660, y),
        stroke,
      );
    }
    canvas.drawPath(
      Path()
        ..moveTo(200, 400)
        ..cubicTo(210, 325, 430, 340, 380, 290)
        ..cubicTo(340, 265, 460, 270, 450, 235),
      stroke,
    );
    for (final x in [500.0, 548.0]) {
      canvas.drawLine(Offset(x, 230), Offset(x, 165), stroke);
      canvas.drawPath(
        Path()
          ..moveTo(x, 145)
          ..cubicTo(x - 38, 190, x - 20, 210, x, 200)
          ..cubicTo(x + 25, 210, x + 25, 185, x, 145),
        stroke,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(TvLandscape oldDelegate) => color != oldDelegate.color;
}
