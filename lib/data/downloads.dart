import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

const downloadTimeout = Duration(seconds: 25);

Uri secureDownloadUri(String value, [Uri? base]) {
  final uri = base == null ? Uri.parse(value) : base.resolve(value);
  if (uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      (base != null && uri.origin != base.origin)) {
    throw const FormatException('Dirección de descarga inválida');
  }
  return uri;
}

class DownloadFile {
  DownloadFile.fromJson(
    Map<String, dynamic> json,
    Uri base, {
    required int limit,
  }) : uri = secureDownloadUri(json['path'] as String, base),
       size = json['bytes'] as int,
       digest = json['sha256'] as String {
    if (size <= 0 ||
        size > limit ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      throw const FormatException('Archivo de descarga inválido');
    }
  }

  final Uri uri;
  final int size;
  final String digest;

  void verify(Uint8List data) {
    if (data.length != size || sha256.convert(data).toString() != digest) {
      throw const FormatException('La descarga no pasó la verificación');
    }
  }
}

Future<Uint8List> downloadBytes(http.Client client, Uri uri, int limit) async {
  var current = uri;
  var response = await _get(client, current);
  for (
    var redirects = 0;
    redirects < 3 &&
        const {301, 302, 303, 307, 308}.contains(response.statusCode);
    redirects++
  ) {
    final location = response.headers['location'];
    await response.stream.listen(null).cancel();
    if (location == null) throw const DownloadUnavailable();
    current = _releaseRedirect(uri, current, location);
    response = await _get(client, current);
  }
  if (response.statusCode != 200) {
    await response.stream.listen(null).cancel();
    throw const DownloadUnavailable();
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in response.stream.timeout(downloadTimeout)) {
    if (bytes.length + chunk.length > limit) {
      throw const FormatException('La descarga supera el tamaño anunciado');
    }
    bytes.add(chunk);
  }
  return bytes.takeBytes();
}

Future<http.StreamedResponse> _get(http.Client client, Uri uri) {
  final request = http.Request('GET', uri)..followRedirects = false;
  return client.send(request).timeout(downloadTimeout);
}

Uri _releaseRedirect(Uri origin, Uri current, String location) {
  final segments = origin.pathSegments;
  final target = current.resolve(location);
  final destination = target.pathSegments;
  if (origin.origin == 'https://github.com' &&
      segments.length >= 5 &&
      segments[2] == 'releases' &&
      target.scheme == 'https' &&
      target.userInfo.isEmpty &&
      target.port == 443 &&
      ((target.host == 'github.com' &&
              destination.length >= 5 &&
              destination[0] == segments[0] &&
              destination[1] == segments[1] &&
              destination[2] == 'releases') ||
          target.host == 'release-assets.githubusercontent.com')) {
    return target;
  }
  throw const DownloadUnavailable();
}

Future<Map<String, dynamic>> downloadManifest(
  http.Client client,
  Uri uri,
) async {
  final bytes = await downloadBytes(client, uri, 2 * 1024 * 1024);
  final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  if (json['schema'] != 1) {
    throw const FormatException('Formato de catálogo incompatible');
  }
  return json;
}

class DownloadUnavailable implements Exception {
  const DownloadUnavailable();
}
