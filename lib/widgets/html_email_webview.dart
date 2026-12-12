import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:webview_flutter/webview_flutter.dart' as mobile_wv;
import 'package:webview_flutter_android/webview_flutter_android.dart'
    as android_wv;

import '../services/email_image_proxy.dart';
import '../third_party/webview_flutter_windows/webview_flutter_windows.dart'
    as win_wv;
import '../theme/app_theme.dart';

/// Cross-platform Chromium HTML email renderer:
/// - **Windows:** Microsoft Edge WebView2 rendered into a GPU Flutter Texture
///   (zero HWND z-order bugs, native Chromium HTML/CSS/table layout & smooth
///   scrolling, JavaScript disabled, links intercepted to system browser).
/// - **Android:** Native Android System WebView (`webview_flutter`) with
///   JavaScript disabled and external link interception.
/// - **Tests / Fallback:** Automatically falls back to `HtmlWidget` in widget
///   tests, on unsupported platforms, for oversized >1.8MB HTML documents, or
///   if WebView2 Runtime is unavailable.
class HtmlEmailWebView extends StatefulWidget {
  final String webViewHtml;
  final String Function() fallbackHtmlBuilder;
  final bool lightPaper;
  final bool isRu;
  final Color? surfaceBackgroundColor;
  final Future<void> Function(String url) onOpenExternalUrl;
  final void Function(double scrollX, double scrollY)? onScrollChanged;

  /// Test hook so headless widget tests always use the lightweight HtmlWidget
  /// fallback without spawning a native WebView process.
  static bool forceFallbackForTests = false;

  const HtmlEmailWebView({
    super.key,
    required this.webViewHtml,
    required this.fallbackHtmlBuilder,
    required this.lightPaper,
    this.isRu = true,
    this.surfaceBackgroundColor,
    required this.onOpenExternalUrl,
    this.onScrollChanged,
  });

  @override
  State<HtmlEmailWebView> createState() => _HtmlEmailWebViewState();
}

class _HtmlEmailWebViewState extends State<HtmlEmailWebView> {
  // WebView2 NavigateToString limit is 2MB UTF-16 chars; keep safe headroom.
  static const int _maxInlineHtmlChars = 1800000;
  static const Duration _winLoadTimeout = Duration(seconds: 8);
  static bool _winEnvConfigured = false;

  win_wv.WebviewController? _winController;
  StreamSubscription<String>? _winExternalUrlSub;
  StreamSubscription<win_wv.LoadingState>? _winLoadingSub;
  Timer? _winLoadTimeoutTimer;
  bool _winReady = false;
  bool _winLoading = false;
  bool _winSlowNetwork = false;
  int _winLoadGen = 0;
  bool _useFallback = false;

  mobile_wv.WebViewController? _mobileController;
  String? _lastLoadedHtml;
  bool? _lastLightPaper;
  double _devicePixelRatio = 1.0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _devicePixelRatio = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 4.0);
  }

  bool get _isTestEnv =>
      HtmlEmailWebView.forceFallbackForTests ||
      Platform.environment.containsKey('FLUTTER_TEST');

  bool get _shouldUseFallback =>
      _useFallback ||
      _isTestEnv ||
      widget.webViewHtml.length > _maxInlineHtmlChars ||
      (!Platform.isWindows && !Platform.isAndroid);

  Color get _paperBgColor =>
      widget.surfaceBackgroundColor ??
      (widget.lightPaper ? const Color(0xFFFFFFFF) : const Color(0xFF1F1F1F));

  @override
  void initState() {
    super.initState();
    if (_shouldUseFallback) {
      return;
    }
    if (Platform.isWindows) {
      unawaited(_initWindowsWebView());
    } else if (Platform.isAndroid) {
      _initAndroidWebView();
    }
  }

  void _startWinLoadWatchdog() {
    _winLoadTimeoutTimer?.cancel();
    _winLoadTimeoutTimer = Timer(_winLoadTimeout, () {
      if (!mounted || !_winLoading) return;
      setState(() {
        _winLoading = false;
        _winSlowNetwork = true;
      });
    });
  }

  Future<void> _loadWindowsHtml(
    win_wv.WebviewController ctrl,
    String html, {
    bool stopFirst = true,
  }) async {
    final gen = ++_winLoadGen;
    _winLoadTimeoutTimer?.cancel();
    if (mounted && _winSlowNetwork) {
      setState(() => _winSlowNetwork = false);
    }
    if (stopFirst) {
      try {
        await ctrl.stop();
      } catch (_) {}
      if (!mounted || gen != _winLoadGen || _winController != ctrl) {
        return;
      }
    }
    await ctrl.loadStringContent(html);
  }

  Future<void> _initWindowsWebView() async {
    if (!_winEnvConfigured) {
      _winEnvConfigured = true;
      try {
        await win_wv.WebviewController.initializeEnvironment(
          additionalArguments: '--disable-quic',
        );
      } catch (_) {
        // Best-effort: environment may already be alive
      }
    }
    final ctrl = win_wv.WebviewController();
    _winController = ctrl;
    try {
      await ctrl.initialize();
      if (!mounted) {
        unawaited(ctrl.dispose());
        return;
      }
      await ctrl.setScriptEnabled(false);
      await ctrl.setExternalNavigationOnly(true);
      await ctrl.setPopupWindowPolicy(win_wv.WebviewPopupWindowPolicy.deny);
      await ctrl.setDevToolsEnabled(false);
      await ctrl.setDefaultContextMenusEnabled(false);
      await ctrl.setZoomControlEnabled(true);
      unawaited(ctrl.clearCookies());
      await ctrl.setBackgroundColor(_paperBgColor);

      _winExternalUrlSub = ctrl.externalUrlRequested.listen((url) {
        unawaited(widget.onOpenExternalUrl(url));
      });
      _winLoadingSub = ctrl.loadingState.listen((state) {
        if (!mounted) return;
        if (state == win_wv.LoadingState.loading) {
          setState(() {
            _winLoading = true;
            _winSlowNetwork = false;
          });
          _startWinLoadWatchdog();
        } else {
          _winLoadTimeoutTimer?.cancel();
          if (_winLoading || _winSlowNetwork) {
            setState(() {
              _winLoading = false;
              _winSlowNetwork = false;
            });
          }
        }
      });

      final initialHtml = widget.webViewHtml;
      final initialLight = widget.lightPaper;
      _lastLoadedHtml = initialHtml;
      _lastLightPaper = initialLight;
      await _loadWindowsHtml(ctrl, initialHtml, stopFirst: false);

      if (mounted) {
        setState(() => _winReady = true);
        if (_lastLightPaper != widget.lightPaper) {
          _lastLightPaper = widget.lightPaper;
          unawaited(ctrl.setBackgroundColor(_paperBgColor));
        }
        if (_lastLoadedHtml != widget.webViewHtml) {
          _lastLoadedHtml = widget.webViewHtml;
          unawaited(
            _loadWindowsHtml(ctrl, widget.webViewHtml, stopFirst: true),
          );
        }
      }
    } catch (_) {
      unawaited(_winExternalUrlSub?.cancel());
      unawaited(_winLoadingSub?.cancel());
      _winExternalUrlSub = null;
      _winLoadingSub = null;
      _winController = null;
      unawaited(ctrl.dispose());
      if (mounted) {
        setState(() => _useFallback = true);
      }
    }
  }

  void _initAndroidWebView() {
    try {
      final ctrl = mobile_wv.WebViewController()
        ..setJavaScriptMode(mobile_wv.JavaScriptMode.disabled)
        ..enableZoom(true)
        ..setBackgroundColor(_paperBgColor)
        ..setOnScrollPositionChange((change) {
          widget.onScrollChanged?.call(
            change.x / _devicePixelRatio,
            change.y / _devicePixelRatio,
          );
        })
        ..setNavigationDelegate(
          mobile_wv.NavigationDelegate(
            onNavigationRequest: (request) {
              if (!request.isMainFrame) {
                return mobile_wv.NavigationDecision.prevent;
              }
              final url = request.url.trim();
              final lower = url.toLowerCase();
              if (lower == 'about:blank' || lower.startsWith('about:blank#')) {
                return mobile_wv.NavigationDecision.navigate;
              }
              if (lower.startsWith('https://') ||
                  lower.startsWith('http://') ||
                  lower.startsWith('mailto:')) {
                unawaited(widget.onOpenExternalUrl(url));
              }
              return mobile_wv.NavigationDecision.prevent;
            },
          ),
        );

      // Enable wide viewport so Android WebView's loadWithOverviewMode
      // automatically zooms out fixed-width HTML emails (e.g. 600px tables)
      // to fit the phone screen width while keeping pinch-zoom available.
      final platform = ctrl.platform;
      if (platform is android_wv.AndroidWebViewController) {
        unawaited(platform.setUseWideViewPort(true));
        unawaited(
          platform.setOverScrollMode(
            mobile_wv.WebViewOverScrollMode.ifContentScrolls,
          ),
        );
      }

      _mobileController = ctrl;
      _lastLoadedHtml = widget.webViewHtml;
      _lastLightPaper = widget.lightPaper;
      unawaited(ctrl.loadHtmlString(widget.webViewHtml, baseUrl: 'about:blank'));
    } catch (_) {
      _mobileController = null;
      _useFallback = true;
    }
  }

  @override
  void didUpdateWidget(covariant HtmlEmailWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_shouldUseFallback) return;

    if (Platform.isWindows) {
      final ctrl = _winController;
      if (ctrl == null) {
        unawaited(_initWindowsWebView());
        return;
      }
      if (!_winReady) return;
      if (_lastLightPaper != widget.lightPaper) {
        _lastLightPaper = widget.lightPaper;
        unawaited(ctrl.setBackgroundColor(_paperBgColor));
      }
      if (_lastLoadedHtml != widget.webViewHtml) {
        _lastLoadedHtml = widget.webViewHtml;
        unawaited(
          _loadWindowsHtml(ctrl, widget.webViewHtml, stopFirst: true),
        );
      }
    } else if (Platform.isAndroid) {
      final ctrl = _mobileController;
      if (ctrl == null) {
        _initAndroidWebView();
        return;
      }
      if (_lastLightPaper != widget.lightPaper) {
        _lastLightPaper = widget.lightPaper;
        unawaited(ctrl.setBackgroundColor(_paperBgColor));
      }
      if (_lastLoadedHtml != widget.webViewHtml) {
        _lastLoadedHtml = widget.webViewHtml;
        unawaited(
          ctrl.loadHtmlString(widget.webViewHtml, baseUrl: 'about:blank'),
        );
      }
    }
  }

  @override
  void dispose() {
    _winLoadTimeoutTimer?.cancel();
    unawaited(_winExternalUrlSub?.cancel());
    unawaited(_winLoadingSub?.cancel());
    final ctrl = _winController;
    _winController = null;
    if (ctrl != null) {
      unawaited(ctrl.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);

    if (_shouldUseFallback) {
      return _buildFallback(pal);
    }

    final borderRadius = BorderRadius.circular(
      pal.isDark && widget.lightPaper ? 10 : 6,
    );

    if (Platform.isWindows) {
      final ctrl = _winController;
      if (!_winReady || ctrl == null) {
        return Container(
          decoration: BoxDecoration(
            color: _paperBgColor,
            borderRadius: borderRadius,
            border: Border.all(
              color: pal.isDark
                  ? const Color(0x22FFFFFF)
                  : const Color(0x14000000),
            ),
          ),
          alignment: Alignment.center,
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2.2,
              valueColor: AlwaysStoppedAnimation<Color>(pal.accent),
            ),
          ),
        );
      }

      return ClipRRect(
        borderRadius: borderRadius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: _paperBgColor,
            border: Border.all(
              color: pal.isDark
                  ? const Color(0x22FFFFFF)
                  : const Color(0x14000000),
            ),
            borderRadius: borderRadius,
          ),
          child: Stack(
            children: [
              Positioned.fill(
                child: win_wv.Webview(
                  ctrl,
                  permissionRequested: (_, _, _) =>
                      win_wv.WebviewPermissionDecision.deny,
                ),
              ),
              if (_winLoading)
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: LinearProgressIndicator(
                    minHeight: 2,
                    backgroundColor: Colors.transparent,
                    valueColor: AlwaysStoppedAnimation<Color>(pal.accent),
                  ),
                ),
              if (_winSlowNetwork)
                Positioned(
                  top: 8,
                  right: 12,
                  child: Material(
                    color: Colors.transparent,
                    child: Container(
                      key: const Key('webview_slow_network_banner'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: pal.isDark
                            ? const Color(0xEA0F172A)
                            : const Color(0xF2FFFFFF),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: pal.amber.withValues(alpha: 0.45),
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x28000000),
                            blurRadius: 8,
                            offset: Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.hourglass_bottom_rounded,
                            size: 14,
                            color: pal.amber,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            widget.isRu
                                ? 'Медленная загрузка фото'
                                : 'Slow image loading',
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              color: pal.textTitle,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 8),
                          InkWell(
                            key: const Key('webview_retry_images_btn'),
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => unawaited(() async {
                              EmailImageProxyService.instance.clearCache();
                              try {
                                await ctrl.clearCache();
                              } catch (_) {}
                              await _loadWindowsHtml(
                                ctrl,
                                widget.webViewHtml,
                                stopFirst: true,
                              );
                            }()),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              child: Text(
                                widget.isRu ? 'Повторить' : 'Retry',
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  color: pal.accent,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 2),
                          InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () =>
                                setState(() => _winSlowNetwork = false),
                            child: Padding(
                              padding: const EdgeInsets.all(2),
                              child: Icon(
                                Icons.close_rounded,
                                size: 13.5,
                                color: pal.textMuted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    if (Platform.isAndroid && _mobileController != null) {
      return ColoredBox(
        color: _paperBgColor,
        child: mobile_wv.WebViewWidget(controller: _mobileController!),
      );
    }

    return _buildFallback(pal);
  }

  Widget _buildFallback(MailPalette pal) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: widget.lightPaper ? const Color(0xFFFFFFFF) : Colors.transparent,
        borderRadius: BorderRadius.circular(
          pal.isDark && widget.lightPaper ? 10 : 0,
        ),
        border: pal.isDark && widget.lightPaper
            ? Border.all(color: const Color(0x22FFFFFF))
            : null,
      ),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n is ScrollUpdateNotification &&
              n.metrics.axis == Axis.vertical) {
            widget.onScrollChanged?.call(0, n.metrics.pixels);
          }
          return false;
        },
        child: SingleChildScrollView(
          padding: pal.isDark && widget.lightPaper
              ? const EdgeInsets.symmetric(horizontal: 12, vertical: 10)
              : const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 740),
              child: DefaultTextStyle(
                style: TextStyle(
                  color: widget.lightPaper
                      ? const Color(0xFF1F2937)
                      : pal.textPrimary,
                  fontSize: 14,
                  height: 1.55,
                  fontFamily: 'Segoe UI',
                  fontFamilyFallback: const [
                    'Roboto',
                    'Segoe UI Emoji',
                    'Segoe UI Symbol',
                  ],
                ),
                child: HtmlWidget(
                  widget.fallbackHtmlBuilder(),
                  textStyle: TextStyle(
                    color: widget.lightPaper
                        ? const Color(0xFF1F2937)
                        : pal.textPrimary,
                    fontSize: 14,
                    height: 1.55,
                    fontFamily: 'Segoe UI',
                    fontFamilyFallback: const [
                      'Roboto',
                      'Segoe UI Emoji',
                      'Segoe UI Symbol',
                    ],
                  ),
                  onTapUrl: (url) async {
                    await widget.onOpenExternalUrl(url);
                    return true;
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
