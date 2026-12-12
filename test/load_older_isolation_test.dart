import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mailwing/models/mail_models.dart';
import 'package:mailwing/screens/mail_shell_screen.dart';
import 'package:mailwing/services/mail_engine_service.dart';
import 'package:mailwing/services/mail_store.dart';
import 'package:mailwing/theme/app_theme.dart';
import 'package:mailwing/widgets/reading_pane.dart';
import 'package:path/path.dart' as p;

class _ControllableLoadOlderEngine extends MailEngineService {
  final Map<String, Future<SyncResult> Function(int beforeUid, int count)>
      handlers = {};

  @override
  Future<List<MailCustomFolder>> listCustomFoldersOnly(
    MailAccount account,
  ) async =>
      const [];

  @override
  Future<void> syncFlags(
    MailAccount account,
    MailMessage message, {
    bool? isRead,
    bool? isStarred,
  }) async {}

  @override
  Future<void> syncFlagsBatch(
    MailAccount account,
    List<MailMessage> messages, {
    bool? isRead,
    bool? isStarred,
  }) async {}

  final List<(List<String>, MailFolder)> movedBatches = [];

  @override
  Future<List<({String messageId, String remoteFolder, int remoteUid})>>
      syncMoveBatchToFolder(
    MailAccount account,
    List<MailMessage> messages,
    MailFolder targetFolder,
  ) async {
    movedBatches.add((messages.map((m) => m.id).toList(), targetFolder));
    return [
      for (final m in messages)
        (
          messageId: m.id,
          remoteFolder: targetFolder == MailFolder.inbox ? 'INBOX' : m.remoteFolder,
          remoteUid: m.remoteUid,
        ),
    ];
  }

  @override
  Future<SyncResult> loadOlderForFolder(
    MailAccount account, {
    required MailFolder folder,
    required String? preferredRemoteFolder,
    required int beforeUid,
    int count = 100,
  }) async {
    final handler = handlers[account.id];
    if (handler != null) {
      return handler(beforeUid, count);
    }
    return SyncResult(
      updatedAccount: account,
      newMessages: const [],
      foldersChecked: const [],
    );
  }
}

MailAccount _acc(String id, String name, String email) {
  return MailAccount(
    id: id,
    name: name,
    email: email,
    providerId: 'gmail',
    colorHex: id == 'acc_1' ? '#38BDF8' : '#22C55E',
    imapHost: 'imap.gmail.com',
    smtpHost: 'smtp.gmail.com',
    username: email,
    isDemo: false,
  );
}

MailMessage _msg({
  required String id,
  required String accountId,
  required int uid,
  required String subject,
  int receivedAtMs = 1700000000000,
  bool isRead = false,
}) {
  return MailMessage(
    id: id,
    accountId: accountId,
    threadId: 'thr_$id',
    remoteFolder: 'INBOX',
    remoteUid: uid,
    messageIdHeader: '<$id@gmail.com>',
    folder: MailFolder.inbox,
    fromName: 'Sender $id',
    fromEmail: '$id@example.com',
    subject: subject,
    bodyText: 'Body for $subject',
    snippet: 'Snippet for $subject',
    receivedAtMs: receivedAtMs,
    isRead: isRead,
    attachmentsV2Checked: true,
  );
}

void main() {
  group('Per-account loadOlder isolation', () {
    test(
      'Account 2 can markRead, loadOlder, and survive cancelling Account 1 without blocking',
      () async {
        final acc1 = _acc('acc_1', 'Work Gmail', 'work@gmail.com');
        final acc2 = _acc('acc_2', 'Personal Gmail', 'personal@gmail.com');

        final acc1Batch1Gate = Completer<SyncResult>();
        final acc1Batch2Gate = Completer<SyncResult>();
        final acc2BatchGate = Completer<SyncResult>();
        var acc1Calls = 0;

        final engine = _ControllableLoadOlderEngine()
          ..handlers[acc1.id] = (beforeUid, _) {
            acc1Calls++;
            return acc1Calls == 1 ? acc1Batch1Gate.future : acc1Batch2Gate.future;
          }
          ..handlers[acc2.id] = (_, _) => acc2BatchGate.future;

        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: engine,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc1, acc2],
            messages: [
              _msg(
                id: 'a1_cur',
                accountId: acc1.id,
                uid: 500,
                subject: 'Acc1 Current',
              ),
              _msg(
                id: 'a2_cur',
                accountId: acc2.id,
                uid: 200,
                subject: 'Acc2 Current',
                isRead: false,
              ),
            ],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
          ),
        );
        addTearDown(notifier.dispose);

        // Start full history download on Account 1 (pauses on IMAP completer)
        final acc1Future = notifier.loadAllOlderMessages(
          accountId: acc1.id,
          folder: MailFolder.inbox,
        );
        await Future<void>.delayed(Duration.zero);

        expect(notifier.state.isLoadingOlderFor(acc1.id), isTrue);
        expect(notifier.state.isLoadingOlderFor(acc2.id), isFalse);
        expect(notifier.state.loadOlderJobFor(acc2.id), isNull);

        // Account 2 can immediately mark its email read while Account 1 is fetching
        await notifier.markRead('a2_cur', true);
        expect(
          notifier.state.messages.firstWhere((m) => m.id == 'a2_cur').isRead,
          isTrue,
        );

        // Account 2 can start its own older-mail load in parallel without waiting for Account 1
        final acc2Future = notifier.loadOlderMessages(
          accountId: acc2.id,
          folder: MailFolder.inbox,
        );
        await Future<void>.delayed(Duration.zero);

        expect(notifier.state.isLoadingOlderFor(acc1.id), isTrue);
        expect(notifier.state.isLoadingOlderFor(acc2.id), isTrue);

        // Complete Account 1's first batch so it advances to batch 2, then cancel ONLY Account 1
        acc1Batch1Gate.complete(
          SyncResult(
            updatedAccount: acc1,
            newMessages: [
              _msg(
                id: 'a1_old_450',
                accountId: acc1.id,
                uid: 450,
                subject: 'Acc1 Old 450',
                receivedAtMs: 1699000000000,
              ),
            ],
            foldersChecked: const ['INBOX'],
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(notifier.state.loadOlderJobFor(acc1.id)?.loaded, 1);
        notifier.cancelLoadOlder(accountId: acc1.id);

        // Complete Account 1 batch 2 -> Account 1 stops cleanly, Account 2 keeps running
        acc1Batch2Gate.complete(
          SyncResult(
            updatedAccount: acc1,
            newMessages: [
              _msg(
                id: 'a1_old_400',
                accountId: acc1.id,
                uid: 400,
                subject: 'Acc1 Old 400',
                receivedAtMs: 1698000000000,
              ),
            ],
            foldersChecked: const ['INBOX'],
          ),
        );
        final acc1Total = await acc1Future;
        expect(acc1Total, 2);
        expect(notifier.state.isLoadingOlderFor(acc1.id), isFalse);
        expect(notifier.state.isLoadingOlderFor(acc2.id), isTrue);

        // Complete Account 2 -> finishes independently with its own loaded message
        acc2BatchGate.complete(
          SyncResult(
            updatedAccount: acc2,
            newMessages: [
              _msg(
                id: 'a2_old_150',
                accountId: acc2.id,
                uid: 150,
                subject: 'Acc2 Old 150',
                receivedAtMs: 1698500000000,
              ),
            ],
            foldersChecked: const ['INBOX'],
          ),
        );
        final acc2Total = await acc2Future;
        expect(acc2Total, 1);
        expect(notifier.state.isLoadingOlderFor(acc2.id), isFalse);
        expect(
          notifier.state.messages.any((m) => m.id == 'a2_old_150'),
          isTrue,
        );
      },
    );

    testWidgets(
      'Switching to Account 2 hides Account 1 loading banner and keeps Account 2 emails readable',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        ReadingPane.skipBootCooldownForTests = true;
        addTearDown(() => ReadingPane.skipBootCooldownForTests = false);

        final acc1 = _acc('acc_1', 'Account One', 'acc1@gmail.com');
        final acc2 = _acc('acc_2', 'Account Two', 'acc2@gmail.com');
        final acc1Gate = Completer<SyncResult>();
        addTearDown(() {
          if (!acc1Gate.isCompleted) {
            acc1Gate.complete(
              SyncResult(
                updatedAccount: acc1,
                newMessages: const [],
                foldersChecked: const ['INBOX'],
              ),
            );
          }
        });
        final engine = _ControllableLoadOlderEngine()
          ..handlers[acc1.id] = (_, _) => acc1Gate.future;

        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: engine,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc1, acc2],
            messages: [
              _msg(
                id: 'm1',
                accountId: acc1.id,
                uid: 300,
                subject: 'Mail in Acc1',
                isRead: true,
              ),
              _msg(
                id: 'm2',
                accountId: acc2.id,
                uid: 100,
                subject: 'Readable in Acc2',
                isRead: false,
              ),
            ],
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
              theme: buildMailWingTheme(),
              home: const MailShellScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Start Account 1 history download in background (shows continuous spinner)
        final acc1Future = notifier.loadAllOlderMessages(
          accountId: acc1.id,
          folder: MailFolder.inbox,
        );
        await tester.pump(const Duration(milliseconds: 50));

        // In Unified Inbox mode, active banner shows Account One name
        expect(find.byKey(const Key('desktop_load_older_banner')), findsOneWidget);
        expect(find.textContaining('Account One'), findsWidgets);

        // Switch to Account Two -> banner disappears & Account Two message is readable!
        await tester.tap(find.text('Все ящики'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.text('Account Two'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('desktop_load_older_banner')), findsNothing);
        expect(find.byKey(const Key('load_all_older_btn')), findsOneWidget);
        expect(find.text('Readable in Acc2'), findsWidgets);

        await tester.tap(find.text('Readable in Acc2').first);
        await tester.pumpAndSettle();
        expect(find.text('Body for Readable in Acc2'), findsOneWidget);

        // Switch back to Account One -> Account One's banner is visible again!
        await tester.tap(find.text('Account Two'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.text('Account One'));
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(const Key('desktop_load_older_banner')), findsOneWidget);

        acc1Gate.complete(
          SyncResult(
            updatedAccount: acc1,
            newMessages: const [],
            foldersChecked: const ['INBOX'],
          ),
        );
        await acc1Future;
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('desktop_load_older_banner')), findsNothing);
      },
    );

    test(
      'writeStoreSyncForTest writes mailwing_store.json and rotates .bak via rename',
      () async {
        final tempDir =
            await Directory.systemTemp.createTemp('mailwing_store_rotate_');
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final acc = _acc('acc_1', 'Main', 'main@gmail.com');
        final m1 = _msg(id: 'm1', accountId: acc.id, uid: 1, subject: 'First');
        final m2 = _msg(id: 'm2', accountId: acc.id, uid: 2, subject: 'Second');

        // 1st write -> primary exists, no bak yet
        MailStoreNotifier.writeStoreSyncForTest(
          tempDir.path,
          [acc],
          [m1],
          const AppSettings(lang: 'ru'),
        );
        final primary = File(p.join(tempDir.path, 'mailwing_store.json'));
        final bak = File(p.join(tempDir.path, 'mailwing_store.json.bak'));
        expect(primary.existsSync(), isTrue);
        expect(bak.existsSync(), isFalse);
        expect(
          (jsonDecode(primary.readAsStringSync())['messages'] as List).length,
          1,
        );

        // 2nd write -> previous primary becomes .bak, new becomes primary
        MailStoreNotifier.writeStoreSyncForTest(
          tempDir.path,
          [acc],
          [m1, m2],
          const AppSettings(lang: 'ru'),
        );
        expect(primary.existsSync(), isTrue);
        expect(bak.existsSync(), isTrue);
        expect(
          (jsonDecode(primary.readAsStringSync())['messages'] as List).length,
          2,
        );
        expect(
          (jsonDecode(bak.readAsStringSync())['messages'] as List).length,
          1,
        );

        // 3rd write -> overwrites/rotates .bak cleanly with previous primary (2 msgs)
        MailStoreNotifier.writeStoreSyncForTest(
          tempDir.path,
          [acc],
          [m1, m2, _msg(id: 'm3', accountId: acc.id, uid: 3, subject: 'Third')],
          const AppSettings(lang: 'ru'),
        );
        expect(
          (jsonDecode(primary.readAsStringSync())['messages'] as List).length,
          3,
        );
        expect(
          (jsonDecode(bak.readAsStringSync())['messages'] as List).length,
          2,
        );
      },
    );

    test('MailAccount serializes fullyLoadedFolders with legacy fallback', () {
      final acc = _acc('acc_1', 'Main', 'main@gmail.com').copyWith(
        fullyLoadedFolders: const ['inbox', 'trash', 'custom:Invoices'],
      );
      final json = acc.toJson();
      final restored = MailAccount.fromJson(json);
      expect(
        restored.fullyLoadedFolders,
        const ['inbox', 'trash', 'custom:Invoices'],
      );

      final legacyJson = Map<String, dynamic>.from(json)
        ..remove('fullyLoadedFolders');
      final legacyRestored = MailAccount.fromJson(legacyJson);
      expect(legacyRestored.fullyLoadedFolders, isEmpty);

      expect(
        MailAccount.historyFolderKey(MailFolder.starred),
        'inbox',
      );
      expect(
        MailAccount.historyFolderKey(
          MailFolder.custom,
          customFolderPath: 'IP Cam 247',
        ),
        'custom:IP Cam 247',
      );
    });

    testWidgets(
      'Marks folder history complete when UID 1 is reached and hides load-all buttons',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        ReadingPane.skipBootCooldownForTests = true;
        addTearDown(() => ReadingPane.skipBootCooldownForTests = false);

        final acc = _acc('acc_1', 'Main', 'main@gmail.com');
        final engine = _ControllableLoadOlderEngine()
          ..handlers[acc.id] = (beforeUid, _) async {
            if (beforeUid <= 1) {
              return SyncResult(
                updatedAccount: acc,
                newMessages: const [],
                foldersChecked: const ['INBOX'],
              );
            }
            return SyncResult(
              updatedAccount: acc,
              newMessages: [
                _msg(
                  id: 'old_uid_1',
                  accountId: acc.id,
                  uid: 1,
                  subject: 'Oldest Email UID 1',
                  receivedAtMs: 1690000000000,
                ),
              ],
              foldersChecked: const ['INBOX'],
            );
          };

        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: engine,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            messages: [
              _msg(
                id: 'cur_50',
                accountId: acc.id,
                uid: 50,
                subject: 'Current Email 50',
              ),
            ],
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
              theme: buildMailWingTheme(),
              home: const MailShellScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('load_all_older_btn')), findsOneWidget);
        expect(
          find.byKey(const Key('folder_history_complete_label')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('load_all_older_btn')));
        await tester.pumpAndSettle();

        expect(
          notifier.state.isFolderHistoryComplete(
            accountId: acc.id,
            folder: MailFolder.inbox,
          ),
          isTrue,
        );
        expect(find.byKey(const Key('load_all_older_btn')), findsNothing);
        expect(
          find.byKey(const Key('folder_history_complete_label')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('recheck_folder_history_btn')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Auto-resets Unread filter to All when opening Trash or switching accounts',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        ReadingPane.skipBootCooldownForTests = true;
        addTearDown(() => ReadingPane.skipBootCooldownForTests = false);

        final acc1 = _acc('acc_1', 'Account One', 'acc1@gmail.com');
        final acc2 = _acc('acc_2', 'Account Two', 'acc2@gmail.com');

        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: _ControllableLoadOlderEngine(),
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc1, acc2],
            messages: [
              _msg(
                id: 'acc1_unread',
                accountId: acc1.id,
                uid: 10,
                subject: 'Unread in Acc1',
                isRead: false,
              ),
              MailMessage(
                id: 'acc1_trash_read',
                accountId: acc1.id,
                threadId: 'thr_trash',
                remoteFolder: '[Gmail]/Trash',
                remoteUid: 5,
                folder: MailFolder.trash,
                fromName: 'Москвёнок',
                fromEmail: 'moskvenok@mos.ru',
                subject: 'Вход в школу (прочитано)',
                bodyText: 'Body',
                snippet: 'Snippet',
                receivedAtMs: 1700000000000,
                isRead: true,
                attachmentsV2Checked: true,
              ),
              _msg(
                id: 'acc2_read',
                accountId: acc2.id,
                uid: 20,
                subject: 'Read Email in Acc2',
                isRead: true,
              ),
            ],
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
              theme: buildMailWingTheme(),
              home: const MailShellScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Enable Unread filter in Inbox
        await tester.tap(find.text('Непрочитанные').first);
        await tester.pumpAndSettle();
        expect(find.text('Read Email in Acc2'), findsNothing);

        // Switch to Trash -> Unread filter auto-resets so read Trash email shows!
        await tester.tap(find.text('Корзина').first);
        await tester.pumpAndSettle();
        expect(find.text('Вход в школу (прочитано)'), findsWidgets);

        // Return to Inbox, enable Unread again, then switch to Account Two -> resets to All!
        await tester.tap(find.text('Входящие').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Непрочитанные').first);
        await tester.pumpAndSettle();
        expect(find.text('Read Email in Acc2'), findsNothing);

        await tester.tap(find.text('Все ящики'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Account Two'));
        await tester.pumpAndSettle();

        expect(find.text('Read Email in Acc2'), findsWidgets);
      },
    );

    testWidgets(
      'Restoring Trash message via banner/toolbar, bulk selection bar, and context menu moves it to Inbox',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        ReadingPane.skipBootCooldownForTests = true;
        addTearDown(() => ReadingPane.skipBootCooldownForTests = false);

        final acc1 = _acc('acc_1', 'Account One', 'acc1@gmail.com');
        final engine = _ControllableLoadOlderEngine();

        final t1 = MailMessage(
          id: 'trash_1',
          accountId: acc1.id,
          threadId: 'thr_1',
          remoteFolder: '[Gmail]/Trash',
          remoteUid: 101,
          folder: MailFolder.trash,
          fromName: 'Billing Service',
          fromEmail: 'support@example.com',
          subject: 'Обращение в службу поддержки',
          bodyText: 'Заявка на поддержку сервиса.',
          snippet: 'Заявка на поддержку сервиса',
          receivedAtMs: 1700000003000,
          isRead: false,
          attachmentsV2Checked: true,
        );
        final t2 = MailMessage(
          id: 'trash_2',
          accountId: acc1.id,
          threadId: 'thr_2',
          remoteFolder: '[Gmail]/Trash',
          remoteUid: 102,
          folder: MailFolder.trash,
          fromName: 'Москвёнок',
          fromEmail: 'moskvenok@mos.ru',
          subject: 'Вход в школу',
          bodyText: 'Ребенок вошел в школу.',
          snippet: 'Ребенок вошел в школу',
          receivedAtMs: 1700000002000,
          isRead: true,
          attachmentsV2Checked: true,
        );
        final t3 = MailMessage(
          id: 'trash_3',
          accountId: acc1.id,
          threadId: 'thr_3',
          remoteFolder: '[Gmail]/Trash',
          remoteUid: 103,
          folder: MailFolder.trash,
          fromName: 'GitHub',
          fromEmail: 'noreply@github.com',
          subject: 'Security alert',
          bodyText: 'Security details.',
          snippet: 'Security details',
          receivedAtMs: 1700000001000,
          isRead: true,
          attachmentsV2Checked: true,
        );

        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: engine,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc1],
            messages: [t1, t2, t3],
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
              theme: buildMailWingTheme(),
              home: const MailShellScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Navigate to Trash
        await tester.tap(find.text('Корзина').first);
        await tester.pumpAndSettle();

        // Open first Trash message -> both toolbar and banner restore buttons appear
        await tester.tap(find.text('Обращение в службу поддержки').first);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('toolbar_restore_trash_btn')), findsOneWidget);
        expect(find.byKey(const Key('trash_banner_restore_btn')), findsOneWidget);

        // 1) Restore single message via banner button
        await tester.tap(find.byKey(const Key('trash_banner_restore_btn')));
        await tester.pumpAndSettle();
        expect(
          notifier.state.messages.firstWhere((m) => m.id == 'trash_1').folder,
          MailFolder.inbox,
        );
        expect(
          engine.movedBatches.any(
            (b) => b.$1.contains('trash_1') && b.$2 == MailFolder.inbox,
          ),
          isTrue,
        );

        // 2) Right-click context menu on trash_2 -> 'Восстановить во Входящие'
        final t2Finder = find.text('Вход в школу').first;
        final t2Center = tester.getCenter(t2Finder);
        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await gesture.addPointer(location: t2Center);
        await gesture.down(t2Center);
        await tester.pump();
        await gesture.up();
        await gesture.removePointer();
        await tester.pumpAndSettle();

        final menuRestoreItem = find.descendant(
          of: find.byType(PopupMenuItem<String>),
          matching: find.text('Восстановить во Входящие'),
        );
        expect(menuRestoreItem, findsOneWidget);
        await tester.tap(menuRestoreItem);
        await tester.pumpAndSettle();
        expect(
          notifier.state.messages.firstWhere((m) => m.id == 'trash_2').folder,
          MailFolder.inbox,
        );

        // 3) Put trash_1 & trash_2 back into Trash briefly, select all with Ctrl+A, and bulk restore
        await notifier.bulkMoveToFolder(const {'trash_1', 'trash_2'}, MailFolder.trash);
        await tester.pumpAndSettle();

        // Focus list item and press Ctrl+A to select all Trash messages
        await tester.tap(find.text('Security alert').first);
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('desktop_bulk_restore_trash_btn')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('desktop_bulk_restore_trash_btn')));
        await tester.pumpAndSettle();

        expect(
          notifier.state.messages.where((m) => m.folder == MailFolder.inbox).length,
          3,
        );
        expect(
          notifier.state.messages.where((m) => m.folder == MailFolder.trash),
          isEmpty,
        );
      },
    );

    testWidgets(
      'Delete opens bulk confirm dialog, Escape closes dialog preserving selection, Enter confirms delete',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        ReadingPane.skipBootCooldownForTests = true;
        addTearDown(() => ReadingPane.skipBootCooldownForTests = false);

        final acc1 = _acc('acc_1', 'Account One', 'acc1@gmail.com');
        final engine = _ControllableLoadOlderEngine();

        final m1 = MailMessage(
          id: 'inbox_del_1',
          accountId: acc1.id,
          threadId: 'thr_del_1',
          remoteFolder: 'INBOX',
          remoteUid: 201,
          folder: MailFolder.inbox,
          fromName: 'Sender One',
          fromEmail: 'one@example.com',
          subject: 'First message to delete',
          bodyText: 'First body.',
          snippet: 'First body',
          receivedAtMs: 1700000002000,
          isRead: false,
          attachmentsV2Checked: true,
        );
        final m2 = MailMessage(
          id: 'inbox_del_2',
          accountId: acc1.id,
          threadId: 'thr_del_2',
          remoteFolder: 'INBOX',
          remoteUid: 202,
          folder: MailFolder.inbox,
          fromName: 'Sender Two',
          fromEmail: 'two@example.com',
          subject: 'Second message to delete',
          bodyText: 'Second body.',
          snippet: 'Second body',
          receivedAtMs: 1700000001000,
          isRead: true,
          attachmentsV2Checked: true,
        );

        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: engine,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc1],
            messages: [m1, m2],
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
              theme: buildMailWingTheme(),
              home: const MailShellScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Click first message and press Ctrl+A to select both
        await tester.tap(find.text('First message to delete').first);
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        expect(find.text('Выбрано: 2'), findsOneWidget);

        // Press Delete -> confirmation dialog opens with focused Delete button
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();
        expect(find.text('Удалить письма (2)?'), findsOneWidget);
        expect(find.byKey(const Key('confirm_bulk_delete_btn')), findsOneWidget);

        // Press Escape -> dialog closes, selection is preserved, emails stay in Inbox
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('Удалить письма (2)?'), findsNothing);
        expect(find.text('Выбрано: 2'), findsOneWidget);
        expect(
          notifier.state.messages.where((m) => m.folder == MailFolder.inbox).length,
          2,
        );

        // Press Delete again, then Enter -> confirms delete and moves both to Trash
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();
        expect(find.text('Удалить письма (2)?'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.text('Удалить письма (2)?'), findsNothing);
        expect(
          notifier.state.messages.where((m) => m.folder == MailFolder.trash).length,
          2,
        );
        expect(
          notifier.state.messages.where((m) => m.folder == MailFolder.inbox),
          isEmpty,
        );
      },
    );
  });

  group('loadAllMailboxHistory full-mailbox sync', () {
    test(
      'Downloads all 6 system folders and custom labels including empty ones, deduplicates All Mail, removes 200-batch cap, and isolates folder failures',
      () async {
        final acc = _acc('acc_full', 'Full Account', 'full@gmail.com');

        // Store mock server messages per remote path
        final serverByPath = <String, List<MailMessage>>{
          'INBOX': [
            for (var uid = 1; uid <= 210; uid++)
              MailMessage(
                id: 'srv_in_$uid',
                accountId: acc.id,
                threadId: 'thr_in_$uid',
                remoteFolder: 'INBOX',
                remoteUid: uid,
                messageIdHeader: '<in-$uid@gmail.com>',
                folder: MailFolder.inbox,
                fromName: 'Sender',
                fromEmail: 'in$uid@example.com',
                subject: 'Inbox #$uid',
                bodyText: 'Body $uid',
                snippet: 'Body $uid',
                receivedAtMs: 1700000000000 + uid * 1000,
                attachmentsV2Checked: true,
              ),
          ],
          '[Gmail]/Sent Mail': [
            MailMessage(
              id: 'srv_sent_5',
              accountId: acc.id,
              threadId: 'thr_sent_5',
              remoteFolder: '[Gmail]/Sent Mail',
              remoteUid: 5,
              messageIdHeader: '<sent-5@gmail.com>',
              folder: MailFolder.sent,
              fromName: 'Me',
              fromEmail: 'full@gmail.com',
              subject: 'Sent #5',
              bodyText: 'Sent body',
              snippet: 'Sent body',
              receivedAtMs: 1700000500000,
              attachmentsV2Checked: true,
            ),
          ],
          '[Gmail]/Drafts': [
            MailMessage(
              id: 'srv_draft_1',
              accountId: acc.id,
              threadId: 'thr_draft_1',
              remoteFolder: '[Gmail]/Drafts',
              remoteUid: 1,
              messageIdHeader: '<draft-1@gmail.com>',
              folder: MailFolder.drafts,
              fromName: 'Me',
              fromEmail: 'full@gmail.com',
              subject: 'Draft #1',
              bodyText: 'Draft body',
              snippet: 'Draft body',
              receivedAtMs: 1700000600000,
              attachmentsV2Checked: true,
            ),
          ],
          '[Gmail]/Trash': [
            MailMessage(
              id: 'srv_trash_2',
              accountId: acc.id,
              threadId: 'thr_trash_2',
              remoteFolder: '[Gmail]/Trash',
              remoteUid: 2,
              messageIdHeader: '<trash-2@gmail.com>',
              folder: MailFolder.trash,
              fromName: 'Old',
              fromEmail: 'old@example.com',
              subject: 'Trash #2',
              bodyText: 'Trash body',
              snippet: 'Trash body',
              receivedAtMs: 1700000700000,
              attachmentsV2Checked: true,
            ),
          ],
          '[Gmail]/Spam': [], // Empty on server -> should still mark complete
          '[Gmail]/All Mail': [
            // Duplicate Message-ID already in Inbox -> should be deduplicated
            MailMessage(
              id: 'srv_all_dup',
              accountId: acc.id,
              threadId: 'thr_all_dup',
              remoteFolder: '[Gmail]/All Mail',
              remoteUid: 10,
              messageIdHeader: '<in-50@gmail.com>',
              folder: MailFolder.archive,
              fromName: 'Sender',
              fromEmail: 'in50@example.com',
              subject: 'Inbox #50 duplicate',
              bodyText: 'Dup',
              snippet: 'Dup',
              receivedAtMs: 1700000050000,
              attachmentsV2Checked: true,
            ),
            // Archive-only email -> should be kept
            MailMessage(
              id: 'srv_all_only',
              accountId: acc.id,
              threadId: 'thr_all_only',
              remoteFolder: '[Gmail]/All Mail',
              remoteUid: 3,
              messageIdHeader: '<archive-only-3@gmail.com>',
              folder: MailFolder.archive,
              fromName: 'Archived Sender',
              fromEmail: 'arch@example.com',
              subject: 'Archived #3',
              bodyText: 'Archived only',
              snippet: 'Archived only',
              receivedAtMs: 1700000800000,
              attachmentsV2Checked: true,
            ),
          ],
          'Projects': [
            MailMessage(
              id: 'srv_label_1',
              accountId: acc.id,
              threadId: 'thr_label_1',
              remoteFolder: 'Projects',
              remoteUid: 7,
              messageIdHeader: '<proj-7@gmail.com>',
              folder: MailFolder.custom,
              fromName: 'Client',
              fromEmail: 'client@example.com',
              subject: 'Label Projects #7',
              bodyText: 'Label body',
              snippet: 'Label body',
              receivedAtMs: 1700000900000,
              attachmentsV2Checked: true,
            ),
          ],
        };

        final engine = _FullMailboxMockEngine(
          serverByPath: serverByPath,
          customFolders: const [
            MailCustomFolder(path: 'Projects', name: 'Projects'),
          ],
          transientFailPaths: {'[Gmail]/Drafts'},
        );

        // Start with ONLY UID 210 cached in Inbox; all other folders completely empty locally!
        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: engine,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            messages: [serverByPath['INBOX']!.last],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
          ),
        );

        // batchSize: 1 forces > 205 batches on Inbox (UIDs 209..1 = 209 batches)
        final added = await notifier.loadAllMailboxHistory(
          accountId: acc.id,
          batchSize: 1,
        );

        // Expect: 209 (Inbox) + 1 (Sent) + 1 (Drafts after transient retry)
        //       + 1 (Trash) + 0 (Spam) + 1 (Archive non-dup) + 1 (Projects) = 214
        expect(added, 214);
        expect(
          notifier.state.messages
              .where((m) => m.folder == MailFolder.inbox)
              .length,
          210,
        );
        expect(
          notifier.state.messages
              .where((m) => m.folder == MailFolder.sent)
              .length,
          1,
        );
        expect(
          notifier.state.messages
              .where((m) => m.folder == MailFolder.drafts)
              .length,
          1,
        );
        expect(
          notifier.state.messages
              .where((m) => m.folder == MailFolder.trash)
              .length,
          1,
        );
        // Archive duplicate of <in-50@gmail.com> must NOT be added
        expect(
          notifier.state.messages
              .where((m) => m.folder == MailFolder.archive)
              .length,
          1,
        );
        expect(
          notifier.state.messages
              .where((m) => m.serverLabels.contains('Projects'))
              .length,
          1,
        );
        expect(
          notifier.state.isFullMailboxHistoryComplete(accountId: acc.id),
          isTrue,
        );
        expect(engine.draftAttempts, 2);

        // Now verify persistent folder failure does NOT mark failed folder complete
        // while still completing all healthy folders.
        final engineWithHardFail = _FullMailboxMockEngine(
          serverByPath: serverByPath,
          customFolders: const [
            MailCustomFolder(path: 'Projects', name: 'Projects'),
          ],
          permanentFailPaths: {'[Gmail]/Trash'},
        );
        final notifier2 = MailStoreNotifier(
          autoLoad: false,
          mailEngine: engineWithHardFail,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            messages: [serverByPath['INBOX']!.last],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
          ),
        );

        final added2 = await notifier2.loadAllMailboxHistory(
          accountId: acc.id,
          batchSize: 50,
        );
        expect(added2, 213); // everything except Trash
        expect(
          notifier2.state.isFolderHistoryComplete(
            accountId: acc.id,
            folder: MailFolder.inbox,
          ),
          isTrue,
        );
        expect(
          notifier2.state.isFolderHistoryComplete(
            accountId: acc.id,
            folder: MailFolder.trash,
          ),
          isFalse,
        );
        expect(
          notifier2.state.isFullMailboxHistoryComplete(accountId: acc.id),
          isFalse,
        );
      },
    );
  });
}

class _FullMailboxMockEngine extends MailEngineService {
  final Map<String, List<MailMessage>> serverByPath;
  final List<MailCustomFolder> customFolders;
  final Set<String> transientFailPaths;
  final Set<String> permanentFailPaths;
  int draftAttempts = 0;
  final Set<String> _alreadyFailedOnce = {};

  _FullMailboxMockEngine({
    required this.serverByPath,
    this.customFolders = const [],
    this.transientFailPaths = const {},
    this.permanentFailPaths = const {},
  });

  @override
  Future<List<MailCustomFolder>> listCustomFoldersOnly(
    MailAccount account,
  ) async =>
      customFolders;

  @override
  Future<SyncResult> loadOlderForFolder(
    MailAccount account, {
    required MailFolder folder,
    required String? preferredRemoteFolder,
    required int beforeUid,
    int count = 100,
  }) async {
    final path = preferredRemoteFolder ??
        switch (folder) {
          MailFolder.inbox => 'INBOX',
          MailFolder.sent => '[Gmail]/Sent Mail',
          MailFolder.drafts => '[Gmail]/Drafts',
          MailFolder.trash => '[Gmail]/Trash',
          MailFolder.spam => '[Gmail]/Spam',
          MailFolder.archive => '[Gmail]/All Mail',
          _ => '',
        };

    if (path == '[Gmail]/Drafts') {
      draftAttempts++;
    }
    if (permanentFailPaths.contains(path)) {
      throw const SocketException('Simulated persistent folder timeout');
    }
    if (transientFailPaths.contains(path) && !_alreadyFailedOnce.contains(path)) {
      _alreadyFailedOnce.add(path);
      throw const SocketException('Simulated transient folder error');
    }

    final all = (serverByPath[path] ?? const [])
        .where((m) => beforeUid == 0 || m.remoteUid < beforeUid)
        .toList()
      ..sort((a, b) => a.remoteUid.compareTo(b.remoteUid));
    if (all.isEmpty) {
      return SyncResult(
        updatedAccount: account,
        newMessages: const [],
        foldersChecked: [path],
      );
    }
    final sliceStart = (all.length - count).clamp(0, all.length);
    final batch = all.sublist(sliceStart).reversed.toList();
    return SyncResult(
      updatedAccount: account,
      newMessages: batch,
      foldersChecked: [path],
    );
  }
}
