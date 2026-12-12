import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../data/provider_presets.dart';
import 'platform_bridge.dart';

class OAuth2TokenBundle {
  final String accessToken;
  final String refreshToken;
  final int expiresAtMs;

  const OAuth2TokenBundle({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAtMs,
  });

  bool isExpired({int bufferSeconds = 120}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return expiresAtMs > 0 && now >= (expiresAtMs - bufferSeconds * 1000);
  }
}

class OAuth2CancelToken {
  final Completer<void> _completer = Completer<void>();
  bool get isCancelled => _completer.isCompleted;
  Future<void> get onCancelled => _completer.future;
  void cancel() {
    if (!_completer.isCompleted) {
      _completer.complete();
    }
  }
}

class OAuth2Service {
  static const int preferredLoopbackPort = 48912;

  final Dio _dio;

  OAuth2Service({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 15),
                receiveTimeout: const Duration(seconds: 20),
                contentType: Headers.formUrlEncodedContentType,
                headers: const {'Accept': 'application/json'},
              ),
            );

  static String generateCodeVerifier() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(48, (_) => rnd.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static String computeS256Challenge(String verifier) {
    final digest = sha256.convert(utf8.encode(verifier));
    return base64UrlEncode(digest.bytes).replaceAll('=', '');
  }

  static String generateState() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(24, (_) => rnd.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static Uri buildAuthorizationUri({
    required OAuth2ProviderSpec spec,
    required String clientId,
    required String redirectUri,
    required String state,
    String? codeChallenge,
    String? loginHint,
  }) {
    final params = <String, String>{
      'client_id': clientId.trim(),
      'redirect_uri': redirectUri,
      'response_type': 'code',
      'scope': spec.scopes.join(' '),
      'state': state,
    };
    if (spec.supportsPkce && codeChallenge != null && codeChallenge.isNotEmpty) {
      params['code_challenge'] = codeChallenge;
      params['code_challenge_method'] = 'S256';
    }
    if (spec.authEndpoint.contains('google.com')) {
      params['access_type'] = 'offline';
      params['prompt'] = 'consent select_account';
    }
    if (loginHint != null && loginHint.trim().isNotEmpty) {
      params['login_hint'] = loginHint.trim();
    }
    return Uri.parse(spec.authEndpoint).replace(queryParameters: params);
  }

  /// Runs a complete RFC 8252 loopback OAuth2 authorization code (+ PKCE) flow.
  /// Supports both direct token exchange and Cloudflare OAuth Broker mode
  /// (where client_secret lives safely server-side).
  Future<OAuth2TokenBundle> authorizeInteractive({
    required OAuth2ProviderSpec spec,
    required String clientId,
    String clientSecret = '',
    String? providerId,
    String? brokerUrl,
    String? loginHint,
    bool isRu = true,
    Duration timeout = const Duration(minutes: 3),
    OAuth2CancelToken? cancelToken,
  }) async {
    final trimmedId = clientId.trim();
    if (trimmedId.isEmpty) {
      throw Exception(
        isRu
            ? 'Укажите OAuth2 Client ID для провайдера.'
            : 'Please provide an OAuth2 Client ID for this provider.',
      );
    }

    HttpServer server;
    try {
      server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        preferredLoopbackPort,
      );
    } catch (_) {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    }

    final redirectUri = 'http://127.0.0.1:${server.port}/callback';
    final verifier = generateCodeVerifier();
    final challenge = computeS256Challenge(verifier);
    final expectedState = generateState();

    final authUri = buildAuthorizationUri(
      spec: spec,
      clientId: trimmedId,
      redirectUri: redirectUri,
      state: expectedState,
      codeChallenge: spec.supportsPkce ? challenge : null,
      loginHint: loginHint,
    );

    final completer = Completer<String>();
    if (cancelToken != null) {
      unawaited(cancelToken.onCancelled.then((_) {
        if (!completer.isCompleted) {
          completer.completeError(
            Exception(isRu ? 'Вход OAuth2 отменён.' : 'OAuth2 sign-in cancelled.'),
          );
        }
      }));
    }
    final sub = server.listen((HttpRequest req) async {
      req.response.headers.set('X-Content-Type-Options', 'nosniff');
      req.response.headers.set(
        'Content-Security-Policy',
        "default-src 'none'; style-src 'unsafe-inline'",
      );

      if (req.method != 'GET' || req.uri.path != '/callback') {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      final q = req.uri.queryParameters;
      final error = q['error'];
      final state = q['state'];
      final code = q['code'];

      req.response.headers.contentType = ContentType.html;

      // Reject mismatched state with 400 WITHOUT aborting the active listener,
      // so unsolicited local tabs cannot DoS a pending browser sign-in.
      if (state != expectedState) {
        req.response.statusCode = HttpStatus.badRequest;
        req.response.write(_callbackHtml(
          title: isRu ? 'Проверка безопасности не пройдена' : 'Security Check Failed',
          body: isRu
              ? 'Недействительный параметр state. Продолжайте вход в основном окне браузера.'
              : 'Invalid state parameter. Continue signing in from your main browser tab.',
          success: false,
        ));
        await req.response.close();
        return;
      }

      if (error != null && error.isNotEmpty) {
        req.response.write(_callbackHtml(
          title: isRu ? 'Ошибка входа OAuth2' : 'OAuth2 Sign-In Failed',
          body: isRu
              ? 'Провайдер отклонил запрос авторизации. Вернитесь в MailWing и повторите попытку.'
              : 'The provider declined authorization. Return to MailWing to try again.',
          success: false,
        ));
        await req.response.close();
        if (!completer.isCompleted) {
          final safeErr = error.replaceAll(RegExp(r'[^A-Za-z0-9_.\- ]'), '');
          completer.completeError(Exception('OAuth2 error: $safeErr'));
        }
        return;
      }

      if (code == null || code.isEmpty) {
        req.response.statusCode = HttpStatus.badRequest;
        req.response.write(_callbackHtml(
          title: isRu ? 'Отсутствует код авторизации' : 'Missing Authorization Code',
          body: isRu
              ? 'Провайдер не передал код авторизации.'
              : 'No authorization code was returned by the provider.',
          success: false,
        ));
        await req.response.close();
        return;
      }

      req.response.write(_callbackHtml(
        title: isRu ? 'Готово! MailWing подключён' : 'All Set! MailWing Connected',
        body: isRu
            ? 'Можно закрыть эту вкладку и вернуться в приложение MailWing.'
            : 'You may close this browser tab and return to MailWing.',
        success: true,
      ));
      await req.response.close();
      if (!completer.isCompleted) {
        completer.complete(code);
      }
    });

    try {
      final opened = await PlatformBridge.openExternalUrl(authUri.toString());
      if (!opened) {
        throw Exception(
          isRu
              ? 'Не удалось открыть системный браузер для входа OAuth2.'
              : 'Could not open system browser for OAuth2 sign-in.',
        );
      }

      final code = await completer.future.timeout(
        timeout,
        onTimeout: () => throw TimeoutException(
          isRu
              ? 'Время ожидания входа в браузере истекло (3 мин).'
              : 'Browser sign-in timed out after 3 minutes.',
        ),
      );

      if (brokerUrl != null &&
          brokerUrl.trim().isNotEmpty &&
          providerId != null &&
          providerId.isNotEmpty) {
        return await exchangeViaBroker(
          brokerUrl: brokerUrl,
          providerId: providerId,
          code: code,
          redirectUri: redirectUri,
          codeVerifier: spec.supportsPkce ? verifier : null,
        );
      }

      return await exchangeAuthorizationCode(
        spec: spec,
        clientId: trimmedId,
        clientSecret: clientSecret.trim(),
        code: code,
        redirectUri: redirectUri,
        codeVerifier: spec.supportsPkce ? verifier : null,
      );
    } finally {
      await sub.cancel();
      await server.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _postTokenRequest(
    String url, {
    required dynamic data,
    Options? options,
  }) async {
    try {
      final resp = await _dio.post<dynamic>(
        url,
        data: data,
        options: options,
      );
      final body = resp.data;
      if (body is Map<String, dynamic>) return body;
      if (body is Map) return Map<String, dynamic>.from(body);
      if (body is String && body.trim().isNotEmpty) {
        final decoded = jsonDecode(body);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
      return const {};
    } on DioException catch (e) {
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        throw TimeoutException(e.message ?? 'OAuth2 request timed out');
      }
      if (e.type == DioExceptionType.connectionError ||
          e.error is SocketException) {
        throw SocketException(e.message ?? 'OAuth2 network connection failed');
      }
      final respData = e.response?.data;
      Map<String, dynamic>? errMap;
      if (respData is Map) {
        errMap = Map<String, dynamic>.from(respData);
      } else if (respData is String && respData.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(respData);
          if (decoded is Map) errMap = Map<String, dynamic>.from(decoded);
        } catch (_) {}
      }
      final status = e.response?.statusCode;
      final detail = errMap?['error_description'] ??
          errMap?['error'] ??
          (status != null ? 'HTTP $status' : (e.message ?? 'Unknown error'));
      throw Exception('OAuth2 token exchange failed: $detail');
    }
  }

  Future<OAuth2TokenBundle> exchangeViaBroker({
    required String brokerUrl,
    required String providerId,
    required String code,
    required String redirectUri,
    String? codeVerifier,
  }) async {
    final base = brokerUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final data = await _postTokenRequest(
      '$base/exchange',
      options: Options(contentType: Headers.jsonContentType),
      data: {
        'provider': providerId,
        'code': code,
        'redirect_uri': redirectUri,
        if (codeVerifier != null && codeVerifier.isNotEmpty)
          'code_verifier': codeVerifier,
      },
    );
    return _parseTokenResponse(data);
  }

  Future<OAuth2TokenBundle> refreshViaBroker({
    required String brokerUrl,
    required String providerId,
    required String refreshToken,
  }) async {
    final base = brokerUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final data = await _postTokenRequest(
      '$base/refresh',
      options: Options(contentType: Headers.jsonContentType),
      data: {
        'provider': providerId,
        'refresh_token': refreshToken,
      },
    );
    final parsed = _parseTokenResponse(data);
    return OAuth2TokenBundle(
      accessToken: parsed.accessToken,
      refreshToken:
          parsed.refreshToken.isNotEmpty ? parsed.refreshToken : refreshToken,
      expiresAtMs: parsed.expiresAtMs,
    );
  }

  Future<OAuth2TokenBundle> exchangeAuthorizationCode({
    required OAuth2ProviderSpec spec,
    required String clientId,
    required String code,
    required String redirectUri,
    String clientSecret = '',
    String? codeVerifier,
  }) async {
    final form = <String, dynamic>{
      'grant_type': 'authorization_code',
      'client_id': clientId.trim(),
      'code': code,
      'redirect_uri': redirectUri,
    };
    if (clientSecret.trim().isNotEmpty) {
      form['client_secret'] = clientSecret.trim();
    }
    if (codeVerifier != null && codeVerifier.isNotEmpty) {
      form['code_verifier'] = codeVerifier;
    }

    final data = await _postTokenRequest(
      spec.tokenEndpoint,
      data: form,
    );
    return _parseTokenResponse(data);
  }

  Future<OAuth2TokenBundle> refreshAccessToken({
    required OAuth2ProviderSpec spec,
    required String clientId,
    required String refreshToken,
    String clientSecret = '',
  }) async {
    final form = <String, dynamic>{
      'grant_type': 'refresh_token',
      'client_id': clientId.trim(),
      'refresh_token': refreshToken,
    };
    if (clientSecret.trim().isNotEmpty) {
      form['client_secret'] = clientSecret.trim();
    }

    final data = await _postTokenRequest(
      spec.tokenEndpoint,
      data: form,
    );
    final parsed = _parseTokenResponse(data);
    return OAuth2TokenBundle(
      accessToken: parsed.accessToken,
      refreshToken:
          parsed.refreshToken.isNotEmpty ? parsed.refreshToken : refreshToken,
      expiresAtMs: parsed.expiresAtMs,
    );
  }

  OAuth2TokenBundle _parseTokenResponse(Map<String, dynamic> data) {
    final access = (data['access_token'] as String?)?.trim() ?? '';
    if (access.isEmpty) {
      final errDesc = data['error_description'] ?? data['error'] ?? 'No access_token';
      throw Exception('OAuth2 token exchange failed: $errDesc');
    }
    final refresh = (data['refresh_token'] as String?)?.trim() ?? '';
    final expiresInSec = (data['expires_in'] as num?)?.toInt() ?? 3600;
    final expiresAtMs =
        DateTime.now().millisecondsSinceEpoch + expiresInSec * 1000;
    return OAuth2TokenBundle(
      accessToken: access,
      refreshToken: refresh,
      expiresAtMs: expiresAtMs,
    );
  }

  String _callbackHtml({
    required String title,
    required String body,
    required bool success,
  }) {
    final safeTitle = const HtmlEscape().convert(title);
    final safeBody = const HtmlEscape().convert(body);
    final accent = success ? '#22C55E' : '#FB7185';
    return '''<!doctype html>
<html><head><meta charset="utf-8"><title>$safeTitle</title>
<style>
body{margin:0;height:100vh;display:flex;align-items:center;justify-content:center;
background:linear-gradient(135deg,#0A101C,#10192B);color:#F4F7FB;
font-family:'Segoe UI',system-ui,sans-serif;}
.card{max-width:420px;padding:28px 30px;border-radius:18px;
background:rgba(16,24,39,0.88);border:1px solid rgba(255,255,255,0.14);
box-shadow:0 20px 60px rgba(0,0,0,0.45);text-align:center;}
.dot{width:14px;height:14px;border-radius:50%;background:$accent;margin:0 auto 14px;}
h1{font-size:20px;margin:0 0 10px;color:#fff;}
p{font-size:14px;line-height:1.5;color:#D6DFEC;margin:0;}
</style></head>
<body><div class="card"><div class="dot"></div><h1>$safeTitle</h1><p>$safeBody</p></div></body></html>''';
  }
}
