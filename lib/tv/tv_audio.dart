import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/models.dart';
import '../state/tts_controller.dart';
import 'tv_platform.dart';
import 'tv_widgets.dart';

final tvVoiceProvider = FutureProvider<Map<String, dynamic>>(
  (ref) => TvPlatform.voiceStatus(),
);

Future<void> tvPlayVerse(
  BuildContext context,
  WidgetRef ref,
  int bookId,
  int chapter,
  List<Verse> verses,
  int index, {
  bool force = false,
  bool playOnly = false,
}) async {
  if (verses.isEmpty) return;
  final state = ref.read(ttsControllerProvider);
  final ctrl = ref.read(ttsControllerProvider.notifier);
  if (!force &&
      state.isFor(bookId, chapter) &&
      state.verse == verses[index].verse) {
    if (playOnly) {
      if (state.status == TtsStatus.paused) await ctrl.resume();
    } else {
      await ctrl.toggle();
    }
    return;
  }
  final voice = await ref.read(tvVoiceProvider.future);
  if (!context.mounted) return;
  if (voice['status'] != 'ready') {
    await tvVoicePanel(context, ref);
    return;
  }
  try {
    await ctrl.stop();
    await ctrl.prepareTvVoice(
      voice['engine'] as String,
      voice['name'] as String,
      voice['locale'] as String,
    );
    if (!context.mounted) return;
    await ctrl.start(bookId, chapter, verses, fromIndex: index);
  } catch (_) {
    await ctrl.stop();
    if (context.mounted) {
      ref.invalidate(tvVoiceProvider);
      tvMessage(
        context,
        'No se pudo iniciar la voz. Revisa el motor y la voz en español.',
      );
    }
  }
}

Future<void> tvVoicePanel(BuildContext context, WidgetRef ref) async {
  await tvPanel<void>(context, 'Voz y reproducción', [const _TvVoiceContent()]);
}

class _TvVoiceContent extends ConsumerWidget {
  const _TvVoiceContent();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final voice = ref.watch(tvVoiceProvider);
    final rate = ref.watch(ttsRateProvider);
    return voice.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, _) => const Text('No se pudo comprobar la voz.'),
      data: (value) {
        final status = value['status'];
        final message = switch (status) {
          'ready' => 'Voz española disponible sin conexión: ${value['name']}.',
          'missing_engine' =>
            'Falta el motor de voz. Instala un servicio compatible con este televisor y descarga una voz en español.',
          'missing_voice' =>
            'El motor está instalado, pero falta una voz española. Descárgala para escuchar sin conexión.',
          'network_voice' =>
            'No hay una voz española local lista. Descarga los datos de una voz para escuchar sin conexión.',
          _ =>
            'No se pudo iniciar el motor. Revisa la configuración y vuelve a comprobar.',
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(message, style: const TextStyle(fontSize: 23, height: 1.5)),
            const SizedBox(height: 22),
            TvButton(
              label: status == 'missing_engine'
                  ? 'Buscar servicio de voz en la tienda'
                  : 'Configurar voz',
              icon: Icons.record_voice_over_outlined,
              onPressed: () async {
                final opened = await TvPlatform.openVoiceSetup();
                if (!opened && context.mounted) {
                  tvMessage(
                    context,
                    'No hay una tienda ni ajustes de voz disponibles en este TV.',
                  );
                }
              },
            ),
            const SizedBox(height: 16),
            TvButton(
              label: 'Volver a comprobar',
              icon: Icons.refresh,
              onPressed: () => ref.invalidate(tvVoiceProvider),
            ),
            const SizedBox(height: 22),
            Text(
              'Velocidad: ${rate.toStringAsFixed(2)}×',
              style: const TextStyle(fontSize: 23),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final v in const [.5, .75, 1.0, 1.25, 1.5, 2.0])
                  TvButton(
                    label: '$v×',
                    selected: rate == v,
                    onPressed: () =>
                        ref.read(ttsControllerProvider.notifier).setRate(v),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}
