import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:enough_mail/enough_mail.dart' hide MailAccount;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../data/oauth_app_config.dart';
import '../data/provider_presets.dart';
import '../models/mail_models.dart';
import 'html_sanitizer.dart';
import 'oauth2_service.dart';
import 'platform_bridge.dart';

class MailErrorDetails {
  final String message;
  final String? rawDetail;
  final bool needsAppPassword;
  final bool needsOAuthRelogin;

  const MailErrorDetails({
    required this.message,
    this.rawDetail,
    this.needsAppPassword = false,
    this.needsOAuthRelogin = false,
  });
}

class SyncResult {
  final MailAccount updatedAccount;
  final List<MailMessage> newMessages;
  final List<String> foldersChecked;
  final Map<String, Set<String>> labelMessageIds;

  const SyncResult({
    required this.updatedAccount,
    required this.newMessages,
    required this.foldersChecked,
    this.labelMessageIds = const {},
  });
}

class ConnectionTestResult {
  final List<String> folders;
  final int latencyMs;

  const ConnectionTestResult({
    required this.folders,
    required this.latencyMs,
  });
}

class MailEngineService {
  static const int defaultLimitPerFolder = 150;
  static const int imapFetchBatchSize = 30;
  static const int imapUidBatchSize = 100;
  static const int maxAttachmentBytes = 15 * 1024 * 1024;
  static const _uuid = Uuid();

  final OAuth2Service _oauth2;
  final Map<String, Future<void>> _accountWriteQueue = {};

  MailEngineService({OAuth2Service? oauth2})
      : _oauth2 = oauth2 ?? OAuth2Service();

  /// Splits positive IMAP UIDs into deduplicated chunks of at most [batchSize].
  @visibleForTesting
  static List<List<int>> chunkUids(
    List<int> uids, {
    int batchSize = imapUidBatchSize,
  }) {
    if (uids.isEmpty) return const [];
    final effectiveSize = batchSize <= 0 ? 1 : batchSize;
    final unique = <int>[];
    final seen = <int>{};
    for (final uid in uids) {
      if (uid > 0 && seen.add(uid)) {
        unique.add(uid);
      }
    }
    if (unique.isEmpty) return const [];
    final chunks = <List<int>>[];
    for (var i = 0; i < unique.length; i += effectiveSize) {
      final end = (i + effectiveSize).clamp(0, unique.length);
      chunks.add(unique.sublist(i, end));
    }
    return chunks;
  }

  /// Serializes IMAP write operations per account so bursts never exceed server
  /// simultaneous-connection limits (e.g. Gmail's ~15 concurrent connections).
  Future<T> _runSerialized<T>(
    String accountId,
    Future<T> Function() action,
  ) {
    final prev = _accountWriteQueue[accountId] ?? Future<void>.value();
    final resultFuture = prev.catchError((_) {}).then((_) => action());
    final tail = resultFuture.then<void>((_) {}, onError: (_) {});
    _accountWriteQueue[accountId] = tail;
    tail.whenComplete(() {
      if (identical(_accountWriteQueue[accountId], tail)) {
        _accountWriteQueue.remove(accountId);
      }
    });
    return resultFuture;
  }

  /// Normalizes RFC Message-ID headers for cross-folder/label matching.
  static String normalizeMessageId(String raw) => raw.trim().toLowerCase();

  /// Sanitizes untrusted MIME attachment filenames to prevent UNC / path injection.
  static String sanitizeAttachmentFilename(String? raw) {
    final candidate = (raw ?? '').trim();
    if (candidate.isEmpty) return 'attachment.bin';
    // Extract final path segment across both / and \
    final seg = candidate.split(RegExp(r'[/\\]+')).last;
    var safe = seg
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'^\.+'), '')
        .trim();
    if (safe.isEmpty) safe = 'attachment.bin';
    if (safe.length > 120) {
      safe = safe.substring(0, 120);
    }
    return safe;
  }

  /// Strips spaces, NBSP, and zero-width characters often copied with App Passwords.
  static String normalizeAppPassword(String raw, String providerId) {
    final cleaned = raw
        .replaceAll(RegExp(r'[\u200B-\u200D\uFEFF]'), '')
        .replaceAll('\u00A0', ' ')
        .trim();
    if (providerId == 'gmail' ||
        providerId == 'yandex' ||
        providerId == 'mailru' ||
        providerId == 'outlook') {
      final compact = cleaned.replaceAll(RegExp(r'\s+'), '');
      if (compact.length >= 12 &&
          RegExp(r'^[A-Za-z0-9\-_]+$').hasMatch(compact)) {
        return compact;
      }
    }
    return cleaned;
  }

  /// Translates raw IMAP/SMTP protocol errors into friendly, actionable RU/EN guidance.
  static MailErrorDetails explainError(
    Object error, {
    required String providerId,
    required bool isRu,
  }) {
    final raw = error.toString().replaceFirst('Exception: ', '').trim();
    final shortRaw = raw.length > 180 ? '${raw.substring(0, 179)}…' : raw;
    final lower = raw.toLowerCase();

    if (lower.contains('application-specific password') ||
        lower.contains('185833') ||
        lower.contains('app-specific password')) {
      return MailErrorDetails(
        needsAppPassword: true,
        rawDetail: shortRaw,
        message: isRu
            ? 'Провайдер отклонил обычный пароль от аккаунта — для IMAP требуется специальный «Пароль приложения» (16 символов, создаётся при включённой 2FA) либо вход через OAuth2. Нажмите кнопку ниже.'
            : 'The provider rejected your regular account password — IMAP requires a 16-char App Password (with 2FA enabled) or OAuth2 sign-in. Tap below.',
      );
    }

    if (lower.contains('imap') &&
        (lower.contains('disabled') || lower.contains('not enabled'))) {
      return MailErrorDetails(
        needsAppPassword: true,
        rawDetail: shortRaw,
        message: isRu
            ? 'Доступ по протоколу IMAP выключен в настройках вашего почтового ящика. Включите IMAP в веб-версии почты (Яндекс / Gmail / Mail.ru) и повторите попытку.'
            : 'IMAP access is disabled in your mailbox settings. Enable IMAP in your provider webmail settings and try again.',
      );
    }

    if (lower.contains('socketexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('timed out') ||
        lower.contains('timeout') ||
        lower.contains('no route to host') ||
        lower.contains('network is unreachable') ||
        lower.contains('connection refused') ||
        lower.contains('connection reset')) {
      return MailErrorDetails(
        rawDetail: shortRaw,
        message: isRu
            ? 'Не удалось подключиться к почтовому серверу (проверьте интернет, VPN, адрес хоста и порт).'
            : 'Could not reach the mail server (check internet/VPN, hostname, and port).',
      );
    }

    if (lower.contains('xoauth2') ||
        lower.contains('invalid_grant') ||
        lower.contains('token expired') ||
        lower.contains('oauth2 access token is missing') ||
        lower.contains('token exchange failed')) {
      return MailErrorDetails(
        needsOAuthRelogin: true,
        rawDetail: shortRaw,
        message: isRu
            ? 'Срок действия OAuth2-токена истёк или доступ был отозван. Выполните повторный вход через браузер (OAuth2).'
            : 'OAuth2 token expired or was revoked. Please sign in again via browser (OAuth2).',
      );
    }

    if (lower.contains('password is empty') ||
        lower.contains('missing password') ||
        lower.contains('could not be decrypted')) {
      return MailErrorDetails(
        needsAppPassword: providerId == 'gmail' ||
            providerId == 'yandex' ||
            providerId == 'mailru' ||
            providerId == 'icloud',
        rawDetail: shortRaw,
        message: isRu
            ? 'Не удалось расшифровать пароль ящика или пароль пуст. Введите пароль приложения заново в настройках.'
            : 'Mailbox password is missing or could not be decrypted. Please re-enter your App Password in settings.',
      );
    }

    if (lower.contains('authentication failed') ||
        lower.contains('invalid credentials') ||
        lower.contains('bad credentials') ||
        lower.contains('login failed') ||
        lower.contains('[authenticationfailed]') ||
        lower.contains('auth')) {
      return MailErrorDetails(
        needsAppPassword: providerId == 'gmail' ||
            providerId == 'yandex' ||
            providerId == 'mailru' ||
            providerId == 'icloud',
        rawDetail: shortRaw,
        message: isRu
            ? 'Сервер отклонил логин или пароль. Для Gmail, Яндекс, Mail.ru и iCloud нужен именно «Пароль приложения» (а в Яндекс Почте и Gmail также должен быть включён доступ по IMAP).'
            : 'Server rejected login or password. Gmail, Yandex, Mail.ru, and iCloud require an App Password (and IMAP enabled in webmail settings).',
      );
    }

    return MailErrorDetails(message: shortRaw);
  }

  @visibleForTesting
  Future<({MailAccount account, String secret, bool isOAuth})>
      resolveCredentialsForTest(
    MailAccount account, {
    bool forceOAuthRefresh = false,
  }) async {
    final res = await _resolveCredentials(
      account,
      forceOAuthRefresh: forceOAuthRefresh,
    );
    return (account: res.account, secret: res.secret, isOAuth: res.isOAuth);
  }

  /// Ensures account has a valid secret (password or fresh OAuth2 access token).
  Future<({MailAccount account, String secret, bool isOAuth, bool hasRefresh})>
      _resolveCredentials(
    MailAccount account, {
    bool forceOAuthRefresh = false,
  }) async {
    if (account.authMethod == AuthMethod.oauth2) {
      var accessToken =
          await PlatformBridge.unprotectSecret(account.encryptedAccessToken);
      final refreshToken =
          await PlatformBridge.unprotectSecret(account.encryptedRefreshToken);
      final clientSecret = await PlatformBridge.unprotectSecret(
        account.encryptedOauthClientSecret,
      );

      final now = DateTime.now().millisecondsSinceEpoch;
      final expired = account.tokenExpiresAtMs > 0 &&
          now >= (account.tokenExpiresAtMs - 120 * 1000);

      if ((forceOAuthRefresh || accessToken.isEmpty || expired) &&
          refreshToken.isNotEmpty) {
        final preset = findProviderById(account.providerId);
        final builtIn = OAuthAppConfig.getCachedEntry(account.providerId);
        final brokerUrl = builtIn?.brokerUrl ??
            (OAuthAppConfig.defaultBrokerUrl.isNotEmpty
                ? OAuthAppConfig.defaultBrokerUrl
                : null);

        OAuth2TokenBundle? refreshed;
        if (brokerUrl != null && brokerUrl.isNotEmpty) {
          refreshed = await _oauth2.refreshViaBroker(
            brokerUrl: brokerUrl,
            providerId: account.providerId,
            refreshToken: refreshToken,
          );
        } else if (preset.oauth2 != null && account.oauthClientId.isNotEmpty) {
          refreshed = await _oauth2.refreshAccessToken(
            spec: preset.oauth2!,
            clientId: account.oauthClientId,
            refreshToken: refreshToken,
            clientSecret: clientSecret,
          );
        }

        if (refreshed != null) {
          accessToken = refreshed.accessToken;
          final encAccess =
              await PlatformBridge.protectSecret(refreshed.accessToken);
          final encRefresh =
              await PlatformBridge.protectSecret(refreshed.refreshToken);
          account = account.copyWith(
            encryptedAccessToken: encAccess,
            encryptedRefreshToken: encRefresh,
            tokenExpiresAtMs: refreshed.expiresAtMs,
          );
        }
      }

      if (accessToken.isEmpty) {
        throw Exception('OAuth2 access token is missing or expired');
      }
      return (
        account: account,
        secret: accessToken,
        isOAuth: true,
        hasRefresh: refreshToken.isNotEmpty,
      );
    }

    final rawPass =
        await PlatformBridge.unprotectSecret(account.encryptedPassword);
    final pass = normalizeAppPassword(rawPass, account.providerId);
    if (pass.isEmpty) {
      throw Exception(
        'Authentication failed: password is empty or could not be decrypted',
      );
    }
    return (account: account, secret: pass, isOAuth: false, hasRefresh: false);
  }

  Future<void> _closeImapSafely(ImapClient client) async {
    try {
      await client.logout().timeout(const Duration(seconds: 3));
    } catch (_) {}
    try {
      await client.disconnect();
    } catch (_) {}
  }

  Future<ImapClient> _openImap({
    required String host,
    required int port,
    required bool useSsl,
    required String username,
    required String secret,
    required bool isOAuth,
  }) async {
    final client = ImapClient(
      isLogEnabled: false,
      defaultWriteTimeout: const Duration(seconds: 15),
      defaultResponseTimeout: const Duration(seconds: 25),
    );
    await client.connectToServer(
      host.trim(),
      port,
      isSecure: useSsl,
      timeout: const Duration(seconds: 20),
    );
    try {
      if (!useSsl) {
        await client.startTls().timeout(const Duration(seconds: 20));
      }
      if (isOAuth) {
        await client
            .authenticateWithOAuth2(username.trim(), secret)
            .timeout(const Duration(seconds: 25));
      } else {
        await client
            .login(username.trim(), secret)
            .timeout(const Duration(seconds: 25));
      }
      return client;
    } catch (_) {
      await _closeImapSafely(client);
      rethrow;
    }
  }

  static bool _isAuthError(Object error) {
    final lower = error.toString().toLowerCase();
    return lower.contains('xoauth2') ||
        lower.contains('authentication failed') ||
        lower.contains('invalid credentials') ||
        lower.contains('bad credentials') ||
        lower.contains('[authenticationfailed]') ||
        lower.contains('unauthorized');
  }

  static bool _isConnectionFatalError(Object error) {
    if (error is TimeoutException ||
        error is SocketException ||
        error is TlsException ||
        error is HttpException) {
      return true;
    }
    final lower = error.toString().toLowerCase();
    return lower.contains('socket') ||
        lower.contains('not connected') ||
        lower.contains('connection closed') ||
        lower.contains('broken pipe') ||
        lower.contains('timed out') ||
        lower.contains('timeout');
  }

  Future<({MailAccount account, ImapClient client})> _openImapForAccount(
    MailAccount account,
  ) async {
    final resolved = await _resolveCredentials(account);
    try {
      final client = await _openImap(
        host: resolved.account.imapHost,
        port: resolved.account.imapPort,
        useSsl: resolved.account.imapUseSsl,
        username: resolved.account.username,
        secret: resolved.secret,
        isOAuth: resolved.isOAuth,
      );
      return (account: resolved.account, client: client);
    } catch (e) {
      if (resolved.isOAuth && resolved.hasRefresh && _isAuthError(e)) {
        final refreshed = await _resolveCredentials(
          resolved.account,
          forceOAuthRefresh: true,
        );
        final client = await _openImap(
          host: refreshed.account.imapHost,
          port: refreshed.account.imapPort,
          useSsl: refreshed.account.imapUseSsl,
          username: refreshed.account.username,
          secret: refreshed.secret,
          isOAuth: true,
        );
        return (account: refreshed.account, client: client);
      }
      rethrow;
    }
  }

  Future<ConnectionTestResult> testConnection({
    required String host,
    required int port,
    required bool useSsl,
    required String username,
    required String secret,
    required bool isOAuth,
    required String providerId,
  }) async {
    final sw = Stopwatch()..start();
    final normalizedSecret =
        isOAuth ? secret.trim() : normalizeAppPassword(secret, providerId);
    final client = await _openImap(
      host: host,
      port: port,
      useSsl: useSsl,
      username: username,
      secret: normalizedSecret,
      isOAuth: isOAuth,
    );
    try {
      final mailboxes = await client.listMailboxes(recursive: true);
      final names = mailboxes
          .where((m) => !m.isNotSelectable)
          .map((m) => m.path)
          .take(25)
          .toList();
      sw.stop();
      return ConnectionTestResult(
        folders: names,
        latencyMs: sw.elapsedMilliseconds,
      );
    } finally {
      await _closeImapSafely(client);
    }
  }

  static MailFolder? classifyMailboxByFlags(Mailbox mb) {
    if (mb.isInbox) return MailFolder.inbox;
    if (mb.isSent) return MailFolder.sent;
    if (mb.isDrafts) return MailFolder.drafts;
    if (mb.isTrash) return MailFolder.trash;
    if (mb.isJunk) return MailFolder.spam;
    if (mb.isArchive || mb.flags.contains(MailboxFlag.all)) {
      return MailFolder.archive;
    }
    return null;
  }

  static bool isSystemOrInternalMailbox(Mailbox mb) {
    if (mb.isNotSelectable) return true;
    if (classifyMailboxByFlags(mb) != null) return true;
    if (mb.flags.contains(MailboxFlag.flagged) ||
        mb.flags.contains(MailboxFlag.all)) {
      return true;
    }
    final lower = mb.path.toLowerCase();
    if (lower == 'inbox' ||
        lower == '[gmail]' ||
        lower == '[google mail]' ||
        lower.startsWith('[gmail]/') ||
        lower.startsWith('[google mail]/')) {
      return true;
    }
    return false;
  }

  static MailFolder? classifyMailbox(Mailbox mb) {
    final byFlags = classifyMailboxByFlags(mb);
    if (byFlags != null) return byFlags;

    final lower = mb.path.toLowerCase();
    if (lower == 'inbox') return MailFolder.inbox;
    if (lower.contains('sent') || lower.contains('отправлен')) {
      return MailFolder.sent;
    }
    if (lower.contains('draft') || lower.contains('черновик')) {
      return MailFolder.drafts;
    }
    if (lower.contains('trash') ||
        lower.contains('deleted') ||
        lower.contains('корзин') ||
        lower.contains('удален') ||
        lower.contains('удалён')) {
      return MailFolder.trash;
    }
    if (lower.contains('spam') ||
        lower.contains('junk') ||
        lower.contains('спам')) {
      return MailFolder.spam;
    }
    if (lower.contains('archive') ||
        lower.contains('архив') ||
        lower.contains('all mail') ||
        lower.contains('вся почта')) {
      return MailFolder.archive;
    }
    return null;
  }

  /// Computes safe sequence-number batches from newest down to oldest.
  static List<(int start, int end)> buildChunkedRanges({
    required int totalExists,
    required int countToFetch,
    int batchSize = imapFetchBatchSize,
  }) {
    if (totalExists <= 0 || countToFetch <= 0) return const [];
    final safeBatch = batchSize.clamp(1, 100);
    final lowest = (totalExists - countToFetch + 1).clamp(1, totalExists);
    final ranges = <(int, int)>[];
    var cursorEnd = totalExists;
    while (cursorEnd >= lowest) {
      final cursorStart = (cursorEnd - safeBatch + 1).clamp(lowest, cursorEnd);
      ranges.add((cursorStart, cursorEnd));
      cursorEnd = cursorStart - 1;
    }
    return ranges;
  }

  Future<SyncResult> syncAccount(
    MailAccount account, {
    required Map<String, int> maxUidByFolder,
    Map<String, int> minUidByFolder = const {},
    Map<String, int> existingCountByFolder = const {},
    int limitPerFolder = defaultLimitPerFolder,
    void Function(List<MailCustomFolder> folders)? onCustomFoldersDiscovered,
    void Function(List<MailMessage> batch)? onMessagesBatch,
  }) async {
    if (account.isDemo) {
      return SyncResult(
        updatedAccount: account.copyWith(
          lastSyncAtMs: DateTime.now().millisecondsSinceEpoch,
          clearSyncError: true,
        ),
        newMessages: const [],
        foldersChecked: const ['INBOX (Demo)'],
      );
    }

    final opened = await _openImapForAccount(account);
    final activeAcc = opened.account;
    final client = opened.client;

    final collected = <MailMessage>[];
    final checked = <String>[];
    final discoveredCustomFolders = <MailCustomFolder>[];
    var labelMessageIds = const <String, Set<String>>{};

    try {
      final listed = await _listMailboxesWithStatus(client);
      final allMailboxes = listed.mailboxes;
      final selectedTargets = <(Mailbox, MailFolder)>[];
      final seenRoles = <MailFolder>{};
      final claimedPaths = <String>{};

      // Pass 1: Claim system folders with explicit IMAP Special-Use flags first
      for (final mb in allMailboxes) {
        if (mb.isNotSelectable) continue;
        final role = classifyMailboxByFlags(mb);
        if (role != null && !seenRoles.contains(role)) {
          seenRoles.add(role);
          claimedPaths.add(mb.path);
          selectedTargets.add((mb, role));
        }
      }

      // Pass 2: Claim remaining system roles by folder name heuristic
      for (final mb in allMailboxes) {
        if (mb.isNotSelectable || claimedPaths.contains(mb.path)) continue;
        final role = classifyMailbox(mb);
        if (role != null && !seenRoles.contains(role)) {
          seenRoles.add(role);
          claimedPaths.add(mb.path);
          selectedTargets.add((mb, role));
        }
      }

      // Sync INBOX first so primary mail always takes priority in deduplication
      int folderPriority(MailFolder f) => switch (f) {
            MailFolder.inbox => 0,
            MailFolder.sent => 1,
            _ => 2,
          };
      selectedTargets.sort(
        (a, b) => folderPriority(a.$2).compareTo(folderPriority(b.$2)),
      );

      if (!seenRoles.contains(MailFolder.inbox)) {
        final inbox = await client.selectInbox();
        claimedPaths.add(inbox.path);
        selectedTargets.insert(0, (inbox, MailFolder.inbox));
      }

      final appDir = await PlatformBridge.resolveAppDataDir();
      final accFolder = PlatformBridge.sanitizeFolderSegment(
        account.email,
        fallback: account.id,
      );
      final attDir = Directory(p.join(appDir.path, 'attachments', accFolder));
      if (!await attDir.exists()) {
        await attDir.create(recursive: true);
      }

      final prevByPath = {for (final cf in account.customFolders) cf.path: cf};
      var customFoldersDiscovered = false;
      Future<void> discoverCustomFoldersNow() async {
        if (customFoldersDiscovered) return;
        customFoldersDiscovered = true;
        try {
          discoveredCustomFolders.addAll(
            await _discoverCustomFolders(
              client: client,
              allMailboxes: allMailboxes,
              claimedPaths: claimedPaths,
              prevByPath: prevByPath,
              statusAlreadyLoaded: listed.hasStatus,
            ),
          );
          onCustomFoldersDiscovered?.call(
            List<MailCustomFolder>.unmodifiable(discoveredCustomFolders),
          );
        } catch (_) {
          // Best-effort label discovery should never block folder sync
        }
      }

      // If LIST-STATUS already populated counts, publish custom folders immediately
      // with zero extra IMAP round-trips. Otherwise sync INBOX first so mail appears
      // immediately before sequential STATUS probes run.
      if (listed.hasStatus) {
        await discoverCustomFoldersNow();
      }

      final targetLimit = limitPerFolder.clamp(20, 2000);
      var nonEmptyFoldersAttempted = 0;
      var foldersSucceeded = 0;
      Object? lastFolderError;

      for (final (mb, role) in selectedTargets) {
        if (!client.isConnected) break;
        try {
          final selected = await client.selectMailbox(mb);
          checked.add(selected.path);
          if (selected.messagesExists <= 0) {
            foldersSucceeded++;
            if (role == MailFolder.inbox && !customFoldersDiscovered) {
              await discoverCustomFoldersNow();
            }
            continue;
          }

          nonEmptyFoldersAttempted++;
          final folderMessages = await _syncSelectedMailbox(
            client: client,
            selected: selected,
            accountId: activeAcc.id,
            role: role,
            lastUid: maxUidByFolder[selected.path] ?? 0,
            minUid: minUidByFolder[selected.path] ?? 0,
            existingCount: existingCountByFolder[selected.path] ?? 0,
            targetLimit: targetLimit,
            userDataDir: appDir,
            attachmentsDir: attDir,
            onBatchSynced: onMessagesBatch,
          );
          collected.addAll(folderMessages);
          foldersSucceeded++;
          if (role == MailFolder.inbox && !customFoldersDiscovered) {
            await discoverCustomFoldersNow();
          }
        } catch (e) {
          lastFolderError ??= e;
          if (!client.isConnected || _isConnectionFatalError(e)) {
            break;
          }
          // Continue syncing remaining folders even if one folder fails
        }
      }

      if (!customFoldersDiscovered && client.isConnected) {
        await discoverCustomFoldersNow();
      }

      if (collected.isEmpty &&
          nonEmptyFoldersAttempted > 0 &&
          foldersSucceeded == 0 &&
          lastFolderError != null) {
        throw lastFolderError;
      }

      if (discoveredCustomFolders.isNotEmpty && client.isConnected) {
        labelMessageIds = await _fetchCustomFolderMessageIds(
          client: client,
          allMailboxes: allMailboxes,
          customFolders: discoveredCustomFolders,
        );
      }
    } finally {
      await _closeImapSafely(client);
    }

    return SyncResult(
      updatedAccount: activeAcc.copyWith(
        lastSyncAtMs: DateTime.now().millisecondsSinceEpoch,
        clearSyncError: true,
        customFolders: discoveredCustomFolders,
      ),
      newMessages: collected,
      foldersChecked: checked,
      labelMessageIds: labelMessageIds,
    );
  }

  Future<List<MailMessage>> _syncSelectedMailbox({
    required ImapClient client,
    required Mailbox selected,
    required String accountId,
    required MailFolder role,
    required int lastUid,
    required int minUid,
    required int existingCount,
    required int targetLimit,
    required Directory userDataDir,
    required Directory attachmentsDir,
    List<String> serverLabels = const [],
    void Function(List<MailMessage> batch)? onBatchSynced,
  }) async {
    final out = <MailMessage>[];
    Object? fetchError;
    if (lastUid > 0) {
      // 1. Fetch newly arrived messages (UID > lastUid)
      try {
        final seqNew = MessageSequence.fromRangeToLast(lastUid + 1);
        final resNew = await client.uidFetchMessages(
          seqNew,
          '(UID FLAGS BODY.PEEK[])',
          responseTimeout: const Duration(seconds: 40),
        );
        final batchOut = <MailMessage>[];
        for (final mime in resNew.messages) {
          final uid = mime.uid ?? 0;
          if (uid <= lastUid) continue;
          try {
            final converted = await _convertMimeMessage(
              mime: mime,
              accountId: accountId,
              folder: role,
              remoteFolder: selected.path,
              userDataDir: userDataDir,
              attachmentsDir: attachmentsDir,
              serverLabels: serverLabels,
            );
            batchOut.add(converted);
          } catch (_) {
            // Never drop an entire batch because of one malformed MIME message
          }
        }
        if (batchOut.isNotEmpty) {
          out.addAll(batchOut);
          onBatchSynced?.call(batchOut);
        }
      } catch (e) {
        if (_isConnectionFatalError(e) || !client.isConnected) {
          fetchError ??= e;
        }
      }

      // 2. Backfill older messages up to targetLimit if deficit remains
      final deficit = targetLimit - existingCount;
      if (client.isConnected &&
          deficit > 0 &&
          minUid > 1 &&
          selected.messagesExists > existingCount) {
        try {
          final older = await _fetchOlderInSelectedMailbox(
            client: client,
            accountId: accountId,
            role: role,
            remoteFolder: selected.path,
            beforeUid: minUid,
            count: deficit,
            userDataDir: userDataDir,
            attachmentsDir: attachmentsDir,
            serverLabels: serverLabels,
          );
          if (older.isNotEmpty) {
            out.addAll(older);
            onBatchSynced?.call(older);
          }
        } catch (e) {
          fetchError ??= e;
        }
      }
    } else {
      // Initial folder sync in fast chunked batches (newest first)
      final inTest = Platform.environment.containsKey('FLUTTER_TEST');
      final batchSize = (!inTest && Platform.isAndroid) ? 15 : imapFetchBatchSize;
      final ranges = buildChunkedRanges(
        totalExists: selected.messagesExists,
        countToFetch: targetLimit,
        batchSize: batchSize,
      );

      Future<void> fetchRange(int start, int end, {bool allowSplit = true}) async {
        try {
          final seq = MessageSequence.fromRange(start, end);
          final res = await client.fetchMessages(
            seq,
            '(UID FLAGS BODY.PEEK[])',
            responseTimeout: const Duration(seconds: 40),
          );
          final batchOut = <MailMessage>[];
          for (final mime in res.messages) {
            try {
              final converted = await _convertMimeMessage(
                mime: mime,
                accountId: accountId,
                folder: role,
                remoteFolder: selected.path,
                userDataDir: userDataDir,
                attachmentsDir: attachmentsDir,
                serverLabels: serverLabels,
              );
              batchOut.add(converted);
            } catch (_) {
              // Isolate malformed MIME messages per message
            }
          }
          if (batchOut.isNotEmpty) {
            out.addAll(batchOut);
            onBatchSynced?.call(batchOut);
          }
        } catch (e) {
          fetchError ??= e;
          // If a multi-message batch timed out (e.g. heavy attachments on mobile),
          // split into smaller 5-message sub-chunks while connection is still alive.
          final span = end - start + 1;
          if (allowSplit &&
              span > 5 &&
              e is TimeoutException &&
              client.isConnected) {
            var subEnd = end;
            while (subEnd >= start && client.isConnected) {
              final subStart = (subEnd - 4).clamp(start, subEnd);
              await fetchRange(subStart, subEnd, allowSplit: false);
              subEnd = subStart - 1;
            }
            return;
          }
          if (!client.isConnected || _isConnectionFatalError(e)) {
            rethrow;
          }
        }
      }

      for (final (start, end) in ranges) {
        if (!client.isConnected) break;
        try {
          await fetchRange(start, end);
        } catch (e) {
          fetchError ??= e;
          break;
        }
      }
    }
    if (out.isEmpty && fetchError != null) {
      throw fetchError!;
    }
    return out;
  }

  /// On-demand sync for a single server-created custom label/folder.
  Future<SyncResult> syncCustomFolder(
    MailAccount account, {
    required MailCustomFolder customFolder,
    int maxUid = 0,
    int minUid = 0,
    int existingCount = 0,
    int limit = defaultLimitPerFolder,
  }) async {
    if (account.isDemo) {
      return SyncResult(
        updatedAccount: account,
        newMessages: const [],
        foldersChecked: const [],
      );
    }

    final opened = await _openImapForAccount(account);
    final activeAcc = opened.account;
    final client = opened.client;

    final collected = <MailMessage>[];
    final checked = <String>[];
    var freshTotal = customFolder.totalCount;
    var freshUnread = customFolder.unreadCount;

    try {
      Mailbox? target;
      final all = await client.listMailboxes(recursive: true);
      for (final mb in all) {
        if (mb.isNotSelectable) continue;
        if (mb.path == customFolder.path ||
            (customFolder.encodedPath.isNotEmpty &&
                mb.encodedPath == customFolder.encodedPath)) {
          try {
            final st = await client.statusMailbox(
              mb,
              const [StatusFlags.messages, StatusFlags.unseen],
            );
            freshTotal = st.messagesExists;
            freshUnread = st.messagesUnseen;
          } catch (_) {}
          target = await client.selectMailbox(mb);
          break;
        }
      }
      if (target == null) {
        try {
          target = await client.selectMailboxByPath(
            customFolder.encodedPath.isNotEmpty
                ? customFolder.encodedPath
                : customFolder.path,
          );
          freshTotal = target.messagesExists;
          freshUnread = target.messagesUnseen;
        } catch (_) {}
      }

      if (target != null) {
        checked.add(target.path);
        if (target.messagesExists > 0) {
          final appDir = await PlatformBridge.resolveAppDataDir();
          final accFolder = PlatformBridge.sanitizeFolderSegment(
            account.email,
            fallback: account.id,
          );
          final attDir =
              Directory(p.join(appDir.path, 'attachments', accFolder));
          if (!await attDir.exists()) {
            await attDir.create(recursive: true);
          }
          collected.addAll(
            await _syncSelectedMailbox(
              client: client,
              selected: target,
              accountId: activeAcc.id,
              role: MailFolder.custom,
              lastUid: maxUid,
              minUid: minUid,
              existingCount: existingCount,
              targetLimit: limit.clamp(20, 2000),
              userDataDir: appDir,
              attachmentsDir: attDir,
              serverLabels: [customFolder.path],
            ),
          );
        }
      }
    } finally {
      await _closeImapSafely(client);
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final updatedCustoms = activeAcc.customFolders.map((cf) {
      if (cf.path != customFolder.path) return cf;
      return cf.copyWith(
        totalCount: freshTotal,
        unreadCount: freshUnread,
        lastSyncAtMs: now,
      );
    }).toList();

    return SyncResult(
      updatedAccount: activeAcc.copyWith(customFolders: updatedCustoms),
      newMessages: collected,
      foldersChecked: checked,
    );
  }

  /// Explicitly loads the next [count] older messages (UID < [beforeUid]) for a folder.
  /// When [beforeUid] == 0, starts from the newest UID on the server.
  Future<SyncResult> loadOlderForFolder(
    MailAccount account, {
    required MailFolder folder,
    required String? preferredRemoteFolder,
    required int beforeUid,
    int count = 100,
  }) async {
    if (account.isDemo || beforeUid == 1 || beforeUid < 0) {
      return SyncResult(
        updatedAccount: account,
        newMessages: const [],
        foldersChecked: const [],
      );
    }

    final opened = await _openImapForAccount(account);
    final activeAcc = opened.account;
    final client = opened.client;

    final collected = <MailMessage>[];
    final checked = <String>[];
    try {
      Mailbox? target;
      final all = await client.listMailboxes(recursive: true);
      if (preferredRemoteFolder != null && preferredRemoteFolder.isNotEmpty) {
        for (final mb in all) {
          if (mb.isNotSelectable) continue;
          if (mb.path == preferredRemoteFolder ||
              mb.encodedPath == preferredRemoteFolder) {
            target = await client.selectMailbox(mb);
            break;
          }
        }
        if (target == null) {
          try {
            target = await client.selectMailboxByPath(preferredRemoteFolder);
          } catch (_) {}
        }
      }
      if (target == null && folder != MailFolder.custom) {
        for (final mb in all) {
          if (mb.isNotSelectable) continue;
          if (classifyMailboxByFlags(mb) == folder) {
            target = await client.selectMailbox(mb);
            break;
          }
        }
        if (target == null) {
          for (final mb in all) {
            if (mb.isNotSelectable) continue;
            if (classifyMailbox(mb) == folder) {
              target = await client.selectMailbox(mb);
              break;
            }
          }
        }
      }
      if (target != null) {
        checked.add(target.path);
        if (target.messagesExists > 0) {
          final appDir = await PlatformBridge.resolveAppDataDir();
          final accFolder = PlatformBridge.sanitizeFolderSegment(
            account.email,
            fallback: account.id,
          );
          final attDir =
              Directory(p.join(appDir.path, 'attachments', accFolder));
          if (!await attDir.exists()) {
            await attDir.create(recursive: true);
          }
          final labels = (folder == MailFolder.custom &&
                  preferredRemoteFolder != null &&
                  preferredRemoteFolder.isNotEmpty)
              ? <String>[preferredRemoteFolder]
              : const <String>[];
          collected.addAll(
            await _fetchOlderInSelectedMailbox(
              client: client,
              accountId: activeAcc.id,
              role: folder,
              remoteFolder: target.path,
              beforeUid: beforeUid,
              count: count,
              userDataDir: appDir,
              attachmentsDir: attDir,
              serverLabels: labels,
            ),
          );
        }
      }
    } finally {
      await _closeImapSafely(client);
    }

    return SyncResult(
      updatedAccount: activeAcc,
      newMessages: collected,
      foldersChecked: checked,
    );
  }

  Future<List<MailMessage>> _fetchOlderInSelectedMailbox({
    required ImapClient client,
    required String accountId,
    required MailFolder role,
    required String remoteFolder,
    required int beforeUid,
    required int count,
    required Directory userDataDir,
    required Directory attachmentsDir,
    List<String> serverLabels = const [],
  }) async {
    if (beforeUid == 1 || beforeUid < 0 || count <= 0) return const [];
    final searchRes = await client.uidSearchMessages(
      searchCriteria: beforeUid == 0 ? 'ALL' : 'UID 1:${beforeUid - 1}',
    );
    final matched = searchRes.matchingSequence;
    if (matched == null || matched.isEmpty) return const [];

    final allUids = matched.toList()..sort();
    final olderUids = beforeUid == 0
        ? allUids
        : allUids.where((u) => u < beforeUid).toList();
    if (olderUids.isEmpty) return const [];

    // Take newest `count` older UIDs first
    final sliceStart = (olderUids.length - count).clamp(0, olderUids.length);
    final targetUids = olderUids.sublist(sliceStart).reversed.toList();

    final out = <MailMessage>[];
    Object? chunkError;
    final inTest = Platform.environment.containsKey('FLUTTER_TEST');
    for (var i = 0; i < targetUids.length; i += imapFetchBatchSize) {
      final chunk = targetUids.sublist(
        i,
        (i + imapFetchBatchSize).clamp(0, targetUids.length),
      );
      var chunkFetched = false;
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final seq = MessageSequence.fromIds(chunk, isUid: true);
          final res = await client.uidFetchMessages(
            seq,
            '(UID FLAGS BODY.PEEK[])',
            responseTimeout: const Duration(seconds: 40),
          );
          for (final mime in res.messages) {
            out.add(
              await _convertMimeMessage(
                mime: mime,
                accountId: accountId,
                folder: role,
                remoteFolder: remoteFolder,
                userDataDir: userDataDir,
                attachmentsDir: attachmentsDir,
                serverLabels: serverLabels,
              ),
            );
          }
          chunkFetched = true;
          chunkError = null;
          break;
        } catch (e) {
          chunkError = e;
          if (attempt == 0 && !inTest) {
            await Future<void>.delayed(const Duration(milliseconds: 800));
          }
        }
      }
      if (!chunkFetched) {
        break;
      }
    }
    if (out.isEmpty && chunkError != null) {
      throw chunkError;
    }
    return out;
  }

  static const _ignoredAttachmentMimeTypes = <String>{
    'application/pgp-signature',
    'application/pkcs7-signature',
    'application/x-pkcs7-signature',
    'application/ms-tnef',
  };

  /// Extracts attachment, inline image, and headerless media MIME parts
  /// (common in IP camera alerts like Synology Surveillance Station).
  @visibleForTesting
  static List<
      ({
        MimePart part,
        String? filename,
        String mimeType,
        String? contentId,
        bool isInline,
      })> extractAttachmentParts(MimeMessage mime) {
    final collected = <({
      MimePart part,
      String? filename,
      String mimeType,
      String? contentId,
      bool isInline,
    })>[];
    final seenParts = <int>{};

    void considerPart(MimePart part, {bool? forceInline, String? hintName}) {
      final identity = identityHashCode(part);
      if (seenParts.contains(identity)) return;

      final mediaType = part.mediaType;
      if (mediaType.top == MediaToptype.multipart ||
          mediaType.top == MediaToptype.message) {
        return;
      }

      final mimeStr = mediaType.text.trim().toLowerCase();
      if (_ignoredAttachmentMimeTypes.contains(mimeStr)) return;

      final dispHeader = part.getHeaderContentDisposition();
      final disp = dispHeader?.disposition;
      final rawName =
          (part.decodeFileName() ?? hintName ?? '').replaceAll('\u0000', '').trim();
      final hasExplicitName = rawName.isNotEmpty;
      final isExplicitAttachment = disp == ContentDisposition.attachment;
      final isInline = forceInline ?? (disp == ContentDisposition.inline);

      final isPlainOrHtmlBody =
          mimeStr == 'text/plain' || mimeStr == 'text/html';
      if (isPlainOrHtmlBody && !isExplicitAttachment) {
        return;
      }

      final isMediaOrBinaryTop = mediaType.top == MediaToptype.image ||
          mediaType.top == MediaToptype.application ||
          mediaType.top == MediaToptype.audio ||
          mediaType.top == MediaToptype.video;

      if (!isMediaOrBinaryTop && !isExplicitAttachment && !hasExplicitName) {
        return;
      }

      final rawCid = part.getHeaderValue('content-id')?.trim();
      final cleanCid = (rawCid != null && rawCid.isNotEmpty)
          ? rawCid.replaceAll('<', '').replaceAll('>', '').trim()
          : null;

      seenParts.add(identity);
      collected.add((
        part: part,
        filename: hasExplicitName ? rawName : null,
        mimeType: mimeStr.isNotEmpty ? mimeStr : 'application/octet-stream',
        contentId: cleanCid,
        isInline: isInline,
      ));
    }

    for (final info
        in mime.findContentInfo(disposition: ContentDisposition.attachment)) {
      if (info.fetchId.isEmpty) continue;
      final part = mime.getPart(info.fetchId);
      if (part != null) {
        considerPart(part, forceInline: false, hintName: info.fileName);
      }
    }

    for (final info
        in mime.findContentInfo(disposition: ContentDisposition.inline)) {
      if (info.fetchId.isEmpty) continue;
      final part = mime.getPart(info.fetchId);
      if (part != null) {
        considerPart(part, forceInline: true, hintName: info.fileName);
      }
    }

    for (final part in mime.allPartsFlat) {
      considerPart(part);
    }

    return collected;
  }

  static String _fallbackAttachmentName(String mimeType, int index) {
    final lower = mimeType.toLowerCase();
    final ext = switch (lower) {
      'image/jpeg' || 'image/jpg' => 'jpg',
      'image/png' => 'png',
      'image/gif' => 'gif',
      'image/webp' => 'webp',
      'image/bmp' => 'bmp',
      'application/pdf' => 'pdf',
      'video/mp4' => 'mp4',
      _ => lower.contains('/') ? lower.split('/').last.replaceAll(RegExp(r'[^a-z0-9]'), '') : 'bin',
    };
    final safeExt = ext.isEmpty ? 'bin' : ext;
    final prefix = lower.startsWith('image/') ? 'photo' : 'attachment';
    return '${prefix}_$index.$safeExt';
  }

  static String _resolveInlineCidImages(
    String html,
    Map<String, String> cidDataUrls,
  ) {
    if (html.isEmpty || cidDataUrls.isEmpty) return html;
    return html.replaceAllMapped(
      RegExp(r'''(src\s*=\s*["']?)cid:([^"'\s>]+)''', caseSensitive: false),
      (m) {
        final rawCid = (m.group(2) ?? '').trim();
        final clean = rawCid.replaceAll('<', '').replaceAll('>', '').trim();
        final dataUrl = cidDataUrls[clean] ?? cidDataUrls[clean.toLowerCase()];
        if (dataUrl == null) return m.group(0)!;
        return '${m.group(1)}$dataUrl';
      },
    );
  }

  Future<MailMessage> _convertMimeMessage({
    required MimeMessage mime,
    required String accountId,
    required MailFolder folder,
    required String remoteFolder,
    required Directory userDataDir,
    required Directory attachmentsDir,
    List<String> serverLabels = const [],
  }) async {
    final fromList = mime.from ?? const [];
    final firstFrom = fromList.isNotEmpty ? fromList.first : null;
    final fromEmail = (firstFrom?.email ?? 'unknown@unknown').trim();
    final fromName = (firstFrom?.personalName ?? '').trim().isNotEmpty
        ? firstFrom!.personalName!.trim()
        : fromEmail;

    final toList = (mime.to ?? const [])
        .map((a) => a.email.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final ccList = (mime.cc ?? const [])
        .map((a) => a.email.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    final subject = (mime.decodeSubject() ?? '').trim().isNotEmpty
        ? mime.decodeSubject()!.trim()
        : '(No Subject)';
    var html = mime.decodeTextHtmlPart() ?? '';
    final plainRaw = mime.decodeTextPlainPart() ?? '';
    final bodyText = plainRaw.trim().isNotEmpty
        ? plainRaw.trim()
        : HtmlEmailSanitizer.htmlToPlainText(html);

    final msgIdHeader = mime.getHeaderValue('message-id') ?? '';
    final inReplyTo = mime.getHeaderValue('in-reply-to');
    final listUnsub = mime.getHeaderValue('list-unsubscribe');
    final receivedMs =
        (mime.decodeDate() ?? DateTime.now()).millisecondsSinceEpoch;

    final normalizedSubj = subject
        .replaceFirst(RegExp(r'^(re|fwd|fw|ответ|пересл):\s*', caseSensitive: false), '')
        .trim()
        .toLowerCase();
    final threadId = (inReplyTo != null && inReplyTo.trim().isNotEmpty)
        ? 'thr-${inReplyTo.hashCode.abs()}'
        : 'thr-${normalizedSubj.hashCode.abs()}';

    final savedAttachments = <MailAttachment>[];
    final cidDataUrls = <String, String>{};
    var fallbackIndex = 1;

    for (final entry in extractAttachmentParts(mime)) {
      final bytes = entry.part.decodeContentBinary();
      if (bytes == null || bytes.isEmpty || bytes.length > maxAttachmentBytes) {
        continue;
      }
      final hasExplicitName =
          entry.filename != null && entry.filename!.trim().isNotEmpty;
      // Skip tiny 1x1 tracking pixels without an explicit filename
      if (entry.isInline && !hasExplicitName && bytes.length < 512) {
        continue;
      }

      if (entry.isInline &&
          entry.contentId != null &&
          entry.mimeType.startsWith('image/') &&
          bytes.length <= 512 * 1024) {
        final dataUrl = 'data:${entry.mimeType};base64,${base64Encode(bytes)}';
        cidDataUrls[entry.contentId!] = dataUrl;
        cidDataUrls[entry.contentId!.toLowerCase()] = dataUrl;
      }

      final rawName = hasExplicitName
          ? entry.filename!
          : _fallbackAttachmentName(entry.mimeType, fallbackIndex++);
      final safeName = sanitizeAttachmentFilename(rawName);
      final attId = _uuid.v4();
      final dest = File(p.join(attachmentsDir.path, '${attId}_$safeName'));
      await dest.writeAsBytes(bytes, flush: true);
      final portableRelPath = p.relative(dest.path, from: userDataDir.path);
      savedAttachments.add(
        MailAttachment(
          id: attId,
          filename: safeName,
          mimeType: entry.mimeType,
          sizeBytes: bytes.length,
          localPath: portableRelPath,
          contentId: entry.contentId,
          isInline: entry.isInline,
        ),
      );
    }

    if (cidDataUrls.isNotEmpty) {
      html = _resolveInlineCidImages(html, cidDataUrls);
    }

    return MailMessage(
      id: _uuid.v4(),
      accountId: accountId,
      threadId: threadId,
      remoteFolder: remoteFolder,
      remoteUid: mime.uid ?? 0,
      messageIdHeader: msgIdHeader,
      inReplyTo: inReplyTo,
      folder: folder,
      fromName: fromName,
      fromEmail: fromEmail,
      to: toList,
      cc: ccList,
      subject: subject,
      bodyText: bodyText,
      bodyHtml: html,
      snippet: HtmlEmailSanitizer.buildSnippet(bodyText),
      receivedAtMs: receivedMs,
      isRead: mime.isSeen,
      isStarred: mime.isFlagged,
      listUnsubscribe: listUnsub,
      attachments: savedAttachments,
      serverLabels: serverLabels,
      attachmentsV2Checked: true,
    );
  }

  /// Uses IMAP LIST-STATUS when supported to fetch mailbox list and counts
  /// in a single round-trip, falling back to plain LIST otherwise.
  Future<({List<Mailbox> mailboxes, bool hasStatus})>
      _listMailboxesWithStatus(ImapClient client) async {
    if (client.serverInfo.supports('LIST-STATUS')) {
      try {
        final boxes = await client.listMailboxes(
          recursive: true,
          returnOptions: [
            ReturnOption.status(const ['MESSAGES', 'UNSEEN']),
          ],
        );
        return (mailboxes: boxes, hasStatus: true);
      } catch (_) {}
    }
    final boxes = await client.listMailboxes(recursive: true);
    return (mailboxes: boxes, hasStatus: false);
  }

  Future<List<MailCustomFolder>> _discoverCustomFolders({
    required ImapClient client,
    required List<Mailbox> allMailboxes,
    required Set<String> claimedPaths,
    required Map<String, MailCustomFolder> prevByPath,
    bool statusAlreadyLoaded = false,
  }) async {
    final discovered = <MailCustomFolder>[];
    for (final mb in allMailboxes) {
      if (claimedPaths.contains(mb.path) || isSystemOrInternalMailbox(mb)) {
        continue;
      }
      var total = mb.messagesExists;
      var unread = mb.messagesUnseen;
      if (!statusAlreadyLoaded) {
        try {
          final st = await client.statusMailbox(
            mb,
            const [StatusFlags.messages, StatusFlags.unseen],
          );
          total = st.messagesExists;
          unread = st.messagesUnseen;
        } catch (_) {
          final prev = prevByPath[mb.path];
          total = prev?.totalCount ?? 0;
          unread = prev?.unreadCount ?? 0;
        }
      }
      final prev = prevByPath[mb.path];
      final displayName = mb.path.contains('/')
          ? mb.path
          : (mb.name.isNotEmpty ? mb.name : mb.path);
      discovered.add(
        MailCustomFolder(
          path: mb.path,
          encodedPath: mb.encodedPath,
          name: displayName,
          totalCount: total,
          unreadCount: unread,
          lastSyncAtMs: prev?.lastSyncAtMs ?? 0,
        ),
      );
    }
    discovered.sort(
      (a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()),
    );
    return discovered;
  }

  /// Quickly refreshes only server-side custom labels / folders for an account.
  Future<List<MailCustomFolder>> listCustomFoldersOnly(
    MailAccount account,
  ) async {
    if (account.isDemo) return account.customFolders;
    final opened = await _openImapForAccount(account);
    final client = opened.client;
    try {
      final listed = await _listMailboxesWithStatus(client);
      final allMailboxes = listed.mailboxes;
      final claimedPaths = <String>{};
      final seenRoles = <MailFolder>{};
      for (final mb in allMailboxes) {
        if (mb.isNotSelectable) continue;
        final role = classifyMailboxByFlags(mb);
        if (role != null && !seenRoles.contains(role)) {
          seenRoles.add(role);
          claimedPaths.add(mb.path);
        }
      }
      for (final mb in allMailboxes) {
        if (mb.isNotSelectable || claimedPaths.contains(mb.path)) continue;
        final role = classifyMailbox(mb);
        if (role != null && !seenRoles.contains(role)) {
          seenRoles.add(role);
          claimedPaths.add(mb.path);
        }
      }
      final prevByPath = {for (final cf in account.customFolders) cf.path: cf};
      return await _discoverCustomFolders(
        client: client,
        allMailboxes: allMailboxes,
        claimedPaths: claimedPaths,
        prevByPath: prevByPath,
        statusAlreadyLoaded: listed.hasStatus,
      );
    } finally {
      await _closeImapSafely(client);
    }
  }

  /// Fetches lightweight Message-ID header membership for non-empty custom
  /// IMAP labels so messages synced from INBOX/All Mail display their server labels.
  Future<Map<String, Set<String>>> _fetchCustomFolderMessageIds({
    required ImapClient client,
    required List<Mailbox> allMailboxes,
    required List<MailCustomFolder> customFolders,
    int maxLabels = 20,
    int limitPerLabel = 300,
  }) async {
    final result = <String, Set<String>>{};
    final nonEmpty = customFolders.where((cf) => cf.totalCount > 0).take(maxLabels);
    for (final cf in nonEmpty) {
      try {
        Mailbox? target;
        for (final mb in allMailboxes) {
          if (mb.isNotSelectable) continue;
          if (mb.path == cf.path ||
              (cf.encodedPath.isNotEmpty && mb.encodedPath == cf.encodedPath)) {
            target = mb;
            break;
          }
        }
        final selected = target != null
            ? await client.selectMailbox(target)
            : await client.selectMailboxByPath(cf.path);
        final exists = selected.messagesExists;
        if (exists <= 0) continue;

        final startSeq = math.max(1, exists - limitPerLabel + 1);
        final ids = <String>{};
        for (var curStart = startSeq; curStart <= exists; curStart += 150) {
          final curEnd = math.min(exists, curStart + 149);
          final fetched = await client.fetchMessages(
            MessageSequence.fromRange(curStart, curEnd),
            '(BODY.PEEK[HEADER.FIELDS (MESSAGE-ID)])',
            responseTimeout: const Duration(seconds: 20),
          );
          for (final mime in fetched.messages) {
            final rawId = mime.getHeaderValue('message-id') ??
                mime.envelope?.messageId ??
                '';
            final norm = normalizeMessageId(rawId);
            if (norm.isNotEmpty) {
              ids.add(norm);
            }
          }
        }
        if (ids.isNotEmpty) {
          result[cf.path] = ids;
        }
      } catch (_) {
        // Best-effort per label so one folder issue never interrupts sync
      }
    }
    return result;
  }

  /// Fetches Message-ID label membership across [folders] over a single connection.
  Future<Map<String, Set<String>>> fetchCustomFolderLabelMap(
    MailAccount account,
    List<MailCustomFolder> folders, {
    int limitPerLabel = 300,
  }) async {
    if (account.isDemo || folders.isEmpty) return const {};
    final opened = await _openImapForAccount(account);
    final client = opened.client;
    try {
      final allMailboxes = await client.listMailboxes(recursive: true);
      return await _fetchCustomFolderMessageIds(
        client: client,
        allMailboxes: allMailboxes,
        customFolders: folders,
        limitPerLabel: limitPerLabel,
      );
    } finally {
      await _closeImapSafely(client);
    }
  }

  /// Creates a new IMAP label/folder on the server.
  Future<MailCustomFolder> createCustomLabel(
    MailAccount account,
    String labelName,
  ) async {
    final trimmed = labelName.trim();
    if (trimmed.isEmpty) {
      throw Exception('Label name cannot be empty');
    }
    if (account.isDemo) {
      return MailCustomFolder(path: trimmed, name: trimmed);
    }
    final opened = await _openImapForAccount(account);
    final client = opened.client;
    try {
      final existing = await client.listMailboxes(recursive: true);
      for (final mb in existing) {
        if (mb.path.toLowerCase() == trimmed.toLowerCase()) {
          return MailCustomFolder(
            path: mb.path,
            encodedPath: mb.encodedPath,
            name: mb.name.isNotEmpty ? mb.name : mb.path,
          );
        }
      }
      final created = await client.createMailbox(trimmed);
      return MailCustomFolder(
        path: created.path.isNotEmpty ? created.path : trimmed,
        encodedPath: created.encodedPath,
        name: created.name.isNotEmpty ? created.name : trimmed,
      );
    } finally {
      await _closeImapSafely(client);
    }
  }

  /// Copies or moves messages into a server-side custom label/folder.
  Future<List<({String messageId, String remoteFolder, int remoteUid})>>
      applyCustomLabelOnServer(
    MailAccount account,
    List<MailMessage> messages,
    MailCustomFolder targetLabel, {
    bool moveOutOfCurrent = false,
  }) async {
    if (account.isDemo || messages.isEmpty) return const [];
    return _runSerialized(account.id, () async {
      final opened = await _openImapForAccount(account);
      final client = opened.client;
      final updates =
          <({String messageId, String remoteFolder, int remoteUid})>[];
      try {
        final all = await client.listMailboxes(recursive: true);
        Mailbox? dest;
        for (final mb in all) {
          if (mb.isNotSelectable) continue;
          if (mb.path == targetLabel.path ||
              (targetLabel.encodedPath.isNotEmpty &&
                  mb.encodedPath == targetLabel.encodedPath)) {
            dest = mb;
            break;
          }
        }
        final byFolder = <String, List<MailMessage>>{};
        for (final m in messages) {
          byFolder.putIfAbsent(m.remoteFolder, () => []).add(m);
        }
        for (final entry in byFolder.entries) {
          if (entry.key == targetLabel.path) continue;
          try {
            await client.selectMailboxByPath(entry.key);
          } catch (_) {
            continue;
          }
          final uids = <int>[];
          for (final m in entry.value) {
            var uid = m.remoteUid;
            if (uid <= 0 && m.messageIdHeader.trim().isNotEmpty) {
              uid = await _findUidByMessageId(client, m.messageIdHeader) ?? 0;
            }
            if (uid > 0) uids.add(uid);
          }
          final chunks = chunkUids(uids);
          if (chunks.isEmpty) continue;
          var needsExpunge = false;
          for (final chunk in chunks) {
            final seq = MessageSequence.fromIds(chunk, isUid: true);
            if (moveOutOfCurrent) {
              try {
                if (dest != null) {
                  await client.uidMove(seq, targetMailbox: dest);
                } else {
                  await client.uidMove(seq, targetMailboxPath: targetLabel.path);
                }
              } catch (_) {
                if (dest != null) {
                  await client.uidCopy(seq, targetMailbox: dest);
                } else {
                  await client.uidCopy(seq, targetMailboxPath: targetLabel.path);
                }
                await client.uidStore(
                  seq,
                  [MessageFlags.deleted],
                  action: StoreAction.add,
                );
                needsExpunge = true;
              }
            } else {
              if (dest != null) {
                await client.uidCopy(seq, targetMailbox: dest);
              } else {
                await client.uidCopy(seq, targetMailboxPath: targetLabel.path);
              }
            }
          }
          if (needsExpunge) {
            await client.expunge();
          }
          if (moveOutOfCurrent) {
            for (final m in entry.value) {
              updates.add((
                messageId: m.id,
                remoteFolder: dest?.path ?? targetLabel.path,
                remoteUid: 0,
              ));
            }
          }
        }
      } finally {
        await _closeImapSafely(client);
      }
      return updates;
    });
  }

  /// Re-fetches a single message from IMAP so inline/camera attachments are parsed.
  Future<MailMessage?> refetchSingleMessage(
    MailAccount account,
    MailMessage message,
  ) async {
    if (account.isDemo) return null;
    if (message.remoteUid <= 0 && message.messageIdHeader.trim().isEmpty) {
      return null;
    }
    final opened = await _openImapForAccount(account);
    final activeAcc = opened.account;
    final client = opened.client;
    try {
      Mailbox? selected;
      if (message.remoteFolder.isNotEmpty) {
        try {
          selected = await client.selectMailboxByPath(message.remoteFolder);
        } catch (_) {}
      }
      if (selected == null && message.folder != MailFolder.custom) {
        final all = await client.listMailboxes(recursive: true);
        for (final mb in all) {
          if (!mb.isNotSelectable && classifyMailbox(mb) == message.folder) {
            selected = await client.selectMailbox(mb);
            break;
          }
        }
      }
      if (selected == null) return null;

      var targetUid = message.remoteUid;
      if (targetUid <= 0 && message.messageIdHeader.trim().isNotEmpty) {
        targetUid =
            await _findUidByMessageId(client, message.messageIdHeader) ?? 0;
      }
      if (targetUid <= 0) return null;

      final seq = MessageSequence.fromId(targetUid, isUid: true);
      final res = await client.uidFetchMessages(
        seq,
        '(UID FLAGS BODY.PEEK[])',
        responseTimeout: const Duration(seconds: 40),
      );
      if (res.messages.isEmpty) return null;

      final appDir = await PlatformBridge.resolveAppDataDir();
      final accFolder = PlatformBridge.sanitizeFolderSegment(
        activeAcc.email,
        fallback: activeAcc.id,
      );
      final attDir = Directory(p.join(appDir.path, 'attachments', accFolder));
      if (!await attDir.exists()) {
        await attDir.create(recursive: true);
      }

      final parsed = await _convertMimeMessage(
        mime: res.messages.first,
        accountId: activeAcc.id,
        folder: message.folder,
        remoteFolder: selected.path,
        userDataDir: appDir,
        attachmentsDir: attDir,
        serverLabels: message.serverLabels,
      );
      return parsed.copyWith(
        id: message.id,
        folder: message.folder,
        isRead: message.isRead,
        isStarred: message.isStarred,
        aiAnalysis: message.aiAnalysis,
        remoteImagesAllowed: message.remoteImagesAllowed,
        serverLabels: message.serverLabels,
      );
    } finally {
      await _closeImapSafely(client);
    }
  }

  /// Syncs read/starred flags back to IMAP server for real accounts.
  Future<void> syncFlags(
    MailAccount account,
    MailMessage message, {
    bool? isRead,
    bool? isStarred,
  }) async {
    if (account.isDemo || message.remoteUid <= 0) return;
    await syncFlagsBatch(
      account,
      [message],
      isRead: isRead,
      isStarred: isStarred,
    );
  }

  /// Syncs read/starred flags for a batch of messages over a single serialized IMAP connection.
  Future<void> syncFlagsBatch(
    MailAccount account,
    List<MailMessage> messages, {
    bool? isRead,
    bool? isStarred,
  }) async {
    if (account.isDemo || messages.isEmpty) return;
    if (isRead == null && isStarred == null) return;
    return _runSerialized(account.id, () async {
      try {
        final byFolder = <String, List<int>>{};
        for (final m in messages) {
          if (m.remoteUid <= 0 || m.remoteFolder.trim().isEmpty) continue;
          byFolder.putIfAbsent(m.remoteFolder, () => []).add(m.remoteUid);
        }
        if (byFolder.isEmpty) return;

        final opened = await _openImapForAccount(account);
        final client = opened.client;
        try {
          for (final entry in byFolder.entries) {
            try {
              await client.selectMailboxByPath(entry.key);
            } catch (_) {
              continue;
            }
            for (final chunk in chunkUids(entry.value)) {
              final seq = MessageSequence.fromIds(chunk, isUid: true);
              if (isRead != null) {
                await client.uidStore(
                  seq,
                  [MessageFlags.seen],
                  action: isRead ? StoreAction.add : StoreAction.remove,
                );
              }
              if (isStarred != null) {
                await client.uidStore(
                  seq,
                  [MessageFlags.flagged],
                  action: isStarred ? StoreAction.add : StoreAction.remove,
                );
              }
            }
          }
        } finally {
          await _closeImapSafely(client);
        }
      } catch (_) {
        // Best-effort background sync; local state remains immediate
      }
    });
  }

  Future<int?> _findUidByMessageId(
    ImapClient client,
    String messageIdHeader,
  ) async {
    final clean = messageIdHeader.replaceAll('"', '').replaceAll('\r', '').replaceAll('\n', '').trim();
    if (clean.isEmpty) return null;
    try {
      final res = await client.uidSearchMessages(
        searchCriteria: 'HEADER Message-ID "$clean"',
      );
      final seq = res.matchingSequence;
      if (seq != null && seq.isNotEmpty) {
        return seq.toList().last;
      }
    } catch (_) {}
    return null;
  }

  /// Moves a real IMAP message to the matching server folder (e.g. Trash / Archive / Spam)
  /// and returns the updated `(remoteFolder, remoteUid)` so subsequent deletes target
  /// the exact server location.
  Future<({String remoteFolder, int remoteUid})?> syncMoveToFolder(
    MailAccount account,
    MailMessage message,
    MailFolder targetFolder,
  ) async {
    final updates = await syncMoveBatchToFolder(
      account,
      [message],
      targetFolder,
    );
    if (updates.isEmpty) return null;
    final first = updates.first;
    return (remoteFolder: first.remoteFolder, remoteUid: first.remoteUid);
  }

  /// Moves a batch of real IMAP messages to [targetFolder] using a single serialized
  /// IMAP connection and 100-UID chunks to avoid exhausting server connection limits.
  Future<List<({String messageId, String remoteFolder, int remoteUid})>>
      syncMoveBatchToFolder(
    MailAccount account,
    List<MailMessage> messages,
    MailFolder targetFolder,
  ) async {
    if (account.isDemo || messages.isEmpty) return const [];
    final eligible = messages
        .where((m) => m.remoteUid > 0 || m.messageIdHeader.trim().isNotEmpty)
        .toList();
    if (eligible.isEmpty) return const [];

    return _runSerialized(account.id, () async {
      final opened = await _openImapForAccount(account);
      final client = opened.client;
      final updates =
          <({String messageId, String remoteFolder, int remoteUid})>[];
      try {
        final mailboxes = await client.listMailboxes(recursive: true);
        Mailbox? destination;
        for (final mb in mailboxes) {
          if (mb.isNotSelectable) continue;
          if (classifyMailbox(mb) == targetFolder) {
            destination = mb;
            break;
          }
        }
        if (destination == null && targetFolder == MailFolder.inbox) {
          try {
            destination = await client.selectInbox();
          } catch (_) {}
        }

        final byFolder = <String, List<MailMessage>>{};
        for (final m in eligible) {
          byFolder.putIfAbsent(m.remoteFolder, () => []).add(m);
        }

        for (final entry in byFolder.entries) {
          if (destination != null && entry.key == destination.path) {
            continue;
          }
          await client.selectMailboxByPath(entry.key);
          final resolvedPairs = <({MailMessage msg, int uid})>[];
          for (final m in entry.value) {
            var uid = m.remoteUid;
            if (uid <= 0) {
              uid = await _findUidByMessageId(client, m.messageIdHeader) ?? 0;
            }
            if (uid > 0) {
              resolvedPairs.add((msg: m, uid: uid));
            }
          }
          if (resolvedPairs.isEmpty) continue;

          final markNotSpam = targetFolder == MailFolder.inbox &&
              entry.value.any((m) => m.folder == MailFolder.spam);
          final markSpam = targetFolder == MailFolder.spam;
          var needsExpunge = false;

          for (final chunk
              in chunkUids(resolvedPairs.map((e) => e.uid).toList())) {
            final seq = MessageSequence.fromIds(chunk, isUid: true);

            // Train server-side IMAP spam filters best-effort before moving.
            if (markNotSpam) {
              try {
                await client.uidStore(
                  seq,
                  const [r'$Junk', 'Junk'],
                  action: StoreAction.remove,
                );
              } catch (_) {}
              try {
                await client.uidStore(
                  seq,
                  const [r'$NotJunk'],
                  action: StoreAction.add,
                );
              } catch (_) {}
            } else if (markSpam) {
              try {
                await client.uidStore(
                  seq,
                  const [r'$NotJunk', 'NonJunk'],
                  action: StoreAction.remove,
                );
              } catch (_) {}
              try {
                await client.uidStore(
                  seq,
                  const [r'$Junk'],
                  action: StoreAction.add,
                );
              } catch (_) {}
            }

            if (destination == null) {
              if (targetFolder == MailFolder.trash) {
                await client.uidStore(
                  seq,
                  [MessageFlags.deleted],
                  action: StoreAction.add,
                );
                needsExpunge = true;
              }
            } else {
              try {
                await client.uidMove(seq, targetMailbox: destination);
              } catch (_) {
                await client.uidCopy(seq, targetMailbox: destination);
                await client.uidStore(
                  seq,
                  [MessageFlags.deleted],
                  action: StoreAction.add,
                );
                needsExpunge = true;
              }
            }
          }

          if (needsExpunge) {
            await client.expunge();
          }

          if (destination != null) {
            for (final pair in resolvedPairs) {
              var newUid = 0;
              if (eligible.length == 1 &&
                  pair.msg.messageIdHeader.trim().isNotEmpty) {
                try {
                  await client.selectMailbox(destination);
                  newUid = await _findUidByMessageId(
                        client,
                        pair.msg.messageIdHeader,
                      ) ??
                      0;
                } catch (_) {}
              }
              updates.add((
                messageId: pair.msg.id,
                remoteFolder: destination.path,
                remoteUid: newUid,
              ));
            }
          }
        }
        return updates;
      } finally {
        await _closeImapSafely(client);
      }
    });
  }

  /// Permanently expunges a real IMAP message (used when deleting from Trash/Spam).
  Future<void> syncPermanentDelete(
    MailAccount account,
    MailMessage message,
  ) async {
    await syncPermanentDeleteBatch(account, [message]);
  }

  /// Permanently expunges a batch of real IMAP messages over a single serialized
  /// IMAP connection, deleting in 100-UID chunks per folder.
  Future<void> syncPermanentDeleteBatch(
    MailAccount account,
    List<MailMessage> messages,
  ) async {
    if (account.isDemo || messages.isEmpty) return;
    final eligible = messages
        .where((m) => m.remoteUid > 0 || m.messageIdHeader.trim().isNotEmpty)
        .toList();
    if (eligible.isEmpty) return;

    return _runSerialized(account.id, () async {
      final opened = await _openImapForAccount(account);
      final client = opened.client;
      try {
        final mailboxes = await client.listMailboxes(recursive: true);
        final trashPaths = <String>[];
        final spamPaths = <String>[];
        for (final mb in mailboxes) {
          if (mb.isNotSelectable) continue;
          final kind = classifyMailbox(mb);
          if (kind == MailFolder.trash) trashPaths.add(mb.path);
          if (kind == MailFolder.spam) spamPaths.add(mb.path);
        }

        final byFolder = <String, List<MailMessage>>{};
        final fallbackQueue = <MailMessage>[];
        for (final m in eligible) {
          if (m.remoteFolder.isNotEmpty) {
            byFolder.putIfAbsent(m.remoteFolder, () => []).add(m);
          } else {
            fallbackQueue.add(m);
          }
        }

        for (final entry in byFolder.entries) {
          try {
            await client.selectMailboxByPath(entry.key);
            final uids = <int>[];
            for (final m in entry.value) {
              if (m.remoteUid > 0) {
                uids.add(m.remoteUid);
              } else {
                final found =
                    await _findUidByMessageId(client, m.messageIdHeader);
                if (found != null && found > 0) {
                  uids.add(found);
                } else {
                  fallbackQueue.add(m);
                }
              }
            }
            final chunks = chunkUids(uids);
            if (chunks.isNotEmpty) {
              for (final chunk in chunks) {
                await client.uidStore(
                  MessageSequence.fromIds(chunk, isUid: true),
                  [MessageFlags.deleted],
                  action: StoreAction.add,
                );
              }
              await client.expunge();
            }
          } catch (_) {
            fallbackQueue.addAll(entry.value);
          }
        }

        if (fallbackQueue.isNotEmpty) {
          final remaining = List<MailMessage>.from(fallbackQueue);
          final candidatePaths = <String>{...trashPaths, ...spamPaths};
          for (final path in candidatePaths) {
            if (remaining.isEmpty) break;
            try {
              await client.selectMailboxByPath(path);
              final matchedMsgs = <MailMessage>[];
              final uids = <int>[];
              for (final m in remaining) {
                if (m.remoteFolder == path ||
                    m.messageIdHeader.trim().isEmpty) {
                  continue;
                }
                final uid =
                    await _findUidByMessageId(client, m.messageIdHeader);
                if (uid != null && uid > 0) {
                  uids.add(uid);
                  matchedMsgs.add(m);
                }
              }
              final chunks = chunkUids(uids);
              if (chunks.isNotEmpty) {
                for (final chunk in chunks) {
                  await client.uidStore(
                    MessageSequence.fromIds(chunk, isUid: true),
                    [MessageFlags.deleted],
                    action: StoreAction.add,
                  );
                }
                await client.expunge();
                remaining.removeWhere(matchedMsgs.contains);
              }
            } catch (_) {}
          }
        }
      } finally {
        await _closeImapSafely(client);
      }
    });
  }

  /// Permanently empties all messages in Trash or Spam on the IMAP server.
  Future<int> emptyRemoteFolder(
    MailAccount account,
    MailFolder folder,
  ) async {
    if (account.isDemo) return 0;
    if (folder != MailFolder.trash && folder != MailFolder.spam) return 0;

    final opened = await _openImapForAccount(account);
    final client = opened.client;
    var purged = 0;
    try {
      final mailboxes = await client.listMailboxes(recursive: true);
      for (final mb in mailboxes) {
        if (mb.isNotSelectable) continue;
        if (classifyMailbox(mb) != folder) continue;
        final selected = await client.selectMailbox(mb);
        if (selected.messagesExists <= 0) continue;
        final allSeq = MessageSequence.fromRangeToLast(1);
        await client.store(
          allSeq,
          [MessageFlags.deleted],
          action: StoreAction.add,
        );
        await client.expunge();
        purged += selected.messagesExists;
      }
    } finally {
      await _closeImapSafely(client);
    }
    return purged;
  }

  /// Sends an email over real SMTP (supporting both App Password and XOAUTH2).
  Future<MailAccount> sendMessage(
    MailAccount account,
    ComposeDraft draft,
  ) async {
    if (account.isDemo) return account;
    if (draft.to.isEmpty) {
      throw Exception('At least one recipient email is required');
    }

    final resolved = await _resolveCredentials(account);
    final activeAcc = resolved.account;

    final builder = MessageBuilder.prepareMultipartAlternativeMessage(
      plainText: draft.bodyText,
      htmlText: '<div style="font-family:Segoe UI,sans-serif;white-space:pre-wrap;">'
          '${_escapeHtml(draft.bodyText)}</div>',
    );
    builder.from = [MailAddress(activeAcc.name, activeAcc.email)];
    builder.to = draft.to.map((e) => MailAddress(null, e.trim())).toList();
    if (draft.cc.isNotEmpty) {
      builder.cc = draft.cc.map((e) => MailAddress(null, e.trim())).toList();
    }
    if (draft.bcc.isNotEmpty) {
      builder.bcc = draft.bcc.map((e) => MailAddress(null, e.trim())).toList();
    }
    builder.subject = draft.subject;
    if (draft.inReplyTo != null && draft.inReplyTo!.trim().isNotEmpty) {
      builder.setHeader('In-Reply-To', draft.inReplyTo!.trim());
    }

    for (final att in draft.attachments) {
      final file = await PlatformBridge.resolveAttachmentFile(att.localPath);
      if (file != null) {
        await builder.addFile(
          file,
          MediaType.fromText(att.mimeType),
        );
      }
    }

    final mimeMessage = builder.buildMimeMessage();
    final smtp = SmtpClient('mailwing.local', isLogEnabled: false);
    try {
      await smtp.connectToServer(
        activeAcc.smtpHost.trim(),
        activeAcc.smtpPort,
        isSecure: activeAcc.smtpUseSsl,
        timeout: const Duration(seconds: 20),
      );
      await smtp.ehlo();
      if (!activeAcc.smtpUseSsl) {
        await smtp.startTls();
        await smtp.ehlo();
      }
      final mech = resolved.isOAuth
          ? AuthMechanism.xoauth2
          : (smtp.serverInfo.supportsAuth(AuthMechanism.plain)
              ? AuthMechanism.plain
              : AuthMechanism.login);
      await smtp.authenticate(activeAcc.username.trim(), resolved.secret, mech);
      final resp = await smtp.sendMessage(mimeMessage);
      if (!resp.isOkStatus) {
        throw Exception('SMTP send rejected: ${resp.message}');
      }
    } finally {
      try {
        await smtp.quit();
      } catch (_) {}
    }

    return activeAcc;
  }

  static String _escapeHtml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}
