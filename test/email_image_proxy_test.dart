import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mailwing/services/email_image_proxy.dart';
import 'package:mailwing/services/html_sanitizer.dart';

final Uint8List _valid1x1Png = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

Future<({int statusCode, Map<String, String> headers, Uint8List body})> _rawGet(
  String url, {
  String method = 'GET',
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(method, Uri.parse(url));
    headers.forEach((k, v) => req.headers.set(k, v));
    final resp = await req.close();
    final builder = BytesBuilder(copy: false);
    await for (final chunk in resp) {
      builder.add(chunk);
    }
    final respHeaders = <String, String>{};
    resp.headers.forEach((name, values) {
      respHeaders[name.toLowerCase()] = values.join(', ');
    });
    return (
      statusCode: resp.statusCode,
      headers: respHeaders,
      body: builder.takeBytes(),
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('EmailImageProxyService SSRF IP filtering', () {
    test('blocks private, loopback, link-local, CGNAT, and multicast IPs', () {
      final blocked = <String>[
        '0.0.0.0',
        '10.0.0.1',
        '100.64.0.1',
        '100.127.255.254',
        '127.0.0.1',
        '127.0.5.1',
        '169.254.169.254',
        '172.16.0.1',
        '172.31.255.254',
        '192.168.1.1',
        '224.0.0.1',
        '255.255.255.255',
        '::',
        '::1',
        'fc00::1',
        'fd12:3456::1',
        'fe80::1',
        'ff02::1',
        '::ffff:127.0.0.1',
        '::ffff:192.168.1.10',
      ];
      for (final raw in blocked) {
        final addr = InternetAddress(raw);
        expect(
          EmailImageProxyService.isBlockedIpAddress(addr),
          isTrue,
          reason: 'Expected $raw to be blocked',
        );
      }

      final allowed = <String>[
        '8.8.8.8',
        '1.1.1.1',
        '54.230.1.1',
        '172.15.255.254',
        '172.32.0.1',
        '100.63.255.254',
        '100.128.0.1',
        '2606:4700::1111',
      ];
      for (final raw in allowed) {
        final addr = InternetAddress(raw);
        expect(
          EmailImageProxyService.isBlockedIpAddress(addr),
          isFalse,
          reason: 'Expected $raw to be allowed',
        );
      }
    });
  });

  group('HtmlEmailSanitizer.sanitizeForWebView proxy rewriting & CSP', () {
    test('rewrites all image URLs while keeping links untouched and locking img-src CSP', () {
      const origin = 'http://127.0.0.1:54321';
      String rewrite(String u) =>
          '$origin/img/tok123?u=${base64Url.encode(utf8.encode(u))}';

      const rawHtml = '''
<html>
<head>
  <style>
    .hero { background-image: url("https://cdn.example.com/bg.png"); }
  </style>
</head>
<body>
  <a href="https://shop.example.com/offer">Open Offer</a>
  <table>
    <tr>
      <td background="https://cdn.example.com/cell.jpg"
          style="background-image: url('https://cdn.example.com/inline.webp')">
        <img src="https://cdn.example.com/banner.jpg" width="600" height="300">
        <img src="https://track.example.com/open_track.gif" width="1" height="1">
      </td>
    </tr>
  </table>
</body>
</html>''';

      final res = HtmlEmailSanitizer.sanitizeForWebView(
        rawHtml,
        blockRemoteImages: false,
        remoteImageUrlRewriter: rewrite,
        proxyOriginForCsp: origin,
      );

      expect(res.trackerPixelsBlocked, 1);
      expect(res.blockedRemoteImages, 0);
      expect(res.html, contains('href="https://shop.example.com/offer"'));
      expect(res.html, isNot(contains('src="https://cdn.example.com/banner.jpg"')));
      expect(
        res.html,
        contains(rewrite('https://cdn.example.com/banner.jpg')),
      );
      expect(
        res.html,
        contains(rewrite('https://cdn.example.com/cell.jpg')),
      );
      expect(
        res.html,
        contains(rewrite('https://cdn.example.com/inline.webp')),
      );
      expect(
        res.html,
        contains(rewrite('https://cdn.example.com/bg.png')),
      );
      expect(res.html, contains('img-src http://127.0.0.1:54321 data:;'));
      expect(res.html, isNot(contains('img-src https:')));

      // When blockRemoteImages is true, all remote images stay blocked cleanly.
      final blocked = HtmlEmailSanitizer.sanitizeForWebView(
        rawHtml,
        blockRemoteImages: true,
        remoteImageUrlRewriter: rewrite,
        proxyOriginForCsp: origin,
      );
      expect(blocked.blockedRemoteImages, 4);
      expect(blocked.html, contains('img-src data:;'));
      expect(blocked.html, isNot(contains('/img/tok123')));
    });
  });

  group('EmailImageProxyService end-to-end HTTP server', () {
    late HttpServer upstream;
    late String upstreamOrigin;
    var upstreamHits = 0;
    String? lastSeenReferer;
    String? lastSeenCookie;

    setUp(() async {
      upstreamHits = 0;
      lastSeenReferer = null;
      lastSeenCookie = null;
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstreamOrigin = 'http://127.0.0.1:${upstream.port}';
      upstream.listen((req) async {
        upstreamHits++;
        lastSeenReferer = req.headers.value(HttpHeaders.refererHeader);
        lastSeenCookie = req.headers.value(HttpHeaders.cookieHeader);
        final path = req.uri.path;
        if (path == '/photo.png') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType('image', 'png');
          req.response.add(_valid1x1Png);
        } else if (path == '/page.html') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.html;
          req.response.write('<html>not an image</html>');
        } else if (path == '/icon.svg') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType('image', 'svg+xml');
          req.response.write('<svg xmlns="http://www.w3.org/2000/svg"/>');
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });
    });

    tearDown(() async {
      await upstream.close(force: true);
    });

    test('production mode blocks loopback upstream with 403 SSRF guard', () async {
      final prodProxy = EmailImageProxyService();
      await prodProxy.ensureStarted();
      addTearDown(prodProxy.dispose);

      final proxied = prodProxy.proxyUrlFor('$upstreamOrigin/photo.png');
      final res = await _rawGet(proxied);
      expect(res.statusCode, HttpStatus.forbidden);
      expect(upstreamHits, 0);
    });

    test('enforces token/method, caches LRU responses, strips headers, and rejects SVG/HTML', () async {
      final proxy = EmailImageProxyService(allowLoopbackUpstreamForTests: true);
      await proxy.ensureStarted();
      addTearDown(proxy.dispose);

      // Wrong token -> 403
      final badTokenUrl =
          '${proxy.origin}/img/wrongtoken?u=${base64Url.encode(utf8.encode('$upstreamOrigin/photo.png'))}';
      final badTokenRes = await _rawGet(badTokenUrl);
      expect(badTokenRes.statusCode, HttpStatus.forbidden);

      // Non-GET -> 405
      final validUrl = proxy.proxyUrlFor('$upstreamOrigin/photo.png');
      final postRes = await _rawGet(validUrl, method: 'POST');
      expect(postRes.statusCode, HttpStatus.methodNotAllowed);

      // First valid GET -> hits upstream once, strips Referer & Cookie, returns PNG + nosniff
      final firstRes = await _rawGet(
        validUrl,
        headers: {
          'Referer': 'https://evil-tracker.example/page',
          'Cookie': 'secret=123',
        },
      );
      expect(firstRes.statusCode, HttpStatus.ok);
      expect(firstRes.headers['content-type'], 'image/png');
      expect(firstRes.headers['x-content-type-options'], 'nosniff');
      expect(firstRes.body, equals(_valid1x1Png));
      expect(upstreamHits, 1);
      expect(lastSeenReferer, isNull);
      expect(lastSeenCookie, isNull);

      // Second GET -> served from in-memory LRU cache (upstreamHits stays 1)
      final secondRes = await _rawGet(validUrl);
      expect(secondRes.statusCode, HttpStatus.ok);
      expect(secondRes.body, equals(_valid1x1Png));
      expect(upstreamHits, 1);

      // After clearCache -> re-fetches from upstream (upstreamHits == 2)
      proxy.clearCache();
      final thirdRes = await _rawGet(validUrl);
      expect(thirdRes.statusCode, HttpStatus.ok);
      expect(upstreamHits, 2);

      // Rejects text/html and image/svg+xml with 415 Unsupported Media Type
      final htmlRes = await _rawGet(proxy.proxyUrlFor('$upstreamOrigin/page.html'));
      expect(htmlRes.statusCode, HttpStatus.unsupportedMediaType);
      final svgRes = await _rawGet(proxy.proxyUrlFor('$upstreamOrigin/icon.svg'));
      expect(svgRes.statusCode, HttpStatus.unsupportedMediaType);
    });
  });
}
