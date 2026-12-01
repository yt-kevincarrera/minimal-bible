import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'app_update_manifest.dart';
import 'downloads.dart';

const _android = MethodChannel('minimal_bible/updates');
const _updates = EventChannel('minimal_bible/update_progress');

bool get supportsAppUpdates => Platform.isAndroid;

Future<String> _digest(File file) async =>
    (await sha256.bind(file.openRead()).single).toString();

Future<AppUpdateOffer?> checkAppUpdate(String url) async {
  if (!supportsAppUpdates || url.isEmpty) return null;
  final current = (await _android.invokeMapMethod<String, Object?>(
    'installed',
  ))!;
  final basePath = current['path'] as String;
  final versionCode = current['versionCode'] as int;
  final abis = (current['abis'] as List).cast<String>();
  final uri = secureDownloadUri(url);
  final pending = File(
    path.join((await _updateDirectory()).path, 'manifest.json'),
  );
  final cache = await _cachedManifest(pending);
  final transfer = await currentAppUpdateTransfer();
  if (cache != null &&
      const {
        'downloading',
        'waiting',
        'paused',
        'ready',
      }.contains(transfer.phase)) {
    final previous = await _findOffer(cache, uri, basePath, versionCode, abis);
    if (previous != null && transfer.matches(previous)) return previous;
  }
  final client = http.Client();
  try {
    final data = await downloadManifest(client, uri);
    final offer = await _findOffer(data, uri, basePath, versionCode, abis);
    final temp = File('${pending.path}.next');
    await temp.writeAsString(jsonEncode(data), flush: true);
    await temp.rename(pending.path);
    return offer;
  } catch (_) {
    if (cache == null) rethrow;
    return _findOffer(cache, uri, basePath, versionCode, abis);
  } finally {
    client.close();
  }
}

Future<Map<String, dynamic>?> _cachedManifest(File file) async {
  try {
    final raw = await file.readAsString();
    return jsonDecode(raw) as Map<String, dynamic>;
  } catch (_) {
    return null;
  }
}

Future<AppUpdateOffer?> _findOffer(
  Map<String, dynamic> manifest,
  Uri uri,
  String basePath,
  int versionCode,
  List<String> abis,
) async {
  final releases = (manifest['releases'] as List)
      .cast<Map<String, dynamic>>()
      .map((item) => AppUpdateRelease.fromJson(item, uri))
      .where(
        (release) =>
            release.versionCode > versionCode &&
            (abis.contains(release.abi) || release.abi == 'universal'),
      )
      .toList();
  if (releases.isEmpty) return null;
  final version = releases.first.version;
  if (releases.any((r) => r.version != version)) {
    throw const FormatException(
      'El catálogo debe describir una sola versión de la app',
    );
  }
  final candidates = releases;
  final hasPartial = candidates.any((release) => release.updates.isNotEmpty);
  final baseDigest = hasPartial ? await _digest(File(basePath)) : null;
  for (final release in candidates) {
    final partial = release.updates[baseDigest];
    if (partial != null && partial.size < release.apk.size) {
      return AppUpdateOffer(release, basePath, baseDigest, partial);
    }
  }
  candidates.sort((a, b) => a.apk.size.compareTo(b.apk.size));
  return AppUpdateOffer(candidates.first, basePath, baseDigest, null);
}

Future<Directory> _updateDirectory() async {
  final cache = await getTemporaryDirectory();
  return Directory(path.join(cache.path, 'app-updates')).create();
}

File _apkFile(Directory directory, AppUpdateOffer offer) =>
    File(path.join(directory.path, '${offer.release.apk.digest}.apk'));

Stream<AppUpdateTransfer> watchAppUpdateTransfer() => _updates
    .receiveBroadcastStream()
    .map((event) => AppUpdateTransfer.fromMap(event as Map<Object?, Object?>));

Future<AppUpdateTransfer> currentAppUpdateTransfer() async =>
    AppUpdateTransfer.fromMap(
      (await _android.invokeMapMethod<Object?, Object?>('transfer')) ??
          const {},
    );

Future<void> startAppUpdateDownload(
  AppUpdateOffer offer, {
  required bool full,
}) {
  final asset = (full ? null : offer.partial) ?? offer.release.apk;
  return _android.invokeMethod<void>('startDownload', {
    'url': asset.uri.toString(),
    'digest': asset.digest,
    'bytes': asset.size,
  });
}

Future<void> stopAppUpdateDownload({required bool cancel}) =>
    _android.invokeMethod<void>(cancel ? 'cancelDownload' : 'pauseDownload');

Future<void> prepareAppUpdate(
  AppUpdateOffer offer, {
  required bool full,
}) async {
  final directory = await _updateDirectory();
  final apk = _apkFile(directory, offer);
  final asset = offer.release.apk;
  if (await apk.exists() && await _matches(apk, asset)) {
    return;
  }
  if (await apk.exists()) await apk.delete();
  final partial = full ? null : offer.partial;
  final download = partial ?? asset;
  final part = File(path.join(directory.path, '${download.digest}.part'));
  if (!await part.exists() || !await _matches(part, download)) {
    throw const FormatException('La descarga no está completa');
  }

  if (partial == null) {
    await part.rename(apk.path);
    return;
  }
  final base = File(offer.basePath);
  if (await _digest(base) != offer.baseDigest) {
    throw const FormatException(
      'La actualización parcial requiere otra versión instalada',
    );
  }
  final destination = File('${apk.path}.building');
  try {
    await reconstructApk(base, part, destination, asset.size);
    if (!await _matches(destination, asset)) {
      throw const FormatException('No se pudo verificar la actualización');
    }
    await destination.rename(apk.path);
    await part.delete();
  } finally {
    if (await destination.exists()) await destination.delete();
  }
}

Future<bool> _matches(File file, DownloadFile asset) async =>
    await file.length() == asset.size && await _digest(file) == asset.digest;

Future<AppInstallResult> installAppUpdate(AppUpdateOffer offer) async {
  final apk = _apkFile(await _updateDirectory(), offer);
  if (!await apk.exists() || !await _matches(apk, offer.release.apk)) {
    throw const FormatException(
      'La actualización ya no está en el dispositivo',
    );
  }
  final result = await _android.invokeMethod<String>('install', {
    'path': apk.path,
    'versionCode': offer.release.versionCode,
  });
  if (result == 'settings') return AppInstallResult.needsPermission;
  return AppInstallResult.opened;
}

/// MBDELTA1 is a stream of COPY-from-base and literal runs.
Future<void> reconstructApk(
  File base,
  File delta,
  File target,
  int bytes,
) async {
  final source = await base.open();
  try {
    final changes = await delta.open();
    try {
      final output = await target.open(mode: FileMode.write);
      try {
        if (ascii.decode(await _readExactly(changes, 8)) != 'MBDELTA1') {
          throw const FormatException('Formato de actualización incompatible');
        }
        final baseLength = await source.length();
        var written = 0;
        while (true) {
          final op = await changes.readByte();
          if (op == 69) break; // E: end
          if (op != 67 && op != 68) {
            throw const FormatException('Actualización incompleta');
          }
          final offset = op == 67 ? await _readSize(changes) : null;
          final length = await _readSize(changes);
          if (length <= 0 ||
              written + length > bytes ||
              (offset != null && offset + length > baseLength)) {
            throw const FormatException('Bloque de actualización inválido');
          }
          if (offset != null) await source.setPosition(offset);
          final input = offset == null ? changes : source;
          for (var remaining = length; remaining > 0;) {
            final count = remaining > 262144 ? 262144 : remaining;
            await output.writeFrom(await _readExactly(input, count));
            remaining -= count;
          }
          written += length;
        }
        if (written != bytes || await changes.readByte() != -1) {
          throw const FormatException('Tamaño de actualización inválido');
        }
      } finally {
        await output.close();
      }
    } finally {
      await changes.close();
    }
  } finally {
    await source.close();
  }
}

Future<int> _readSize(RandomAccessFile file) async =>
    ByteData.sublistView(await _readExactly(file, 4)).getUint32(0);

Future<Uint8List> _readExactly(RandomAccessFile file, int size) async {
  final bytes = await file.read(size);
  if (bytes.length != size) {
    throw const FormatException('Actualización incompleta');
  }
  return bytes;
}
