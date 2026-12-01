import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/bible_editions.dart';
import '../state/providers.dart';
import '../theme.dart';

final tvSectionProvider = StateProvider<String>((ref) => 'home');

ThemeData buildTvTheme(Brightness brightness, {AccentPalette? palette}) {
  final dark = brightness == Brightness.dark;
  final bg = Color(dark ? 0xFF171915 : 0xFFF5F0E5);
  final surface = Color(dark ? 0xFF22261F : 0xFFEAE6D9);
  final ink = Color(dark ? 0xFFF3ECDF : 0xFF252B21);
  final soft = Color(dark ? 0xFFB9BBAC : 0xFF59634F);
  final accent = palette == null || palette.name == 'Cobre'
      ? Color(dark ? 0xFFDBB784 : 0xFF775322)
      : dark
      ? palette.dark
      : palette.light;
  final divider = Color(dark ? 0xFF4B5343 : 0xFFA0A68D);
  final base = dark
      ? buildDarkTheme(accentPalettes.first)
      : buildLightTheme(accentPalettes.first);
  TextStyle style(double size, {bool serif = false}) => TextStyle(
    fontFamily: serif ? 'CrimsonPro' : 'Inter',
    fontSize: size,
    color: ink,
  );
  return base.copyWith(
    scaffoldBackgroundColor: bg,
    colorScheme: base.colorScheme.copyWith(
      surface: surface,
      onSurface: ink,
      primary: accent,
      onPrimary: dark ? const Color(0xFF201B13) : const Color(0xFFFFFAF0),
    ),
    textTheme: TextTheme(
      displayLarge: style(54, serif: true),
      displayMedium: style(44, serif: true),
      displaySmall: style(40, serif: true),
      headlineLarge: style(36, serif: true),
      headlineMedium: style(34, serif: true),
      headlineSmall: style(30, serif: true),
      titleLarge: style(26),
      titleMedium: style(22),
      titleSmall: style(20),
      bodyLarge: style(26),
      bodyMedium: style(22),
      bodySmall: style(18),
      labelLarge: style(20),
      labelMedium: style(18),
      labelSmall: style(16),
    ),
    extensions: [
      AppColors(
        ink: ink,
        inkSoft: soft,
        accent: accent,
        bg: bg,
        surface: surface,
        divider: divider,
      ),
    ],
    dialogTheme: DialogThemeData(backgroundColor: surface),
  );
}

class TvButton extends StatefulWidget {
  const TvButton({
    super.key,
    this.label,
    this.icon,
    this.child,
    required this.onPressed,
    this.autofocus = false,
    this.primary = false,
    this.selected = false,
    this.focusNode,
    this.alignAtStart = false,
    this.onFocus,
    this.onKey,
    this.padding = const EdgeInsets.all(16),
  });
  final String? label;
  final IconData? icon;
  final Widget? child;
  final VoidCallback onPressed;
  final bool autofocus, primary, selected;
  final FocusNode? focusNode;
  final bool alignAtStart;
  final ValueChanged<bool>? onFocus;
  final KeyEventResult Function(KeyEvent)? onKey;
  final EdgeInsets padding;
  @override
  State<TvButton> createState() => _TvButtonState();
}

class _TvButtonState extends State<TvButton> {
  bool _focused = false;
  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final fg = widget.primary ? Theme.of(context).colorScheme.onPrimary : c.ink;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) =>
          widget.onKey?.call(event) ?? KeyEventResult.ignored,
      child: Semantics(
        button: true,
        selected: widget.selected,
        child: Material(
          color: widget.primary ? c.accent : c.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: _focused
                  ? c.ink
                  : widget.selected
                  ? c.accent
                  : c.divider,
              width: _focused ? 3 : 1,
            ),
          ),
          child: InkWell(
            focusNode: widget.focusNode,
            autofocus: widget.autofocus,
            borderRadius: BorderRadius.circular(12),
            onTap: widget.onPressed,
            onFocusChange: (value) {
              setState(() => _focused = value);
              widget.onFocus?.call(value);
              if (value) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    Scrollable.ensureVisible(
                      context,
                      alignmentPolicy: widget.alignAtStart
                          ? ScrollPositionAlignmentPolicy.explicit
                          : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
                    );
                  }
                });
              }
            },
            child: Padding(
              padding: widget.padding,
              child: DefaultTextStyle(
                style: TextStyle(fontFamily: 'Inter', fontSize: 20, color: fg),
                child: IconTheme(
                  data: IconThemeData(color: fg, size: 25),
                  child:
                      widget.child ??
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.icon != null) ...[
                            Icon(widget.icon),
                            const SizedBox(width: 12),
                          ],
                          if (widget.label != null)
                            Flexible(child: Text(widget.label!)),
                        ],
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void tvNavigate(BuildContext context, WidgetRef ref, String section) {
  ref.read(tvSectionProvider.notifier).state = section;
  Navigator.of(context).popUntil((route) => route.isFirst);
}

class TvFrame extends ConsumerWidget {
  const TvFrame({super.key, required this.child, this.reader = false});
  final Widget child;
  final bool reader;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.appColors;
    final section = ref.watch(tvSectionProvider);
    final edition =
        ref.watch(activeEditionProvider).valueOrNull ?? BibleEdition.bundled;
    final items = <(String, String, IconData)>[
      ('home', 'Inicio', Icons.home_outlined),
      ('search', 'Búsqueda rápida', Icons.search),
      ('books', 'Libros y capítulos', Icons.menu_book_outlined),
      ('saved', 'Guardados y bibliotecas', Icons.bookmark_border),
      ('stats', 'Tu lectura', Icons.insights_outlined),
      ('settings', 'Ajustes', Icons.tune),
    ];
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 22, 34, 24),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 72,
                child: Column(
                  children: [
                    Text(
                      'B.',
                      style: TextStyle(
                        fontFamily: 'CrimsonPro',
                        fontSize: 38,
                        color: c.accent,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            for (final item in items)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Tooltip(
                                  message: item.$2,
                                  child: Semantics(
                                    label: item.$2,
                                    child: TvButton(
                                      selected: reader
                                          ? item.$1 == 'books'
                                          : section == item.$1,
                                      onPressed: () =>
                                          tvNavigate(context, ref, item.$1),
                                      child: Icon(item.$3),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    TvButton(
                      icon: Icons.menu,
                      label: null,
                      child: Semantics(
                        label: 'Menú de navegación',
                        child: Icon(Icons.menu),
                      ),
                      onPressed: () => tvPanel(context, 'Todo, a un paso', [
                        for (final item in items)
                          TvButton(
                            label: item.$2,
                            icon: item.$3,
                            onPressed: () {
                              Navigator.pop(context);
                              tvNavigate(context, ref, item.$1);
                            },
                          ),
                        TvButton(
                          label: 'Ayuda del mando',
                          icon: Icons.help_outline,
                          onPressed: () {
                            Navigator.pop(context);
                            tvHelp(context);
                          },
                        ),
                      ]),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 25),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 25),
                      child: Row(
                        children: [
                          if (Navigator.canPop(context)) ...[
                            TvButton(
                              icon: Icons.arrow_back,
                              child: Semantics(
                                label: 'Volver',
                                child: Icon(Icons.arrow_back),
                              ),
                              onPressed: () => Navigator.pop(context),
                            ),
                            const SizedBox(width: 18),
                          ],
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'La Biblia',
                                  style: TextStyle(
                                    fontFamily: 'CrimsonPro',
                                    fontSize: 32,
                                    color: c.ink,
                                  ),
                                ),
                                Text(
                                  edition.name.toUpperCase(),
                                  style: TextStyle(
                                    fontSize: 12,
                                    letterSpacing: 2,
                                    color: c.inkSoft,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          TvButton(
                            label:
                                MediaQuery.textScalerOf(context).scale(20) >
                                        26 ||
                                    MediaQuery.sizeOf(context).width < 1100
                                ? 'Buscar'
                                : 'Una cita, una palabra, un tema…',
                            icon: Icons.search,
                            onPressed: () => tvNavigate(context, ref, 'search'),
                          ),
                          const SizedBox(width: 16),
                          TvButton(
                            label: 'Ayuda',
                            icon: Icons.help_outline,
                            onPressed: () => tvHelp(context),
                          ),
                        ],
                      ),
                    ),
                    Expanded(child: child),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<T?> tvPanel<T>(
  BuildContext context,
  String title,
  List<Widget> children,
) => showGeneralDialog<T>(
  context: context,
  barrierDismissible: true,
  barrierLabel: 'Cerrar panel',
  transitionDuration: Duration.zero,
  pageBuilder: (ctx, _, _) => SafeArea(
    child: Align(
      alignment: Alignment.centerRight,
      child: SizedBox(
        width: math.min(620, MediaQuery.sizeOf(ctx).width * .7),
        child: Material(
          color: ctx.appColors.surface,
          child: Padding(
            padding: const EdgeInsets.all(30),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          fontFamily: 'CrimsonPro',
                          fontSize: 36,
                          color: ctx.appColors.ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    TvButton(
                      autofocus: true,
                      label: 'Cerrar',
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                const SizedBox(height: 22),
                Expanded(
                  child: TvReadScroll(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final child in children)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 14),
                            child: child,
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  ),
);

class TvReadScroll extends StatefulWidget {
  const TvReadScroll({super.key, required this.child});
  final Widget child;
  @override
  State<TvReadScroll> createState() => _TvReadScrollState();
}

class _TvReadScrollState extends State<TvReadScroll> {
  final _scroll = ScrollController();
  final _focus = FocusNode();
  @override
  void dispose() {
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _focus,
    onKeyEvent: (_, e) {
      if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
        return KeyEventResult.ignored;
      }
      final down = e.logicalKey == LogicalKeyboardKey.arrowDown;
      final up = e.logicalKey == LogicalKeyboardKey.arrowUp;
      // Only scroll the read-only container when it itself has focus.
      if ((!up && !down) || !_scroll.hasClients || !_focus.hasPrimaryFocus) {
        return KeyEventResult.ignored;
      }
      _scroll.jumpTo(
        (_scroll.offset + (down ? 100 : -100)).clamp(
          0,
          _scroll.position.maxScrollExtent,
        ),
      );
      return KeyEventResult.handled;
    },
    child: SingleChildScrollView(controller: _scroll, child: widget.child),
  );
}

Future<void> tvHelp(
  BuildContext context,
) => tvPanel<void>(context, 'Ayuda del mando', [
  const Text(
    '↑ ↓  Recorrer versículos y opciones.\n\n←  Navegación desde un versículo.\n\n→  Elegir capítulo desde un versículo.\n\nOK  Abrir, elegir o ver acciones del versículo.\n\n▶ / ❚❚  Leer desde el versículo enfocado; pausa o reanuda si coincide con el audio actual.\n\n↩  Volver o cerrar el panel y recuperar el foco.\n\nSin botón Play: pulsa OK y elige Escuchar.\nVolumen y Home conservan su función del sistema.',
    style: TextStyle(fontSize: 21, height: 1.5),
  ),
]);

void tvMessage(BuildContext context, String message) {
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}

Future<String?> tvPrompt(
  BuildContext context,
  String title, {
  String initial = '',
  bool multiline = false,
}) async {
  final controller = TextEditingController(text: initial);
  final value = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 600,
        child: TextField(
          controller: controller,
          autofocus: true,
          maxLines: multiline ? 5 : 1,
          style: const TextStyle(fontSize: 22),
          onSubmitted: multiline ? null : (v) => Navigator.pop(ctx, v.trim()),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancelar'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, controller.text.trim()),
          child: const Text('Guardar'),
        ),
      ],
    ),
  );
  // The route may still be finishing its exit transition.
  await Future<void>.delayed(const Duration(milliseconds: 250));
  controller.dispose();
  return value;
}
