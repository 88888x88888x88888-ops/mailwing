import 'package:dio/dio.dart';

class BuiltInOAuthEntry {
  final String clientId;
  final String? brokerUrl;

  const BuiltInOAuthEntry({
    required this.clientId,
    this.brokerUrl,
  });

  bool get usesBroker => brokerUrl != null && brokerUrl!.isNotEmpty;
}

/// Built-in DiM-SoTiS OAuth2 application configuration.
///
/// Pass values at release build time via `--dart-define`:
///   `--dart-define=MAILWING_OAUTH_BROKER_URL=https://mailwing-oauth-broker.your-account.workers.dev`
///   --dart-define=MAILWING_GOOGLE_CLIENT_ID=...
///   --dart-define=MAILWING_YANDEX_CLIENT_ID=...
///   --dart-define=MAILWING_OUTLOOK_CLIENT_ID=...
///   --dart-define=MAILWING_MAILRU_CLIENT_ID=...
///
/// When configured, users NEVER see Client IDs or developer consoles — they just
/// type their email and click "Sign in with Google / Yandex / Outlook / Mail.ru"!
class OAuthAppConfig {
  static const String defaultBrokerUrl = String.fromEnvironment(
    'MAILWING_OAUTH_BROKER_URL',
    defaultValue: '',
  );

  static const Map<String, String> _compileTimeClientIds = {
    'gmail': String.fromEnvironment('MAILWING_GOOGLE_CLIENT_ID', defaultValue: ''),
    'yandex': String.fromEnvironment('MAILWING_YANDEX_CLIENT_ID', defaultValue: ''),
    'outlook': String.fromEnvironment('MAILWING_OUTLOOK_CLIENT_ID', defaultValue: ''),
    'mailru': String.fromEnvironment('MAILWING_MAILRU_CLIENT_ID', defaultValue: ''),
  };

  static Map<String, BuiltInOAuthEntry>? _brokerCache;

  /// Returns a compile-time or broker-discovered 1-click OAuth entry if available.
  static BuiltInOAuthEntry? getCachedEntry(String providerId) {
    final fromBroker = _brokerCache?[providerId];
    if (fromBroker != null && fromBroker.clientId.isNotEmpty) {
      return fromBroker;
    }
    final direct = (_compileTimeClientIds[providerId] ?? '').trim();
    if (direct.isNotEmpty) {
      return BuiltInOAuthEntry(
        clientId: direct,
        brokerUrl: defaultBrokerUrl.trim().isNotEmpty
            ? defaultBrokerUrl.trim()
            : null,
      );
    }
    return null;
  }

  /// Queries the optional Cloudflare OAuth Broker for enabled 1-click providers.
  static Future<Map<String, BuiltInOAuthEntry>> discoverFromBroker({
    String? brokerUrlOverride,
    Dio? dio,
  }) async {
    final base = (brokerUrlOverride ?? defaultBrokerUrl)
        .trim()
        .replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return const {};

    try {
      final client = dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 8),
            ),
          );
      final resp = await client.get<Map<String, dynamic>>('$base/providers');
      final providers = resp.data?['providers'];
      if (providers is Map) {
        final out = <String, BuiltInOAuthEntry>{};
        providers.forEach((key, val) {
          if (val is Map) {
            final cid = (val['clientId'] as String?)?.trim() ?? '';
            if (cid.isNotEmpty) {
              out[key.toString()] = BuiltInOAuthEntry(
                clientId: cid,
                brokerUrl: base,
              );
            }
          }
        });
        _brokerCache = out;
        return out;
      }
    } catch (_) {}
    return const {};
  }
}
