import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/mail_models.dart';
import '../services/mail_store.dart';
import '../services/safe_cleanup_service.dart';
import '../theme/app_theme.dart';
import '../widgets/glass_widgets.dart';

class SafeCleanupScreen extends ConsumerStatefulWidget {
  final bool isRu;
  final String? initialAccountId;
  final void Function(String messageId) onOpenMessage;

  const SafeCleanupScreen({
    super.key,
    required this.isRu,
    required this.initialAccountId,
    required this.onOpenMessage,
  });

  @override
  ConsumerState<SafeCleanupScreen> createState() => _SafeCleanupScreenState();
}

class _SafeCleanupScreenState extends ConsumerState<SafeCleanupScreen> {
  late SafeCleanupOptions _options;
  final Set<String> _selectedSenders = <String>{};
  final Set<String> _expandedSenders = <String>{};
  final TextEditingController _searchCtrl = TextEditingController();

  Map<String, MailFolder>? _lastUndoFolders;
  int _lastUndoCount = 0;
  MailFolder? _lastUndoDest;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _options = SafeCleanupOptions(accountId: widget.initialAccountId);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  String _formatDate(int ms) {
    if (ms <= 0) return '—';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    final yyyy = dt.year.toString();
    return '$dd.$mm.$yyyy';
  }

  String _waveLabel(CleanupWave wave, bool isRu) => switch (wave) {
        CleanupWave.allSafe => isRu ? 'Все безопасные' : 'All safe',
        CleanupWave.newsletters => isRu ? 'Рассылки' : 'Newsletters',
        CleanupWave.alerts =>
          isRu ? 'Уведомления и роботы' : 'Alerts & bots',
        CleanupWave.unreadOnly => isRu ? 'Непрочитанные' : 'Unread',
        CleanupWave.large => isRu ? 'Крупные' : 'Large / files',
      };

  String _ageLabel(CleanupAgeFilter age, bool isRu) => switch (age) {
        CleanupAgeFilter.any => isRu ? 'Любой возраст' : 'Any age',
        CleanupAgeFilter.days30 => isRu ? '> 30 дней' : '> 30 days',
        CleanupAgeFilter.months6 => isRu ? '> 6 мес.' : '> 6 mo',
        CleanupAgeFilter.year1 => isRu ? '> 1 года' : '> 1 yr',
        CleanupAgeFilter.years2 => isRu ? '> 2 лет' : '> 2 yrs',
      };

  String _sortLabel(CleanupSortMode mode, bool isRu) => switch (mode) {
        CleanupSortMode.byCount => isRu ? 'По кол-ву' : 'By count',
        CleanupSortMode.bySize => isRu ? 'По размеру' : 'By size',
        CleanupSortMode.byOldest => isRu ? 'Старые' : 'Oldest',
      };

  Future<void> _confirmAndMove({
    required List<CleanupSenderGroup> selectedGroups,
    required MailFolder targetFolder,
    required MailStoreNotifier notifier,
  }) async {
    if (_busy || selectedGroups.isEmpty) return;
    final isRu = widget.isRu;
    final pal = MailPalette.of(context);
    final selectedMessages = <MailMessage>[
      for (final g in selectedGroups) ...g.messages,
    ];
    if (selectedMessages.isEmpty) return;

    final totalSize = selectedGroups.fold<int>(
      0,
      (sum, g) => sum + g.totalSizeBytes,
    );
    final isTrash = targetFolder == MailFolder.trash;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('cleanup_confirm_dialog'),
        backgroundColor: pal.cardElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: pal.border),
        ),
        title: Row(
          children: [
            Icon(
              isTrash ? Icons.delete_outline_rounded : Icons.archive_outlined,
              color: isTrash ? pal.rose : pal.accent,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                isTrash
                    ? (isRu ? 'Переместить в Корзину?' : 'Move to Trash?')
                    : (isRu ? 'Переместить в Архив?' : 'Move to Archive?'),
                style: TextStyle(
                  color: pal.textTitle,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          isTrash
              ? (isRu
                  ? 'Будет перемещено писем: ${selectedMessages.length} (от ${selectedGroups.length} отправ., ~${formatBytes(totalSize, isRu: true)}).\n\nПисьма останутся в Корзине и не удаляются навсегда — их можно вернуть одной кнопкой или на сервере в течение 30 дней. Личная переписка не затронута.'
                  : 'Will move ${selectedMessages.length} emails (from ${selectedGroups.length} senders, ~${formatBytes(totalSize, isRu: false)}).\n\nEmails stay in Trash and can be restored with Undo or within 30 days on the server. Personal correspondence is untouched.')
              : (isRu
                  ? 'Будет перемещено в Архив писем: ${selectedMessages.length} (от ${selectedGroups.length} отправ., ~${formatBytes(totalSize, isRu: true)}). Личная переписка не затронута.'
                  : 'Will archive ${selectedMessages.length} emails (from ${selectedGroups.length} senders, ~${formatBytes(totalSize, isRu: false)}). Personal correspondence is untouched.'),
          style: TextStyle(color: pal.textBody, fontSize: 13, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(isRu ? 'Отмена' : 'Cancel'),
          ),
          FilledButton(
            key: const Key('cleanup_confirm_exec_btn'),
            autofocus: true,
            style: FilledButton.styleFrom(
              backgroundColor: isTrash ? pal.rose : pal.accent,
              foregroundColor: isTrash ? Colors.white : pal.onAccent,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              isTrash
                  ? (isRu
                      ? 'В Корзину (${selectedMessages.length})'
                      : 'Move to Trash (${selectedMessages.length})')
                  : (isRu
                      ? 'В Архив (${selectedMessages.length})'
                      : 'Archive (${selectedMessages.length})'),
              maxLines: 1,
              softWrap: false,
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      final originalFolders = <String, MailFolder>{
        for (final m in selectedMessages) m.id: m.folder,
      };
      final moved = await notifier.bulkMoveToFolder(
        originalFolders.keys.toSet(),
        targetFolder,
      );
      if (!mounted) return;
      setState(() {
        _selectedSenders.clear();
        if (moved > 0) {
          _lastUndoFolders = originalFolders;
          _lastUndoCount = moved;
          _lastUndoDest = targetFolder;
        }
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openManualWhitelistDialog(
    List<String> protectedSenders,
    MailStoreNotifier notifier,
  ) async {
    final isRu = widget.isRu;
    final pal = MailPalette.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => Consumer(
        builder: (ctx, dialogRef, _) {
          final currentList = dialogRef
              .watch(mailStoreProvider)
              .settings
              .cleanupProtectedSenders;
          return AlertDialog(
            backgroundColor: pal.cardElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: pal.border),
            ),
            title: Text(
              isRu
                  ? 'Защищённые вручную (${currentList.length})'
                  : 'Manually protected (${currentList.length})',
              style: TextStyle(
                color: pal.textTitle,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            content: SizedBox(
              width: 400,
              child: currentList.isEmpty
                  ? Text(
                      isRu
                          ? 'Список пуст.'
                          : 'No manually protected senders.',
                      style: TextStyle(color: pal.textMeta, fontSize: 13),
                    )
                  : ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 280),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: currentList.length,
                        separatorBuilder: (_, _) =>
                            Divider(height: 1, color: pal.hairline),
                        itemBuilder: (_, idx) {
                          final email = currentList[idx];
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              Icons.verified_user_outlined,
                              size: 18,
                              color: pal.emerald,
                            ),
                            title: Text(
                              email,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: pal.textPrimary,
                                fontSize: 13,
                              ),
                            ),
                            trailing: IconButton(
                              tooltip: isRu ? 'Убрать защиту' : 'Remove shield',
                              icon: Icon(
                                Icons.close_rounded,
                                size: 17,
                                color: pal.textMeta,
                              ),
                              onPressed: () => notifier
                                  .removeCleanupProtectedSender(email),
                            ),
                          );
                        },
                      ),
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(isRu ? 'Закрыть' : 'Close'),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(mailStoreProvider);
    final notifier = ref.read(mailStoreProvider.notifier);
    final pal = MailPalette.of(context);
    final isRu = widget.isRu;

    final effectiveAccountId = _options.accountId != null &&
            store.accounts.any((a) => a.id == _options.accountId)
        ? _options.accountId
        : null;

    final effectiveOptions = effectiveAccountId == _options.accountId
        ? _options
        : _options.copyWith(clearAccountId: true);

    final report = SafeCleanupService.analyze(
      messages: store.messages,
      accounts: store.accounts,
      manualProtectedSenders: store.settings.cleanupProtectedSenders,
      options: effectiveOptions,
    );

    final activeGroupKeys = report.groups.map((g) => g.senderEmail).toSet();
    final selectedGroups = report.groups
        .where((g) => _selectedSenders.contains(g.senderEmail))
        .toList(growable: false);
    final selectedMessagesCount = selectedGroups.fold<int>(
      0,
      (sum, g) => sum + g.totalCount,
    );
    final selectedSizeBytes = selectedGroups.fold<int>(
      0,
      (sum, g) => sum + g.totalSizeBytes,
    );

    return Container(
      color: pal.readingPaneBg,
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
              children: [
                // 1. Header
                Text(
                  isRu
                      ? 'МАСТЕР БЕЗОПАСНОЙ ЧИСТКИ'
                      : 'SAFE CLEANUP WIZARD',
                  style: TextStyle(
                    color: pal.emerald,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  isRu
                      ? 'Разбор старой почты без риска потерять личную переписку'
                      : 'Declutter old mail without touching personal threads',
                  style: TextStyle(
                    color: pal.textTitle,
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  isRu
                      ? 'Кандидаты группируются по отправителям и перемещаются в Корзину (хранятся 30 дней). Контакты из Отправленных, ветки с вашими ответами, важные и документы автоматически защищены.'
                      : 'Candidates are grouped by sender and moved to Trash (30-day recovery). Sent contacts, replied threads, starred mail, and documents are shielded automatically.',
                  style: TextStyle(
                    color: pal.textMeta,
                    fontSize: 12.5,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 12),

                // Account chips
                if (store.accounts.length > 1) ...[
                  Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    children: [
                      GlassFilterChip(
                        label: isRu ? 'Все ящики' : 'All mailboxes',
                        active: effectiveAccountId == null,
                        onTap: () => setState(() {
                          _options = effectiveOptions.copyWith(
                            clearAccountId: true,
                          );
                          _selectedSenders.clear();
                        }),
                      ),
                      for (final acc in store.accounts)
                        GlassFilterChip(
                          label: acc.name,
                          active: effectiveAccountId == acc.id,
                          accent: parseAccountColor(acc.colorHex),
                          showDot: true,
                          onTap: () => setState(() {
                            _options = effectiveOptions.copyWith(
                              accountId: acc.id,
                            );
                            _selectedSenders.clear();
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],

                // 2. White Shield Panel
                FrostedPanel(
                  padding: const EdgeInsets.all(14),
                  borderColor: pal.emerald.withValues(alpha: 0.42),
                  backgroundColor: pal.emerald.withValues(alpha: 0.08),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.verified_user_rounded,
                            color: pal.emerald,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              isRu
                                  ? 'Белый щит: защищено ${report.protectedCount} из ${report.scannedCount} писем · ${report.protectedContactsCount} личных контактов из Отправленных'
                                  : 'White Shield: ${report.protectedCount} of ${report.scannedCount} emails protected · ${report.protectedContactsCount} Sent contacts',
                              style: TextStyle(
                                color: pal.textTitle,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 7,
                        runSpacing: 7,
                        children: [
                          Tooltip(
                            message: isRu
                                ? 'Всегда защищено: получатели из Отправленных и цепочки с вашими ответами'
                                : 'Always protected: Sent recipients and threads you replied to',
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: pal.emerald.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: pal.emerald.withValues(alpha: 0.45),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.lock_outline_rounded,
                                    size: 13,
                                    color: pal.emerald,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    isRu
                                        ? 'Личная переписка'
                                        : 'Personal mail',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: TextStyle(
                                      color: pal.textPrimary,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (report.protectedPersonalCount > 0) ...[
                                    const SizedBox(width: 5),
                                    Text(
                                      '${report.protectedPersonalCount}',
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        color: pal.emerald,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                          GlassFilterChip(
                            label: isRu ? 'Избранные' : 'Starred',
                            count: report.protectedStarredCount,
                            active: effectiveOptions.protectStarred,
                            accent: pal.amber,
                            showDot: true,
                            onTap: () => setState(() {
                              _options = effectiveOptions.copyWith(
                                protectStarred:
                                    !effectiveOptions.protectStarred,
                              );
                            }),
                          ),
                          GlassFilterChip(
                            label: isRu ? 'С ярлыками' : 'Labeled',
                            count: report.protectedLabeledCount,
                            active: effectiveOptions.protectLabeled,
                            accent: pal.violet,
                            showDot: true,
                            onTap: () => setState(() {
                              _options = effectiveOptions.copyWith(
                                protectLabeled:
                                    !effectiveOptions.protectLabeled,
                              );
                            }),
                          ),
                          GlassFilterChip(
                            label: isRu
                                ? 'Финансы и док-ты'
                                : 'Finance & docs',
                            count: report.protectedFinanceDocsCount,
                            active: effectiveOptions.protectFinanceAndDocs,
                            accent: pal.emerald,
                            showDot: true,
                            onTap: () => setState(() {
                              _options = effectiveOptions.copyWith(
                                protectFinanceAndDocs:
                                    !effectiveOptions.protectFinanceAndDocs,
                              );
                            }),
                          ),
                          GlassFilterChip(
                            label: isRu ? 'Включая Архив' : 'Include Archive',
                            active: effectiveOptions.includeArchive,
                            onTap: () => setState(() {
                              _options = effectiveOptions.copyWith(
                                includeArchive:
                                    !effectiveOptions.includeArchive,
                              );
                            }),
                          ),
                          if (store.settings.cleanupProtectedSenders.isNotEmpty)
                            GlassPillButton(
                              compact: true,
                              icon: Icons.shield_outlined,
                              accent: pal.emerald,
                              label: isRu
                                  ? 'Защищённые вручную (${store.settings.cleanupProtectedSenders.length})'
                                  : 'Manual shields (${store.settings.cleanupProtectedSenders.length})',
                              onTap: () => _openManualWhitelistDialog(
                                store.settings.cleanupProtectedSenders,
                                notifier,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),

                // 3. Undo Banner
                if (_lastUndoFolders != null && _lastUndoFolders!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: FrostedPanel(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      borderColor: pal.accent.withValues(alpha: 0.45),
                      backgroundColor: pal.accent.withValues(alpha: 0.10),
                      child: Row(
                        children: [
                          Icon(
                            Icons.history_rounded,
                            color: pal.accent,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _lastUndoDest == MailFolder.trash
                                  ? (isRu
                                      ? 'Перемещено в Корзину: $_lastUndoCount писем'
                                      : 'Moved $_lastUndoCount emails to Trash')
                                  : (isRu
                                      ? 'Перемещено в Архив: $_lastUndoCount писем'
                                      : 'Archived $_lastUndoCount emails'),
                              style: TextStyle(
                                color: pal.textPrimary,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          GlassPillButton(
                            compact: true,
                            filled: true,
                            icon: Icons.undo_rounded,
                            label: isRu ? 'Вернуть' : 'Undo',
                            onTap: _busy
                                ? null
                                : () async {
                                    final map = _lastUndoFolders!;
                                    setState(() => _busy = true);
                                    try {
                                      await notifier.bulkRestoreFolders(map);
                                      if (mounted) {
                                        setState(() {
                                          _lastUndoFolders = null;
                                          _lastUndoCount = 0;
                                        });
                                      }
                                    } finally {
                                      if (mounted) {
                                        setState(() => _busy = false);
                                      }
                                    }
                                  },
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: isRu ? 'Скрыть' : 'Dismiss',
                            icon: Icon(
                              Icons.close_rounded,
                              size: 17,
                              color: pal.textMeta,
                            ),
                            onPressed: () => setState(() {
                              _lastUndoFolders = null;
                              _lastUndoCount = 0;
                            }),
                          ),
                        ],
                      ),
                    ),
                  ),

                // 4. Filters & Controls Card
                FrostedPanel(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 7,
                        runSpacing: 7,
                        children: [
                          for (final wave in CleanupWave.values)
                            GlassFilterChip(
                              label: _waveLabel(wave, isRu),
                              active: effectiveOptions.wave == wave,
                              onTap: () => setState(() {
                                _options = effectiveOptions.copyWith(
                                  wave: wave,
                                );
                                _selectedSenders.clear();
                              }),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 7,
                        runSpacing: 7,
                        children: [
                          for (final age in CleanupAgeFilter.values)
                            GlassFilterChip(
                              label: _ageLabel(age, isRu),
                              active: effectiveOptions.ageFilter == age,
                              accent: pal.amber,
                              onTap: () => setState(() {
                                _options = effectiveOptions.copyWith(
                                  ageFilter: age,
                                );
                                _selectedSenders.clear();
                              }),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _searchCtrl,
                              onChanged: (v) => setState(() {
                                _options = effectiveOptions.copyWith(
                                  searchQuery: v,
                                );
                              }),
                              style: TextStyle(
                                color: pal.textPrimary,
                                fontSize: 13,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: isRu
                                    ? 'Фильтр по отправителю или теме…'
                                    : 'Filter sender or subject…',
                                prefixIcon: Icon(
                                  Icons.search_rounded,
                                  size: 18,
                                  color: pal.textMeta,
                                ),
                                suffixIcon: _searchCtrl.text.isNotEmpty
                                    ? IconButton(
                                        icon: Icon(
                                          Icons.close_rounded,
                                          size: 16,
                                          color: pal.textMeta,
                                        ),
                                        onPressed: () {
                                          _searchCtrl.clear();
                                          setState(() {
                                            _options =
                                                effectiveOptions.copyWith(
                                              searchQuery: '',
                                            );
                                          });
                                        },
                                      )
                                    : null,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (final sortMode in CleanupSortMode.values)
                            GlassFilterChip(
                              label: _sortLabel(sortMode, isRu),
                              active: effectiveOptions.sortMode == sortMode,
                              onTap: () => setState(() {
                                _options = effectiveOptions.copyWith(
                                  sortMode: sortMode,
                                );
                              }),
                            ),
                          Text(
                            isRu
                                ? 'Найдено: ${report.candidateCount} писем (${report.groups.length} отправ.) · ~${formatBytes(report.candidateSizeBytes, isRu: true)}'
                                : 'Found: ${report.candidateCount} emails (${report.groups.length} senders) · ~${formatBytes(report.candidateSizeBytes, isRu: false)}',
                            style: TextStyle(
                              color: pal.textMeta,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          GlassPillButton(
                            key: const Key('cleanup_select_all_btn'),
                            compact: true,
                            icon: Icons.done_all_rounded,
                            label: isRu ? 'Выбрать всё' : 'Select all',
                            onTap: report.groups.isEmpty
                                ? null
                                : () => setState(() {
                                      _selectedSenders
                                        ..clear()
                                        ..addAll(activeGroupKeys);
                                    }),
                          ),
                          if (_selectedSenders.isNotEmpty)
                            GlassPillButton(
                              key: const Key('cleanup_clear_sel_btn'),
                              compact: true,
                              icon: Icons.deselect_rounded,
                              label: isRu ? 'Снять выбор' : 'Clear',
                              onTap: () => setState(_selectedSenders.clear),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // 5. Sender Groups List
                if (report.groups.isEmpty)
                  FrostedPanel(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 28,
                    ),
                    child: Column(
                      children: [
                        Icon(
                          Icons.verified_outlined,
                          size: 36,
                          color: pal.emerald,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          isRu
                              ? 'Безопасных кандидатов для чистки по выбранным фильтрам нет — всё чисто или под защитой Белого щита.'
                              : 'No safe cleanup candidates match these filters — inbox is clean or protected by White Shield.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: pal.textBody,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  for (var idx = 0; idx < report.groups.length; idx++) ...[
                    if (idx > 0) const SizedBox(height: 8),
                    _SenderGroupCard(
                      group: report.groups[idx],
                      isRu: isRu,
                      selected: _selectedSenders
                          .contains(report.groups[idx].senderEmail),
                      expanded: _expandedSenders
                          .contains(report.groups[idx].senderEmail),
                      formatDate: _formatDate,
                      onToggleSelected: () {
                        final key = report.groups[idx].senderEmail;
                        setState(() {
                          if (!_selectedSenders.add(key)) {
                            _selectedSenders.remove(key);
                          }
                        });
                      },
                      onToggleExpanded: () {
                        final key = report.groups[idx].senderEmail;
                        setState(() {
                          if (!_expandedSenders.add(key)) {
                            _expandedSenders.remove(key);
                          }
                        });
                      },
                      onProtectSender: () async {
                        final key = report.groups[idx].senderEmail;
                        setState(() => _selectedSenders.remove(key));
                        await notifier.addCleanupProtectedSender(key);
                      },
                      onOpenMessage: widget.onOpenMessage,
                    ),
                  ],
              ],
            ),
          ),

          // 6. Sticky Bottom Action Bar
          if (selectedMessagesCount > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              decoration: BoxDecoration(
                color: pal.toolbarBg,
                border: Border(top: BorderSide(color: pal.border)),
              ),
              child: SafeArea(
                top: false,
                child: Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      isRu
                          ? 'Выбрано: $selectedMessagesCount писем от ${selectedGroups.length} отправ. (~${formatBytes(selectedSizeBytes, isRu: true)})'
                          : 'Selected: $selectedMessagesCount emails from ${selectedGroups.length} senders (~${formatBytes(selectedSizeBytes, isRu: false)})',
                      style: TextStyle(
                        color: pal.textTitle,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GlassPillButton(
                          key: const Key('cleanup_archive_btn'),
                          icon: Icons.archive_outlined,
                          label: isRu ? 'В архив' : 'Archive',
                          onTap: _busy
                              ? null
                              : () => _confirmAndMove(
                                    selectedGroups: selectedGroups,
                                    targetFolder: MailFolder.archive,
                                    notifier: notifier,
                                  ),
                        ),
                        const SizedBox(width: 8),
                        GlassPillButton(
                          key: const Key('cleanup_trash_btn'),
                          filled: true,
                          accent: pal.rose,
                          icon: Icons.delete_outline_rounded,
                          label: isRu
                              ? 'В Корзину ($selectedMessagesCount)'
                              : 'Move to Trash ($selectedMessagesCount)',
                          onTap: _busy
                              ? null
                              : () => _confirmAndMove(
                                    selectedGroups: selectedGroups,
                                    targetFolder: MailFolder.trash,
                                    notifier: notifier,
                                  ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SenderGroupCard extends StatelessWidget {
  final CleanupSenderGroup group;
  final bool isRu;
  final bool selected;
  final bool expanded;
  final String Function(int ms) formatDate;
  final VoidCallback onToggleSelected;
  final VoidCallback onToggleExpanded;
  final VoidCallback onProtectSender;
  final void Function(String messageId) onOpenMessage;

  const _SenderGroupCard({
    required this.group,
    required this.isRu,
    required this.selected,
    required this.expanded,
    required this.formatDate,
    required this.onToggleSelected,
    required this.onToggleExpanded,
    required this.onProtectSender,
    required this.onOpenMessage,
  });

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final initial = group.displayName.trim().isNotEmpty
        ? group.displayName.trim().substring(0, 1).toUpperCase()
        : '?';

    final String safetyBadge;
    final Color safetyColor;
    if (group.hasUnsubscribe) {
      safetyBadge = isRu ? 'Рассылка' : 'Newsletter';
      safetyColor = pal.violet;
    } else if (group.isNoreply) {
      safetyBadge = isRu ? 'Автоуведомление' : 'Auto-alert';
      safetyColor = pal.accent;
    } else if (group.safetyLevel == CleanupSafetyLevel.high) {
      safetyBadge = isRu ? 'Без ответов' : 'Unanswered';
      safetyColor = pal.emerald;
    } else {
      safetyBadge = isRu ? 'Обычный' : 'Standard';
      safetyColor = pal.textMeta;
    }

    final previewCount = group.messages.length > 5 ? 5 : group.messages.length;
    final remainingCount = group.messages.length - previewCount;

    return FrostedPanel(
      key: Key('cleanup_group_${group.senderEmail}'),
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
      borderColor: selected ? pal.accent.withValues(alpha: 0.65) : pal.border,
      backgroundColor:
          selected ? pal.selectedRowBg : pal.cardBg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Checkbox(
                value: selected,
                onChanged: (_) => onToggleSelected(),
                activeColor: pal.accent,
                checkColor: pal.onAccent,
              ),
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: safetyColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Text(
                  initial,
                  style: TextStyle(
                    color: safetyColor,
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: InkWell(
                  onTap: onToggleExpanded,
                  borderRadius: BorderRadius.circular(6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        group.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: pal.textTitle,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        group.senderEmail,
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
              ),
              IconButton(
                key: Key('cleanup_expand_${group.senderEmail}'),
                tooltip: expanded
                    ? (isRu ? 'Свернуть примеры' : 'Collapse preview')
                    : (isRu ? 'Показать письма' : 'Show sample emails'),
                icon: Icon(
                  expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 20,
                  color: pal.textBody,
                ),
                onPressed: onToggleExpanded,
              ),
              IconButton(
                key: Key('cleanup_protect_${group.senderEmail}'),
                tooltip: isRu
                    ? 'Защитить отправителя навсегда'
                    : 'Protect sender forever',
                icon: Icon(
                  Icons.shield_outlined,
                  size: 19,
                  color: pal.emerald,
                ),
                onPressed: onProtectSender,
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 48, right: 6, top: 2),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                _MiniStatPill(
                  text: isRu
                      ? '${group.totalCount} писем'
                      : '${group.totalCount} emails',
                  color: pal.accent,
                ),
                if (group.unreadCount > 0)
                  _MiniStatPill(
                    text: isRu
                        ? 'непроч. ${group.unreadCount}'
                        : '${group.unreadCount} unread',
                    color: pal.amber,
                  ),
                _MiniStatPill(
                  text: formatBytes(group.totalSizeBytes, isRu: isRu),
                  color: pal.textMeta,
                ),
                _MiniStatPill(
                  text: safetyBadge,
                  color: safetyColor,
                ),
              ],
            ),
          ),
          if (expanded) ...[
            Divider(height: 14, color: pal.hairline),
            for (var i = 0; i < previewCount; i++)
              InkWell(
                onTap: () => onOpenMessage(group.messages[i].id),
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        group.messages[i].isRead
                            ? Icons.mark_email_read_outlined
                            : Icons.mark_email_unread_outlined,
                        size: 14,
                        color: group.messages[i].isRead
                            ? pal.textMuted
                            : pal.accent,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          group.messages[i].subject,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: pal.textPrimary,
                            fontSize: 12.5,
                            fontWeight: group.messages[i].isRead
                                ? FontWeight.w400
                                : FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _formatSampleMeta(group.messages[i], isRu),
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          color: pal.textMeta,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (remainingCount > 0)
              Padding(
                padding: const EdgeInsets.only(left: 30, top: 4),
                child: Text(
                  isRu
                      ? '+ ещё $remainingCount писем'
                      : '+ $remainingCount more emails',
                  style: TextStyle(
                    color: pal.textMeta,
                    fontSize: 11.5,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  String _formatSampleMeta(MailMessage m, bool isRu) {
    final date = formatDate(m.receivedAtMs);
    if (m.folder == MailFolder.archive) {
      return '${isRu ? 'Архив' : 'Archive'} · $date';
    }
    return date;
  }
}

class _MiniStatPill extends StatelessWidget {
  final String text;
  final Color color;

  const _MiniStatPill({
    required this.text,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
