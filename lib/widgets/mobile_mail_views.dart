import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../models/mail_models.dart';
import '../theme/app_theme.dart';
import 'glass_widgets.dart';

/// Quick filter chips used in the mobile Inbox header (matches mailwing_mobile.html).
enum MobileQuickFilter { all, unread, starred, attachments }

/// Mobile top header matching `mailwing_mobile.html` (`normalHeader` + `multiSelectHeader`):
/// - MailWing logo card + Folder title + unread pill + tappable account selector
/// - Sync, Mark-all-read, Dark/Light theme toggle
/// - Collapsible Search input with Win11 accent focus underline
/// - Quick filter pills (`Все`, `Непрочитанные`, `★ Важные`, `📎 С файлами`)
/// - Contextual multi-select bar when 1+ emails are selected via avatar tap
class MobileInboxHeader extends StatelessWidget {
  final String folderTitle;
  final int unreadBadge;
  final String accountSubtitle;
  final bool isRu;
  final bool isDark;
  final bool isSyncing;
  final bool searchOpen;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final ValueChanged<String> onSearchChanged;
  final VoidCallback onClearSearch;
  final MobileQuickFilter activeFilter;
  final ValueChanged<MobileQuickFilter> onFilterChanged;
  final int selectedCount;
  final bool isSpamFolder;
  final bool isTrashFolder;
  final VoidCallback onOpenFoldersSheet;
  final VoidCallback onSync;
  final VoidCallback onMarkAllRead;
  final VoidCallback onToggleTheme;
  final VoidCallback onCancelMultiSelect;
  final VoidCallback onBulkToggleRead;
  final VoidCallback onBulkArchive;
  final VoidCallback onBulkDelete;
  final VoidCallback? onBulkSelectSimilar;
  final VoidCallback? onBulkApplyLabel;
  final bool hasRealAccounts;
  final bool isLoadingOlder;
  final int loadingOlderLoaded;
  final VoidCallback? onLoadFullHistory;
  final VoidCallback? onLoadOlderBatch;
  final VoidCallback? onCancelLoadOlder;

  const MobileInboxHeader({
    super.key,
    required this.folderTitle,
    required this.unreadBadge,
    required this.accountSubtitle,
    required this.isRu,
    required this.isDark,
    required this.isSyncing,
    required this.searchOpen,
    required this.searchController,
    required this.searchFocusNode,
    required this.onSearchChanged,
    required this.onClearSearch,
    required this.activeFilter,
    required this.onFilterChanged,
    required this.selectedCount,
    this.isSpamFolder = false,
    this.isTrashFolder = false,
    required this.onOpenFoldersSheet,
    required this.onSync,
    required this.onMarkAllRead,
    required this.onToggleTheme,
    required this.onCancelMultiSelect,
    required this.onBulkToggleRead,
    required this.onBulkArchive,
    required this.onBulkDelete,
    this.onBulkSelectSimilar,
    this.onBulkApplyLabel,
    this.hasRealAccounts = false,
    this.isLoadingOlder = false,
    this.loadingOlderLoaded = 0,
    this.onLoadFullHistory,
    this.onLoadOlderBatch,
    this.onCancelLoadOlder,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);

    if (selectedCount > 0) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: pal.isDark ? const Color(0xFF2B2B2B) : const Color(0xFF0078D4),
          border: Border(bottom: BorderSide(color: pal.hairline)),
        ),
        child: Row(
          children: [
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: onCancelMultiSelect,
              icon: const Icon(Icons.close_rounded, color: Colors.white, size: 20),
            ),
            Text(
              isRu ? 'Выбрано: $selectedCount' : 'Selected: $selectedCount',
              maxLines: 1,
              softWrap: false,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w700,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const Spacer(),
            if (onBulkSelectSimilar != null)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: isRu ? 'Выделить похожие' : 'Select similar',
                onPressed: onBulkSelectSimilar,
                icon: const Icon(
                  Icons.dynamic_feed_rounded,
                  color: Colors.white,
                  size: 19,
                ),
              ),
            if (onBulkApplyLabel != null)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: isRu ? 'В ярлык' : 'Apply label',
                onPressed: onBulkApplyLabel,
                icon: const Icon(
                  Icons.label_outline_rounded,
                  color: Colors.white,
                  size: 19,
                ),
              ),
            TextButton(
              onPressed: onBulkToggleRead,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                minimumSize: Size.zero,
              ),
              child: Text(
                isRu ? 'Прочитано' : 'Read',
                maxLines: 1,
                softWrap: false,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
            TextButton(
              key: isSpamFolder
                  ? const Key('mobile_bulk_not_spam_btn')
                  : (isTrashFolder
                      ? const Key('mobile_bulk_restore_trash_btn')
                      : null),
              onPressed: onBulkArchive,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                minimumSize: Size.zero,
              ),
              child: Text(
                isSpamFolder
                    ? (isRu ? 'Не спам' : 'Not spam')
                    : (isTrashFolder
                        ? (isRu ? 'Восстановить' : 'Restore')
                        : (isRu ? 'В архив' : 'Archive')),
                maxLines: 1,
                softWrap: false,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 4),
            FilledButton(
              onPressed: onBulkDelete,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFEF4444),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: Size.zero,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              child: Text(
                isRu ? 'Удалить' : 'Delete',
                maxLines: 1,
                softWrap: false,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 10, 9),
      decoration: BoxDecoration(
        color: pal.titleBarBg,
        border: Border(bottom: BorderSide(color: pal.hairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              // MailWing Logo card (tap opens Folders & Accounts sheet)
              InkWell(
                onTap: onOpenFoldersSheet,
                borderRadius: BorderRadius.circular(11),
                child: Container(
                  width: 36,
                  height: 36,
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    color: pal.cardBg,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: pal.border),
                  ),
                  child: Image.asset(
                    'assets/app_icon.png',
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) => Icon(
                      Icons.mail_rounded,
                      size: 20,
                      color: pal.accent,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: InkWell(
                  onTap: onOpenFoldersSheet,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                folderTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: pal.textTitle,
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.1,
                                ),
                              ),
                            ),
                            if (unreadBadge > 0) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6.5,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: pal.accent,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '$unreadBadge',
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
                            ],
                          ],
                        ),
                        const SizedBox(height: 1),
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                accountSubtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: pal.textMeta,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                            const SizedBox(width: 3),
                            Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 14,
                              color: pal.textMeta,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: isRu ? 'Синхронизировать' : 'Sync',
                onPressed: isSyncing ? null : onSync,
                icon: isSyncing
                    ? SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: pal.accent,
                        ),
                      )
                    : Icon(Icons.refresh_rounded, size: 19, color: pal.textBody),
              ),
              if (hasRealAccounts &&
                  (onLoadFullHistory != null || onLoadOlderBatch != null))
                PopupMenuButton<String>(
                  tooltip: isRu
                      ? 'Загрузить старые письма с сервера'
                      : 'Load older mail from server',
                  enabled: !isLoadingOlder,
                  onSelected: (value) {
                    if (value == 'all') {
                      onLoadFullHistory?.call();
                    } else if (value == 'batch') {
                      onLoadOlderBatch?.call();
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'all',
                      child: Row(
                        children: [
                          Icon(
                            Icons.cloud_download_outlined,
                            size: 17,
                            color: pal.emerald,
                          ),
                          const SizedBox(width: 9),
                          Text(
                            isRu
                                ? 'Скачать всю почту (все папки)'
                                : 'Download all mail (all folders)',
                            maxLines: 1,
                            softWrap: false,
                          ),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'batch',
                      child: Row(
                        children: [
                          Icon(
                            Icons.history_rounded,
                            size: 17,
                            color: pal.accent,
                          ),
                          const SizedBox(width: 9),
                          Text(
                            isRu
                                ? 'Загрузить ещё +100 старых'
                                : 'Load +100 older',
                            maxLines: 1,
                            softWrap: false,
                          ),
                        ],
                      ),
                    ),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(
                      Icons.cloud_download_outlined,
                      size: 19,
                      color: isLoadingOlder ? pal.textMuted : pal.emerald,
                    ),
                  ),
                ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: isRu
                    ? 'Отметить все прочитанными'
                    : 'Mark all as read',
                onPressed: onMarkAllRead,
                icon: Icon(
                  Icons.mark_email_read_outlined,
                  size: 18,
                  color: pal.textBody,
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: isRu ? 'Сменить тему' : 'Toggle theme',
                onPressed: onToggleTheme,
                icon: Icon(
                  isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
                  size: 18,
                  color: isDark ? pal.amber : pal.textBody,
                ),
              ),
            ],
          ),

          // Collapsible Win11 Search Bar
          if (searchOpen) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: Container(
                decoration: BoxDecoration(
                  color: pal.cardBg,
                  borderRadius: BorderRadius.circular(9),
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
                          color: pal.textMuted,
                        ),
                        Expanded(
                          child: TextField(
                            controller: searchController,
                            focusNode: searchFocusNode,
                            onChanged: onSearchChanged,
                            style: TextStyle(
                              color: pal.textPrimary,
                              fontSize: 12.5,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              filled: false,
                              border: InputBorder.none,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 9,
                              ),
                              hintText: isRu
                                  ? 'Поиск по отправителю, теме или тексту…'
                                  : 'Search sender, subject, or text…',
                              hintStyle: TextStyle(
                                color: pal.textMuted,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                        if (searchController.text.isNotEmpty)
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: onClearSearch,
                            icon: Icon(
                              Icons.close_rounded,
                              size: 15,
                              color: pal.textMeta,
                            ),
                          ),
                      ],
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: Container(
                        height: 2,
                        color: pal.accent,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],

          // Quick Filter Chips (`Все`, `Непрочитанные`, `★ Важные`, `📎 С файлами`)
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _MobileFilterChip(
                  label: isRu ? 'Все' : 'All',
                  active: activeFilter == MobileQuickFilter.all,
                  onTap: () => onFilterChanged(MobileQuickFilter.all),
                ),
                const SizedBox(width: 6),
                _MobileFilterChip(
                  label: isRu ? 'Непрочитанные' : 'Unread',
                  active: activeFilter == MobileQuickFilter.unread,
                  onTap: () => onFilterChanged(MobileQuickFilter.unread),
                ),
                const SizedBox(width: 6),
                _MobileFilterChip(
                  label: isRu ? '★ Важные' : '★ Starred',
                  active: activeFilter == MobileQuickFilter.starred,
                  onTap: () => onFilterChanged(MobileQuickFilter.starred),
                ),
                const SizedBox(width: 6),
                _MobileFilterChip(
                  label: isRu ? '📎 С файлами' : '📎 Files',
                  active: activeFilter == MobileQuickFilter.attachments,
                  onTap: () => onFilterChanged(MobileQuickFilter.attachments),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MobileFilterChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _MobileFilterChip({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
        decoration: BoxDecoration(
          color: active ? pal.accent : pal.cardBg,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: active ? pal.accent : pal.border,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            color: active ? pal.onAccent : pal.textBody,
            fontSize: 12,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

/// Mobile Swipeable Email Card matching `mailwing_mobile.html` lines 839–896:
/// - Swipe right = Archive (emerald), Swipe left = Delete (red)
/// - Tap circular avatar = toggle multi-select (`✓` + accent ring)
/// - Unread blue dot, bold sender/subject, 2-line preview, smart category pill, attachment chip
class MobileEmailCard extends StatelessWidget {
  final MailMessage message;
  final String initials;
  final List<Color> avatarGradient;
  final String timeLabel;
  final bool isSelected;
  final bool selectionModeActive;
  final bool isRu;
  final String? labelText;
  final Color? labelColor;
  final List<String> serverLabelNames;
  final Color? accountColor;
  final String? accountInitials;
  final String? accountTooltip;
  final VoidCallback onTapCard;
  final VoidCallback onToggleSelect;
  final VoidCallback onToggleStar;
  final VoidCallback onSwipeArchive;
  final VoidCallback onSwipeDelete;

  const MobileEmailCard({
    super.key,
    required this.message,
    required this.initials,
    required this.avatarGradient,
    required this.timeLabel,
    required this.isSelected,
    required this.selectionModeActive,
    required this.isRu,
    this.labelText,
    this.labelColor,
    this.serverLabelNames = const [],
    this.accountColor,
    this.accountInitials,
    this.accountTooltip,
    required this.onTapCard,
    required this.onToggleSelect,
    required this.onToggleStar,
    required this.onSwipeArchive,
    required this.onSwipeDelete,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final unread = !message.isRead;
    final hasFiles = message.attachments.isNotEmpty;

    final hasInlineLabels = serverLabelNames.isNotEmpty ||
        (labelText != null && labelColor != null);

    final cardContent = InkWell(
      onTap: onTapCard,
      onLongPress: onToggleSelect,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected
              ? pal.accent.withValues(alpha: pal.isDark ? 0.14 : 0.08)
              : pal.cardBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? pal.accent : pal.border,
            width: isSelected ? 1.6 : 1.0,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Left column: tappable avatar + compact account badge directly beneath
            GestureDetector(
              onTap: onToggleSelect,
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.only(top: 1, right: 9),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: isSelected ? pal.accent : null,
                            gradient: isSelected
                                ? null
                                : LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: avatarGradient,
                                  ),
                          ),
                          alignment: Alignment.center,
                          child: isSelected
                              ? Icon(
                                  Icons.check_rounded,
                                  size: 18,
                                  color: pal.onAccent,
                                )
                              : Text(
                                  initials,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                        ),
                        if (!isSelected && unread)
                          Positioned(
                            left: -2,
                            top: -2,
                            child: Container(
                              width: 9,
                              height: 9,
                              decoration: BoxDecoration(
                                color: pal.accent,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: pal.cardBg,
                                  width: 1.6,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (accountColor != null) ...[
                      const SizedBox(height: 4),
                      Tooltip(
                        message: accountTooltip ?? '',
                        child: Container(
                          key: Key('email_account_badge_${message.id}'),
                          width: 18,
                          height: 18,
                          padding: const EdgeInsets.symmetric(horizontal: 1.5),
                          decoration: BoxDecoration(
                            color: accountColor,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: pal.cardBg,
                              width: 1.2,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              accountInitials ?? '',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                color: accountBadgeForeground(accountColor!),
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
              ),
            ),

            // Message content (compact 3-row layout without trailing badge row)
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          message.fromName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: unread ? pal.textTitle : pal.textBody,
                            fontSize: 13,
                            fontWeight:
                                unread ? FontWeight.w700 : FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        timeLabel,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          color: unread ? pal.accent : pal.textMuted,
                          fontSize: 11,
                          fontWeight:
                              unread ? FontWeight.w700 : FontWeight.w400,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 4),
                      GestureDetector(
                        onTap: onToggleStar,
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Icon(
                            message.isStarred
                                ? Icons.star_rounded
                                : Icons.star_outline_rounded,
                            size: 16.5,
                            color: message.isStarred
                                ? pal.amber
                                : pal.textMuted.withValues(alpha: 0.65),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 1.5),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          message.subject,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: unread ? pal.textPrimary : pal.textBody,
                            fontSize: 12.5,
                            fontWeight:
                                unread ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (hasFiles) ...[
                        const SizedBox(width: 6),
                        Tooltip(
                          message: message.attachments.first.filename,
                          child: Container(
                            key: Key('email_attachment_badge_${message.id}'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: pal.chipBg,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              message.attachments.length > 1
                                  ? '📎 ${message.attachments.length}'
                                  : '📎',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                color: pal.textBody,
                                fontSize: 10,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Text(
                          message.aiAnalysis?.tldr ?? message.snippet,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: pal.textMeta,
                            fontSize: 11.5,
                            height: 1.25,
                          ),
                        ),
                      ),
                      if (hasInlineLabels) ...[
                        const SizedBox(width: 6),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (serverLabelNames.isNotEmpty) ...[
                              Container(
                                constraints:
                                    const BoxConstraints(maxWidth: 88),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: pal.accent.withValues(
                                    alpha: pal.isDark ? 0.16 : 0.10,
                                  ),
                                  borderRadius: BorderRadius.circular(5),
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
                                      size: 10,
                                      color: pal.accent,
                                    ),
                                    const SizedBox(width: 3),
                                    Flexible(
                                      child: Text(
                                        serverLabelNames.first,
                                        maxLines: 1,
                                        softWrap: false,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: pal.textTitle,
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (labelText != null && labelColor != null)
                                const SizedBox(width: 4),
                            ],
                            if (labelText != null && labelColor != null)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: labelColor!.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  labelText!,
                                  maxLines: 1,
                                  softWrap: false,
                                  style: TextStyle(
                                    color: labelColor,
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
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
    );

    if (selectionModeActive) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: cardContent,
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Dismissible(
          key: ValueKey('swipe_${message.id}'),
          direction: DismissDirection.horizontal,
          confirmDismiss: (dir) async {
            if (dir == DismissDirection.startToEnd) {
              onSwipeArchive();
            } else {
              onSwipeDelete();
            }
            return false; // Store update removes/moves the card cleanly
          },
          background: Container(
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            color: const Color(0xFF059669),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  message.folder == MailFolder.spam
                      ? Icons.verified_user_outlined
                      : Icons.archive_outlined,
                  color: Colors.white,
                  size: 18,
                ),
                const SizedBox(width: 6),
                Text(
                  message.folder == MailFolder.spam
                      ? (isRu ? 'Не спам' : 'Not spam')
                      : (isRu ? 'В архив' : 'Archive'),
                  maxLines: 1,
                  softWrap: false,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          secondaryBackground: Container(
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            color: const Color(0xFFDC2626),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isRu ? 'Удалить' : 'Delete',
                  maxLines: 1,
                  softWrap: false,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(
                  Icons.delete_outline_rounded,
                  color: Colors.white,
                  size: 18,
                ),
              ],
            ),
          ),
          child: cardContent,
        ),
      ),
    );
  }
}

/// One-handed Bottom Action Bar matching `mailwing_mobile.html` lines 267–292:
/// `Папки` + `Поиск` on the left, primary `Написать` CTA on the right.
class MobileBottomActionBar extends StatelessWidget {
  final bool isRu;
  final bool searchOpen;
  final VoidCallback onOpenFolders;
  final VoidCallback onToggleSearch;
  final VoidCallback onCompose;

  const MobileBottomActionBar({
    super.key,
    required this.isRu,
    required this.searchOpen,
    required this.onOpenFolders,
    required this.onToggleSearch,
    required this.onCompose,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: pal.toolbarBg,
        border: Border(top: BorderSide(color: pal.hairline)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: InkWell(
                    onTap: onOpenFolders,
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 7,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.menu_rounded,
                            size: 18,
                            color: pal.accent,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                isRu ? 'Папки' : 'Folders',
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  color: pal.textTitle,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Flexible(
                  child: InkWell(
                    onTap: onToggleSearch,
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: searchOpen ? pal.chipBg : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.search_rounded,
                            size: 17,
                            color: searchOpen ? pal.accent : pal.textBody,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                isRu ? 'Поиск' : 'Search',
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  color: searchOpen ? pal.accent : pal.textBody,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                ),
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
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: onCompose,
            style: FilledButton.styleFrom(
              backgroundColor: pal.accent,
              foregroundColor: pal.onAccent,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              minimumSize: const Size(0, 36),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              elevation: 0,
            ),
            icon: const Icon(Icons.edit_outlined, size: 16),
            label: Text(
              isRu ? 'Написать' : 'Compose',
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
    );
  }
}

/// Modal Bottom Sheet for Folders, Accounts, Smart Labels, and Tools
/// (matches `mailwing_mobile.html` lines 444–475).
Future<void> showMobileFoldersSheet({
  required BuildContext context,
  required bool isRu,
  required AppStrings s,
  required List<MailAccount> accounts,
  required String? selectedAccountId,
  required MailFolder activeFolder,
  required SmartCategory? activeLabel,
  required bool aiEnabled,
  List<({MailAccount account, MailCustomFolder folder})> customFolders =
      const [],
  String? selectedCustomFolderKey,
  void Function(String accountId, MailCustomFolder folder)?
      onSelectCustomFolder,
  required int Function(MailFolder folder) badgeForFolder,
  required int Function(String? accountId) unreadForAccount,
  required IconData Function(MailFolder folder) folderIcon,
  required ValueChanged<String?> onSelectAccount,
  required VoidCallback onAddAccount,
  required ValueChanged<MailFolder> onSelectFolder,
  required ValueChanged<SmartCategory?> onSelectLabel,
  required VoidCallback onOpenAttachments,
  required VoidCallback onOpenCleanup,
  required VoidCallback onOpenSettings,
  required VoidCallback onToggleLang,
}) {
  final pal = MailPalette.of(context);
  const sheetFolders = <MailFolder>[
    MailFolder.inbox,
    MailFolder.starred,
    MailFolder.sent,
    MailFolder.drafts,
    MailFolder.archive,
    MailFolder.spam,
    MailFolder.trash,
    MailFolder.snoozed,
  ];
  const sheetLabels = <SmartCategory>[
    SmartCategory.priority,
    SmartCategory.action,
    SmartCategory.finance,
    SmartCategory.updates,
    SmartCategory.newsletters,
  ];

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: pal.cardElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      var showAccountsList = false;
      return StatefulBuilder(
        builder: (ctx, setSheetState) {
          final currentAcc = selectedAccountId == null
              ? null
              : accounts.where((a) => a.id == selectedAccountId).firstOrNull;
          return SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.84,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          isRu ? 'Папки и метки' : 'Folders & Labels',
                          style: TextStyle(
                            color: pal.textTitle,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: () => Navigator.of(ctx).pop(),
                          icon: Icon(
                            Icons.close_rounded,
                            size: 19,
                            color: pal.textMeta,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),

                    // Account Switcher Card
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: pal.cardBg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: pal.border),
                      ),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      currentAcc?.name ?? s.allAccounts,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: pal.textTitle,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      currentAcc?.email ??
                                          (isRu
                                              ? '${accounts.length} ящ. объединены'
                                              : '${accounts.length} accounts unified'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: pal.textMeta,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              InkWell(
                                onTap: () => setSheetState(
                                  () => showAccountsList = !showAccountsList,
                                ),
                                borderRadius: BorderRadius.circular(8),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: pal.accent.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    isRu
                                        ? 'Сменить аккаунт'
                                        : 'Switch account',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: TextStyle(
                                      color: pal.accent,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (showAccountsList) ...[
                            Divider(height: 16, color: pal.hairline),
                            _SheetAccountItem(
                              title: s.allAccounts,
                              subtitle: isRu
                                  ? 'Единый ящик'
                                  : 'Unified Inbox',
                              unread: unreadForAccount(null),
                              selected: selectedAccountId == null,
                              onTap: () {
                                Navigator.of(ctx).pop();
                                onSelectAccount(null);
                              },
                            ),
                            for (final acc in accounts)
                              _SheetAccountItem(
                                title: acc.name,
                                subtitle: acc.email,
                                syncError: acc.syncError,
                                badgeColor: parseAccountColor(acc.colorHex),
                                badgeInitials: accountBadgeText(
                                  acc.name,
                                  acc.email,
                                  badgeLabel: acc.badgeLabel,
                                ),
                                unread: unreadForAccount(acc.id),
                                selected: selectedAccountId == acc.id,
                                onTap: () {
                                  Navigator.of(ctx).pop();
                                  onSelectAccount(acc.id);
                                },
                              ),
                            const SizedBox(height: 4),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: () {
                                  Navigator.of(ctx).pop();
                                  onAddAccount();
                                },
                                icon: Icon(
                                  Icons.add_rounded,
                                  size: 16,
                                  color: pal.accent,
                                ),
                                label: Text(
                                  s.addAccount,
                                  style: TextStyle(
                                    color: pal.accent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),

                    // Scrollable Folders + Labels
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final f in sheetFolders) ...[
                              _SheetFolderTile(
                                icon: folderIcon(f),
                                label: s.folderLabel(f),
                                count: badgeForFolder(f),
                                active: selectedCustomFolderKey == null &&
                                    activeLabel == null &&
                                    activeFolder == f,
                                onTap: () {
                                  Navigator.of(ctx).pop();
                                  onSelectFolder(f);
                                },
                              ),
                              const SizedBox(height: 5),
                            ],
                            if (customFolders.isNotEmpty) ...[
                              Divider(height: 18, color: pal.hairline),
                              Text(
                                isRu ? 'ЯРЛЫКИ ПОЧТЫ' : 'MAIL LABELS',
                                style: TextStyle(
                                  color: pal.textMeta,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 8),
                              for (final entry in customFolders) ...[
                                _SheetFolderTile(
                                  icon: Icons.label_outline_rounded,
                                  label: entry.folder.name,
                                  count: entry.folder.unreadCount,
                                  totalCount: entry.folder.totalCount,
                                  accountBadgeColor: selectedAccountId == null &&
                                          accounts.length > 1
                                      ? parseAccountColor(entry.account.colorHex)
                                      : null,
                                  accountBadgeInitials:
                                      selectedAccountId == null &&
                                              accounts.length > 1
                                          ? accountBadgeText(
                                              entry.account.name,
                                              entry.account.email,
                                              badgeLabel:
                                                  entry.account.badgeLabel,
                                            )
                                          : null,
                                  active: selectedCustomFolderKey ==
                                      '${entry.account.id}::${entry.folder.path}',
                                  onTap: () {
                                    Navigator.of(ctx).pop();
                                    onSelectCustomFolder?.call(
                                      entry.account.id,
                                      entry.folder,
                                    );
                                  },
                                ),
                                const SizedBox(height: 5),
                              ],
                            ],
                            if (aiEnabled) ...[
                              Divider(height: 18, color: pal.hairline),
                              Row(
                                children: [
                                  Text(
                                    isRu ? 'Метки' : 'Labels',
                                    style: TextStyle(
                                      color: pal.textMeta,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const Spacer(),
                                  if (activeLabel != null)
                                    InkWell(
                                      onTap: () {
                                        Navigator.of(ctx).pop();
                                        onSelectLabel(null);
                                      },
                                      child: Text(
                                        isRu ? 'Сбросить' : 'Reset',
                                        style: TextStyle(
                                          color: pal.accent,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  for (final cat in sheetLabels)
                                    InkWell(
                                      onTap: () {
                                        Navigator.of(ctx).pop();
                                        onSelectLabel(
                                          activeLabel == cat ? null : cat,
                                        );
                                      },
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 11,
                                          vertical: 8,
                                        ),
                                        decoration: BoxDecoration(
                                          color: pal.cardBg,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          border: Border.all(
                                            color: activeLabel == cat
                                                ? pal.accent
                                                : pal.border,
                                            width:
                                                activeLabel == cat ? 1.5 : 1.0,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Container(
                                              width: 9,
                                              height: 9,
                                              decoration: BoxDecoration(
                                                color: smartCategoryColor(cat),
                                                shape: BoxShape.circle,
                                              ),
                                            ),
                                            const SizedBox(width: 7),
                                            Text(
                                              s.categoryLabel(cat),
                                              maxLines: 1,
                                              softWrap: false,
                                              style: TextStyle(
                                                color: pal.textPrimary,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                            Divider(height: 20, color: pal.hairline),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                _SheetQuickTool(
                                  icon: Icons.attach_file_rounded,
                                  label: s.attachmentsTab,
                                  onTap: () {
                                    Navigator.of(ctx).pop();
                                    onOpenAttachments();
                                  },
                                ),
                                _SheetQuickTool(
                                  icon: Icons.cleaning_services_rounded,
                                  iconColor: pal.emerald,
                                  label: s.cleanupTab,
                                  onTap: () {
                                    Navigator.of(ctx).pop();
                                    onOpenCleanup();
                                  },
                                ),
                                _SheetQuickTool(
                                  icon: Icons.settings_outlined,
                                  label: s.settingsTab,
                                  onTap: () {
                                    Navigator.of(ctx).pop();
                                    onOpenSettings();
                                  },
                                ),
                                _SheetQuickTool(
                                  icon: Icons.translate_rounded,
                                  label: isRu ? 'RU → EN' : 'EN → RU',
                                  onTap: () {
                                    Navigator.of(ctx).pop();
                                    onToggleLang();
                                  },
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    },
  );
}

class _SheetAccountItem extends StatelessWidget {
  final String title;
  final String subtitle;
  final String? syncError;
  final Color? badgeColor;
  final String? badgeInitials;
  final int unread;
  final bool selected;
  final VoidCallback onTap;

  const _SheetAccountItem({
    required this.title,
    required this.subtitle,
    this.syncError,
    this.badgeColor,
    this.badgeInitials,
    required this.unread,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        child: Row(
          children: [
            if (badgeColor != null) ...[
              Container(
                width: 24,
                height: 24,
                padding: const EdgeInsets.symmetric(horizontal: 2),
                decoration: BoxDecoration(
                  color: badgeColor,
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    badgeInitials ?? '',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      color: accountBadgeForeground(badgeColor!),
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 9),
            ],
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
                    syncError != null ? '$subtitle · ⚠ $syncError' : subtitle,
                    maxLines: syncError != null ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: syncError != null ? pal.rose : pal.textMeta,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            if (syncError != null) ...[
              Icon(Icons.error_outline_rounded, size: 15, color: pal.rose),
              const SizedBox(width: 4),
            ],
            if (selected)
              Icon(Icons.check_rounded, size: 17, color: pal.accent)
            else if (unread > 0)
              Text(
                '$unread',
                style: TextStyle(
                  color: pal.textMeta,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SheetFolderTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final int count;
  final int totalCount;
  final Color? accountBadgeColor;
  final String? accountBadgeInitials;
  final bool active;
  final VoidCallback onTap;

  const _SheetFolderTile({
    required this.icon,
    required this.label,
    required this.count,
    this.totalCount = 0,
    this.accountBadgeColor,
    this.accountBadgeInitials,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9.5),
        decoration: BoxDecoration(
          color: active ? pal.accent : pal.cardBg,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: active ? pal.accent : pal.border),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 17,
              color: active ? pal.onAccent : pal.textMeta,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: active ? pal.onAccent : pal.textPrimary,
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
            if (count > 0) ...[
              Text(
                '$count',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  color: active
                      ? pal.onAccent.withValues(alpha: 0.9)
                      : pal.accent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (totalCount > count)
                Text(
                  '/$totalCount',
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    color: active
                        ? pal.onAccent.withValues(alpha: 0.72)
                        : pal.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
            ] else if (totalCount > 0)
              Text(
                '$totalCount',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  color: active
                      ? pal.onAccent.withValues(alpha: 0.85)
                      : pal.textMeta,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            if (accountBadgeColor != null) ...[
              if (count > 0 || totalCount > 0) const SizedBox(width: 6),
              Container(
                width: 18,
                height: 18,
                padding: const EdgeInsets.symmetric(horizontal: 1.5),
                decoration: BoxDecoration(
                  color: accountBadgeColor,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: active
                        ? Colors.white.withValues(alpha: 0.55)
                        : (pal.isDark
                            ? const Color(0x44FFFFFF)
                            : const Color(0x33000000)),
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
                      color: accountBadgeForeground(accountBadgeColor!),
                      fontSize: 7.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SheetQuickTool extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final String label;
  final VoidCallback onTap;

  const _SheetQuickTool({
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
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(
          color: pal.cardBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: pal.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: iconColor ?? pal.textBody),
            const SizedBox(width: 6),
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                color: pal.textPrimary,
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
