import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/app_update.dart';
import '../data/app_update_manifest.dart';

enum _Phase {
  initial,
  checking,
  current,
  offered,
  downloading,
  waiting,
  paused,
  downloaded,
  installing,
  error,
}

final appUpdateOfferProvider = FutureProvider<AppUpdateOffer?>(
  (_) => checkAppUpdate(appUpdatesUrl),
);

class AppUpdateBadge extends ConsumerWidget {
  const AppUpdateBadge({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!supportsAppUpdates || appUpdatesUrl.isEmpty) return child;
    final available = ref.watch(appUpdateOfferProvider).valueOrNull != null;
    return available
        ? Semantics(
            label: 'Actualización disponible',
            child: Badge(child: child),
          )
        : child;
  }
}

class _UpdateState {
  const _UpdateState(
    this.phase, {
    this.offer,
    this.message,
    this.progress,
    this.full = false,
  });

  final _Phase phase;
  final AppUpdateOffer? offer;
  final String? message;
  final double? progress;
  final bool full;

  bool get transferring =>
      phase == _Phase.downloading || phase == _Phase.waiting;
  bool get busy =>
      transferring || phase == _Phase.checking || phase == _Phase.installing;
}

class _Updates extends Notifier<_UpdateState> {
  @override
  _UpdateState build() {
    if (supportsAppUpdates && appUpdatesUrl.isNotEmpty) {
      final subscription = watchAppUpdateTransfer().listen(
        _changed,
        onError: (Object _) {},
      );
      ref.onDispose(subscription.cancel);
    }
    return const _UpdateState(_Phase.initial);
  }

  Future<void> check({bool refresh = true}) async {
    if (state.busy) return;
    state = const _UpdateState(_Phase.checking);
    try {
      if (refresh) ref.invalidate(appUpdateOfferProvider);
      final offer = await ref.read(appUpdateOfferProvider.future);
      state = _UpdateState(
        offer == null ? _Phase.current : _Phase.offered,
        offer: offer,
      );
      if (offer != null) _changed(await currentAppUpdateTransfer());
    } catch (_) {
      state = const _UpdateState(
        _Phase.error,
        message:
            'No se pudieron buscar actualizaciones. Revisa la conexión e inténtalo otra vez.',
      );
    }
  }

  Future<void> download({required bool full}) async {
    final offer = state.offer;
    if (offer == null || state.busy) return;
    state = _UpdateState(_Phase.downloading, offer: offer, full: full);
    try {
      await startAppUpdateDownload(offer, full: full);
    } catch (_) {
      state = _UpdateState(
        _Phase.offered,
        offer: offer,
        full: full,
        message: 'No se pudo iniciar la descarga. Inténtalo otra vez.',
      );
    }
  }

  void _changed(AppUpdateTransfer transfer) {
    final offer = state.offer;
    if (offer == null ||
        !transfer.matches(offer) ||
        state.phase == _Phase.installing) {
      return;
    }
    final phase = switch (transfer.phase) {
      'downloading' => _Phase.downloading,
      'waiting' => _Phase.waiting,
      'paused' => _Phase.paused,
      'ready' => _Phase.downloaded,
      _ => _Phase.offered,
    };
    state = _UpdateState(
      phase,
      offer: offer,
      full:
          transfer.digest == offer.release.apk.digest &&
          phase != _Phase.offered,
      progress: transfer.total > 0
          ? (transfer.received / transfer.total).clamp(0.0, 1.0)
          : null,
      message: switch (transfer.phase) {
        'failed' =>
          'No se pudo verificar la descarga. Puedes intentarlo otra vez.',
        'canceled' => 'Descarga cancelada.',
        _ => null,
      },
    );
  }

  Future<void> control({required bool cancel}) async {
    final current = state;
    try {
      await stopAppUpdateDownload(cancel: cancel);
    } catch (_) {
      state = _UpdateState(
        current.phase,
        offer: current.offer,
        full: current.full,
        progress: current.progress,
        message: 'No se pudo cambiar el estado de la descarga.',
      );
    }
  }

  Future<void> install() async {
    final current = state;
    final offer = current.offer;
    if (offer == null || current.phase != _Phase.downloaded) return;
    state = _UpdateState(_Phase.installing, offer: offer, full: current.full);
    try {
      await prepareAppUpdate(offer, full: current.full);
      final result = await installAppUpdate(offer);
      state = _UpdateState(
        _Phase.downloaded,
        offer: offer,
        full: current.full,
        message: result == AppInstallResult.needsPermission
            ? 'Autoriza la instalación para La Biblia en Android. Vuelve aquí y toca Instalar.'
            : 'Confirma la instalación en Android.',
      );
    } catch (_) {
      state = _UpdateState(
        _Phase.offered,
        offer: offer,
        full: current.full,
        message:
            'Android no pudo abrir esta actualización. Comprueba que pertenece al mismo canal de distribución.',
      );
    }
  }
}

final _updatesProvider = NotifierProvider<_Updates, _UpdateState>(_Updates.new);

class AppUpdatesScreen extends ConsumerStatefulWidget {
  const AppUpdatesScreen({super.key});

  @override
  ConsumerState<AppUpdatesScreen> createState() => _AppUpdatesScreenState();
}

class _AppUpdatesScreenState extends ConsumerState<AppUpdatesScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || appUpdatesUrl.isEmpty) return;
      final phase = ref.read(_updatesProvider).phase;
      if (phase == _Phase.initial ||
          phase == _Phase.current ||
          phase == _Phase.error) {
        ref.read(_updatesProvider.notifier).check(refresh: false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(_updatesProvider);
    final notifier = ref.read(_updatesProvider.notifier);
    final offer = state.offer;
    final theme = Theme.of(context);
    final partial = offer?.partial;
    final canDownload =
        offer != null && !state.busy && state.phase != _Phase.downloaded;
    final primaryIsFull = partial == null || state.full;
    final paused = state.phase == _Phase.paused;
    final label = switch (state.phase) {
      _Phase.installing => 'Verificando la actualización',
      _Phase.waiting => 'Esperando conexión',
      _Phase.paused => 'Descarga en pausa',
      _ => 'Descargando',
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Actualizaciones')),
      body: SafeArea(
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(20),
              children: [
                Text(
                  offer == null ? 'La Biblia' : 'Actualización disponible',
                  style: theme.textTheme.displayMedium,
                ),
                const SizedBox(height: 8),
                if (appUpdatesUrl.isEmpty)
                  const Text(
                    'Este paquete no tiene un canal de actualizaciones configurado.',
                  )
                else if (offer == null) ...[
                  if (state.phase == _Phase.current)
                    const Text(
                      'Ya tienes la versión más reciente para este dispositivo.',
                    ),
                  if (state.phase == _Phase.checking)
                    const LinearProgressIndicator(
                      semanticsLabel: 'Buscando actualizaciones',
                    ),
                  if (!state.busy)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton(
                        onPressed: () => notifier.check(),
                        child: const Text('Buscar actualizaciones'),
                      ),
                    ),
                ] else ...[
                  Text('Versión ${offer.release.version}'),
                  const SizedBox(height: 8),
                  if (partial != null)
                    Text('Descarga parcial · ${_size(partial.size)}'),
                  Text('Descarga completa · ${_size(offer.release.apk.size)}'),
                  const SizedBox(height: 16),
                  if (state.transferring ||
                      paused ||
                      state.phase == _Phase.installing) ...[
                    LinearProgressIndicator(
                      value: state.progress,
                      semanticsLabel: label,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      state.progress == null
                          ? label
                          : '$label · ${(state.progress! * 100).floor()} %',
                    ),
                  ],
                  if (state.transferring || paused)
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (state.transferring)
                          OutlinedButton(
                            onPressed: () => notifier.control(cancel: false),
                            child: const Text('Pausar'),
                          ),
                        TextButton(
                          onPressed: () => notifier.control(cancel: true),
                          child: const Text('Cancelar'),
                        ),
                      ],
                    ),
                  if (canDownload)
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton(
                          onPressed: () =>
                              notifier.download(full: primaryIsFull),
                          child: Text(
                            paused
                                ? 'Reanudar descarga'
                                : 'Descargar actualización',
                          ),
                        ),
                        if (partial != null && !primaryIsFull && !paused)
                          TextButton(
                            onPressed: () => notifier.download(full: true),
                            child: const Text('Descargar completa'),
                          ),
                      ],
                    ),
                  if (state.phase == _Phase.downloaded) ...[
                    const Text(
                      'La actualización está lista. Android te pedirá confirmar la instalación.',
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton(
                        onPressed: notifier.install,
                        child: const Text('Instalar'),
                      ),
                    ),
                  ],
                ],
                if (state.message != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(state.message!),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _size(int bytes) => bytes >= 1000000
    ? '${(bytes / 1000000).toStringAsFixed(1).replaceAll('.', ',')} MB'
    : '${(bytes / 1000).ceil()} kB';
