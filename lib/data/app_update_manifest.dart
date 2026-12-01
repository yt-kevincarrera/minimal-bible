import 'downloads.dart';

const appUpdatesUrl = String.fromEnvironment('APP_UPDATES_URL');
const apkSizeLimit = 512 * 1024 * 1024;

class AppUpdateRelease {
  AppUpdateRelease.fromJson(Map<String, dynamic> json, Uri base)
    : versionCode = json['versionCode'] as int,
      version = json['version'] as String,
      abi = json['abi'] as String,
      apk = DownloadFile.fromJson(
        json['apk'] as Map<String, dynamic>,
        base,
        limit: apkSizeLimit,
      ),
      updates = {
        for (final item
            in (json['updates'] as List).cast<Map<String, dynamic>>())
          item['fromSha256'] as String: DownloadFile.fromJson(
            item,
            base,
            limit: apkSizeLimit,
          ),
      } {
    if (versionCode < 1 ||
        version.trim().isEmpty ||
        version.length > 30 ||
        updates.keys.any(
          (digest) => !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest),
        )) {
      throw const FormatException('Actualización inválida');
    }
  }

  final int versionCode;
  final String version;
  final String abi;
  final DownloadFile apk;
  final Map<String, DownloadFile> updates;
}

class AppUpdateOffer {
  const AppUpdateOffer(
    this.release,
    this.basePath,
    this.baseDigest,
    this.partial,
  );

  final AppUpdateRelease release;
  final String basePath;
  final String? baseDigest;
  final DownloadFile? partial;
}

enum AppInstallResult { opened, needsPermission }

class AppUpdateTransfer {
  AppUpdateTransfer.fromMap(Map<Object?, Object?> data)
    : phase = data['phase'] as String?,
      digest = data['digest'] as String?,
      received = data['received'] as int? ?? 0,
      total = data['total'] as int? ?? 0;

  final String? phase;
  final String? digest;
  final int received;
  final int total;

  bool matches(AppUpdateOffer offer) =>
      digest == offer.release.apk.digest ||
      digest == offer.partial?.digest && digest != null;
}
