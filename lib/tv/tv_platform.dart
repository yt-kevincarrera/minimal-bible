import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Only the native TV UI mode enables the TV shell; width never selects it.
final televisionProvider = Provider<bool>((ref) => false);

class TvPlatform {
  static const channel = MethodChannel('minimal_bible/tv');
  static final _handlers = <Future<void> Function(String)>[];
  static Future<void> _mediaWork = Future<void>.value();

  static Future<bool> detect() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return await channel.invokeMethod<bool>('isTelevision') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static VoidCallback listen(Future<void> Function(String) handler) {
    _handlers.add(handler);
    channel.setMethodCallHandler((call) async {
      if (call.method == 'mediaKey' && _handlers.isNotEmpty) {
        final target = _handlers.last;
        _mediaWork = _mediaWork
            .catchError((Object _) {})
            .then((_) => target(call.arguments as String));
        await _mediaWork;
      }
    });
    return () => _handlers.remove(handler);
  }

  static Future<Map<String, dynamic>> voiceStatus() async {
    try {
      final value = await channel
          .invokeMapMethod<String, dynamic>('voiceStatus')
          .timeout(const Duration(seconds: 12));
      return value ?? {'status': 'error'};
    } catch (_) {
      return {'status': 'error'};
    }
  }

  static Future<bool> openVoiceSetup() async =>
      await channel.invokeMethod<bool>('openVoiceSetup') ?? false;
}
