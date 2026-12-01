import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'screens/home_screen.dart';
import 'state/providers.dart';
import 'state/tts_audio_handler.dart';
import 'state/tts_controller.dart';
import 'theme.dart';
import 'tv/tv_platform.dart';
import 'tv/tv_shell.dart';
import 'tv/tv_widgets.dart';
import 'widgets/app_updates_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final television = await TvPlatform.detect();

  // En móvil, arranca el servicio de medios para poder leer en segundo plano
  // y mostrar la notificación con controles. En web/escritorio no aplica.
  final useAudioService =
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);
  final TtsAudioHandler handler;
  if (useAudioService) {
    handler = await AudioService.init(
      builder: TtsAudioHandler.new,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'dev.kevin.minimal_bible.tts',
        androidNotificationChannelName: 'Lectura en voz alta',
        androidNotificationOngoing: true,
        androidStopForegroundOnPause: true,
      ),
    );
  } else {
    handler = TtsAudioHandler();
  }

  runApp(
    ProviderScope(
      overrides: [
        ttsAudioHandlerProvider.overrideWithValue(handler),
        televisionProvider.overrideWithValue(television),
      ],
      child: const MinimalBibleApp(),
    ),
  );
}

class MinimalBibleApp extends ConsumerWidget {
  const MinimalBibleApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    final accent = ref.watch(accentProvider);
    final palette = accentPaletteFor(accent);
    final television = ref.watch(televisionProvider);
    return MaterialApp(
      title: 'La Biblia',
      debugShowCheckedModeBanner: false,
      theme: television
          ? buildTvTheme(Brightness.light, palette: palette)
          : buildLightTheme(palette),
      darkTheme: television
          ? buildTvTheme(Brightness.dark, palette: palette)
          : buildDarkTheme(palette),
      themeMode: television && themeMode == ThemeMode.system
          ? ThemeMode.dark
          : themeMode,
      locale: const Locale('es'),
      supportedLocales: const [Locale('es'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: const HomeShell(),
    );
  }
}

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () => ref.invalidate(appUpdateOfferProvider),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(themeModeProvider.notifier).load();
      ref.read(readingProgressProvider.notifier).load();
      ref.read(fontScaleProvider.notifier).load();
      ref.read(accentProvider.notifier).load();
      ref.read(tabIndexProvider.notifier).load();
      ref.read(scrollStoreProvider.notifier).load();
      ref.read(keepAwakeProvider.notifier).load();
      ref.read(ttsRateProvider.notifier).load();
      ref.read(lineHeightProvider.notifier).load();
      ref.read(readerLayoutProvider.notifier).load();
      ref.read(recentSearchesProvider.notifier).load();
      ref.read(customHighlightsProvider.notifier).load();
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dbAsync = ref.watch(databaseProvider);
    return dbAsync.when(
      data: (_) =>
          ref.watch(televisionProvider) ? const TvShell() : const HomeScreen(),
      loading: () => const _BootScreen(),
      error: (e, st) => _ErrorScreen(message: e.toString()),
    );
  }
}

class _BootScreen extends StatelessWidget {
  const _BootScreen();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<AppColors>()!;
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'La Biblia',
              style: TextStyle(
                fontFamily: 'CrimsonPro',
                fontSize: 36,
                fontWeight: FontWeight.w500,
                color: colors.ink,
              ),
            ),
            const SizedBox(height: 32),
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorScreen extends StatelessWidget {
  final String message;
  const _ErrorScreen({required this.message});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Text(
            'No se pudo abrir la base de datos.\n$message',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}
