import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart';
import '../models/mail_models.dart';
import '../services/ai_assistant_service.dart';
import '../services/email_image_proxy.dart';
import '../services/html_sanitizer.dart';
import '../services/platform_bridge.dart';
import '../theme/app_theme.dart';
import 'glass_widgets.dart';
import 'html_email_webview.dart';
import 'speed_reader_dialog.dart';

class ReadingPane extends StatefulWidget {
  final MailMessage? message;
  final MailAccount? account;
  final bool isRu;
  final bool blockRemoteImagesGlobal;
  final bool autoHideReadingHeader;
  final VoidCallback? onBackMobile;
  final String? mobilePositionLabel;
  final VoidCallback? onPrevMobile;
  final VoidCallback? onNextMobile;
  final void Function(MailFolder target)? onMoveToFolder;
  final VoidCallback onToggleStar;
  final VoidCallback onToggleRead;
  final VoidCallback onArchive;
  final VoidCallback? onMarkNotSpam;
  final VoidCallback? onRestoreFromTrash;
  final VoidCallback onDelete;
  final void Function(DateTime wakeAt) onSnooze;
  final VoidCallback onAllowRemoteImages;
  final Future<AiEmailAnalysis?> Function(void Function(String partial)? onToken)
      onRunAiSummary;
  final Future<AiComposeActionResult> Function(
    AiReplyTone tone,
    String customInstruction,
    void Function(String partial)? onToken,
  ) onGenerateAiReply;
  final void Function(String bodyText) onSendQuickReply;
  final void Function({String? prefillBody, bool replyAll}) onOpenFullReply;
  final VoidCallback onForward;
  final VoidCallback? onOpenAiSettings;
  final bool aiEnabled;
  final bool autoSummarizeOnOpen;
  final bool hasActiveLlm;
  final String? activeLlmLabel;
  final Duration idleAnalyzeDelay;
  final double quickReplyHeight;
  final ValueChanged<double>? onQuickReplyResizeDelta;
  final VoidCallback? onQuickReplyResizeEnd;
  final VoidCallback? onQuickReplyResetHeight;
  final Future<void> Function()? onRefetchFromServer;
  final bool isRefetchingFromServer;

  /// Test hook so widget tests do not wait through the 4-second app-boot cooldown.
  static bool skipBootCooldownForTests = false;

  const ReadingPane({
    super.key,
    required this.message,
    required this.account,
    required this.isRu,
    required this.blockRemoteImagesGlobal,
    this.autoHideReadingHeader = true,
    this.onBackMobile,
    this.mobilePositionLabel,
    this.onPrevMobile,
    this.onNextMobile,
    this.onMoveToFolder,
    required this.onToggleStar,
    required this.onToggleRead,
    required this.onArchive,
    this.onMarkNotSpam,
    this.onRestoreFromTrash,
    required this.onDelete,
    required this.onSnooze,
    required this.onAllowRemoteImages,
    required this.onRunAiSummary,
    required this.onGenerateAiReply,
    required this.onSendQuickReply,
    required this.onOpenFullReply,
    required this.onForward,
    this.onOpenAiSettings,
    this.aiEnabled = true,
    this.autoSummarizeOnOpen = true,
    this.hasActiveLlm = false,
    this.activeLlmLabel,
    this.idleAnalyzeDelay = const Duration(milliseconds: 1800),
    this.quickReplyHeight = kDefaultQuickReplyHeight,
    this.onQuickReplyResizeDelta,
    this.onQuickReplyResizeEnd,
    this.onQuickReplyResetHeight,
    this.onRefetchFromServer,
    this.isRefetchingFromServer = false,
  });

  @override
  State<ReadingPane> createState() => _ReadingPaneState();
}

class _ReadingPaneState extends State<ReadingPane>
    with SingleTickerProviderStateMixin {
  static final DateTime _appLaunchTime = DateTime.now();

  final _quickReplyCtrl = TextEditingController();
  final _quickReplyFocus = FocusNode();
  final _aiPromptCtrl = TextEditingController();

  bool _aiSummaryBusy = false;
  double? _summaryProgress;
  bool _aiDraftBusy = false;
  double? _draftProgress;
  String? _draftEngineTag;
  String? _lastMessageId;
  bool _autoSummaryAttempted = false;
  bool _lightEmailPaper = true;
  bool _aiPanelCollapsed = false;
  bool _quickReplyFocused = false;
  bool _refetchBusy = false;
  Timer? _idleAiTimer;

  // Mobile stationary-WebView sticky top bar & touch swipe prev/next state.
  // The WebView NEVER moves or resizes; only the 46dp Flutter top bar slides
  // smoothly on GPU over the stationary email viewport -> zero jitter.
  late final AnimationController _topBarAnim;
  bool _topBarHidden = false;
  DateTime? _lastTopBarToggleAt;
  double _scrollDeltaAccum = 0.0;
  double _webViewScrollX = 0;
  double _touchStartScrollX = 0;
  double _lastBodyScrollY = 0;
  final Set<int> _activeTouchPointers = {};
  int? _primaryTouchPointer;
  Offset? _touchStartPos;
  DateTime? _touchStartTime;
  bool _multiTouchInGesture = false;

  // Cached HTML sanitization so progress/scroll rebuilds never re-parse 100KB+ DOM
  String? _cachedWebViewKey;
  SanitizedHtmlResult? _cachedWebView;
  String? _cachedFallbackKey;
  SanitizedHtmlResult? _cachedFallback;

  @override
  void initState() {
    super.initState();
    _lastMessageId = widget.message?.id;
    _topBarAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    );
    _quickReplyFocus.addListener(() {
      if (mounted && _quickReplyFocused != _quickReplyFocus.hasFocus) {
        setState(() => _quickReplyFocused = _quickReplyFocus.hasFocus);
      }
    });
    _scheduleIdleAutoSummarize();
  }

  @override
  void didUpdateWidget(covariant ReadingPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.message?.id != _lastMessageId) {
      _lastMessageId = widget.message?.id;
      _idleAiTimer?.cancel();
      _quickReplyCtrl.clear();
      _aiPromptCtrl.clear();
      _aiSummaryBusy = false;
      _summaryProgress = null;
      _aiDraftBusy = false;
      _draftProgress = null;
      _draftEngineTag = null;
      _autoSummaryAttempted = false;
      _cachedWebViewKey = null;
      _cachedWebView = null;
      _cachedFallbackKey = null;
      _cachedFallback = null;
      _topBarHidden = false;
      _lastTopBarToggleAt = null;
      _topBarAnim.value = 0.0;
      _scrollDeltaAccum = 0.0;
      _webViewScrollX = 0;
      _touchStartScrollX = 0;
      _lastBodyScrollY = 0;
      _scheduleIdleAutoSummarize();
    } else if ((!oldWidget.hasActiveLlm && widget.hasActiveLlm) ||
        (!oldWidget.aiEnabled && widget.aiEnabled) ||
        (!oldWidget.autoSummarizeOnOpen && widget.autoSummarizeOnOpen)) {
      _autoSummaryAttempted = false;
      _scheduleIdleAutoSummarize();
    } else if (oldWidget.aiEnabled && !widget.aiEnabled) {
      _idleAiTimer?.cancel();
    }
    if (!widget.autoHideReadingHeader && _topBarHidden) {
      _topBarHidden = false;
      _lastTopBarToggleAt = null;
      _topBarAnim.value = 0.0;
    }
  }

  void _setTopBarHidden(bool hidden, {bool force = false}) {
    if (_topBarHidden == hidden || !mounted) return;
    final now = DateTime.now();
    if (!force &&
        _lastTopBarToggleAt != null &&
        now.difference(_lastTopBarToggleAt!).inMilliseconds < 300) {
      return;
    }
    _lastTopBarToggleAt = now;
    _topBarHidden = hidden;
    if (hidden) {
      _topBarAnim.forward();
    } else {
      _topBarAnim.reverse();
    }
  }

  void _handleBodyScroll(double scrollX, double scrollY) {
    _webViewScrollX = scrollX;
    if (widget.onBackMobile == null || !widget.autoHideReadingHeader) {
      _lastBodyScrollY = scrollY;
      return;
    }

    final delta = scrollY - _lastBodyScrollY;
    _lastBodyScrollY = scrollY;
    if (delta.abs() < 1.5) return;

    if (scrollY <= 8) {
      _scrollDeltaAccum = 0.0;
      _setTopBarHidden(false, force: true);
      return;
    }

    if ((delta > 0 && _scrollDeltaAccum < 0) ||
        (delta < 0 && _scrollDeltaAccum > 0)) {
      _scrollDeltaAccum = 0.0;
    }
    _scrollDeltaAccum += delta;

    // Only translates the 46dp Flutter top bar — WebView never moves or resizes!
    if (!_topBarHidden && scrollY > 56 && _scrollDeltaAccum >= 40) {
      _scrollDeltaAccum = 0.0;
      _setTopBarHidden(true);
    } else if (_topBarHidden && _scrollDeltaAccum <= -32) {
      _scrollDeltaAccum = 0.0;
      _setTopBarHidden(false);
    }
  }

  bool _isTouchPointer(PointerEvent event) =>
      event.kind == PointerDeviceKind.touch ||
      event.kind == PointerDeviceKind.stylus ||
      event.kind == PointerDeviceKind.unknown;

  void _onTouchPointerDown(PointerDownEvent event) {
    if (widget.onBackMobile == null || !_isTouchPointer(event)) return;
    _activeTouchPointers.add(event.pointer);
    if (_activeTouchPointers.length > 1) {
      _multiTouchInGesture = true;
      _primaryTouchPointer = null;
      _touchStartPos = null;
      return;
    }
    if (!_multiTouchInGesture) {
      _primaryTouchPointer = event.pointer;
      _touchStartPos = event.position;
      _touchStartTime = DateTime.now();
      _touchStartScrollX = _webViewScrollX;
    }
  }

  void _onTouchPointerMove(PointerMoveEvent event) {
    if (widget.onBackMobile == null ||
        _multiTouchInGesture ||
        event.pointer != _primaryTouchPointer ||
        _touchStartPos == null) {
      return;
    }
    if (_topBarHidden && widget.autoHideReadingHeader) {
      final dy = event.position.dy - _touchStartPos!.dy;
      final dx = event.position.dx - _touchStartPos!.dx;
      if (dy >= 48 && dy > dx.abs() * 1.35) {
        _setTopBarHidden(false);
      }
    }
  }

  void _onTouchPointerUp(PointerUpEvent event) {
    if (widget.onBackMobile == null || !_isTouchPointer(event)) return;
    final canEvaluateSwipe = !_multiTouchInGesture &&
        event.pointer == _primaryTouchPointer &&
        _touchStartPos != null &&
        _touchStartTime != null;
    if (canEvaluateSwipe) {
      final dx = event.position.dx - _touchStartPos!.dx;
      final dy = event.position.dy - _touchStartPos!.dy;
      final elapsedMs = DateTime.now()
          .difference(_touchStartTime!)
          .inMilliseconds
          .clamp(1, 10000);
      final velocityX = dx.abs() * 1000 / elapsedMs;
      final isHorizontalSwipe = dx.abs() >= 54 &&
          dx.abs() > dy.abs() * 1.35 &&
          (velocityX >= 180 || dx.abs() >= 84);

      if (isHorizontalSwipe) {
        if (dx < 0 && widget.onNextMobile != null) {
          unawaited(HapticFeedback.selectionClick());
          widget.onNextMobile!();
        } else if (dx > 0 &&
            _touchStartScrollX <= 16 &&
            _webViewScrollX <= 16 &&
            widget.onPrevMobile != null) {
          unawaited(HapticFeedback.selectionClick());
          widget.onPrevMobile!();
        }
      }
    }

    _activeTouchPointers.remove(event.pointer);
    if (_activeTouchPointers.isEmpty) {
      _multiTouchInGesture = false;
      _primaryTouchPointer = null;
      _touchStartPos = null;
      _touchStartTime = null;
      _touchStartScrollX = 0;
    }
  }

  void _onTouchPointerCancel(PointerCancelEvent event) {
    if (!_isTouchPointer(event)) return;
    _activeTouchPointers.remove(event.pointer);
    if (_activeTouchPointers.isEmpty) {
      _multiTouchInGesture = false;
      _primaryTouchPointer = null;
      _touchStartPos = null;
      _touchStartTime = null;
      _touchStartScrollX = 0;
    }
  }

  SanitizedHtmlResult _getWebViewSanitizedHtml(
    MailMessage msg, {
    required bool blockImgs,
    required bool lightPaper,
    MobileEmailHeaderData? mobileHeader,
  }) {
    final useProxy =
        Platform.isWindows && EmailImageProxyService.instance.isRunning;
    final proxyOrigin =
        useProxy ? EmailImageProxyService.instance.origin : '';
    final key =
        '${msg.id}|${msg.bodyHtml.length}|$blockImgs|$lightPaper|${mobileHeader?.cacheSignature ?? ''}|$proxyOrigin';
    if (_cachedWebViewKey == key && _cachedWebView != null) {
      return _cachedWebView!;
    }
    final res = HtmlEmailSanitizer.sanitizeForWebView(
      msg.bodyHtml,
      blockRemoteImages: blockImgs,
      lightPaper: lightPaper,
      mobileHeader: mobileHeader,
      remoteImageUrlRewriter:
          useProxy ? EmailImageProxyService.instance.proxyUrlFor : null,
      proxyOriginForCsp: useProxy ? proxyOrigin : null,
    );
    _cachedWebViewKey = key;
    _cachedWebView = res;
    return res;
  }

  SanitizedHtmlResult _getFallbackSanitizedHtml(
    MailMessage msg, {
    required bool blockImgs,
    required bool preserveStyling,
  }) {
    final key = '${msg.id}|${msg.bodyHtml.length}|$blockImgs|$preserveStyling';
    if (_cachedFallbackKey == key && _cachedFallback != null) {
      return _cachedFallback!;
    }
    final res = HtmlEmailSanitizer.sanitize(
      msg.bodyHtml,
      blockRemoteImages: blockImgs,
      preserveStyling: preserveStyling,
    );
    _cachedFallbackKey = key;
    _cachedFallback = res;
    return res;
  }

  bool _needsAutoLlm() {
    final msg = widget.message;
    if (!widget.aiEnabled ||
        !widget.autoSummarizeOnOpen ||
        !widget.hasActiveLlm ||
        msg == null ||
        _aiSummaryBusy ||
        _autoSummaryAttempted) {
      return false;
    }
    final analyzedBy = msg.aiAnalysis?.analyzedBy;
    return analyzedBy == null || analyzedBy == 'local-nlp';
  }

  /// Waits until the email has completely rendered AND the UI is idle (and past
  /// initial startup cooldown) before invoking local LLM so startup & navigation
  /// remain instantaneous and lag-free.
  void _scheduleIdleAutoSummarize({Duration? overrideDelay}) {
    _idleAiTimer?.cancel();
    if (!_needsAutoLlm()) return;

    var delay = overrideDelay ?? widget.idleAnalyzeDelay;
    if (!ReadingPane.skipBootCooldownForTests) {
      final elapsedMs =
          DateTime.now().difference(_appLaunchTime).inMilliseconds;
      final remainingBootMs = 4000 - elapsedMs;
      if (remainingBootMs > delay.inMilliseconds) {
        delay = Duration(milliseconds: remainingBootMs);
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_needsAutoLlm()) return;
      _idleAiTimer?.cancel();
      if (delay <= Duration.zero) {
        _autoSummaryAttempted = true;
        unawaited(_triggerSummary());
        return;
      }
      _idleAiTimer = Timer(delay, () {
        if (!mounted || !_needsAutoLlm()) return;
        _autoSummaryAttempted = true;
        unawaited(_triggerSummary());
      });
    });
  }

  String _formatEngineBadge(String analyzedBy, bool isRu) {
    if (analyzedBy == 'local-nlp') {
      return isRu ? 'быстрый NLP' : 'fast NLP';
    }
    if (analyzedBy.contains('qwen3')) return 'Qwen 3 1.7B';
    if (analyzedBy.contains('gemma3')) return 'Gemma 3 1B';
    return analyzedBy;
  }

  @override
  void dispose() {
    _idleAiTimer?.cancel();
    _topBarAnim.dispose();
    _quickReplyCtrl.dispose();
    _quickReplyFocus.dispose();
    _aiPromptCtrl.dispose();
    super.dispose();
  }

  Future<void> _triggerSummary() async {
    final startedId = widget.message?.id;
    if (startedId == null || _aiSummaryBusy) return;
    setState(() {
      _aiSummaryBusy = true;
      _summaryProgress = null;
    });
    try {
      await widget.onRunAiSummary((partial) {
        if (!mounted || widget.message?.id != startedId) return;
        final est = 0.16 + (partial.length / 360.0).clamp(0.0, 0.80);
        if (_summaryProgress == null || (est - _summaryProgress!).abs() >= 0.03) {
          setState(() => _summaryProgress = est);
        }
      });
    } finally {
      if (mounted && widget.message?.id == startedId) {
        setState(() {
          _aiSummaryBusy = false;
          _summaryProgress = null;
        });
      }
    }
  }

  Future<void> _triggerDraft(AiReplyTone tone) async {
    final startedId = widget.message?.id;
    if (startedId == null) return;
    setState(() {
      _aiDraftBusy = true;
      _draftProgress = null;
      _draftEngineTag = null;
    });
    try {
      final res = await widget.onGenerateAiReply(
        tone,
        _aiPromptCtrl.text.trim(),
        (partial) {
          if (!mounted || widget.message?.id != startedId) return;
          final clean = AiAssistantService.stripThinkingBlocks(partial);
          final est = 0.16 + (clean.length / 420.0).clamp(0.0, 0.80);
          if (clean.isNotEmpty) {
            _quickReplyCtrl.text = clean;
          }
          if (_draftProgress == null || (est - _draftProgress!).abs() >= 0.03) {
            setState(() => _draftProgress = est);
          }
        },
      );
      if (!mounted || widget.message?.id != startedId) return;
      _quickReplyCtrl.text = AiAssistantService.stripThinkingBlocks(res.text);
      setState(() => _draftEngineTag = res.poweredBy);
      _quickReplyFocus.requestFocus();
    } finally {
      if (mounted && widget.message?.id == startedId) {
        setState(() {
          _aiDraftBusy = false;
          _draftProgress = null;
        });
      }
    }
  }

  void _sendQuickReplyNow() {
    final txt = _quickReplyCtrl.text.trim();
    if (txt.isEmpty) return;
    widget.onSendQuickReply(txt);
    _quickReplyCtrl.clear();
  }

  Future<void> _triggerRefetchFromServer() async {
    final cb = widget.onRefetchFromServer;
    if (cb == null || _refetchBusy) return;
    setState(() => _refetchBusy = true);
    try {
      await cb();
    } finally {
      if (mounted) {
        setState(() => _refetchBusy = false);
      }
    }
  }

  static bool _isImageAttachment(MailAttachment att) {
    if (att.mimeType.toLowerCase().startsWith('image/')) return true;
    final lower = att.filename.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.bmp');
  }

  Future<void> _saveAllAttachments(List<MailAttachment> list) async {
    if (list.isEmpty) return;
    final isRu = widget.isRu;
    if (Platform.isWindows) {
      final firstFile = await PlatformBridge.resolveAttachmentFile(list.first.localPath);
      if (firstFile == null) {
        await _saveAttachment(list.first);
        return;
      }
      final firstDest = await PlatformBridge.saveAttachmentPath(list.first.filename);
      if (firstDest == null) return;
      await firstFile.copy(firstDest);
      final targetDir = File(firstDest).parent;
      var savedCount = 1;
      for (final att in list.skip(1)) {
        final f = await PlatformBridge.resolveAttachmentFile(att.localPath);
        if (f == null) continue;
        var destPath = '${targetDir.path}${Platform.pathSeparator}${att.filename}';
        if (await File(destPath).exists()) {
          destPath = '${targetDir.path}${Platform.pathSeparator}${savedCount + 1}_${att.filename}';
        }
        await f.copy(destPath);
        savedCount++;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isRu
                  ? 'Сохранено вложений ($savedCount): ${targetDir.path}'
                  : 'Saved $savedCount attachments to: ${targetDir.path}',
            ),
          ),
        );
      }
      return;
    }
    var count = 0;
    for (final att in list) {
      final f = await PlatformBridge.resolveAttachmentFile(att.localPath);
      if (f == null) continue;
      final saved = await PlatformBridge.saveAttachmentPath(
        att.filename,
        sourcePath: f.path,
        mimeType: att.mimeType,
      );
      if (saved != null) count++;
    }
    if (count > 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isRu ? 'Сохранено файлов: $count' : 'Saved $count files.',
          ),
        ),
      );
    }
  }

  Future<void> _openImageLightbox(
    List<MailAttachment> images,
    int initialIndex,
  ) async {
    if (images.isEmpty) return;
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (_) => _ImageLightboxDialog(
        images: images,
        initialIndex: initialIndex,
        isRu: widget.isRu,
        onSave: _saveAttachment,
      ),
    );
  }

  Future<void> _saveAttachment(MailAttachment att) async {
    final file = await PlatformBridge.resolveAttachmentFile(att.localPath);
    if (file == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.isRu
                  ? 'Демо-вложение «${att.filename}» (подключите реальный ящик для скачивания файлов).'
                  : 'Demo attachment "${att.filename}" (connect a real mailbox to save files).',
            ),
          ),
        );
      }
      return;
    }
    if (Platform.isWindows) {
      final dest = await PlatformBridge.saveAttachmentPath(att.filename);
      if (dest != null) {
        await file.copy(dest);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                widget.isRu ? 'Сохранено: $dest' : 'Saved to: $dest',
              ),
            ),
          );
        }
      }
    } else if (Platform.isAndroid) {
      final saved = await PlatformBridge.saveAttachmentPath(
        att.filename,
        sourcePath: file.path,
        mimeType: att.mimeType,
      );
      if (saved != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.isRu
                  ? 'Файл «${att.filename}» сохранён.'
                  : 'Saved "${att.filename}".',
            ),
          ),
        );
      }
    }
  }

  String _formatDateTime(int ms, bool isRu) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final time = '${two(dt.hour)}:${two(dt.minute)}';
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      return isRu ? 'Сегодня в $time' : 'Today, $time';
    }
    final yesterday = now.subtract(const Duration(days: 1));
    if (dt.year == yesterday.year &&
        dt.month == yesterday.month &&
        dt.day == yesterday.day) {
      return isRu ? 'Вчера в $time' : 'Yesterday, $time';
    }
    return '${two(dt.day)}.${two(dt.month)}.${dt.year} $time';
  }

  String _fileTypeTag(MailAttachment att) {
    final name = att.filename.toLowerCase();
    final dot = name.lastIndexOf('.');
    if (dot >= 0 && dot < name.length - 1) {
      final ext = name.substring(dot + 1).toUpperCase();
      if (ext.length <= 4) return ext;
    }
    if (att.mimeType.startsWith('image/')) return 'IMG';
    if (att.mimeType.contains('pdf')) return 'PDF';
    return 'FILE';
  }

  String? _extractUnsubUrl(String? header) {
    if (header == null) return null;
    final m = RegExp(r'<(https?://[^>]+)>').firstMatch(header);
    return m?.group(1);
  }

  static String _colorToHex(Color c) {
    final argb = c.toARGB32();
    return '#${(argb & 0x00FFFFFF).toRadixString(16).padLeft(6, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final s = AppStrings(widget.isRu);
    final isRu = widget.isRu;
    final msg = widget.message;

    if (msg == null) {
      return Container(
        color: pal.readingPaneBg,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: pal.chipBg,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(
                Icons.mark_email_read_outlined,
                color: pal.textMuted,
                size: 32,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              isRu ? 'Выберите письмо для чтения' : 'Select a message to read',
              style: TextStyle(
                color: pal.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Text(
                s.selectMessagePrompt,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: pal.textMeta,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final isMobileView = widget.onBackMobile != null;
    final refetchActive = _refetchBusy || widget.isRefetchingFromServer;
    final useStickyGpuHeader = isMobileView && widget.autoHideReadingHeader;
    final blockImgs = widget.blockRemoteImagesGlobal && !msg.remoteImagesAllowed;
    final hasHtml = msg.bodyHtml.trim().isNotEmpty;
    final unsubUrl = _extractUnsubUrl(msg.listUnsubscribe);
    final serverLabels = resolveServerLabelNames(msg, widget.account);
    final ai = widget.aiEnabled ? msg.aiAnalysis : null;
    final grad = avatarGradientFor(msg.fromEmail);
    final initials = initialsFor(msg.fromName, msg.fromEmail);
    final mobileHeaderData = useStickyGpuHeader && hasHtml
        ? MobileEmailHeaderData(
            subject: msg.subject,
            fromName: msg.fromName,
            fromEmail: msg.fromEmail,
            toLine:
                '${isRu ? 'Кому:' : 'To:'} ${msg.to.isNotEmpty ? msg.to.join(', ') : (widget.account?.email ?? '')}',
            dateLabel: _formatDateTime(msg.receivedAtMs, isRu),
            folderLabel: s.folderLabel(msg.folder),
            initials: initials,
            avatarColorStart: _colorToHex(grad.first),
            avatarColorEnd: _colorToHex(grad.last),
            isDarkTheme: pal.isDark,
          )
        : null;
    final sanitized = hasHtml
        ? _getWebViewSanitizedHtml(
            msg,
            blockImgs: blockImgs,
            lightPaper: _lightEmailPaper,
            mobileHeader: mobileHeaderData,
          )
        : const SanitizedHtmlResult(
            html: '',
            blockedRemoteImages: 0,
            trackerPixelsBlocked: 0,
          );

    final mobileTopBarWidget = Container(
      key: const Key('mobile_reading_top_bar'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: pal.toolbarBg,
        border: Border(bottom: BorderSide(color: pal.hairline)),
      ),
      child: Row(
        children: [
          InkWell(
            onTap: widget.onBackMobile,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.chevron_left_rounded,
                    size: 20,
                    color: pal.textPrimary,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    isRu ? 'Назад' : 'Back',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      color: pal.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (sanitized.trackerPixelsBlocked > 0) ...[
            const SizedBox(width: 4),
            _TrackerShieldPill(
              count: sanitized.trackerPixelsBlocked,
              tooltip: s.trackersBlocked(sanitized.trackerPixelsBlocked),
            ),
          ],
          const Spacer(),
          if (widget.mobilePositionLabel != null &&
              widget.mobilePositionLabel!.isNotEmpty) ...[
            Text(
              widget.mobilePositionLabel!,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                color: pal.textMuted,
                fontSize: 11.5,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 6),
          ],
          _MobileStepBtn(
            icon: Icons.chevron_left_rounded,
            tooltip: isRu ? 'Предыдущее письмо' : 'Previous message',
            onTap: widget.onPrevMobile,
          ),
          const SizedBox(width: 4),
          _MobileStepBtn(
            icon: Icons.chevron_right_rounded,
            tooltip: isRu ? 'Следующее письмо' : 'Next message',
            onTap: widget.onNextMobile,
          ),
          const SizedBox(width: 2),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: widget.onToggleStar,
            tooltip: isRu ? 'Важное (S)' : 'Star (S)',
            icon: Icon(
              msg.isStarred ? Icons.star_rounded : Icons.star_outline_rounded,
              size: 21,
              color: msg.isStarred ? pal.amber : pal.textMuted,
            ),
          ),
        ],
      ),
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onTouchPointerDown,
      onPointerMove: _onTouchPointerMove,
      onPointerUp: _onTouchPointerUp,
      onPointerCancel: _onTouchPointerCancel,
      child: Container(
        color: pal.readingPaneBg,
        child: Column(
          children: [
            // 1. Static Top Toolbar (Desktop OR Mobile when sticky auto-hide is disabled)
            if (isMobileView && !useStickyGpuHeader)
              mobileTopBarWidget
            else if (!isMobileView)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: pal.toolbarBg,
                border: Border(bottom: BorderSide(color: pal.hairline)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _ToolbarAction(
                            icon: Icons.reply_rounded,
                            iconColor: pal.accent,
                            label: s.reply,
                            onTap: () => _quickReplyFocus.requestFocus(),
                          ),
                          _ToolbarAction(
                            icon: Icons.reply_all_rounded,
                            label: isRu ? 'Ответить всем' : 'Reply All',
                            onTap: () => widget.onOpenFullReply(
                              prefillBody: _quickReplyCtrl.text.trim().isNotEmpty
                                  ? _quickReplyCtrl.text.trim()
                                  : null,
                              replyAll: true,
                            ),
                          ),
                          _ToolbarAction(
                            icon: Icons.forward_rounded,
                            label: s.forward,
                            onTap: widget.onForward,
                          ),
                          Container(
                            width: 1,
                            height: 16,
                            margin: const EdgeInsets.symmetric(horizontal: 6),
                            color: pal.border,
                          ),
                          if (msg.folder == MailFolder.spam &&
                              widget.onMarkNotSpam != null)
                            _ToolbarAction(
                              key: const Key('toolbar_not_spam_btn'),
                              icon: Icons.verified_user_outlined,
                              iconColor: pal.emerald,
                              labelColor: pal.emerald,
                              label: isRu ? 'Не спам' : 'Not spam',
                              onTap: widget.onMarkNotSpam!,
                            )
                          else if (msg.folder == MailFolder.trash &&
                              widget.onRestoreFromTrash != null)
                            _ToolbarAction(
                              key: const Key('toolbar_restore_trash_btn'),
                              icon: Icons.restore_from_trash_outlined,
                              iconColor: pal.emerald,
                              labelColor: pal.emerald,
                              label: isRu ? 'Восстановить' : 'Restore',
                              onTap: widget.onRestoreFromTrash!,
                            )
                          else
                            _ToolbarAction(
                              icon: Icons.archive_outlined,
                              iconColor: pal.emerald,
                              label: s.archive,
                              onTap: widget.onArchive,
                            ),
                          _ToolbarAction(
                            icon: Icons.delete_outline_rounded,
                            iconColor: pal.rose,
                            labelColor: pal.rose,
                            label: msg.folder == MailFolder.trash ||
                                    msg.folder == MailFolder.spam
                                ? (isRu ? 'Удалить навсегда' : 'Delete forever')
                                : s.delete,
                            onTap: widget.onDelete,
                          ),
                          PopupMenuButton<int>(
                            tooltip: s.snooze,
                            onSelected: (hours) => widget.onSnooze(
                              DateTime.now().add(Duration(hours: hours)),
                            ),
                            itemBuilder: (_) => [
                              PopupMenuItem(
                                value: 3,
                                child: Text(isRu ? 'Через 3 часа' : 'In 3 hours'),
                              ),
                              PopupMenuItem(
                                value: 20,
                                child: Text(
                                  isRu ? 'Завтра утром' : 'Tomorrow morning',
                                ),
                              ),
                              PopupMenuItem(
                                value: 72,
                                child: Text(isRu ? 'Через 3 дня' : 'In 3 days'),
                              ),
                              PopupMenuItem(
                                value: 168,
                                child: Text(
                                  isRu ? 'На следующей неделе' : 'Next week',
                                ),
                              ),
                            ],
                            child: IgnorePointer(
                              child: _ToolbarAction(
                                icon: Icons.schedule_rounded,
                                iconColor: pal.amber,
                                label: s.snooze,
                                onTap: () {},
                              ),
                            ),
                          ),
                          _ToolbarAction(
                            icon: Icons.bolt_rounded,
                            iconColor: pal.violet,
                            label: s.speedReader,
                            onTap: () => showDialog<void>(
                              context: context,
                              builder: (_) => SpeedReaderDialog(
                                subject: msg.subject,
                                bodyText: msg.bodyText,
                                isRu: isRu,
                              ),
                            ),
                          ),
                          Container(
                            width: 1,
                            height: 16,
                            margin: const EdgeInsets.symmetric(horizontal: 5),
                            color: pal.border,
                          ),
                          Tooltip(
                            message: isRu
                                ? 'Важное / Звёздочка (клавиша S)'
                                : 'Star message (S key)',
                            child: InkWell(
                              key: const Key('toolbar_star_btn'),
                              onTap: widget.onToggleStar,
                              borderRadius: BorderRadius.circular(6),
                              hoverColor: pal.hoverBg,
                              child: Padding(
                                padding: const EdgeInsets.all(6),
                                child: Icon(
                                  msg.isStarred
                                      ? Icons.star_rounded
                                      : Icons.star_outline_rounded,
                                  size: 19,
                                  color: msg.isStarred
                                      ? pal.amber
                                      : pal.textMuted,
                                ),
                              ),
                            ),
                          ),
                          Tooltip(
                            message: msg.isRead ? s.markUnread : s.markRead,
                            child: InkWell(
                              key: const Key('toolbar_read_btn'),
                              onTap: widget.onToggleRead,
                              borderRadius: BorderRadius.circular(6),
                              hoverColor: pal.hoverBg,
                              child: Padding(
                                padding: const EdgeInsets.all(6),
                                child: Icon(
                                  msg.isRead
                                      ? Icons.mark_email_unread_outlined
                                      : Icons.mark_email_read_outlined,
                                  size: 17,
                                  color: pal.textBody,
                                ),
                              ),
                            ),
                          ),
                          if (widget.onRefetchFromServer != null)
                            Tooltip(
                              message: isRu
                                  ? 'Перезагрузить письмо и вложения с сервера'
                                  : 'Reload message & attachments from server',
                              child: InkWell(
                                key: const Key('toolbar_refetch_btn'),
                                onTap: refetchActive
                                    ? null
                                    : _triggerRefetchFromServer,
                                borderRadius: BorderRadius.circular(6),
                                hoverColor: pal.hoverBg,
                                child: Padding(
                                  padding: const EdgeInsets.all(6),
                                  child: refetchActive
                                      ? SizedBox(
                                          width: 15,
                                          height: 15,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 1.8,
                                            color: pal.accent,
                                          ),
                                        )
                                      : Icon(
                                          Icons.cloud_sync_outlined,
                                          size: 17,
                                          color: pal.textBody,
                                        ),
                                ),
                              ),
                            ),
                          if (hasHtml && pal.isDark)
                            Tooltip(
                              message: _lightEmailPaper
                                  ? (isRu
                                      ? 'Светлый лист письма (переключить на тёмный)'
                                      : 'Light email paper (switch to dark)')
                                  : (isRu
                                      ? 'Тёмный фон письма (переключить на светлый)'
                                      : 'Dark email background (switch to light)'),
                              child: InkWell(
                                onTap: () => setState(
                                  () => _lightEmailPaper = !_lightEmailPaper,
                                ),
                                borderRadius: BorderRadius.circular(6),
                                hoverColor: pal.hoverBg,
                                child: Padding(
                                  padding: const EdgeInsets.all(6),
                                  child: Icon(
                                    _lightEmailPaper
                                        ? Icons.light_mode_outlined
                                        : Icons.dark_mode_outlined,
                                    size: 17,
                                    color: _lightEmailPaper
                                        ? pal.amber
                                        : pal.textMeta,
                                  ),
                                ),
                              ),
                            ),
                          if (sanitized.trackerPixelsBlocked > 0) ...[
                            const SizedBox(width: 4),
                            _TrackerShieldPill(
                              count: sanitized.trackerPixelsBlocked,
                              tooltip: s.trackersBlocked(
                                sanitized.trackerPixelsBlocked,
                              ),
                            ),
                          ],
                          if (unsubUrl != null)
                            _ToolbarAction(
                              icon: Icons.unsubscribe_outlined,
                              iconColor: pal.violet,
                              label: s.unsubscribe,
                              onTap: () =>
                                  PlatformBridge.openExternalUrl(unsubUrl),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

          // 2. Email Header + Collapsible AI Summary + Chromium WebView Body + Attachments
          Expanded(
            child: LayoutBuilder(
              builder: (context, viewport) {
                final maxHeaderHeight =
                    (viewport.maxHeight * 0.44).clamp(112.0, 340.0);
                final emailHeaderCard = ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxHeaderHeight),
                  child: SingleChildScrollView(
                    padding: isMobileView
                        ? const EdgeInsets.fromLTRB(14, 10, 14, 6)
                        : const EdgeInsets.fromLTRB(24, 16, 24, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                            // Subject + Smart Tag Badge on right (matches Win11 prototype)
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: SelectableText(
                                    msg.subject,
                                    style: TextStyle(
                                      color: pal.textTitle,
                                      fontSize: 19,
                                      fontWeight: FontWeight.w600,
                                      height: 1.28,
                                      letterSpacing: -0.2,
                                    ),
                                  ),
                                ),
                                if (ai != null) ...[
                                  const SizedBox(width: 12),
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: SmartCategoryBadge(
                                      category: ai.category,
                                      s: s,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            if (serverLabels.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                key: const Key('reading_server_labels'),
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final lbl in serverLabels)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: pal.accent.withValues(
                                          alpha: pal.isDark ? 0.16 : 0.10,
                                        ),
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: pal.accent.withValues(
                                            alpha: 0.34,
                                          ),
                                          width: 0.8,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.label_outline_rounded,
                                            size: 12,
                                            color: pal.accent,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            lbl,
                                            maxLines: 1,
                                            softWrap: false,
                                            style: TextStyle(
                                              color: pal.textTitle,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ],
                            const SizedBox(height: 12),

                            // Sender Header Row (matches Win11 prototype)
                            Container(
                              padding: const EdgeInsets.only(bottom: 12),
                              decoration: BoxDecoration(
                                border: Border(
                                  bottom: BorderSide(color: pal.hairline),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 38,
                                    height: 38,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      gradient: LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: grad,
                                      ),
                                    ),
                                    alignment: Alignment.center,
                                    child: Text(
                                      initials,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 2,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            Text(
                                              msg.fromName,
                                              style: TextStyle(
                                                color: pal.textTitle,
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13.5,
                                              ),
                                            ),
                                            Text(
                                              '<${msg.fromEmail}>',
                                              style: TextStyle(
                                                color: pal.textMeta,
                                                fontSize: 12,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '${isRu ? 'Кому:' : 'To:'} ${msg.to.isNotEmpty ? msg.to.join(', ') : (widget.account?.email ?? '')}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: pal.textMeta,
                                            fontSize: 11.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Text(
                                        _formatDateTime(
                                          msg.receivedAtMs,
                                          isRu,
                                        ),
                                        style: TextStyle(
                                          color: pal.textBody,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        s.folderLabel(msg.folder),
                                        style: TextStyle(
                                          color: pal.textMuted,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),

                            // Gmail-style "Not spam" action banner whenever opening a message in Spam
                            if (msg.folder == MailFolder.spam &&
                                widget.onMarkNotSpam != null) ...[
                              const SizedBox(height: 8),
                              FrostedPanel(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                borderColor: pal.amber.withValues(alpha: 0.42),
                                backgroundColor:
                                    pal.amber.withValues(alpha: 0.09),
                                borderRadius: 9,
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.report_gmailerrorred_outlined,
                                      color: pal.amber,
                                      size: 16,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        isRu
                                            ? 'Письмо в папке «Спам». Нажмите «Не спам», чтобы перенести во Входящие и больше не отправлять сюда.'
                                            : 'This message is in Spam. Tap "Not spam" to move it to Inbox and trust this sender.',
                                        style: TextStyle(
                                          color: pal.textPrimary,
                                          fontSize: 11.5,
                                          height: 1.3,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    GlassPillButton(
                                      key: const Key('spam_banner_not_spam_btn'),
                                      icon: Icons.verified_user_outlined,
                                      label: isRu ? 'Не спам' : 'Not spam',
                                      compact: true,
                                      filled: true,
                                      accent: pal.emerald,
                                      onTap: widget.onMarkNotSpam,
                                    ),
                                  ],
                                ),
                              ),
                            ],

                            // "Restore to Inbox" action banner whenever opening a message in Trash
                            if (msg.folder == MailFolder.trash &&
                                widget.onRestoreFromTrash != null) ...[
                              const SizedBox(height: 8),
                              FrostedPanel(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                borderColor:
                                    pal.emerald.withValues(alpha: 0.42),
                                backgroundColor:
                                    pal.emerald.withValues(alpha: 0.09),
                                borderRadius: 9,
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.delete_outline_rounded,
                                      color: pal.emerald,
                                      size: 16,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        isRu
                                            ? 'Письмо находится в «Корзине». Вы можете вернуть его во Входящие.'
                                            : 'This message is in Trash. You can restore it to Inbox.',
                                        style: TextStyle(
                                          color: pal.textPrimary,
                                          fontSize: 11.5,
                                          height: 1.3,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    GlassPillButton(
                                      key: const Key(
                                          'trash_banner_restore_btn'),
                                      icon: Icons.restore_from_trash_outlined,
                                      label: isRu
                                          ? 'Восстановить во Входящие'
                                          : 'Restore to Inbox',
                                      compact: true,
                                      filled: true,
                                      accent: pal.emerald,
                                      onTap: widget.onRestoreFromTrash,
                                    ),
                                  ],
                                ),
                              ),
                            ],

                            // Compact Remote Images Bar (only when images are blocked;
                            // blocked tracker count now lives in the green shield pill in the top bar)
                            if (sanitized.blockedRemoteImages > 0) ...[
                              const SizedBox(height: 8),
                              FrostedPanel(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                borderColor:
                                    pal.emerald.withValues(alpha: 0.35),
                                backgroundColor:
                                    pal.emerald.withValues(alpha: 0.08),
                                borderRadius: 9,
                                child: Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.image_not_supported_outlined,
                                      color: pal.emerald,
                                      size: 15,
                                    ),
                                    Text(
                                      s.remoteImagesBlocked(
                                        sanitized.blockedRemoteImages,
                                      ),
                                      style: TextStyle(
                                        color: pal.textBody,
                                        fontSize: 12,
                                      ),
                                    ),
                                    GlassPillButton(
                                      label: s.loadImagesOnce,
                                      compact: true,
                                      accent: pal.emerald,
                                      onTap: widget.onAllowRemoteImages,
                                    ),
                                  ],
                                ),
                              ),
                            ],

                            // Built-in AI Assistant Panel (completely hidden when AI is OFF in Settings)
                            if (widget.aiEnabled) ...[
                              const SizedBox(height: 10),
                              FrostedPanel(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 9,
                                ),
                                borderColor: pal.violet.withValues(alpha: 0.32),
                                backgroundColor:
                                    pal.violet.withValues(alpha: 0.06),
                                borderRadius: 10,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Wrap(
                                            spacing: 8,
                                            runSpacing: 6,
                                            crossAxisAlignment:
                                                WrapCrossAlignment.center,
                                            children: [
                                              Icon(
                                                Icons.auto_awesome_rounded,
                                                color: pal.violet,
                                                size: 16,
                                              ),
                                              Text(
                                                s.aiSummaryTitle,
                                                style: TextStyle(
                                                  color: pal.textTitle,
                                                  fontWeight: FontWeight.w600,
                                                  fontSize: 12.5,
                                                ),
                                              ),
                                              if (ai != null)
                                                Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 6,
                                                    vertical: 2,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: pal.chipBg,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                      5,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    _formatEngineBadge(
                                                      ai.analyzedBy,
                                                      isRu,
                                                    ),
                                                    style: TextStyle(
                                                      color: pal.textMeta,
                                                      fontSize: 10.5,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                ),
                                              GlassPillButton(
                                                icon: _aiSummaryBusy
                                                    ? null
                                                    : Icons.refresh_rounded,
                                                label: _aiSummaryBusy
                                                    ? (isRu
                                                        ? 'ИИ думает…'
                                                        : 'Analyzing…')
                                                    : (isRu
                                                        ? 'Обновить ИИ'
                                                        : 'Run LLM'),
                                                accent: pal.violet,
                                                compact: true,
                                                onTap: _aiSummaryBusy
                                                    ? null
                                                    : _triggerSummary,
                                              ),
                                            ],
                                          ),
                                        ),
                                        InkWell(
                                          onTap: () => setState(
                                            () => _aiPanelCollapsed =
                                                !_aiPanelCollapsed,
                                          ),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                          child: Padding(
                                            padding: const EdgeInsets.all(4),
                                            child: Icon(
                                              _aiPanelCollapsed
                                                  ? Icons.expand_more_rounded
                                                  : Icons.expand_less_rounded,
                                              size: 18,
                                              color: pal.textMeta,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (!_aiPanelCollapsed) ...[
                                      if (_aiSummaryBusy) ...[
                                        const SizedBox(height: 8),
                                        Text(
                                          _summaryProgress == null
                                              ? (isRu
                                                  ? 'Нейросеть ${widget.activeLlmLabel ?? ''} читает письмо…'
                                                      .replaceAll('  ', ' ')
                                                  : '${widget.activeLlmLabel ?? 'AI'} is reading email…')
                                              : (isRu
                                                  ? 'Нейросеть ${widget.activeLlmLabel ?? ''} формирует резюме… ${(_summaryProgress! * 100).round()}%'
                                                      .replaceAll('  ', ' ')
                                                  : '${widget.activeLlmLabel ?? 'AI'} is summarizing… ${(_summaryProgress! * 100).round()}%'),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: pal.textBody,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        ClipRRect(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          child: LinearProgressIndicator(
                                            value: _summaryProgress,
                                            minHeight: 5,
                                            backgroundColor: pal.chipBg,
                                            valueColor:
                                                AlwaysStoppedAnimation<Color>(
                                              pal.violet,
                                            ),
                                          ),
                                        ),
                                      ] else if (ai != null) ...[
                                        const SizedBox(height: 7),
                                        Text(
                                          ai.tldr,
                                          style: TextStyle(
                                            color: pal.textPrimary,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                            height: 1.4,
                                          ),
                                        ),
                                        if (ai.bulletPoints.length > 1) ...[
                                          const SizedBox(height: 4),
                                          for (final b
                                              in ai.bulletPoints.skip(1))
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                bottom: 2,
                                              ),
                                              child: Text(
                                                '• $b',
                                                style: TextStyle(
                                                  color: pal.textBody,
                                                  fontSize: 12,
                                                  height: 1.36,
                                                ),
                                              ),
                                            ),
                                        ],
                                        if (ai.actionItems.isNotEmpty) ...[
                                          const SizedBox(height: 6),
                                          Text(
                                            s.aiActionItems.toUpperCase(),
                                            style: TextStyle(
                                              color: pal.amber,
                                              fontSize: 10,
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: 0.7,
                                            ),
                                          ),
                                          const SizedBox(height: 3),
                                          for (final act in ai.actionItems)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                bottom: 2,
                                              ),
                                              child: Row(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Icon(
                                                    Icons
                                                        .check_box_outline_blank_rounded,
                                                    size: 13.5,
                                                    color: pal.amber,
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Expanded(
                                                    child: Text(
                                                      act,
                                                      style: TextStyle(
                                                        color: pal.textPrimary,
                                                        fontSize: 12,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                        ],
                                        if (ai.analyzedBy == 'local-nlp' &&
                                            !widget.hasActiveLlm &&
                                            widget.onOpenAiSettings !=
                                                null) ...[
                                          const SizedBox(height: 6),
                                          InkWell(
                                            onTap: widget.onOpenAiSettings,
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                vertical: 2,
                                              ),
                                              child: Text(
                                                isRu
                                                    ? '⚡ Сейчас работает быстрый NLP. Скачать локальную нейросеть (Gemma 3 / Qwen 3) →'
                                                    : '⚡ Fast offline NLP active. Download local LLM (Gemma 3 / Qwen 3) →',
                                                style: TextStyle(
                                                  color: pal.violet,
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );

                final bodyWidget = sanitized.html.isNotEmpty
                    ? Padding(
                        padding: useStickyGpuHeader
                            ? EdgeInsets.zero
                            : (isMobileView
                                ? const EdgeInsets.fromLTRB(6, 2, 6, 4)
                                : const EdgeInsets.fromLTRB(20, 4, 20, 10)),
                        child: HtmlEmailWebView(
                          webViewHtml: sanitized.html,
                          fallbackHtmlBuilder: () => _getFallbackSanitizedHtml(
                            msg,
                            blockImgs: blockImgs,
                            preserveStyling: _lightEmailPaper,
                          ).html,
                          lightPaper: _lightEmailPaper,
                          isRu: isRu,
                          surfaceBackgroundColor: useStickyGpuHeader
                              ? pal.readingPaneBg
                              : null,
                          onOpenExternalUrl: PlatformBridge.openExternalUrl,
                          onScrollChanged: _handleBodyScroll,
                        ),
                      )
                    : NotificationListener<ScrollNotification>(
                        onNotification: (n) {
                          if (n is ScrollStartNotification &&
                              (_idleAiTimer?.isActive ?? false)) {
                            _scheduleIdleAutoSummarize(
                              overrideDelay:
                                  const Duration(milliseconds: 1400),
                            );
                          }
                          if (n is ScrollUpdateNotification &&
                              n.metrics.axis == Axis.vertical) {
                            _handleBodyScroll(0, n.metrics.pixels);
                          }
                          return false;
                        },
                        child: SingleChildScrollView(
                          padding: useStickyGpuHeader
                              ? const EdgeInsets.fromLTRB(0, 48, 0, 24)
                              : (isMobileView
                                  ? const EdgeInsets.fromLTRB(14, 8, 14, 16)
                                  : const EdgeInsets.fromLTRB(24, 10, 24, 18)),
                          child: useStickyGpuHeader
                              ? Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    emailHeaderCard,
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        14,
                                        6,
                                        14,
                                        12,
                                      ),
                                      child: SelectableText(
                                        msg.bodyText,
                                        style: TextStyle(
                                          color: pal.textPrimary,
                                          fontSize: 14,
                                          height: 1.62,
                                        ),
                                      ),
                                    ),
                                  ],
                                )
                              : SelectableText(
                                  msg.bodyText,
                                  style: TextStyle(
                                    color: pal.textPrimary,
                                    fontSize: 14,
                                    height: 1.62,
                                  ),
                                ),
                        ),
                      );

                final imageAttachments =
                    msg.attachments.where(_isImageAttachment).toList();
                final otherAttachments = msg.attachments
                    .where((a) => !_isImageAttachment(a))
                    .toList();
                final maxAttachHeight =
                    (viewport.maxHeight * (imageAttachments.isNotEmpty ? 0.34 : 0.24))
                        .clamp(92.0, 220.0);

                final attachmentsStrip = msg.attachments.isNotEmpty
                    ? Container(
                        constraints: BoxConstraints(maxHeight: maxAttachHeight),
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
                        decoration: BoxDecoration(
                          border: Border(top: BorderSide(color: pal.hairline)),
                        ),
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    imageAttachments.isNotEmpty
                                        ? Icons.photo_library_outlined
                                        : Icons.attach_file_rounded,
                                    size: 14,
                                    color: pal.textMeta,
                                  ),
                                  const SizedBox(width: 5),
                                  Expanded(
                                    child: Text(
                                      isRu
                                          ? 'Вложения (${msg.attachments.length})'
                                          : 'Attachments (${msg.attachments.length})',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: pal.textBody,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  if (refetchActive) ...[
                                    SizedBox(
                                      width: 12,
                                      height: 12,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 1.8,
                                        color: pal.accent,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      isRu
                                          ? 'Обновляем с сервера…'
                                          : 'Reloading from server…',
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        color: pal.textMeta,
                                        fontSize: 11,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                  ],
                                  if (msg.attachments.length > 1)
                                    InkWell(
                                      key: const Key('save_all_attachments_btn'),
                                      onTap: () =>
                                          _saveAllAttachments(msg.attachments),
                                      borderRadius: BorderRadius.circular(6),
                                      hoverColor: pal.hoverBg,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 3,
                                        ),
                                        child: Text(
                                          isRu ? 'Сохранить все' : 'Save all',
                                          maxLines: 1,
                                          softWrap: false,
                                          style: TextStyle(
                                            color: pal.accent,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              if (imageAttachments.isNotEmpty) ...[
                                const SizedBox(height: 7),
                                SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: [
                                      for (var i = 0;
                                          i < imageAttachments.length;
                                          i++)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(right: 10),
                                          child: _AttachmentImageCard(
                                            attachment: imageAttachments[i],
                                            isRu: isRu,
                                            onOpenPreview: () =>
                                                _openImageLightbox(
                                              imageAttachments,
                                              i,
                                            ),
                                            onSave: () => _saveAttachment(
                                              imageAttachments[i],
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                              if (otherAttachments.isNotEmpty) ...[
                                const SizedBox(height: 7),
                                SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: [
                                      for (final att in otherAttachments)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(right: 10),
                                          child: InkWell(
                                            onTap: () => _saveAttachment(att),
                                            borderRadius:
                                                BorderRadius.circular(10),
                                            child: Container(
                                              width: 236,
                                              padding: const EdgeInsets.all(9),
                                              decoration: BoxDecoration(
                                                color: pal.cardBg,
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                                border: Border.all(
                                                  color: pal.border,
                                                ),
                                              ),
                                              child: Row(
                                                children: [
                                                  Container(
                                                    width: 34,
                                                    height: 34,
                                                    decoration: BoxDecoration(
                                                      color: pal.accent
                                                          .withValues(
                                                              alpha: 0.14),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              8),
                                                    ),
                                                    alignment: Alignment.center,
                                                    child: Text(
                                                      _fileTypeTag(att),
                                                      maxLines: 1,
                                                      softWrap: false,
                                                      style: TextStyle(
                                                        color: pal.accent,
                                                        fontSize: 10,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 9),
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Text(
                                                          att.filename,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: TextStyle(
                                                            color:
                                                                pal.textPrimary,
                                                            fontSize: 12,
                                                            fontWeight:
                                                                FontWeight.w600,
                                                          ),
                                                        ),
                                                        const SizedBox(
                                                          height: 2,
                                                        ),
                                                        Text(
                                                          '${(att.sizeBytes / 1024).ceil()} KB · ${isRu ? 'Нажмите для скачивания' : 'Click to save'}',
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: TextStyle(
                                                            color: pal.textMeta,
                                                            fontSize: 10.5,
                                                          ),
                                                        ),
                                                      ],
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
                              ],
                            ],
                          ),
                        ),
                      )
                    : (refetchActive
                        ? Container(
                            key: const Key('attachments_loading_banner'),
                            padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
                            decoration: BoxDecoration(
                              color: pal.accent.withValues(alpha: 0.06),
                              border: Border(
                                top: BorderSide(color: pal.hairline),
                              ),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    SizedBox(
                                      width: 15,
                                      height: 15,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: pal.accent,
                                      ),
                                    ),
                                    const SizedBox(width: 9),
                                    Expanded(
                                      child: Text(
                                        isRu
                                            ? 'Загружаем фото и вложения с сервера…'
                                            : 'Loading photos & attachments from server…',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: pal.textTitle,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 7),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(2),
                                  child: LinearProgressIndicator(
                                    minHeight: 2,
                                    backgroundColor:
                                        pal.accent.withValues(alpha: 0.14),
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                      pal.accent,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        : null);

                if (useStickyGpuHeader) {
                  // Interactive action banners (Spam / Blocked remote images)
                  // stay docked cleanly right above the thumb bar so the
                  // WebView above NEVER moves or resizes (zero jitter!).
                  final hasDockedSpamBanner = msg.folder == MailFolder.spam &&
                      widget.onMarkNotSpam != null &&
                      sanitized.html.isNotEmpty;
                  final hasDockedTrashBanner = msg.folder == MailFolder.trash &&
                      widget.onRestoreFromTrash != null &&
                      sanitized.html.isNotEmpty;
                  final hasDockedImagesBanner =
                      sanitized.blockedRemoteImages > 0 &&
                          sanitized.html.isNotEmpty;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: ClipRect(
                          child: Stack(
                            clipBehavior: Clip.hardEdge,
                            children: [
                              // 100% STATIONARY email WebView / ScrollView — NEVER moves, NEVER resizes!
                              Positioned.fill(child: bodyWidget),
                              // Floating 46dp Top Bar animated purely on GPU over stationary WebView
                              Positioned(
                                top: 0,
                                left: 0,
                                right: 0,
                                child: AnimatedBuilder(
                                  animation: _topBarAnim,
                                  builder: (_, child) {
                                    final t = Curves.easeOutCubic
                                        .transform(_topBarAnim.value);
                                    final fullyHidden = t >= 0.99;
                                    return Offstage(
                                      offstage: fullyHidden,
                                      child: IgnorePointer(
                                        ignoring: fullyHidden,
                                        child: Transform.translate(
                                          offset: Offset(0, -t * 56.0),
                                          child: child,
                                        ),
                                      ),
                                    );
                                  },
                                  child: RepaintBoundary(
                                    child: mobileTopBarWidget,
                                  ),
                                ),
                              ),
                              // Slim tap/pull handle when Top Bar is scrolled off-screen
                              Positioned(
                                top: 0,
                                left: 0,
                                right: 0,
                                child: AnimatedBuilder(
                                  animation: _topBarAnim,
                                  builder: (_, _) {
                                    final opacity =
                                        ((_topBarAnim.value - 0.72) / 0.28)
                                            .clamp(0.0, 1.0);
                                    if (opacity <= 0.01) {
                                      return const SizedBox.shrink();
                                    }
                                    return IgnorePointer(
                                      ignoring: opacity < 0.85,
                                      child: Opacity(
                                        opacity: opacity,
                                        child: InkWell(
                                          key: const Key(
                                            'reading_header_reveal_handle',
                                          ),
                                          onTap: () => _setTopBarHidden(
                                            false,
                                            force: true,
                                          ),
                                          child: Container(
                                            height: 18,
                                            width: double.infinity,
                                            decoration: BoxDecoration(
                                              color: pal.toolbarBg
                                                  .withValues(alpha: 0.92),
                                              border: Border(
                                                bottom: BorderSide(
                                                  color: pal.hairline,
                                                ),
                                              ),
                                            ),
                                            alignment: Alignment.center,
                                            child: Container(
                                              width: 38,
                                              height: 3.5,
                                              decoration: BoxDecoration(
                                                color: pal.textMuted
                                                    .withValues(alpha: 0.55),
                                                borderRadius:
                                                    BorderRadius.circular(99),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (hasDockedSpamBanner)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                          child: FrostedPanel(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            borderColor: pal.amber.withValues(alpha: 0.42),
                            backgroundColor: pal.amber.withValues(alpha: 0.09),
                            borderRadius: 9,
                            child: Row(
                              children: [
                                Icon(
                                  Icons.report_gmailerrorred_outlined,
                                  color: pal.amber,
                                  size: 16,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    isRu
                                        ? 'Письмо в «Спаме».'
                                        : 'Message is in Spam.',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: pal.textPrimary,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                GlassPillButton(
                                  key: const Key('spam_banner_not_spam_btn'),
                                  icon: Icons.verified_user_outlined,
                                  label: isRu ? 'Не спам' : 'Not spam',
                                  compact: true,
                                  filled: true,
                                  accent: pal.emerald,
                                  onTap: widget.onMarkNotSpam,
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (hasDockedTrashBanner)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                          child: FrostedPanel(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            borderColor: pal.emerald.withValues(alpha: 0.42),
                            backgroundColor:
                                pal.emerald.withValues(alpha: 0.09),
                            borderRadius: 9,
                            child: Row(
                              children: [
                                Icon(
                                  Icons.delete_outline_rounded,
                                  color: pal.emerald,
                                  size: 16,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    isRu
                                        ? 'Письмо в «Корзине».'
                                        : 'Message is in Trash.',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: pal.textPrimary,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                GlassPillButton(
                                  key: const Key('trash_banner_restore_btn'),
                                  icon: Icons.restore_from_trash_outlined,
                                  label: isRu ? 'Восстановить' : 'Restore',
                                  compact: true,
                                  filled: true,
                                  accent: pal.emerald,
                                  onTap: widget.onRestoreFromTrash,
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (hasDockedImagesBanner)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                          child: FrostedPanel(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            borderColor: pal.emerald.withValues(alpha: 0.35),
                            backgroundColor:
                                pal.emerald.withValues(alpha: 0.08),
                            borderRadius: 9,
                            child: Row(
                              children: [
                                Icon(
                                  Icons.image_not_supported_outlined,
                                  color: pal.emerald,
                                  size: 15,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    s.remoteImagesBlocked(
                                      sanitized.blockedRemoteImages,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: pal.textBody,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                GlassPillButton(
                                  label: s.loadImagesOnce,
                                  compact: true,
                                  accent: pal.emerald,
                                  onTap: widget.onAllowRemoteImages,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ?attachmentsStrip,
                    ],
                  );
                }

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    emailHeaderCard,
                    Expanded(child: bodyWidget),
                    ?attachmentsStrip,
                  ],
                );
              },
            ),
          ),

          // 3. Bottom Area: Mobile 6-button thumb toolbar (mailwing_mobile.html) OR Desktop Quick Reply
          if (isMobileView)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
              decoration: BoxDecoration(
                color: pal.toolbarBg,
                border: Border(top: BorderSide(color: pal.hairline)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _MobileBottomAction(
                      icon: Icons.reply_rounded,
                      iconColor: pal.accent,
                      label: s.reply,
                      onTap: () => widget.onOpenFullReply(replyAll: false),
                    ),
                  ),
                  Expanded(
                    child: _MobileBottomAction(
                      icon: Icons.reply_all_rounded,
                      label: isRu ? 'Всем' : 'All',
                      onTap: () => widget.onOpenFullReply(replyAll: true),
                    ),
                  ),
                  Expanded(
                    child: _MobileBottomAction(
                      icon: Icons.forward_rounded,
                      label: isRu ? 'Пересл.' : 'Fwd',
                      onTap: widget.onForward,
                    ),
                  ),
                  Expanded(
                    child: msg.folder == MailFolder.spam &&
                            widget.onMarkNotSpam != null
                        ? _MobileBottomAction(
                            key: const Key('mobile_not_spam_btn'),
                            icon: Icons.verified_user_outlined,
                            iconColor: pal.emerald,
                            labelColor: pal.emerald,
                            label: isRu ? 'Не спам' : 'Not spam',
                            onTap: widget.onMarkNotSpam!,
                          )
                        : (msg.folder == MailFolder.trash &&
                                widget.onRestoreFromTrash != null
                            ? _MobileBottomAction(
                                key: const Key('mobile_restore_trash_btn'),
                                icon: Icons.restore_from_trash_outlined,
                                iconColor: pal.emerald,
                                labelColor: pal.emerald,
                                label: isRu ? 'Восстановить' : 'Restore',
                                onTap: widget.onRestoreFromTrash!,
                              )
                            : _MobileBottomAction(
                                icon: Icons.archive_outlined,
                                iconColor: pal.emerald,
                                label: isRu ? 'В архив' : 'Archive',
                                onTap: widget.onArchive,
                              )),
                  ),
                  Expanded(
                    child: _MobileBottomAction(
                      icon: Icons.delete_outline_rounded,
                      iconColor: pal.rose,
                      labelColor: pal.rose,
                      label: s.delete,
                      onTap: widget.onDelete,
                    ),
                  ),
                  Expanded(
                    child: _MobileBottomAction(
                      icon: Icons.more_horiz_rounded,
                      label: isRu ? 'Ещё' : 'More',
                      onTap: () => _showMobileMoreSheet(
                        context: context,
                        msg: msg,
                        pal: pal,
                        s: s,
                        isRu: isRu,
                        hasHtml: hasHtml,
                        unsubUrl: unsubUrl,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else ...[
            if (widget.onQuickReplyResizeDelta != null)
              PaneSplitter(
                key: const Key('splitter_quick_reply'),
                axis: Axis.horizontal,
                tooltip: isRu
                    ? 'Потяните вверх/вниз для изменения высоты · двойной клик — сброс'
                    : 'Drag up/down to resize · double-click to reset',
                onDelta: (dy) => widget.onQuickReplyResizeDelta?.call(dy),
                onDragEnd: widget.onQuickReplyResizeEnd,
                onDoubleTap: widget.onQuickReplyResetHeight,
              ),
            Builder(
              builder: (context) {
                final maxQrH =
                    (MediaQuery.of(context).size.height * 0.52).clamp(160.0, 440.0);
                final effectiveQrH = widget.quickReplyHeight.clamp(122.0, maxQrH);
                return Container(
                  height: effectiveQrH,
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                  decoration: BoxDecoration(
                    color: pal.toolbarBg,
                    border: widget.onQuickReplyResizeDelta == null
                        ? Border(top: BorderSide(color: pal.hairline))
                        : null,
                  ),
                  child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.enter,
                          control: true): _sendQuickReplyNow,
                    },
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(12, 7, 12, 6),
                      decoration: BoxDecoration(
                        color: pal.inputBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _quickReplyFocused ? pal.accent : pal.border,
                          width: _quickReplyFocused ? 1.3 : 1.0,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text.rich(
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  TextSpan(
                                    style: TextStyle(
                                      color: pal.textMeta,
                                      fontSize: 11.5,
                                    ),
                                    children: [
                                      TextSpan(
                                        text: isRu
                                            ? 'Быстрый ответ для '
                                            : 'Quick reply to ',
                                      ),
                                      TextSpan(
                                        text: msg.fromName,
                                        style: TextStyle(
                                          color: pal.textPrimary,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (_draftEngineTag != null) ...[
                                Text(
                                  'AI · $_draftEngineTag',
                                  style: TextStyle(
                                      color: pal.violet, fontSize: 10.5),
                                ),
                                const SizedBox(width: 8),
                              ],
                              Text(
                                isRu
                                    ? 'Ctrl + Enter для отправки'
                                    : 'Ctrl + Enter to send',
                                style: TextStyle(
                                  color: pal.textMuted,
                                  fontSize: 10.5,
                                ),
                              ),
                            ],
                          ),
                          if (_aiDraftBusy) ...[
                            const SizedBox(height: 5),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(999),
                              child: LinearProgressIndicator(
                                value: _draftProgress,
                                minHeight: 3.5,
                                backgroundColor: pal.chipBg,
                                valueColor:
                                    AlwaysStoppedAnimation<Color>(pal.accent),
                              ),
                            ),
                          ],
                          const SizedBox(height: 3),
                          Expanded(
                            child: TextField(
                              controller: _quickReplyCtrl,
                              focusNode: _quickReplyFocus,
                              expands: true,
                              minLines: null,
                              maxLines: null,
                              textAlignVertical: TextAlignVertical.top,
                              style: TextStyle(
                                color: pal.textPrimary,
                                fontSize: 12.5,
                                height: 1.4,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                contentPadding:
                                    const EdgeInsets.symmetric(vertical: 3),
                                hintText: isRu
                                    ? 'Напишите ваш ответ здесь…'
                                    : 'Write your reply here…',
                                hintStyle: TextStyle(
                                    color: pal.textMuted, fontSize: 12),
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.only(top: 5),
                            decoration: BoxDecoration(
                              border:
                                  Border(top: BorderSide(color: pal.hairline)),
                            ),
                            child: Row(
                              children: [
                                Tooltip(
                                  message: isRu
                                      ? 'Открыть в полном редакторе (с вложениями)'
                                      : 'Open in full composer (with attachments)',
                                  child: InkWell(
                                    onTap: () => widget.onOpenFullReply(
                                      prefillBody: _quickReplyCtrl.text.trim(),
                                    ),
                                    borderRadius: BorderRadius.circular(6),
                                    hoverColor: pal.hoverBg,
                                    child: Padding(
                                      padding: const EdgeInsets.all(5),
                                      child: Icon(
                                        Icons.attach_file_rounded,
                                        size: 16,
                                        color: pal.textMeta,
                                      ),
                                    ),
                                  ),
                                ),
                                Tooltip(
                                  message: isRu
                                      ? 'Открыть в полном редакторе'
                                      : 'Open full composer',
                                  child: InkWell(
                                    onTap: () => widget.onOpenFullReply(
                                      prefillBody: _quickReplyCtrl.text.trim(),
                                    ),
                                    borderRadius: BorderRadius.circular(6),
                                    hoverColor: pal.hoverBg,
                                    child: Padding(
                                      padding: const EdgeInsets.all(5),
                                      child: Icon(
                                        Icons.open_in_full_rounded,
                                        size: 15,
                                        color: pal.textMeta,
                                      ),
                                    ),
                                  ),
                                ),
                                if (widget.aiEnabled) ...[
                                  const SizedBox(width: 4),
                                  PopupMenuButton<AiReplyTone>(
                                    enabled: !_aiDraftBusy,
                                    tooltip: isRu
                                        ? 'Сгенерировать ИИ-ответ'
                                        : 'Generate AI reply',
                                    onSelected: _triggerDraft,
                                    itemBuilder: (_) => [
                                      for (final tone in AiReplyTone.values)
                                        PopupMenuItem(
                                          value: tone,
                                          child: Text(s.toneLabel(tone)),
                                        ),
                                    ],
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color:
                                            pal.violet.withValues(alpha: 0.12),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.auto_awesome_rounded,
                                            size: 13,
                                            color: pal.violet,
                                          ),
                                          const SizedBox(width: 5),
                                          Text(
                                            isRu ? 'ИИ-ответ' : 'AI Draft',
                                            maxLines: 1,
                                            softWrap: false,
                                            style: TextStyle(
                                              color: pal.violet,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          Icon(
                                            Icons.arrow_drop_down_rounded,
                                            size: 16,
                                            color: pal.violet,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                                const Spacer(),
                                FilledButton.icon(
                                  onPressed: _sendQuickReplyNow,
                                  style: FilledButton.styleFrom(
                                    backgroundColor: pal.accent,
                                    foregroundColor: pal.onAccent,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 7,
                                    ),
                                    minimumSize: const Size(0, 30),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                  iconAlignment: IconAlignment.end,
                                  icon:
                                      const Icon(Icons.send_rounded, size: 14),
                                  label: Text(
                                    s.send,
                                    maxLines: 1,
                                    softWrap: false,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ],
      ),
      ),
    );
  }

  void _showMobileMoreSheet({
    required BuildContext context,
    required MailMessage msg,
    required MailPalette pal,
    required AppStrings s,
    required bool isRu,
    required bool hasHtml,
    required String? unsubUrl,
  }) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: pal.cardElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      isRu ? 'Дополнительные действия' : 'More actions',
                      style: TextStyle(
                        color: pal.textTitle,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.of(ctx).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: pal.textMeta,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                _MobileSheetTile(
                  icon: msg.isRead
                      ? Icons.mark_email_unread_outlined
                      : Icons.mark_email_read_outlined,
                  label: msg.isRead ? s.markUnread : s.markRead,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    widget.onToggleRead();
                  },
                ),
                const SizedBox(height: 6),
                _MobileSheetTile(
                  icon: Icons.bolt_rounded,
                  iconColor: pal.violet,
                  label: s.speedReader,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    showDialog<void>(
                      context: context,
                      builder: (_) => SpeedReaderDialog(
                        subject: msg.subject,
                        bodyText: msg.bodyText,
                        isRu: isRu,
                      ),
                    );
                  },
                ),
                if (hasHtml && pal.isDark) ...[
                  const SizedBox(height: 6),
                  _MobileSheetTile(
                    icon: _lightEmailPaper
                        ? Icons.dark_mode_outlined
                        : Icons.light_mode_outlined,
                    iconColor: pal.amber,
                    label: _lightEmailPaper
                        ? (isRu ? 'Тёмный фон письма' : 'Dark email background')
                        : (isRu ? 'Светлый лист письма' : 'Light email paper'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      setState(() => _lightEmailPaper = !_lightEmailPaper);
                    },
                  ),
                ],
                const SizedBox(height: 6),
                _MobileSheetTile(
                  icon: Icons.schedule_rounded,
                  iconColor: pal.amber,
                  label: isRu
                      ? 'Отложить до завтра утром'
                      : 'Snooze until tomorrow morning',
                  onTap: () {
                    Navigator.of(ctx).pop();
                    widget.onSnooze(
                      DateTime.now().add(const Duration(hours: 20)),
                    );
                  },
                ),
                if (unsubUrl != null) ...[
                  const SizedBox(height: 6),
                  _MobileSheetTile(
                    icon: Icons.unsubscribe_outlined,
                    iconColor: pal.violet,
                    label: s.unsubscribe,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      PlatformBridge.openExternalUrl(unsubUrl);
                    },
                  ),
                ],
                if (msg.folder == MailFolder.spam &&
                    widget.onMarkNotSpam != null) ...[
                  const SizedBox(height: 6),
                  _MobileSheetTile(
                    icon: Icons.verified_user_outlined,
                    iconColor: pal.emerald,
                    label: isRu
                        ? 'Не спам (во Входящие)'
                        : 'Not spam (move to Inbox)',
                    onTap: () {
                      Navigator.of(ctx).pop();
                      widget.onMarkNotSpam!();
                    },
                  ),
                ] else if (widget.onMoveToFolder != null) ...[
                  const SizedBox(height: 6),
                  _MobileSheetTile(
                    icon: Icons.warning_amber_rounded,
                    iconColor: pal.amber,
                    label: isRu ? 'Переместить в Спам' : 'Move to Spam',
                    onTap: () {
                      Navigator.of(ctx).pop();
                      widget.onMoveToFolder!(MailFolder.spam);
                    },
                  ),
                ],
                if (widget.onMoveToFolder != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    isRu ? 'Переместить в папку:' : 'Move to folder:',
                    style: TextStyle(
                      color: pal.textMeta,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: _MobileFolderMoveChip(
                          label: s.folderLabel(MailFolder.inbox),
                          onTap: () {
                            Navigator.of(ctx).pop();
                            widget.onMoveToFolder!(MailFolder.inbox);
                          },
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _MobileFolderMoveChip(
                          label: s.folderLabel(MailFolder.archive),
                          onTap: () {
                            Navigator.of(ctx).pop();
                            widget.onMoveToFolder!(MailFolder.archive);
                          },
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _MobileFolderMoveChip(
                          label: s.folderLabel(MailFolder.trash),
                          textColor: pal.rose,
                          onTap: () {
                            Navigator.of(ctx).pop();
                            widget.onMoveToFolder!(MailFolder.trash);
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _MobileStepBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  const _MobileStepBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    return Tooltip(
      message: tooltip,
      child: Opacity(
        opacity: onTap == null ? 0.35 : 1.0,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: pal.cardBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: pal.border),
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 18, color: pal.textPrimary),
          ),
        ),
      ),
    );
  }
}

class _MobileBottomAction extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final Color? labelColor;
  final String label;
  final VoidCallback onTap;

  const _MobileBottomAction({
    super.key,
    required this.icon,
    this.iconColor,
    this.labelColor,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: iconColor ?? pal.textBody),
            const SizedBox(height: 3),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  color: labelColor ?? pal.textBody,
                  fontSize: 10,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MobileSheetTile extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final String label;
  final VoidCallback onTap;

  const _MobileSheetTile({
    required this.icon,
    this.iconColor,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: pal.cardBg,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: pal.border),
        ),
        child: Row(
          children: [
            Icon(icon, size: 17, color: iconColor ?? pal.textBody),
            const SizedBox(width: 11),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: pal.textPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MobileFolderMoveChip extends StatelessWidget {
  final String label;
  final Color? textColor;
  final VoidCallback onTap;

  const _MobileFolderMoveChip({
    required this.label,
    this.textColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
        decoration: BoxDecoration(
          color: pal.cardBg,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: pal.border),
        ),
        alignment: Alignment.center,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              color: textColor ?? pal.textPrimary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _TrackerShieldPill extends StatelessWidget {
  final int count;
  final String tooltip;

  const _TrackerShieldPill({
    required this.count,
    required this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: const Key('tracker_shield_badge'),
        onTap: () {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              duration: const Duration(seconds: 2),
              content: Text(tooltip),
            ),
          );
        },
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: pal.emerald.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: pal.emerald.withValues(alpha: 0.42)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.shield_outlined, size: 13.5, color: pal.emerald),
              const SizedBox(width: 3),
              Text(
                '$count',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  color: pal.emerald,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ToolbarAction extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final Color? labelColor;
  final String label;
  final VoidCallback onTap;

  const _ToolbarAction({
    super.key,
    required this.icon,
    this.iconColor,
    this.labelColor,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      hoverColor: pal.hoverBg,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: iconColor ?? pal.textMeta),
            const SizedBox(width: 6),
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                color: labelColor ?? pal.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AttachmentImageCard extends StatelessWidget {
  final MailAttachment attachment;
  final bool isRu;
  final VoidCallback onOpenPreview;
  final VoidCallback onSave;

  const _AttachmentImageCard({
    required this.attachment,
    required this.isRu,
    required this.onOpenPreview,
    required this.onSave,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    return Container(
      width: 156,
      decoration: BoxDecoration(
        color: pal.cardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: pal.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: onOpenPreview,
            child: SizedBox(
              height: 82,
              child: FutureBuilder<File?>(
                future: PlatformBridge.resolveAttachmentFile(attachment.localPath),
                builder: (_, snap) {
                  final file = snap.data;
                  if (file != null) {
                    return Image.file(
                      file,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Center(
                        child: Icon(
                          Icons.broken_image_outlined,
                          size: 24,
                          color: pal.textMuted,
                        ),
                      ),
                    );
                  }
                  return Container(
                    color: pal.hoverBg,
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.image_outlined,
                      size: 26,
                      color: pal.accent,
                    ),
                  );
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 5, 4, 5),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        attachment.filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: pal.textPrimary,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '${(attachment.sizeBytes / 1024).ceil()} KB',
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          color: pal.textMeta,
                          fontSize: 9.5,
                        ),
                      ),
                    ],
                  ),
                ),
                Tooltip(
                  message: isRu ? 'Сохранить' : 'Save',
                  child: InkWell(
                    onTap: onSave,
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.download_rounded,
                        size: 15,
                        color: pal.accent,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ImageLightboxDialog extends StatefulWidget {
  final List<MailAttachment> images;
  final int initialIndex;
  final bool isRu;
  final Future<void> Function(MailAttachment att) onSave;

  const _ImageLightboxDialog({
    required this.images,
    required this.initialIndex,
    required this.isRu,
    required this.onSave,
  });

  @override
  State<_ImageLightboxDialog> createState() => _ImageLightboxDialogState();
}

class _ImageLightboxDialogState extends State<_ImageLightboxDialog> {
  late int _index;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.images.length - 1);
  }

  @override
  Widget build(BuildContext context) {
    final att = widget.images[_index];
    return Dialog(
      backgroundColor: const Color(0xFF0C111A),
      insetPadding: const EdgeInsets.all(20),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0x22FFFFFF)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960, maxHeight: 720),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: Color(0x1AFFFFFF))),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${att.filename}  (${_index + 1} / ${widget.images.length}) · ${(att.sizeBytes / 1024).ceil()} KB',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFFF4F7FB),
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => widget.onSave(att),
                    icon: const Icon(Icons.download_rounded, size: 17),
                    label: Text(
                      widget.isRu ? 'Сохранить' : 'Save',
                      maxLines: 1,
                      softWrap: false,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, color: Color(0xFFD6DFEC)),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  FutureBuilder<File?>(
                    key: ValueKey(att.id),
                    future: PlatformBridge.resolveAttachmentFile(att.localPath),
                    builder: (_, snap) {
                      final file = snap.data;
                      if (file == null) {
                        return const Center(
                          child: CircularProgressIndicator(strokeWidth: 2),
                        );
                      }
                      return InteractiveViewer(
                        minScale: 0.5,
                        maxScale: 5.0,
                        child: Image.file(file, fit: BoxFit.contain),
                      );
                    },
                  ),
                  if (widget.images.length > 1) ...[
                    Positioned(
                      left: 10,
                      child: IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: const Color(0xAA0C111A),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () => setState(() {
                          _index = (_index - 1 + widget.images.length) %
                              widget.images.length;
                        }),
                        icon: const Icon(Icons.chevron_left_rounded),
                      ),
                    ),
                    Positioned(
                      right: 10,
                      child: IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: const Color(0xAA0C111A),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () => setState(() {
                          _index = (_index + 1) % widget.images.length;
                        }),
                        icon: const Icon(Icons.chevron_right_rounded),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
