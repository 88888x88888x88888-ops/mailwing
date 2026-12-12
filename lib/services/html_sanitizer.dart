import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

class SanitizedHtmlResult {
  final String html;
  final int blockedRemoteImages;
  final int trackerPixelsBlocked;

  const SanitizedHtmlResult({
    required this.html,
    required this.blockedRemoteImages,
    required this.trackerPixelsBlocked,
  });
}

/// Optional native-styled header embedded at the top of the mobile HTML email
/// document so Subject + Sender scroll at 120Hz inside Chromium while the
/// WebView box itself remains 100% stationary (zero Android PlatformView jitter).
class MobileEmailHeaderData {
  final String subject;
  final String fromName;
  final String fromEmail;
  final String toLine;
  final String dateLabel;
  final String folderLabel;
  final String initials;
  final String avatarColorStart;
  final String avatarColorEnd;
  final bool isDarkTheme;

  const MobileEmailHeaderData({
    required this.subject,
    required this.fromName,
    required this.fromEmail,
    required this.toLine,
    required this.dateLabel,
    required this.folderLabel,
    required this.initials,
    required this.avatarColorStart,
    required this.avatarColorEnd,
    required this.isDarkTheme,
  });

  String get cacheSignature =>
      '$subject|$fromName|$dateLabel|$folderLabel|$isDarkTheme';
}

/// Strict allowlist HTML email sanitizer & Privacy Shield.
/// - Prevents XSS (`<script>`, `<svg>`, `<iframe`, event handlers, `javascript:`).
/// - Prevents zero-click `file://` SMB/Net-NTLMv2 leaks, `asset:` probes, and CSS `url(...)`.
/// - Strips hidden responsive duplicates (`display:none`, `.desktop-hide`, `mso-hide:all`,
///   zero-height preheaders) so desktop newsletters render cleanly without duplicate headers.
/// - Preserves safe visual layout & inline styles (colors, rounded buttons, table widths,
///   padding, typography) when [preserveStyling] is true (white email paper card).
/// - Detects & blocks tracking pixels and (optionally) remote images case-insensitively,
///   including protocol-relative `//host/...` URLs.
class HtmlEmailSanitizer {
  static const _allowedTags = {
    'p',
    'br',
    'div',
    'span',
    'strong',
    'b',
    'em',
    'i',
    'u',
    's',
    'del',
    'a',
    'ul',
    'ol',
    'li',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'blockquote',
    'pre',
    'code',
    'hr',
    'table',
    'thead',
    'tbody',
    'tfoot',
    'tr',
    'th',
    'td',
    'img',
  };

  static const _dropWithContentTags = {
    'script',
    'noscript',
    'noembed',
    'noframes',
    'xmp',
    'plaintext',
    'style',
    'head',
    'title',
    'meta',
    'link',
    'iframe',
    'frame',
    'frameset',
    'object',
    'embed',
    'applet',
    'svg',
    'math',
    'template',
    'form',
    'input',
    'button',
    'textarea',
    'select',
    'video',
    'audio',
    'source',
    'base',
  };

  static const _allowedCssProps = {
    'color',
    'background',
    'background-color',
    'font-size',
    'font-weight',
    'font-style',
    'font-family',
    'text-align',
    'text-decoration',
    'line-height',
    'letter-spacing',
    'padding',
    'padding-top',
    'padding-right',
    'padding-bottom',
    'padding-left',
    'margin',
    'margin-top',
    'margin-right',
    'margin-bottom',
    'margin-left',
    'border',
    'border-top',
    'border-right',
    'border-bottom',
    'border-left',
    'border-color',
    'border-width',
    'border-style',
    'border-radius',
    'border-top-left-radius',
    'border-top-right-radius',
    'border-bottom-left-radius',
    'border-bottom-right-radius',
    'border-collapse',
    'width',
    'max-width',
    'min-width',
    'height',
    'max-height',
    'min-height',
    'vertical-align',
    'display',
    'white-space',
    'box-sizing',
    'overflow',
  };

  static const _colorCssProps = {
    'color',
    'background',
    'background-color',
    'border-color',
  };

  static final _unsafeCssValueRx = RegExp(
    r'(url\s*\(|expression\s*\(|javascript:|vbscript:|data:|file:|asset:|@import|behavior\s*:|binding|</|<script|\\)',
    caseSensitive: false,
  );

  static final _safeColorRx = RegExp(
    r'^(#[0-9a-fA-F]{3,8}|rgb\(\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}\s*\)|rgba\(\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*[\d.]+\s*\)|transparent|[a-zA-Z]{3,20})$',
  );

  static final _safeDimRx = RegExp(r'^\d{1,4}(?:\.\d{1,2})?(?:px|%)?$');
  static final _safeAlignRx = RegExp(r'^(left|center|right|justify)$', caseSensitive: false);
  static final _safeValignRx = RegExp(r'^(top|middle|bottom|baseline)$', caseSensitive: false);

  static final _trackerUrlPattern = RegExp(
    r'(pixel|open[-_]?track|beacon|track\.|tracking\.|doubleclick|mailchimp|list-manage|sendgrid|hubspot|emltrk|mktotracking|spacer\.gif)',
    caseSensitive: false,
  );

  static final _safeRasterDataUri = RegExp(
    r'^data:image/(png|jpeg|jpg|gif|webp);base64,[a-z0-9+/=\s]+$',
    caseSensitive: false,
  );

  static final _hiddenInlineStyleRx = RegExp(
    r'(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden|mso-hide\s*:\s*all|opacity\s*:\s*0(?:\.0+)?(?:\s*!important)?(?:\s*;|\s*$)|max-height\s*:\s*0(?:px)?(?:\s*!important)?(?:\s*;|\s*$))',
    caseSensitive: false,
  );

  static String _normalizeUrl(String raw) =>
      raw.replaceAll(RegExp(r'[\x00-\x20]+'), '').trim();

  static final _cssDimPxRx = RegExp(
    r'(?:^|;)\s*(?:max-)?(?:width|height)\s*:\s*(\d+(?:\.\d+)?)\s*(?:px|pt)?(?:\s*!important)?\s*(?:;|$)',
    caseSensitive: false,
  );

  static bool _isTrackingPixel(dom.Element img, String normalizedSrc) {
    if (img.attributes.containsKey('hidden')) {
      return true;
    }
    final w = double.tryParse(
      (img.attributes['width'] ?? '')
          .replaceAll(RegExp(r'(px|pt)$', caseSensitive: false), '')
          .trim(),
    );
    final h = double.tryParse(
      (img.attributes['height'] ?? '')
          .replaceAll(RegExp(r'(px|pt)$', caseSensitive: false), '')
          .trim(),
    );
    if ((w != null && w <= 2) || (h != null && h <= 2)) {
      return true;
    }
    final style = (img.attributes['style'] ?? '').toLowerCase();
    if (_hiddenInlineStyleRx.hasMatch(style)) {
      return true;
    }
    for (final m in _cssDimPxRx.allMatches(style)) {
      final v = double.tryParse(m.group(1) ?? '');
      if (v != null && v <= 2) {
        return true;
      }
    }
    return _trackerUrlPattern.hasMatch(normalizedSrc);
  }

  /// Extracts top-level (non-`@media`) `.class { display: none }` selectors from
  /// `<style>` tags so mobile-only duplicate blocks stay hidden on desktop.
  static Set<String> _extractDesktopHiddenClasses(dom.DocumentFragment doc) {
    final hidden = <String>{};
    for (final styleEl in doc.querySelectorAll('style')) {
      final css = styleEl.text;
      if (css.isEmpty) continue;
      final topLevel = _stripAtRuleBlocks(css);
      for (final match in RegExp(r'([^{}]+)\{([^{}]*)\}').allMatches(topLevel)) {
        final selectorGroup = match.group(1) ?? '';
        final body = (match.group(2) ?? '').toLowerCase();
        if (!RegExp(r'display\s*:\s*none\b').hasMatch(body)) continue;
        for (final sel in selectorGroup.split(',')) {
          final trimmed = sel.trim();
          final clsMatch = RegExp(r'^\.([A-Za-z0-9_-]+)$').firstMatch(trimmed);
          if (clsMatch != null) {
            hidden.add(clsMatch.group(1)!);
          }
        }
      }
    }
    return hidden;
  }

  /// Removes nested `@media ... { ... }` / `@supports ... { ... }` blocks while
  /// leaving top-level desktop CSS intact.
  static String _stripAtRuleBlocks(String css) {
    final out = StringBuffer();
    var i = 0;
    while (i < css.length) {
      if (css[i] == '@') {
        final brace = css.indexOf('{', i);
        final semi = css.indexOf(';', i);
        if (semi >= 0 && (brace < 0 || semi < brace)) {
          i = semi + 1;
          continue;
        }
        if (brace >= 0) {
          var depth = 1;
          var j = brace + 1;
          while (j < css.length && depth > 0) {
            if (css[j] == '{') depth++;
            if (css[j] == '}') depth--;
            j++;
          }
          i = j;
          continue;
        }
      }
      out.write(css[i]);
      i++;
    }
    return out.toString();
  }

  static bool _isElementHidden(dom.Element el, Set<String> hiddenClasses) {
    if (el.attributes.containsKey('hidden')) return true;
    final style = el.attributes['style'] ?? '';
    if (style.isNotEmpty && _hiddenInlineStyleRx.hasMatch(style)) {
      return true;
    }
    final clsAttr = el.attributes['class'] ?? '';
    if (clsAttr.isNotEmpty && hiddenClasses.isNotEmpty) {
      for (final cls in clsAttr.split(RegExp(r'\s+'))) {
        if (hiddenClasses.contains(cls)) return true;
      }
    }
    return false;
  }

  static String _sanitizeStyle(
    String rawStyle, {
    required bool preserveStyling,
    String? extraBgColor,
    String? extraColor,
    String? extraTextAlign,
  }) {
    if (!preserveStyling) return '';
    final declarations = <String, String>{};

    if (extraBgColor != null && _safeColorRx.hasMatch(extraBgColor.trim())) {
      declarations['background-color'] = extraBgColor.trim();
    }
    if (extraColor != null && _safeColorRx.hasMatch(extraColor.trim())) {
      declarations['color'] = extraColor.trim();
    }
    if (extraTextAlign != null && _safeAlignRx.hasMatch(extraTextAlign.trim())) {
      declarations['text-align'] = extraTextAlign.trim().toLowerCase();
    }

    for (final decl in rawStyle.split(';')) {
      final colon = decl.indexOf(':');
      if (colon <= 0) continue;
      final prop = decl.substring(0, colon).trim().toLowerCase();
      var val = decl.substring(colon + 1).trim();
      if (prop.isEmpty || val.isEmpty) continue;
      if (!_allowedCssProps.contains(prop)) continue;
      val = val.replaceAll(RegExp(r'\s*!important\s*$', caseSensitive: false), '').trim();
      if (val.isEmpty || _unsafeCssValueRx.hasMatch(val)) continue;

      if (prop == 'background') {
        // Only allow plain solid color values on shorthand `background`
        if (!_safeColorRx.hasMatch(val)) continue;
        declarations['background-color'] = val;
        continue;
      }
      if (_colorCssProps.contains(prop) && !_safeColorRx.hasMatch(val)) {
        continue;
      }
      // Avoid fixed/negative heights that collapse content or overlap
      if (prop == 'position') continue;
      declarations[prop] = val;
    }

    if (declarations.isEmpty) return '';
    return declarations.entries.map((e) => '${e.key}:${e.value}').join(';');
  }

  static SanitizedHtmlResult sanitize(
    String rawHtml, {
    required bool blockRemoteImages,
    bool preserveStyling = true,
  }) {
    if (rawHtml.trim().isEmpty) {
      return const SanitizedHtmlResult(
        html: '',
        blockedRemoteImages: 0,
        trackerPixelsBlocked: 0,
      );
    }

    final doc = html_parser.parseFragment(rawHtml);
    final hiddenClasses = _extractDesktopHiddenClasses(doc);
    var blockedImages = 0;
    var trackers = 0;

    void walk(dom.Node parent) {
      final children = List<dom.Node>.from(parent.nodes);
      for (final child in children) {
        if (child is dom.Comment) {
          child.remove();
          continue;
        }
        if (child is! dom.Element) continue;

        final tag = (child.localName ?? '').toLowerCase();

        // Completely drop executable / active / media / embedded elements with children
        if (_dropWithContentTags.contains(tag)) {
          child.remove();
          continue;
        }

        // Drop hidden blocks (preheaders, mobile-only duplicates, mso-hide)
        if (_isElementHidden(child, hiddenClasses)) {
          child.remove();
          continue;
        }

        // Map legacy <center> and <font> to safe semantic elements preserving visuals
        if (tag == 'center') {
          final div = dom.Element.tag('div');
          if (preserveStyling) {
            div.attributes['style'] = 'text-align:center';
          }
          for (final n in List<dom.Node>.from(child.nodes)) {
            div.append(n);
          }
          final idx = parent.nodes.indexOf(child);
          if (idx >= 0) {
            parent.nodes[idx] = div;
            walk(div);
          }
          continue;
        }
        if (tag == 'font') {
          final span = dom.Element.tag('span');
          final safeStyle = _sanitizeStyle(
            child.attributes['style'] ?? '',
            preserveStyling: preserveStyling,
            extraColor: child.attributes['color'],
          );
          if (safeStyle.isNotEmpty) {
            span.attributes['style'] = safeStyle;
          }
          for (final n in List<dom.Node>.from(child.nodes)) {
            span.append(n);
          }
          final idx = parent.nodes.indexOf(child);
          if (idx >= 0) {
            parent.nodes[idx] = span;
            walk(span);
          }
          continue;
        }

        // Unwrap unknown safe-container tags (e.g., <section>, <article>, <header>)
        if (!_allowedTags.contains(tag)) {
          walk(child);
          final idx = parent.nodes.indexOf(child);
          if (idx >= 0) {
            final nested = List<dom.Node>.from(child.nodes);
            for (var i = 0; i < nested.length; i++) {
              parent.nodes.insert(idx + i, nested[i]);
            }
            child.remove();
          }
          continue;
        }

        if (tag == 'img') {
          final rawSrc = child.attributes['src'] ?? '';
          final norm = _normalizeUrl(rawSrc);
          final lower = norm.toLowerCase();

          if (_isTrackingPixel(child, lower)) {
            trackers++;
            child.remove();
            continue;
          }

          final isProtocolRelative = lower.startsWith('//');
          final isHttpRemote =
              lower.startsWith('http://') || lower.startsWith('https://');
          final isSafeData = _safeRasterDataUri.hasMatch(norm);

          if (isProtocolRelative || isHttpRemote) {
            if (blockRemoteImages) {
              blockedImages++;
              child.remove();
              continue;
            }
            final finalSrc = isProtocolRelative ? 'https:$norm' : norm;
            _applySafeImgAttributes(child, finalSrc, preserveStyling);
            continue;
          } else if (isSafeData) {
            _applySafeImgAttributes(child, norm, preserveStyling);
            continue;
          } else {
            // Block file://, asset:, data:image/svg+xml, javascript:, cid:, etc.
            child.remove();
            continue;
          }
        }

        // Strict attribute allowlist for all non-img elements
        final safeAttrs = <String, String>{};
        if (tag == 'a') {
          final href = _normalizeUrl(child.attributes['href'] ?? '');
          final lower = href.toLowerCase();
          if (lower.startsWith('https://') ||
              lower.startsWith('http://') ||
              lower.startsWith('mailto:')) {
            safeAttrs['href'] = href;
          }
        } else if (tag == 'td' || tag == 'th' || tag == 'table' || tag == 'tr') {
          final colspan = child.attributes['colspan'];
          final rowspan = child.attributes['rowspan'];
          if (colspan != null && RegExp(r'^\d{1,2}$').hasMatch(colspan.trim())) {
            safeAttrs['colspan'] = colspan.trim();
          }
          if (rowspan != null && RegExp(r'^\d{1,2}$').hasMatch(rowspan.trim())) {
            safeAttrs['rowspan'] = rowspan.trim();
          }
          if (preserveStyling) {
            final w = (child.attributes['width'] ?? '').trim();
            final h = (child.attributes['height'] ?? '').trim();
            final valign = (child.attributes['valign'] ?? '').trim();
            final align = (child.attributes['align'] ?? '').trim();
            final cp = (child.attributes['cellpadding'] ?? '').trim();
            final cs = (child.attributes['cellspacing'] ?? '').trim();
            if (_safeDimRx.hasMatch(w)) safeAttrs['width'] = w;
            if (_safeDimRx.hasMatch(h)) safeAttrs['height'] = h;
            if (_safeValignRx.hasMatch(valign)) safeAttrs['valign'] = valign;
            if (_safeAlignRx.hasMatch(align)) safeAttrs['align'] = align;
            if (RegExp(r'^\d{1,2}$').hasMatch(cp)) safeAttrs['cellpadding'] = cp;
            if (RegExp(r'^\d{1,2}$').hasMatch(cs)) safeAttrs['cellspacing'] = cs;
          }
        }

        final safeStyle = _sanitizeStyle(
          child.attributes['style'] ?? '',
          preserveStyling: preserveStyling,
          extraBgColor: child.attributes['bgcolor'],
          extraTextAlign: child.attributes['align'],
        );
        if (safeStyle.isNotEmpty) {
          safeAttrs['style'] = safeStyle;
        }

        final title = child.attributes['title'];
        if (title != null && title.isNotEmpty) {
          safeAttrs['title'] = title;
        }
        child.attributes.clear();
        child.attributes.addAll(safeAttrs);

        walk(child);
      }
    }

    walk(doc);

    return SanitizedHtmlResult(
      html: doc.outerHtml,
      blockedRemoteImages: blockedImages,
      trackerPixelsBlocked: trackers,
    );
  }

  static void _applySafeImgAttributes(
    dom.Element img,
    String safeSrc,
    bool preserveStyling,
  ) {
    final alt = img.attributes['alt'];
    final w = (img.attributes['width'] ?? '').trim();
    final h = (img.attributes['height'] ?? '').trim();
    final rawStyle = img.attributes['style'] ?? '';

    img.attributes.clear();
    img.attributes['src'] = safeSrc;
    if (alt != null && alt.isNotEmpty) {
      img.attributes['alt'] = alt;
    }
    if (preserveStyling) {
      if (_safeDimRx.hasMatch(w)) {
        // Round float widths like "121.59" to clean integer px for HtmlWidget
        final parsed = double.tryParse(w);
        img.attributes['width'] = parsed != null ? '${parsed.round()}' : w;
      }
      if (_safeDimRx.hasMatch(h)) {
        final parsed = double.tryParse(h);
        img.attributes['height'] = parsed != null ? '${parsed.round()}' : h;
      }
      final safeStyle = _sanitizeStyle(rawStyle, preserveStyling: true);
      if (safeStyle.isNotEmpty) {
        img.attributes['style'] = safeStyle;
      }
    }
  }

  static const _webViewDropWithContentTags = {
    'script',
    'noscript',
    'noembed',
    'noframes',
    'xmp',
    'plaintext',
    'dialog',
    'portal',
    'fencedframe',
    'track',
    'canvas',
    'iframe',
    'frame',
    'frameset',
    'object',
    'embed',
    'applet',
    'svg',
    'math',
    'template',
    'form',
    'input',
    'textarea',
    'select',
    'video',
    'audio',
    'source',
    'base',
    'meta',
    'link',
    'title',
    'head',
    'style',
  };

  static const _webViewDropAttributes = {
    'srcdoc',
    'formaction',
    'action',
    'xlink:href',
    'ping',
    'srcset',
    'dynsrc',
    'lowsrc',
    'usemap',
    'ismap',
    'contenteditable',
    'autofocus',
    'draggable',
    'target',
    'rel',
    'download',
    'attributionsrc',
    'popover',
    'popovertarget',
    'popovertargetaction',
    'poster',
  };

  static final _safeAttrNameRx = RegExp(r'^[a-z][a-z0-9_-]*$');
  static final _cssHexEscapeRx = RegExp(r'\\([0-9a-fA-F]{1,6})\s?');
  static final _cssCharEscapeRx = RegExp(r'\\([^\r\n0-9a-fA-F])');
  static final _cssCommentRx = RegExp(r'/\*[\s\S]*?\*/');
  static final _cssImportRx = RegExp(r'@import\b[^;{}]*(?:;|$)', caseSensitive: false);
  static final _cssCharsetRx = RegExp(r'@charset\b[^;{}]*(?:;|$)', caseSensitive: false);
  static final _cssDangerousFnRx = RegExp(
    r'(expression\s*\([^)]*\)|behavior\s*:[^;{}]*|-moz-binding\s*:[^;{}]*|javascript\s*:|vbscript\s*:)',
    caseSensitive: false,
  );
  static final _cssUrlRx = RegExp(r'url\s*\(([^)]*)\)', caseSensitive: false);
  static final _cssImageSetRx = RegExp(
    r'(?:-webkit-)?image-set\s*\([^)]*\)|\bimage\s*\([^)]*\)',
    caseSensitive: false,
  );
  static final _cssFixedPosRx = RegExp(r'position\s*:\s*fixed\b', caseSensitive: false);

  static String _decodeCssEscapes(String input) {
    if (!input.contains(r'\')) return input;
    var out = input.replaceAllMapped(_cssHexEscapeRx, (m) {
      final cp = int.tryParse(m.group(1)!, radix: 16);
      if (cp == null || cp <= 0 || cp > 0x10FFFF) return '';
      return String.fromCharCode(cp);
    });
    out = out.replaceAllMapped(_cssCharEscapeRx, (m) => m.group(1) ?? '');
    return out.replaceAll(r'\', '');
  }

  static String _sanitizeCssUrlsAndRules(
    String rawCss, {
    required bool blockRemoteImages,
    required void Function() onBlockedRemote,
    void Function()? onTrackerBlocked,
    String Function(String remoteUrl)? remoteImageUrlRewriter,
  }) {
    if (rawCss.isEmpty) return '';
    var css = _decodeCssEscapes(rawCss.replaceAll(_cssCommentRx, ''));
    // Second pass after comment & escape removal defeats split tokens like u\72/*x*/l(
    css = css
        .replaceAll(_cssCommentRx, '')
        .replaceAll(RegExp(r'</', caseSensitive: false), '')
        .replaceAll('<', '')
        .replaceAll(_cssImportRx, '')
        .replaceAll(_cssCharsetRx, '')
        .replaceAll(_cssDangerousFnRx, '')
        .replaceAll(_cssFixedPosRx, 'position: relative')
        .replaceAll(_cssImageSetRx, 'none');

    css = css.replaceAllMapped(_cssUrlRx, (m) {
      var raw = (m.group(1) ?? '').trim();
      if ((raw.startsWith('"') && raw.endsWith('"')) ||
          (raw.startsWith("'") && raw.endsWith("'"))) {
        if (raw.length >= 2) {
          raw = raw.substring(1, raw.length - 1);
        }
      }
      final norm = _normalizeUrl(raw);
      final lower = norm.toLowerCase();
      if (norm.isEmpty ||
          norm.contains('"') ||
          norm.contains("'") ||
          norm.contains('(') ||
          norm.contains(')') ||
          norm.contains('\\')) {
        return 'none';
      }
      if (_safeRasterDataUri.hasMatch(norm)) {
        return 'url("$norm")';
      }
      final isProtoRel = lower.startsWith('//');
      final isHttp = lower.startsWith('http://') || lower.startsWith('https://');
      if (isProtoRel || isHttp) {
        if (_trackerUrlPattern.hasMatch(lower)) {
          onTrackerBlocked?.call();
          return 'none';
        }
        if (blockRemoteImages) {
          onBlockedRemote();
          return 'none';
        }
        final finalUrl = isProtoRel ? 'https:$norm' : norm;
        final outUrl = remoteImageUrlRewriter != null
            ? remoteImageUrlRewriter(finalUrl)
            : finalUrl;
        return 'url("$outUrl")';
      }
      // Block file://, asset:, javascript:, data:image/svg+xml, relative paths
      return 'none';
    });

    return css;
  }

  /// Sanitizes an HTML email into a complete, self-contained HTML5 document
  /// ready for rendering in a real WebView (Edge WebView2 / Android WebView).
  ///
  /// Security guarantees:
  /// - Strips all executable/active tags (`<script>`, `<iframe>`, `<object>`,
  ///   `<embed>`, `<svg>`, `<form>`, `<meta>`, `<link>`, `<base>`), all `on*`
  ///   event handlers, `javascript:`/`file://`/`asset:` URLs, and `@import`.
  /// - Injects strict Content-Security-Policy (`script-src 'none'`,
  ///   `frame-src 'none'`, `object-src 'none'`, `form-action 'none'`).
  /// - Enforces Privacy Shield (tracking pixels always removed; remote images
  ///   and CSS `url(http...)` blocked when [blockRemoteImages] is true).
  /// - Preserves real `<style>` rules, `@media` queries, table layout, classes,
  ///   and safe inline CSS so complex marketing newsletters render 100% cleanly.
  static String _escapeHtmlText(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  static String _safeHexColor(String hex, String fallback) =>
      RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(hex.trim())
          ? hex.trim()
          : fallback;

  static SanitizedHtmlResult sanitizeForWebView(
    String rawHtml, {
    required bool blockRemoteImages,
    bool lightPaper = true,
    MobileEmailHeaderData? mobileHeader,
    String Function(String remoteUrl)? remoteImageUrlRewriter,
    String? proxyOriginForCsp,
  }) {
    if (rawHtml.trim().isEmpty) {
      return const SanitizedHtmlResult(
        html: '',
        blockedRemoteImages: 0,
        trackerPixelsBlocked: 0,
      );
    }

    final doc = html_parser.parse(rawHtml);
    var blockedImages = 0;
    var trackers = 0;

    // 1. Collect and sanitize all <style> blocks (from <head> and <body>)
    final sanitizedStyles = <String>[];
    for (final styleEl in List<dom.Element>.from(doc.querySelectorAll('style'))) {
      final cleanCss = _sanitizeCssUrlsAndRules(
        styleEl.text,
        blockRemoteImages: blockRemoteImages,
        onBlockedRemote: () => blockedImages++,
        onTrackerBlocked: () => trackers++,
        remoteImageUrlRewriter: remoteImageUrlRewriter,
      ).trim();
      if (cleanCss.isNotEmpty) {
        sanitizedStyles.add(cleanCss);
      }
      styleEl.remove();
    }

    final body = doc.body;
    if (body == null || body.nodes.isEmpty) {
      return SanitizedHtmlResult(
        html: '',
        blockedRemoteImages: blockedImages,
        trackerPixelsBlocked: trackers,
      );
    }

    void sanitizeElementAttrs(dom.Element el, String tag) {
      final attrs = Map<Object, String>.from(el.attributes);
      final kept = <String, String>{};
      var hasExternalHref = false;

      for (final entry in attrs.entries) {
        final key = entry.key.toString();
        final lowerKey = key.toLowerCase();
        final val = entry.value;

        // Validate attribute name strictly and drop all event handlers / unsafe attrs
        if (!_safeAttrNameRx.hasMatch(lowerKey) ||
            lowerKey.startsWith('on') ||
            _webViewDropAttributes.contains(lowerKey)) {
          continue;
        }

        if (lowerKey == 'style') {
          final cleanStyle = _sanitizeCssUrlsAndRules(
            val,
            blockRemoteImages: blockRemoteImages,
            onBlockedRemote: () => blockedImages++,
            onTrackerBlocked: () => trackers++,
            remoteImageUrlRewriter: remoteImageUrlRewriter,
          ).trim();
          if (cleanStyle.isNotEmpty) {
            kept['style'] = cleanStyle;
          }
          continue;
        }

        if (lowerKey == 'background') {
          final norm = _normalizeUrl(val);
          final lower = norm.toLowerCase();
          final isProtoRel = lower.startsWith('//');
          final isHttp =
              lower.startsWith('http://') || lower.startsWith('https://');
          if (isProtoRel || isHttp) {
            if (_trackerUrlPattern.hasMatch(lower)) {
              trackers++;
            } else if (blockRemoteImages) {
              blockedImages++;
            } else {
              final finalSrc = isProtoRel ? 'https:$norm' : norm;
              kept['background'] = remoteImageUrlRewriter != null
                  ? remoteImageUrlRewriter(finalSrc)
                  : finalSrc;
            }
          } else if (_safeRasterDataUri.hasMatch(norm)) {
            kept['background'] = norm;
          }
          continue;
        }

        if ((tag == 'a' || tag == 'area') && lowerKey == 'href') {
          final norm = _normalizeUrl(val);
          final lower = norm.toLowerCase();
          if (lower.startsWith('https://') ||
              lower.startsWith('http://') ||
              lower.startsWith('mailto:')) {
            kept['href'] = norm;
            hasExternalHref = true;
          } else if (norm.startsWith('#') && norm.length > 1) {
            kept['href'] = norm;
          }
          continue;
        }

        if (lowerKey == 'href' || lowerKey == 'src' || lowerKey == 'data') {
          // Only allow href on <a>/<area> and src on <img> (handled separately)
          continue;
        }

        kept[lowerKey] = val;
      }

      if (hasExternalHref) {
        kept['target'] = '_blank';
        kept['rel'] = 'noopener noreferrer';
      }

      el.attributes.clear();
      el.attributes.addAll(kept);
    }

    void walk(dom.Node parent) {
      final children = List<dom.Node>.from(parent.nodes);
      for (final child in children) {
        if (child is dom.Comment) {
          child.remove();
          continue;
        }
        if (child is! dom.Element) continue;

        final tag = (child.localName ?? '').toLowerCase();

        if (_webViewDropWithContentTags.contains(tag)) {
          child.remove();
          continue;
        }

        // Unwrap <button> safely (preserves CTA text/links without form controls)
        if (tag == 'button') {
          walk(child);
          final idx = parent.nodes.indexOf(child);
          if (idx >= 0) {
            final nested = List<dom.Node>.from(child.nodes);
            for (var i = 0; i < nested.length; i++) {
              parent.nodes.insert(idx + i, nested[i]);
            }
            child.remove();
          }
          continue;
        }

        if (tag == 'img') {
          final rawSrc = child.attributes['src'] ?? '';
          final norm = _normalizeUrl(rawSrc);
          final lower = norm.toLowerCase();

          if (_isTrackingPixel(child, lower)) {
            trackers++;
            child.remove();
            continue;
          }

          final isProtoRel = lower.startsWith('//');
          final isHttp =
              lower.startsWith('http://') || lower.startsWith('https://');
          final isSafeData = _safeRasterDataUri.hasMatch(norm);

          if (isProtoRel || isHttp) {
            if (blockRemoteImages) {
              blockedImages++;
              child.remove();
              continue;
            }
            final finalSrc = isProtoRel ? 'https:$norm' : norm;
            sanitizeElementAttrs(child, tag);
            child.attributes['src'] = remoteImageUrlRewriter != null
                ? remoteImageUrlRewriter(finalSrc)
                : finalSrc;
            continue;
          } else if (isSafeData) {
            sanitizeElementAttrs(child, tag);
            child.attributes['src'] = norm;
            continue;
          } else {
            child.remove();
            continue;
          }
        }

        sanitizeElementAttrs(child, tag);
        walk(child);
      }
    }

    sanitizeElementAttrs(body, 'body');
    walk(body);

    final innerBody = body.innerHtml.trim();
    if (innerBody.isEmpty) {
      return SanitizedHtmlResult(
        html: '',
        blockedRemoteImages: blockedImages,
        trackerPixelsBlocked: trackers,
      );
    }

    final cleanProxyOrigin = (proxyOriginForCsp ?? '').trim();
    final imgSrcPolicy = blockRemoteImages
        ? 'data:'
        : (cleanProxyOrigin.isNotEmpty
            ? '$cleanProxyOrigin data:'
            : 'https: http: data:');
    final csp = "default-src 'none'; "
        "script-src 'none'; "
        "style-src 'unsafe-inline'; "
        "img-src $imgSrcPolicy; "
        "font-src data:; "
        "media-src 'none'; "
        "object-src 'none'; "
        "frame-src 'none'; "
        "form-action 'none'; "
        "base-uri 'none';";

    final bodyAttrBuf = StringBuffer();
    for (final entry in body.attributes.entries) {
      final k = entry.key.toString();
      if (!_safeAttrNameRx.hasMatch(k)) continue;
      final v = entry.value
          .replaceAll('&', '&amp;')
          .replaceAll('"', '&quot;')
          .replaceAll('<', '&lt;')
          .replaceAll('>', '&gt;');
      bodyAttrBuf.write(' $k="$v"');
    }

    final darkTargetSelector = mobileHeader != null ? '#mw-email-paper' : 'html';
    final darkOverrideCss = lightPaper
        ? ''
        : '''
<style id="mailwing-dark-paper">
  $darkTargetSelector {
    background-color: #1f1f1f !important;
    filter: invert(0.90) hue-rotate(180deg);
  }
  $darkTargetSelector img, $darkTargetSelector picture, $darkTargetSelector video {
    filter: invert(1) hue-rotate(180deg);
  }
</style>''';

    final emailStyleTags = sanitizedStyles
        .map((css) => '<style>\n$css\n</style>')
        .join('\n');

    final String mobileHeaderCss;
    final String bodyContent;
    if (mobileHeader != null) {
      final isDark = mobileHeader.isDarkTheme;
      final pageBg = isDark ? '#1f1f1f' : '#f3f4f6';
      final titleColor = isDark ? '#fafafa' : '#111827';
      final metaColor = isDark ? '#a1a1aa' : '#6b7280';
      final bodyColor = isDark ? '#d4d4d8' : '#374151';
      final borderColor =
          isDark ? 'rgba(255,255,255,0.08)' : 'rgba(0,0,0,0.08)';
      final c1 = _safeHexColor(mobileHeader.avatarColorStart, '#0ea5e9');
      final c2 = _safeHexColor(mobileHeader.avatarColorEnd, '#2563eb');
      mobileHeaderCss = '''
<style id="mailwing-mobile-header-css">
  html, body {
    background-color: $pageBg !important;
    margin: 0 !important;
    padding: 0 !important;
    overscroll-behavior-y: contain;
  }
  #mw-mobile-shell {
    box-sizing: border-box;
    padding: 56px 8px 24px 8px;
    background-color: $pageBg;
    font-family: 'Segoe UI', -apple-system, BlinkMacSystemFont, Roboto, Arial, sans-serif;
  }
  #mw-mobile-header {
    padding: 6px 6px 12px 6px;
    margin-bottom: 8px;
    border-bottom: 1px solid $borderColor;
  }
  #mw-mobile-subject {
    margin: 0 0 10px 0;
    font-size: 19px;
    font-weight: 700;
    line-height: 1.26;
    color: $titleColor;
    letter-spacing: -0.2px;
    word-break: break-word;
  }
  #mw-mobile-sender-row {
    display: flex;
    align-items: center;
    gap: 10px;
  }
  #mw-mobile-avatar {
    flex: 0 0 36px;
    width: 36px;
    height: 36px;
    border-radius: 50%;
    background: linear-gradient(135deg, $c1, $c2);
    color: #ffffff;
    font-size: 13px;
    font-weight: 700;
    display: flex;
    align-items: center;
    justify-content: center;
  }
  #mw-mobile-sender-info {
    flex: 1 1 auto;
    min-width: 0;
  }
  #mw-mobile-from-name {
    font-size: 13.5px;
    font-weight: 600;
    color: $titleColor;
    line-height: 1.3;
  }
  #mw-mobile-from-email, #mw-mobile-to {
    font-size: 11.5px;
    color: $metaColor;
    line-height: 1.3;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  #mw-mobile-date-col {
    flex: 0 0 auto;
    text-align: right;
  }
  #mw-mobile-date {
    font-size: 11.5px;
    font-weight: 500;
    color: $bodyColor;
    white-space: nowrap;
  }
  #mw-mobile-folder {
    font-size: 10.5px;
    color: $metaColor;
    white-space: nowrap;
  }
  #mw-email-paper {
    background-color: #ffffff;
    color: #1f2937;
    border-radius: 10px;
    padding: 10px 8px 22px 8px;
    border: 1px solid $borderColor;
  }
</style>''';
      bodyContent = '''<div id="mw-mobile-shell">
  <div id="mw-mobile-header">
    <h1 id="mw-mobile-subject">${_escapeHtmlText(mobileHeader.subject)}</h1>
    <div id="mw-mobile-sender-row">
      <div id="mw-mobile-avatar">${_escapeHtmlText(mobileHeader.initials)}</div>
      <div id="mw-mobile-sender-info">
        <div id="mw-mobile-from-name">${_escapeHtmlText(mobileHeader.fromName)}</div>
        <div id="mw-mobile-from-email">&lt;${_escapeHtmlText(mobileHeader.fromEmail)}&gt;</div>
        <div id="mw-mobile-to">${_escapeHtmlText(mobileHeader.toLine)}</div>
      </div>
      <div id="mw-mobile-date-col">
        <div id="mw-mobile-date">${_escapeHtmlText(mobileHeader.dateLabel)}</div>
        <div id="mw-mobile-folder">${_escapeHtmlText(mobileHeader.folderLabel)}</div>
      </div>
    </div>
  </div>
  <div id="mw-email-paper">
$innerBody
  </div>
</div>''';
    } else {
      mobileHeaderCss = '';
      bodyContent = innerBody;
    }

    final fullDoc = '''<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width">
<meta name="referrer" content="no-referrer">
<meta http-equiv="Content-Security-Policy" content="$csp">
<style id="mailwing-base">
  html {
    box-sizing: border-box;
    background-color: #ffffff;
    color: #1f2937;
    -webkit-text-size-adjust: 100%;
  }
  body {
    margin: 0;
    padding: 14px 18px 24px 18px;
    font-family: 'Segoe UI', -apple-system, BlinkMacSystemFont, Roboto, Arial, sans-serif;
    font-size: 14px;
    line-height: 1.55;
    color: #1f2937;
    background-color: #ffffff;
    word-wrap: break-word;
    overflow-wrap: break-word;
  }
  @media (max-width: 600px) {
    body {
      padding: 6px 8px 24px 8px;
    }
  }
  a { color: #0078d4; }
  img { max-width: 100%; height: auto; }
  ::-webkit-scrollbar { width: 8px; height: 8px; }
  ::-webkit-scrollbar-track { background: transparent; }
  ::-webkit-scrollbar-thumb {
    background: rgba(120, 120, 120, 0.35);
    border-radius: 4px;
  }
  ::-webkit-scrollbar-thumb:hover {
    background: rgba(120, 120, 120, 0.55);
  }
</style>
$emailStyleTags
$mobileHeaderCss
$darkOverrideCss
</head>
<body$bodyAttrBuf>
$bodyContent
</body>
</html>''';

    return SanitizedHtmlResult(
      html: fullDoc,
      blockedRemoteImages: blockedImages,
      trackerPixelsBlocked: trackers,
    );
  }

  static String htmlToPlainText(String rawHtml) {
    if (rawHtml.trim().isEmpty) return '';
    final doc = html_parser.parseFragment(rawHtml);
    for (final el in doc.querySelectorAll('script,style,head')) {
      el.remove();
    }
    final text = doc.text ?? '';
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String buildSnippet(String bodyText, {int maxLen = 140}) {
    final clean = bodyText.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.length <= maxLen) return clean;
    return '${clean.substring(0, maxLen - 1).trimRight()}…';
  }
}
