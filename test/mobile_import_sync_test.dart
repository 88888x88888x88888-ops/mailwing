import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mailwing/models/mail_models.dart';
import 'package:mailwing/screens/mail_shell_screen.dart';
import 'package:mailwing/services/mail_engine_service.dart';
import 'package:mailwing/services/mail_store.dart';
import 'package:mailwing/services/oauth2_service.dart';
import 'package:mailwing/theme/app_theme.dart';

MailAccount _makeAccount(String id, {String? syncError}) => MailAccount(
      id: id,
      name: 'Gmail — $id',
      email: '$id@gmail.com',
      providerId: 'gmail',
      colorHex: '#38BDF8',
      imapHost: 'imap.gmail.com',
      smtpHost: 'smtp.gmail.com',
      username: '$id@gmail.com',
      syncError: syncError,
      isDemo: false,
    );

MailMessage _makeMsg(
  String id,
  String accountId, {
  int uid = 1,
  String subject = 'Subject',
}) =>
    MailMessage(
      id: id,
      accountId: accountId,
      threadId: 'thr_$id',
      remoteFolder: 'INBOX',
      remoteUid: uid,
      messageIdHeader: '<$id@gmail.com>',
      folder: MailFolder.inbox,
      fromName: 'Sender',
      fromEmail: 'sender@example.com',
      subject: subject,
      bodyText: 'Body $id',
      snippet: 'Snippet $id',
      receivedAtMs: 1700000000000 + uid * 1000,
    );

class _StreamingSyncMailEngine extends MailEngineService {
  int syncCalls = 0;
  int listCustomFoldersCalls = 0;
  final Completer<void> allowFinish = Completer<void>();
  final Completer<void> batchEmitted = Completer<void>();

  @override
  Future<List<MailCustomFolder>> listCustomFoldersOnly(MailAccount account) async {
    listCustomFoldersCalls++;
    return const [];
  }

  @override
  Future<SyncResult> syncAccount(
    MailAccount account, {
    required Map<String, int> maxUidByFolder,
    Map<String, int> minUidByFolder = const {},
    Map<String, int> existingCountByFolder = const {},
    int limitPerFolder = MailEngineService.defaultLimitPerFolder,
    void Function(List<MailCustomFolder> folders)? onCustomFoldersDiscovered,
    void Function(List<MailMessage> batch)? onMessagesBatch,
  }) async {
    syncCalls++;
    final firstInboxBatch = [_makeMsg('m1', account.id, uid: 10, subject: 'First Inbox')];
    onMessagesBatch?.call(firstInboxBatch);
    if (!batchEmitted.isCompleted) {
      batchEmitted.complete();
    }
    await allowFinish.future;
    return SyncResult(
      updatedAccount: account.copyWith(
        lastSyncAtMs: DateTime.now().millisecondsSinceEpoch,
        clearSyncError: true,
      ),
      newMessages: firstInboxBatch,
      foldersChecked: const ['INBOX', '[Gmail]/All Mail'],
    );
  }
}

class _FailingSyncMailEngine extends MailEngineService {
  @override
  Future<SyncResult> syncAccount(
    MailAccount account, {
    required Map<String, int> maxUidByFolder,
    Map<String, int> minUidByFolder = const {},
    Map<String, int> existingCountByFolder = const {},
    int limitPerFolder = MailEngineService.defaultLimitPerFolder,
    void Function(List<MailCustomFolder> folders)? onCustomFoldersDiscovered,
    void Function(List<MailMessage> batch)? onMessagesBatch,
  }) async {
    throw Exception('SocketException: Timed out connecting to imap.gmail.com');
  }
}

void main() {
  group('Mobile import & sync resilience', () {
    test('syncAccount streams INBOX batches into state before all folders finish and coalesces concurrent syncs', () async {
      final acc = _makeAccount('acc_stream');
      final engine = _StreamingSyncMailEngine();
      final notifier = MailStoreNotifier(
        mailEngine: engine,
        autoLoad: false,
        initialState: MailStoreState(
          initialized: true,
          accounts: [acc],
          settings: const AppSettings(
            lang: 'ru',
            aiConfig: AiConfig(enabled: false),
          ),
        ),
      );

      final firstCall = notifier.syncAccount(acc.id);
      await engine.batchEmitted.future;

      // INBOX message is already visible in state while remaining folders wait
      expect(notifier.state.syncingAccountIds, contains(acc.id));
      expect(notifier.state.messages.map((m) => m.subject), ['First Inbox']);

      // Concurrent refresh awaits the same in-flight sync instead of returning early
      var secondFinishedEarly = false;
      final secondCall = notifier.syncAccount(acc.id).then((_) {
        secondFinishedEarly = true;
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(secondFinishedEarly, isFalse);
      expect(engine.syncCalls, 1);

      engine.allowFinish.complete();
      await Future.wait([firstCall, secondCall]);

      expect(secondFinishedEarly, isTrue);
      expect(notifier.state.syncingAccountIds, isEmpty);
      // Still deduplicated to 1 message
      expect(notifier.state.messages.length, 1);
      expect(notifier.state.statusMessage, contains('1'));
    });

    test('resolveCredentialsForTest fails fast when decrypted password is empty', () async {
      final engine = MailEngineService();
      final acc = _makeAccount('empty_pass');

      await expectLater(
        () => engine.resolveCredentialsForTest(acc),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('password is empty'),
          ),
        ),
      );
    });

    test('explainError classifies network errors with "no " as network, not auth, and explains empty passwords', () {
      final netErr = MailEngineService.explainError(
        Exception('SocketException: No route to host'),
        providerId: 'gmail',
        isRu: true,
      );
      expect(netErr.needsAppPassword, isFalse);
      expect(netErr.message, contains('Не удалось подключиться'));

      final emptyPassErr = MailEngineService.explainError(
        Exception('Authentication failed: password is empty or could not be decrypted'),
        providerId: 'gmail',
        isRu: true,
      );
      expect(emptyPassErr.needsAppPassword, isTrue);
      expect(emptyPassErr.message, contains('расшифровать пароль'));
    });

    testWidgets('mobile empty state shows syncing indicator and syncError retry actions', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final acc = _makeAccount('88888');
      final notifier = MailStoreNotifier(
        mailEngine: _FailingSyncMailEngine(),
        autoLoad: false,
        initialState: MailStoreState(
          initialized: true,
          accounts: [acc],
          syncingAccountIds: {acc.id},
          settings: const AppSettings(
            lang: 'ru',
            aiConfig: AiConfig(enabled: false),
          ),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('syncing_scope'),
          overrides: [mailStoreProvider.overrideWith((_) => notifier)],
          child: MaterialApp(
            theme: buildMailWingTheme(isDark: false),
            home: const MailShellScreen(),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Синхронизация почты…'), findsOneWidget);
      expect(find.text('Писем не найдено'), findsNothing);

      // Now verify sync failure state shows actionable error + retry/settings
      final notifier2 = MailStoreNotifier(
        mailEngine: _FailingSyncMailEngine(),
        autoLoad: false,
        initialState: MailStoreState(
          initialized: true,
          accounts: [acc],
          settings: const AppSettings(
            lang: 'ru',
            aiConfig: AiConfig(enabled: false),
          ),
        ),
      );
      await notifier2.syncAccount(acc.id);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('error_scope'),
          overrides: [mailStoreProvider.overrideWith((_) => notifier2)],
          child: MaterialApp(
            theme: buildMailWingTheme(isDark: false),
            home: const MailShellScreen(),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Не удалось открыть почту'), findsOneWidget);
      expect(find.byKey(const Key('mobile_empty_retry_sync_btn')), findsOneWidget);
      expect(find.byKey(const Key('mobile_empty_open_settings_btn')), findsOneWidget);
    });

    test('ensureAccountReadyOnSelect starts sync for empty idle account and avoids competing label probe', () async {
      final acc = _makeAccount('acc_select');
      final engine = _StreamingSyncMailEngine();
      final notifier = MailStoreNotifier(
        mailEngine: engine,
        autoLoad: false,
        initialState: MailStoreState(
          initialized: true,
          accounts: [acc],
          settings: const AppSettings(
            lang: 'ru',
            aiConfig: AiConfig(enabled: false),
          ),
        ),
      );
      addTearDown(notifier.dispose);

      notifier.ensureAccountReadyOnSelect(
        acc.id,
        allowSyncWhenPersistDisabled: true,
      );
      await engine.batchEmitted.future;

      expect(engine.syncCalls, 1);
      expect(engine.listCustomFoldersCalls, 0);

      // Calling ensureCustomFoldersLoaded while syncing must not open a parallel IMAP probe
      notifier.ensureCustomFoldersLoaded(acc.id);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(engine.listCustomFoldersCalls, 0);

      engine.allowFinish.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });

    test('OAuth2Service extracts invalid_grant from DioException 400 so explainError prompts re-login', () async {
      final dio = Dio();
      dio.httpClientAdapter = _FakeOAuthHttpAdapter((options) async {
        return ResponseBody.fromString(
          jsonEncode({
            'error': 'invalid_grant',
            'error_description': 'Token has been expired or revoked.',
          }),
          400,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

      final oauth = OAuth2Service(dio: dio);
      Object? caught;
      try {
        await oauth.refreshViaBroker(
          brokerUrl: 'https://broker.example.workers.dev',
          providerId: 'gmail',
          refreshToken: 'bad_refresh',
        );
      } catch (e) {
        caught = e;
      }

      expect(caught, isNotNull);
      final details = MailEngineService.explainError(
        caught!,
        providerId: 'gmail',
        isRu: true,
      );
      expect(details.needsOAuthRelogin, isTrue);
      expect(details.message, contains('OAuth2'));
    });

    testWidgets('mobile header sync spinner is scoped to selected account', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final acc1 = _makeAccount('acc1');
      final acc2 = _makeAccount('acc2');
      final notifier = MailStoreNotifier(
        mailEngine: _FailingSyncMailEngine(),
        autoLoad: false,
        initialState: MailStoreState(
          initialized: true,
          accounts: [acc1, acc2],
          syncingAccountIds: {acc1.id},
          settings: const AppSettings(
            lang: 'ru',
            aiConfig: AiConfig(enabled: false),
          ),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [mailStoreProvider.overrideWith((_) => notifier)],
          child: MaterialApp(
            theme: buildMailWingTheme(isDark: false),
            home: const MailShellScreen(),
          ),
        ),
      );
      await tester.pump();

      // Open folders sheet and switch to acc2 (which is NOT syncing)
      await tester.tap(find.text('Папки'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Сменить аккаунт'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('acc2@gmail.com'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // acc2 is idle: header shows refresh icon (not syncing spinner) and body shows empty state
      expect(find.byIcon(Icons.refresh_rounded), findsAtLeastNWidgets(1));
      expect(find.text('Писем не найдено'), findsOneWidget);
      expect(find.text('Синхронизация почты…'), findsNothing);
    });
  });
}

class _FakeOAuthHttpAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _FakeOAuthHttpAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}
