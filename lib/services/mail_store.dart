import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../data/demo_seed.dart';
import '../l10n/app_strings.dart';
import '../models/mail_models.dart';
import 'ai_assistant_service.dart';
import 'backup_service.dart';
import 'html_sanitizer.dart';
import 'local_model_manager.dart';
import 'mail_engine_service.dart';
import 'platform_bridge.dart';
import 'update_service.dart';

class LoadOlderJobProgress {
  final String accountId;
  final String accountName;
  final int loaded;
  final bool loadAll;
  final bool fullMailbox;
  final String currentFolderLabel;
  final int completedFolders;
  final int totalFolders;

  const LoadOlderJobProgress({
    required this.accountId,
    required this.accountName,
    this.loaded = 0,
    this.loadAll = false,
    this.fullMailbox = false,
    this.currentFolderLabel = '',
    this.completedFolders = 0,
    this.totalFolders = 0,
  });

  LoadOlderJobProgress copyWith({
    String? accountName,
    int? loaded,
    bool? loadAll,
    bool? fullMailbox,
    String? currentFolderLabel,
    int? completedFolders,
    int? totalFolders,
  }) {
    return LoadOlderJobProgress(
      accountId: accountId,
      accountName: accountName ?? this.accountName,
      loaded: loaded ?? this.loaded,
      loadAll: loadAll ?? this.loadAll,
      fullMailbox: fullMailbox ?? this.fullMailbox,
      currentFolderLabel: currentFolderLabel ?? this.currentFolderLabel,
      completedFolders: completedFolders ?? this.completedFolders,
      totalFolders: totalFolders ?? this.totalFolders,
    );
  }
}

class MailStoreState {
  final List<MailAccount> accounts;
  final List<MailMessage> messages;
  final AppSettings settings;
  final bool initialized;
  final Set<String> syncingAccountIds;
  final Set<String> syncingCustomFolderKeys;
  final Set<String> refreshingCustomFoldersAccountIds;
  final Set<String> refetchingMessageIds;
  final Map<String, LoadOlderJobProgress> loadingOlderJobs;
  final bool emptyingFolder;
  final Set<String> installedModelIds;
  final ModelDownloadProgress? modelDownload;
  final GpuAccelerationStatus gpuStatus;
  final PendingSend? pendingSend;
  final String? statusMessage;
  final String? errorMessage;

  const MailStoreState({
    this.accounts = const [],
    this.messages = const [],
    this.settings = const AppSettings(),
    this.initialized = false,
    this.syncingAccountIds = const {},
    this.syncingCustomFolderKeys = const {},
    this.refreshingCustomFoldersAccountIds = const {},
    this.refetchingMessageIds = const {},
    this.loadingOlderJobs = const {},
    this.emptyingFolder = false,
    this.installedModelIds = const {},
    this.modelDownload,
    this.gpuStatus = const GpuAccelerationStatus(),
    this.pendingSend,
    this.statusMessage,
    this.errorMessage,
  });

  bool get loadingOlder => loadingOlderJobs.isNotEmpty;
  bool get loadingAllOlder => loadingOlderJobs.values.any((j) => j.loadAll);
  int get loadingOlderLoaded =>
      loadingOlderJobs.values.fold(0, (sum, j) => sum + j.loaded);

  bool isLoadingOlderFor(String? accountId) => accountId == null
      ? loadingOlderJobs.isNotEmpty
      : loadingOlderJobs.containsKey(accountId);

  LoadOlderJobProgress? loadOlderJobFor(String? accountId) {
    if (accountId != null) return loadingOlderJobs[accountId];
    if (loadingOlderJobs.isEmpty) return null;
    if (loadingOlderJobs.length == 1) return loadingOlderJobs.values.first;
    final jobs = loadingOlderJobs.values.toList();
    final anyFullMailbox = jobs.any((j) => j.fullMailbox);
    final activeLabel = jobs
        .map((j) => j.currentFolderLabel)
        .firstWhere((l) => l.isNotEmpty, orElse: () => '');
    final totalFoldersSum =
        jobs.fold(0, (sum, j) => sum + j.totalFolders);
    final completedFoldersSum =
        jobs.fold(0, (sum, j) => sum + j.completedFolders);
    return LoadOlderJobProgress(
      accountId: '',
      accountName: '',
      loaded: loadingOlderLoaded,
      loadAll: loadingAllOlder,
      fullMailbox: anyFullMailbox,
      currentFolderLabel: activeLabel,
      completedFolders: completedFoldersSum,
      totalFolders: totalFoldersSum,
    );
  }

  static const List<MailFolder> fullSyncSystemFolders = [
    MailFolder.inbox,
    MailFolder.sent,
    MailFolder.drafts,
    MailFolder.trash,
    MailFolder.spam,
    MailFolder.archive,
  ];

  bool isFullMailboxHistoryComplete({String? accountId}) {
    final targets = accounts
        .where(
          (a) =>
              !a.isDemo &&
              a.enabled &&
              (accountId == null || a.id == accountId),
        )
        .toList();
    if (targets.isEmpty) return false;
    for (final acc in targets) {
      for (final folder in fullSyncSystemFolders) {
        final key = MailAccount.historyFolderKey(folder);
        if (!acc.fullyLoadedFolders.contains(key)) return false;
      }
      for (final cf in acc.customFolders) {
        final key = MailAccount.historyFolderKey(
          MailFolder.custom,
          customFolderPath: cf.path,
        );
        if (!acc.fullyLoadedFolders.contains(key)) return false;
      }
    }
    return true;
  }

  bool isFolderHistoryComplete({
    String? accountId,
    required MailFolder folder,
    String? customFolderPath,
  }) {
    final key = MailAccount.historyFolderKey(
      folder,
      customFolderPath: customFolderPath,
    );
    final targets = accounts
        .where(
          (a) =>
              !a.isDemo &&
              a.enabled &&
              (accountId == null || a.id == accountId),
        )
        .toList();
    if (targets.isEmpty) return false;
    return targets.every((a) => a.fullyLoadedFolders.contains(key));
  }

  static String customFolderKey(String accountId, String path) =>
      '$accountId::$path';

  int get realAccountCount => accounts.where((a) => !a.isDemo).length;
  bool get hasDemoAccounts => accounts.any((a) => a.isDemo);
  bool get canAddRealAccount => true;
  bool get isSyncing => syncingAccountIds.isNotEmpty;
  bool get aiEnabled => settings.aiConfig.enabled;

  bool get hasActiveLlm {
    final cfg = settings.aiConfig;
    if (!cfg.enabled) return false;
    if (cfg.provider == AiProviderKind.localGguf) {
      return installedModelIds.contains(cfg.activeLocalModelId);
    }
    if (cfg.provider == AiProviderKind.offline) {
      return false;
    }
    return cfg.baseUrl.trim().isNotEmpty && cfg.model.trim().isNotEmpty;
  }

  String? get activeLlmDisplayName {
    final cfg = settings.aiConfig;
    if (!cfg.enabled) return null;
    if (cfg.provider == AiProviderKind.localGguf) {
      if (!installedModelIds.contains(cfg.activeLocalModelId)) return null;
      final spec = LocalModelManager.findById(cfg.activeLocalModelId);
      if (spec.id.startsWith('qwen3')) return 'Qwen 3 1.7B';
      if (spec.id.startsWith('gemma3')) return 'Gemma 3 1B';
      return spec.id;
    }
    if (cfg.provider == AiProviderKind.offline) return null;
    if (cfg.baseUrl.trim().isNotEmpty && cfg.model.trim().isNotEmpty) {
      return cfg.model.trim();
    }
    return null;
  }

  MailStoreState copyWith({
    List<MailAccount>? accounts,
    List<MailMessage>? messages,
    AppSettings? settings,
    bool? initialized,
    Set<String>? syncingAccountIds,
    Set<String>? syncingCustomFolderKeys,
    Set<String>? refreshingCustomFoldersAccountIds,
    Set<String>? refetchingMessageIds,
    Map<String, LoadOlderJobProgress>? loadingOlderJobs,
    bool? emptyingFolder,
    Set<String>? installedModelIds,
    ModelDownloadProgress? modelDownload,
    bool clearModelDownload = false,
    GpuAccelerationStatus? gpuStatus,
    PendingSend? pendingSend,
    bool clearPendingSend = false,
    String? statusMessage,
    bool clearStatus = false,
    String? errorMessage,
    bool clearError = false,
  }) {
    return MailStoreState(
      accounts: accounts ?? this.accounts,
      messages: messages ?? this.messages,
      settings: settings ?? this.settings,
      initialized: initialized ?? this.initialized,
      syncingAccountIds: syncingAccountIds ?? this.syncingAccountIds,
      syncingCustomFolderKeys:
          syncingCustomFolderKeys ?? this.syncingCustomFolderKeys,
      refreshingCustomFoldersAccountIds: refreshingCustomFoldersAccountIds ??
          this.refreshingCustomFoldersAccountIds,
      refetchingMessageIds: refetchingMessageIds ?? this.refetchingMessageIds,
      loadingOlderJobs: loadingOlderJobs ?? this.loadingOlderJobs,
      emptyingFolder: emptyingFolder ?? this.emptyingFolder,
      installedModelIds: installedModelIds ?? this.installedModelIds,
      modelDownload:
          clearModelDownload ? null : (modelDownload ?? this.modelDownload),
      gpuStatus: gpuStatus ?? this.gpuStatus,
      pendingSend: clearPendingSend ? null : (pendingSend ?? this.pendingSend),
      statusMessage: clearStatus ? null : (statusMessage ?? this.statusMessage),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class MailStoreNotifier extends StateNotifier<MailStoreState> {
  static const _uuid = Uuid();

  final MailEngineService mailEngine;
  final AiAssistantService aiService;
  final LocalModelManager modelManager;
  final bool _persistEnabled;

  Timer? _undoSendTimer;
  Timer? _snoozeTimer;
  Timer? _persistDebounceTimer;
  Timer? _gpuProbeTimer;
  Timer? _startupLabelsTimer;
  CancelToken? _modelCancelToken;
  bool _persistInFlight = false;
  bool _persistDirty = false;
  bool _disposed = false;
  final Set<String> _cancelLoadOlderAccountIds = <String>{};
  final Set<String> _refetchingMessageIds = <String>{};
  final Set<String> _preSyncAccountIds = <String>{};
  final Set<String> _autoCheckedLabelsAccountIds = <String>{};
  final Map<String, Future<void>> _inFlightSyncFutures = <String, Future<void>>{};
  String? _lastErrorAccountId;

  MailStoreNotifier({
    MailEngineService? mailEngine,
    AiAssistantService? aiService,
    LocalModelManager? modelManager,
    MailStoreState? initialState,
    bool autoLoad = true,
  })  : mailEngine = mailEngine ?? MailEngineService(),
        aiService = aiService ?? AiAssistantService(),
        modelManager = modelManager ?? LocalModelManager(),
        _persistEnabled = autoLoad,
        super(initialState ?? const MailStoreState()) {
    if (autoLoad) {
      _init();
    }
  }

  Future<void> _init() async {
    final isRuDefault =
        PlatformDispatcher.instance.locale.languageCode.toLowerCase() == 'ru';
    final loadedFuture = _loadFromDisk();
    final autostartFuture = PlatformBridge.getAutostart();
    final modelsFuture = modelManager.getInstalledModelIds();

    final loaded = await loadedFuture;
    final autostart = await autostartFuture;
    final installedModels = await modelsFuture;

    if (loaded != null) {
      state = state.copyWith(
        accounts: loaded.accounts,
        messages: loaded.messages,
        settings: loaded.settings.copyWith(autostartWindows: autostart),
        installedModelIds: installedModels,
        initialized: true,
      );
    } else {
      final seed = DemoSeedData.build(isRu: isRuDefault);
      final analyzed = _ensureInitialAiAnalysis(seed.messages, isRu: isRuDefault);
      state = state.copyWith(
        accounts: seed.accounts,
        messages: analyzed,
        settings: AppSettings(
          lang: isRuDefault ? 'ru' : 'en',
          autostartWindows: autostart,
        ),
        installedModelIds: installedModels,
        initialized: true,
      );
      await _persist(immediate: true);
    }

    _snoozeTimer?.cancel();
    _snoozeTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _wakeExpiredSnoozed(),
    );

    // Lazily load already-installed Windows GPU pack after UI has settled
    if (Platform.isWindows && state.settings.aiConfig.enabled) {
      _gpuProbeTimer?.cancel();
      _gpuProbeTimer = Timer(const Duration(milliseconds: 1800), () {
        if (!_disposed && state.settings.aiConfig.enabled) {
          unawaited(_probeAndLoadInstalledGpu());
        }
      });
    }

    // Automatically sync empty real accounts or discover labels on startup
    if (_persistEnabled && !_disposed) {
      final realEnabled =
          state.accounts.where((a) => !a.isDemo && a.enabled).toList();
      final emptyRealAccounts = realEnabled
          .where((acc) => !state.messages.any((m) => m.accountId == acc.id))
          .toList();
      final cachedRealAccounts = realEnabled
          .where((acc) => state.messages.any((m) => m.accountId == acc.id))
          .toList();

      if (emptyRealAccounts.isNotEmpty) {
        unawaited(() async {
          const maxConcurrent = 2;
          for (var i = 0; i < emptyRealAccounts.length; i += maxConcurrent) {
            if (_disposed) break;
            final slice = emptyRealAccounts.sublist(
              i,
              (i + maxConcurrent).clamp(0, emptyRealAccounts.length),
            );
            await Future.wait(slice.map((acc) => syncAccount(acc.id)));
          }
        }());
      }

      for (final acc in cachedRealAccounts) {
        if (acc.customFolders.isEmpty) {
          _autoCheckedLabelsAccountIds.add(acc.id);
          unawaited(refreshCustomFolders(accountId: acc.id, silent: true));
        }
      }
      final cachedWithLabels =
          cachedRealAccounts.where((a) => a.customFolders.isNotEmpty).toList();
      if (cachedWithLabels.isNotEmpty) {
        _startupLabelsTimer?.cancel();
        _startupLabelsTimer = Timer(const Duration(milliseconds: 1500), () {
          if (_disposed) return;
          for (final acc in cachedWithLabels) {
            unawaited(refreshCustomFolders(accountId: acc.id, silent: true));
          }
        });
      }
    }
  }

  Future<void> _probeAndLoadInstalledGpu() async {
    final status = await modelManager.ensureWindowsGpuBackend(
      downloadIfMissing: false,
    );
    if (!_disposed) {
      state = state.copyWith(gpuStatus: status);
    }
  }

  /// Downloads (if needed) and activates Vulkan or NVIDIA CUDA GPU acceleration on Windows.
  Future<void> enableWindowsGpuBackend({String preferredPack = 'vulkan'}) async {
    if (!Platform.isWindows) return;
    aiService.cancelActiveSummary();
    aiService.resetGpuEnsureCache();
    state = state.copyWith(
      gpuStatus: state.gpuStatus.copyWith(
        downloading: true,
        progress: 0.0,
        clearError: true,
      ),
      clearError: true,
    );
    final result = await modelManager.ensureWindowsGpuBackend(
      preferredPack: preferredPack,
      downloadIfMissing: true,
      onProgress: (p) {
        if (!_disposed) {
          state = state.copyWith(
            gpuStatus: state.gpuStatus.copyWith(downloading: true, progress: p),
          );
        }
      },
    );
    if (_disposed) return;
    final isRu = state.settings.lang == 'ru';
    state = state.copyWith(
      gpuStatus: result,
      statusMessage: result.active
          ? (isRu
              ? 'GPU-ускорение ${result.backendName} активировано (${result.deviceName})'
              : '${result.backendName} GPU acceleration active (${result.deviceName})')
          : null,
      errorMessage: result.error,
    );
  }

  List<MailMessage> _ensureInitialAiAnalysis(
    List<MailMessage> items, {
    required bool isRu,
  }) =>
      _hydrateInitialAiAnalysis(items, isRu: isRu);

  static List<MailMessage> _hydrateInitialAiAnalysis(
    List<MailMessage> items, {
    required bool isRu,
  }) {
    return items.map((m) {
      final existing = m.aiAnalysis;
      final hasStaleUrlPollution = existing != null &&
          existing.analyzedBy == 'local-nlp' &&
          (existing.tldr.contains('http') ||
              existing.actionItems.any((a) => a.contains('http')));
      if (existing != null && !hasStaleUrlPollution) return m;
      return m.copyWith(
        aiAnalysis: AiAssistantService.analyzeOffline(m, isRu: isRu),
      );
    }).toList();
  }

  Future<({List<MailAccount> accounts, List<MailMessage> messages, AppSettings settings})?>
      _loadFromDisk() async {
    try {
      final dir = await PlatformBridge.resolveAppDataDir();
      final primaryPath = p.join(dir.path, 'mailwing_store.json');
      final backupPath = p.join(dir.path, 'mailwing_store.json.bak');
      return await Isolate.run(() => _readAndParseStoreSync(primaryPath, backupPath));
    } catch (_) {}
    return null;
  }

  static ({List<MailAccount> accounts, List<MailMessage> messages, AppSettings settings})?
      _readAndParseStoreSync(String primaryPath, String backupPath) {
    for (final path in [primaryPath, backupPath]) {
      final file = File(path);
      if (!file.existsSync()) continue;
      try {
        final raw = file.readAsStringSync();
        final json = jsonDecode(raw);
        if (json is Map<String, dynamic>) {
          final accounts = ((json['accounts'] as List?) ?? const [])
              .whereType<Map<String, dynamic>>()
              .map(MailAccount.fromJson)
              .toList();
          final messages = ((json['messages'] as List?) ?? const [])
              .whereType<Map<String, dynamic>>()
              .map(MailMessage.fromJson)
              .toList();
          final settings = json['settings'] is Map<String, dynamic>
              ? AppSettings.fromJson(json['settings'] as Map<String, dynamic>)
              : const AppSettings();
          final hydrated = settings.aiConfig.enabled
              ? _hydrateInitialAiAnalysis(
                  messages,
                  isRu: settings.lang == 'ru',
                )
              : messages;
          return (accounts: accounts, messages: hydrated, settings: settings);
        }
      } catch (_) {
        // Automatically fall back to .bak if primary file was corrupted
      }
    }
    return null;
  }

  Future<void> _persist({bool immediate = false}) async {
    if (!_persistEnabled) return;
    if (!immediate) {
      final msgCount = state.messages.length;
      final debounceMs = msgCount > 3000
          ? 4000
          : (msgCount > 1000 ? 1500 : 450);
      _persistDebounceTimer?.cancel();
      _persistDebounceTimer = Timer(
        Duration(milliseconds: debounceMs),
        () => unawaited(_flushPersistNow()),
      );
      return;
    }
    _persistDebounceTimer?.cancel();
    await _flushPersistNow();
  }

  @visibleForTesting
  static void writeStoreSyncForTest(
    String dirPath,
    List<MailAccount> accounts,
    List<MailMessage> messages,
    AppSettings settings,
  ) =>
      _writeStoreSync(dirPath, accounts, messages, settings);

  static void _writeStoreSync(
    String dirPath,
    List<MailAccount> accounts,
    List<MailMessage> messages,
    AppSettings settings,
  ) {
    final d = Directory(dirPath);
    if (!d.existsSync()) {
      d.createSync(recursive: true);
    }
    final payload = jsonEncode({
      'version': 2,
      'accounts': accounts.map((a) => a.toJson()).toList(),
      'messages': messages.map((m) => m.toJson()).toList(),
      'settings': settings.toJson(),
    });
    final primary = File(p.join(dirPath, 'mailwing_store.json'));
    final tmp = File(p.join(dirPath, 'mailwing_store.json.tmp'));
    final bak = File(p.join(dirPath, 'mailwing_store.json.bak'));

    tmp.writeAsStringSync(payload, flush: true);
    if (primary.existsSync()) {
      try {
        if (bak.existsSync()) {
          bak.deleteSync();
        }
        primary.renameSync(bak.path);
      } catch (_) {
        primary.copySync(bak.path);
      }
    }
    tmp.renameSync(primary.path);
  }

  Future<void> _flushPersistNow() async {
    if (!_persistEnabled) return;
    if (_persistInFlight) {
      _persistDirty = true;
      return;
    }
    _persistInFlight = true;
    try {
      do {
        _persistDirty = false;
        final dir = await PlatformBridge.resolveAppDataDir();
        final snapshotAccounts = List<MailAccount>.unmodifiable(state.accounts);
        final snapshotMessages = List<MailMessage>.unmodifiable(state.messages);
        final snapshotSettings = state.settings;
        final dirPath = dir.path;
        await Isolate.run(
          () => _writeStoreSync(
            dirPath,
            snapshotAccounts,
            snapshotMessages,
            snapshotSettings,
          ),
        );
      } while (_persistDirty);
    } catch (_) {
      // Never crash UI on disk IO error
    } finally {
      _persistInFlight = false;
    }
  }

  Future<void> setLang(String lang) async {
    state = state.copyWith(settings: state.settings.copyWith(lang: lang));
    await _persist();
  }

  Future<void> toggleTheme() async {
    final nextDark = !state.settings.isDarkTheme;
    state = state.copyWith(
      settings: state.settings.copyWith(isDarkTheme: nextDark),
    );
    await _persist(immediate: true);
  }

  Future<void> updateSettings(AppSettings next) async {
    final wasEnabled = state.settings.aiConfig.enabled;
    if (wasEnabled && !next.aiConfig.enabled) {
      aiService.cancelActiveSummary();
    }
    state = state.copyWith(settings: next);
    await _persist(immediate: true);
    if (!wasEnabled && next.aiConfig.enabled && Platform.isWindows) {
      unawaited(_probeAndLoadInstalledGpu());
    }
  }

  Future<void> setAutostartWindows(bool enabled) async {
    final ok = await PlatformBridge.setAutostart(enabled);
    state = state.copyWith(
      settings: state.settings.copyWith(
        autostartWindows: ok ? enabled : state.settings.autostartWindows,
      ),
    );
    await _persist();
  }

  /// Exports all non-demo mailboxes (with secrets encrypted inside the portable
  /// passphrase-protected `.mwbackup` envelope) and portable app settings.
  Future<String> exportEncryptedBackup(
    String passphrase, {
    int iterations = BackupService.kDefaultIterations,
  }) async {
    final realAccounts = state.accounts.where((a) => !a.isDemo).toList();
    final exportedAccounts = <BackupAccountEntry>[];
    for (final acc in realAccounts) {
      final password = acc.encryptedPassword.isNotEmpty
          ? await PlatformBridge.unprotectSecret(acc.encryptedPassword)
          : '';
      final accessToken = acc.encryptedAccessToken.isNotEmpty
          ? await PlatformBridge.unprotectSecret(acc.encryptedAccessToken)
          : '';
      final refreshToken = acc.encryptedRefreshToken.isNotEmpty
          ? await PlatformBridge.unprotectSecret(acc.encryptedRefreshToken)
          : '';
      final clientSecret = acc.encryptedOauthClientSecret.isNotEmpty
          ? await PlatformBridge.unprotectSecret(acc.encryptedOauthClientSecret)
          : '';
      exportedAccounts.add(
        BackupAccountEntry(
          id: acc.id,
          name: acc.name,
          email: acc.email,
          providerId: acc.providerId,
          colorHex: acc.colorHex,
          badgeLabel: acc.badgeLabel,
          authMethod: acc.authMethod,
          imapHost: acc.imapHost,
          imapPort: acc.imapPort,
          imapUseSsl: acc.imapUseSsl,
          smtpHost: acc.smtpHost,
          smtpPort: acc.smtpPort,
          smtpUseSsl: acc.smtpUseSsl,
          username: acc.username,
          password: password,
          accessToken: accessToken,
          refreshToken: refreshToken,
          tokenExpiresAtMs: acc.tokenExpiresAtMs,
          oauthClientId: acc.oauthClientId,
          oauthClientSecret: clientSecret,
          signature: acc.signature,
          enabled: acc.enabled,
        ),
      );
    }

    final encAiKey = state.settings.aiConfig.encryptedApiKey;
    final decAiKey = encAiKey.isNotEmpty
        ? await PlatformBridge.unprotectSecret(encAiKey)
        : '';

    final payload = BackupPayload(
      exportedAtMs: DateTime.now().millisecondsSinceEpoch,
      appVersion: kAppVersion,
      accounts: exportedAccounts,
      settings: BackupSettingsEntry.fromAppSettings(
        state.settings,
        decryptedAiApiKey: decAiKey,
      ),
    );
    return BackupService.encryptPayload(
      payload,
      passphrase,
      iterations: iterations,
    );
  }

  /// Imports an encrypted `.mwbackup` envelope, re-encrypting every secret
  /// with this device's native keystore (Windows DPAPI / Android Keystore).
  Future<BackupImportResult> importEncryptedBackup(
    String rawBackup,
    String passphrase, {
    bool replaceExisting = false,
  }) async {
    final payload = await BackupService.decryptPayload(rawBackup, passphrase);

    final reEncryptedAccounts = <MailAccount>[];
    for (final entry in payload.accounts) {
      final encPassword = entry.password.isNotEmpty
          ? await PlatformBridge.protectSecret(entry.password)
          : '';
      final encAccess = entry.accessToken.isNotEmpty
          ? await PlatformBridge.protectSecret(entry.accessToken)
          : '';
      final encRefresh = entry.refreshToken.isNotEmpty
          ? await PlatformBridge.protectSecret(entry.refreshToken)
          : '';
      final encClientSecret = entry.oauthClientSecret.isNotEmpty
          ? await PlatformBridge.protectSecret(entry.oauthClientSecret)
          : '';
      reEncryptedAccounts.add(
        MailAccount(
          id: entry.id.trim(),
          name: entry.name.trim().isEmpty ? entry.email.trim() : entry.name.trim(),
          email: entry.email.trim(),
          providerId: entry.providerId,
          colorHex: entry.colorHex,
          badgeLabel:
              String.fromCharCodes(entry.badgeLabel.trim().runes.take(3)),
          authMethod: entry.authMethod,
          imapHost: entry.imapHost.trim(),
          imapPort: entry.imapPort,
          imapUseSsl: entry.imapUseSsl,
          smtpHost: entry.smtpHost.trim(),
          smtpPort: entry.smtpPort,
          smtpUseSsl: entry.smtpUseSsl,
          username: entry.username.trim().isEmpty
              ? entry.email.trim()
              : entry.username.trim(),
          encryptedPassword: encPassword,
          encryptedAccessToken: encAccess,
          encryptedRefreshToken: encRefresh,
          tokenExpiresAtMs: entry.tokenExpiresAtMs,
          oauthClientId: entry.oauthClientId.trim(),
          encryptedOauthClientSecret: encClientSecret,
          signature: entry.signature,
          isDemo: false,
          enabled: entry.enabled,
        ),
      );
    }

    final encAiKey = payload.settings.aiApiKey.isNotEmpty
        ? await PlatformBridge.protectSecret(payload.settings.aiApiKey)
        : '';
    final nextSettings = payload.settings.toAppSettings(
      preserveAutostartWindows: state.settings.autostartWindows,
      preserveLastUpdateCheckSecs: state.settings.lastUpdateCheckSecs,
      encryptedAiApiKey: encAiKey,
    );

    final List<MailAccount> nextAccounts;
    final List<MailMessage> nextMessages;
    var addedCount = 0;
    var updatedCount = 0;

    if (replaceExisting) {
      final usedIds = <String>{};
      nextAccounts = [
        for (final acc in reEncryptedAccounts)
          () {
            final assignedId = (acc.id.isNotEmpty && !usedIds.contains(acc.id))
                ? acc.id
                : _uuid.v4();
            usedIds.add(assignedId);
            return acc.copyWith(id: assignedId);
          }(),
      ];
      addedCount = nextAccounts.length;
      final keptIds = nextAccounts.map((a) => a.id).toSet();
      nextMessages =
          state.messages.where((m) => keptIds.contains(m.accountId)).toList();
    } else {
      final demoIds =
          state.accounts.where((a) => a.isDemo).map((a) => a.id).toSet();
      final stripDemo = reEncryptedAccounts.isNotEmpty;
      final workingAccounts = state.accounts
          .where((a) => !(stripDemo && a.isDemo))
          .toList(growable: true);
      final usedIds = workingAccounts.map((a) => a.id).toSet();

      for (final incoming in reEncryptedAccounts) {
        final inEmail = incoming.email.trim().toLowerCase();
        final inHost = incoming.imapHost.trim().toLowerCase();
        final existingIdx = workingAccounts.indexWhere(
          (a) =>
              !a.isDemo &&
              a.email.trim().toLowerCase() == inEmail &&
              a.imapHost.trim().toLowerCase() == inHost,
        );
        if (existingIdx >= 0) {
          final existing = workingAccounts[existingIdx];
          workingAccounts[existingIdx] = incoming.copyWith(
            id: existing.id,
            lastSyncAtMs: existing.lastSyncAtMs,
          );
          updatedCount++;
        } else {
          final assignedId =
              (incoming.id.isNotEmpty && !usedIds.contains(incoming.id))
                  ? incoming.id
                  : _uuid.v4();
          usedIds.add(assignedId);
          workingAccounts.add(incoming.copyWith(id: assignedId));
          addedCount++;
        }
      }

      nextAccounts = List<MailAccount>.unmodifiable(workingAccounts);
      nextMessages = stripDemo
          ? state.messages
              .where((m) => !demoIds.contains(m.accountId))
              .toList()
          : state.messages;
    }

    final hydratedMessages = nextSettings.aiConfig.enabled
        ? _ensureInitialAiAnalysis(
            nextMessages,
            isRu: nextSettings.lang == 'ru',
          )
        : nextMessages;

    _lastErrorAccountId = null;
    for (final a in nextAccounts) {
      _autoCheckedLabelsAccountIds.remove(a.id);
    }

    state = state.copyWith(
      accounts: nextAccounts,
      messages: hydratedMessages,
      settings: nextSettings,
      clearError: true,
    );
    await _persist(immediate: true);

    if (_persistEnabled && reEncryptedAccounts.isNotEmpty) {
      unawaited(syncAllAccounts());
    }

    return BackupImportResult(
      addedAccounts: addedCount,
      updatedAccounts: updatedCount,
      totalAccounts: nextAccounts.length,
      settingsApplied: true,
    );
  }

  /// Adds a real mailbox (IMAP/SMTP + App Password or OAuth2) and triggers initial sync.
  Future<MailAccount> addAccount({
    required String name,
    required String email,
    required String providerId,
    required String colorHex,
    String badgeLabel = '',
    required AuthMethod authMethod,
    required String imapHost,
    required int imapPort,
    required bool imapUseSsl,
    required String smtpHost,
    required int smtpPort,
    required bool smtpUseSsl,
    required String username,
    String plainPassword = '',
    String accessToken = '',
    String refreshToken = '',
    int tokenExpiresAtMs = 0,
    String oauthClientId = '',
    String plainOauthClientSecret = '',
    String signature = '',
  }) async {
    final encPassword = plainPassword.isNotEmpty
        ? await PlatformBridge.protectSecret(
            MailEngineService.normalizeAppPassword(plainPassword, providerId),
          )
        : '';
    final encAccess = accessToken.isNotEmpty
        ? await PlatformBridge.protectSecret(accessToken)
        : '';
    final encRefresh = refreshToken.isNotEmpty
        ? await PlatformBridge.protectSecret(refreshToken)
        : '';
    final encClientSecret = plainOauthClientSecret.isNotEmpty
        ? await PlatformBridge.protectSecret(plainOauthClientSecret)
        : '';

    final account = MailAccount(
      id: _uuid.v4(),
      name: name.trim().isEmpty ? email.trim() : name.trim(),
      email: email.trim(),
      providerId: providerId,
      colorHex: colorHex,
      badgeLabel: String.fromCharCodes(badgeLabel.trim().runes.take(3)),
      authMethod: authMethod,
      imapHost: imapHost.trim(),
      imapPort: imapPort,
      imapUseSsl: imapUseSsl,
      smtpHost: smtpHost.trim(),
      smtpPort: smtpPort,
      smtpUseSsl: smtpUseSsl,
      username: username.trim().isEmpty ? email.trim() : username.trim(),
      encryptedPassword: encPassword,
      encryptedAccessToken: encAccess,
      encryptedRefreshToken: encRefresh,
      tokenExpiresAtMs: tokenExpiresAtMs,
      oauthClientId: oauthClientId.trim(),
      encryptedOauthClientSecret: encClientSecret,
      signature: signature.trim(),
      isDemo: false,
    );

    state = state.copyWith(
      accounts: [...state.accounts, account],
      clearError: true,
    );
    await _persist();

    // Immediately sync the newly added mailbox in the background
    unawaited(syncAccount(account.id));
    return account;
  }

  Future<void> updateAccountColor(String accountId, String colorHex) =>
      updateAccountBadge(accountId, colorHex: colorHex);

  Future<void> updateAccountBadge(
    String accountId, {
    String? colorHex,
    String? badgeLabel,
  }) async {
    String? validHex;
    if (colorHex != null) {
      final clean = colorHex.trim().toUpperCase();
      if (RegExp(r'^#[0-9A-F]{6}$').hasMatch(clean)) {
        validHex = clean;
      }
    }
    final cleanLabel = badgeLabel != null
        ? String.fromCharCodes(badgeLabel.trim().runes.take(3))
        : null;
    if (validHex == null && cleanLabel == null) return;
    final nextAccounts = state.accounts
        .map(
          (a) => a.id == accountId
              ? a.copyWith(
                  colorHex: validHex ?? a.colorHex,
                  badgeLabel: cleanLabel ?? a.badgeLabel,
                )
              : a,
        )
        .toList();
    state = state.copyWith(accounts: nextAccounts);
    await _persist();
  }

  Future<void> removeAccount(String accountId) async {
    state = state.copyWith(
      accounts: state.accounts.where((a) => a.id != accountId).toList(),
      messages: state.messages.where((m) => m.accountId != accountId).toList(),
    );
    await _persist();
  }

  Future<void> clearDemoAccounts() async {
    final demoIds =
        state.accounts.where((a) => a.isDemo).map((a) => a.id).toSet();
    state = state.copyWith(
      accounts: state.accounts.where((a) => !a.isDemo).toList(),
      messages:
          state.messages.where((m) => !demoIds.contains(m.accountId)).toList(),
    );
    await _persist();
  }

  Future<void> restoreDemoAccounts() async {
    final isRu = state.settings.lang == 'ru';
    final seed = DemoSeedData.build(isRu: isRu);
    final analyzed = _ensureInitialAiAnalysis(seed.messages, isRu: isRu);
    final nonDemoAccounts = state.accounts.where((a) => !a.isDemo).toList();
    final nonDemoIds = nonDemoAccounts.map((a) => a.id).toSet();
    final nonDemoMsgs =
        state.messages.where((m) => nonDemoIds.contains(m.accountId)).toList();

    state = state.copyWith(
      accounts: [...seed.accounts, ...nonDemoAccounts],
      messages: [...analyzed, ...nonDemoMsgs],
    );
    await _persist();
  }

  Future<void> syncAllAccounts() async {
    final enabled = state.accounts.where((a) => a.enabled).toList();
    if (enabled.isEmpty) return;
    const maxConcurrent = 2;
    for (var i = 0; i < enabled.length; i += maxConcurrent) {
      if (_disposed) break;
      final slice = enabled.sublist(
        i,
        (i + maxConcurrent).clamp(0, enabled.length),
      );
      await Future.wait(slice.map((acc) => syncAccount(acc.id)));
    }
  }

  ({List<MailMessage> messages, int addedCount}) _mergeSyncedMessagesForAccount(
    MailAccount acc,
    List<MailMessage> incoming, {
    Map<String, Set<String>> labelMessageIds = const {},
  }) {
    final isRu = state.settings.lang == 'ru';
    final analyzedNew = incoming.map((m) {
      if (!state.settings.aiConfig.enabled ||
          !state.settings.aiConfig.autoTriageOnSync) {
        return m;
      }
      return m.copyWith(
        aiAnalysis: AiAssistantService.analyzeOffline(m, isRu: isRu),
      );
    });

    // Deduplicate by (remoteFolder, remoteUid) AND by Message-ID across Gmail All Mail
    final existingKeys = state.messages
        .where((m) => m.accountId == acc.id && m.remoteUid > 0)
        .map((m) => '${m.remoteFolder}#${m.remoteUid}')
        .toSet();
    final existingMsgIds = state.messages
        .where((m) =>
            m.accountId == acc.id && m.messageIdHeader.trim().isNotEmpty)
        .map((m) => m.messageIdHeader.trim())
        .toSet();
    final trustedSet = state.settings.trustedSenders
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    final rescuedFromSpam = <MailMessage>[];
    final deduped = <MailMessage>[];
    for (final m in analyzedNew) {
      final uidKey = '${m.remoteFolder}#${m.remoteUid}';
      final hdrId = m.messageIdHeader.trim();
      if (m.remoteUid > 0 && existingKeys.contains(uidKey)) continue;
      if (hdrId.isNotEmpty && existingMsgIds.contains(hdrId)) continue;
      if (m.remoteUid > 0) existingKeys.add(uidKey);
      if (hdrId.isNotEmpty) existingMsgIds.add(hdrId);

      final senderKey = m.fromEmail.trim().toLowerCase();
      if (m.folder == MailFolder.spam &&
          senderKey.isNotEmpty &&
          trustedSet.contains(senderKey)) {
        rescuedFromSpam.add(m);
        deduped.add(m.copyWith(folder: MailFolder.inbox));
      } else {
        deduped.add(m);
      }
    }

    if (rescuedFromSpam.isNotEmpty && !acc.isDemo) {
      for (final spamOriginal in rescuedFromSpam) {
        unawaited(
          _syncMoveToServerAndUpdate(acc, spamOriginal, MailFolder.inbox),
        );
      }
    }

    final mergedList = applyServerLabelMap(
      [...deduped, ...state.messages],
      accountId: acc.id,
      labelMessageIds: labelMessageIds,
    );
    final updatedMessages = List<MailMessage>.from(mergedList)
      ..sort((a, b) => b.receivedAtMs.compareTo(a.receivedAtMs));
    return (messages: updatedMessages, addedCount: deduped.length);
  }

  Future<void> syncAccount(String accountId) {
    final existing = _inFlightSyncFutures[accountId];
    if (existing != null) return existing;
    final future = _runSyncAccount(accountId);
    _inFlightSyncFutures[accountId] = future;
    future.whenComplete(() {
      if (identical(_inFlightSyncFutures[accountId], future)) {
        _inFlightSyncFutures.remove(accountId);
      }
    });
    return future;
  }

  Future<void> _runSyncAccount(String accountId) async {
    final idx = state.accounts.indexWhere((a) => a.id == accountId);
    if (idx < 0) return;
    final acc = state.accounts[idx];

    if (state.syncingAccountIds.contains(accountId)) return;
    final clearBannerForThis =
        _lastErrorAccountId == null || _lastErrorAccountId == accountId;
    state = state.copyWith(
      syncingAccountIds: {...state.syncingAccountIds, accountId},
      clearError: clearBannerForThis,
    );

    var streamedAdded = 0;
    try {
      final maxUidByFolder = <String, int>{};
      final minUidByFolder = <String, int>{};
      final existingCountByFolder = <String, int>{};
      for (final m in state.messages.where((m) => m.accountId == accountId)) {
        existingCountByFolder[m.remoteFolder] =
            (existingCountByFolder[m.remoteFolder] ?? 0) + 1;
        if (m.remoteUid > 0) {
          final curMax = maxUidByFolder[m.remoteFolder] ?? 0;
          if (m.remoteUid > curMax) {
            maxUidByFolder[m.remoteFolder] = m.remoteUid;
          }
          final curMin = minUidByFolder[m.remoteFolder];
          if (curMin == null || m.remoteUid < curMin) {
            minUidByFolder[m.remoteFolder] = m.remoteUid;
          }
        }
      }

      final result = await mailEngine.syncAccount(
        acc,
        maxUidByFolder: maxUidByFolder,
        minUidByFolder: minUidByFolder,
        existingCountByFolder: existingCountByFolder,
        limitPerFolder: state.settings.syncLimitPerFolder,
        onCustomFoldersDiscovered: (folders) {
          if (_disposed) return;
          _autoCheckedLabelsAccountIds.add(accountId);
          final cur = _accountById(accountId);
          if (cur == null) return;
          if (folders.isEmpty && cur.customFolders.isNotEmpty) return;
          state = state.copyWith(
            accounts: state.accounts
                .map((a) =>
                    a.id == accountId ? a.copyWith(customFolders: folders) : a)
                .toList(),
          );
        },
        onMessagesBatch: (batch) {
          if (_disposed || batch.isEmpty) return;
          final liveAcc = _accountById(accountId);
          if (liveAcc == null) return;
          final merged = _mergeSyncedMessagesForAccount(liveAcc, batch);
          if (merged.addedCount > 0) {
            streamedAdded += merged.addedCount;
            state = state.copyWith(messages: merged.messages);
          }
        },
      );

      if (_disposed) return;
      if (!state.accounts.any((a) => a.id == accountId)) {
        state = state.copyWith(
          syncingAccountIds:
              state.syncingAccountIds.where((id) => id != accountId).toSet(),
        );
        return;
      }

      final isRu = state.settings.lang == 'ru';
      final merged = _mergeSyncedMessagesForAccount(
        acc,
        result.newMessages,
        labelMessageIds: result.labelMessageIds,
      );
      final totalAdded = streamedAdded + merged.addedCount;

      final liveAcc = _accountById(accountId) ?? acc;
      final mergedFolders = result.updatedAccount.customFolders.isNotEmpty
          ? result.updatedAccount.customFolders
          : liveAcc.customFolders;
      final mergedAccount = result.updatedAccount.copyWith(
        name: liveAcc.name,
        colorHex: liveAcc.colorHex,
        badgeLabel: liveAcc.badgeLabel,
        customFolders: mergedFolders,
      );
      final updatedAccounts = state.accounts
          .map((a) => a.id == accountId ? mergedAccount : a)
          .toList();

      if (_lastErrorAccountId == accountId) {
        _lastErrorAccountId = null;
      }
      state = state.copyWith(
        accounts: updatedAccounts,
        messages: merged.messages,
        syncingAccountIds:
            state.syncingAccountIds.where((id) => id != accountId).toSet(),
        clearError: _lastErrorAccountId == null,
        statusMessage: totalAdded > 0
            ? (isRu
                ? 'Загружено новых писем: $totalAdded (${acc.name})'
                : 'Synced $totalAdded new messages (${acc.name})')
            : null,
      );
      await _persist();
      unawaited(_preSyncCustomFolders(mergedAccount));
    } catch (e) {
      if (_disposed) return;
      final isRu = state.settings.lang == 'ru';
      final explained = MailEngineService.explainError(
        e,
        providerId: acc.providerId,
        isRu: isRu,
      );
      _lastErrorAccountId = accountId;
      final updatedAccounts = state.accounts
          .map((a) => a.id == accountId
              ? a.copyWith(syncError: explained.message)
              : a)
          .toList();
      state = state.copyWith(
        accounts: updatedAccounts,
        syncingAccountIds:
            state.syncingAccountIds.where((id) => id != accountId).toSet(),
        errorMessage: explained.message,
      );
      await _persist();
    }
  }

  /// Tags matching messages of [accountId] with their server label paths
  /// using normalized Message-ID headers without mutating existing objects.
  @visibleForTesting
  static List<MailMessage> applyServerLabelMap(
    List<MailMessage> messages, {
    required String accountId,
    required Map<String, Set<String>> labelMessageIds,
  }) {
    if (labelMessageIds.isEmpty || messages.isEmpty) return messages;
    final reverse = <String, List<String>>{};
    for (final entry in labelMessageIds.entries) {
      if (entry.key.trim().isEmpty) continue;
      for (final rawId in entry.value) {
        final norm = MailEngineService.normalizeMessageId(rawId);
        if (norm.isEmpty) continue;
        final list = reverse.putIfAbsent(norm, () => <String>[]);
        if (!list.contains(entry.key)) {
          list.add(entry.key);
        }
      }
    }
    if (reverse.isEmpty) return messages;

    var changed = false;
    final out = <MailMessage>[];
    for (final m in messages) {
      if (m.accountId != accountId) {
        out.add(m);
        continue;
      }
      final norm = MailEngineService.normalizeMessageId(m.messageIdHeader);
      final labels = norm.isNotEmpty ? reverse[norm] : null;
      if (labels == null || labels.isEmpty) {
        out.add(m);
        continue;
      }
      final nextLabels = List<String>.from(m.serverLabels);
      var msgChanged = false;
      for (final label in labels) {
        if (!nextLabels.contains(label)) {
          nextLabels.add(label);
          msgChanged = true;
        }
      }
      if (msgChanged) {
        changed = true;
        out.add(m.copyWith(serverLabels: nextLabels));
      } else {
        out.add(m);
      }
    }
    return changed ? out : messages;
  }

  ({List<MailMessage> messages, int addedCount, int taggedCount})
      _mergeCustomLabelMessages({
    required List<MailMessage> existing,
    required String accountId,
    required String folderPath,
    required List<MailMessage> incoming,
    required bool isRu,
  }) {
    final next = List<MailMessage>.from(existing);
    final idxByUidKey = <String, int>{};
    final idxByMsgId = <String, int>{};
    for (var i = 0; i < next.length; i++) {
      final m = next[i];
      if (m.accountId != accountId) continue;
      if (m.remoteUid > 0) {
        idxByUidKey['${m.remoteFolder}#${m.remoteUid}'] = i;
      }
      final hdr = MailEngineService.normalizeMessageId(m.messageIdHeader);
      if (hdr.isNotEmpty) {
        idxByMsgId.putIfAbsent(hdr, () => i);
      }
    }

    var addedCount = 0;
    var taggedCount = 0;
    for (final raw in incoming) {
      final uidKey = '${raw.remoteFolder}#${raw.remoteUid}';
      final hdr = MailEngineService.normalizeMessageId(raw.messageIdHeader);
      int? matchIdx;
      if (raw.remoteUid > 0 && idxByUidKey.containsKey(uidKey)) {
        matchIdx = idxByUidKey[uidKey];
      } else if (hdr.isNotEmpty && idxByMsgId.containsKey(hdr)) {
        matchIdx = idxByMsgId[hdr];
      }

      if (matchIdx != null) {
        final cur = next[matchIdx];
        if (!cur.serverLabels.contains(folderPath)) {
          next[matchIdx] = cur.copyWith(
            serverLabels: [...cur.serverLabels, folderPath],
          );
          taggedCount++;
        }
        continue;
      }

      final labels = raw.serverLabels.contains(folderPath)
          ? raw.serverLabels
          : [...raw.serverLabels, folderPath];
      final prepared = raw.copyWith(
        serverLabels: labels,
        aiAnalysis: state.settings.aiConfig.enabled &&
                state.settings.aiConfig.autoTriageOnSync
            ? AiAssistantService.analyzeOffline(raw, isRu: isRu)
            : raw.aiAnalysis,
      );
      final newIdx = next.length;
      next.add(prepared);
      if (prepared.remoteUid > 0) {
        idxByUidKey['${prepared.remoteFolder}#${prepared.remoteUid}'] = newIdx;
      }
      if (hdr.isNotEmpty) {
        idxByMsgId.putIfAbsent(hdr, () => newIdx);
      }
      addedCount++;
    }

    next.sort((a, b) => b.receivedAtMs.compareTo(a.receivedAtMs));
    return (messages: next, addedCount: addedCount, taggedCount: taggedCount);
  }

  /// On-demand sync for a user-created IMAP server label/folder.
  Future<void> syncCustomFolder(String accountId, String folderPath) async {
    final key = MailStoreState.customFolderKey(accountId, folderPath);
    if (state.syncingCustomFolderKeys.contains(key)) return;
    final acc = _accountById(accountId);
    if (acc == null || acc.isDemo || !acc.enabled) return;

    final customFolder = acc.customFolders
            .where((f) => f.path == folderPath)
            .firstOrNull ??
        MailCustomFolder(path: folderPath, name: folderPath);

    state = state.copyWith(
      syncingCustomFolderKeys: {...state.syncingCustomFolderKeys, key},
      clearError: true,
    );

    final isRu = state.settings.lang == 'ru';
    try {
      var maxUid = 0;
      var minUid = 0;
      var existingCount = 0;
      for (final m in state.messages) {
        if (m.accountId == accountId && m.remoteFolder == folderPath) {
          existingCount++;
          if (m.remoteUid > maxUid) maxUid = m.remoteUid;
          if (m.remoteUid > 0 && (minUid == 0 || m.remoteUid < minUid)) {
            minUid = m.remoteUid;
          }
        }
      }

      final result = await mailEngine.syncCustomFolder(
        acc,
        customFolder: customFolder,
        maxUid: maxUid,
        minUid: minUid,
        existingCount: existingCount,
        limit: state.settings.syncLimitPerFolder,
      );

      if (!state.accounts.any((a) => a.id == accountId)) {
        state = state.copyWith(
          syncingCustomFolderKeys: state.syncingCustomFolderKeys
              .where((k) => k != key)
              .toSet(),
        );
        return;
      }

      final merged = _mergeCustomLabelMessages(
        existing: state.messages,
        accountId: accountId,
        folderPath: folderPath,
        incoming: result.newMessages,
        isRu: isRu,
      );

      final updatedAccounts = state.accounts
          .map((a) => a.id == accountId ? result.updatedAccount : a)
          .toList();

      state = state.copyWith(
        accounts: updatedAccounts,
        messages: merged.messages,
        syncingCustomFolderKeys:
            state.syncingCustomFolderKeys.where((k) => k != key).toSet(),
        statusMessage: merged.addedCount > 0
            ? (isRu
                ? 'Загружено в «${customFolder.name}»: ${merged.addedCount}'
                : 'Loaded into «${customFolder.name}»: ${merged.addedCount}')
            : null,
      );
      await _persist();
    } catch (e) {
      state = state.copyWith(
        syncingCustomFolderKeys:
            state.syncingCustomFolderKeys.where((k) => k != key).toSet(),
        errorMessage: MailEngineService.explainError(
          e,
          providerId: acc.providerId,
          isRu: isRu,
        ).message,
      );
    }
  }

  /// Background pre-sync of user IMAP labels so clicking them opens instantly.
  Future<void> _preSyncCustomFolders(MailAccount account) async {
    if (account.isDemo ||
        !account.enabled ||
        account.customFolders.isEmpty ||
        _preSyncAccountIds.contains(account.id)) {
      return;
    }
    _preSyncAccountIds.add(account.id);
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final candidates = account.customFolders.where((cf) {
        if (cf.totalCount <= 0) return false;
        final hasCached = state.messages.any(
          (m) =>
              m.accountId == account.id &&
              (m.remoteFolder == cf.path || m.serverLabels.contains(cf.path)),
        );
        if (!hasCached) return true;
        if (now - cf.lastSyncAtMs > 5 * 60 * 1000) {
          return true;
        }
        return false;
      }).toList()
        ..sort((a, b) {
          final unreadCmp = b.unreadCount.compareTo(a.unreadCount);
          if (unreadCmp != 0) return unreadCmp;
          return a.lastSyncAtMs.compareTo(b.lastSyncAtMs);
        });

      for (final cf in candidates.take(8)) {
        if (_disposed) break;
        final liveAcc = _accountById(account.id);
        if (liveAcc == null || !liveAcc.enabled) break;
        await syncCustomFolder(account.id, cf.path);
      }
    } finally {
      _preSyncAccountIds.remove(account.id);
    }
  }

  /// Ensures an active real account starts syncing immediately if it has no
  /// cached messages yet (e.g. queued behind other accounts after backup import),
  /// otherwise ensures its server IMAP labels are discovered.
  void ensureAccountReadyOnSelect(
    String accountId, {
    bool allowSyncWhenPersistDisabled = false,
  }) {
    final acc = _accountById(accountId);
    if (acc == null || acc.isDemo || !acc.enabled) return;
    final hasCachedMessages =
        state.messages.any((m) => m.accountId == accountId);
    if (!hasCachedMessages &&
        acc.syncError == null &&
        (_persistEnabled || allowSyncWhenPersistDisabled) &&
        !state.syncingAccountIds.contains(accountId) &&
        !_inFlightSyncFutures.containsKey(accountId)) {
      unawaited(syncAccount(accountId));
      return;
    }
    ensureCustomFoldersLoaded(accountId);
  }

  /// Ensures server IMAP labels are fetched once for an empty real account
  /// when it becomes active in the UI.
  void ensureCustomFoldersLoaded(String accountId) {
    final acc = _accountById(accountId);
    if (acc == null || acc.isDemo || !acc.enabled) return;
    if (acc.customFolders.isNotEmpty) return;
    if (state.syncingAccountIds.contains(accountId) ||
        _inFlightSyncFutures.containsKey(accountId)) {
      return;
    }
    if (_autoCheckedLabelsAccountIds.contains(accountId) ||
        state.refreshingCustomFoldersAccountIds.contains(accountId)) {
      return;
    }
    _autoCheckedLabelsAccountIds.add(accountId);
    unawaited(refreshCustomFolders(accountId: accountId, silent: true));
  }

  /// Refreshes the list of server-side IMAP labels immediately (Phase 1),
  /// then enriches message label pills & pre-syncs folders in background (Phase 2).
  Future<void> refreshCustomFolders({
    String? accountId,
    bool silent = false,
  }) async {
    final targets = state.accounts
        .where((a) =>
            !a.isDemo &&
            a.enabled &&
            (accountId == null || a.id == accountId) &&
            !state.refreshingCustomFoldersAccountIds.contains(a.id))
        .toList();
    if (targets.isEmpty) return;

    final isRu = state.settings.lang == 'ru';
    final results = await Future.wait(
      targets.map(
        (acc) => _refreshSingleAccountCustomFolders(
          acc,
          silent: silent,
          isRu: isRu,
        ),
      ),
    );
    if (!_disposed && results.any((changed) => changed)) {
      await _persist();
    }
  }

  Future<bool> _refreshSingleAccountCustomFolders(
    MailAccount acc, {
    required bool silent,
    required bool isRu,
  }) async {
    if (_disposed ||
        state.refreshingCustomFoldersAccountIds.contains(acc.id)) {
      return false;
    }
    state = state.copyWith(
      refreshingCustomFoldersAccountIds: {
        ...state.refreshingCustomFoldersAccountIds,
        acc.id,
      },
    );
    try {
      final folders = await mailEngine.listCustomFoldersOnly(acc);
      if (_disposed) return false;
      _autoCheckedLabelsAccountIds.add(acc.id);
      final nextAccounts = state.accounts
          .map((a) => a.id == acc.id ? a.copyWith(customFolders: folders) : a)
          .toList();
      state = state.copyWith(
        accounts: nextAccounts,
        refreshingCustomFoldersAccountIds: state
            .refreshingCustomFoldersAccountIds
            .where((id) => id != acc.id)
            .toSet(),
      );
      if (folders.isNotEmpty) {
        unawaited(_enrichCustomFolderLabelsInBackground(acc.id, folders));
      }
      return true;
    } catch (e) {
      if (!_disposed) {
        state = state.copyWith(
          refreshingCustomFoldersAccountIds: state
              .refreshingCustomFoldersAccountIds
              .where((id) => id != acc.id)
              .toSet(),
          errorMessage: silent
              ? state.errorMessage
              : MailEngineService.explainError(
                  e,
                  providerId: acc.providerId,
                  isRu: isRu,
                ).message,
        );
      }
      return false;
    }
  }

  Future<void> _enrichCustomFolderLabelsInBackground(
    String accountId,
    List<MailCustomFolder> folders,
  ) async {
    try {
      final acc = _accountById(accountId);
      if (acc == null || acc.isDemo || !acc.enabled || _disposed) return;
      final labelMap = await mailEngine.fetchCustomFolderLabelMap(acc, folders);
      if (_disposed) return;
      final nextMsgs = applyServerLabelMap(
        state.messages,
        accountId: acc.id,
        labelMessageIds: labelMap,
      );
      if (!identical(nextMsgs, state.messages)) {
        state = state.copyWith(messages: nextMsgs);
        await _persist();
      }
      final freshAcc = _accountById(acc.id);
      if (freshAcc != null) {
        unawaited(_preSyncCustomFolders(freshAcc));
      }
    } catch (_) {
      // Background label enrichment is best-effort
    }
  }

  /// Creates a new IMAP label/folder on the server and registers it locally.
  Future<MailCustomFolder?> createCustomLabel(
    String accountId,
    String rawName,
  ) async {
    final trimmed = rawName.trim();
    if (trimmed.isEmpty) return null;
    final acc = _accountById(accountId);
    if (acc == null) return null;
    final isRu = state.settings.lang == 'ru';
    try {
      final created = await mailEngine.createCustomLabel(acc, trimmed);
      final exists = acc.customFolders.any(
        (cf) => cf.path.toLowerCase() == created.path.toLowerCase(),
      );
      final nextFolders = exists
          ? acc.customFolders
          : ([...acc.customFolders, created]
            ..sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase())));
      state = state.copyWith(
        accounts: state.accounts
            .map((a) =>
                a.id == accountId ? a.copyWith(customFolders: nextFolders) : a)
            .toList(),
        statusMessage: isRu
            ? 'Создан ярлык «${created.name}»'
            : 'Created label «${created.name}»',
      );
      await _persist();
      return created;
    } catch (e) {
      state = state.copyWith(
        errorMessage: MailEngineService.explainError(
          e,
          providerId: acc.providerId,
          isRu: isRu,
        ).message,
      );
      return null;
    }
  }

  List<MailAccount> _adjustCustomFolderCounts(
    List<MailAccount> accounts,
    Map<String, ({int totalDelta, int unreadDelta})> deltas,
  ) {
    if (deltas.isEmpty) return accounts;
    var anyChanged = false;
    final out = <MailAccount>[];
    for (final a in accounts) {
      if (a.customFolders.isEmpty) {
        out.add(a);
        continue;
      }
      var accChanged = false;
      final nextFolders = <MailCustomFolder>[];
      for (final cf in a.customFolders) {
        final d = deltas[MailStoreState.customFolderKey(a.id, cf.path)];
        if (d == null || (d.totalDelta == 0 && d.unreadDelta == 0)) {
          nextFolders.add(cf);
          continue;
        }
        accChanged = true;
        anyChanged = true;
        nextFolders.add(
          cf.copyWith(
            totalCount: (cf.totalCount + d.totalDelta).clamp(0, 9999999),
            unreadCount: (cf.unreadCount + d.unreadDelta).clamp(0, 9999999),
          ),
        );
      }
      out.add(accChanged ? a.copyWith(customFolders: nextFolders) : a);
    }
    return anyChanged ? out : accounts;
  }

  /// Applies (copies) or moves messages into a server-side custom IMAP label.
  Future<int> applyLabelToMessages(
    Set<String> messageIds,
    MailCustomFolder targetLabel, {
    bool moveOutOfCurrent = false,
  }) async {
    if (messageIds.isEmpty) return 0;
    final selected = state.messages
        .where((m) => messageIds.contains(m.id))
        .toList();
    if (selected.isEmpty) return 0;

    final byAccount = <String, List<MailMessage>>{};
    for (final m in selected) {
      byAccount.putIfAbsent(m.accountId, () => []).add(m);
    }

    final patchedMsgs = List<MailMessage>.from(state.messages);
    final labelDeltas = <String, ({int totalDelta, int unreadDelta})>{};
    for (var i = 0; i < patchedMsgs.length; i++) {
      final m = patchedMsgs[i];
      if (!messageIds.contains(m.id)) continue;
      final alreadyHad = m.serverLabels.contains(targetLabel.path);
      final nextLabels = alreadyHad
          ? m.serverLabels
          : [...m.serverLabels, targetLabel.path];
      if (!alreadyHad) {
        final key = MailStoreState.customFolderKey(m.accountId, targetLabel.path);
        final prev = labelDeltas[key] ?? (totalDelta: 0, unreadDelta: 0);
        labelDeltas[key] = (
          totalDelta: prev.totalDelta + 1,
          unreadDelta: prev.unreadDelta + (m.isRead ? 0 : 1),
        );
      }
      patchedMsgs[i] = m.copyWith(
        serverLabels: nextLabels,
        folder: moveOutOfCurrent ? MailFolder.custom : m.folder,
        remoteFolder: moveOutOfCurrent ? targetLabel.path : m.remoteFolder,
      );
    }

    final nextAccounts = _adjustCustomFolderCounts(state.accounts, labelDeltas);
    final isRu = state.settings.lang == 'ru';
    state = state.copyWith(
      accounts: nextAccounts,
      messages: patchedMsgs,
      statusMessage: isRu
          ? '${moveOutOfCurrent ? 'Перемещено' : 'Добавлено'} в «${targetLabel.name}»: ${selected.length}'
          : '${moveOutOfCurrent ? 'Moved' : 'Labeled'} «${targetLabel.name}»: ${selected.length}',
    );
    await _persist();

    for (final entry in byAccount.entries) {
      final acc = _accountById(entry.key);
      if (acc == null || acc.isDemo) continue;
      unawaited(
        mailEngine
            .applyCustomLabelOnServer(
              acc,
              entry.value,
              targetLabel,
              moveOutOfCurrent: moveOutOfCurrent,
            )
            .catchError((_) => <({String messageId, String remoteFolder, int remoteUid})>[]),
      );
    }
    return selected.length;
  }

  /// Re-fetches a single message from IMAP to parse inline/camera attachments.
  Future<bool> refetchMessageAttachments(
    String messageId, {
    bool silent = false,
  }) async {
    if (_refetchingMessageIds.contains(messageId)) return false;
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx < 0) return false;
    final msg = state.messages[idx];
    final acc = _accountById(msg.accountId);
    if (acc == null || acc.isDemo) return false;
    if (msg.remoteUid <= 0 && msg.messageIdHeader.trim().isEmpty) return false;

    _refetchingMessageIds.add(messageId);
    state = state.copyWith(
      refetchingMessageIds: {...state.refetchingMessageIds, messageId},
    );
    final isRu = state.settings.lang == 'ru';
    try {
      final refreshed = await mailEngine.refetchSingleMessage(acc, msg);
      if (_disposed) return false;
      if (refreshed == null) {
        final marked = state.messages
            .map((m) => m.id == messageId
                ? m.copyWith(attachmentsV2Checked: true)
                : m)
            .toList();
        state = state.copyWith(messages: marked);
        return false;
      }

      final nextMsgs = state.messages
          .map((m) => m.id == messageId ? refreshed : m)
          .toList();
      state = state.copyWith(
        messages: nextMsgs,
        statusMessage: !silent
            ? (refreshed.attachments.isNotEmpty
                ? (isRu
                    ? 'Загружено вложений с сервера: ${refreshed.attachments.length}'
                    : 'Reloaded attachments from server: ${refreshed.attachments.length}')
                : (isRu
                    ? 'Письмо обновлено с сервера'
                    : 'Message reloaded from server'))
            : null,
      );
      await _persist();
      return refreshed.attachments.isNotEmpty;
    } catch (e) {
      if (!silent && !_disposed) {
        state = state.copyWith(
          errorMessage: MailEngineService.explainError(
            e,
            providerId: acc.providerId,
            isRu: isRu,
          ).message,
        );
      }
      return false;
    } finally {
      _refetchingMessageIds.remove(messageId);
      if (!_disposed) {
        state = state.copyWith(
          refetchingMessageIds: state.refetchingMessageIds
              .where((id) => id != messageId)
              .toSet(),
        );
      }
    }
  }

  void cancelLoadOlder({String? accountId}) {
    if (accountId != null) {
      if (state.loadingOlderJobs.containsKey(accountId)) {
        _cancelLoadOlderAccountIds.add(accountId);
      }
      return;
    }
    _cancelLoadOlderAccountIds.addAll(state.loadingOlderJobs.keys);
  }

  static List<MailMessage> _analyzeBatchSync(
    List<MailMessage> batch,
    bool isRu,
  ) {
    return batch
        .map(
          (raw) => raw.copyWith(
            aiAnalysis: AiAssistantService.analyzeOffline(raw, isRu: isRu),
          ),
        )
        .toList(growable: false);
  }

  /// Loads the next [count] older messages from IMAP for the active folder/account(s).
  Future<int> loadOlderMessages({
    String? accountId,
    required MailFolder folder,
    String? customFolderPath,
    int count = 100,
  }) =>
      _loadOlderInternal(
        accountId: accountId,
        folder: folder,
        customFolderPath: customFolderPath,
        batchSize: count,
        loadAll: false,
      );

  /// Loads all remaining older messages from IMAP in batches for the active folder/account(s).
  Future<int> loadAllOlderMessages({
    String? accountId,
    required MailFolder folder,
    String? customFolderPath,
    int batchSize = 100,
  }) =>
      _loadOlderInternal(
        accountId: accountId,
        folder: folder,
        customFolderPath: customFolderPath,
        batchSize: batchSize,
        loadAll: true,
      );

  Future<int> _loadOlderInternal({
    String? accountId,
    required MailFolder folder,
    String? customFolderPath,
    required int batchSize,
    required bool loadAll,
  }) async {
    final targetFolder = customFolderPath != null
        ? MailFolder.custom
        : (folder == MailFolder.starred || folder == MailFolder.snoozed
            ? MailFolder.inbox
            : folder);
    final targets = state.accounts
        .where((a) =>
            !a.isDemo &&
            a.enabled &&
            (accountId == null || a.id == accountId) &&
            !state.loadingOlderJobs.containsKey(a.id))
        .toList();
    if (targets.isEmpty) return 0;

    final nextJobs =
        Map<String, LoadOlderJobProgress>.from(state.loadingOlderJobs);
    for (final acc in targets) {
      _cancelLoadOlderAccountIds.remove(acc.id);
      nextJobs[acc.id] = LoadOlderJobProgress(
        accountId: acc.id,
        accountName: acc.name,
        loaded: 0,
        loadAll: loadAll,
      );
    }
    state = state.copyWith(
      loadingOlderJobs: Map<String, LoadOlderJobProgress>.unmodifiable(nextJobs),
      clearError: true,
    );

    final results = await Future.wait(
      targets.map(
        (acc) => _loadOlderForSingleAccount(
          acc: acc,
          targetFolder: targetFolder,
          customFolderPath: customFolderPath,
          batchSize: batchSize,
          loadAll: loadAll,
        ),
      ),
    );

    var totalAdded = 0;
    var accountsWithAdded = 0;
    var anyCancelled = false;
    String? firstError;
    for (final r in results) {
      totalAdded += r.added;
      if (r.added > 0) accountsWithAdded++;
      if (r.cancelled) anyCancelled = true;
      firstError ??= r.error;
    }

    if (_disposed) return totalAdded;

    final isRu = state.settings.lang == 'ru';
    if (firstError != null && totalAdded == 0) {
      state = state.copyWith(errorMessage: firstError);
      return totalAdded;
    }

    final scopeSuffix = targets.length == 1 && accountId != null
        ? ''
        : (accountsWithAdded > 1
            ? (isRu
                ? ' ($accountsWithAdded ящ.)'
                : ' ($accountsWithAdded mailboxes)')
            : '');
    state = state.copyWith(
      statusMessage: anyCancelled
          ? (isRu
              ? 'Остановлено · загружено старых писем: $totalAdded$scopeSuffix'
              : 'Stopped · loaded $totalAdded older messages$scopeSuffix')
          : (totalAdded > 0
              ? (isRu
                  ? 'Подгружено старых писем: $totalAdded$scopeSuffix'
                  : 'Loaded $totalAdded older messages$scopeSuffix')
              : (isRu
                  ? 'Более старых писем в этой папке больше нет.'
                  : 'No older messages left in this folder.')),
    );
    return totalAdded;
  }

  /// Loads the entire history across ALL system folders and ALL server labels
  /// for the specified account (or all enabled accounts when [accountId] is null).
  Future<int> loadAllMailboxHistory({
    String? accountId,
    int batchSize = 100,
    bool forceRecheck = false,
  }) async {
    final targets = state.accounts
        .where((a) =>
            !a.isDemo &&
            a.enabled &&
            (accountId == null || a.id == accountId) &&
            !state.loadingOlderJobs.containsKey(a.id))
        .toList();
    if (targets.isEmpty) return 0;

    final nextJobs =
        Map<String, LoadOlderJobProgress>.from(state.loadingOlderJobs);
    for (final acc in targets) {
      _cancelLoadOlderAccountIds.remove(acc.id);
      nextJobs[acc.id] = LoadOlderJobProgress(
        accountId: acc.id,
        accountName: acc.name,
        loaded: 0,
        loadAll: true,
        fullMailbox: true,
        totalFolders:
            MailStoreState.fullSyncSystemFolders.length + acc.customFolders.length,
      );
    }
    state = state.copyWith(
      loadingOlderJobs: Map<String, LoadOlderJobProgress>.unmodifiable(nextJobs),
      clearError: true,
    );

    final results = await Future.wait(
      targets.map(
        (acc) => _loadAllMailboxForSingleAccount(
          acc: acc,
          batchSize: batchSize,
          forceRecheck: forceRecheck,
        ),
      ),
    );

    var totalAdded = 0;
    var accountsWithAdded = 0;
    var anyCancelled = false;
    var failedFolderCount = 0;
    String? firstError;
    for (final r in results) {
      totalAdded += r.added;
      if (r.added > 0) accountsWithAdded++;
      if (r.cancelled) anyCancelled = true;
      failedFolderCount += r.failedFolders;
      firstError ??= r.error;
    }

    if (_disposed) return totalAdded;

    final isRu = state.settings.lang == 'ru';
    if (firstError != null && totalAdded == 0 && anyCancelled == false && failedFolderCount > 0 && results.every((r) => r.completedFolders == 0)) {
      state = state.copyWith(errorMessage: firstError);
      return totalAdded;
    }

    final scopeSuffix = targets.length == 1 && accountId != null
        ? ''
        : (accountsWithAdded > 1
            ? (isRu
                ? ' ($accountsWithAdded ящ.)'
                : ' ($accountsWithAdded mailboxes)')
            : '');
    state = state.copyWith(
      statusMessage: anyCancelled
          ? (isRu
              ? 'Остановлено · загружено писем: $totalAdded$scopeSuffix'
              : 'Stopped · loaded $totalAdded messages$scopeSuffix')
          : (failedFolderCount > 0
              ? (isRu
                  ? 'Загружено писем: $totalAdded$scopeSuffix · часть папок не удалось прочитать'
                  : 'Loaded $totalAdded messages$scopeSuffix · some folders failed')
              : (totalAdded > 0
                  ? (isRu
                      ? 'Вся почта загружена (+$totalAdded писем)$scopeSuffix'
                      : 'All mail downloaded (+$totalAdded messages)$scopeSuffix')
                  : (isRu
                      ? 'Вся почта уже загружена со всех папок и ярлыков.'
                      : 'All mail is already downloaded across all folders and labels.'))),
    );
    return totalAdded;
  }

  void _updateLoadOlderJobProgress(
    String accountId,
    LoadOlderJobProgress Function(LoadOlderJobProgress current) updater,
  ) {
    if (_disposed) return;
    final current = state.loadingOlderJobs[accountId];
    if (current == null) return;
    final nextJobs =
        Map<String, LoadOlderJobProgress>.from(state.loadingOlderJobs);
    nextJobs[accountId] = updater(current);
    state = state.copyWith(
      loadingOlderJobs: Map<String, LoadOlderJobProgress>.unmodifiable(nextJobs),
    );
  }

  Future<({int added, bool cancelled, int failedFolders, int completedFolders, String? error})>
      _loadAllMailboxForSingleAccount({
    required MailAccount acc,
    required int batchSize,
    required bool forceRecheck,
  }) async {
    final isRu = state.settings.lang == 'ru';
    final l10n = AppStrings(isRu);
    var totalAdded = 0;
    var cancelled = false;
    var failedFolders = 0;
    var completedFolders = 0;
    String? firstError;

    try {
      // Refresh server labels/custom folders first (best-effort) so none are missed
      try {
        final discovered = await mailEngine.listCustomFoldersOnly(acc);
        if (!_disposed && discovered.isNotEmpty) {
          final currentAcc =
              state.accounts.where((a) => a.id == acc.id).firstOrNull;
          if (currentAcc != null) {
            final prevByPath = {
              for (final cf in currentAcc.customFolders) cf.path: cf,
            };
            final mergedCustoms = discovered.map((cf) {
              final prev = prevByPath[cf.path];
              return prev == null
                  ? cf
                  : cf.copyWith(
                      totalCount: cf.totalCount > 0 ? cf.totalCount : prev.totalCount,
                      unreadCount: cf.unreadCount > 0 ? cf.unreadCount : prev.unreadCount,
                      lastSyncAtMs: prev.lastSyncAtMs,
                    );
            }).toList();
            final updatedAccounts = state.accounts
                .map((a) => a.id == acc.id
                    ? a.copyWith(customFolders: mergedCustoms)
                    : a)
                .toList();
            state = state.copyWith(accounts: updatedAccounts);
          }
        }
      } catch (_) {
        // Offline/mock engines may throw or return empty; proceed with known folders.
      }

      final liveAcc =
          state.accounts.where((a) => a.id == acc.id).firstOrNull ?? acc;
      final tasks = <({MailFolder folder, String? customPath, String label})>[
        for (final folder in MailStoreState.fullSyncSystemFolders)
          (
            folder: folder,
            customPath: null,
            label: l10n.folderLabel(folder),
          ),
        for (final cf in liveAcc.customFolders)
          (
            folder: MailFolder.custom,
            customPath: cf.path,
            label: cf.name,
          ),
      ];

      _updateLoadOlderJobProgress(
        acc.id,
        (j) => j.copyWith(
          totalFolders: tasks.length,
          completedFolders: 0,
        ),
      );

      for (var idx = 0; idx < tasks.length; idx++) {
        if (_disposed || _cancelLoadOlderAccountIds.contains(acc.id)) {
          cancelled = _cancelLoadOlderAccountIds.contains(acc.id);
          break;
        }
        final task = tasks[idx];
        final currentAcc =
            state.accounts.where((a) => a.id == acc.id).firstOrNull;
        if (currentAcc == null) break;

        _updateLoadOlderJobProgress(
          acc.id,
          (j) => j.copyWith(
            currentFolderLabel: task.label,
            completedFolders: idx,
            totalFolders: tasks.length,
          ),
        );

        final folderKey = MailAccount.historyFolderKey(
          task.folder,
          customFolderPath: task.customPath,
        );
        if (!forceRecheck && currentAcc.fullyLoadedFolders.contains(folderKey)) {
          completedFolders++;
          continue;
        }

        final res = await _loadOlderFolderLoop(
          acc: currentAcc,
          targetFolder: task.folder,
          customFolderPath: task.customPath,
          batchSize: batchSize,
          loadAll: true,
          onBatchAdded: (delta) {
            totalAdded += delta;
            _updateLoadOlderJobProgress(
              acc.id,
              (j) => j.copyWith(loaded: totalAdded),
            );
          },
        );

        if (res.cancelled) {
          cancelled = true;
          break;
        }
        if (res.error != null) {
          failedFolders++;
          firstError ??= res.error;
        } else {
          completedFolders++;
        }
      }

      if (!_disposed && !cancelled && failedFolders == 0) {
        _updateLoadOlderJobProgress(
          acc.id,
          (j) => j.copyWith(completedFolders: tasks.length),
        );
      }
    } catch (e) {
      failedFolders++;
      firstError ??= MailEngineService.explainError(
        e,
        providerId: acc.providerId,
        isRu: isRu,
      ).message;
    } finally {
      _cancelLoadOlderAccountIds.remove(acc.id);
      if (!_disposed) {
        final remaining =
            Map<String, LoadOlderJobProgress>.from(state.loadingOlderJobs)
              ..remove(acc.id);
        state = state.copyWith(
          loadingOlderJobs:
              Map<String, LoadOlderJobProgress>.unmodifiable(remaining),
        );
      }
    }

    return (
      added: totalAdded,
      cancelled: cancelled,
      failedFolders: failedFolders,
      completedFolders: completedFolders,
      error: firstError,
    );
  }

  /// Loads older messages for a single folder/account into state, optionally across
  /// all history batches down to UID 1 ([loadAll] == true).
  Future<({int added, bool cancelled, String? error})>
      _loadOlderFolderLoop({
    required MailAccount acc,
    required MailFolder targetFolder,
    required String? customFolderPath,
    required int batchSize,
    required bool loadAll,
    void Function(int delta)? onBatchAdded,
  }) async {
    final isRu = state.settings.lang == 'ru';
    final folderKey = MailAccount.historyFolderKey(
      targetFolder,
      customFolderPath: customFolderPath,
    );
    var addedForFolder = 0;
    var cancelled = false;
    var reachedHistoryEnd = false;
    String? errorMsg;

    try {
      final folderMsgs = state.messages
          .where((m) =>
              m.accountId == acc.id &&
              m.remoteUid > 0 &&
              (customFolderPath != null
                  ? m.remoteFolder == customFolderPath
                  : m.folder == targetFolder))
          .toList();

      // When a folder has no locally cached messages yet, cursorUid = 0 starts
      // from the newest message on the server and walks down to UID 1.
      var cursorUid = 0;
      String? remoteFolder = customFolderPath;
      if (folderMsgs.isNotEmpty) {
        cursorUid = folderMsgs.first.remoteUid;
        remoteFolder = customFolderPath ?? folderMsgs.first.remoteFolder;
        for (final m in folderMsgs) {
          if (m.remoteUid < cursorUid) {
            cursorUid = m.remoteUid;
            if (customFolderPath == null) {
              remoteFolder = m.remoteFolder;
            }
          }
        }
      }

      if (cursorUid == 1) {
        reachedHistoryEnd = true;
      } else {
        var batchesSincePersist = 0;
        var lastPersistAt = DateTime.now();
        final inTest = Platform.environment.containsKey('FLUTTER_TEST');

        for (var batch = 0; loadAll || batch < 1; batch++) {
          if (_disposed || _cancelLoadOlderAccountIds.contains(acc.id)) {
            cancelled = _cancelLoadOlderAccountIds.contains(acc.id);
            break;
          }

          late SyncResult res;
          Object? batchErr;
          var batchFetched = false;
          for (var attempt = 0; attempt < 2; attempt++) {
            try {
              res = await mailEngine.loadOlderForFolder(
                acc,
                folder: targetFolder,
                preferredRemoteFolder: remoteFolder,
                beforeUid: cursorUid,
                count: batchSize,
              );
              batchFetched = true;
              batchErr = null;
              break;
            } catch (e) {
              batchErr = e;
              if (attempt == 0 && !inTest) {
                await Future<void>.delayed(const Duration(milliseconds: 1200));
              }
            }
          }
          if (!batchFetched) {
            throw batchErr!;
          }

          if (_disposed) break;
          if (_cancelLoadOlderAccountIds.contains(acc.id)) {
            cancelled = true;
          }
          if (!state.accounts.any((a) => a.id == acc.id)) break;
          if (remoteFolder == null && res.foldersChecked.isNotEmpty) {
            remoteFolder = res.foldersChecked.first;
          }
          if (res.newMessages.isEmpty) {
            if (!cancelled) {
              reachedHistoryEnd = true;
            }
            break;
          }

          int? batchMinUid;
          for (final raw in res.newMessages) {
            if (raw.remoteUid > 0 &&
                (batchMinUid == null || raw.remoteUid < batchMinUid)) {
              batchMinUid = raw.remoteUid;
            }
          }

          var batchChanged = false;
          if (customFolderPath != null) {
            final merged = _mergeCustomLabelMessages(
              existing: state.messages,
              accountId: acc.id,
              folderPath: customFolderPath,
              incoming: res.newMessages,
              isRu: isRu,
            );
            final changed = merged.addedCount + merged.taggedCount;
            if (changed > 0) {
              addedForFolder += merged.addedCount;
              onBatchAdded?.call(merged.addedCount);
              batchChanged = true;
              state = state.copyWith(messages: merged.messages);
            }
          } else {
            final existingKeys = state.messages
                .where((m) => m.accountId == acc.id && m.remoteUid > 0)
                .map((m) => '${m.remoteFolder}#${m.remoteUid}')
                .toSet();
            final existingMsgIds = state.messages
                .where((m) =>
                    m.accountId == acc.id &&
                    m.messageIdHeader.trim().isNotEmpty)
                .map((m) => m.messageIdHeader.trim())
                .toSet();

            final rawFresh = <MailMessage>[];
            for (final raw in res.newMessages) {
              final uidKey = '${raw.remoteFolder}#${raw.remoteUid}';
              final hdrId = raw.messageIdHeader.trim();
              if (raw.remoteUid > 0 && existingKeys.contains(uidKey)) continue;
              if (hdrId.isNotEmpty && existingMsgIds.contains(hdrId)) continue;
              if (raw.remoteUid > 0) existingKeys.add(uidKey);
              if (hdrId.isNotEmpty) existingMsgIds.add(hdrId);
              rawFresh.add(raw);
            }

            if (rawFresh.isNotEmpty) {
              final List<MailMessage> fresh;
              if (state.settings.aiConfig.enabled &&
                  state.settings.aiConfig.autoTriageOnSync) {
                if (rawFresh.length >= 20) {
                  fresh = await Isolate.run(
                    () => _analyzeBatchSync(rawFresh, isRu),
                  );
                } else {
                  fresh = _analyzeBatchSync(rawFresh, isRu);
                }
              } else {
                fresh = rawFresh;
              }
              if (_disposed || !state.accounts.any((a) => a.id == acc.id)) {
                break;
              }

              addedForFolder += fresh.length;
              onBatchAdded?.call(fresh.length);
              batchChanged = true;
              final merged = [...state.messages, ...fresh]
                ..sort((a, b) => b.receivedAtMs.compareTo(a.receivedAtMs));
              state = state.copyWith(messages: merged);
            }
          }

          if (batchChanged) {
            if (!loadAll) {
              await _persist();
            } else {
              batchesSincePersist++;
              if (batchesSincePersist >= 10 ||
                  DateTime.now().difference(lastPersistAt) >=
                      const Duration(seconds: 30)) {
                batchesSincePersist = 0;
                lastPersistAt = DateTime.now();
                unawaited(_persist());
              }
            }
          }

          if (cancelled ||
              !loadAll ||
              batchMinUid == null ||
              (cursorUid > 0 && batchMinUid >= cursorUid) ||
              batchMinUid <= 1) {
            if (!cancelled &&
                ((batchMinUid != null && batchMinUid <= 1) ||
                    (loadAll &&
                        (batchMinUid == null ||
                            (cursorUid > 0 && batchMinUid >= cursorUid))))) {
              reachedHistoryEnd = true;
            }
            break;
          }
          cursorUid = batchMinUid;
          if (!inTest) {
            await Future<void>.delayed(const Duration(milliseconds: 16));
          }
        }
      }
    } catch (e) {
      errorMsg = MailEngineService.explainError(
        e,
        providerId: acc.providerId,
        isRu: isRu,
      ).message;
    }

    if (!_disposed) {
      var updatedAccounts = state.accounts;
      var markedComplete = false;
      if (errorMsg == null && !cancelled && reachedHistoryEnd) {
        updatedAccounts = state.accounts.map((a) {
          if (a.id == acc.id && !a.fullyLoadedFolders.contains(folderKey)) {
            markedComplete = true;
            return a.copyWith(
              fullyLoadedFolders: [...a.fullyLoadedFolders, folderKey],
            );
          }
          return a;
        }).toList();
      }
      if (markedComplete) {
        state = state.copyWith(accounts: updatedAccounts);
      }
      if (addedForFolder > 0 || markedComplete) {
        await _persist();
      }
    }

    return (added: addedForFolder, cancelled: cancelled, error: errorMsg);
  }

  Future<({int added, bool cancelled, String? error})>
      _loadOlderForSingleAccount({
    required MailAccount acc,
    required MailFolder targetFolder,
    required String? customFolderPath,
    required int batchSize,
    required bool loadAll,
  }) async {
    var addedForAccount = 0;
    try {
      return await _loadOlderFolderLoop(
        acc: acc,
        targetFolder: targetFolder,
        customFolderPath: customFolderPath,
        batchSize: batchSize,
        loadAll: loadAll,
        onBatchAdded: (delta) {
          addedForAccount += delta;
          _updateLoadOlderJobProgress(
            acc.id,
            (j) => j.copyWith(loaded: addedForAccount),
          );
        },
      );
    } finally {
      _cancelLoadOlderAccountIds.remove(acc.id);
      if (!_disposed) {
        final remaining =
            Map<String, LoadOlderJobProgress>.from(state.loadingOlderJobs)
              ..remove(acc.id);
        state = state.copyWith(
          loadingOlderJobs:
              Map<String, LoadOlderJobProgress>.unmodifiable(remaining),
        );
      }
    }
  }

  Future<void> markRead(String messageId, bool isRead) async {
    MailMessage? target;
    bool didChangeRead = false;
    final next = state.messages.map((m) {
      if (m.id == messageId) {
        didChangeRead = m.isRead != isRead;
        target = m.copyWith(isRead: isRead);
        return target!;
      }
      return m;
    }).toList();

    var nextAccounts = state.accounts;
    if (didChangeRead && target != null && target!.serverLabels.isNotEmpty) {
      final delta = isRead ? -1 : 1;
      final affected = target!.serverLabels.toSet();
      nextAccounts = state.accounts.map((a) {
        if (a.id != target!.accountId || a.customFolders.isEmpty) return a;
        return a.copyWith(
          customFolders: a.customFolders.map((cf) {
            if (!affected.contains(cf.path)) return cf;
            final updatedUnread = (cf.unreadCount + delta).clamp(0, 9999999);
            return cf.copyWith(unreadCount: updatedUnread);
          }).toList(),
        );
      }).toList();
    }

    state = state.copyWith(accounts: nextAccounts, messages: next);
    await _persist();

    if (target != null) {
      final acc = _accountById(target!.accountId);
      if (acc != null) {
        unawaited(mailEngine.syncFlags(acc, target!, isRead: isRead));
      }
    }
  }

  /// Marks every unread message in the active folder (and account filter) as read.
  Future<int> markAllReadInFolder({
    String? accountId,
    required MailFolder folder,
  }) async {
    final toSync = <MailMessage>[];
    final next = state.messages.map((m) {
      final matchesAccount = accountId == null || m.accountId == accountId;
      final matchesFolder = folder == MailFolder.starred
          ? (m.isStarred && m.folder != MailFolder.trash)
          : m.folder == folder;
      if (matchesAccount && matchesFolder && !m.isRead) {
        final updated = m.copyWith(isRead: true);
        toSync.add(updated);
        return updated;
      }
      return m;
    }).toList();

    if (toSync.isEmpty) return 0;
    final isRu = state.settings.lang == 'ru';
    state = state.copyWith(
      messages: next,
      statusMessage: isRu
          ? 'Отмечено прочитанными: ${toSync.length}'
          : 'Marked ${toSync.length} messages as read',
    );
    await _persist();

    for (final msg in toSync.take(40)) {
      final acc = _accountById(msg.accountId);
      if (acc != null && !acc.isDemo) {
        unawaited(mailEngine.syncFlags(acc, msg, isRead: true));
      }
    }
    return toSync.length;
  }

  Future<void> toggleStar(String messageId) async {
    MailMessage? target;
    final next = state.messages.map((m) {
      if (m.id == messageId) {
        target = m.copyWith(isStarred: !m.isStarred);
        return target!;
      }
      return m;
    }).toList();
    state = state.copyWith(messages: next);
    await _persist();

    if (target != null) {
      final acc = _accountById(target!.accountId);
      if (acc != null) {
        unawaited(
          mailEngine.syncFlags(acc, target!, isStarred: target!.isStarred),
        );
      }
    }
  }

  Future<void> moveToFolder(String messageId, MailFolder folder) async {
    MailMessage? original;
    final next = state.messages.map((m) {
      if (m.id == messageId) {
        original = m;
        return m.copyWith(
          folder: folder,
          clearSnooze: folder != MailFolder.snoozed,
        );
      }
      return m;
    }).toList();

    var nextSettings = state.settings;
    if (original != null && folder == MailFolder.spam) {
      final senderKey = original!.fromEmail.trim().toLowerCase();
      if (senderKey.isNotEmpty &&
          nextSettings.trustedSenders.contains(senderKey)) {
        nextSettings = nextSettings.copyWith(
          trustedSenders: nextSettings.trustedSenders
              .where((e) => e != senderKey)
              .toList(),
        );
      }
    }

    state = state.copyWith(messages: next, settings: nextSettings);
    await _persist();

    if (original != null &&
        original!.folder != folder &&
        (folder == MailFolder.trash ||
            folder == MailFolder.archive ||
            folder == MailFolder.spam ||
            folder == MailFolder.inbox)) {
      final acc = _accountById(original!.accountId);
      if (acc != null && !acc.isDemo) {
        unawaited(_syncMoveToServerAndUpdate(acc, original!, folder));
      }
    }
  }

  /// Marks a message in Spam as "Not spam": moves it to Inbox locally AND on
  /// the IMAP server (teaching Gmail/Yandex/Mail.ru anti-spam filters) and
  /// adds the sender to `trustedSenders` so future messages never return to Spam.
  Future<void> markNotSpam(String messageId) async {
    MailMessage? original;
    final next = state.messages.map((m) {
      if (m.id == messageId) {
        original = m;
        return m.copyWith(
          folder: MailFolder.inbox,
          clearSnooze: true,
        );
      }
      return m;
    }).toList();
    if (original == null) return;

    final senderKey = original!.fromEmail.trim().toLowerCase();
    var nextSettings = state.settings;
    if (senderKey.isNotEmpty &&
        !nextSettings.trustedSenders.contains(senderKey)) {
      nextSettings = nextSettings.copyWith(
        trustedSenders: [...nextSettings.trustedSenders, senderKey],
      );
    }

    state = state.copyWith(messages: next, settings: nextSettings);
    await _persist();

    if (original!.folder != MailFolder.inbox) {
      final acc = _accountById(original!.accountId);
      if (acc != null && !acc.isDemo) {
        unawaited(_syncMoveToServerAndUpdate(acc, original!, MailFolder.inbox));
      }
    }
  }

  Future<void> removeTrustedSender(String email) async {
    final key = email.trim().toLowerCase();
    if (key.isEmpty) return;
    final filtered =
        state.settings.trustedSenders.where((e) => e != key).toList();
    state = state.copyWith(
      settings: state.settings.copyWith(trustedSenders: filtered),
    );
    await _persist();
  }

  /// Adds [email] to the permanent Safe Cleanup whitelist so future scans
  /// never propose messages from this sender for deletion.
  Future<void> addCleanupProtectedSender(String email) async {
    final key = email.trim().toLowerCase();
    if (key.isEmpty) return;
    if (state.settings.cleanupProtectedSenders.contains(key)) return;
    final isRu = state.settings.lang == 'ru';
    state = state.copyWith(
      settings: state.settings.copyWith(
        cleanupProtectedSenders: [...state.settings.cleanupProtectedSenders, key],
      ),
      statusMessage: isRu
          ? 'Отправитель «$key» добавлен в Белый щит'
          : 'Added "$key" to White Shield protection',
    );
    await _persist();
  }

  /// Removes [email] from the permanent Safe Cleanup whitelist.
  Future<void> removeCleanupProtectedSender(String email) async {
    final key = email.trim().toLowerCase();
    if (key.isEmpty) return;
    final filtered = state.settings.cleanupProtectedSenders
        .where((e) => e != key)
        .toList();
    state = state.copyWith(
      settings: state.settings.copyWith(cleanupProtectedSenders: filtered),
    );
    await _persist();
  }

  /// Restores messages back to their previous [MailFolder]s after cleanup.
  Future<int> bulkRestoreFolders(Map<String, MailFolder> folderByMessageId) async {
    if (folderByMessageId.isEmpty) return 0;
    final grouped = <MailFolder, Set<String>>{};
    for (final entry in folderByMessageId.entries) {
      grouped.putIfAbsent(entry.value, () => <String>{}).add(entry.key);
    }
    var restored = 0;
    for (final entry in grouped.entries) {
      restored += await bulkMoveToFolder(entry.value, entry.key);
    }
    if (restored > 0) {
      final isRu = state.settings.lang == 'ru';
      state = state.copyWith(
        statusMessage: isRu
            ? 'Восстановлено писем: $restored'
            : 'Restored $restored messages',
      );
    }
    return restored;
  }

  Future<void> _syncMoveToServerAndUpdate(
    MailAccount acc,
    MailMessage original,
    MailFolder targetFolder,
  ) async {
    try {
      final moved = await mailEngine.syncMoveToFolder(acc, original, targetFolder);
      if (moved != null && !_disposed) {
        final patched = state.messages.map((m) {
          if (m.id == original.id) {
            return m.copyWith(
              remoteFolder: moved.remoteFolder,
              remoteUid: moved.remoteUid,
            );
          }
          return m;
        }).toList();
        state = state.copyWith(messages: patched);
        unawaited(_persist());
      }
    } catch (e) {
      if (!_disposed) {
        final isRu = state.settings.lang == 'ru';
        state = state.copyWith(
          errorMessage: isRu
              ? 'Не удалось синхронизировать перемещение на сервере (${acc.name}): $e'
              : 'Failed to sync folder move on server (${acc.name}): $e',
        );
      }
    }
  }

  /// Moves a message to Trash (also on IMAP server), or permanently deletes it
  /// (local + IMAP EXPUNGE) if already in Trash or Spam.
  Future<({MailFolder previousFolder, bool permanent})?> deleteMessage(
    String messageId,
  ) async {
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx < 0) return null;
    final target = state.messages[idx];
    final previousFolder = target.folder;

    if (target.folder == MailFolder.trash || target.folder == MailFolder.spam) {
      final next = state.messages.where((m) => m.id != messageId).toList();
      state = state.copyWith(messages: next);
      await _persist();
      final acc = _accountById(target.accountId);
      if (acc != null && !acc.isDemo) {
        unawaited(_syncPermanentDeleteServer(acc, target));
      }
      return (previousFolder: previousFolder, permanent: true);
    }

    await moveToFolder(messageId, MailFolder.trash);
    return (previousFolder: previousFolder, permanent: false);
  }

  Map<String, List<MailMessage>> _groupMessagesByAccount(
    Iterable<MailMessage> messages,
  ) {
    final byAccount = <String, List<MailMessage>>{};
    for (final m in messages) {
      byAccount.putIfAbsent(m.accountId, () => []).add(m);
    }
    return byAccount;
  }

  /// Marks a batch of messages read or unread in one state update and
  /// syncs flags over a single serialized IMAP connection per account.
  Future<int> bulkSetReadMessages(Set<String> ids, bool isRead) async {
    if (ids.isEmpty) return 0;
    final changed = <MailMessage>[];
    final next = state.messages.map((m) {
      if (ids.contains(m.id) && m.isRead != isRead) {
        final upd = m.copyWith(isRead: isRead);
        changed.add(upd);
        return upd;
      }
      return m;
    }).toList();
    if (changed.isEmpty) return 0;
    final isRu = state.settings.lang == 'ru';
    state = state.copyWith(
      messages: next,
      statusMessage: isRu
          ? 'Обновлено писем: ${changed.length}'
          : 'Updated ${changed.length} messages',
    );
    await _persist();
    for (final entry in _groupMessagesByAccount(changed).entries) {
      final acc = _accountById(entry.key);
      if (acc != null && !acc.isDemo) {
        unawaited(mailEngine.syncFlagsBatch(acc, entry.value, isRead: isRead));
      }
    }
    return changed.length;
  }

  /// Stars or unstars a batch of messages in one state update and
  /// syncs flags over a single serialized IMAP connection per account.
  Future<int> bulkSetStarMessages(Set<String> ids, bool isStarred) async {
    if (ids.isEmpty) return 0;
    final changed = <MailMessage>[];
    final next = state.messages.map((m) {
      if (ids.contains(m.id) && m.isStarred != isStarred) {
        final upd = m.copyWith(isStarred: isStarred);
        changed.add(upd);
        return upd;
      }
      return m;
    }).toList();
    if (changed.isEmpty) return 0;
    final isRu = state.settings.lang == 'ru';
    state = state.copyWith(
      messages: next,
      statusMessage: isRu
          ? 'Обновлено писем: ${changed.length}'
          : 'Updated ${changed.length} messages',
    );
    await _persist();
    for (final entry in _groupMessagesByAccount(changed).entries) {
      final acc = _accountById(entry.key);
      if (acc != null && !acc.isDemo) {
        unawaited(
          mailEngine.syncFlagsBatch(acc, entry.value, isStarred: isStarred),
        );
      }
    }
    return changed.length;
  }

  /// Moves a batch of messages to [folder] (Trash / Archive / Spam / Inbox)
  /// over a single serialized IMAP connection per account.
  Future<int> bulkMoveToFolder(Set<String> ids, MailFolder folder) async {
    if (ids.isEmpty) return 0;
    final originals = <MailMessage>[];
    var trusted = List<String>.from(state.settings.trustedSenders);
    var trustedChanged = false;

    final next = state.messages.map((m) {
      if (ids.contains(m.id) && m.folder != folder) {
        originals.add(m);
        final senderKey = m.fromEmail.trim().toLowerCase();
        if (senderKey.isNotEmpty) {
          if (m.folder == MailFolder.spam && folder == MailFolder.inbox) {
            if (!trusted.contains(senderKey)) {
              trusted.add(senderKey);
              trustedChanged = true;
            }
          } else if (folder == MailFolder.spam &&
              trusted.contains(senderKey)) {
            trusted = trusted.where((e) => e != senderKey).toList();
            trustedChanged = true;
          }
        }
        return m.copyWith(
          folder: folder,
          clearSnooze: folder != MailFolder.snoozed,
        );
      }
      return m;
    }).toList();
    if (originals.isEmpty) return 0;
    final isTrashOrSpamDest =
        folder == MailFolder.trash || folder == MailFolder.spam;
    final folderDeltas = <String, ({int totalDelta, int unreadDelta})>{};
    for (final m in originals) {
      final wasTrashOrSpam =
          m.folder == MailFolder.trash || m.folder == MailFolder.spam;
      final dir = !wasTrashOrSpam && isTrashOrSpamDest
          ? -1
          : (wasTrashOrSpam && !isTrashOrSpamDest ? 1 : 0);
      if (dir == 0) continue;
      final paths = <String>{
        ...m.serverLabels,
        if (m.folder == MailFolder.custom && m.remoteFolder.isNotEmpty)
          m.remoteFolder,
      };
      for (final path in paths) {
        final key = MailStoreState.customFolderKey(m.accountId, path);
        final prev = folderDeltas[key] ?? (totalDelta: 0, unreadDelta: 0);
        folderDeltas[key] = (
          totalDelta: prev.totalDelta + dir,
          unreadDelta: prev.unreadDelta + (m.isRead ? 0 : dir),
        );
      }
    }

    final isRu = state.settings.lang == 'ru';
    state = state.copyWith(
      accounts: _adjustCustomFolderCounts(state.accounts, folderDeltas),
      messages: next,
      settings: trustedChanged
          ? state.settings.copyWith(trustedSenders: trusted)
          : state.settings,
      statusMessage: isRu
          ? 'Перемещено писем: ${originals.length}'
          : 'Moved ${originals.length} messages',
    );
    await _persist();
    if (folder == MailFolder.trash ||
        folder == MailFolder.archive ||
        folder == MailFolder.spam ||
        folder == MailFolder.inbox) {
      for (final entry in _groupMessagesByAccount(originals).entries) {
        final acc = _accountById(entry.key);
        if (acc != null && !acc.isDemo) {
          unawaited(
            _syncMoveBatchToServerAndUpdate(acc, entry.value, folder),
          );
        }
      }
    }
    return originals.length;
  }

  Future<void> _syncMoveBatchToServerAndUpdate(
    MailAccount acc,
    List<MailMessage> originals,
    MailFolder targetFolder,
  ) async {
    if (originals.isEmpty) return;
    if (originals.length == 1) {
      await _syncMoveToServerAndUpdate(acc, originals.first, targetFolder);
      return;
    }
    try {
      final updates = await mailEngine.syncMoveBatchToFolder(
        acc,
        originals,
        targetFolder,
      );
      if (updates.isNotEmpty && !_disposed) {
        final byId = {for (final u in updates) u.messageId: u};
        final patched = state.messages.map((m) {
          final upd = byId[m.id];
          if (upd == null) return m;
          return m.copyWith(
            remoteFolder: upd.remoteFolder,
            remoteUid: upd.remoteUid,
          );
        }).toList();
        state = state.copyWith(messages: patched);
        unawaited(_persist());
      }
    } catch (e) {
      if (!_disposed) {
        final isRu = state.settings.lang == 'ru';
        state = state.copyWith(
          errorMessage: isRu
              ? 'Не удалось синхронизировать перемещение на сервере (${acc.name}): $e'
              : 'Failed to sync folder move on server (${acc.name}): $e',
        );
      }
    }
  }

  /// Deletes a batch of messages (to Trash, or permanently if already in Trash/Spam)
  /// over a single serialized IMAP connection per account.
  Future<int> bulkDeleteMessages(Set<String> ids) async {
    if (ids.isEmpty) return 0;
    final targets = state.messages.where((m) => ids.contains(m.id)).toList();
    if (targets.isEmpty) return 0;

    final permIds = <String>{};
    final toTrashIds = <String>{};
    for (final m in targets) {
      if (m.folder == MailFolder.trash || m.folder == MailFolder.spam) {
        permIds.add(m.id);
      } else {
        toTrashIds.add(m.id);
      }
    }

    var count = 0;
    if (permIds.isNotEmpty) {
      final permTargets =
          state.messages.where((m) => permIds.contains(m.id)).toList();
      state = state.copyWith(
        messages:
            state.messages.where((m) => !permIds.contains(m.id)).toList(),
      );
      await _persist();
      count += permTargets.length;
      for (final entry in _groupMessagesByAccount(permTargets).entries) {
        final acc = _accountById(entry.key);
        if (acc != null && !acc.isDemo) {
          unawaited(_syncPermanentDeleteBatchServer(acc, entry.value));
        }
      }
    }
    if (toTrashIds.isNotEmpty) {
      count += await bulkMoveToFolder(toTrashIds, MailFolder.trash);
    }
    final isRu = state.settings.lang == 'ru';
    state = state.copyWith(
      statusMessage: isRu
          ? 'Удалено писем: $count'
          : 'Deleted $count messages',
    );
    return count;
  }

  Future<void> _syncPermanentDeleteServer(
    MailAccount acc,
    MailMessage target,
  ) async {
    try {
      await mailEngine.syncPermanentDelete(acc, target);
    } catch (e) {
      if (!_disposed) {
        final isRu = state.settings.lang == 'ru';
        state = state.copyWith(
          errorMessage: isRu
              ? 'Не удалось окончательно удалить письмо на сервере (${acc.name}): $e'
              : 'Failed to permanently delete on server (${acc.name}): $e',
        );
      }
    }
  }

  Future<void> _syncPermanentDeleteBatchServer(
    MailAccount acc,
    List<MailMessage> targets,
  ) async {
    if (targets.isEmpty) return;
    if (targets.length == 1) {
      await _syncPermanentDeleteServer(acc, targets.first);
      return;
    }
    try {
      await mailEngine.syncPermanentDeleteBatch(acc, targets);
    } catch (e) {
      if (!_disposed) {
        final isRu = state.settings.lang == 'ru';
        state = state.copyWith(
          errorMessage: isRu
              ? 'Не удалось окончательно удалить письма на сервере (${acc.name}): $e'
              : 'Failed to permanently delete messages on server (${acc.name}): $e',
        );
      }
    }
  }

  /// Permanently empties Trash or Spam both locally and on the IMAP server(s).
  Future<int> emptyFolder(
    MailFolder folder, {
    String? accountId,
  }) async {
    if (folder != MailFolder.trash && folder != MailFolder.spam) return 0;
    if (state.emptyingFolder) return 0;

    final isRu = state.settings.lang == 'ru';
    final localCount = state.messages
        .where((m) =>
            m.folder == folder &&
            (accountId == null || m.accountId == accountId))
        .length;

    final remaining = state.messages
        .where((m) => !(m.folder == folder &&
            (accountId == null || m.accountId == accountId)))
        .toList();

    state = state.copyWith(
      messages: remaining,
      emptyingFolder: true,
      clearError: true,
    );
    await _persist(immediate: true);

    final targets = state.accounts
        .where((a) =>
            !a.isDemo &&
            a.enabled &&
            (accountId == null || a.id == accountId))
        .toList();

    var serverPurged = 0;
    final errors = <String>[];
    for (final acc in targets) {
      try {
        serverPurged += await mailEngine.emptyRemoteFolder(acc, folder);
      } catch (e) {
        errors.add('${acc.name}: $e');
      }
    }

    if (!_disposed) {
      final folderTitleRu = folder == MailFolder.trash ? 'Корзина' : 'Спам';
      final folderTitleEn = folder == MailFolder.trash ? 'Trash' : 'Spam';
      final totalPurged = serverPurged > localCount ? serverPurged : localCount;
      state = state.copyWith(
        emptyingFolder: false,
        statusMessage: errors.isEmpty
            ? (isRu
                ? '$folderTitleRu очищена локально и на сервере (удалено: $totalPurged)'
                : '$folderTitleEn emptied locally and on server ($totalPurged deleted)')
            : null,
        errorMessage: errors.isNotEmpty
            ? (isRu
                ? 'Ошибка очистки на сервере: ${errors.join("; ")}'
                : 'Server empty error: ${errors.join("; ")}')
            : null,
      );
    }
    return serverPurged > localCount ? serverPurged : localCount;
  }

  Future<void> snoozeMessage(String messageId, DateTime wakeAt) async {
    final next = state.messages
        .map((m) => m.id == messageId
            ? m.copyWith(
                folder: MailFolder.snoozed,
                snoozedUntilMs: wakeAt.millisecondsSinceEpoch,
              )
            : m)
        .toList();
    state = state.copyWith(messages: next);
    await _persist();
  }

  Future<void> allowRemoteImagesForMessage(String messageId) async {
    final next = state.messages
        .map((m) =>
            m.id == messageId ? m.copyWith(remoteImagesAllowed: true) : m)
        .toList();
    state = state.copyWith(messages: next);
    await _persist();
  }

  void _wakeExpiredSnoozed() {
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    final next = state.messages.map((m) {
      if (m.folder == MailFolder.snoozed &&
          m.snoozedUntilMs != null &&
          m.snoozedUntilMs! <= now) {
        changed = true;
        return m.copyWith(
          folder: MailFolder.inbox,
          clearSnooze: true,
          isRead: false,
          receivedAtMs: now,
        );
      }
      return m;
    }).toList();
    if (changed) {
      state = state.copyWith(messages: next);
      unawaited(_persist());
    }
  }

  /// Schedules email sending with Undo Send grace period (5–30s).
  void scheduleSend(ComposeDraft draft) {
    _undoSendTimer?.cancel();
    final delaySecs = state.settings.undoSendSeconds.clamp(0, 30);
    if (delaySecs == 0) {
      unawaited(_executeSend(draft));
      return;
    }

    final pending = PendingSend(
      id: _uuid.v4(),
      draft: draft,
      sendAtMs: DateTime.now().millisecondsSinceEpoch + delaySecs * 1000,
    );
    state = state.copyWith(pendingSend: pending, clearError: true);
    _undoSendTimer = Timer(Duration(seconds: delaySecs), () {
      if (state.pendingSend?.id == pending.id) {
        state = state.copyWith(clearPendingSend: true);
        unawaited(_executeSend(draft));
      }
    });
  }

  ComposeDraft? cancelPendingSend() {
    _undoSendTimer?.cancel();
    final draft = state.pendingSend?.draft;
    state = state.copyWith(clearPendingSend: true);
    return draft;
  }

  Future<void> _executeSend(ComposeDraft draft) async {
    final acc = _accountById(draft.accountId);
    if (acc == null) return;
    final isRu = state.settings.lang == 'ru';
    try {
      final updatedAcc = await mailEngine.sendMessage(acc, draft);
      final sentMsg = MailMessage(
        id: _uuid.v4(),
        accountId: acc.id,
        threadId: draft.threadId ?? 'thr-${_uuid.v4()}',
        folder: MailFolder.sent,
        fromName: acc.name,
        fromEmail: acc.email,
        to: draft.to,
        cc: draft.cc,
        bcc: draft.bcc,
        subject: draft.subject,
        bodyText: draft.bodyText,
        snippet: HtmlEmailSanitizer.buildSnippet(draft.bodyText),
        receivedAtMs: DateTime.now().millisecondsSinceEpoch,
        isRead: true,
        attachments: draft.attachments,
      );
      state = state.copyWith(
        accounts: state.accounts
            .map((a) => a.id == updatedAcc.id ? updatedAcc : a)
            .toList(),
        messages: [sentMsg, ...state.messages],
        statusMessage: isRu
            ? 'Письмо отправлено (${draft.to.join(", ")})'
            : 'Email sent to ${draft.to.join(", ")}',
      );
      await _persist();
    } catch (e) {
      final explained = MailEngineService.explainError(
        e,
        providerId: acc.providerId,
        isRu: isRu,
      );
      state = state.copyWith(errorMessage: explained.message);
    }
  }

  /// Runs AI summarization on a specific message and saves it into state.
  Future<AiEmailAnalysis?> summarizeMessage(
    String messageId, {
    void Function(String partial)? onToken,
  }) async {
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx < 0) return null;
    final msg = state.messages[idx];
    final isRu = state.settings.lang == 'ru';
    String? llmError;

    final analysis = await aiService.summarizeMessage(
      msg,
      config: state.settings.aiConfig,
      isRu: isRu,
      onToken: onToken,
      onError: (err) => llmError = err,
    );
    // Cancelled because user moved to another email -> do not overwrite or error
    if (analysis == null) return null;

    final next = state.messages
        .map((m) => m.id == messageId ? m.copyWith(aiAnalysis: analysis) : m)
        .toList();
    state = state.copyWith(
      messages: next,
      errorMessage: llmError,
      clearError: llmError == null,
    );
    await _persist();
    return analysis;
  }

  /// Batch AI smart-sorts all inbox messages without clobbering concurrent changes.
  Future<int> smartSortInbox() async {
    final isRu = state.settings.lang == 'ru';
    final targets =
        state.messages.where((m) => m.folder == MailFolder.inbox).toList();
    final results = <String, AiEmailAnalysis>{};

    for (final m in targets) {
      final analysis = await aiService.summarizeMessage(
        m,
        config: state.settings.aiConfig,
        isRu: isRu,
        cancelPrevious: false,
      );
      if (analysis != null) {
        results[m.id] = analysis;
      }
    }

    if (results.isEmpty) return 0;
    final merged = state.messages.map((m) {
      final analysis = results[m.id];
      return analysis != null ? m.copyWith(aiAnalysis: analysis) : m;
    }).toList();

    state = state.copyWith(
      messages: merged,
      statusMessage: isRu
          ? 'ИИ отсортировал писем во Входящих: ${results.length}'
          : 'AI triaged ${results.length} inbox messages',
    );
    await _persist();
    return results.length;
  }

  Future<AiComposeActionResult> generateReplyDraft(
    MailMessage msg, {
    required AiReplyTone tone,
    String customInstruction = '',
    void Function(String partial)? onToken,
  }) async {
    final acc = _accountById(msg.accountId);
    return aiService.generateReplyDraft(
      msg,
      tone: tone,
      config: state.settings.aiConfig,
      isRu: state.settings.lang == 'ru',
      customInstruction: customInstruction,
      signature: acc?.signature ?? '',
      onToken: onToken,
    );
  }

  Future<AiComposeActionResult> transformDraft(
    String text, {
    required String action,
  }) {
    return aiService.transformDraftText(
      text,
      action: action,
      config: state.settings.aiConfig,
      isRu: state.settings.lang == 'ru',
    );
  }

  /// Downloads and verifies a local GGUF LLM model (Gemma 3 1B / Qwen 3 1.7B).
  Future<void> downloadLocalModel(LocalModelSpec spec) async {
    _modelCancelToken?.cancel();
    final token = CancelToken();
    _modelCancelToken = token;

    state = state.copyWith(
      modelDownload: ModelDownloadProgress(
        modelId: spec.id,
        stage: ModelDownloadStage.downloading,
        progress: 0.0,
        totalBytes: spec.sizeBytes,
      ),
      clearError: true,
    );

    try {
      await modelManager.downloadAndInstall(
        spec,
        cancelToken: token,
        onProgress: (p) {
          if (identical(_modelCancelToken, token)) {
            state = state.copyWith(modelDownload: p);
          }
        },
      );
      if (!identical(_modelCancelToken, token)) return;
      final installed = await modelManager.getInstalledModelIds();
      state = state.copyWith(
        installedModelIds: installed,
        settings: state.settings.copyWith(
          aiConfig: state.settings.aiConfig.copyWith(
            provider: AiProviderKind.localGguf,
            activeLocalModelId: spec.id,
          ),
        ),
        clearModelDownload: true,
        statusMessage: state.settings.lang == 'ru'
            ? 'Модель ${spec.name(true)} скачана и активирована (100% оффлайн)!'
            : 'Model ${spec.name(false)} installed & activated (100% offline)!',
      );
      await _persist();
    } catch (e) {
      if (!identical(_modelCancelToken, token)) return;
      if (e is DioException && e.type == DioExceptionType.cancel) {
        state = state.copyWith(clearModelDownload: true);
        return;
      }
      state = state.copyWith(
        modelDownload: ModelDownloadProgress(
          modelId: spec.id,
          stage: ModelDownloadStage.error,
          progress: 0.0,
          error: e.toString(),
        ),
        errorMessage: e.toString(),
      );
    }
  }

  void cancelModelDownload() {
    _modelCancelToken?.cancel();
    state = state.copyWith(clearModelDownload: true);
  }

  Future<void> deleteLocalModel(LocalModelSpec spec) async {
    await modelManager.deleteModel(spec);
    final installed = await modelManager.getInstalledModelIds();
    state = state.copyWith(installedModelIds: installed);
  }

  void clearBanner() {
    state = state.copyWith(clearStatus: true, clearError: true);
  }

  void clearStatusBanner() {
    if (state.statusMessage != null) {
      state = state.copyWith(clearStatus: true);
    }
  }

  MailAccount? _accountById(String id) {
    for (final a in state.accounts) {
      if (a.id == id) return a;
    }
    return null;
  }

  @override
  void dispose() {
    _disposed = true;
    _undoSendTimer?.cancel();
    _snoozeTimer?.cancel();
    _gpuProbeTimer?.cancel();
    _startupLabelsTimer?.cancel();
    _persistDebounceTimer?.cancel();
    _modelCancelToken?.cancel();
    super.dispose();
  }
}

final mailStoreProvider =
    StateNotifierProvider<MailStoreNotifier, MailStoreState>(
  (ref) => MailStoreNotifier(),
);
