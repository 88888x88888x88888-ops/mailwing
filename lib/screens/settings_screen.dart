import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../data/provider_presets.dart';
import '../l10n/app_strings.dart';
import '../models/mail_models.dart';
import '../services/backup_service.dart';
import '../services/local_model_manager.dart';
import '../services/mail_store.dart';
import '../services/platform_bridge.dart';
import '../services/update_service.dart';
import '../theme/app_theme.dart';
import '../widgets/glass_widgets.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  final VoidCallback onAddAccount;

  const SettingsScreen({
    super.key,
    required this.onAddAccount,
  });

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _baseUrlCtrl = TextEditingController();
  final _modelCtrl = TextEditingController();
  final _apiKeyCtrl = TextEditingController();

  bool _aiSyncedOnce = false;
  bool _testingAi = false;
  String? _aiTestResult;

  bool _checkingUpdate = false;
  AppUpdateInfo? _updateInfo;
  bool _backupBusy = false;

  @override
  void dispose() {
    _baseUrlCtrl.dispose();
    _modelCtrl.dispose();
    _apiKeyCtrl.dispose();
    super.dispose();
  }

  void _hydrateAiFields(AiConfig cfg) {
    if (_aiSyncedOnce) return;
    _aiSyncedOnce = true;
    _baseUrlCtrl.text = cfg.baseUrl;
    _modelCtrl.text = cfg.model;
  }

  Future<void> _saveAiConfig() async {
    final store = ref.read(mailStoreProvider);
    final notifier = ref.read(mailStoreProvider.notifier);
    final rawKey = _apiKeyCtrl.text.trim();
    final encKey = rawKey.isNotEmpty
        ? await PlatformBridge.protectSecret(rawKey)
        : store.settings.aiConfig.encryptedApiKey;

    await notifier.updateSettings(
      store.settings.copyWith(
        aiConfig: store.settings.aiConfig.copyWith(
          baseUrl: _baseUrlCtrl.text.trim(),
          model: _modelCtrl.text.trim(),
          encryptedApiKey: encKey,
        ),
      ),
    );
    if (!mounted) return;
    _apiKeyCtrl.clear();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          store.settings.lang == 'ru'
              ? 'Настройки ИИ сохранены (ключ зашифрован).'
              : 'AI settings saved (API key encrypted).',
        ),
      ),
    );
  }

  Future<void> _testAi() async {
    await _saveAiConfig();
    if (!mounted) return;
    final store = ref.read(mailStoreProvider);
    final notifier = ref.read(mailStoreProvider.notifier);
    setState(() {
      _testingAi = true;
      _aiTestResult = null;
    });
    try {
      final res = await notifier.aiService.testLlmConnection(
        store.settings.aiConfig,
        isRu: store.settings.lang == 'ru',
      );
      if (mounted) setState(() => _aiTestResult = res);
    } catch (e) {
      if (mounted) setState(() => _aiTestResult = e.toString());
    } finally {
      if (mounted) setState(() => _testingAi = false);
    }
  }

  Future<void> _checkUpdates() async {
    setState(() {
      _checkingUpdate = true;
      _updateInfo = null;
    });
    final info = await AppUpdateService().checkForUpdate();
    if (mounted) {
      setState(() {
        _checkingUpdate = false;
        _updateInfo = info;
      });
    }
  }

  Future<void> _showAccountColorPicker({
    required BuildContext context,
    required MailAccount account,
    required MailStoreNotifier notifier,
    required bool isRu,
  }) async {
    final result = await showDialog<({String colorHex, String badgeLabel})>(
      context: context,
      builder: (_) => _AccountBadgeDialog(account: account, isRu: isRu),
    );
    if (result != null) {
      await notifier.updateAccountBadge(
        account.id,
        colorHex: result.colorHex,
        badgeLabel: result.badgeLabel,
      );
    }
  }

  Future<void> _exportBackup() async {
    final store = ref.read(mailStoreProvider);
    final notifier = ref.read(mailStoreProvider.notifier);
    final isRu = store.settings.lang == 'ru';

    final passphrase = await showDialog<String>(
      context: context,
      builder: (_) => _BackupExportDialog(
        isRu: isRu,
        realAccountCount: store.realAccountCount,
      ),
    );
    if (passphrase == null || !mounted) return;

    setState(() => _backupBusy = true);
    File? tempExportFile;
    try {
      final encryptedJson = await notifier.exportEncryptedBackup(passphrase);
      final now = DateTime.now();
      String two(int n) => n.toString().padLeft(2, '0');
      final suggestedName =
          'mailwing-backup-${now.year}-${two(now.month)}-${two(now.day)}.mwbackup';

      String? savedLocation;
      if (Platform.isAndroid) {
        final tmp = File(
          p.join(
            Directory.systemTemp.path,
            'mailwing_export_${now.millisecondsSinceEpoch}.mwbackup',
          ),
        );
        tempExportFile = tmp;
        await tmp.writeAsString(encryptedJson, flush: true);
        savedLocation = await PlatformBridge.saveAttachmentPath(
          suggestedName,
          sourcePath: tmp.path,
          mimeType: 'application/octet-stream',
        );
      } else {
        final destPath = await PlatformBridge.saveAttachmentPath(suggestedName);
        if (destPath != null && destPath.isNotEmpty) {
          await File(destPath).writeAsString(encryptedJson, flush: true);
          savedLocation = destPath;
        }
      }

      if (!mounted || savedLocation == null) return;
      final count = store.realAccountCount;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isRu
                ? 'Резервная копия сохранена ($count ящ.). Перешлите файл .mwbackup на второе устройство.'
                : 'Encrypted backup saved ($count mailboxes). Send the .mwbackup file to your second device.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isRu ? 'Ошибка экспорта: $e' : 'Export failed: $e',
          ),
        ),
      );
    } finally {
      if (tempExportFile != null && await tempExportFile.exists()) {
        try {
          await tempExportFile.delete();
        } catch (_) {}
      }
      if (mounted) {
        setState(() => _backupBusy = false);
      }
    }
  }

  Future<void> _importBackup() async {
    final store = ref.read(mailStoreProvider);
    final notifier = ref.read(mailStoreProvider.notifier);
    final isRu = store.settings.lang == 'ru';

    final pickedPath = await PlatformBridge.pickAttachmentPath();
    if (pickedPath == null || pickedPath.trim().isEmpty || !mounted) return;

    setState(() => _backupBusy = true);
    final pickedFile = File(pickedPath);
    var shouldDeletePickedCopy = false;
    try {
      if (Platform.isAndroid) {
        final appDir = await PlatformBridge.resolveAppDataDir();
        final attachmentsDir = p.normalize(p.join(appDir.path, 'attachments'));
        if (p.isWithin(attachmentsDir, p.normalize(pickedFile.path))) {
          shouldDeletePickedCopy = true;
        }
      }

      if (!await pickedFile.exists()) {
        throw StateError(isRu ? 'Файл не найден.' : 'File not found.');
      }
      final fileLen = await pickedFile.length();
      if (fileLen > BackupService.kMaxBackupBytes) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                isRu
                    ? 'Файл слишком большой для резервной копии MailWing (лимит 5 МБ).'
                    : 'File is too large for a MailWing backup (5 MB limit).',
              ),
            ),
          );
        }
        return;
      }

      final raw = await pickedFile.readAsString();
      if (!BackupService.isValidBackupEnvelope(raw)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                isRu
                    ? 'Это не зашифрованный файл настроек MailWing (.mwbackup).'
                    : 'This is not a valid MailWing (.mwbackup) settings file.',
              ),
            ),
          );
        }
        return;
      }

      if (!mounted) return;
      final res = await showDialog<BackupImportResult>(
        context: context,
        builder: (_) => _BackupImportDialog(
          isRu: isRu,
          onSubmit: (passphrase, merge) => notifier.importEncryptedBackup(
            raw,
            passphrase,
            replaceExisting: !merge,
          ),
        ),
      );
      if (res == null || !mounted) return;

      _aiSyncedOnce = false;
      final updatedSettings = ref.read(mailStoreProvider).settings;
      _hydrateAiFields(updatedSettings.aiConfig);
      final nextRu = updatedSettings.lang == 'ru';

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            nextRu
                ? 'Импортировано: добавлено ${res.addedAccounts}, обновлено ${res.updatedAccounts} (всего ящиков: ${res.totalAccounts}). Запущена синхронизация.'
                : 'Imported: ${res.addedAccounts} added, ${res.updatedAccounts} updated (total mailboxes: ${res.totalAccounts}). Sync started.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isRu ? 'Ошибка импорта: $e' : 'Import failed: $e',
          ),
        ),
      );
    } finally {
      if (shouldDeletePickedCopy && await pickedFile.exists()) {
        try {
          await pickedFile.delete();
        } catch (_) {}
      }
      if (mounted) {
        setState(() => _backupBusy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final store = ref.watch(mailStoreProvider);
    final notifier = ref.read(mailStoreProvider.notifier);
    final isRu = store.settings.lang == 'ru';
    final s = AppStrings(isRu);
    final aiCfg = store.settings.aiConfig;
    _hydrateAiFields(aiCfg);

    final activePreset = kAiProviderPresets.firstWhere(
      (p) => p.id == aiCfg.provider.name,
      orElse: () => kAiProviderPresets.first,
    );

    return Container(
      color: pal.readingPaneBg,
      child: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                isRu ? 'НАСТРОЙКИ И ИИ' : 'SETTINGS & LOCAL AI',
                style: TextStyle(color: pal.textMeta,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.0,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                isRu
                    ? 'Ящики, 100% оффлайн-ИИ и обновления'
                    : 'Mailboxes, 100% Offline AI & Updates',
                style: TextStyle(color: pal.textTitle,
                  fontSize: 23,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 16),

              // 1. Mailboxes (Unlimited)
              FrostedPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.mail_outline_rounded,
                          color: AppColors.cyan,
                          size: 19,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            isRu
                                ? 'Почтовые ящики (${store.realAccountCount} реал.)'
                                : 'Mailboxes (${store.realAccountCount} real)',
                            style: TextStyle(color: pal.textTitle,
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.emerald.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            isRu ? 'Без ограничений' : 'Unlimited',
                            style: const TextStyle(
                              color: AppColors.emerald,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    for (final acc in store.accounts) ...[
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: pal.chipBg,
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(color: pal.hairline),
                        ),
                        child: Row(
                          children: [
                            Tooltip(
                              message: isRu
                                  ? 'Настроить цвет и буквы кружка аккаунта'
                                  : 'Customize account circle color & letters',
                              child: InkWell(
                                onTap: () => _showAccountColorPicker(
                                  context: context,
                                  account: acc,
                                  notifier: notifier,
                                  isRu: isRu,
                                ),
                                borderRadius: BorderRadius.circular(99),
                                child: Container(
                                  width: 28,
                                  height: 28,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: parseAccountColor(acc.colorHex),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.white.withValues(alpha: 0.45),
                                      width: 1.4,
                                    ),
                                  ),
                                  alignment: Alignment.center,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      accountBadgeText(
                                        acc.name,
                                        acc.email,
                                        badgeLabel: acc.badgeLabel,
                                      ),
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        color: accountBadgeForeground(
                                          parseAccountColor(acc.colorHex),
                                        ),
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          acc.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(color: pal.textPrimary,
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13.5,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 1.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: pal.chipBg,
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          acc.isDemo
                                              ? 'DEMO'
                                              : (acc.authMethod ==
                                                      AuthMethod.oauth2
                                                  ? 'OAuth2'
                                                  : 'IMAP'),
                                          style: TextStyle(color: pal.textMeta,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  Text(
                                    acc.syncError != null
                                        ? '${acc.email} · ⚠ ${acc.syncError}'
                                        : '${acc.email} · ${acc.imapHost}:${acc.imapPort}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: acc.syncError != null
                                          ? AppColors.rose
                                          : AppColors.textMeta,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              key: Key('account_color_btn_${acc.id}'),
                              onPressed: () => _showAccountColorPicker(
                                context: context,
                                account: acc,
                                notifier: notifier,
                                isRu: isRu,
                              ),
                              tooltip: isRu
                                  ? 'Цвет и буквы кружка аккаунта'
                                  : 'Account circle color & letters',
                              icon: Icon(
                                Icons.palette_outlined,
                                size: 18,
                                color: parseAccountColor(acc.colorHex),
                              ),
                            ),
                            if (!acc.isDemo)
                              IconButton(
                                key: Key('account_load_history_btn_${acc.id}'),
                                onPressed: store.isLoadingOlderFor(acc.id)
                                    ? null
                                    : () => notifier.loadAllMailboxHistory(
                                          accountId: acc.id,
                                          forceRecheck: store
                                              .isFullMailboxHistoryComplete(
                                            accountId: acc.id,
                                          ),
                                        ),
                                tooltip: isRu
                                    ? 'Скачать всю почту с сервера (все папки и ярлыки)'
                                    : 'Download all mail from server (all folders & labels)',
                                icon: const Icon(
                                  Icons.cloud_download_outlined,
                                  size: 18,
                                  color: AppColors.emerald,
                                ),
                              ),
                            IconButton(
                              onPressed: () => notifier.syncAccount(acc.id),
                              tooltip: s.syncNow,
                              icon: const Icon(
                                Icons.sync_rounded,
                                size: 18,
                                color: AppColors.cyan,
                              ),
                            ),
                            IconButton(
                              onPressed: () => notifier.removeAccount(acc.id),
                              tooltip: s.delete,
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 18,
                                color: AppColors.rose,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        GlassPillButton(
                          icon: Icons.add_rounded,
                          label: s.addAccount,
                          filled: true,
                          accent: AppColors.cyan,
                          onTap: widget.onAddAccount,
                        ),
                        if (store.hasDemoAccounts)
                          GlassPillButton(
                            icon: Icons.cleaning_services_outlined,
                            label: s.removeDemoWorkspace,
                            onTap: () => notifier.clearDemoAccounts(),
                          )
                        else
                          GlassPillButton(
                            icon: Icons.restore_rounded,
                            label: s.restoreDemoWorkspace,
                            onTap: () => notifier.restoreDemoAccounts(),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 1b. Cross-device Encrypted Backup Export / Import (PC <-> Phone)
              FrostedPanel(
                borderColor: AppColors.cyan.withValues(alpha: 0.34),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.swap_horiz_rounded,
                          color: AppColors.cyan,
                          size: 19,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            isRu
                                ? 'Перенос между ПК и телефоном'
                                : 'Transfer between PC & Phone',
                            style: TextStyle(
                              color: pal.textTitle,
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.emerald.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '.mwbackup',
                            style: const TextStyle(
                              color: AppColors.emerald,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      isRu
                          ? 'Сохраните все почтовые ящики (включая пароли/OAuth2-токены, цвета и буквы кружков), доверенных отправителей, настройки ИИ и интерфейса в один зашифрованный файл. Просто передайте его с компьютера на телефон или обратно.'
                          : 'Save all mailboxes (including passwords/OAuth2 tokens, circle colors & letters), trusted senders, AI and UI settings into a single passphrase-encrypted file. Send it between your PC and phone to skip setting up accounts twice.',
                      style: TextStyle(
                        color: pal.textBody,
                        fontSize: 12.5,
                        height: 1.42,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        GlassPillButton(
                          key: const Key('settings_export_backup_btn'),
                          icon: Icons.upload_file_rounded,
                          label: isRu
                              ? 'Экспорт настроек (.mwbackup)'
                              : 'Export settings (.mwbackup)',
                          filled: true,
                          accent: AppColors.cyan,
                          onTap: _backupBusy ? null : _exportBackup,
                        ),
                        GlassPillButton(
                          key: const Key('settings_import_backup_btn'),
                          icon: Icons.download_for_offline_outlined,
                          label:
                              isRu ? 'Импорт настроек' : 'Import settings',
                          accent: AppColors.emerald,
                          onTap: _backupBusy ? null : _importBackup,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 2. Built-in AI Assistant & Local GGUF Models (llama.cpp)
              FrostedPanel(
                borderColor: AppColors.violet.withValues(alpha: 0.4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.auto_awesome_rounded,
                          color: aiCfg.enabled
                              ? AppColors.violet
                              : AppColors.textMuted,
                          size: 19,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            isRu
                                ? 'Встроенный ИИ-помощник'
                                : 'Built-in AI Assistant',
                            style: TextStyle(color: pal.textTitle,
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Text(
                          aiCfg.enabled
                              ? (isRu ? 'Вкл' : 'On')
                              : (isRu ? 'Выкл' : 'Off'),
                          style: TextStyle(
                            color: aiCfg.enabled
                                ? AppColors.emerald
                                : AppColors.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Switch.adaptive(
                          value: aiCfg.enabled,
                          onChanged: (v) => notifier.updateSettings(
                            store.settings.copyWith(
                              aiConfig: aiCfg.copyWith(enabled: v),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (!aiCfg.enabled) ...[
                      const SizedBox(height: 6),
                      Text(
                        isRu
                            ? 'ИИ-помощник отключён — максимальная скорость запуска и интерфейса без нагрузки на CPU и GPU. Включите переключатель выше, если понадобится.'
                            : 'AI Assistant is disabled for maximum speed and zero CPU/GPU overhead. Toggle the switch above anytime.',
                        style: TextStyle(color: pal.textMeta,
                          fontSize: 12.5,
                          height: 1.42,
                        ),
                      ),
                    ] else ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 7,
                      runSpacing: 7,
                      children: [
                        for (final p in kAiProviderPresets)
                          GlassFilterChip(
                            label: p.label,
                            active: aiCfg.provider.name == p.id,
                            accent: AppColors.violet,
                            onTap: () {
                              final kind = AiProviderKind.fromString(p.id);
                              _baseUrlCtrl.text = p.defaultBaseUrl;
                              _modelCtrl.text = p.defaultModel;
                              notifier.updateSettings(
                                store.settings.copyWith(
                                  aiConfig: aiCfg.copyWith(
                                    provider: kind,
                                    baseUrl: p.defaultBaseUrl,
                                    model: p.defaultModel,
                                  ),
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      isRu ? activePreset.hintRu : activePreset.hintEn,
                      style: TextStyle(color: pal.textBody,
                        fontSize: 12.5,
                        height: 1.42,
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Local GGUF Model Cards (Gemma 3 1B + Qwen 3 1.7B)
                    if (aiCfg.provider == AiProviderKind.localGguf) ...[
                      for (final spec in LocalModelManager.catalog) ...[
                        _buildLocalModelCard(
                          spec: spec,
                          installed: store.installedModelIds.contains(spec.id),
                          selected: aiCfg.activeLocalModelId == spec.id,
                          download: store.modelDownload?.modelId == spec.id
                              ? store.modelDownload
                              : null,
                          isRu: isRu,
                          onSelect: () => notifier.updateSettings(
                            store.settings.copyWith(
                              aiConfig: aiCfg.copyWith(
                                provider: AiProviderKind.localGguf,
                                activeLocalModelId: spec.id,
                              ),
                            ),
                          ),
                          onDownload: () => notifier.downloadLocalModel(spec),
                          onCancel: notifier.cancelModelDownload,
                          onDelete: () => notifier.deleteLocalModel(spec),
                        ),
                        const SizedBox(height: 8),
                      ],
                      if (Platform.isWindows) ...[
                        const SizedBox(height: 4),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: (store.gpuStatus.active
                                    ? AppColors.emerald
                                    : AppColors.cyan)
                                .withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(
                              color: (store.gpuStatus.active
                                      ? AppColors.emerald
                                      : AppColors.cyan)
                                  .withValues(alpha: 0.35),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.memory_rounded,
                                    size: 16,
                                    color: store.gpuStatus.active
                                        ? AppColors.emerald
                                        : AppColors.cyan,
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: Text(
                                      store.gpuStatus.active
                                          ? (isRu
                                              ? 'Ускорение GPU активно: ${store.gpuStatus.backendName}${store.gpuStatus.deviceName.isNotEmpty ? ' · ${store.gpuStatus.deviceName}' : ''}'
                                              : 'GPU Acceleration Active: ${store.gpuStatus.backendName}${store.gpuStatus.deviceName.isNotEmpty ? ' · ${store.gpuStatus.deviceName}' : ''}')
                                          : (isRu
                                              ? 'Ускорение GPU: сейчас CPU (включите Vulkan или CUDA для ускорения в 3–10×)'
                                              : 'GPU Acceleration: currently CPU (enable Vulkan or CUDA for 3–10× faster AI)'),
                                      style: TextStyle(color: pal.textPrimary,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (store.gpuStatus.downloading) ...[
                                const SizedBox(height: 8),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(999),
                                  child: LinearProgressIndicator(
                                    value: store.gpuStatus.progress > 0
                                        ? store.gpuStatus.progress
                                        : null,
                                    minHeight: 5,
                                    backgroundColor: pal.chipBg,
                                    valueColor:
                                        const AlwaysStoppedAnimation<Color>(
                                      AppColors.cyan,
                                    ),
                                  ),
                                ),
                              ] else ...[
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    if (!store.gpuStatus.active)
                                      GlassPillButton(
                                        icon: Icons.rocket_launch_rounded,
                                        label: isRu
                                            ? 'Включить GPU (Vulkan · ~13 МБ)'
                                            : 'Enable GPU (Vulkan · ~13 MB)',
                                        filled: true,
                                        accent: AppColors.emerald,
                                        compact: true,
                                        onTap: () => notifier
                                            .enableWindowsGpuBackend(
                                          preferredPack: 'vulkan',
                                        ),
                                      ),
                                    if (store.gpuStatus.hasCuda &&
                                        store.gpuStatus.backendName != 'CUDA')
                                      GlassPillButton(
                                        icon: Icons.bolt_rounded,
                                        label: isRu
                                            ? 'NVIDIA CUDA (макс. скорость)'
                                            : 'NVIDIA CUDA (Max Speed)',
                                        accent: AppColors.cyan,
                                        compact: true,
                                        onTap: () => notifier
                                            .enableWindowsGpuBackend(
                                          preferredPack: 'cuda',
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ] else if (aiCfg.provider != AiProviderKind.offline) ...[
                      TextField(
                        controller: _baseUrlCtrl,
                        style: TextStyle(color: pal.textPrimary),
                        decoration: const InputDecoration(
                          labelText: 'OpenAI-Compatible Base URL',
                          hintText: 'http://127.0.0.1:11434/v1',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _modelCtrl,
                        style: TextStyle(color: pal.textPrimary),
                        decoration: const InputDecoration(
                          labelText: 'Model ID',
                          hintText: 'qwen2.5:7b / gpt-4o-mini / gemini-2.5-flash',
                        ),
                      ),
                      if (activePreset.requiresApiKey ||
                          aiCfg.provider == AiProviderKind.custom) ...[
                        const SizedBox(height: 10),
                        TextField(
                          controller: _apiKeyCtrl,
                          obscureText: true,
                          style: TextStyle(color: pal.textPrimary),
                          decoration: InputDecoration(
                            labelText: isRu
                                ? 'API-ключ (хранится зашифрованным)'
                                : 'API Key (stored encrypted)',
                            hintText: aiCfg.encryptedApiKey.isNotEmpty
                                ? (isRu
                                    ? 'Ключ сохранён (введите новый для замены)'
                                    : 'Key saved (enter new to replace)')
                                : 'sk-…',
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                    ],

                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        isRu
                            ? 'Автоанализ открытых писем (во время простоя)'
                            : 'Auto-analyze opened emails when idle',
                        style: TextStyle(color: pal.textPrimary,
                          fontSize: 13.5,
                        ),
                      ),
                      subtitle: Text(
                        isRu
                            ? 'Нейросеть запускается только после полной отрисовки письма и паузы, не тормозя интерфейс.'
                            : 'Runs only after the email finishes rendering and UI is idle.',
                        style: TextStyle(color: pal.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                      value: aiCfg.autoSummarizeOnOpen,
                      onChanged: (v) => notifier.updateSettings(
                        store.settings.copyWith(
                          aiConfig: aiCfg.copyWith(autoSummarizeOnOpen: v),
                        ),
                      ),
                    ),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        isRu
                            ? 'Автоматическая умная сортировка при синхронизации'
                            : 'Auto-triage incoming emails on sync',
                        style: TextStyle(color: pal.textPrimary,
                          fontSize: 13.5,
                        ),
                      ),
                      value: aiCfg.autoTriageOnSync,
                      onChanged: (v) => notifier.updateSettings(
                        store.settings.copyWith(
                          aiConfig: aiCfg.copyWith(autoTriageOnSync: v),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (aiCfg.provider != AiProviderKind.localGguf &&
                            aiCfg.provider != AiProviderKind.offline)
                          GlassPillButton(
                            icon: Icons.save_outlined,
                            label: s.save,
                            filled: true,
                            accent: AppColors.violet,
                            onTap: _saveAiConfig,
                          ),
                        GlassPillButton(
                          icon: _testingAi ? null : Icons.bolt_rounded,
                          label: _testingAi
                              ? (isRu ? 'Проверка…' : 'Testing…')
                              : (isRu ? 'Проверить ИИ' : 'Test AI'),
                          accent: AppColors.violet,
                          onTap: _testingAi ? null : _testAi,
                        ),
                      ],
                    ),
                    if (_aiTestResult != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _aiTestResult!,
                        style: const TextStyle(
                          color: AppColors.emerald,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 3. General, Privacy & Windows Autostart
              FrostedPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isRu ? 'Общие и приватность' : 'General & Privacy',
                      style: TextStyle(color: pal.textTitle,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            isRu ? 'Язык интерфейса' : 'Interface language',
                            style: TextStyle(color: pal.textPrimary,
                              fontSize: 13.5,
                            ),
                          ),
                        ),
                        GlassFilterChip(
                          label: 'Русский',
                          active: isRu,
                          onTap: () => notifier.setLang('ru'),
                        ),
                        const SizedBox(width: 6),
                        GlassFilterChip(
                          label: 'English',
                          active: !isRu,
                          onTap: () => notifier.setLang('en'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        s.blockRemoteImagesSetting,
                        style: TextStyle(color: pal.textPrimary,
                          fontSize: 13.5,
                        ),
                      ),
                      value: store.settings.blockRemoteImages,
                      onChanged: (v) => notifier.updateSettings(
                        store.settings.copyWith(blockRemoteImages: v),
                      ),
                    ),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        isRu
                            ? 'Скрывать верхнюю панель письма при прокрутке вниз'
                            : 'Auto-hide reading header on scroll down',
                        style: TextStyle(
                          color: pal.textPrimary,
                          fontSize: 13.5,
                        ),
                      ),
                      subtitle: Text(
                        isRu
                            ? 'Даёт больше места для текста письма. Потяните вниз — верхняя панель вернётся.'
                            : 'Frees more space for reading. Pull or scroll down to show the header again.',
                        style: TextStyle(
                          color: pal.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                      value: store.settings.autoHideReadingHeader,
                      onChanged: (v) => notifier.updateSettings(
                        store.settings.copyWith(autoHideReadingHeader: v),
                      ),
                    ),
                    if (store.settings.trustedSenders.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        isRu
                            ? 'Доверенные отправители (Не спам)'
                            : 'Trusted senders (Not spam)',
                        style: TextStyle(
                          color: pal.textPrimary,
                          fontSize: 13.5,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        isRu
                            ? 'Письма с этих адресов автоматически переносятся во Входящие и больше не попадают в спам.'
                            : 'Emails from these addresses are automatically moved to Inbox instead of Spam.',
                        style: TextStyle(
                          color: pal.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final email in store.settings.trustedSenders)
                            InputChip(
                              label: Text(
                                email,
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  color: pal.textPrimary,
                                  fontSize: 11.5,
                                ),
                              ),
                              deleteIconColor: pal.textMuted,
                              backgroundColor:
                                  pal.emerald.withValues(alpha: 0.12),
                              side: BorderSide(
                                color: pal.emerald.withValues(alpha: 0.35),
                              ),
                              onDeleted: () =>
                                  notifier.removeTrustedSender(email),
                            ),
                        ],
                      ),
                    ],
                    if (Platform.isWindows)
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          s.autostartWindows,
                          style: TextStyle(color: pal.textPrimary,
                            fontSize: 13.5,
                          ),
                        ),
                        subtitle: Text(
                          'HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run',
                          style: TextStyle(color: pal.textMuted,
                            fontSize: 11,
                          ),
                        ),
                        value: store.settings.autostartWindows,
                        onChanged: (v) => notifier.setAutostartWindows(v),
                      ),
                    const SizedBox(height: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isRu ? 'Сортировка писем' : 'Message list sorting',
                          style: TextStyle(color: pal.textPrimary,
                            fontSize: 13.5,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          isRu
                              ? 'В режиме «Непрочитанные сверху» свежие письма отделяются от прочитанных, а открытое письмо уходит вниз при переходе на следующее.'
                              : 'In "Unread first" mode, fresh emails stay separated at the top and a read email moves down once you switch to another.',
                          style: TextStyle(color: pal.textMuted,
                            fontSize: 11.5,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final mode in MailSortMode.values)
                              GlassFilterChip(
                                label: s.sortModeLabel(mode),
                                active: store.settings.mailSortMode == mode,
                                accent: AppColors.cyan,
                                onTap: () => notifier.updateSettings(
                                  store.settings.copyWith(mailSortMode: mode),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isRu
                              ? 'Писем на папку при синхронизации'
                              : 'Messages per folder on sync',
                          style: TextStyle(color: pal.textPrimary,
                            fontSize: 13.5,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          isRu
                              ? 'После изменения нажмите «Обновить» — недостающие письма догрузятся автоматически.'
                              : 'Tap Sync after changing — older messages backfill automatically.',
                          style: TextStyle(color: pal.textMuted,
                            fontSize: 11.5,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final limit in const [50, 150, 500, 1000])
                              GlassFilterChip(
                                label: '$limit',
                                active: store.settings.syncLimitPerFolder == limit,
                                accent: AppColors.cyan,
                                onTap: () => notifier.updateSettings(
                                  store.settings.copyWith(
                                    syncLimitPerFolder: limit,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isRu
                              ? 'Задержка Undo Send (сек)'
                              : 'Undo Send delay (sec)',
                          style: TextStyle(color: pal.textPrimary,
                            fontSize: 13.5,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final sec in const [0, 5, 7, 15, 30])
                              GlassFilterChip(
                                label: sec == 0
                                    ? (isRu ? 'Выкл' : 'Off')
                                    : '${sec}s',
                                active: store.settings.undoSendSeconds == sec,
                                onTap: () => notifier.updateSettings(
                                  store.settings.copyWith(undoSendSeconds: sec),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isRu
                              ? 'Автоскрытие уведомлений (сек)'
                              : 'Auto-hide notifications (sec)',
                          style: TextStyle(
                            color: pal.textPrimary,
                            fontSize: 13.5,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final sec in const [3, 5, 8, 12, 20, 0])
                              GlassFilterChip(
                                key: Key('banner_autodismiss_$sec'),
                                label: sec == 0
                                    ? (isRu ? 'Не скрывать' : 'Never')
                                    : (isRu ? '$sec с' : '${sec}s'),
                                active:
                                    store.settings.bannerAutoDismissSeconds ==
                                        sec,
                                onTap: () => notifier.updateSettings(
                                  store.settings.copyWith(
                                    bannerAutoDismissSeconds: sec,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 4. Built-in GitHub Releases Updater & About
              FrostedPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.asset(
                            'assets/app_icon.png',
                            width: 38,
                            height: 38,
                            errorBuilder: (_, _, _) => const Icon(
                              Icons.mail_rounded,
                              color: AppColors.cyan,
                              size: 32,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'MailWing v$kAppVersion',
                                style: TextStyle(
                                  color: pal.textTitle,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                isRu
                                    ? 'DiM-SoTiS · Windows + Android · IMAP/SMTP + OAuth2 + Локальный ИИ'
                                    : 'DiM-SoTiS · Windows + Android · IMAP/SMTP + OAuth2 + Local AI',
                                style: TextStyle(color: pal.textMeta,
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                isRu
                                    ? 'Горячие клавиши: Ctrl+A — выбрать все, Shift+↑/↓ — диапазон, Space — отметить, Esc — снять, S — звёздочка, Delete — удалить, Ctrl+Enter — отправить'
                                    : 'Hotkeys: Ctrl+A — select all, Shift+↑/↓ — range select, Space — toggle select, Esc — clear, S — star, Delete — delete, Ctrl+Enter — send',
                                style: TextStyle(
                                  color: pal.textMuted,
                                  fontSize: 11,
                                ),
                              ),
                              if (Platform.isWindows)
                                FutureBuilder<PortableStorageLayout>(
                                  future: PlatformBridge
                                      .resolveWindowsStorageLayout(),
                                  builder: (_, snap) {
                                    final layout = snap.data;
                                    if (layout == null) {
                                      return const SizedBox.shrink();
                                    }
                                    return Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: SelectableText(
                                        isRu
                                            ? 'Папка данных: ${layout.userDataDir.path}\nМодели и GPU: ${layout.sharedAssetsDir.path}'
                                            : 'Data folder: ${layout.userDataDir.path}\nModels & GPU: ${layout.sharedAssetsDir.path}',
                                        style: TextStyle(
                                          color: pal.textMuted,
                                          fontSize: 10.5,
                                          height: 1.35,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        GlassPillButton(
                          icon: _checkingUpdate
                              ? null
                              : Icons.system_update_alt_rounded,
                          label: _checkingUpdate
                              ? (isRu ? 'Проверка…' : 'Checking…')
                              : s.checkUpdates,
                          accent: AppColors.cyan,
                          onTap: _checkingUpdate ? null : _checkUpdates,
                        ),
                        GlassPillButton(
                          icon: Icons.code_rounded,
                          label: 'GitHub',
                          onTap: () => PlatformBridge.openExternalUrl(
                            'https://github.com/$kGithubRepo',
                          ),
                        ),
                        GlassPillButton(
                          icon: Icons.apps_rounded,
                          label: isRu ? 'Каталог утилит' : 'Apps Catalog',
                          onTap: () =>
                              PlatformBridge.openExternalUrl(kAppsCatalogWeb),
                        ),
                      ],
                    ),
                    if (_updateInfo != null) ...[
                      const SizedBox(height: 10),
                      if (_updateInfo!.error != null)
                        Text(
                          isRu
                              ? 'Релиз на GitHub пока не опубликован или нет сети.'
                              : 'No published GitHub release yet or network unavailable.',
                          style: TextStyle(color: pal.textMeta,
                            fontSize: 12,
                          ),
                        )
                      else if (_updateInfo!.available)
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${s.updateAvailable}: v${_updateInfo!.latestVersion}',
                                style: const TextStyle(
                                  color: AppColors.emerald,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            GlassPillButton(
                              icon: Icons.download_rounded,
                              label: s.downloadUpdate,
                              filled: true,
                              accent: AppColors.emerald,
                              compact: true,
                              onTap: () => PlatformBridge.openExternalUrl(
                                _updateInfo!.downloadUrl,
                              ),
                            ),
                          ],
                        )
                      else
                        Text(
                          '✓ ${s.upToDate} (v${_updateInfo!.currentVersion})',
                          style: const TextStyle(
                            color: AppColors.emerald,
                            fontWeight: FontWeight.w600,
                            fontSize: 12.5,
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }

  Widget _buildLocalModelCard({
    required LocalModelSpec spec,
    required bool installed,
    required bool selected,
    required ModelDownloadProgress? download,
    required bool isRu,
    required VoidCallback onSelect,
    required VoidCallback onDownload,
    required VoidCallback onCancel,
    required VoidCallback onDelete,
  }) {
    final pal = MailPalette.of(context);
    final isDownloading = download != null &&
        (download.stage == ModelDownloadStage.downloading ||
            download.stage == ModelDownloadStage.verifying);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: selected
            ? AppColors.violet.withValues(alpha: 0.14)
            : pal.chipBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selected
              ? AppColors.violet.withValues(alpha: 0.55)
              : pal.hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                installed
                    ? Icons.check_circle_rounded
                    : Icons.memory_rounded,
                size: 18,
                color: installed ? AppColors.emerald : AppColors.violet,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  spec.name(isRu),
                  style: TextStyle(color: pal.textTitle,
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
              ),
              if (installed && selected)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.emerald.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    isRu ? 'Активна' : 'Active',
                    style: const TextStyle(
                      color: AppColors.emerald,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            spec.description(isRu),
            style: TextStyle(color: pal.textBody,
              fontSize: 12,
              height: 1.38,
            ),
          ),
          if (isDownloading) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: download.progress,
              backgroundColor: pal.chipBg,
              color: download.stage == ModelDownloadStage.verifying
                  ? AppColors.emerald
                  : AppColors.violet,
              minHeight: 5,
              borderRadius: BorderRadius.circular(999),
            ),
            const SizedBox(height: 5),
            Row(
              children: [
                Expanded(
                  child: Text(
                    download.stage == ModelDownloadStage.verifying
                        ? (isRu
                            ? 'Проверка SHA-256: ${(download.progress * 100).round()}%'
                            : 'Verifying SHA-256: ${(download.progress * 100).round()}%')
                        : '${(download.downloadedBytes / (1024 * 1024)).toStringAsFixed(1)} / ${(download.totalBytes / (1024 * 1024)).toStringAsFixed(0)} MB (${(download.progress * 100).round()}%)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: pal.textMeta,
                      fontSize: 11.5,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: onCancel,
                  child: Text(
                    isRu ? 'Отмена' : 'Cancel',
                    style: const TextStyle(color: AppColors.rose, fontSize: 12),
                  ),
                ),
              ],
            ),
          ] else ...[
            const SizedBox(height: 9),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (!installed)
                  GlassPillButton(
                    icon: Icons.download_rounded,
                    label: isRu
                        ? 'Скачать модель (${spec.sizeLabel})'
                        : 'Download Model (${spec.sizeLabel})',
                    filled: true,
                    accent: AppColors.violet,
                    compact: true,
                    onTap: onDownload,
                  )
                else ...[
                  if (!selected)
                    GlassPillButton(
                      icon: Icons.check_rounded,
                      label: isRu ? 'Использовать' : 'Activate',
                      filled: true,
                      accent: AppColors.emerald,
                      compact: true,
                      onTap: onSelect,
                    ),
                  GlassPillButton(
                    icon: Icons.delete_outline_rounded,
                    label: isRu ? 'Удалить файл' : 'Delete file',
                    accent: AppColors.rose,
                    compact: true,
                    onTap: onDelete,
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _AccountBadgeDialog extends StatefulWidget {
  final MailAccount account;
  final bool isRu;

  const _AccountBadgeDialog({
    required this.account,
    required this.isRu,
  });

  @override
  State<_AccountBadgeDialog> createState() => _AccountBadgeDialogState();
}

class _AccountBadgeDialogState extends State<_AccountBadgeDialog> {
  late final TextEditingController _labelCtrl;
  late String _selectedHex;

  @override
  void initState() {
    super.initState();
    _labelCtrl = TextEditingController(text: widget.account.badgeLabel);
    _selectedHex = widget.account.colorHex.trim().toUpperCase();
  }

  @override
  void dispose() {
    _labelCtrl.dispose();
    super.dispose();
  }

  void _commitAndClose() {
    Navigator.of(context).pop(
      (colorHex: _selectedHex, badgeLabel: _labelCtrl.text),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final isRu = widget.isRu;
    final activeColor = parseAccountColor(_selectedHex);
    final previewText = accountBadgeText(
      widget.account.name,
      widget.account.email,
      badgeLabel: _labelCtrl.text,
    );

    return AlertDialog(
      backgroundColor: pal.cardElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: pal.border),
      ),
      title: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 3),
            decoration: BoxDecoration(
              color: activeColor,
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.5),
                width: 1.5,
              ),
            ),
            alignment: Alignment.center,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                previewText,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  color: accountBadgeForeground(activeColor),
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isRu ? 'Кружок почтового аккаунта' : 'Account circle badge',
                  style: TextStyle(
                    color: pal.textTitle,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  widget.account.email,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: pal.textMeta,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const Key('account_badge_label_field'),
              controller: _labelCtrl,
              maxLength: 3,
              textCapitalization: TextCapitalization.characters,
              style: TextStyle(
                color: pal.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
              decoration: InputDecoration(
                labelText: isRu
                    ? 'Буквы в кружке (1–3 символа)'
                    : 'Letters in circle (1–3 chars)',
                hintText: isRu
                    ? 'Напр.: Я, G, Д, Р (пусто — авто)'
                    : 'e.g. G, W, P (empty = auto)',
                counterStyle: TextStyle(
                  color: pal.textMuted,
                  fontSize: 10.5,
                ),
                suffixIcon: _labelCtrl.text.isNotEmpty
                    ? IconButton(
                        tooltip: isRu ? 'Сбросить (авто)' : 'Reset',
                        icon: Icon(
                          Icons.clear_rounded,
                          size: 16,
                          color: pal.textMuted,
                        ),
                        onPressed: () => setState(() => _labelCtrl.clear()),
                      )
                    : null,
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _commitAndClose(),
            ),
            const SizedBox(height: 10),
            Text(
              isRu ? 'Цвет кружка:' : 'Circle color:',
              style: TextStyle(
                color: pal.textMeta,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final hex in kAccountColorPalette)
                  GestureDetector(
                    key: Key('color_swatch_$hex'),
                    onTap: () => setState(() => _selectedHex = hex),
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: parseAccountColor(hex),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _selectedHex == hex
                              ? pal.textTitle
                              : Colors.transparent,
                          width: 2.5,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: _selectedHex == hex
                          ? Icon(
                              Icons.check_rounded,
                              size: 18,
                              color: accountBadgeForeground(
                                parseAccountColor(hex),
                              ),
                            )
                          : null,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(isRu ? 'Отмена' : 'Cancel'),
        ),
        FilledButton(
          key: const Key('save_account_badge_btn'),
          onPressed: _commitAndClose,
          child: Text(isRu ? 'Сохранить' : 'Save'),
        ),
      ],
    );
  }
}

class _BackupExportDialog extends StatefulWidget {
  final bool isRu;
  final int realAccountCount;

  const _BackupExportDialog({
    required this.isRu,
    required this.realAccountCount,
  });

  @override
  State<_BackupExportDialog> createState() => _BackupExportDialogState();
}

class _BackupExportDialogState extends State<_BackupExportDialog> {
  final _passCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  bool _obscure = true;
  String? _errorText;

  @override
  void dispose() {
    _passCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final isRu = widget.isRu;
    final pass = _passCtrl.text;
    final confirm = _confirmCtrl.text;
    if (pass.length < 4) {
      setState(() {
        _errorText = isRu
            ? 'Задайте пароль длиной не менее 4 символов.'
            : 'Please enter a passphrase of at least 4 characters.';
      });
      return;
    }
    if (pass != confirm) {
      setState(() {
        _errorText =
            isRu ? 'Пароли не совпадают.' : 'Passphrases do not match.';
      });
      return;
    }
    Navigator.of(context).pop(pass);
  }

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final isRu = widget.isRu;
    return AlertDialog(
      backgroundColor: pal.cardElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: pal.border),
      ),
      title: Text(
        isRu ? 'Экспорт настроек (.mwbackup)' : 'Export settings (.mwbackup)',
        style: TextStyle(
          color: pal.textTitle,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
      ),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.realAccountCount == 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  isRu
                      ? 'Реальных почтовых ящиков пока нет — будут экспортированы только настройки приложения.'
                      : 'No real mailboxes configured yet — only app settings will be exported.',
                  style: TextStyle(
                    color: pal.amber,
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
              ),
            Text(
              isRu
                  ? 'Файл шифруется вашим паролем переноса (PBKDF2 + HMAC-SHA256). Введите этот же пароль при импорте на втором устройстве.'
                  : 'The file is encrypted with your transfer passphrase (PBKDF2 + HMAC-SHA256). Enter the same passphrase when importing on your second device.',
              style: TextStyle(
                color: pal.textBody,
                fontSize: 12,
                height: 1.38,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passCtrl,
              obscureText: _obscure,
              autofocus: true,
              style: TextStyle(color: pal.textPrimary),
              decoration: InputDecoration(
                labelText: isRu ? 'Пароль переноса' : 'Transfer passphrase',
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                    size: 18,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
              onChanged: (_) {
                if (_errorText != null) setState(() => _errorText = null);
              },
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _confirmCtrl,
              obscureText: _obscure,
              style: TextStyle(color: pal.textPrimary),
              decoration: InputDecoration(
                labelText: isRu ? 'Повторите пароль' : 'Confirm passphrase',
              ),
              onChanged: (_) {
                if (_errorText != null) setState(() => _errorText = null);
              },
              onSubmitted: (_) => _submit(),
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 8),
              Text(
                _errorText!,
                style: TextStyle(color: pal.rose, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(isRu ? 'Отмена' : 'Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(isRu ? 'Сохранить файл' : 'Save file'),
        ),
      ],
    );
  }
}

class _BackupImportDialog extends StatefulWidget {
  final bool isRu;
  final Future<BackupImportResult> Function(String passphrase, bool merge)
      onSubmit;

  const _BackupImportDialog({
    required this.isRu,
    required this.onSubmit,
  });

  @override
  State<_BackupImportDialog> createState() => _BackupImportDialogState();
}

class _BackupImportDialogState extends State<_BackupImportDialog> {
  final _passCtrl = TextEditingController();
  bool _obscure = true;
  bool _mergeWithExisting = true;
  bool _busy = false;
  String? _errorText;

  @override
  void dispose() {
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final isRu = widget.isRu;
    final pass = _passCtrl.text;
    if (pass.isEmpty) {
      setState(() {
        _errorText = isRu
            ? 'Введите пароль переноса.'
            : 'Please enter the transfer passphrase.';
      });
      return;
    }
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      final res = await widget.onSubmit(pass, _mergeWithExisting);
      if (mounted) {
        Navigator.of(context).pop(res);
      }
    } on BackupException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorText = e.code == BackupErrorCode.wrongPassphraseOrCorrupted
            ? (isRu
                ? 'Неверный пароль или файл повреждён. Попробуйте ещё раз.'
                : 'Incorrect passphrase or corrupted file. Please try again.')
            : e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorText = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final isRu = widget.isRu;
    return AlertDialog(
      backgroundColor: pal.cardElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: pal.border),
      ),
      title: Text(
        isRu ? 'Импорт настроек (.mwbackup)' : 'Import settings (.mwbackup)',
        style: TextStyle(
          color: pal.textTitle,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
      ),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isRu
                  ? 'Введите пароль, заданный при экспорте файла. Все секреты будут перешифрованы хранилищем этого устройства.'
                  : 'Enter the passphrase used when exporting the file. All credentials will be re-encrypted with this device’s keystore.',
              style: TextStyle(
                color: pal.textBody,
                fontSize: 12,
                height: 1.38,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passCtrl,
              obscureText: _obscure,
              autofocus: true,
              enabled: !_busy,
              style: TextStyle(color: pal.textPrimary),
              decoration: InputDecoration(
                labelText: isRu ? 'Пароль переноса' : 'Transfer passphrase',
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                    size: 18,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
              onChanged: (_) {
                if (_errorText != null) setState(() => _errorText = null);
              },
              onSubmitted: (_) => _busy ? null : _submit(),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _mergeWithExisting,
              onChanged: _busy
                  ? null
                  : (v) => setState(() => _mergeWithExisting = v ?? true),
              title: Text(
                isRu
                    ? 'Объединить с текущими ящиками'
                    : 'Merge with existing mailboxes',
                style: TextStyle(color: pal.textPrimary, fontSize: 13),
              ),
              subtitle: Text(
                isRu
                    ? 'Если снять галочку, текущие ящики будут заменены ящиками из файла.'
                    : 'If unchecked, current mailboxes will be replaced by those in the file.',
                style: TextStyle(color: pal.textMuted, fontSize: 11),
              ),
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 6),
              Text(
                _errorText!,
                style: TextStyle(color: pal.rose, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(isRu ? 'Отмена' : 'Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(
            _busy
                ? (isRu ? 'Импорт…' : 'Importing…')
                : (isRu ? 'Импортировать' : 'Import'),
          ),
        ),
      ],
    );
  }
}
