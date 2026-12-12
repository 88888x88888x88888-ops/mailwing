import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:flutter/foundation.dart' show visibleForTesting;

class _CachedImage {
  final Uint8List bytes;
  final String contentType;

  const _CachedImage({
    required this.bytes,
    required this.contentType,
  });
}

class _FetchOutcome {
  final int statusCode;
  final Uint8List? bytes;
  final String? contentType;

  const _FetchOutcome({
    required this.statusCode,
    this.bytes,
    this.contentType,
  });
}

/// Hardened in-process loopback HTTP proxy that downloads remote email images
/// inside `mailwing.exe` so Windows split-tunnel VPN rules for `mailwing.exe`
/// cover all email images without exposing `msedgewebview2.exe` directly to
/// the network.
class EmailImageProxyService {
  static final EmailImageProxyService instance = EmailImageProxyService();

  static const int _maxRedirects = 5;
  static const Duration _fetchTimeout = Duration(seconds: 20);
  static const String _chromeLikeUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  final bool _allowLoopbackUpstreamForTests;
  final int maxCacheBytes;
  final int maxCacheEntries;
  final int maxImageBytes;

  HttpServer? _server;
  HttpClient? _client;
  Future<void>? _starting;
  String _token = '';
  final LinkedHashMap<String, _CachedImage> _cache =
      LinkedHashMap<String, _CachedImage>();
  final Map<String, Future<_FetchOutcome>> _inFlight =
      <String, Future<_FetchOutcome>>{};
  int _cacheBytes = 0;

  EmailImageProxyService({
    @visibleForTesting bool allowLoopbackUpstreamForTests = false,
    this.maxCacheBytes = 64 * 1024 * 1024,
    this.maxCacheEntries = 250,
    this.maxImageBytes = 15 * 1024 * 1024,
  }) : _allowLoopbackUpstreamForTests = allowLoopbackUpstreamForTests;

  bool get isRunning => _server != null;

  String get origin =>
      _server == null ? '' : 'http://127.0.0.1:${_server!.port}';

  Future<void> ensureStarted() {
    if (_server != null) return Future<void>.value();
    final active = _starting;
    if (active != null) return active;
    final future = _startInternal();
    _starting = future;
    return future.whenComplete(() {
      if (identical(_starting, future)) {
        _starting = null;
      }
    });
  }

  Future<void> _startInternal() async {
    if (_server != null) return;
    _token = _generateToken();
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12)
      ..maxConnectionsPerHost = 8
      ..autoUncompress = true;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _client = client;
    _server = server;
    unawaited(
      server.forEach(_handleRequest).catchError((_) {}),
    );
  }

  static String _generateToken() {
    final rng = Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  String proxyUrlFor(String remoteUrl) {
    if (!isRunning) return remoteUrl;
    final encoded = base64Url.encode(utf8.encode(remoteUrl));
    return '$origin/img/$_token?u=$encoded';
  }

  void clearCache() {
    _cache.clear();
    _cacheBytes = 0;
  }

  Future<void> dispose() async {
    final server = _server;
    final client = _client;
    _server = null;
    _client = null;
    _inFlight.clear();
    clearCache();
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
    if (client != null) {
      try {
        client.close(force: true);
      } catch (_) {}
    }
  }

  /// Returns true for private, loopback, link-local, CGNAT, multicast,
  /// unspecified, or otherwise non-public IP addresses to prevent SSRF.
  static bool isBlockedIpAddress(InternetAddress addr) {
    final raw = addr.rawAddress;
    if (raw.length == 4) {
      return _isBlockedIpv4(raw[0], raw[1], raw[2], raw[3]);
    }
    if (raw.length == 16) {
      // Unspecified :: or loopback ::1
      var allZeroFirst15 = true;
      for (var i = 0; i < 15; i++) {
        if (raw[i] != 0) {
          allZeroFirst15 = false;
          break;
        }
      }
      if (allZeroFirst15 && (raw[15] == 0 || raw[15] == 1)) {
        return true;
      }

      // IPv4-mapped IPv6 ::ffff:a.b.c.d
      var isV4Mapped = true;
      for (var i = 0; i < 10; i++) {
        if (raw[i] != 0) {
          isV4Mapped = false;
          break;
        }
      }
      if (isV4Mapped && raw[10] == 0xff && raw[11] == 0xff) {
        return _isBlockedIpv4(raw[12], raw[13], raw[14], raw[15]);
      }

      final b0 = raw[0];
      final b1 = raw[1];
      // Unique local fc00::/7
      if ((b0 & 0xfe) == 0xfc) return true;
      // Link-local fe80::/10
      if (b0 == 0xfe && (b1 & 0xc0) == 0x80) return true;
      // Multicast ff00::/8
      if (b0 == 0xff) return true;
      return false;
    }
    return true;
  }

  static bool _isBlockedIpv4(int a, int b, int c, int d) {
    // 0.0.0.0/8 ("this" network)
    if (a == 0) return true;
    // 10.0.0.0/8 (RFC1918)
    if (a == 10) return true;
    // 100.64.0.0/10 (CGNAT)
    if (a == 100 && b >= 64 && b <= 127) return true;
    // 127.0.0.0/8 (Loopback)
    if (a == 127) return true;
    // 169.254.0.0/16 (Link-local)
    if (a == 169 && b == 254) return true;
    // 172.16.0.0/12 (RFC1918)
    if (a == 172 && b >= 16 && b <= 31) return true;
    // 192.168.0.0/16 (RFC1918)
    if (a == 192 && b == 168) return true;
    // 224.0.0.0/4 (Multicast) and 240.0.0.0/4 (Reserved/broadcast)
    if (a >= 224) return true;
    return false;
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final res = request.response;
    try {
      if (request.method != 'GET') {
        res.statusCode = HttpStatus.methodNotAllowed;
        return;
      }
      if (request.uri.path != '/img/$_token') {
        res.statusCode = HttpStatus.forbidden;
        return;
      }

      final encoded = request.uri.queryParameters['u'];
      if (encoded == null || encoded.isEmpty) {
        res.statusCode = HttpStatus.badRequest;
        return;
      }

      String targetRaw;
      try {
        final padded = base64Url.normalize(encoded);
        targetRaw = utf8.decode(base64Url.decode(padded));
      } catch (_) {
        res.statusCode = HttpStatus.badRequest;
        return;
      }

      final parsed = Uri.tryParse(targetRaw);
      final scheme = parsed?.scheme.toLowerCase() ?? '';
      if (parsed == null ||
          (scheme != 'http' && scheme != 'https') ||
          parsed.host.trim().isEmpty) {
        res.statusCode = HttpStatus.badRequest;
        return;
      }

      final cacheKey = parsed.toString();
      final cached = _cache.remove(cacheKey);
      if (cached != null) {
        _cache[cacheKey] = cached;
        _writeImageResponse(res, cached.bytes, cached.contentType);
        return;
      }

      final outcome = await _inFlight.putIfAbsent(
        cacheKey,
        () => _fetchWithDedupe(cacheKey, parsed),
      );

      if (outcome.statusCode == HttpStatus.ok &&
          outcome.bytes != null &&
          outcome.contentType != null) {
        _writeImageResponse(res, outcome.bytes!, outcome.contentType!);
      } else {
        res.statusCode = outcome.statusCode;
      }
    } catch (_) {
      try {
        res.statusCode = HttpStatus.badGateway;
      } catch (_) {}
    } finally {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  void _writeImageResponse(
    HttpResponse res,
    Uint8List bytes,
    String contentType,
  ) {
    res.statusCode = HttpStatus.ok;
    res.headers.set(HttpHeaders.contentTypeHeader, contentType);
    res.headers.contentLength = bytes.length;
    res.headers.set('X-Content-Type-Options', 'nosniff');
    res.headers.set(HttpHeaders.cacheControlHeader, 'private, max-age=1800');
    res.add(bytes);
  }

  Future<_FetchOutcome> _fetchWithDedupe(String cacheKey, Uri initialUri) async {
    try {
      final outcome = await _fetchUpstream(initialUri);
      if (outcome.statusCode == HttpStatus.ok &&
          outcome.bytes != null &&
          outcome.contentType != null) {
        _storeInCache(
          cacheKey,
          _CachedImage(
            bytes: outcome.bytes!,
            contentType: outcome.contentType!,
          ),
        );
      }
      return outcome;
    } finally {
      _inFlight.remove(cacheKey);
    }
  }

  void _storeInCache(String key, _CachedImage item) {
    if (item.bytes.length > maxCacheBytes) return;
    final prev = _cache.remove(key);
    if (prev != null) {
      _cacheBytes -= prev.bytes.length;
    }
    while ((_cacheBytes + item.bytes.length > maxCacheBytes ||
            _cache.length >= maxCacheEntries) &&
        _cache.isNotEmpty) {
      final oldestKey = _cache.keys.first;
      final removed = _cache.remove(oldestKey);
      if (removed != null) {
        _cacheBytes -= removed.bytes.length;
      }
    }
    _cache[key] = item;
    _cacheBytes += item.bytes.length;
  }

  Future<_FetchOutcome> _fetchUpstream(Uri initialUri) async {
    final client = _client;
    if (client == null) {
      return const _FetchOutcome(statusCode: HttpStatus.serviceUnavailable);
    }

    var currentUri = initialUri;
    for (var hop = 0; hop <= _maxRedirects; hop++) {
      final scheme = currentUri.scheme.toLowerCase();
      if ((scheme != 'http' && scheme != 'https') ||
          currentUri.host.trim().isEmpty) {
        return const _FetchOutcome(statusCode: HttpStatus.badRequest);
      }

      if (!_allowLoopbackUpstreamForTests) {
        List<InternetAddress> resolved;
        try {
          resolved = await InternetAddress.lookup(currentUri.host)
              .timeout(const Duration(seconds: 8));
        } catch (_) {
          return const _FetchOutcome(statusCode: HttpStatus.badGateway);
        }
        if (resolved.isEmpty || resolved.any(isBlockedIpAddress)) {
          return const _FetchOutcome(statusCode: HttpStatus.forbidden);
        }
      }

      HttpClientRequest req;
      HttpClientResponse resp;
      try {
        req = await client.getUrl(currentUri).timeout(_fetchTimeout);
        req.followRedirects = false;
        req.persistentConnection = true;
        req.headers.set(
          HttpHeaders.acceptHeader,
          'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
        );
        req.headers.set(HttpHeaders.userAgentHeader, _chromeLikeUserAgent);
        req.headers.removeAll(HttpHeaders.refererHeader);
        req.headers.removeAll(HttpHeaders.cookieHeader);
        resp = await req.close().timeout(_fetchTimeout);
      } on TimeoutException {
        return const _FetchOutcome(statusCode: HttpStatus.gatewayTimeout);
      } catch (_) {
        return const _FetchOutcome(statusCode: HttpStatus.badGateway);
      }

      if (resp.statusCode == HttpStatus.movedPermanently ||
          resp.statusCode == HttpStatus.found ||
          resp.statusCode == HttpStatus.seeOther ||
          resp.statusCode == HttpStatus.temporaryRedirect ||
          resp.statusCode == HttpStatus.permanentRedirect) {
        await resp.drain<void>().catchError((_) {});
        final location = resp.headers.value(HttpHeaders.locationHeader);
        if (location == null || location.trim().isEmpty) {
          return const _FetchOutcome(statusCode: HttpStatus.badGateway);
        }
        currentUri = currentUri.resolve(location.trim());
        continue;
      }

      if (resp.statusCode != HttpStatus.ok) {
        await resp.drain<void>().catchError((_) {});
        return _FetchOutcome(statusCode: resp.statusCode);
      }

      final declaredType =
          (resp.headers.contentType?.mimeType ?? '').trim().toLowerCase();
      if (declaredType == 'image/svg+xml') {
        await resp.drain<void>().catchError((_) {});
        return const _FetchOutcome(
          statusCode: HttpStatus.unsupportedMediaType,
        );
      }

      final isExplicitImage = declaredType.startsWith('image/');
      final isGenericBinary =
          declaredType.isEmpty || declaredType == 'application/octet-stream';
      if (!isExplicitImage && !isGenericBinary) {
        await resp.drain<void>().catchError((_) {});
        return const _FetchOutcome(
          statusCode: HttpStatus.unsupportedMediaType,
        );
      }

      if (resp.contentLength > maxImageBytes) {
        await resp.drain<void>().catchError((_) {});
        return const _FetchOutcome(
          statusCode: HttpStatus.requestEntityTooLarge,
        );
      }

      final builder = BytesBuilder(copy: false);
      try {
        await for (final chunk in resp.timeout(_fetchTimeout)) {
          if (builder.length + chunk.length > maxImageBytes) {
            return const _FetchOutcome(
              statusCode: HttpStatus.requestEntityTooLarge,
            );
          }
          builder.add(chunk);
        }
      } on TimeoutException {
        return const _FetchOutcome(statusCode: HttpStatus.gatewayTimeout);
      } catch (_) {
        return const _FetchOutcome(statusCode: HttpStatus.badGateway);
      }

      final bytes = builder.takeBytes();
      if (bytes.isEmpty) {
        return const _FetchOutcome(statusCode: HttpStatus.badGateway);
      }

      final finalType = isExplicitImage
          ? declaredType
          : _sniffRasterImageMimeType(bytes);
      if (finalType == null) {
        return const _FetchOutcome(
          statusCode: HttpStatus.unsupportedMediaType,
        );
      }

      return _FetchOutcome(
        statusCode: HttpStatus.ok,
        bytes: bytes,
        contentType: finalType,
      );
    }

    return const _FetchOutcome(statusCode: HttpStatus.badGateway);
  }

  static String? _sniffRasterImageMimeType(Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return 'image/png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38 &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61) {
      return 'image/gif';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return 'image/bmp';
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x00 &&
        bytes[1] == 0x00 &&
        bytes[2] == 0x01 &&
        bytes[3] == 0x00) {
      return 'image/x-icon';
    }
    if (bytes.length >= 12 &&
        bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70 &&
        bytes[8] == 0x61 &&
        bytes[9] == 0x76 &&
        bytes[10] == 0x69 &&
        (bytes[11] == 0x66 || bytes[11] == 0x73)) {
      return 'image/avif';
    }
    return null;
  }
}
