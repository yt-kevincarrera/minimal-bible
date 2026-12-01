import 'app_update_manifest.dart';

bool get supportsAppUpdates => false;

Future<AppUpdateOffer?> checkAppUpdate(String url) async => null;

Stream<AppUpdateTransfer> watchAppUpdateTransfer() => const Stream.empty();

Future<AppUpdateTransfer> currentAppUpdateTransfer() async =>
    AppUpdateTransfer.fromMap(const {});

Future<void> startAppUpdateDownload(
  AppUpdateOffer offer, {
  required bool full,
}) async => throw UnsupportedError('Actualizaciones disponibles en Android');

Future<void> stopAppUpdateDownload({required bool cancel}) async =>
    throw UnsupportedError('Actualizaciones disponibles en Android');

Future<void> prepareAppUpdate(
  AppUpdateOffer offer, {
  required bool full,
}) async => throw UnsupportedError('Actualizaciones disponibles en Android');

Future<AppInstallResult> installAppUpdate(AppUpdateOffer offer) async =>
    throw UnsupportedError('Actualizaciones disponibles en Android');
