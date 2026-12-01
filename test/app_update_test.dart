import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:minimal_bible/data/app_update_platform_io.dart';
import 'package:minimal_bible/data/downloads.dart';

void main() {
  test('accepts release redirects and rejects unrelated destinations', () async {
    final latest = Uri.parse(
      'https://github.com/owner/repo/releases/latest/download/updates.json',
    );
    final visited = <String>[];
    final client = MockClient((request) async {
      visited.add(request.url.host);
      if (request.url == latest) {
        return http.Response(
          '',
          302,
          headers: {
            'location': '/owner/repo/releases/download/v1.1.0/updates.json',
          },
        );
      }
      if (request.url.host == 'github.com') {
        return http.Response(
          '',
          302,
          headers: {
            'location': 'https://release-assets.githubusercontent.com/item',
          },
        );
      }
      return http.Response('{"schema":1}', 200);
    });
    addTearDown(client.close);
    expect(await downloadManifest(client, latest), {'schema': 1});
    expect(visited, [
      'github.com',
      'github.com',
      'release-assets.githubusercontent.com',
    ]);

    final unrelated = MockClient(
      (_) async => http.Response(
        '',
        302,
        headers: {
          'location':
              'https://github.com/other/repo/releases/download/v1.1.0/updates.json',
        },
      ),
    );
    addTearDown(unrelated.close);
    await expectLater(
      downloadManifest(unrelated, latest),
      throwsA(isA<DownloadUnavailable>()),
    );
  });

  test(
    'reconstructs an update byte for byte and rejects out-of-range data',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'minimal-bible-update-test-',
      );
      final base = File('${directory.path}/base.apk');
      final update = File('${directory.path}/update.bin');
      final target = File('${directory.path}/output.apk');
      addTearDown(() async {
        for (final file in [base, update, target]) {
          if (await file.exists()) await file.delete();
        }
        await directory.delete();
      });

      await base.writeAsString('abcdef');
      Uint8List size(int n) =>
          (ByteData(4)..setUint32(0, n)).buffer.asUint8List();
      Future<File> writeUpdate(int offset) => update.writeAsBytes([
        ...ascii.encode('MBDELTA1C'),
        ...size(offset),
        ...size(3),
        ...ascii.encode('D'),
        ...size(2),
        ...ascii.encode('xyE'),
      ]);

      await writeUpdate(1);
      await reconstructApk(base, update, target, 5);
      expect(await target.readAsString(), 'bcdxy');

      await writeUpdate(5);
      await expectLater(
        reconstructApk(base, update, target, 5),
        throwsFormatException,
      );
    },
  );
}
