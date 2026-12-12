import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_strings.dart';
import '../models/mail_models.dart';
import '../services/mail_store.dart';
import '../services/message_matcher.dart';
import '../services/platform_bridge.dart';
import '../services/update_service.dart';
import '../theme/app_theme.dart';
import '../widgets/add_account_dialog.dart';
import '../widgets/compose_dialog.dart';
import '../widgets/glass_widgets.dart';
import '../widgets/mobile_mail_views.dart';
import '../widgets/reading_pane.dart';
import 'attachments_screen.dart';
import 'safe_cleanup_screen.dart';
import 'settings_screen.dart';

enum _ShellSection { mail, attachments, cleanup, settings }

enum _QuickFilter { all, unread, attachments, starred }

enum _DesktopNavColumn { folders, messages }

class MailShellScreen extends ConsumerStatefulWidget {
  const MailShellScreen({super.key});

  @override
  ConsumerState<MailShellScreen> createState() => _MailShellScreenState();
}

class _MailShellScreenState extends ConsumerState<MailShellScreen> {
  _ShellSection _section = _ShellSection.mail;
  String? _selectedAccountId; // null = All Mailboxes (Unified Inbox)
  MailFolder _folder = MailFolder.inbox;
  SmartCategory? _selectedLabel; // null = viewing folder; non-null = label filter
  ({String accountId, String path})? _selectedCustomFolder;
  bool _customFoldersExpanded = false;
  _QuickFilter _quickFilter = _QuickFilter.all;
  String? _selectedMessageId;
  String? _pinnedInUnreadId;
  String _searchQuery = '';
  bool _sidebarCollapsed = false;
  bool _accountMenuOpen = false;
  bool _mobileReadingOpen = false;
  List<String> _mobileReadingQueueIds = const [];
  bool _mobileSearchOpen = false;
  bool _mobileTipDismissed = false;
  bool _sortingBusy = false;
  final Set<String> _mobileSelectedIds = <String>{};
  final Set<String> _desktopSelectedIds = <String>{};
  String? _desktopSelectionAnchorId;
  DateTime? _lastBackPressAt;

  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  bool _searchFocused = false;
  Timer? _countdownTicker;
  Timer? _statusBannerTimer;
  String? _scheduledBannerMsg;
  int? _scheduledBannerSec;
  _DesktopNavColumn _activeNavColumn = _DesktopNavColumn.messages;
  final _messageListScrollCtrl = ScrollController();
  final GlobalKey _selectedMessageRowKey = GlobalKey();
  bool _notifiedAppReady = false;
  double? _dragSidebarWidth;
  double? _dragMessageListWidth;
  double? _dragQuickReplyHeight;

  static const _sidebarFolders = <MailFolder>[
    MailFolder.inbox,
    MailFolder.sent,
    MailFolder.drafts,
    MailFolder.archive,
    MailFolder.spam,
    MailFolder.trash,
    MailFolder.snoozed,
  ];

  static const _sidebarLabels = <SmartCategory>[
    SmartCategory.priority,
    SmartCategory.action,
    SmartCategory.finance,
    SmartCategory.updates,
    SmartCategory.newsletters,
  ];

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);
    _searchFocus.addListener(() {
      if (mounted && _searchFocused != _searchFocus.hasFocus) {
        setState(() => _searchFocused = _searchFocus.hasFocus);
      }
    });
    _countdownTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && ref.read(mailStoreProvider).pendingSend != null) {
        setState(() {});
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _syncStatusBannerTimer(ref.read(mailStoreProvider));
      }
    });
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    _countdownTicker?.cancel();
    _statusBannerTimer?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _messageListScrollCtrl.dispose();
    super.dispose();
  }

  static bool _shouldResetUnreadFilterForFolder(MailFolder f) =>
      f == MailFolder.trash ||
      f == MailFolder.archive ||
      f == MailFolder.sent ||
      f == MailFolder.drafts ||
      f == MailFolder.spam;

  void _selectDesktopFolder(MailFolder f) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _activeNavColumn = _DesktopNavColumn.folders;
      _section = _ShellSection.mail;
      _folder = f;
      _selectedLabel = null;
      _selectedCustomFolder = null;
      if (_shouldResetUnreadFilterForFolder(f) &&
          _quickFilter == _QuickFilter.unread) {
        _quickFilter = _QuickFilter.all;
      }
      _pinnedInUnreadId = null;
      _selectedMessageId = null;
      _desktopSelectedIds.clear();
      _desktopSelectionAnchorId = null;
      _accountMenuOpen = false;
    });
    if (_messageListScrollCtrl.hasClients) {
      _messageListScrollCtrl.jumpTo(0.0);
    }
  }

  void _selectDesktopLabel(SmartCategory cat, {bool toggleIfSame = false}) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _activeNavColumn = _DesktopNavColumn.folders;
      _section = _ShellSection.mail;
      _selectedCustomFolder = null;
      _selectedLabel = (toggleIfSame && _selectedLabel == cat) ? null : cat;
      _pinnedInUnreadId = null;
      _selectedMessageId = null;
      _desktopSelectedIds.clear();
      _desktopSelectionAnchorId = null;
      _accountMenuOpen = false;
    });
    if (_messageListScrollCtrl.hasClients) {
      _messageListScrollCtrl.jumpTo(0.0);
    }
  }

  List<({MailAccount account, MailCustomFolder folder})> _visibleCustomFolders(
    MailStoreState store,
  ) {
    final entries = <({MailAccount account, MailCustomFolder folder})>[];
    for (final acc in store.accounts) {
      if (_selectedAccountId != null && acc.id != _selectedAccountId) {
        continue;
      }
      for (final cf in acc.customFolders) {
        entries.add((account: acc, folder: cf));
      }
    }
    return entries;
  }

  ({MailAccount account, MailCustomFolder folder})? _findSelectedCustomFolder(
    MailStoreState store,
  ) {
    final sel = _selectedCustomFolder;
    if (sel == null) return null;
    for (final acc in store.accounts) {
      if (acc.id != sel.accountId) continue;
      for (final cf in acc.customFolders) {
        if (cf.path == sel.path) {
          return (account: acc, folder: cf);
        }
      }
    }
    return null;
  }

  void _selectCustomFolder(
    String accountId,
    MailCustomFolder folder,
    MailStoreNotifier notifier, {
    bool isDesktop = true,
  }) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      if (isDesktop) {
        _activeNavColumn = _DesktopNavColumn.folders;
      }
      _section = _ShellSection.mail;
      _selectedLabel = null;
      _selectedCustomFolder = (accountId: accountId, path: folder.path);
      _pinnedInUnreadId = null;
      _selectedMessageId = null;
      _accountMenuOpen = false;
      _mobileSelectedIds.clear();
      _desktopSelectedIds.clear();
      _desktopSelectionAnchorId = null;
    });
    if (_messageListScrollCtrl.hasClients) {
      _messageListScrollCtrl.jumpTo(0.0);
    }
    unawaited(notifier.syncCustomFolder(accountId, folder.path));
  }

  bool _canRefetchFromServer(MailMessage msg, MailStoreState store) {
    final acc = store.accounts.where((a) => a.id == msg.accountId).firstOrNull;
    if (acc == null || acc.isDemo) return false;
    return msg.remoteUid > 0 || msg.messageIdHeader.trim().isNotEmpty;
  }

  void _maybeAutoRefetchAttachments(
    MailMessage msg,
    MailStoreState store,
    MailStoreNotifier notifier,
  ) {
    if (msg.attachmentsV2Checked) return;
    if (!_canRefetchFromServer(msg, store)) return;
    unawaited(notifier.refetchMessageAttachments(msg.id, silent: true));
  }

  void _selectMessageFromList(
    MailMessage msg,
    MailStoreNotifier notifier, {
    required bool isWide,
  }) {
    FocusManager.instance.primaryFocus?.unfocus();
    final store = ref.read(mailStoreProvider);
    final isCtrl = isWide &&
        (HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed);
    final isShift = isWide && HardwareKeyboard.instance.isShiftPressed;

    if (isCtrl || isShift) {
      final filtered = _filteredMessages(store);
      setState(() {
        _activeNavColumn = _DesktopNavColumn.messages;
        if (isShift) {
          final anchorId =
              _desktopSelectionAnchorId ?? _selectedMessageId ?? msg.id;
          final anchorIdx = filtered.indexWhere((m) => m.id == anchorId);
          final targetIdx = filtered.indexWhere((m) => m.id == msg.id);
          if (anchorIdx >= 0 && targetIdx >= 0) {
            final start = anchorIdx < targetIdx ? anchorIdx : targetIdx;
            final end = anchorIdx > targetIdx ? anchorIdx : targetIdx;
            if (!isCtrl) _desktopSelectedIds.clear();
            for (var i = start; i <= end; i++) {
              _desktopSelectedIds.add(filtered[i].id);
            }
          } else {
            _desktopSelectedIds.add(msg.id);
          }
          _desktopSelectionAnchorId ??= anchorId;
        } else {
          if (_desktopSelectedIds.isEmpty &&
              _selectedMessageId != null &&
              _selectedMessageId != msg.id) {
            _desktopSelectedIds.add(_selectedMessageId!);
          }
          if (_desktopSelectedIds.contains(msg.id)) {
            _desktopSelectedIds.remove(msg.id);
          } else {
            _desktopSelectedIds.add(msg.id);
          }
          _desktopSelectionAnchorId = msg.id;
        }
        _selectedMessageId = msg.id;
      });
      return;
    }

    final wasUnread = !msg.isRead;
    setState(() {
      _activeNavColumn = _DesktopNavColumn.messages;
      _selectedMessageId = msg.id;
      _desktopSelectedIds.clear();
      _desktopSelectionAnchorId = msg.id;
      _pinnedInUnreadId = wasUnread ? msg.id : null;
      if (!isWide) {
        _mobileReadingOpen = true;
        _mobileReadingQueueIds = const [];
      }
    });
    if (wasUnread) {
      notifier.markRead(msg.id, true);
    }
    _maybeAutoRefetchAttachments(msg, store, notifier);
  }

  void _scrollSelectedMessageIntoView(int targetIndex, {required int delta}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final rowCtx = _selectedMessageRowKey.currentContext;
      if (rowCtx != null) {
        unawaited(
          Scrollable.ensureVisible(
            rowCtx,
            alignmentPolicy: delta >= 0
                ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
                : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
            duration: const Duration(milliseconds: 110),
            curve: Curves.easeOut,
          ),
        );
      } else if (_messageListScrollCtrl.hasClients) {
        const approxRowHeight = 82.0;
        final targetOffset = (targetIndex * approxRowHeight)
            .clamp(0.0, _messageListScrollCtrl.position.maxScrollExtent);
        unawaited(
          _messageListScrollCtrl.animateTo(
            targetOffset,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
          ),
        );
      }
    });
  }

  bool _stepFolderColumn(MailStoreState store, int delta) {
    final allCustom = _visibleCustomFolders(store);
    final visibleCustom =
        _customFoldersExpanded ? allCustom : allCustom.take(8).toList();
    final aiCount = store.aiEnabled ? _sidebarLabels.length : 0;
    final totalCount =
        _sidebarFolders.length + visibleCustom.length + aiCount;
    if (totalCount == 0) return true;
    final int currentIdx;
    if (_selectedCustomFolder != null) {
      final sel = _selectedCustomFolder!;
      final customIdx = visibleCustom.indexWhere(
        (e) => e.account.id == sel.accountId && e.folder.path == sel.path,
      );
      currentIdx = customIdx >= 0 ? _sidebarFolders.length + customIdx : 0;
    } else if (store.aiEnabled && _selectedLabel != null) {
      final labelIdx = _sidebarLabels.indexOf(_selectedLabel!);
      currentIdx = labelIdx >= 0
          ? _sidebarFolders.length + visibleCustom.length + labelIdx
          : 0;
    } else {
      final folderIdx = _sidebarFolders.indexOf(_folder);
      currentIdx = folderIdx >= 0 ? folderIdx : 0;
    }
    final nextIdx = (currentIdx + delta).clamp(0, totalCount - 1);
    if (nextIdx < _sidebarFolders.length) {
      _selectDesktopFolder(_sidebarFolders[nextIdx]);
    } else if (nextIdx < _sidebarFolders.length + visibleCustom.length) {
      final entry = visibleCustom[nextIdx - _sidebarFolders.length];
      _selectCustomFolder(
        entry.account.id,
        entry.folder,
        ref.read(mailStoreProvider.notifier),
      );
    } else {
      _selectDesktopLabel(
        _sidebarLabels[
            nextIdx - _sidebarFolders.length - visibleCustom.length],
        toggleIfSame: false,
      );
    }
    return true;
  }

  bool _stepMessageColumn(
    MailStoreState store,
    MailStoreNotifier notifier,
    int delta, {
    bool extendSelection = false,
  }) {
    final filtered = _filteredMessages(store);
    if (filtered.isEmpty) return true;
    if (extendSelection) {
      final anchorId =
          _desktopSelectionAnchorId ?? _selectedMessageId ?? filtered.first.id;
      var anchorIdx = filtered.indexWhere((m) => m.id == anchorId);
      if (anchorIdx < 0) anchorIdx = 0;
      var currentIdx = _selectedMessageId != null
          ? filtered.indexWhere((m) => m.id == _selectedMessageId)
          : anchorIdx;
      if (currentIdx < 0) currentIdx = anchorIdx;
      final nextIdx = (currentIdx + delta).clamp(0, filtered.length - 1);
      final start = anchorIdx < nextIdx ? anchorIdx : nextIdx;
      final end = anchorIdx > nextIdx ? anchorIdx : nextIdx;
      setState(() {
        _activeNavColumn = _DesktopNavColumn.messages;
        _selectedMessageId = filtered[nextIdx].id;
        _desktopSelectionAnchorId = filtered[anchorIdx].id;
        _desktopSelectedIds
          ..clear()
          ..addAll(filtered.sublist(start, end + 1).map((m) => m.id));
      });
      _scrollSelectedMessageIntoView(nextIdx, delta: delta);
      return true;
    }
    var currentIdx = _selectedMessageId != null
        ? filtered.indexWhere((m) => m.id == _selectedMessageId)
        : 0;
    if (currentIdx < 0) currentIdx = 0;
    final nextIdx = (currentIdx + delta).clamp(0, filtered.length - 1);
    final target = filtered[nextIdx];
    final wasUnread = !target.isRead;
    if (target.id != _selectedMessageId || wasUnread) {
      setState(() {
        _activeNavColumn = _DesktopNavColumn.messages;
        _selectedMessageId = target.id;
        _desktopSelectedIds.clear();
        _desktopSelectionAnchorId = target.id;
        _pinnedInUnreadId = wasUnread ? target.id : null;
      });
      if (wasUnread) {
        notifier.markRead(target.id, true);
      }
      _maybeAutoRefetchAttachments(target, store, notifier);
      _scrollSelectedMessageIntoView(nextIdx, delta: delta);
    }
    return true;
  }

  bool _isEditingTextFocused() {
    final focusCtx = FocusManager.instance.primaryFocus?.context;
    if (focusCtx == null) return false;
    return focusCtx.widget is EditableText ||
        focusCtx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _handleGlobalKeyEvent(KeyEvent event) {
    final isDownOrRepeat = event is KeyDownEvent || event is KeyRepeatEvent;
    if (!isDownOrRepeat) return false;

    final isCtrlOrMeta = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final isAlt = HardwareKeyboard.instance.isAltPressed;
    final isShift = HardwareKeyboard.instance.isShiftPressed;

    // Ctrl+A (both EN and RU keyboard layouts via physicalKey) selects all
    // messages currently visible in the desktop message column.
    final isKeyA = event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.keyA ||
            event.physicalKey == PhysicalKeyboardKey.keyA);
    if (isKeyA && isCtrlOrMeta && !isAlt && !isShift) {
      if (!mounted || _section != _ShellSection.mail) return false;
      if (ModalRoute.of(context)?.isCurrent != true) return false;
      if (_isEditingTextFocused()) return false;
      final store = ref.read(mailStoreProvider);
      if (!store.initialized) return false;
      final wide = MediaQuery.of(context).size.width >= 960;
      if (!wide || _accountMenuOpen) return false;
      final filtered = _filteredMessages(store);
      if (filtered.isEmpty) return true;
      setState(() {
        _activeNavColumn = _DesktopNavColumn.messages;
        _desktopSelectedIds
          ..clear()
          ..addAll(filtered.map((m) => m.id));
        _desktopSelectionAnchorId = filtered.first.id;
        _selectedMessageId ??= filtered.first.id;
      });
      return true;
    }

    final isEscape =
        event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape;
    if (isEscape && _desktopSelectedIds.isNotEmpty) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return false;
      setState(() {
        _desktopSelectedIds.clear();
        _desktopSelectionAnchorId = null;
      });
      return true;
    }

    final isSpace =
        event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.space;
    final isDelete =
        event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.delete;
    final isStarKey = event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.keyS ||
            event.physicalKey == PhysicalKeyboardKey.keyS);
    final isArrowDown = event.logicalKey == LogicalKeyboardKey.arrowDown;
    final isArrowUp = event.logicalKey == LogicalKeyboardKey.arrowUp;
    final isArrowLeft = event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowLeft;
    final isArrowRight = event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowRight;

    if (!isSpace &&
        !isDelete &&
        !isStarKey &&
        !isArrowDown &&
        !isArrowUp &&
        !isArrowLeft &&
        !isArrowRight) {
      return false;
    }
    if (isCtrlOrMeta || isAlt) {
      return false;
    }
    if (!mounted || _section != _ShellSection.mail) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    if (_isEditingTextFocused()) return false;

    final store = ref.read(mailStoreProvider);
    if (!store.initialized) return false;
    final wide = MediaQuery.of(context).size.width >= 960;

    if (isSpace) {
      if (!wide ||
          _accountMenuOpen ||
          _activeNavColumn != _DesktopNavColumn.messages) {
        return false;
      }
      final filtered = _filteredMessages(store);
      if (filtered.isEmpty) return false;
      final targetId = (_selectedMessageId != null &&
              filtered.any((m) => m.id == _selectedMessageId))
          ? _selectedMessageId!
          : filtered.first.id;
      setState(() {
        if (_desktopSelectedIds.contains(targetId)) {
          _desktopSelectedIds.remove(targetId);
        } else {
          _desktopSelectedIds.add(targetId);
        }
        _desktopSelectionAnchorId = targetId;
        _selectedMessageId = targetId;
      });
      return true;
    }

    if (isDelete && wide && _desktopSelectedIds.isNotEmpty) {
      unawaited(
        _confirmBulkDelete(
          notifier: ref.read(mailStoreProvider.notifier),
          ids: Set<String>.from(_desktopSelectedIds),
          isRu: store.settings.lang == 'ru',
        ),
      );
      return true;
    }

    if (isArrowDown || isArrowUp || isArrowLeft || isArrowRight) {
      if (!wide || _accountMenuOpen) return false;
      final notifier = ref.read(mailStoreProvider.notifier);
      if (isArrowDown) {
        return _activeNavColumn == _DesktopNavColumn.folders
            ? (isShift ? false : _stepFolderColumn(store, 1))
            : _stepMessageColumn(store, notifier, 1, extendSelection: isShift);
      }
      if (isArrowUp) {
        return _activeNavColumn == _DesktopNavColumn.folders
            ? (isShift ? false : _stepFolderColumn(store, -1))
            : _stepMessageColumn(store, notifier, -1, extendSelection: isShift);
      }
      if (isShift) return false;
      if (isArrowLeft) {
        if (_activeNavColumn != _DesktopNavColumn.folders) {
          setState(() => _activeNavColumn = _DesktopNavColumn.folders);
        }
        return true;
      }
      if (isArrowRight) {
        if (_activeNavColumn != _DesktopNavColumn.messages) {
          setState(() => _activeNavColumn = _DesktopNavColumn.messages);
        }
        return true;
      }
    }

    if (!wide && !_mobileReadingOpen) return false;

    final filtered = _filteredMessages(store);
    MailMessage? activeMessage;
    if (_selectedMessageId != null) {
      activeMessage = store.messages
          .where((m) => m.id == _selectedMessageId)
          .firstOrNull;
    }
    if (wide && activeMessage == null && filtered.isNotEmpty) {
      activeMessage = filtered.first;
    }
    if (activeMessage == null) return false;

    if (isStarKey) {
      ref.read(mailStoreProvider.notifier).toggleStar(activeMessage.id);
      return true;
    }

    unawaited(
      _deleteActiveMessage(
        notifier: ref.read(mailStoreProvider.notifier),
        filtered: filtered,
        message: activeMessage,
        isRu: store.settings.lang == 'ru',
      ),
    );
    return true;
  }

  void _handleSystemBack(bool didPop, Object? _) {
    if (didPop || !mounted) return;
    final isRu = ref.read(mailStoreProvider).settings.lang == 'ru';

    if (_mobileSelectedIds.isNotEmpty) {
      setState(() => _mobileSelectedIds.clear());
      return;
    }
    if (_mobileReadingOpen) {
      setState(() {
        _mobileReadingOpen = false;
        _mobileReadingQueueIds = const [];
        _pinnedInUnreadId = null;
      });
      return;
    }
    if (_section != _ShellSection.mail) {
      setState(() => _section = _ShellSection.mail);
      return;
    }
    if (_mobileSearchOpen || _searchQuery.isNotEmpty) {
      _searchCtrl.clear();
      _searchFocus.unfocus();
      setState(() {
        _mobileSearchOpen = false;
        _searchQuery = '';
      });
      return;
    }
    if (_quickFilter != _QuickFilter.all) {
      setState(() => _quickFilter = _QuickFilter.all);
      return;
    }
    if (_selectedLabel != null) {
      setState(() {
        _selectedLabel = null;
        _pinnedInUnreadId = null;
      });
      return;
    }
    if (_selectedCustomFolder != null) {
      setState(() {
        _selectedCustomFolder = null;
        _pinnedInUnreadId = null;
      });
      return;
    }
    if (_folder != MailFolder.inbox) {
      setState(() {
        _folder = MailFolder.inbox;
        _pinnedInUnreadId = null;
      });
      return;
    }

    // Already at root Inbox: require second Back tap within 2s before exiting to launcher
    final now = DateTime.now();
    if (_lastBackPressAt == null ||
        now.difference(_lastBackPressAt!) > const Duration(seconds: 2)) {
      _lastBackPressAt = now;
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger != null) {
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 2),
            content: Text(
              isRu
                  ? 'Нажмите «Назад» ещё раз для выхода'
                  : 'Press Back again to exit',
            ),
          ),
        );
      }
      return;
    }
    unawaited(SystemNavigator.pop());
  }

  Future<void> _deleteActiveMessage({
    required MailStoreNotifier notifier,
    required List<MailMessage> filtered,
    required MailMessage message,
    required bool isRu,
  }) async {
    String? nextSelectionId;
    final idx = filtered.indexWhere((m) => m.id == message.id);
    if (idx >= 0) {
      if (idx + 1 < filtered.length) {
        nextSelectionId = filtered[idx + 1].id;
      } else if (idx - 1 >= 0) {
        nextSelectionId = filtered[idx - 1].id;
      }
    }

    final result = await notifier.deleteMessage(message.id);
    if (!mounted || result == null) return;

    setState(() {
      _selectedMessageId = nextSelectionId;
      if (_pinnedInUnreadId == message.id) {
        _pinnedInUnreadId = null;
      }
      _mobileReadingQueueIds =
          _mobileReadingQueueIds.where((id) => id != message.id).toList();
      if (nextSelectionId == null) {
        _mobileReadingOpen = false;
        _mobileReadingQueueIds = const [];
      }
    });

    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          persist: false,
          duration: const Duration(seconds: 4),
          content: Text(
            result.permanent
                ? (isRu
                    ? 'Письмо удалено навсегда'
                    : 'Email permanently deleted')
                : (isRu
                    ? 'Письмо перемещено в Корзину'
                    : 'Email moved to Trash'),
          ),
          action: result.permanent
              ? null
              : SnackBarAction(
                  label: isRu ? 'Отменить' : 'Undo',
                  onPressed: () {
                    notifier.moveToFolder(message.id, result.previousFolder);
                    if (mounted) {
                      setState(() => _selectedMessageId = message.id);
                    }
                  },
                ),
        ),
      );
    }
  }

  /// Opens Add Account dialog directly — all mailboxes are 100% free and unlimited.
  Future<void> _openAddAccountFlow() async {
    final store = ref.read(mailStoreProvider);

    final res = await showDialog<AddAccountResult>(
      context: context,
      builder: (_) => AddAccountDialog(
        isRu: store.settings.lang == 'ru',
        mailEngine: ref.read(mailStoreProvider.notifier).mailEngine,
      ),
    );
    if (res == null) return;

    final acc = await ref.read(mailStoreProvider.notifier).addAccount(
          name: res.name,
          email: res.email,
          providerId: res.providerId,
          colorHex: res.colorHex,
          badgeLabel: res.badgeLabel,
          authMethod: res.authMethod,
          imapHost: res.imapHost,
          imapPort: res.imapPort,
          imapUseSsl: res.imapUseSsl,
          smtpHost: res.smtpHost,
          smtpPort: res.smtpPort,
          smtpUseSsl: res.smtpUseSsl,
          username: res.username,
          plainPassword: res.plainPassword,
          accessToken: res.accessToken,
          refreshToken: res.refreshToken,
          tokenExpiresAtMs: res.tokenExpiresAtMs,
          oauthClientId: res.oauthClientId,
          plainOauthClientSecret: res.oauthClientSecret,
          signature: res.signature,
        );
    if (mounted) {
      setState(() {
        _section = _ShellSection.mail;
        _selectedAccountId = acc.id;
        _folder = MailFolder.inbox;
        _selectedLabel = null;
        _selectedCustomFolder = null;
        if (_quickFilter == _QuickFilter.unread) {
          _quickFilter = _QuickFilter.all;
        }
        _accountMenuOpen = false;
      });
    }
  }

  Future<void> _openCompose({
    String? accountId,
    String? to,
    String? subject,
    String? body,
    String? inReplyTo,
    String? threadId,
  }) async {
    final store = ref.read(mailStoreProvider);
    if (store.accounts.isEmpty) {
      await _openAddAccountFlow();
      return;
    }
    final draft = await showDialog<ComposeDraft>(
      context: context,
      builder: (_) => ComposeDialog(
        isRu: store.settings.lang == 'ru',
        accounts: store.accounts,
        initialAccountId: accountId ?? _selectedAccountId,
        initialTo: to,
        initialSubject: subject,
        initialBody: body,
        inReplyTo: inReplyTo,
        threadId: threadId,
        onAiTransform: (text, action) =>
            ref.read(mailStoreProvider.notifier).transformDraft(
                  text,
                  action: action,
                ),
      ),
    );
    if (draft != null) {
      ref.read(mailStoreProvider.notifier).scheduleSend(draft);
    }
  }

  String? _effectiveAccountId(MailStoreState store) {
    final id = _selectedAccountId;
    if (id == null) return null;
    return store.accounts.any((a) => a.id == id) ? id : null;
  }

  ({String accountId, String path})? _effectiveCustomFolder(
    MailStoreState store,
  ) {
    final sel = _selectedCustomFolder;
    if (sel == null) return null;
    return store.accounts.any((a) => a.id == sel.accountId) ? sel : null;
  }

  List<MailMessage> _filteredMessages(MailStoreState store) {
    final q = _searchQuery.trim().toLowerCase();
    final effectiveAccountId = _effectiveAccountId(store);
    final effectiveCustom = _effectiveCustomFolder(store);
    final matched = store.messages.where((m) {
      if (effectiveAccountId != null && m.accountId != effectiveAccountId) {
        return false;
      }
      if (effectiveCustom != null) {
        final sel = effectiveCustom;
        if (m.accountId != sel.accountId) return false;
        if (m.folder == MailFolder.trash || m.folder == MailFolder.spam) {
          return false;
        }
        final matchesServerLabel = m.serverLabels.contains(sel.path) ||
            (m.folder == MailFolder.custom && m.remoteFolder == sel.path);
        if (!matchesServerLabel) return false;
      } else if (store.aiEnabled && _selectedLabel != null) {
        if (m.folder == MailFolder.trash || m.folder == MailFolder.spam) {
          return false;
        }
        if (m.aiAnalysis?.category != _selectedLabel) return false;
      } else {
        if (_folder == MailFolder.starred) {
          if (!m.isStarred || m.folder == MailFolder.trash) return false;
        } else {
          if (m.folder != _folder) return false;
        }
      }

      // Quick filter chips (All / Unread / With attachments / Starred)
      switch (_quickFilter) {
        case _QuickFilter.all:
          break;
        case _QuickFilter.unread:
          if (m.isRead && m.id != _pinnedInUnreadId) return false;
          break;
        case _QuickFilter.attachments:
          if (m.attachments.isEmpty) return false;
          break;
        case _QuickFilter.starred:
          if (!m.isStarred) return false;
          break;
      }

      if (q.isNotEmpty) {
        final hay =
            '${m.subject} ${m.fromName} ${m.fromEmail} ${m.bodyText} ${m.attachments.map((a) => a.filename).join(' ')}'
                .toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    });
    return sortMailMessages(
      matched,
      store.settings.mailSortMode,
      pinnedInUnreadId: _pinnedInUnreadId,
    );
  }

  int _unreadForAccount(MailStoreState store, String? accountId) {
    return store.messages.where((m) {
      if (m.folder != MailFolder.inbox || m.isRead) return false;
      if (accountId != null && m.accountId != accountId) return false;
      return true;
    }).length;
  }

  int _badgeForFolder(MailStoreState store, MailFolder f) {
    final effectiveAccountId = _effectiveAccountId(store);
    return store.messages.where((m) {
      if (effectiveAccountId != null && m.accountId != effectiveAccountId) {
        return false;
      }
      if (f == MailFolder.inbox) {
        return m.folder == MailFolder.inbox && !m.isRead;
      }
      if (f == MailFolder.starred) {
        return m.isStarred && m.folder != MailFolder.trash;
      }
      if (f == MailFolder.drafts || f == MailFolder.snoozed) {
        return m.folder == f;
      }
      return m.folder == f && !m.isRead;
    }).length;
  }

  String _formatShortTime(int ms, bool isRu) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      return '${two(dt.hour)}:${two(dt.minute)}';
    }
    final yesterday = now.subtract(const Duration(days: 1));
    if (dt.year == yesterday.year &&
        dt.month == yesterday.month &&
        dt.day == yesterday.day) {
      return isRu ? 'Вчера' : 'Yesterday';
    }
    return '${two(dt.day)}.${two(dt.month)}';
  }

  void _syncStatusBannerTimer(MailStoreState store) {
    final msg = store.statusMessage;
    final sec = store.settings.bannerAutoDismissSeconds;
    if (msg == null || sec <= 0) {
      _statusBannerTimer?.cancel();
      _statusBannerTimer = null;
      _scheduledBannerMsg = null;
      _scheduledBannerSec = null;
      return;
    }
    if (_scheduledBannerMsg == msg &&
        _scheduledBannerSec == sec &&
        (_statusBannerTimer?.isActive ?? false)) {
      return;
    }
    _statusBannerTimer?.cancel();
    _scheduledBannerMsg = msg;
    _scheduledBannerSec = sec;
    _statusBannerTimer = Timer(Duration(seconds: sec), () {
      _statusBannerTimer = null;
      _scheduledBannerMsg = null;
      _scheduledBannerSec = null;
      if (!mounted) return;
      if (ref.read(mailStoreProvider).statusMessage == msg) {
        ref.read(mailStoreProvider.notifier).clearStatusBanner();
      }
    });
  }

  Future<void> _syncActiveScope(MailStoreNotifier notifier) {
    final customSel = _selectedCustomFolder;
    if (customSel != null) {
      return notifier.syncCustomFolder(customSel.accountId, customSel.path);
    }
    final accId = _selectedAccountId;
    if (accId != null) {
      return notifier.syncAccount(accId);
    }
    return notifier.syncAllAccounts();
  }

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    ref.listen<MailStoreState>(
      mailStoreProvider,
      (_, next) {
        _syncStatusBannerTimer(next);
        final staleAcc = _selectedAccountId != null &&
            !next.accounts.any((a) => a.id == _selectedAccountId);
        final staleCustom = _selectedCustomFolder != null &&
            !next.accounts.any((a) => a.id == _selectedCustomFolder!.accountId);
        if ((staleAcc || staleCustom) && mounted) {
          setState(() {
            if (staleAcc) _selectedAccountId = null;
            if (staleCustom) _selectedCustomFolder = null;
            _selectedMessageId = null;
            _mobileReadingOpen = false;
            _mobileReadingQueueIds = const [];
          });
        }
      },
    );
    final store = ref.watch(mailStoreProvider);
    final notifier = ref.read(mailStoreProvider.notifier);
    if (store.initialized && !_notifiedAppReady) {
      _notifiedAppReady = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(PlatformBridge.notifyAppReady());
      });
    }
    final isRu = store.settings.lang == 'ru';
    final isDark = store.settings.isDarkTheme;
    final s = AppStrings(isRu);
    final wide = MediaQuery.of(context).size.width >= 960;
    final isWindowsDesktop =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

    final filtered = _filteredMessages(store);
    MailMessage? activeMessage;
    if (_selectedMessageId != null) {
      activeMessage = store.messages
          .where((m) => m.id == _selectedMessageId)
          .firstOrNull;
    }
    if (wide && activeMessage == null && filtered.isNotEmpty) {
      activeMessage = filtered.first;
    }
    final activeMsgAccount = activeMessage == null
        ? null
        : store.accounts
            .where((a) => a.id == activeMessage!.accountId)
            .firstOrNull;
    final activeScopeAccount = _selectedAccountId == null
        ? null
        : store.accounts
            .where((a) => a.id == _selectedAccountId)
            .firstOrNull;
    final activeCustomEntry = _findSelectedCustomFolder(store);
    final isSyncingScope =
        store.isSyncing || store.syncingCustomFolderKeys.isNotEmpty;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _handleSystemBack,
      child: Container(
        decoration: BoxDecoration(
          color: isWindowsDesktop
              ? pal.windowBg
              : (isDark ? const Color(0xFF202020) : const Color(0xFFF3F3F3)),
          border: isWindowsDesktop ? Border.all(color: pal.border) : null,
        ),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: SafeArea(
            child: Stack(
              children: [
                Column(
                  children: [
                    if (isWindowsDesktop)
                      FramelessTitleBar(
                        version: kAppVersion,
                        isRu: isRu,
                        isDark: isDark,
                        isSyncing: isSyncingScope,
                        syncScopeLabel: activeCustomEntry?.folder.name ??
                            activeScopeAccount?.name,
                        onToggleSidebar: wide
                            ? () => setState(() {
                                  _sidebarCollapsed = !_sidebarCollapsed;
                                  if (_sidebarCollapsed) {
                                    _accountMenuOpen = false;
                                  }
                                })
                            : null,
                        onToggleTheme: notifier.toggleTheme,
                        onToggleLang: () => notifier.setLang(isRu ? 'en' : 'ru'),
                        onSync: () => _syncActiveScope(notifier),
                      ),

                    // Status / Error toast strip
                    if (store.errorMessage != null ||
                        store.statusMessage != null)
                      Container(
                        key: const Key('status_banner_strip'),
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: (store.errorMessage != null
                                  ? pal.rose
                                  : pal.emerald)
                              .withValues(alpha: 0.14),
                          border:
                              Border(bottom: BorderSide(color: pal.hairline)),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              store.errorMessage != null
                                  ? Icons.error_outline_rounded
                                  : Icons.check_circle_outline_rounded,
                              size: 15,
                              color: store.errorMessage != null
                                  ? pal.rose
                                  : pal.emerald,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                store.errorMessage ?? store.statusMessage ?? '',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: pal.textPrimary,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed: notifier.clearBanner,
                              icon: Icon(
                                Icons.close_rounded,
                                size: 15,
                                color: pal.textMeta,
                              ),
                            ),
                          ],
                        ),
                      ),

                    // Main 3-Column Workspace (Desktop) or Fluent Mobile View
                    Expanded(
                      child: !store.initialized
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Image.asset(
                                    'assets/app_icon.png',
                                    width: 96,
                                    height: 96,
                                  ),
                                  const SizedBox(height: 18),
                                  SizedBox(
                                    width: 24,
                                    height: 24,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.2,
                                      color: pal.accent,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : wide
                              ? _buildDesktopWorkspace(
                                  store: store,
                                  notifier: notifier,
                                  s: s,
                                  isRu: isRu,
                                  pal: pal,
                                  filtered: filtered,
                                  activeMessage: activeMessage,
                                  activeMsgAccount: activeMsgAccount,
                                )
                              : _buildMobileBody(
                                  store: store,
                                  notifier: notifier,
                                  s: s,
                                  isRu: isRu,
                                  isDark: isDark,
                                  pal: pal,
                                  filtered: filtered,
                                  activeMessage: activeMessage,
                                  activeMsgAccount: activeMsgAccount,
                                ),
                    ),
                  ],
                ),

                // Floating Undo Send Toast
                if (store.pendingSend != null)
                  Positioned(
                    right: 18,
                    bottom: wide ? 18 : 68,
                    child: _buildUndoSendBanner(
                      store.pendingSend!,
                      notifier,
                      s,
                      isRu,
                      pal,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopWorkspace({
    required MailStoreState store,
    required MailStoreNotifier notifier,
    required AppStrings s,
    required bool isRu,
    required MailPalette pal,
    required List<MailMessage> filtered,
    required MailMessage? activeMessage,
    required MailAccount? activeMsgAccount,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final totalW = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 1200.0;
        final maxSidebar = (totalW * 0.30).clamp(220.0, 380.0);
        final effectiveSidebarWidth =
            (_dragSidebarWidth ?? store.settings.sidebarWidth)
                .clamp(170.0, maxSidebar);
        final usedSidebarW = _sidebarCollapsed ? 66.0 : effectiveSidebarWidth;
        final maxList = (totalW - usedSidebarW - 340.0).clamp(260.0, 640.0);
        final effectiveListWidth =
            (_dragMessageListWidth ?? store.settings.messageListWidth)
                .clamp(260.0, maxList);
        final effectiveQrHeight =
            (_dragQuickReplyHeight ?? store.settings.quickReplyHeight)
                .clamp(122.0, 440.0);
        final dragHint = isRu
            ? 'Потяните для изменения размера · двойной клик — сброс'
            : 'Drag to resize · double-click to reset';

        return Row(
          children: [
            // 1. Collapsible & Resizable Left Navigation Sidebar
            _buildLeftSidebar(
              store,
              s,
              isRu,
              pal,
              width: effectiveSidebarWidth,
              isResizing: _dragSidebarWidth != null,
            ),
            if (!_sidebarCollapsed)
              PaneSplitter(
                key: const Key('splitter_sidebar'),
                axis: Axis.vertical,
                tooltip: dragHint,
                onDelta: (dx) => setState(() {
                  _dragSidebarWidth =
                      ((_dragSidebarWidth ?? effectiveSidebarWidth) + dx)
                          .clamp(170.0, maxSidebar);
                }),
                onDragEnd: () {
                  final w = _dragSidebarWidth;
                  if (w != null) {
                    setState(() => _dragSidebarWidth = null);
                    notifier.updateSettings(
                      store.settings.copyWith(sidebarWidth: w),
                    );
                  }
                },
                onDoubleTap: () {
                  setState(() => _dragSidebarWidth = null);
                  notifier.updateSettings(
                    store.settings.copyWith(sidebarWidth: kDefaultSidebarWidth),
                  );
                },
              ),

            // 2 & 3. Middle Email List + Reading Pane (or Full Settings / Attachments view)
            Expanded(
              child: switch (_section) {
                _ShellSection.attachments => AttachmentsScreen(
                    isRu: isRu,
                    messages: store.messages,
                    accounts: store.accounts,
                    onOpenMessage: (id) => setState(() {
                      _activeNavColumn = _DesktopNavColumn.messages;
                      _selectedMessageId = id;
                      _section = _ShellSection.mail;
                    }),
                  ),
                _ShellSection.cleanup => SafeCleanupScreen(
                    isRu: isRu,
                    initialAccountId: _selectedAccountId,
                    onOpenMessage: (id) => setState(() {
                      _activeNavColumn = _DesktopNavColumn.messages;
                      _selectedMessageId = id;
                      _section = _ShellSection.mail;
                    }),
                  ),
                _ShellSection.settings => SettingsScreen(
                    onAddAccount: _openAddAccountFlow,
                  ),
                _ShellSection.mail => Row(
                    children: [
                      SizedBox(
                        width: effectiveListWidth,
                        child: _buildMessageListPane(
                          store: store,
                          notifier: notifier,
                          s: s,
                          isRu: isRu,
                          pal: pal,
                          filtered: filtered,
                          activeMessageId: activeMessage?.id,
                          isWide: true,
                        ),
                      ),
                      PaneSplitter(
                        key: const Key('splitter_message_list'),
                        axis: Axis.vertical,
                        tooltip: dragHint,
                        onDelta: (dx) => setState(() {
                          _dragMessageListWidth =
                              ((_dragMessageListWidth ?? effectiveListWidth) +
                                      dx)
                                  .clamp(260.0, maxList);
                        }),
                        onDragEnd: () {
                          final w = _dragMessageListWidth;
                          if (w != null) {
                            setState(() => _dragMessageListWidth = null);
                            notifier.updateSettings(
                              store.settings.copyWith(messageListWidth: w),
                            );
                          }
                        },
                        onDoubleTap: () {
                          setState(() => _dragMessageListWidth = null);
                          notifier.updateSettings(
                            store.settings.copyWith(
                              messageListWidth: kDefaultMessageListWidth,
                            ),
                          );
                        },
                      ),
                      Expanded(
                        child: _buildReadingPaneWidget(
                          store: store,
                          notifier: notifier,
                          isRu: isRu,
                          filtered: filtered,
                          message: activeMessage,
                          account: activeMsgAccount,
                          quickReplyHeight: effectiveQrHeight,
                          onQuickReplyResizeDelta: (dy) => setState(() {
                            _dragQuickReplyHeight =
                                ((_dragQuickReplyHeight ??
                                            effectiveQrHeight) -
                                        dy)
                                    .clamp(122.0, 440.0);
                          }),
                          onQuickReplyResizeEnd: () {
                            final h = _dragQuickReplyHeight;
                            if (h != null) {
                              setState(() => _dragQuickReplyHeight = null);
                              notifier.updateSettings(
                                store.settings.copyWith(quickReplyHeight: h),
                              );
                            }
                          },
                          onQuickReplyResetHeight: () {
                            setState(() => _dragQuickReplyHeight = null);
                            notifier.updateSettings(
                              store.settings.copyWith(
                                quickReplyHeight: kDefaultQuickReplyHeight,
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
              },
            ),
          ],
        );
      },
    );
  }

  Widget _buildLeftSidebar(
    MailStoreState store,
    AppStrings s,
    bool isRu,
    MailPalette pal, {
    required double width,
    bool isResizing = false,
  }) {
    final activeAcc = _selectedAccountId == null
        ? null
        : store.accounts
            .where((a) => a.id == _selectedAccountId)
            .firstOrNull;
    final hasLocalLlm = store.hasActiveLlm;
    final activeLlmName = store.activeLlmDisplayName;
    final collapsed = _sidebarCollapsed;
    final customEntries = _visibleCustomFolders(store);
    final multiAccountScope =
        _selectedAccountId == null && store.accounts.length > 1;
    final isRefreshingLabels = _selectedAccountId != null
        ? store.refreshingCustomFoldersAccountIds.contains(_selectedAccountId)
        : store.refreshingCustomFoldersAccountIds.isNotEmpty;
    final visibleCustomEntries = _customFoldersExpanded
        ? customEntries
        : customEntries.take(8).toList();

    return AnimatedContainer(
      duration: isResizing ? Duration.zero : const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      width: collapsed ? 66 : width,
      decoration: BoxDecoration(
        color: pal.sidebarBg,
        border:
            collapsed ? Border(right: BorderSide(color: pal.hairline)) : null,
      ),
      padding: EdgeInsets.fromLTRB(collapsed ? 8 : 10, 10, collapsed ? 8 : 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Primary Compose CTA (Win11 Fluent Blue / Sky Blue)
          Tooltip(
            message: s.compose,
            child: SizedBox(
              height: 40,
              child: FilledButton(
                onPressed: () => _openCompose(),
                style: FilledButton.styleFrom(
                  backgroundColor: pal.accent,
                  foregroundColor: pal.onAccent,
                  padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  elevation: 0,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.edit_outlined, size: 17),
                    if (!collapsed) ...[
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          s.compose,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),

          // Account Switcher (exact prototype dropdown!)
          _buildAccountSwitcher(store, activeAcc, s, isRu, pal, collapsed),
          const SizedBox(height: 10),

          // Scrollable Folders + Labels + Tools
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                if (!collapsed)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 4, 10, 5),
                    child: Text(
                      isRu ? 'ПАПКИ' : 'FOLDERS',
                      style: TextStyle(
                        color: pal.textMuted,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                for (final f in _sidebarFolders)
                  _SidebarNavRow(
                    icon: _folderIcon(f),
                    label: s.folderLabel(f),
                    badgeCount: _badgeForFolder(store, f),
                    active: _section == _ShellSection.mail &&
                        _selectedCustomFolder == null &&
                        _selectedLabel == null &&
                        _folder == f,
                    collapsed: collapsed,
                    onTap: () => _selectDesktopFolder(f),
                  ),

                if (customEntries.isNotEmpty || store.realAccountCount > 0) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Divider(height: 1, color: pal.hairline),
                  ),
                  if (!collapsed)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 2, 6, 5),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              isRu ? 'ЯРЛЫКИ ПОЧТЫ' : 'MAIL LABELS',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: pal.textMuted,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.8,
                              ),
                            ),
                          ),
                          if (store.realAccountCount > 0) ...[
                            Tooltip(
                              message: isRu
                                  ? 'Обновить ярлыки с сервера'
                                  : 'Refresh labels from server',
                              child: InkWell(
                                key: const Key('sidebar_refresh_labels_btn'),
                                borderRadius: BorderRadius.circular(5),
                                onTap: isRefreshingLabels
                                    ? null
                                    : () => ref
                                        .read(mailStoreProvider.notifier)
                                        .refreshCustomFolders(
                                          accountId: _selectedAccountId,
                                        ),
                                child: Padding(
                                  padding: const EdgeInsets.all(3),
                                  child: isRefreshingLabels
                                      ? SizedBox(
                                          width: 13.5,
                                          height: 13.5,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 1.7,
                                            color: pal.accent,
                                          ),
                                        )
                                      : Icon(
                                          Icons.refresh_rounded,
                                          size: 13.5,
                                          color: pal.textMeta,
                                        ),
                                ),
                              ),
                            ),
                            Tooltip(
                              message:
                                  isRu ? 'Создать ярлык' : 'Create new label',
                              child: InkWell(
                                key: const Key('sidebar_create_label_btn'),
                                borderRadius: BorderRadius.circular(5),
                                onTap: () => _promptCreateCustomLabel(
                                  store,
                                  ref.read(mailStoreProvider.notifier),
                                  isRu: isRu,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(3),
                                  child: Icon(
                                    Icons.add_rounded,
                                    size: 14.5,
                                    color: pal.accent,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  if (customEntries.isEmpty && !collapsed)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
                      child: isRefreshingLabels
                          ? Row(
                              key: const Key('sidebar_labels_loading'),
                              children: [
                                SizedBox(
                                  width: 12,
                                  height: 12,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.6,
                                    color: pal.accent,
                                  ),
                                ),
                                const SizedBox(width: 7),
                                Expanded(
                                  child: Text(
                                    isRu
                                        ? 'Загружаем ярлыки…'
                                        : 'Loading labels…',
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: pal.textMeta,
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : Tooltip(
                              message: isRu
                                  ? 'Ярлыки загружаются с сервера автоматически. В Gmail проверьте «Показать в IMAP».'
                                  : 'Labels load automatically from server. In Gmail check "Show in IMAP".',
                              child: Text(
                                isRu
                                    ? 'На сервере нет ярлыков'
                                    : 'No server labels',
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: pal.textMuted,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                    ),
                  ...() {
                    final localCustomCounts = <String, int>{};
                    for (final m in store.messages) {
                      if (m.folder == MailFolder.trash ||
                          m.folder == MailFolder.spam) {
                        continue;
                      }
                      final matchedPaths = <String>{
                        ...m.serverLabels,
                        if (m.folder == MailFolder.custom &&
                            m.remoteFolder.isNotEmpty)
                          m.remoteFolder,
                      };
                      for (final path in matchedPaths) {
                        final k =
                            MailStoreState.customFolderKey(m.accountId, path);
                        localCustomCounts[k] = (localCustomCounts[k] ?? 0) + 1;
                      }
                    }
                    return <Widget>[
                      for (final entry in visibleCustomEntries)
                        () {
                          final localCnt = localCustomCounts[
                                  MailStoreState.customFolderKey(
                                entry.account.id,
                                entry.folder.path,
                              )] ??
                              0;
                          final effectiveTotal = entry.folder.totalCount > 0
                              ? entry.folder.totalCount
                              : localCnt;
                          final unreadCnt = entry.folder.unreadCount;
                          final tooltipMsg = unreadCnt > 0
                              ? (isRu
                                  ? 'Непрочитанных: $unreadCnt · Всего писем: $effectiveTotal'
                                  : 'Unread: $unreadCnt · Total: $effectiveTotal')
                              : (isRu
                                  ? 'Всего писем в ярлыке: $effectiveTotal'
                                  : 'Total messages in label: $effectiveTotal');
                          return _SidebarNavRow(
                            icon: Icons.label_outline_rounded,
                            label: entry.folder.name,
                            badgeCount: unreadCnt,
                            totalCount: effectiveTotal,
                            countTooltip: effectiveTotal > 0 ? tooltipMsg : null,
                            accountBadgeColor: multiAccountScope
                                ? parseAccountColor(entry.account.colorHex)
                                : null,
                            accountBadgeInitials: multiAccountScope
                                ? accountBadgeText(
                                    entry.account.name,
                                    entry.account.email,
                                    badgeLabel: entry.account.badgeLabel,
                                  )
                                : null,
                            accountBadgeTooltip: multiAccountScope
                                ? '${entry.account.name} (${entry.account.email})'
                                : null,
                            active: _section == _ShellSection.mail &&
                                _selectedCustomFolder?.accountId ==
                                    entry.account.id &&
                                _selectedCustomFolder?.path ==
                                    entry.folder.path,
                            collapsed: collapsed,
                            onTap: () => _selectCustomFolder(
                              entry.account.id,
                              entry.folder,
                              ref.read(mailStoreProvider.notifier),
                            ),
                          );
                        }(),
                    ];
                  }(),
                  if (!collapsed && customEntries.length > 8)
                    InkWell(
                      key: const Key('expand_custom_labels_btn'),
                      canRequestFocus: false,
                      onTap: () => setState(
                        () => _customFoldersExpanded = !_customFoldersExpanded,
                      ),
                      borderRadius: BorderRadius.circular(7),
                      hoverColor: pal.hoverBg,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _customFoldersExpanded
                                  ? Icons.expand_less_rounded
                                  : Icons.expand_more_rounded,
                              size: 16,
                              color: pal.textMeta,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _customFoldersExpanded
                                  ? (isRu ? 'Свернуть' : 'Collapse')
                                  : (isRu
                                      ? 'Ещё (${customEntries.length - 8})'
                                      : 'More (${customEntries.length - 8})'),
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: pal.textMeta,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],

                if (store.aiEnabled) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Divider(height: 1, color: pal.hairline),
                  ),
                  if (!collapsed)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 2, 10, 5),
                      child: Row(
                        children: [
                          Text(
                            isRu ? 'МЕТКИ' : 'LABELS',
                            style: TextStyle(
                              color: pal.textMuted,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.8,
                            ),
                          ),
                          const Spacer(),
                          if (_selectedLabel != null)
                            InkWell(
                              onTap: () => setState(() {
                                _selectedLabel = null;
                                _pinnedInUnreadId = null;
                              }),
                              child: Text(
                                isRu ? 'Сбросить' : 'Reset',
                                style: TextStyle(
                                  color: pal.accent,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  for (final cat in _sidebarLabels)
                    _SidebarLabelRow(
                      color: smartCategoryColor(cat),
                      label: s.categoryLabel(cat),
                      active: _section == _ShellSection.mail &&
                          _selectedLabel == cat,
                      collapsed: collapsed,
                      onTap: () => _selectDesktopLabel(cat, toggleIfSame: true),
                    ),
                ],

                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Divider(height: 1, color: pal.hairline),
                ),
                _SidebarNavRow(
                  icon: Icons.attach_file_rounded,
                  label: s.attachmentsTab,
                  badgeCount: 0,
                  active: _section == _ShellSection.attachments,
                  collapsed: collapsed,
                  onTap: () => setState(() {
                    _section = _ShellSection.attachments;
                    _accountMenuOpen = false;
                  }),
                ),
                _SidebarNavRow(
                  key: const Key('sidebar_cleanup_btn'),
                  icon: Icons.cleaning_services_rounded,
                  iconColorOverride: pal.emerald,
                  label: s.cleanupTab,
                  badgeCount: 0,
                  active: _section == _ShellSection.cleanup,
                  collapsed: collapsed,
                  onTap: () => setState(() {
                    _section = _ShellSection.cleanup;
                    _accountMenuOpen = false;
                  }),
                ),
                _SidebarNavRow(
                  icon: Icons.settings_outlined,
                  label: s.settingsTab,
                  badgeCount: 0,
                  active: _section == _ShellSection.settings,
                  collapsed: collapsed,
                  onTap: () => setState(() {
                    _section = _ShellSection.settings;
                    _accountMenuOpen = false;
                  }),
                ),
              ],
            ),
          ),

          // Sidebar Footer (AI status + TLS/DPAPI Security line — matches prototype footer)
          if (!collapsed) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.fromLTRB(8, 10, 8, 2),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: pal.hairline)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    onTap: () => setState(() => _section = _ShellSection.settings),
                    borderRadius: BorderRadius.circular(6),
                    hoverColor: pal.hoverBg,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          Icon(
                            Icons.auto_awesome_rounded,
                            size: 13.5,
                            color: !store.aiEnabled
                                ? pal.textMuted
                                : (hasLocalLlm ? pal.emerald : pal.violet),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              !store.aiEnabled
                                  ? (isRu ? 'ИИ выключен' : 'AI Disabled')
                                  : (hasLocalLlm
                                      ? '${activeLlmName ?? 'LLM'}${store.gpuStatus.active ? ' · ${store.gpuStatus.backendName}' : ''}'
                                      : (isRu ? 'ИИ: быстрый NLP' : 'AI: Fast NLP')),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: pal.textBody,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          isRu
                              ? 'Шифрование TLS / DPAPI'
                              : 'TLS / DPAPI Encryption',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: pal.textMuted, fontSize: 10),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        isRu ? 'Защищено' : 'Protected',
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          color: pal.emerald,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAccountSwitcher(
    MailStoreState store,
    MailAccount? activeAcc,
    AppStrings s,
    bool isRu,
    MailPalette pal,
    bool collapsed,
  ) {
    final title = activeAcc?.name ?? s.allAccounts;
    final subtitle = activeAcc?.email ??
        (isRu
            ? '${store.accounts.length} активн. ящ.'
            : '${store.accounts.length} active mailboxes');
    final avatarGrad = activeAcc != null
        ? [parseAccountColor(activeAcc.colorHex), pal.accent]
        : [const Color(0xFF0078D4), const Color(0xFF60CDFF)];
    final initials = activeAcc != null
        ? accountBadgeText(
            activeAcc.name,
            activeAcc.email,
            badgeLabel: activeAcc.badgeLabel,
          )
        : (isRu ? 'ВС' : 'ALL');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () {
            if (collapsed) {
              setState(() {
                _sidebarCollapsed = false;
                _accountMenuOpen = true;
              });
            } else {
              setState(() => _accountMenuOpen = !_accountMenuOpen);
            }
          },
          borderRadius: BorderRadius.circular(8),
          hoverColor: pal.hoverBg,
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: collapsed ? 0 : 8,
              vertical: 7,
            ),
            decoration: BoxDecoration(
              color: _accountMenuOpen ? pal.hoverBg : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: _accountMenuOpen ? pal.border : Colors.transparent,
              ),
            ),
            child: Row(
              mainAxisAlignment: collapsed
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.start,
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.bottomLeft,
                      end: Alignment.topRight,
                      colors: avatarGrad,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    initials,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (!collapsed) ...[
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: pal.textTitle,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: pal.textMeta,
                            fontSize: 10.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.unfold_more_rounded,
                    size: 16,
                    color: pal.textMeta,
                  ),
                ],
              ],
            ),
          ),
        ),
        if (_accountMenuOpen && !collapsed) ...[
          const SizedBox(height: 5),
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: pal.cardElevated,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: pal.border),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: pal.isDark ? 0.35 : 0.1),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Column(
              children: [
                _AccountDropdownRow(
                  initials: isRu ? 'ВС' : 'ALL',
                  gradient: const [Color(0xFF0078D4), Color(0xFF60CDFF)],
                  title: s.allAccounts,
                  subtitle: isRu
                      ? 'Единый ящик (${store.accounts.length})'
                      : 'Unified Inbox (${store.accounts.length})',
                  selected: _selectedAccountId == null,
                  unreadCount: _unreadForAccount(store, null),
                  onTap: () => setState(() {
                    _section = _ShellSection.mail;
                    _selectedAccountId = null;
                    _selectedCustomFolder = null;
                    if (_quickFilter == _QuickFilter.unread) {
                      _quickFilter = _QuickFilter.all;
                    }
                    _accountMenuOpen = false;
                    _pinnedInUnreadId = null;
                    _desktopSelectedIds.clear();
                    _desktopSelectionAnchorId = null;
                  }),
                ),
                for (final acc in store.accounts)
                  _AccountDropdownRow(
                    initials: accountBadgeText(
                      acc.name,
                      acc.email,
                      badgeLabel: acc.badgeLabel,
                    ),
                    gradient: [
                      parseAccountColor(acc.colorHex),
                      parseAccountColor(acc.colorHex).withValues(alpha: 0.72),
                    ],
                    title: acc.name,
                    subtitle: acc.email,
                    selected: _selectedAccountId == acc.id,
                    unreadCount: _unreadForAccount(store, acc.id),
                    hasError: acc.syncError != null,
                    onTap: () {
                      setState(() {
                        _section = _ShellSection.mail;
                        _selectedAccountId = acc.id;
                        _selectedCustomFolder = null;
                        if (_quickFilter == _QuickFilter.unread) {
                          _quickFilter = _QuickFilter.all;
                        }
                        _accountMenuOpen = false;
                        _pinnedInUnreadId = null;
                        _desktopSelectedIds.clear();
                        _desktopSelectionAnchorId = null;
                      });
                      ref
                          .read(mailStoreProvider.notifier)
                          .ensureAccountReadyOnSelect(acc.id);
                    },
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Divider(height: 1, color: pal.hairline),
                ),
                InkWell(
                  onTap: () {
                    setState(() => _accountMenuOpen = false);
                    _openAddAccountFlow();
                  },
                  borderRadius: BorderRadius.circular(7),
                  hoverColor: pal.hoverBg,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 7,
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.add_rounded, size: 16, color: pal.accent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            s.addAccount,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: pal.accent,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildMessageListPane({
    required MailStoreState store,
    required MailStoreNotifier notifier,
    required AppStrings s,
    required bool isRu,
    required MailPalette pal,
    required List<MailMessage> filtered,
    required String? activeMessageId,
    required bool isWide,
  }) {
    final activeCustomEntry = _findSelectedCustomFolder(store);
    final isSyncingActiveCustom = activeCustomEntry != null &&
        store.syncingCustomFolderKeys.contains(
          MailStoreState.customFolderKey(
            activeCustomEntry.account.id,
            activeCustomEntry.folder.path,
          ),
        );
    final isListSyncing = (_selectedAccountId == null
            ? store.isSyncing
            : store.syncingAccountIds.contains(_selectedAccountId)) ||
        isSyncingActiveCustom;
    final scopeAccountId = _selectedCustomFolder?.accountId ?? _selectedAccountId;
    final activeLoadJob = store.loadOlderJobFor(scopeAccountId);
    final isLoadingHere = activeLoadJob != null;
    final headerTitle = activeCustomEntry != null
        ? activeCustomEntry.folder.name
        : (store.aiEnabled && _selectedLabel != null)
            ? '${isRu ? 'Метка' : 'Label'}: ${s.categoryLabel(_selectedLabel!)}'
            : s.folderLabel(_folder);

    return Container(
      color: pal.listPaneBg,
      child: Column(
        children: [
          // Header: Folder title + total badge + Mark All Read + Inline Sort Dropdown + Search + Filter Chips
          Container(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: pal.hairline)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              headerTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: pal.textTitle,
                                fontSize: 15.5,
                                fontWeight: FontWeight.w600,
                                letterSpacing: -0.2,
                              ),
                            ),
                          ),
                          const SizedBox(width: 7),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: pal.chipBg,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '${filtered.length}',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                color: pal.textBody,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Tooltip(
                      message: _selectedCustomFolder != null
                          ? (isRu
                              ? 'Синхронизировать выбранный ярлык'
                              : 'Sync selected label')
                          : _selectedAccountId != null
                              ? (isRu
                                  ? 'Синхронизировать выбранный ящик'
                                  : 'Sync selected mailbox')
                              : (isRu
                                  ? 'Синхронизировать все ящики'
                                  : 'Sync all mailboxes'),
                      child: InkWell(
                        key: const Key('list_header_sync_btn'),
                        onTap: isListSyncing
                            ? null
                            : () => _syncActiveScope(notifier),
                        borderRadius: BorderRadius.circular(6),
                        hoverColor: pal.hoverBg,
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: isListSyncing
                              ? SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: pal.accent,
                                  ),
                                )
                              : Icon(
                                  Icons.sync_rounded,
                                  size: 16,
                                  color: pal.accent,
                                ),
                        ),
                      ),
                    ),
                    // Mark all read button (exact prototype icon!)
                    Tooltip(
                      message: isRu
                          ? 'Отметить все как прочитанные'
                          : 'Mark all as read',
                      child: InkWell(
                        onTap: () => notifier.markAllReadInFolder(
                          accountId: _selectedAccountId,
                          folder: _folder,
                        ),
                        borderRadius: BorderRadius.circular(6),
                        hoverColor: pal.hoverBg,
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(
                            Icons.drafts_outlined,
                            size: 16,
                            color: pal.textMeta,
                          ),
                        ),
                      ),
                    ),
                    if (store.realAccountCount > 0)
                      PopupMenuButton<String>(
                        key: const Key('list_header_load_history_btn'),
                        tooltip: isRu
                            ? 'Загрузить историю писем с сервера'
                            : 'Load full email history from server',
                        onSelected: (choice) {
                          final customSel = _selectedCustomFolder;
                          final targetAccountId =
                              customSel?.accountId ?? _selectedAccountId;
                          final targetFolder = customSel != null
                              ? MailFolder.custom
                              : _folder;
                          if (choice == 'stop') {
                            notifier.cancelLoadOlder(accountId: scopeAccountId);
                          } else if (choice == 'all_mailbox') {
                            unawaited(
                              notifier.loadAllMailboxHistory(
                                accountId: targetAccountId,
                                forceRecheck: store.isFullMailboxHistoryComplete(
                                  accountId: targetAccountId,
                                ),
                              ),
                            );
                          } else if (choice == 'all_folder') {
                            unawaited(
                              notifier.loadAllOlderMessages(
                                accountId: targetAccountId,
                                folder: targetFolder,
                                customFolderPath: customSel?.path,
                              ),
                            );
                          } else if (choice == '100') {
                            unawaited(
                              notifier.loadOlderMessages(
                                accountId: targetAccountId,
                                folder: targetFolder,
                                customFolderPath: customSel?.path,
                                count: 100,
                              ),
                            );
                          }
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem<String>(
                            value: 'all_mailbox',
                            enabled: !isLoadingHere,
                            child: Row(
                              children: [
                                Icon(
                                  Icons.cloud_download_outlined,
                                  size: 16,
                                  color: pal.emerald,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  isRu
                                      ? 'Скачать всю почту (все папки и ярлыки)'
                                      : 'Download all mail (all folders & labels)',
                                  maxLines: 1,
                                  softWrap: false,
                                ),
                              ],
                            ),
                          ),
                          PopupMenuItem<String>(
                            value: 'all_folder',
                            enabled: !isLoadingHere,
                            child: Row(
                              children: [
                                Icon(
                                  Icons.folder_copy_outlined,
                                  size: 16,
                                  color: pal.accent,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  isRu
                                      ? 'Всю историю текущей папки'
                                      : 'Full history of current folder',
                                  maxLines: 1,
                                  softWrap: false,
                                ),
                              ],
                            ),
                          ),
                          PopupMenuItem<String>(
                            value: '100',
                            enabled: !isLoadingHere,
                            child: Row(
                              children: [
                                Icon(
                                  Icons.history_rounded,
                                  size: 16,
                                  color: pal.accent,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  isRu
                                      ? 'Скачать ещё 100 писем'
                                      : 'Load 100 older messages',
                                  maxLines: 1,
                                  softWrap: false,
                                ),
                              ],
                            ),
                          ),
                          if (isLoadingHere)
                            PopupMenuItem<String>(
                              value: 'stop',
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.stop_rounded,
                                    size: 16,
                                    color: pal.rose,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    isRu
                                        ? 'Остановить загрузку'
                                        : 'Stop loading',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: TextStyle(color: pal.rose),
                                  ),
                                ],
                              ),
                            ),
                        ],
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: isLoadingHere
                              ? SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: pal.accent,
                                  ),
                                )
                              : Icon(
                                  Icons.cloud_download_outlined,
                                  size: 16.5,
                                  color: pal.accent,
                                ),
                        ),
                      ),
                    if (store.aiEnabled)
                      Tooltip(
                        message: s.aiSmartSortAll,
                        child: InkWell(
                          onTap: _sortingBusy
                              ? null
                              : () async {
                                  setState(() => _sortingBusy = true);
                                  try {
                                    await notifier.smartSortInbox();
                                  } finally {
                                    if (mounted) {
                                      setState(() => _sortingBusy = false);
                                    }
                                  }
                                },
                          borderRadius: BorderRadius.circular(6),
                          hoverColor: pal.hoverBg,
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: _sortingBusy
                                ? SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: pal.violet,
                                    ),
                                  )
                                : Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 15,
                                    color: pal.violet,
                                  ),
                          ),
                        ),
                      ),
                    const SizedBox(width: 2),
                    // Inline Sort Dropdown (matches screenshot #4!)
                    PopupMenuButton<MailSortMode>(
                      tooltip: isRu ? 'Сортировка' : 'Sort order',
                      onSelected: (mode) {
                        setState(() => _pinnedInUnreadId = null);
                        notifier.updateSettings(
                          store.settings.copyWith(mailSortMode: mode),
                        );
                      },
                      itemBuilder: (_) => [
                        for (final mode in MailSortMode.values)
                          PopupMenuItem(
                            value: mode,
                            child: Row(
                              children: [
                                Icon(
                                  store.settings.mailSortMode == mode
                                      ? Icons.check_rounded
                                      : Icons.sort_rounded,
                                  size: 15,
                                  color: store.settings.mailSortMode == mode
                                      ? pal.accent
                                      : pal.textMeta,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  s.sortModeLabel(mode),
                                  style: TextStyle(
                                    color: store.settings.mailSortMode == mode
                                        ? pal.textTitle
                                        : pal.textBody,
                                    fontWeight:
                                        store.settings.mailSortMode == mode
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(6),
                          color: Colors.transparent,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 148),
                              child: Text(
                                s.sortModeLabel(store.settings.mailSortMode),
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: pal.textBody,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 16,
                              color: pal.textMeta,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 9),

                // Windows 11 Search Box with bottom accent underline on focus
                ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: Container(
                    height: 34,
                    decoration: BoxDecoration(
                      color: pal.inputBg,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: pal.border),
                    ),
                    child: Stack(
                      children: [
                        Row(
                          children: [
                            const SizedBox(width: 10),
                            Icon(
                              Icons.search_rounded,
                              size: 16,
                              color:
                                  _searchFocused ? pal.accent : pal.textMuted,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _searchCtrl,
                                focusNode: _searchFocus,
                                onChanged: (v) =>
                                    setState(() => _searchQuery = v),
                                style: TextStyle(
                                  color: pal.textPrimary,
                                  fontSize: 12,
                                ),
                                decoration: InputDecoration(
                                  isDense: true,
                                  filled: false,
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                  contentPadding:
                                      const EdgeInsets.symmetric(vertical: 7),
                                  hintText: isRu
                                      ? 'Поиск по теме, отправителю или тексту…'
                                      : 'Search subject, sender, or text…',
                                  hintStyle: TextStyle(
                                    color: pal.textMuted,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ),
                            if (_searchQuery.isNotEmpty)
                              InkWell(
                                onTap: () {
                                  _searchCtrl.clear();
                                  setState(() => _searchQuery = '');
                                },
                                child: Padding(
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 8),
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 14,
                                    color: pal.textMeta,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: _searchFocused ? 2.0 : 1.0,
                          child: ColoredBox(
                            color: _searchFocused
                                ? pal.accent
                                : pal.textMuted.withValues(alpha: 0.35),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 9),

                // Quick Filter Chips (Все / Непрочитанные / С вложениями / Важные)
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      GlassFilterChip(
                        label: isRu ? 'Все' : 'All',
                        active: _quickFilter == _QuickFilter.all,
                        onTap: () {
                          FocusManager.instance.primaryFocus?.unfocus();
                          setState(() {
                            _activeNavColumn = _DesktopNavColumn.messages;
                            _quickFilter = _QuickFilter.all;
                          });
                        },
                      ),
                      const SizedBox(width: 6),
                      GlassFilterChip(
                        label: isRu ? 'Непрочитанные' : 'Unread',
                        active: _quickFilter == _QuickFilter.unread,
                        onTap: () {
                          FocusManager.instance.primaryFocus?.unfocus();
                          setState(() {
                            _activeNavColumn = _DesktopNavColumn.messages;
                            _quickFilter = _QuickFilter.unread;
                          });
                        },
                      ),
                      const SizedBox(width: 6),
                      GlassFilterChip(
                        label: isRu ? 'С вложениями' : 'Attachments',
                        active: _quickFilter == _QuickFilter.attachments,
                        onTap: () {
                          FocusManager.instance.primaryFocus?.unfocus();
                          setState(() {
                            _activeNavColumn = _DesktopNavColumn.messages;
                            _quickFilter = _QuickFilter.attachments;
                          });
                        },
                      ),
                      const SizedBox(width: 6),
                      GlassFilterChip(
                        label: isRu ? 'Важные' : 'Starred',
                        active: _quickFilter == _QuickFilter.starred,
                        onTap: () {
                          FocusManager.instance.primaryFocus?.unfocus();
                          setState(() {
                            _activeNavColumn = _DesktopNavColumn.messages;
                            _quickFilter = _QuickFilter.starred;
                          });
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          if (activeLoadJob != null)
            Container(
              key: const Key('desktop_load_older_banner'),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: pal.accent.withValues(alpha: 0.10),
                border: Border(bottom: BorderSide(color: pal.hairline)),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: pal.accent,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      (activeLoadJob.fullMailbox &&
                              activeLoadJob.currentFolderLabel.isNotEmpty)
                          ? ((_selectedAccountId == null &&
                                  activeLoadJob.accountName.isNotEmpty)
                              ? (isRu
                                  ? '(${activeLoadJob.accountName}) Вся почта · ${activeLoadJob.currentFolderLabel} (${activeLoadJob.completedFolders + 1}/${activeLoadJob.totalFolders}) · +${activeLoadJob.loaded} писем…'
                                  : '(${activeLoadJob.accountName}) All mail · ${activeLoadJob.currentFolderLabel} (${activeLoadJob.completedFolders + 1}/${activeLoadJob.totalFolders}) · +${activeLoadJob.loaded}…')
                              : (isRu
                                  ? 'Вся почта: ${activeLoadJob.currentFolderLabel} (${activeLoadJob.completedFolders + 1}/${activeLoadJob.totalFolders}) · +${activeLoadJob.loaded} писем…'
                                  : 'All mail: ${activeLoadJob.currentFolderLabel} (${activeLoadJob.completedFolders + 1}/${activeLoadJob.totalFolders}) · +${activeLoadJob.loaded}…'))
                          : ((_selectedAccountId == null &&
                                  activeLoadJob.accountName.isNotEmpty)
                              ? (isRu
                                  ? 'Загрузка (${activeLoadJob.accountName}): +${activeLoadJob.loaded} писем…'
                                  : 'Loading (${activeLoadJob.accountName}): +${activeLoadJob.loaded}…')
                              : (isRu
                                  ? 'Загрузка с сервера: +${activeLoadJob.loaded} писем…'
                                  : 'Loading from server: +${activeLoadJob.loaded}…')),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: pal.textTitle,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        notifier.cancelLoadOlder(accountId: scopeAccountId),
                    style: TextButton.styleFrom(
                      foregroundColor: pal.rose,
                      minimumSize: const Size(0, 26),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                    ),
                    child: Text(
                      isRu ? 'Остановить' : 'Stop',
                      maxLines: 1,
                      softWrap: false,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),

          if (isWide && _desktopSelectedIds.isNotEmpty)
            Container(
              key: const Key('desktop_batch_actions_bar'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: pal.accent.withValues(alpha: 0.12),
                border: Border(bottom: BorderSide(color: pal.hairline)),
              ),
              child: Row(
                children: [
                  Icon(Icons.checklist_rounded, size: 16, color: pal.accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      isRu
                          ? 'Выбрано: ${_desktopSelectedIds.length}'
                          : 'Selected: ${_desktopSelectedIds.length}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: pal.textTitle,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Tooltip(
                    message:
                        isRu ? 'Выбрать все (Ctrl+A)' : 'Select all (Ctrl+A)',
                    child: IconButton(
                      key: const Key('desktop_select_all_btn'),
                      visualDensity: VisualDensity.compact,
                      iconSize: 17,
                      onPressed: filtered.isEmpty
                          ? null
                          : () => setState(() {
                                _activeNavColumn = _DesktopNavColumn.messages;
                                _desktopSelectedIds
                                  ..clear()
                                  ..addAll(filtered.map((m) => m.id));
                                _desktopSelectionAnchorId = filtered.first.id;
                                _selectedMessageId ??= filtered.first.id;
                              }),
                      icon: Icon(
                        Icons.select_all_rounded,
                        color: pal.textPrimary,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: isRu
                        ? 'Прочитано / Непрочитано'
                        : 'Mark read / unread',
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 17,
                      onPressed: () async {
                        final ids = Set<String>.from(_desktopSelectedIds);
                        final anyUnread = store.messages
                            .any((m) => ids.contains(m.id) && !m.isRead);
                        await notifier.bulkSetReadMessages(ids, anyUnread);
                      },
                      icon: Icon(
                        Icons.mark_email_read_outlined,
                        color: pal.textPrimary,
                      ),
                    ),
                  ),
                  if (store.realAccountCount > 0)
                    Tooltip(
                      message: isRu ? 'Назначить ярлык' : 'Apply label',
                      child: IconButton(
                        visualDensity: VisualDensity.compact,
                        iconSize: 17,
                        onPressed: () => _promptApplyLabelDialog(
                          store,
                          notifier,
                          Set<String>.from(_desktopSelectedIds),
                          isRu: isRu,
                        ),
                        icon: Icon(
                          Icons.label_outline_rounded,
                          color: pal.accent,
                        ),
                      ),
                    ),
                  if (_selectedCustomFolder == null &&
                      _selectedLabel == null &&
                      _folder == MailFolder.trash)
                    Tooltip(
                      message: isRu
                          ? 'Восстановить во Входящие'
                          : 'Restore to Inbox',
                      child: IconButton(
                        key: const Key('desktop_bulk_restore_trash_btn'),
                        visualDensity: VisualDensity.compact,
                        iconSize: 17,
                        onPressed: () async {
                          final ids = Set<String>.from(_desktopSelectedIds);
                          setState(() {
                            _desktopSelectedIds.clear();
                            _desktopSelectionAnchorId = null;
                          });
                          await notifier.bulkMoveToFolder(
                            ids,
                            MailFolder.inbox,
                          );
                        },
                        icon: Icon(
                          Icons.restore_from_trash_outlined,
                          color: pal.emerald,
                        ),
                      ),
                    )
                  else
                    Tooltip(
                      message: isRu ? 'В архив' : 'Archive',
                      child: IconButton(
                        visualDensity: VisualDensity.compact,
                        iconSize: 17,
                        onPressed: () async {
                          final ids = Set<String>.from(_desktopSelectedIds);
                          setState(() {
                            _desktopSelectedIds.clear();
                            _desktopSelectionAnchorId = null;
                          });
                          await notifier.bulkMoveToFolder(
                            ids,
                            MailFolder.archive,
                          );
                        },
                        icon: Icon(
                          Icons.archive_outlined,
                          color: pal.textPrimary,
                        ),
                      ),
                    ),
                  Tooltip(
                    message: isRu ? 'Удалить выбранные' : 'Delete selected',
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 17,
                      onPressed: () => _confirmBulkDelete(
                        notifier: notifier,
                        ids: Set<String>.from(_desktopSelectedIds),
                        isRu: isRu,
                      ),
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        color: pal.rose,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: isRu ? 'Снять выделение (Esc)' : 'Clear (Esc)',
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 17,
                      onPressed: () => setState(() {
                        _desktopSelectedIds.clear();
                        _desktopSelectionAnchorId = null;
                      }),
                      icon: Icon(Icons.close_rounded, color: pal.textMeta),
                    ),
                  ),
                ],
              ),
            ),

          // Empty Trash / Empty Spam bar (purges both local & IMAP server)
          if (_selectedCustomFolder == null &&
              _selectedLabel == null &&
              (_folder == MailFolder.trash || _folder == MailFolder.spam))
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: pal.rose.withValues(alpha: 0.1),
                border: Border(bottom: BorderSide(color: pal.hairline)),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.delete_sweep_outlined,
                    size: 16,
                    color: pal.rose,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      _folder == MailFolder.trash
                          ? (isRu
                              ? 'Очистить Корзину (и на сервере)'
                              : 'Empty Trash (local & server)')
                          : (isRu
                              ? 'Очистить Спам (и на сервере)'
                              : 'Empty Spam (local & server)'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: pal.textPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  GlassPillButton(
                    label: store.emptyingFolder
                        ? (isRu ? 'Очистка…' : 'Emptying…')
                        : (isRu ? 'Очистить' : 'Empty'),
                    accent: pal.rose,
                    filled: true,
                    compact: true,
                    onTap: store.emptyingFolder
                        ? null
                        : () => _confirmEmptyFolder(
                              notifier: notifier,
                              folder: _folder,
                              isRu: isRu,
                            ),
                  ),
                ],
              ),
            ),

          // Flat-divided Email List (exact Win11 prototype row geometry!)
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: isSyncingActiveCustom
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: pal.accent,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  isRu
                                      ? 'Загружаем письма ярлыка…'
                                      : 'Loading label messages…',
                                  style: TextStyle(
                                    color: pal.textBody,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            )
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.search_off_rounded,
                                  size: 36,
                                  color: pal.textMuted,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  isRu
                                      ? 'Писем не найдено'
                                      : 'No messages found',
                                  style: TextStyle(
                                    color: pal.textBody,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                    ),
                  )
                : Builder(
                    builder: (_) {
                      final splitUnread = store.settings.mailSortMode ==
                          MailSortMode.unreadFirst;
                      bool isTopBucket(MailMessage m) =>
                          !m.isRead ||
                          (_pinnedInUnreadId != null &&
                              m.id == _pinnedInUnreadId);
                      final unreadCount = splitUnread
                          ? filtered.where(isTopBucket).length
                          : 0;
                      final readCount =
                          splitUnread ? filtered.length - unreadCount : 0;
                      final showSectionHeaders =
                          splitUnread && unreadCount > 0 && readCount > 0;

                      return ListView.builder(
                        controller: isWide ? _messageListScrollCtrl : null,
                        padding: EdgeInsets.zero,
                        itemCount: filtered.length +
                            (store.realAccountCount > 0 ? 1 : 0),
                        itemBuilder: (_, idx) {
                          if (idx == filtered.length) {
                            return _buildLoadOlderFooter(
                              store: store,
                              notifier: notifier,
                              isRu: isRu,
                              pal: pal,
                              isMobile: false,
                            );
                          }

                          final msg = filtered[idx];
                          final selected = msg.id == activeMessageId;
                          final grad = avatarGradientFor(msg.fromEmail);
                          final initials =
                              initialsFor(msg.fromName, msg.fromEmail);
                          final cat =
                              store.aiEnabled && msg.aiAnalysis != null
                                  ? msg.aiAnalysis!.category
                                  : null;
                          final tagColor =
                              cat != null ? smartCategoryColor(cat) : null;
                          final tagLabel =
                              cat != null ? s.categoryLabel(cat) : null;
                          final tagTooltip = cat != null
                              ? _categoryExplanation(cat, isRu)
                              : null;
                          final multiSelected =
                              isWide && _desktopSelectedIds.contains(msg.id);
                          final msgAcc = store.accounts
                              .where((a) => a.id == msg.accountId)
                              .firstOrNull;

                          final rowWidget = _EmailListRow(
                            key: (isWide && selected)
                                ? _selectedMessageRowKey
                                : null,
                            message: msg,
                            initials: initials,
                            avatarGradient: grad,
                            timeLabel: _formatShortTime(msg.receivedAtMs, isRu),
                            selected: selected,
                            isMultiSelected: multiSelected,
                            tagLabel: tagLabel,
                            tagColor: tagColor,
                            tagTooltip: tagTooltip,
                            serverLabelNames: resolveServerLabelNames(
                              msg,
                              msgAcc,
                            ),
                            accountColor: msgAcc != null
                                ? parseAccountColor(msgAcc.colorHex)
                                : null,
                            accountInitials: msgAcc != null
                                ? accountBadgeText(
                                    msgAcc.name,
                                    msgAcc.email,
                                    badgeLabel: msgAcc.badgeLabel,
                                  )
                                : null,
                            accountTooltip: msgAcc != null
                                ? '${msgAcc.name} (${msgAcc.email})'
                                : null,
                            onTap: () => _selectMessageFromList(
                              msg,
                              notifier,
                              isWide: isWide,
                            ),
                            onSecondaryTapDown: isWide
                                ? (details) => _showMessageContextMenu(
                                      context: context,
                                      globalPosition: details.globalPosition,
                                      msg: msg,
                                      visibleMessages: filtered,
                                      store: store,
                                      notifier: notifier,
                                      isRu: isRu,
                                    )
                                : null,
                            onToggleStar: () => notifier.toggleStar(msg.id),
                          );

                          Widget itemWidget = rowWidget;
                          if (!isWide) {
                            itemWidget = Dismissible(
                              key: ValueKey(msg.id),
                              background: Container(
                                alignment: Alignment.centerLeft,
                                padding: const EdgeInsets.only(left: 16),
                                color: pal.emerald.withValues(alpha: 0.22),
                                child: Icon(
                                  Icons.archive_outlined,
                                  color: pal.emerald,
                                ),
                              ),
                              secondaryBackground: Container(
                                alignment: Alignment.centerRight,
                                padding: const EdgeInsets.only(right: 16),
                                color: pal.rose.withValues(alpha: 0.22),
                                child: Icon(
                                  Icons.delete_outline_rounded,
                                  color: pal.rose,
                                ),
                              ),
                              onDismissed: (dir) {
                                notifier.moveToFolder(
                                  msg.id,
                                  dir == DismissDirection.startToEnd
                                      ? MailFolder.archive
                                      : MailFolder.trash,
                                );
                              },
                              child: rowWidget,
                            );
                          }

                          if (showSectionHeaders && idx == 0) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _buildListSectionHeader(
                                  label: isRu ? 'НЕПРОЧИТАННЫЕ' : 'UNREAD',
                                  count: unreadCount,
                                  accent: pal.accent,
                                  pal: pal,
                                ),
                                itemWidget,
                              ],
                            );
                          }
                          if (showSectionHeaders && idx == unreadCount) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _buildListSectionHeader(
                                  label: isRu ? 'ПРОЧИТАННЫЕ' : 'READ',
                                  count: readCount,
                                  accent: pal.textMuted,
                                  pal: pal,
                                ),
                                itemWidget,
                              ],
                            );
                          }
                          return itemWidget;
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildReadingPaneWidget({
    required MailStoreState store,
    required MailStoreNotifier notifier,
    required bool isRu,
    required List<MailMessage> filtered,
    required MailMessage? message,
    required MailAccount? account,
    VoidCallback? onBackMobile,
    String? mobilePositionLabel,
    VoidCallback? onPrevMobile,
    VoidCallback? onNextMobile,
    void Function(MailFolder target)? onMoveToFolder,
    double quickReplyHeight = kDefaultQuickReplyHeight,
    ValueChanged<double>? onQuickReplyResizeDelta,
    VoidCallback? onQuickReplyResizeEnd,
    VoidCallback? onQuickReplyResetHeight,
  }) {
    return ReadingPane(
      key: ValueKey(message?.id),
      message: message,
      account: account,
      isRu: isRu,
      blockRemoteImagesGlobal: store.settings.blockRemoteImages,
      autoHideReadingHeader: store.settings.autoHideReadingHeader,
      aiEnabled: store.aiEnabled,
      autoSummarizeOnOpen: store.settings.aiConfig.autoSummarizeOnOpen,
      hasActiveLlm: store.hasActiveLlm,
      activeLlmLabel: store.activeLlmDisplayName,
      onBackMobile: onBackMobile,
      mobilePositionLabel: mobilePositionLabel,
      onPrevMobile: onPrevMobile,
      onNextMobile: onNextMobile,
      onMoveToFolder: onMoveToFolder,
      quickReplyHeight: quickReplyHeight,
      onQuickReplyResizeDelta: onQuickReplyResizeDelta,
      onQuickReplyResizeEnd: onQuickReplyResizeEnd,
      onQuickReplyResetHeight: onQuickReplyResetHeight,
      onToggleStar: () {
        if (message != null) notifier.toggleStar(message.id);
      },
      onToggleRead: () {
        if (message != null) {
          if (_pinnedInUnreadId == message.id) {
            setState(() => _pinnedInUnreadId = null);
          }
          notifier.markRead(message.id, !message.isRead);
        }
      },
      onArchive: () {
        if (message != null) {
          notifier.moveToFolder(message.id, MailFolder.archive);
          setState(() {
            _selectedMessageId = null;
            _pinnedInUnreadId = null;
            _mobileReadingOpen = false;
            _mobileReadingQueueIds = const [];
          });
        }
      },
      onMarkNotSpam: () {
        if (message != null) {
          final rescuedMsg = message;
          unawaited(notifier.markNotSpam(rescuedMsg.id));
          setState(() {
            _selectedMessageId = null;
            _pinnedInUnreadId = null;
            _mobileReadingOpen = false;
            _mobileReadingQueueIds = const [];
          });
          final messenger = ScaffoldMessenger.maybeOf(context);
          if (messenger != null) {
            messenger.hideCurrentSnackBar();
            messenger.showSnackBar(
              SnackBar(
                persist: false,
                duration: const Duration(seconds: 4),
                content: Text(
                  isRu
                      ? 'Перенесено во Входящие · Отправитель больше не попадёт в спам'
                      : 'Moved to Inbox · Sender will no longer be marked as spam',
                ),
                action: SnackBarAction(
                  label: isRu ? 'Отменить' : 'Undo',
                  onPressed: () =>
                      notifier.moveToFolder(rescuedMsg.id, MailFolder.spam),
                ),
              ),
            );
          }
        }
      },
      onRestoreFromTrash: () {
        if (message != null) {
          final restoredMsg = message;
          unawaited(notifier.moveToFolder(restoredMsg.id, MailFolder.inbox));
          setState(() {
            _selectedMessageId = null;
            _pinnedInUnreadId = null;
            _mobileReadingOpen = false;
            _mobileReadingQueueIds = const [];
          });
          final messenger = ScaffoldMessenger.maybeOf(context);
          if (messenger != null) {
            messenger.hideCurrentSnackBar();
            messenger.showSnackBar(
              SnackBar(
                persist: false,
                duration: const Duration(seconds: 4),
                content: Text(
                  isRu
                      ? 'Восстановлено во Входящие'
                      : 'Restored to Inbox',
                ),
                action: SnackBarAction(
                  label: isRu ? 'Отменить' : 'Undo',
                  onPressed: () {
                    notifier.moveToFolder(restoredMsg.id, MailFolder.trash);
                  },
                ),
              ),
            );
          }
        }
      },
      onDelete: () {
        if (message != null) {
          unawaited(
            _deleteActiveMessage(
              notifier: notifier,
              filtered: filtered,
              message: message,
              isRu: isRu,
            ),
          );
        }
      },
      onSnooze: (wakeAt) {
        if (message != null) {
          notifier.snoozeMessage(message.id, wakeAt);
          setState(() {
            _selectedMessageId = null;
            _pinnedInUnreadId = null;
            _mobileReadingOpen = false;
            _mobileReadingQueueIds = const [];
          });
        }
      },
      onAllowRemoteImages: () {
        if (message != null) {
          notifier.allowRemoteImagesForMessage(message.id);
        }
      },
      onRunAiSummary: (onToken) async {
        if (message == null) return null;
        return notifier.summarizeMessage(message.id, onToken: onToken);
      },
      onGenerateAiReply: (tone, customPrompt, onToken) {
        return notifier.generateReplyDraft(
          message!,
          tone: tone,
          customInstruction: customPrompt,
          onToken: onToken,
        );
      },
      onSendQuickReply: (bodyText) {
        if (message == null) return;
        notifier.scheduleSend(
          ComposeDraft(
            accountId: message.accountId,
            to: [message.fromEmail],
            subject: message.subject.toLowerCase().startsWith('re:')
                ? message.subject
                : 'Re: ${message.subject}',
            bodyText: bodyText,
            inReplyTo: message.messageIdHeader.isNotEmpty
                ? message.messageIdHeader
                : null,
            threadId: message.threadId,
          ),
        );
      },
      onOpenFullReply: ({String? prefillBody, bool replyAll = false}) {
        if (message == null) return;
        final recipients = <String>{message.fromEmail};
        if (replyAll) {
          for (final addr in [...message.to, ...message.cc]) {
            if (addr.trim().isNotEmpty &&
                addr.toLowerCase() != (account?.email.toLowerCase() ?? '')) {
              recipients.add(addr.trim());
            }
          }
        }
        _openCompose(
          accountId: message.accountId,
          to: recipients.join(', '),
          subject: message.subject.toLowerCase().startsWith('re:')
              ? message.subject
              : 'Re: ${message.subject}',
          body: prefillBody,
          inReplyTo: message.messageIdHeader.isNotEmpty
              ? message.messageIdHeader
              : null,
          threadId: message.threadId,
        );
      },
      onForward: () {
        if (message == null) return;
        _openCompose(
          accountId: message.accountId,
          subject: 'Fwd: ${message.subject}',
          body: '\n\n---------- Forwarded message ----------\n'
              'From: ${message.fromName} <${message.fromEmail}>\n'
              'Subject: ${message.subject}\n\n'
              '${message.bodyText}',
        );
      },
      onOpenAiSettings: () => setState(() {
        _section = _ShellSection.settings;
        _mobileReadingOpen = false;
        _mobileReadingQueueIds = const [];
      }),
      onRefetchFromServer:
          (message == null || !_canRefetchFromServer(message, store))
              ? null
              : () async {
                  await notifier.refetchMessageAttachments(message.id);
                },
      isRefetchingFromServer:
          message != null && store.refetchingMessageIds.contains(message.id),
    );
  }

  MobileQuickFilter _toMobileQuickFilter(_QuickFilter f) => switch (f) {
        _QuickFilter.all => MobileQuickFilter.all,
        _QuickFilter.unread => MobileQuickFilter.unread,
        _QuickFilter.starred => MobileQuickFilter.starred,
        _QuickFilter.attachments => MobileQuickFilter.attachments,
      };

  _QuickFilter _fromMobileQuickFilter(MobileQuickFilter f) => switch (f) {
        MobileQuickFilter.all => _QuickFilter.all,
        MobileQuickFilter.unread => _QuickFilter.unread,
        MobileQuickFilter.starred => _QuickFilter.starred,
        MobileQuickFilter.attachments => _QuickFilter.attachments,
      };

  void _openMobileMessage(
    MailMessage msg,
    MailStoreNotifier notifier,
    MailStoreState store, {
    List<String>? queueIds,
    bool preserveQueue = false,
  }) {
    final wasUnread = !msg.isRead;
    final shouldPinUnread = wasUnread &&
        (store.settings.mailSortMode == MailSortMode.unreadFirst ||
            _quickFilter == _QuickFilter.unread);
    setState(() {
      _selectedMessageId = msg.id;
      _mobileReadingOpen = true;
      if (!preserveQueue) {
        _mobileReadingQueueIds =
            queueIds == null ? const [] : List<String>.unmodifiable(queueIds);
      }
      _mobileSelectedIds.clear();
      if (shouldPinUnread) {
        _pinnedInUnreadId = msg.id;
      } else if (_pinnedInUnreadId != msg.id) {
        _pinnedInUnreadId = null;
      }
    });
    if (wasUnread) {
      notifier.markRead(msg.id, true);
    }
    _maybeAutoRefetchAttachments(msg, store, notifier);
  }

  /// Resolves the ordered message list for mobile prev/next swipe navigation.
  /// Prefers the exact feed order snapshotted when opening the first email,
  /// so marking emails read while swiping never reshuffles the feed.
  List<MailMessage> _resolveMobileReadingQueue(
    MailStoreState store,
    List<MailMessage> filtered,
    MailMessage activeMessage,
  ) {
    if (_mobileReadingQueueIds.isNotEmpty) {
      final byId = <String, MailMessage>{
        for (final m in store.messages) m.id: m,
      };
      final snap = <MailMessage>[];
      for (final id in _mobileReadingQueueIds) {
        final msg = byId[id];
        if (msg == null) continue;
        if (activeMessage.folder != MailFolder.trash &&
            msg.folder == MailFolder.trash) {
          continue;
        }
        snap.add(msg);
      }
      if (snap.any((m) => m.id == activeMessage.id)) {
        return snap;
      }
    }
    if (filtered.any((m) => m.id == activeMessage.id)) {
      return filtered;
    }
    final scopeAccId = _effectiveAccountId(store);
    final sameScope = store.messages.where((m) {
      if (scopeAccId != null && m.accountId != scopeAccId) return false;
      return m.folder == activeMessage.folder;
    }).toList();
    if (!sameScope.any((m) => m.id == activeMessage.id)) {
      sameScope.add(activeMessage);
    }
    return sortMailMessages(
      sameScope,
      store.settings.mailSortMode,
      pinnedInUnreadId: _pinnedInUnreadId,
    );
  }

  Widget _buildMobileSubPageHeader({
    required String title,
    required bool isRu,
    required bool isDark,
    required MailPalette pal,
    required MailStoreNotifier notifier,
  }) {
    return Container(
      height: 50,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: pal.titleBarBg,
        border: Border(bottom: BorderSide(color: pal.hairline)),
      ),
      child: Row(
        children: [
          InkWell(
            onTap: () => setState(() => _section = _ShellSection.mail),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.chevron_left_rounded,
                    size: 21,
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
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: pal.textTitle,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          IconButton(
            onPressed: notifier.toggleTheme,
            icon: Icon(
              isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
              size: 19,
              color: isDark ? pal.amber : pal.accent,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileBody({
    required MailStoreState store,
    required MailStoreNotifier notifier,
    required AppStrings s,
    required bool isRu,
    required bool isDark,
    required MailPalette pal,
    required List<MailMessage> filtered,
    required MailMessage? activeMessage,
    required MailAccount? activeMsgAccount,
  }) {
    if (_section == _ShellSection.attachments) {
      return Column(
        children: [
          _buildMobileSubPageHeader(
            title: s.attachmentsTab,
            isRu: isRu,
            isDark: isDark,
            pal: pal,
            notifier: notifier,
          ),
          Expanded(
            child: AttachmentsScreen(
              isRu: isRu,
              messages: store.messages,
              accounts: store.accounts,
              onOpenMessage: (id) => setState(() {
                _selectedMessageId = id;
                _section = _ShellSection.mail;
                _mobileReadingOpen = true;
                _mobileReadingQueueIds = const [];
              }),
            ),
          ),
        ],
      );
    }
    if (_section == _ShellSection.cleanup) {
      return Column(
        children: [
          _buildMobileSubPageHeader(
            title: s.cleanupTab,
            isRu: isRu,
            isDark: isDark,
            pal: pal,
            notifier: notifier,
          ),
          Expanded(
            child: SafeCleanupScreen(
              isRu: isRu,
              initialAccountId: _selectedAccountId,
              onOpenMessage: (id) => setState(() {
                _selectedMessageId = id;
                _section = _ShellSection.mail;
                _mobileReadingOpen = true;
                _mobileReadingQueueIds = const [];
              }),
            ),
          ),
        ],
      );
    }
    if (_section == _ShellSection.settings) {
      return Column(
        children: [
          _buildMobileSubPageHeader(
            title: s.settingsTab,
            isRu: isRu,
            isDark: isDark,
            pal: pal,
            notifier: notifier,
          ),
          Expanded(
            child: SettingsScreen(
              onAddAccount: _openAddAccountFlow,
            ),
          ),
        ],
      );
    }

    // Screen 2: Full-Screen Mobile Reading View (matches mailwing_mobile.html)
    if (_mobileReadingOpen && activeMessage != null) {
      final readingQueue =
          _resolveMobileReadingQueue(store, filtered, activeMessage);
      final idx = readingQueue.indexWhere((m) => m.id == activeMessage.id);
      final posLabel = idx >= 0
          ? (isRu
              ? '${idx + 1} из ${readingQueue.length}'
              : '${idx + 1} of ${readingQueue.length}')
          : null;
      return _buildReadingPaneWidget(
        store: store,
        notifier: notifier,
        isRu: isRu,
        filtered: readingQueue,
        message: activeMessage,
        account: activeMsgAccount,
        mobilePositionLabel: posLabel,
        onPrevMobile: idx > 0
            ? () => _openMobileMessage(
                  readingQueue[idx - 1],
                  notifier,
                  store,
                  preserveQueue: true,
                )
            : null,
        onNextMobile: (idx >= 0 && idx < readingQueue.length - 1)
            ? () => _openMobileMessage(
                  readingQueue[idx + 1],
                  notifier,
                  store,
                  preserveQueue: true,
                )
            : null,
        onMoveToFolder: (target) {
          final prev = activeMessage.folder;
          if (prev == MailFolder.spam && target == MailFolder.inbox) {
            notifier.markNotSpam(activeMessage.id);
          } else {
            notifier.moveToFolder(activeMessage.id, target);
          }
          setState(() {
            _mobileReadingOpen = false;
            _mobileReadingQueueIds = const [];
            _selectedMessageId = null;
            _pinnedInUnreadId = null;
          });
          final messenger = ScaffoldMessenger.maybeOf(context);
          if (messenger != null) {
            messenger.hideCurrentSnackBar();
            messenger.showSnackBar(
              SnackBar(
                persist: false,
                duration: const Duration(seconds: 4),
                content: Text(
                  isRu
                      ? 'Перемещено в «${s.folderLabel(target)}»'
                      : 'Moved to "${s.folderLabel(target)}"',
                ),
                action: SnackBarAction(
                  label: isRu ? 'Отменить' : 'Undo',
                  onPressed: () =>
                      notifier.moveToFolder(activeMessage.id, prev),
                ),
              ),
            );
          }
        },
        onBackMobile: () => setState(() {
          _mobileReadingOpen = false;
          _mobileReadingQueueIds = const [];
          _pinnedInUnreadId = null;
        }),
      );
    }

    // Screen 1: Fluent Mobile Inbox View (matches mailwing_mobile.html)
    final activeAcc = _selectedAccountId == null
        ? null
        : store.accounts
            .where((a) => a.id == _selectedAccountId)
            .firstOrNull;
    final activeCustomEntry = _findSelectedCustomFolder(store);
    final isSyncingActiveCustom = activeCustomEntry != null &&
        store.syncingCustomFolderKeys.contains(
          MailStoreState.customFolderKey(
            activeCustomEntry.account.id,
            activeCustomEntry.folder.path,
          ),
        );
    final folderTitle = activeCustomEntry != null
        ? activeCustomEntry.folder.name
        : (store.aiEnabled && _selectedLabel != null)
            ? '${isRu ? 'Метка: ' : 'Label: '}${s.categoryLabel(_selectedLabel!)}'
            : s.folderLabel(_folder);
    final unreadCount = _unreadForAccount(store, _selectedAccountId);
    final canLoadOlder = store.accounts.any(
      (a) =>
          !a.isDemo &&
          (_selectedAccountId == null || a.id == _selectedAccountId),
    );
    final showEmptyFolderBar = _selectedCustomFolder == null &&
        _selectedLabel == null &&
        (_folder == MailFolder.trash || _folder == MailFolder.spam) &&
        filtered.isNotEmpty;

    void openFolders() {
      final customEntries = _visibleCustomFolders(store);
      final selKey = _selectedCustomFolder == null
          ? null
          : MailStoreState.customFolderKey(
              _selectedCustomFolder!.accountId,
              _selectedCustomFolder!.path,
            );
      unawaited(
        showMobileFoldersSheet(
          context: context,
          isRu: isRu,
          s: s,
          accounts: store.accounts,
          selectedAccountId: _selectedAccountId,
          activeFolder: _folder,
          activeLabel: _selectedLabel,
          aiEnabled: store.aiEnabled,
          customFolders: customEntries,
          selectedCustomFolderKey: selKey,
          onSelectCustomFolder: (accId, cf) => _selectCustomFolder(
            accId,
            cf,
            notifier,
            isDesktop: false,
          ),
          badgeForFolder: (f) => _badgeForFolder(store, f),
          unreadForAccount: (id) => _unreadForAccount(store, id),
          folderIcon: _folderIcon,
          onSelectAccount: (accId) {
            setState(() {
              _selectedAccountId = accId;
              _folder = MailFolder.inbox;
              _selectedLabel = null;
              _selectedCustomFolder = null;
              if (_quickFilter == _QuickFilter.unread) {
                _quickFilter = _QuickFilter.all;
              }
              _mobileSelectedIds.clear();
              _pinnedInUnreadId = null;
            });
            if (accId != null) {
              notifier.ensureAccountReadyOnSelect(accId);
            }
          },
          onAddAccount: _openAddAccountFlow,
          onSelectFolder: (f) => setState(() {
            _section = _ShellSection.mail;
            _folder = f;
            _selectedLabel = null;
            _selectedCustomFolder = null;
            if (_shouldResetUnreadFilterForFolder(f) &&
                _quickFilter == _QuickFilter.unread) {
              _quickFilter = _QuickFilter.all;
            }
            _mobileSelectedIds.clear();
            _pinnedInUnreadId = null;
          }),
          onSelectLabel: (cat) => setState(() {
            _section = _ShellSection.mail;
            _selectedLabel = cat;
            _selectedCustomFolder = null;
            _mobileSelectedIds.clear();
            _pinnedInUnreadId = null;
          }),
          onOpenAttachments: () =>
              setState(() => _section = _ShellSection.attachments),
          onOpenCleanup: () =>
              setState(() => _section = _ShellSection.cleanup),
          onOpenSettings: () =>
              setState(() => _section = _ShellSection.settings),
          onToggleLang: () => notifier.setLang(isRu ? 'en' : 'ru'),
        ),
      );
    }

    final mobileScopeAccountId =
        _selectedCustomFolder?.accountId ?? _selectedAccountId;
    final mobileActiveLoadJob = store.loadOlderJobFor(mobileScopeAccountId);
    final isScopeSyncing = (_selectedAccountId == null
            ? store.isSyncing
            : store.syncingAccountIds.contains(_selectedAccountId)) ||
        isSyncingActiveCustom;

    return Column(
      children: [
        MobileInboxHeader(
          folderTitle: folderTitle,
          unreadBadge: unreadCount,
          accountSubtitle: activeAcc?.email ?? s.allAccounts,
          isRu: isRu,
          isDark: isDark,
          isSyncing: isScopeSyncing,
          searchOpen: _mobileSearchOpen,
          searchController: _searchCtrl,
          searchFocusNode: _searchFocus,
          onSearchChanged: (v) => setState(() => _searchQuery = v),
          onClearSearch: () {
            _searchCtrl.clear();
            setState(() => _searchQuery = '');
          },
          activeFilter: _toMobileQuickFilter(_quickFilter),
          onFilterChanged: (mf) => setState(() {
            _quickFilter = _fromMobileQuickFilter(mf);
            _pinnedInUnreadId = null;
          }),
          selectedCount: _mobileSelectedIds.length,
          isSpamFolder: _selectedCustomFolder == null &&
              _selectedLabel == null &&
              _folder == MailFolder.spam,
          isTrashFolder: _selectedCustomFolder == null &&
              _selectedLabel == null &&
              _folder == MailFolder.trash,
          onOpenFoldersSheet: openFolders,
          onSync: () => _syncActiveScope(notifier),
          onMarkAllRead: () {
            setState(() => _pinnedInUnreadId = null);
            notifier.markAllReadInFolder(
              folder: _folder,
              accountId: _selectedAccountId,
            );
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              SnackBar(
                duration: const Duration(seconds: 2),
                content: Text(
                  isRu
                      ? 'Все письма в папке прочитаны'
                      : 'All messages marked as read',
                ),
              ),
            );
          },
          onToggleTheme: notifier.toggleTheme,
          onCancelMultiSelect: () =>
              setState(() => _mobileSelectedIds.clear()),
          onBulkToggleRead: () {
            final ids = Set<String>.from(_mobileSelectedIds);
            final anyUnread = store.messages
                .any((m) => ids.contains(m.id) && !m.isRead);
            setState(() => _mobileSelectedIds.clear());
            unawaited(notifier.bulkSetReadMessages(ids, anyUnread));
          },
          onBulkArchive: () {
            final ids = Set<String>.from(_mobileSelectedIds);
            final inSpam = _selectedCustomFolder == null &&
                _selectedLabel == null &&
                _folder == MailFolder.spam;
            final inTrash = _selectedCustomFolder == null &&
                _selectedLabel == null &&
                _folder == MailFolder.trash;
            setState(() => _mobileSelectedIds.clear());
            unawaited(
              notifier.bulkMoveToFolder(
                ids,
                (inSpam || inTrash) ? MailFolder.inbox : MailFolder.archive,
              ),
            );
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              SnackBar(
                content: Text(
                  inSpam
                      ? (isRu
                          ? 'Выведено из спама во Входящие: ${ids.length}'
                          : 'Marked ${ids.length} messages as not spam')
                      : (inTrash
                          ? (isRu
                              ? 'Восстановлено во Входящие: ${ids.length}'
                              : 'Restored ${ids.length} messages to Inbox')
                          : (isRu
                              ? 'В архив перемещено писем: ${ids.length}'
                              : 'Archived ${ids.length} messages')),
                ),
              ),
            );
          },
          onBulkDelete: () async {
            final ids = Set<String>.from(_mobileSelectedIds);
            setState(() => _mobileSelectedIds.clear());
            await notifier.bulkDeleteMessages(ids);
            if (mounted) {
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                SnackBar(
                  content: Text(
                    isRu
                        ? 'Удалено писем: ${ids.length}'
                        : 'Deleted ${ids.length} messages',
                  ),
                ),
              );
            }
          },
          onBulkSelectSimilar: () {
            if (_mobileSelectedIds.isEmpty) return;
            final anchorId = _mobileSelectedIds.first;
            final anchor = filtered
                .where((m) => m.id == anchorId)
                .firstOrNull;
            if (anchor == null) return;
            final matched = findSimilarMessageIds(anchor, filtered);
            setState(() => _mobileSelectedIds.addAll(matched));
          },
          onBulkApplyLabel: store.realAccountCount > 0
              ? () => _promptApplyLabelDialog(
                    store,
                    notifier,
                    Set<String>.from(_mobileSelectedIds),
                    isRu: isRu,
                    onApplied: () =>
                        setState(() => _mobileSelectedIds.clear()),
                  )
              : null,
          hasRealAccounts: store.realAccountCount > 0,
          isLoadingOlder: mobileActiveLoadJob != null,
          loadingOlderLoaded: mobileActiveLoadJob?.loaded ?? 0,
          onLoadFullHistory: () {
            final customSel = _selectedCustomFolder;
            final targetAccId = customSel?.accountId ?? _selectedAccountId;
            unawaited(
              notifier.loadAllMailboxHistory(
                accountId: targetAccId,
                forceRecheck: store.isFullMailboxHistoryComplete(
                  accountId: targetAccId,
                ),
              ),
            );
          },
          onLoadOlderBatch: () {
            final customSel = _selectedCustomFolder;
            unawaited(
              notifier.loadOlderMessages(
                accountId: customSel?.accountId ?? _selectedAccountId,
                folder: customSel != null ? MailFolder.custom : _folder,
                customFolderPath: customSel?.path,
                count: 100,
              ),
            );
          },
          onCancelLoadOlder: () =>
              notifier.cancelLoadOlder(accountId: mobileScopeAccountId),
        ),

        if (mobileActiveLoadJob != null)
          Container(
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: pal.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: pal.accent.withValues(alpha: 0.3)),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: pal.accent,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    (mobileActiveLoadJob.fullMailbox &&
                            mobileActiveLoadJob.currentFolderLabel.isNotEmpty)
                        ? ((_selectedAccountId == null &&
                                mobileActiveLoadJob.accountName.isNotEmpty)
                            ? (isRu
                                ? '(${mobileActiveLoadJob.accountName}) ${mobileActiveLoadJob.currentFolderLabel} (${mobileActiveLoadJob.completedFolders + 1}/${mobileActiveLoadJob.totalFolders}) · +${mobileActiveLoadJob.loaded}…'
                                : '(${mobileActiveLoadJob.accountName}) ${mobileActiveLoadJob.currentFolderLabel} (${mobileActiveLoadJob.completedFolders + 1}/${mobileActiveLoadJob.totalFolders}) · +${mobileActiveLoadJob.loaded}…')
                            : (isRu
                                ? 'Вся почта: ${mobileActiveLoadJob.currentFolderLabel} (${mobileActiveLoadJob.completedFolders + 1}/${mobileActiveLoadJob.totalFolders}) · +${mobileActiveLoadJob.loaded}…'
                                : 'All mail: ${mobileActiveLoadJob.currentFolderLabel} (${mobileActiveLoadJob.completedFolders + 1}/${mobileActiveLoadJob.totalFolders}) · +${mobileActiveLoadJob.loaded}…'))
                        : ((_selectedAccountId == null &&
                                mobileActiveLoadJob.accountName.isNotEmpty)
                            ? (isRu
                                ? 'Загрузка (${mobileActiveLoadJob.accountName}): +${mobileActiveLoadJob.loaded}…'
                                : 'Loading (${mobileActiveLoadJob.accountName}): +${mobileActiveLoadJob.loaded}…')
                            : (isRu
                                ? 'Загрузка с сервера: +${mobileActiveLoadJob.loaded}…'
                                : 'Loading from server: +${mobileActiveLoadJob.loaded}…')),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: pal.textTitle,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () =>
                      notifier.cancelLoadOlder(accountId: mobileScopeAccountId),
                  style: TextButton.styleFrom(
                    foregroundColor: pal.rose,
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: Text(
                    isRu ? 'Остановить' : 'Stop',
                    maxLines: 1,
                    softWrap: false,
                  ),
                ),
              ],
            ),
          ),

        // Dismissible interaction hint bar (matches mailwing_mobile.html)
        if (!_mobileTipDismissed &&
            _mobileSelectedIds.isEmpty &&
            filtered.isNotEmpty)
          Container(
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
            decoration: BoxDecoration(
              color: pal.cardBg.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: pal.border),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    isRu
                        ? 'Нажмите на аватар для выбора · Свайп для архива/удаления'
                        : 'Tap avatar to multi-select · Swipe to archive or delete',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: pal.textMeta, fontSize: 11),
                  ),
                ),
                InkWell(
                  onTap: () => setState(() => _mobileTipDismissed = true),
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: pal.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),

        // Empty Trash / Empty Spam bar
        if (showEmptyFolderBar)
          Container(
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: pal.rose.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: pal.rose.withValues(alpha: 0.25)),
            ),
            child: Row(
              children: [
                Icon(Icons.delete_sweep_rounded, size: 16, color: pal.rose),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _folder == MailFolder.trash
                        ? (isRu ? 'Корзина' : 'Trash')
                        : (isRu ? 'Спам' : 'Spam'),
                    style: TextStyle(
                      color: pal.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => _confirmEmptyFolder(
                    notifier: notifier,
                    folder: _folder,
                    isRu: isRu,
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: pal.rose,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    minimumSize: Size.zero,
                  ),
                  child: Text(
                    _folder == MailFolder.trash
                        ? (isRu ? 'Очистить корзину' : 'Empty Trash')
                        : (isRu ? 'Очистить спам' : 'Empty Spam'),
                    maxLines: 1,
                    softWrap: false,
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),

        // Swipeable Cards Email List with Pull-to-Refresh
        Expanded(
          child: RefreshIndicator(
            color: pal.accent,
            onRefresh: () => _syncActiveScope(notifier),
            child: filtered.isEmpty
                ? () {
                    final scopeError = activeAcc?.syncError ??
                        (_selectedAccountId == null
                            ? store.accounts
                                .where((a) =>
                                    a.enabled &&
                                    !a.isDemo &&
                                    a.syncError != null)
                                .map((a) => '${a.name}: ${a.syncError}')
                                .firstOrNull
                            : null);
                    return ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 56,
                      ),
                      children: [
                        Center(
                          child: Container(
                            width: 52,
                            height: 52,
                            decoration: BoxDecoration(
                              color: pal.cardBg,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: scopeError != null && !isScopeSyncing
                                    ? pal.rose.withValues(alpha: 0.45)
                                    : pal.border,
                              ),
                            ),
                            child: isScopeSyncing
                                ? Padding(
                                    padding: const EdgeInsets.all(14),
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.4,
                                      color: pal.accent,
                                    ),
                                  )
                                : Icon(
                                    scopeError != null
                                        ? Icons.error_outline_rounded
                                        : Icons.mark_email_read_outlined,
                                    color: scopeError != null
                                        ? pal.rose
                                        : pal.textMuted,
                                    size: 26,
                                  ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          isScopeSyncing
                              ? (isRu
                                  ? 'Синхронизация почты…'
                                  : 'Syncing mail…')
                              : (scopeError != null
                                  ? (isRu
                                      ? 'Не удалось открыть почту'
                                      : 'Could not load mail')
                                  : (isRu
                                      ? 'Писем не найдено'
                                      : 'No messages found')),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: pal.textTitle,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          isScopeSyncing
                              ? (isRu
                                  ? 'Загружаем письма с сервера — это может занять несколько секунд'
                                  : 'Fetching messages from server — this may take a few seconds')
                              : (scopeError ??
                                  (isRu
                                      ? 'Попробуйте изменить фильтр или открыть другую папку'
                                      : 'Try changing the filter or opening another folder')),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: scopeError != null && !isScopeSyncing
                                ? pal.rose
                                : pal.textMuted,
                            fontSize: 11.5,
                            height: 1.38,
                          ),
                        ),
                        if (!isScopeSyncing &&
                            (scopeError != null ||
                                (canLoadOlder &&
                                    _searchQuery.trim().isEmpty &&
                                    _quickFilter == _QuickFilter.all))) ...[
                          const SizedBox(height: 14),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.icon(
                                key: const Key('mobile_empty_retry_sync_btn'),
                                onPressed: () => _syncActiveScope(notifier),
                                icon: const Icon(
                                  Icons.refresh_rounded,
                                  size: 16,
                                ),
                                label: Text(
                                  scopeError != null
                                      ? (isRu ? 'Повторить' : 'Retry')
                                      : (isRu ? 'Синхронизировать' : 'Sync'),
                                  maxLines: 1,
                                  softWrap: false,
                                ),
                              ),
                              if (scopeError != null)
                                OutlinedButton.icon(
                                  key: const Key(
                                    'mobile_empty_open_settings_btn',
                                  ),
                                  onPressed: () => setState(
                                    () => _section = _ShellSection.settings,
                                  ),
                                  icon: const Icon(
                                    Icons.settings_outlined,
                                    size: 16,
                                  ),
                                  label: Text(
                                    s.settingsTab,
                                    maxLines: 1,
                                    softWrap: false,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    );
                  }()
                : ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                    itemCount: filtered.length + (canLoadOlder ? 1 : 0),
                    itemBuilder: (_, idx) {
                      if (idx == filtered.length) {
                        return _buildLoadOlderFooter(
                          store: store,
                          notifier: notifier,
                          isRu: isRu,
                          pal: pal,
                          isMobile: true,
                        );
                      }
                      final msg = filtered[idx];
                      final isSel = _mobileSelectedIds.contains(msg.id);
                      final cat =
                          store.aiEnabled ? msg.aiAnalysis?.category : null;
                      final msgAcc = store.accounts
                          .where((a) => a.id == msg.accountId)
                          .firstOrNull;
                      return MobileEmailCard(
                        message: msg,
                        initials: initialsFor(msg.fromName, msg.fromEmail),
                        avatarGradient: avatarGradientFor(msg.fromEmail),
                        timeLabel: _formatShortTime(msg.receivedAtMs, isRu),
                        isSelected: isSel,
                        selectionModeActive: _mobileSelectedIds.isNotEmpty,
                        isRu: isRu,
                        labelText: cat != null ? s.categoryLabel(cat) : null,
                        labelColor:
                            cat != null ? smartCategoryColor(cat) : null,
                        serverLabelNames: resolveServerLabelNames(msg, msgAcc),
                        accountColor: msgAcc != null
                            ? parseAccountColor(msgAcc.colorHex)
                            : null,
                        accountInitials: msgAcc != null
                            ? accountBadgeText(
                                msgAcc.name,
                                msgAcc.email,
                                badgeLabel: msgAcc.badgeLabel,
                              )
                            : null,
                        accountTooltip: msgAcc != null
                            ? '${msgAcc.name} (${msgAcc.email})'
                            : null,
                        onTapCard: () {
                          if (_mobileSelectedIds.isNotEmpty) {
                            setState(() {
                              if (isSel) {
                                _mobileSelectedIds.remove(msg.id);
                              } else {
                                _mobileSelectedIds.add(msg.id);
                              }
                            });
                          } else {
                            _openMobileMessage(
                              msg,
                              notifier,
                              store,
                              queueIds: filtered
                                  .map((m) => m.id)
                                  .toList(growable: false),
                            );
                          }
                        },
                        onToggleSelect: () => setState(() {
                          if (isSel) {
                            _mobileSelectedIds.remove(msg.id);
                          } else {
                            _mobileSelectedIds.add(msg.id);
                          }
                        }),
                        onToggleStar: () => notifier.toggleStar(msg.id),
                        onSwipeArchive: () {
                          final prev = msg.folder;
                          final fromSpam = prev == MailFolder.spam;
                          if (fromSpam) {
                            notifier.markNotSpam(msg.id);
                          } else {
                            notifier.moveToFolder(msg.id, MailFolder.archive);
                          }
                          final messenger = ScaffoldMessenger.maybeOf(context);
                          if (messenger != null) {
                            messenger.hideCurrentSnackBar();
                            messenger.showSnackBar(
                              SnackBar(
                                persist: false,
                                duration: const Duration(seconds: 4),
                                content: Text(
                                  fromSpam
                                      ? (isRu
                                          ? 'Выведено из спама во Входящие · Отправитель добавлен в доверенные'
                                          : 'Moved to Inbox · Sender trusted')
                                      : (isRu
                                          ? 'Письмо перемещено в Архив'
                                          : 'Moved to Archive'),
                                ),
                                action: SnackBarAction(
                                  label: isRu ? 'Отменить' : 'Undo',
                                  onPressed: () =>
                                      notifier.moveToFolder(msg.id, prev),
                                ),
                              ),
                            );
                          }
                        },
                        onSwipeDelete: () => unawaited(
                          _deleteActiveMessage(
                            notifier: notifier,
                            filtered: filtered,
                            message: msg,
                            isRu: isRu,
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),

        // One-Handed Bottom Action Bar (Папки · Поиск · Написать)
        MobileBottomActionBar(
          isRu: isRu,
          searchOpen: _mobileSearchOpen,
          onOpenFolders: openFolders,
          onToggleSearch: () {
            final opening = !_mobileSearchOpen;
            setState(() {
              _mobileSearchOpen = opening;
              if (!opening) {
                _searchCtrl.clear();
                _searchQuery = '';
              }
            });
            if (opening) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _searchFocus.requestFocus();
              });
            }
          },
          onCompose: () => _openCompose(),
        ),
      ],
    );
  }

  Widget _buildUndoSendBanner(
    PendingSend pending,
    MailStoreNotifier notifier,
    AppStrings s,
    bool isRu,
    MailPalette pal,
  ) {
    final leftSec = ((pending.sendAtMs - DateTime.now().millisecondsSinceEpoch) /
            1000)
        .ceil()
        .clamp(0, 30);

    return Material(
      color: Colors.transparent,
      child: FrostedPanel(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        backgroundColor: pal.cardElevated,
        borderColor: pal.accent.withValues(alpha: 0.6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.schedule_send_rounded, color: pal.accent, size: 18),
            const SizedBox(width: 10),
            Text(
              isRu
                  ? 'Отправка через $leftSec сек…'
                  : 'Sending in ${leftSec}s…',
              style: TextStyle(
                color: pal.textPrimary,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
            const SizedBox(width: 12),
            GlassPillButton(
              label: s.undoSend,
              filled: true,
              accent: pal.amber,
              compact: true,
              onTap: () {
                final restored = notifier.cancelPendingSend();
                if (restored != null) {
                  _openCompose(
                    accountId: restored.accountId,
                    to: restored.to.join(', '),
                    subject: restored.subject,
                    body: restored.bodyText,
                    inReplyTo: restored.inReplyTo,
                    threadId: restored.threadId,
                  );
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmEmptyFolder({
    required MailStoreNotifier notifier,
    required MailFolder folder,
    required bool isRu,
  }) async {
    final pal = MailPalette.of(context);
    final isTrash = folder == MailFolder.trash;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.cardElevated,
        title: Text(
          isTrash
              ? (isRu ? 'Очистить корзину?' : 'Empty Trash?')
              : (isRu ? 'Очистить спам?' : 'Empty Spam?'),
          style: TextStyle(color: pal.textTitle),
        ),
        content: Text(
          isTrash
              ? (isRu
                  ? 'Все письма в Корзине будут безвозвратно удалены в MailWing и на почтовом сервере.'
                  : 'All messages in Trash will be permanently deleted in MailWing and on your mail server.')
              : (isRu
                  ? 'Весь Спам будет безвозвратно удалён в MailWing и на почтовом сервере.'
                  : 'All Spam messages will be permanently deleted in MailWing and on your mail server.'),
          style: TextStyle(color: pal.textBody, fontSize: 13.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(isRu ? 'Отмена' : 'Cancel'),
          ),
          FilledButton(
            autofocus: true,
            style: FilledButton.styleFrom(backgroundColor: pal.rose),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(isRu ? 'Удалить навсегда' : 'Delete permanently'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _selectedMessageId = null;
      _pinnedInUnreadId = null;
      _mobileReadingOpen = false;
      _mobileReadingQueueIds = const [];
    });
    await notifier.emptyFolder(folder, accountId: _selectedAccountId);
  }

  Widget _buildLoadOlderFooter({
    required MailStoreState store,
    required MailStoreNotifier notifier,
    required bool isRu,
    required MailPalette pal,
    required bool isMobile,
  }) {
    final customSel = _selectedCustomFolder;
    final activeRealCount =
        store.accounts.where((a) => !a.isDemo && a.enabled).length;
    final multiMailboxLoad = customSel == null &&
        _selectedAccountId == null &&
        activeRealCount > 1;
    final targetAccountId = customSel?.accountId ?? _selectedAccountId;
    final targetFolder = customSel != null ? MailFolder.custom : _folder;
    final isHistoryComplete = store.isFolderHistoryComplete(
      accountId: targetAccountId,
      folder: targetFolder,
      customFolderPath: customSel?.path,
    );
    final isMailboxComplete = store.isFullMailboxHistoryComplete(
      accountId: targetAccountId,
    );
    final activeLoadJob = store.loadOlderJobFor(targetAccountId);
    final isLoadingHere = activeLoadJob != null;
    final isLoadingAllHere = activeLoadJob?.loadAll ?? false;
    final isFullMailboxHere = activeLoadJob?.fullMailbox ?? false;
    final loadedHere = activeLoadJob?.loaded ?? 0;
    final batchLabel = multiMailboxLoad
        ? (isRu ? 'Загрузить старые (+100 / ящик)' : 'Load older (+100 / mailbox)')
        : (isRu ? 'Загрузить старые (+100)' : 'Load older (+100)');
    final allLabel = isRu ? 'Скачать всю почту' : 'Download all mail';
    final progressLabel = (isFullMailboxHere &&
            (activeLoadJob?.currentFolderLabel.isNotEmpty ?? false))
        ? (isRu
            ? 'Вся почта: ${activeLoadJob!.currentFolderLabel} (${activeLoadJob.completedFolders + 1}/${activeLoadJob.totalFolders}) · +$loadedHere'
            : 'All mail: ${activeLoadJob!.currentFolderLabel} (${activeLoadJob.completedFolders + 1}/${activeLoadJob.totalFolders}) · +$loadedHere')
        : (isLoadingAllHere
            ? (isRu
                ? 'Загружаем все старые… (+$loadedHere)'
                : 'Loading all older… (+$loadedHere)')
            : (isRu ? 'Загружаем старые письма…' : 'Loading older emails…'));
    final isSyncingScope = targetAccountId == null
        ? store.isSyncing
        : store.syncingAccountIds.contains(targetAccountId);
    final busy = isLoadingHere || (isMobile && isSyncingScope);

    return Padding(
      padding: EdgeInsets.symmetric(vertical: isMobile ? 8 : 12, horizontal: 8),
      child: Center(
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!isLoadingHere && isHistoryComplete) ...[
              Row(
                key: const Key('folder_history_complete_label'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.check_circle_outline_rounded,
                    size: 14.5,
                    color: pal.emerald,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    isMailboxComplete
                        ? (isRu
                            ? 'Вся почта загружена'
                            : 'Full mailbox loaded')
                        : (isRu
                            ? 'Вся история папки загружена'
                            : 'Full folder history loaded'),
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      color: pal.textMeta,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
              TextButton(
                key: const Key('recheck_folder_history_btn'),
                onPressed: busy
                    ? null
                    : () => isMailboxComplete
                        ? notifier.loadAllMailboxHistory(
                            accountId: targetAccountId,
                            forceRecheck: true,
                          )
                        : notifier.loadOlderMessages(
                            accountId: targetAccountId,
                            folder: targetFolder,
                            customFolderPath: customSel?.path,
                          ),
                style: TextButton.styleFrom(
                  foregroundColor: pal.accent,
                  minimumSize: const Size(0, 26),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(
                  isRu ? 'Проверить снова' : 'Check again',
                  maxLines: 1,
                  softWrap: false,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (!isMailboxComplete)
                GlassPillButton(
                  key: isMobile ? null : const Key('load_all_older_btn'),
                  icon: Icons.cloud_download_outlined,
                  label: allLabel,
                  accent: pal.emerald,
                  compact: true,
                  onTap: busy
                      ? null
                      : () => notifier.loadAllMailboxHistory(
                            accountId: targetAccountId,
                          ),
                ),
            ] else if (!isLoadingHere) ...[
              GlassPillButton(
                icon: Icons.history_rounded,
                label: batchLabel,
                accent: pal.accent,
                compact: true,
                onTap: busy
                    ? null
                    : () => notifier.loadOlderMessages(
                          accountId: targetAccountId,
                          folder: targetFolder,
                          customFolderPath: customSel?.path,
                        ),
              ),
              GlassPillButton(
                key: isMobile ? null : const Key('load_all_older_btn'),
                icon: Icons.cloud_download_outlined,
                label: allLabel,
                accent: pal.emerald,
                compact: true,
                onTap: busy
                    ? null
                    : () => notifier.loadAllMailboxHistory(
                          accountId: targetAccountId,
                        ),
              ),
            ] else ...[
              GlassPillButton(
                icon: Icons.downloading_rounded,
                label: progressLabel,
                accent: pal.accent,
                compact: true,
                onTap: null,
              ),
              if (isLoadingAllHere)
                GlassPillButton(
                  key: isMobile ? null : const Key('stop_load_older_btn'),
                  icon: Icons.stop_rounded,
                  label: isRu ? 'Остановить' : 'Stop',
                  accent: pal.rose,
                  compact: true,
                  onTap: () =>
                      notifier.cancelLoadOlder(accountId: targetAccountId),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildListSectionHeader({
    required String label,
    required int count,
    required Color accent,
    required MailPalette pal,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 6),
      decoration: BoxDecoration(
        color: pal.hoverBg,
        border: Border(bottom: BorderSide(color: pal.hairline)),
      ),
      child: Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            '$label · $count',
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              color: accent,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.7,
            ),
          ),
        ],
      ),
    );
  }

  IconData _folderIcon(MailFolder f) => switch (f) {
        MailFolder.inbox => Icons.inbox_rounded,
        MailFolder.starred => Icons.star_outline_rounded,
        MailFolder.snoozed => Icons.schedule_rounded,
        MailFolder.sent => Icons.send_outlined,
        MailFolder.drafts => Icons.edit_note_rounded,
        MailFolder.archive => Icons.archive_outlined,
        MailFolder.spam => Icons.warning_amber_rounded,
        MailFolder.trash => Icons.delete_outline_rounded,
        MailFolder.custom => Icons.label_outline_rounded,
      };

  String _categoryExplanation(SmartCategory cat, bool isRu) {
    final name = AppStrings(isRu).categoryLabel(cat);
    return switch (cat) {
      SmartCategory.priority => isRu
          ? 'ИИ-метка «$name»: важное или личное письмо'
          : 'AI label "$name": priority or personal message',
      SmartCategory.action => isRu
          ? 'ИИ-метка «$name»: письмо требует ответа или действия'
          : 'AI label "$name": action or reply needed',
      SmartCategory.finance => isRu
          ? 'ИИ-метка «$name»: чек, оплата, счёт или банк'
          : 'AI label "$name": receipt, invoice, or bank alert',
      SmartCategory.updates => isRu
          ? 'ИИ-метка «$name»: автоматическое уведомление сервиса или устройства'
          : 'AI label "$name": automated notification from service or device',
      SmartCategory.newsletters => isRu
          ? 'ИИ-метка «$name»: рассылка, новости или промо'
          : 'AI label "$name": newsletter, digest, or promo',
      SmartCategory.all => name,
    };
  }

  Future<MailCustomFolder?> _promptCreateCustomLabel(
    MailStoreState store,
    MailStoreNotifier notifier, {
    required bool isRu,
    String? preferredAccountId,
  }) async {
    final realAccounts = store.accounts.where((a) => !a.isDemo).toList();
    if (realAccounts.isEmpty) return null;

    var chosenAccId =
        preferredAccountId ?? _selectedAccountId ?? realAccounts.first.id;
    if (!realAccounts.any((a) => a.id == chosenAccId)) {
      chosenAccId = realAccounts.first.id;
    }

    final ctrl = TextEditingController();
    final created = await showDialog<MailCustomFolder?>(
      context: context,
      builder: (ctx) {
        final pal = MailPalette.of(ctx);
        var busy = false;
        return StatefulBuilder(
          builder: (ctx, setLocal) => AlertDialog(
            backgroundColor: pal.cardBg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: pal.border),
            ),
            title: Text(
              isRu ? 'Создать ярлык почты' : 'Create mail label',
              style: TextStyle(color: pal.textTitle, fontSize: 16),
            ),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (realAccounts.length > 1) ...[
                    DropdownButtonFormField<String>(
                      initialValue: chosenAccId,
                      decoration: InputDecoration(
                        labelText: isRu ? 'Почтовый ящик' : 'Mailbox account',
                        isDense: true,
                      ),
                      items: [
                        for (final a in realAccounts)
                          DropdownMenuItem(
                            value: a.id,
                            child: Text(
                              '${a.name} (${a.email})',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: busy
                          ? null
                          : (val) {
                              if (val != null) {
                                setLocal(() => chosenAccId = val);
                              }
                            },
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextField(
                    controller: ctrl,
                    autofocus: true,
                    enabled: !busy,
                    decoration: InputDecoration(
                      labelText: isRu ? 'Название ярлыка' : 'Label name',
                      hintText: isRu
                          ? 'Например: Камеры / Важное'
                          : 'e.g. Cameras / Receipts',
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: busy ? null : () => Navigator.of(ctx).pop(null),
                child: Text(isRu ? 'Отмена' : 'Cancel'),
              ),
              FilledButton(
                onPressed: busy
                    ? null
                    : () async {
                        final name = ctrl.text.trim();
                        if (name.isEmpty) return;
                        setLocal(() => busy = true);
                        final folder = await notifier.createCustomLabel(
                          chosenAccId,
                          name,
                        );
                        if (ctx.mounted) {
                          Navigator.of(ctx).pop(folder);
                        }
                      },
                child: busy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(isRu ? 'Создать' : 'Create'),
              ),
            ],
          ),
        );
      },
    );
    ctrl.dispose();
    return created;
  }

  Future<void> _promptApplyLabelDialog(
    MailStoreState store,
    MailStoreNotifier notifier,
    Set<String> targetIds, {
    required bool isRu,
    VoidCallback? onApplied,
  }) async {
    if (targetIds.isEmpty) return;
    final selectedMsgs =
        store.messages.where((m) => targetIds.contains(m.id)).toList();
    if (selectedMsgs.isEmpty) return;
    final accountId = selectedMsgs.first.accountId;
    var acc = store.accounts.where((a) => a.id == accountId).firstOrNull;
    if (acc == null || acc.isDemo) return;

    var moveOutOfCurrent = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final pal = MailPalette.of(ctx);
        var busy = false;
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            final labels = acc?.customFolders ?? const <MailCustomFolder>[];
            return AlertDialog(
              backgroundColor: pal.cardBg,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: pal.border),
              ),
              title: Row(
                children: [
                  Expanded(
                    child: Text(
                      isRu
                          ? 'Ярлык для писем (${selectedMsgs.length})'
                          : 'Apply label (${selectedMsgs.length})',
                      style: TextStyle(color: pal.textTitle, fontSize: 16),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: busy
                        ? null
                        : () async {
                            final created = await _promptCreateCustomLabel(
                              ref.read(mailStoreProvider),
                              notifier,
                              isRu: isRu,
                              preferredAccountId: accountId,
                            );
                            if (created != null && ctx.mounted) {
                              final updatedStore = ref.read(mailStoreProvider);
                              setLocal(() {
                                acc = updatedStore.accounts
                                    .where((a) => a.id == accountId)
                                    .firstOrNull;
                              });
                            }
                          },
                    icon: const Icon(Icons.add_rounded, size: 16),
                    label: Text(
                      isRu ? 'Новый' : 'New',
                      maxLines: 1,
                      softWrap: false,
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    CheckboxListTile(
                      value: moveOutOfCurrent,
                      onChanged: busy
                          ? null
                          : (v) =>
                              setLocal(() => moveOutOfCurrent = v ?? false),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        isRu
                            ? 'Переместить из текущей папки'
                            : 'Move out of current folder',
                        style: TextStyle(color: pal.textPrimary, fontSize: 13),
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (labels.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          isRu
                              ? 'В этом ящике ещё нет пользовательских ярлыков. Нажмите «Новый», чтобы создать.'
                              : 'No custom labels in this account yet. Click "New" to create one.',
                          style: TextStyle(color: pal.textMeta, fontSize: 12.5),
                        ),
                      )
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 280),
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: labels.length,
                          itemBuilder: (_, i) {
                            final cf = labels[i];
                            return ListTile(
                              dense: true,
                              leading: Icon(
                                Icons.label_outline_rounded,
                                size: 18,
                                color: pal.accent,
                              ),
                              title: Text(
                                cf.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: pal.textTitle,
                                  fontSize: 13,
                                ),
                              ),
                              trailing: cf.unreadCount > 0
                                  ? Text(
                                      '${cf.unreadCount}',
                                      style: TextStyle(
                                        color: pal.textMeta,
                                        fontSize: 11.5,
                                      ),
                                    )
                                  : null,
                              onTap: busy
                                  ? null
                                  : () async {
                                      setLocal(() => busy = true);
                                      await notifier.applyLabelToMessages(
                                        targetIds,
                                        cf,
                                        moveOutOfCurrent: moveOutOfCurrent,
                                      );
                                      if (ctx.mounted) {
                                        Navigator.of(ctx).pop();
                                      }
                                      onApplied?.call();
                                    },
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: busy ? null : () => Navigator.of(ctx).pop(),
                  child: Text(isRu ? 'Закрыть' : 'Close'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _confirmBulkDelete({
    required MailStoreNotifier notifier,
    required Set<String> ids,
    required bool isRu,
  }) async {
    if (ids.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final pal = MailPalette.of(ctx);
        return AlertDialog(
          backgroundColor: pal.cardBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: pal.border),
          ),
          title: Text(
            isRu
                ? 'Удалить письма (${ids.length})?'
                : 'Delete ${ids.length} messages?',
            style: TextStyle(color: pal.textTitle, fontSize: 16),
          ),
          content: Text(
            isRu
                ? 'Выбранные письма будут перемещены в Корзину (или удалены навсегда, если они уже в Корзине/Спаме).'
                : 'Selected messages will be moved to Trash (or permanently deleted if already in Trash/Spam).',
            style: TextStyle(color: pal.textBody, fontSize: 13),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(isRu ? 'Отмена' : 'Cancel'),
            ),
            FilledButton(
              key: const Key('confirm_bulk_delete_btn'),
              autofocus: true,
              style: FilledButton.styleFrom(backgroundColor: pal.rose),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(isRu ? 'Удалить' : 'Delete'),
            ),
          ],
        );
      },
    );
    if (confirmed != true) return;
    setState(() {
      _desktopSelectedIds.removeAll(ids);
      if (_desktopSelectedIds.isEmpty) _desktopSelectionAnchorId = null;
      if (_selectedMessageId != null && ids.contains(_selectedMessageId)) {
        _selectedMessageId = null;
      }
    });
    await notifier.bulkDeleteMessages(ids);
  }

  Future<void> _showMessageContextMenu({
    required BuildContext context,
    required Offset globalPosition,
    required MailMessage msg,
    required List<MailMessage> visibleMessages,
    required MailStoreState store,
    required MailStoreNotifier notifier,
    required bool isRu,
  }) async {
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    final pal = MailPalette.of(context);

    final useGroupSelection =
        _desktopSelectedIds.isNotEmpty && _desktopSelectedIds.contains(msg.id);
    final activeIds =
        useGroupSelection ? Set<String>.from(_desktopSelectedIds) : {msg.id};
    final similarIds = findSimilarMessageIds(msg, visibleMessages);
    final senderIds = findSameSenderMessageIds(msg, visibleMessages);
    final anyUnread =
        store.messages.any((m) => activeIds.contains(m.id) && !m.isRead);
    final countTag = activeIds.length > 1 ? ' (${activeIds.length})' : '';
    final canRefetch = activeIds.length == 1 && _canRefetchFromServer(msg, store);

    PopupMenuItem<String> item(
      String value,
      IconData icon,
      String text, {
      Color? color,
    }) {
      return PopupMenuItem<String>(
        value: value,
        height: 36,
        child: Row(
          children: [
            Icon(icon, size: 16, color: color ?? pal.textBody),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color ?? pal.textTitle,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final choice = await showMenu<String>(
      context: context,
      color: pal.cardBg,
      position: RelativeRect.fromRect(
        Rect.fromPoints(globalPosition, globalPosition),
        Offset.zero & overlay.size,
      ),
      items: <PopupMenuEntry<String>>[
        item(
          'select_similar',
          Icons.auto_awesome_motion_rounded,
          isRu
              ? 'Выделить все похожие (${similarIds.length})'
              : 'Select all similar (${similarIds.length})',
          color: pal.accent,
        ),
        item(
          'select_sender',
          Icons.person_search_outlined,
          isRu
              ? 'Выделить все от отправителя (${senderIds.length})'
              : 'Select all from sender (${senderIds.length})',
        ),
        item(
          'search_sender',
          Icons.search_rounded,
          isRu ? 'Найти все от отправителя' : 'Search from this sender',
        ),
        const PopupMenuDivider(height: 8),
        if (store.realAccountCount > 0) ...[
          item(
            'apply_label',
            Icons.label_outline_rounded,
            isRu
                ? 'Назначить ярлык$countTag…'
                : 'Apply label$countTag…',
            color: pal.accent,
          ),
          item(
            'create_label',
            Icons.new_label_outlined,
            isRu ? 'Создать новый ярлык…' : 'Create new label…',
          ),
          const PopupMenuDivider(height: 8),
        ],
        if (activeIds.length == 1) ...[
          item(
            'reply',
            Icons.reply_rounded,
            isRu ? 'Ответить' : 'Reply',
          ),
          item(
            'forward',
            Icons.forward_rounded,
            isRu ? 'Переслать' : 'Forward',
          ),
          if (canRefetch)
            item(
              'refetch',
              Icons.cloud_sync_outlined,
              isRu
                  ? 'Докачать фото/вложения с сервера'
                  : 'Reload attachments from server',
              color: pal.emerald,
            ),
          const PopupMenuDivider(height: 8),
        ],
        item(
          'toggle_read',
          anyUnread
              ? Icons.mark_email_read_outlined
              : Icons.mark_email_unread_outlined,
          anyUnread
              ? (isRu
                  ? 'Отметить прочитанным$countTag'
                  : 'Mark as read$countTag')
              : (isRu
                  ? 'Отметить непрочитанным$countTag'
                  : 'Mark as unread$countTag'),
        ),
        item(
          'toggle_star',
          msg.isStarred ? Icons.star_outline_rounded : Icons.star_rounded,
          msg.isStarred
              ? (isRu ? 'Снять звёздочку' : 'Remove star')
              : (isRu ? 'Пометить звёздочкой' : 'Add star'),
        ),
        if (msg.folder == MailFolder.trash)
          item(
            'restore_inbox',
            Icons.restore_from_trash_outlined,
            isRu
                ? 'Восстановить во Входящие$countTag'
                : 'Restore to Inbox$countTag',
          ),
        item(
          'archive',
          Icons.archive_outlined,
          isRu ? 'В архив$countTag' : 'Archive$countTag',
        ),
        item(
          'spam',
          Icons.report_gmailerrorred_outlined,
          isRu ? 'В спам$countTag' : 'Report spam$countTag',
        ),
        const PopupMenuDivider(height: 8),
        item(
          'delete',
          Icons.delete_outline_rounded,
          isRu ? 'Удалить$countTag' : 'Delete$countTag',
          color: pal.rose,
        ),
      ],
    );

    if (choice == null || !mounted) return;
    switch (choice) {
      case 'select_similar':
        setState(() {
          _desktopSelectedIds.addAll(similarIds);
          _desktopSelectionAnchorId = msg.id;
          _selectedMessageId = msg.id;
        });
      case 'select_sender':
        setState(() {
          _desktopSelectedIds.addAll(senderIds);
          _desktopSelectionAnchorId = msg.id;
          _selectedMessageId = msg.id;
        });
      case 'search_sender':
        _searchCtrl.text = msg.fromEmail;
        setState(() => _searchQuery = msg.fromEmail.toLowerCase());
      case 'apply_label':
        await _promptApplyLabelDialog(
          store,
          notifier,
          activeIds,
          isRu: isRu,
        );
      case 'create_label':
        final created = await _promptCreateCustomLabel(
          store,
          notifier,
          isRu: isRu,
          preferredAccountId: msg.accountId,
        );
        if (created != null && mounted) {
          await notifier.applyLabelToMessages(activeIds, created);
        }
      case 'reply':
        _openCompose(
          accountId: msg.accountId,
          to: msg.fromEmail,
          subject: msg.subject.toLowerCase().startsWith('re:')
              ? msg.subject
              : 'Re: ${msg.subject}',
          threadId: msg.threadId,
        );
      case 'forward':
        _openCompose(
          accountId: msg.accountId,
          subject: 'Fwd: ${msg.subject}',
          body: '\n\n---------- Forwarded message ----------\n'
              'From: ${msg.fromName} <${msg.fromEmail}>\n'
              'Subject: ${msg.subject}\n\n'
              '${msg.bodyText}',
        );
      case 'refetch':
        await notifier.refetchMessageAttachments(msg.id);
      case 'toggle_read':
        await notifier.bulkSetReadMessages(activeIds, anyUnread);
      case 'toggle_star':
        await notifier.bulkSetStarMessages(activeIds, !msg.isStarred);
      case 'restore_inbox':
        setState(() {
          _desktopSelectedIds.removeAll(activeIds);
          if (_desktopSelectedIds.isEmpty) _desktopSelectionAnchorId = null;
        });
        await notifier.bulkMoveToFolder(activeIds, MailFolder.inbox);
      case 'archive':
        setState(() {
          _desktopSelectedIds.removeAll(activeIds);
          if (_desktopSelectedIds.isEmpty) _desktopSelectionAnchorId = null;
        });
        await notifier.bulkMoveToFolder(activeIds, MailFolder.archive);
      case 'spam':
        setState(() {
          _desktopSelectedIds.removeAll(activeIds);
          if (_desktopSelectedIds.isEmpty) _desktopSelectionAnchorId = null;
        });
        await notifier.bulkMoveToFolder(activeIds, MailFolder.spam);
      case 'delete':
        if (activeIds.length > 1) {
          await _confirmBulkDelete(
            notifier: notifier,
            ids: activeIds,
            isRu: isRu,
          );
        } else {
          final filtered = _filteredMessages(store);
          await _deleteActiveMessage(
            notifier: notifier,
            filtered: filtered,
            message: msg,
            isRu: isRu,
          );
        }
    }
  }
}

class _SidebarNavRow extends StatelessWidget {
  final IconData icon;
  final Color? iconColorOverride;
  final String label;
  final int badgeCount;
  final int totalCount;
  final String? countTooltip;
  final Color? accountBadgeColor;
  final String? accountBadgeInitials;
  final String? accountBadgeTooltip;
  final bool active;
  final bool collapsed;
  final VoidCallback onTap;

  const _SidebarNavRow({
    super.key,
    required this.icon,
    this.iconColorOverride,
    required this.label,
    required this.badgeCount,
    this.totalCount = 0,
    this.countTooltip,
    this.accountBadgeColor,
    this.accountBadgeInitials,
    this.accountBadgeTooltip,
    required this.active,
    required this.collapsed,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final row = InkWell(
      canRequestFocus: false,
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      hoverColor: pal.hoverBg,
      child: Container(
        height: 35,
        margin: const EdgeInsets.symmetric(vertical: 1),
        decoration: BoxDecoration(
          color: active ? pal.chipBg : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            if (active)
              Positioned(
                left: 0,
                child: Container(
                  width: 3,
                  height: 16,
                  decoration: BoxDecoration(
                    color: pal.accent,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 10),
              child: Row(
                mainAxisAlignment: collapsed
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  Icon(
                    icon,
                    size: 17,
                    color: iconColorOverride ??
                        (active ? pal.accent : pal.textMeta),
                  ),
                  if (!collapsed) ...[
                    const SizedBox(width: 11),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: active ? pal.textTitle : pal.textBody,
                          fontSize: 12.5,
                          fontWeight:
                              active ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (badgeCount > 0) ...[
                      Tooltip(
                        message: countTooltip ?? '',
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: pal.accent,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '$badgeCount',
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              color: pal.onAccent,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (totalCount > badgeCount) ...[
                        const SizedBox(width: 4),
                        Tooltip(
                          message: countTooltip ?? '',
                          child: Text(
                            '/$totalCount',
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              color: pal.textMuted,
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ] else if (totalCount > 0)
                      Tooltip(
                        message: countTooltip ?? '',
                        child: Text(
                          '$totalCount',
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            color: pal.textMeta,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      ),
                    if (accountBadgeColor != null) ...[
                      if (badgeCount > 0 || totalCount > 0)
                        const SizedBox(width: 6),
                      Tooltip(
                        message: accountBadgeTooltip ?? '',
                        child: Container(
                          key: const Key('sidebar_account_badge'),
                          width: 17,
                          height: 17,
                          padding: const EdgeInsets.symmetric(horizontal: 1.5),
                          decoration: BoxDecoration(
                            color: accountBadgeColor,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: pal.isDark
                                  ? const Color(0x44FFFFFF)
                                  : const Color(0x33000000),
                              width: 0.8,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              accountBadgeInitials ?? '',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                color: accountBadgeForeground(
                                  accountBadgeColor!,
                                ),
                                fontSize: 7.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.2,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return collapsed ? Tooltip(message: label, child: row) : row;
  }
}

class _SidebarLabelRow extends StatelessWidget {
  final Color color;
  final String label;
  final bool active;
  final bool collapsed;
  final VoidCallback onTap;

  const _SidebarLabelRow({
    required this.color,
    required this.label,
    required this.active,
    required this.collapsed,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final row = InkWell(
      canRequestFocus: false,
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      hoverColor: pal.hoverBg,
      child: Container(
        height: 31,
        margin: const EdgeInsets.symmetric(vertical: 1),
        padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 10),
        decoration: BoxDecoration(
          color: active ? pal.chipBg : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisAlignment:
              collapsed ? MainAxisAlignment.center : MainAxisAlignment.start,
          children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            if (!collapsed) ...[
              const SizedBox(width: 11),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: active ? pal.textTitle : pal.textBody,
                    fontSize: 12.5,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    return collapsed ? Tooltip(message: label, child: row) : row;
  }
}

class _AccountDropdownRow extends StatelessWidget {
  final String initials;
  final List<Color> gradient;
  final String title;
  final String subtitle;
  final bool selected;
  final int unreadCount;
  final bool hasError;
  final VoidCallback onTap;

  const _AccountDropdownRow({
    required this.initials,
    required this.gradient,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.unreadCount,
    this.hasError = false,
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
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
        child: Row(
          children: [
            Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.bottomLeft,
                  end: Alignment.topRight,
                  colors: gradient,
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                initials,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: pal.textTitle,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: hasError ? pal.rose : pal.textMeta,
                      fontSize: 10.5,
                    ),
                  ),
                ],
              ),
            ),
            if (selected)
              Icon(Icons.check_rounded, size: 15, color: pal.accent)
            else if (unreadCount > 0)
              Text(
                '$unreadCount',
                style: TextStyle(
                  color: pal.textMeta,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _EmailListRow extends StatefulWidget {
  final MailMessage message;
  final String initials;
  final List<Color> avatarGradient;
  final String timeLabel;
  final bool selected;
  final bool isMultiSelected;
  final String? tagLabel;
  final Color? tagColor;
  final String? tagTooltip;
  final List<String> serverLabelNames;
  final Color? accountColor;
  final String? accountInitials;
  final String? accountTooltip;
  final VoidCallback onTap;
  final GestureTapDownCallback? onSecondaryTapDown;
  final VoidCallback onToggleStar;

  const _EmailListRow({
    super.key,
    required this.message,
    required this.initials,
    required this.avatarGradient,
    required this.timeLabel,
    required this.selected,
    this.isMultiSelected = false,
    this.tagLabel,
    this.tagColor,
    this.tagTooltip,
    this.serverLabelNames = const [],
    this.accountColor,
    this.accountInitials,
    this.accountTooltip,
    required this.onTap,
    this.onSecondaryTapDown,
    required this.onToggleStar,
  });

  @override
  State<_EmailListRow> createState() => _EmailListRowState();
}

class _EmailListRowState extends State<_EmailListRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final msg = widget.message;
    final unread = !msg.isRead;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onSecondaryTapDown: widget.onSecondaryTapDown,
        child: Container(
          decoration: BoxDecoration(
            color: widget.isMultiSelected
                ? pal.accent.withValues(alpha: pal.isDark ? 0.22 : 0.14)
                : (widget.selected
                    ? pal.selectedRowBg
                    : (_hovered ? pal.hoverBg : Colors.transparent)),
            border: Border(bottom: BorderSide(color: pal.hairline)),
          ),
          child: Stack(
            children: [
              // 3px left accent indicator on selected row (exact Win11 prototype!)
              if (widget.selected || widget.isMultiSelected)
                Positioned(
                  left: 0,
                  top: 8,
                  bottom: 8,
                  child: Container(
                    width: 3,
                    decoration: BoxDecoration(
                      color: pal.accent,
                      borderRadius: const BorderRadius.horizontal(
                        right: Radius.circular(3),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 36px Gradient Avatar + Unread Blue Dot Badge
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: widget.isMultiSelected ? pal.accent : null,
                              gradient: widget.isMultiSelected
                                  ? null
                                  : LinearGradient(
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                      colors: widget.avatarGradient,
                                    ),
                            ),
                            alignment: Alignment.center,
                            child: widget.isMultiSelected
                                ? const Icon(
                                    Icons.check_rounded,
                                    size: 18,
                                    color: Colors.white,
                                  )
                                : Text(
                                    widget.initials,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                          ),
                          if (unread)
                            Positioned(
                              left: -3,
                              top: -2,
                              child: Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: pal.accent,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: pal.isDark
                                        ? const Color(0xFF272727)
                                        : Colors.white,
                                    width: 1.8,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Row 1: Sender + Attachment icon + Time
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  msg.fromName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color:
                                        unread ? pal.textTitle : pal.textBody,
                                    fontSize: 12.5,
                                    fontWeight: unread
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                              if (msg.attachments.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(
                                    left: 6,
                                    right: 4,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.attach_file_rounded,
                                        size: 13.5,
                                        color: pal.textMuted,
                                      ),
                                      if (msg.attachments.length > 1)
                                        Text(
                                          '${msg.attachments.length}',
                                          maxLines: 1,
                                          softWrap: false,
                                          style: TextStyle(
                                            color: pal.textMuted,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              Text(
                                widget.timeLabel,
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  color: unread ? pal.accent : pal.textMuted,
                                  fontSize: 11,
                                  fontWeight: unread
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2.5),
                          // Row 2: Subject
                          Text(
                            msg.subject,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: unread ? pal.textPrimary : pal.textBody,
                              fontSize: 12,
                              fontWeight:
                                  unread ? FontWeight.w600 : FontWeight.w400,
                            ),
                          ),
                          const SizedBox(height: 3),
                          // Row 3: Snippet + Category dot + Hover/Active Star
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  msg.aiAnalysis?.tldr ?? msg.snippet,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: pal.textMeta,
                                    fontSize: 11.2,
                                  ),
                                ),
                              ),
                              if (widget.serverLabelNames.isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Tooltip(
                                  message: widget.serverLabelNames.join(', '),
                                  waitDuration:
                                      const Duration(milliseconds: 250),
                                  child: Container(
                                    key: Key('email_server_label_${msg.id}'),
                                    constraints:
                                        const BoxConstraints(maxWidth: 108),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5.5,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: pal.accent.withValues(
                                        alpha: pal.isDark ? 0.16 : 0.10,
                                      ),
                                      borderRadius: BorderRadius.circular(5),
                                      border: Border.all(
                                        color: pal.accent.withValues(
                                          alpha: 0.35,
                                        ),
                                        width: 0.8,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.label_outline_rounded,
                                          size: 10,
                                          color: pal.accent,
                                        ),
                                        const SizedBox(width: 3),
                                        Flexible(
                                          child: Text(
                                            widget.serverLabelNames.length > 1
                                                ? '${widget.serverLabelNames.first} +${widget.serverLabelNames.length - 1}'
                                                : widget.serverLabelNames.first,
                                            maxLines: 1,
                                            softWrap: false,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: pal.textTitle,
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.w600,
                                              height: 1.1,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                              if (widget.tagLabel != null &&
                                  widget.tagColor != null) ...[
                                const SizedBox(width: 6),
                                Tooltip(
                                  message:
                                      widget.tagTooltip ?? widget.tagLabel!,
                                  waitDuration:
                                      const Duration(milliseconds: 250),
                                  child: Container(
                                    key: Key('email_category_badge_${msg.id}'),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: widget.tagColor!.withValues(
                                        alpha: pal.isDark ? 0.22 : 0.14,
                                      ),
                                      borderRadius: BorderRadius.circular(5),
                                      border: Border.all(
                                        color: widget.tagColor!
                                            .withValues(alpha: 0.45),
                                        width: 0.8,
                                      ),
                                    ),
                                    child: Text(
                                      widget.tagLabel!,
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        color: pal.isDark
                                            ? Color.lerp(
                                                widget.tagColor!,
                                                Colors.white,
                                                0.28,
                                              )
                                            : Color.lerp(
                                                widget.tagColor!,
                                                Colors.black,
                                                0.25,
                                              ),
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w600,
                                        height: 1.1,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                              if (msg.isStarred || _hovered) ...[
                                const SizedBox(width: 6),
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: widget.onToggleStar,
                                  child: Icon(
                                    msg.isStarred
                                        ? Icons.star_rounded
                                        : Icons.star_outline_rounded,
                                    size: 15,
                                    color: msg.isStarred
                                        ? pal.amber
                                        : pal.textMuted,
                                  ),
                                ),
                              ],
                              if (widget.accountColor != null) ...[
                                const SizedBox(width: 6),
                                Tooltip(
                                  message: widget.accountTooltip ?? '',
                                  child: Container(
                                    key: Key('email_account_badge_${msg.id}'),
                                    width: 18,
                                    height: 18,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: widget.accountColor,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: pal.isDark
                                            ? const Color(0x44FFFFFF)
                                            : const Color(0x33000000),
                                        width: 0.9,
                                      ),
                                    ),
                                    alignment: Alignment.center,
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        widget.accountInitials ?? '',
                                        maxLines: 1,
                                        softWrap: false,
                                        style: TextStyle(
                                          color: accountBadgeForeground(
                                            widget.accountColor!,
                                          ),
                                          fontSize: 7.5,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: -0.2,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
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
  }
}
