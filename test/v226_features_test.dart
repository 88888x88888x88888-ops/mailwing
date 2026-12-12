import 'dart:async';
import 'dart:convert';

import 'package:enough_mail/enough_mail.dart' hide MailAccount;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mailwing/models/mail_models.dart';
import 'package:mailwing/screens/mail_shell_screen.dart';
import 'package:mailwing/services/ai_assistant_service.dart';
import 'package:mailwing/services/mail_engine_service.dart';
import 'package:mailwing/services/mail_store.dart';
import 'package:mailwing/services/message_matcher.dart';
import 'package:mailwing/theme/app_theme.dart';
import 'package:mailwing/widgets/reading_pane.dart';

class _BatchCountingMailEngine extends MailEngineService {
  int singleMoveCalls = 0;
  int singleDeleteCalls = 0;
  int singleFlagCalls = 0;

  final List<List<MailMessage>> batchMoveCalls = [];
  final List<MailFolder> batchMoveTargets = [];
  final List<List<MailMessage>> batchDeleteCalls = [];
  final List<List<MailMessage>> batchFlagCalls = [];

  @override
  Future<({String remoteFolder, int remoteUid})?> syncMoveToFolder(
    MailAccount account,
    MailMessage message,
    MailFolder targetFolder,
  ) async {
    singleMoveCalls++;
    return null;
  }

  @override
  Future<List<({String messageId, String remoteFolder, int remoteUid})>>
      syncMoveBatchToFolder(
    MailAccount account,
    List<MailMessage> messages,
    MailFolder targetFolder,
  ) async {
    batchMoveCalls.add(List<MailMessage>.from(messages));
    batchMoveTargets.add(targetFolder);
    return [
      for (final m in messages)
        (
          messageId: m.id,
          remoteFolder: targetFolder == MailFolder.trash
              ? '[Gmail]/Trash'
              : '[Gmail]/All Mail',
          remoteUid: 0,
        ),
    ];
  }

  @override
  Future<void> syncPermanentDelete(
    MailAccount account,
    MailMessage message,
  ) async {
    singleDeleteCalls++;
  }

  @override
  Future<void> syncPermanentDeleteBatch(
    MailAccount account,
    List<MailMessage> messages,
  ) async {
    batchDeleteCalls.add(List<MailMessage>.from(messages));
  }

  @override
  Future<void> syncFlags(
    MailAccount account,
    MailMessage message, {
    bool? isRead,
    bool? isStarred,
  }) async {
    singleFlagCalls++;
  }

  @override
  Future<void> syncFlagsBatch(
    MailAccount account,
    List<MailMessage> messages, {
    bool? isRead,
    bool? isStarred,
  }) async {
    batchFlagCalls.add(List<MailMessage>.from(messages));
  }
}

MailMessage _makeMsg({
  required String id,
  required String fromEmail,
  required String subject,
  MailFolder folder = MailFolder.inbox,
  int remoteUid = 0,
  bool attachmentsV2Checked = false,
}) {
  return MailMessage(
    id: id,
    accountId: 'acc_test',
    threadId: 'thr_$id',
    remoteUid: remoteUid,
    folder: folder,
    fromName: fromEmail,
    fromEmail: fromEmail,
    subject: subject,
    bodyText: 'Body for $id',
    snippet: 'Snippet for $id',
    receivedAtMs: 1700000000000,
    attachmentsV2Checked: attachmentsV2Checked,
  );
}

void main() {
  group('MailEngineService.extractAttachmentParts', () {
    test('extracts headerless multipart/mixed & inline camera JPEGs without throwing', () {
      final jpegBytes = Uint8List.fromList(
        List<int>.generate(1024, (i) => i % 251),
      );
      final b64 = base64Encode(jpegBytes);
      final rawMime = [
        'From: NAS Camera <nas@example.com>',
        'To: user@example.com',
        'Subject: IP Cam 247 Camera cam01 has detected motion',
        'MIME-Version: 1.0',
        'Content-Type: multipart/mixed; boundary="BOUND_CAM"',
        '',
        '--BOUND_CAM',
        'Content-Type: text/plain; charset=utf-8',
        '',
        'Motion detected.',
        '--BOUND_CAM',
        'Content-Type: image/jpeg; name="cam01_1.jpg"',
        'Content-Transfer-Encoding: base64',
        '',
        b64,
        '--BOUND_CAM',
        'Content-Type: image/jpeg',
        'Content-Disposition: inline',
        'Content-ID: <snap_2>',
        'Content-Transfer-Encoding: base64',
        '',
        b64,
        '--BOUND_CAM',
        'Content-Type: application/pdf; name="report.pdf"',
        'Content-Disposition: attachment; filename="report.pdf"',
        'Content-Transfer-Encoding: base64',
        '',
        b64,
        '--BOUND_CAM--',
      ].join('\r\n');

      final mime = MimeMessage.parseFromText(rawMime);
      final extracted = MailEngineService.extractAttachmentParts(mime);

      expect(extracted.length, 3);
      expect(extracted.where((e) => e.mimeType == 'image/jpeg').length, 2);
      expect(
        extracted.any(
          (e) => e.mimeType == 'application/pdf' && e.filename == 'report.pdf',
        ),
        isTrue,
      );
      expect(extracted.any((e) => e.contentId == 'snap_2'), isTrue);
    });

    test('ignores text/plain and text/html body parts while extracting media & attachments', () {
      final largeBytes = Uint8List.fromList(List<int>.filled(1024, 2));
      final rawMime = [
        'From: Newsletter <news@example.com>',
        'To: user@example.com',
        'Subject: Digest',
        'MIME-Version: 1.0',
        'Content-Type: multipart/related; boundary="REL_BOUND"',
        '',
        '--REL_BOUND',
        'Content-Type: text/html; charset=utf-8',
        '',
        '<img src="cid:hero">',
        '--REL_BOUND',
        'Content-Type: text/plain; charset=utf-8',
        '',
        'Plain text',
        '--REL_BOUND',
        'Content-Type: image/jpeg',
        'Content-Disposition: inline',
        'Content-ID: <hero>',
        'Content-Transfer-Encoding: base64',
        '',
        base64Encode(largeBytes),
        '--REL_BOUND--',
      ].join('\r\n');

      final mime = MimeMessage.parseFromText(rawMime);
      final extracted = MailEngineService.extractAttachmentParts(mime);

      expect(extracted.length, 1);
      expect(extracted.single.contentId, 'hero');
      expect(extracted.single.isInline, isTrue);
    });
  });

  group('MailEngineService.isSystemOrInternalMailbox', () {
    Mailbox makeMailbox(
      String encodedName,
      String encodedPath, {
      List<MailboxFlag> flags = const [],
    }) {
      return Mailbox(
        encodedName: encodedName,
        encodedPath: encodedPath,
        flags: List<MailboxFlag>.from(flags),
        pathSeparator: '/',
      );
    }

    test('filters Gmail and RFC special-use system folders', () {
      expect(
        MailEngineService.isSystemOrInternalMailbox(
          makeMailbox('INBOX', 'INBOX', flags: [MailboxFlag.inbox]),
        ),
        isTrue,
      );
      expect(
        MailEngineService.isSystemOrInternalMailbox(
          makeMailbox('[Gmail]', '[Gmail]', flags: [MailboxFlag.noSelect]),
        ),
        isTrue,
      );
      expect(
        MailEngineService.isSystemOrInternalMailbox(
          makeMailbox('All Mail', '[Gmail]/All Mail', flags: [MailboxFlag.all]),
        ),
        isTrue,
      );
      expect(
        MailEngineService.isSystemOrInternalMailbox(
          makeMailbox('Sent', '[Gmail]/Sent Mail', flags: [MailboxFlag.sent]),
        ),
        isTrue,
      );
      expect(
        MailEngineService.isSystemOrInternalMailbox(
          makeMailbox('Trash', '[Gmail]/Trash', flags: [MailboxFlag.trash]),
        ),
        isTrue,
      );
      expect(
        MailEngineService.isSystemOrInternalMailbox(
          makeMailbox('UnknownSub', '[Gmail]/Important'),
        ),
        isTrue,
      );
    });

    test('preserves user custom labels including nested and Cyrillic folders', () {
      expect(
        MailEngineService.isSystemOrInternalMailbox(
          makeMailbox('IP Cam 247', 'IP Cam 247'),
        ),
        isFalse,
      );
      expect(
        MailEngineService.isSystemOrInternalMailbox(
          makeMailbox('Projects', 'Work/Projects'),
        ),
        isFalse,
      );
      expect(
        MailEngineService.isSystemOrInternalMailbox(
          makeMailbox('&BBoEMAQ8BDUEQAQ7-', '&BBoEMAQ8BDUEQAQ7-'),
        ),
        isFalse,
      );
    });
  });

  group('message_matcher helpers', () {
    test('normalizes reply/forward prefixes for similarity matching', () {
      expect(
        normalizeSubjectForGrouping('Re: Fwd: [192.168.1.9] Container stopped'),
        '[192.168.1.9] container stopped',
      );
      expect(
        normalizeSubjectForGrouping('Ответ: Пересл: Alert'),
        'alert',
      );
    });

    test('finds all similar burst alerts and same-sender messages', () {
      final msgs = [
        _makeMsg(
          id: '1',
          fromEmail: 'alerts@nas.local',
          subject: '[192.168.1.9] Container ollama stopped unexpectedly',
        ),
        _makeMsg(
          id: '2',
          fromEmail: 'ALERTS@nas.local',
          subject: 'Re: [192.168.1.9] Container ollama stopped unexpectedly',
        ),
        _makeMsg(
          id: '3',
          fromEmail: 'alerts@nas.local',
          subject: 'Monthly storage health report',
        ),
        _makeMsg(
          id: '4',
          fromEmail: 'other@example.com',
          subject: '[192.168.1.9] Container ollama stopped unexpectedly',
        ),
      ];

      expect(findSimilarMessageIds(msgs[0], msgs), equals({'1', '2'}));
      expect(findSameSenderMessageIds(msgs[0], msgs), equals({'1', '2', '3'}));
    });
  });

  group('MailMessage.attachmentsV2Checked serialization', () {
    test('persists attachmentsV2Checked in JSON and copyWith', () {
      final base = _makeMsg(
        id: 'm1',
        fromEmail: 'cam@example.com',
        subject: 'Snap',
      );
      expect(base.attachmentsV2Checked, isFalse);

      final updated = base.copyWith(attachmentsV2Checked: true);
      expect(updated.attachmentsV2Checked, isTrue);

      final restored = MailMessage.fromJson(updated.toJson());
      expect(restored.attachmentsV2Checked, isTrue);
    });
  });

  group('IMAP UID chunking & bulk operation batching', () {
    test('chunkUids deduplicates, skips non-positive IDs, and splits 191 UIDs into [100, 91]', () {
      expect(MailEngineService.chunkUids(const []), isEmpty);
      expect(MailEngineService.chunkUids(const [0, -5]), isEmpty);
      expect(
        MailEngineService.chunkUids(const [5, 0, 5, 10, -1, 10, 20]),
        equals(const [
          [5, 10, 20],
        ]),
      );

      final uids191 = List<int>.generate(191, (i) => i + 1);
      final chunks = MailEngineService.chunkUids(uids191);
      expect(chunks.length, 2);
      expect(chunks[0].length, 100);
      expect(chunks[1].length, 91);
    });

    test('bulkDeleteMessages & bulkSetStarMessages for 191 messages invoke 1 batch call per account', () async {
      final engine = _BatchCountingMailEngine();
      final acc = MailAccount(
        id: 'acc_test',
        providerId: 'gmail',
        name: 'Gmail',
        email: 'user@gmail.com',
        colorHex: '#38BDF8',
        imapHost: 'imap.gmail.com',
        smtpHost: 'smtp.gmail.com',
        username: 'user@gmail.com',
        isDemo: false,
      );

      final inboxMsgs = List<MailMessage>.generate(
        191,
        (i) => _makeMsg(
          id: 'm_$i',
          fromEmail: 'nas@example.com',
          subject: 'Container alert #$i',
          folder: MailFolder.inbox,
          remoteUid: 1000 + i,
        ),
      );

      final notifier = MailStoreNotifier(
        autoLoad: false,
        mailEngine: engine,
        initialState: MailStoreState(
          initialized: true,
          accounts: [acc],
          messages: inboxMsgs,
        ),
      );
      addTearDown(notifier.dispose);

      final ids = inboxMsgs.map((m) => m.id).toSet();

      // Bulk star updates all 191 via 1 syncFlagsBatch call (not 191 calls)
      await notifier.bulkSetStarMessages(ids, true);
      await Future<void>.delayed(Duration.zero);
      expect(engine.singleFlagCalls, 0);
      expect(engine.batchFlagCalls.length, 1);
      expect(engine.batchFlagCalls.single.length, 191);

      // Moving 191 messages to Trash invokes 1 syncMoveBatchToFolder call
      final trashed = await notifier.bulkDeleteMessages(ids);
      await Future<void>.delayed(Duration.zero);
      expect(trashed, 191);
      expect(engine.singleMoveCalls, 0);
      expect(engine.batchMoveCalls.length, 1);
      expect(engine.batchMoveCalls.single.length, 191);
      expect(engine.batchMoveTargets.single, MailFolder.trash);
      expect(
        notifier.state.messages.every((m) => m.folder == MailFolder.trash),
        isTrue,
      );

      // Permanently deleting 191 Trash messages invokes 1 syncPermanentDeleteBatch call
      final purged = await notifier.bulkDeleteMessages(ids);
      await Future<void>.delayed(Duration.zero);
      expect(purged, 191);
      expect(engine.singleDeleteCalls, 0);
      expect(engine.batchDeleteCalls.length, 1);
      expect(engine.batchDeleteCalls.single.length, 191);
      expect(notifier.state.messages, isEmpty);
    });
  });

  group('ReadingPane attachments refetch indicator', () {
    testWidgets('shows loading banner while refetching attachments from server and hides on completion', (tester) async {
      final acc = MailAccount(
        id: 'acc_test',
        providerId: 'gmail',
        name: 'Gmail',
        email: 'user@gmail.com',
        colorHex: '#38BDF8',
        imapHost: 'imap.gmail.com',
        smtpHost: 'smtp.gmail.com',
        username: 'user@gmail.com',
        isDemo: false,
      );
      final camMsg = _makeMsg(
        id: 'cam_1',
        fromEmail: 'nas@example.com',
        subject: 'IP Cam 247 Camera cam01 has detected motion',
        remoteUid: 42,
      );

      Widget buildPane({required bool refetching}) => MaterialApp(
            theme: buildMailWingTheme(),
            home: Scaffold(
              body: ReadingPane(
                message: camMsg,
                account: acc,
                isRu: true,
                blockRemoteImagesGlobal: true,
                aiEnabled: false,
                isRefetchingFromServer: refetching,
                onToggleStar: () {},
                onToggleRead: () {},
                onArchive: () {},
                onDelete: () {},
                onSnooze: (_) {},
                onAllowRemoteImages: () {},
                onRunAiSummary: (_) async => null,
                onGenerateAiReply: (_, _, _) async =>
                    const AiComposeActionResult(
                  text: '',
                  poweredBy: 'local-nlp',
                ),
                onSendQuickReply: (_) {},
                onOpenFullReply: ({prefillBody, replyAll = false}) {},
                onForward: () {},
                onRefetchFromServer: () async {},
              ),
            ),
          );

      await tester.pumpWidget(buildPane(refetching: true));
      await tester.pump();
      expect(
        find.byKey(const Key('attachments_loading_banner')),
        findsOneWidget,
      );

      await tester.pumpWidget(buildPane(refetching: false));
      await tester.pump();
      expect(
        find.byKey(const Key('attachments_loading_banner')),
        findsNothing,
      );
    });
  });

  group('IMAP server label mapping & badges', () {
    test('applyServerLabelMap tags matching Message-IDs case-insensitively without duplicates', () {
      final inboxCam = MailMessage(
        id: 'm1',
        accountId: 'acc_test',
        threadId: 't1',
        messageIdHeader: '<CAM-01@Synology.LOCAL>',
        fromName: 'NAS',
        fromEmail: 'nas@example.com',
        subject: 'IP Cam 247 Camera cam01 has detected motion',
        bodyText: 'Motion',
        snippet: 'Motion',
        receivedAtMs: 1700000000000,
      );
      final otherAcc = MailMessage(
        id: 'm2',
        accountId: 'acc_other',
        threadId: 't2',
        messageIdHeader: '<cam-01@synology.local>',
        fromName: 'NAS',
        fromEmail: 'nas@example.com',
        subject: 'Other account copy',
        bodyText: 'Motion',
        snippet: 'Motion',
        receivedAtMs: 1700000000000,
      );
      final unmatched = MailMessage(
        id: 'm3',
        accountId: 'acc_test',
        threadId: 't3',
        messageIdHeader: '<unrelated@example.com>',
        fromName: 'Other',
        fromEmail: 'other@example.com',
        subject: 'Receipt',
        bodyText: 'Hi',
        snippet: 'Hi',
        receivedAtMs: 1700000000000,
      );

      final updated = MailStoreNotifier.applyServerLabelMap(
        [inboxCam, otherAcc, unmatched],
        accountId: 'acc_test',
        labelMessageIds: {
          'IP Cam 247': {'<cam-01@synology.local>'},
        },
      );

      expect(updated[0].serverLabels, equals(['IP Cam 247']));
      expect(updated[1].serverLabels, isEmpty);
      expect(updated[2].serverLabels, isEmpty);

      // Re-applying same label map produces no duplicate entries
      final again = MailStoreNotifier.applyServerLabelMap(
        updated,
        accountId: 'acc_test',
        labelMessageIds: {
          'IP Cam 247': {'<cam-01@synology.local>'},
        },
      );
      expect(again[0].serverLabels, equals(['IP Cam 247']));
    });

    testWidgets('ReadingPane displays assigned server label pills', (tester) async {
      final acc = MailAccount(
        id: 'acc_test',
        providerId: 'gmail',
        name: 'Gmail',
        email: 'user@gmail.com',
        colorHex: '#38BDF8',
        imapHost: 'imap.gmail.com',
        smtpHost: 'smtp.gmail.com',
        username: 'user@gmail.com',
        isDemo: false,
        customFolders: const [
          MailCustomFolder(path: 'Work/IP Cam 247', name: 'IP Cam 247'),
        ],
      );
      final camMsg = MailMessage(
        id: 'cam_lbl',
        accountId: 'acc_test',
        threadId: 't_cam',
        fromName: 'NAS',
        fromEmail: 'nas@example.com',
        subject: 'IP Cam 247 Camera cam01 has detected motion',
        bodyText: 'Motion detected',
        snippet: 'Motion detected',
        receivedAtMs: 1700000000000,
        serverLabels: const ['Work/IP Cam 247'],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildMailWingTheme(),
          home: Scaffold(
            body: ReadingPane(
              message: camMsg,
              account: acc,
              isRu: true,
              blockRemoteImagesGlobal: true,
              aiEnabled: false,
              onToggleStar: () {},
              onToggleRead: () {},
              onArchive: () {},
              onDelete: () {},
              onSnooze: (_) {},
              onAllowRemoteImages: () {},
              onRunAiSummary: (_) async => null,
              onGenerateAiReply: (_, _, _) async =>
                  const AiComposeActionResult(
                text: '',
                poweredBy: 'local-nlp',
              ),
              onSendQuickReply: (_) {},
              onOpenFullReply: ({prefillBody, replyAll = false}) {},
              onForward: () {},
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('reading_server_labels')), findsOneWidget);
      expect(find.text('IP Cam 247'), findsOneWidget);
    });

    testWidgets(
      'Sidebar custom labels show real total/unread counts and account badge circle instead of (888) suffix',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        ReadingPane.skipBootCooldownForTests = true;
        addTearDown(() => ReadingPane.skipBootCooldownForTests = false);

        final acc1 = MailAccount(
          id: 'acc_1',
          providerId: 'gmail',
          name: '88888',
          email: '88888@gmail.com',
          colorHex: '#65A30D',
          badgeLabel: '888',
          imapHost: 'imap.gmail.com',
          smtpHost: 'smtp.gmail.com',
          username: '88888@gmail.com',
          isDemo: false,
          customFolders: const [
            MailCustomFolder(
              path: 'Supabase',
              name: 'Supabase',
              totalCount: 14,
              unreadCount: 0,
            ),
            MailCustomFolder(
              path: 'IP Cam 247',
              name: 'IP Cam 247',
              totalCount: 14,
              unreadCount: 3,
            ),
          ],
        );
        final acc2 = MailAccount(
          id: 'acc_2',
          providerId: 'yandex',
          name: 'Work',
          email: 'work@yandex.ru',
          colorHex: '#38BDF8',
          badgeLabel: 'WRK',
          imapHost: 'imap.yandex.ru',
          smtpHost: 'smtp.yandex.ru',
          username: 'work@yandex.ru',
          isDemo: false,
        );
        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: _BatchCountingMailEngine(),
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc1, acc2],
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

        expect(find.text('Supabase (888)'), findsNothing);
        expect(find.text('IP Cam 247 (888)'), findsNothing);
        expect(find.text('Supabase'), findsOneWidget);
        expect(find.text('IP Cam 247'), findsOneWidget);
        expect(find.text('14'), findsOneWidget);
        expect(find.text('3'), findsOneWidget);
        expect(find.text('/14'), findsOneWidget);
      },
    );

    test(
      'refreshCustomFolders emits labels immediately after Phase 1 while Phase 2 label-map is pending',
      () async {
        final labelMapCompleter = Completer<Map<String, Set<String>>>();
        final engine = _TwoPhaseLabelEngine(labelMapCompleter.future);
        final acc = MailAccount(
          id: 'acc_g',
          providerId: 'gmail',
          name: 'Gmail — dim.sotis',
          email: 'dim.sotis@gmail.com',
          colorHex: '#65A30D',
          badgeLabel: 'DS',
          imapHost: 'imap.gmail.com',
          smtpHost: 'smtp.gmail.com',
          username: 'dim.sotis@gmail.com',
          isDemo: false,
        );
        final msg = MailMessage(
          id: 'm_lbl_1',
          accountId: 'acc_g',
          threadId: 't_1',
          remoteFolder: 'INBOX',
          remoteUid: 10,
          folder: MailFolder.inbox,
          messageIdHeader: '<cam01@nas.local>',
          fromName: 'NAS',
          fromEmail: 'nas@local',
          subject: 'Motion',
          bodyText: 'Motion',
          snippet: 'Motion',
          receivedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: engine,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            messages: [msg],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
          ),
        );
        addTearDown(notifier.dispose);

        await notifier.refreshCustomFolders(accountId: 'acc_g');

        expect(
          notifier.state.refreshingCustomFoldersAccountIds.contains('acc_g'),
          isFalse,
        );
        expect(
          notifier.state.accounts.first.customFolders.map((f) => f.path),
          ['IP Cam 247', 'Supabase'],
        );
        expect(notifier.state.messages.first.serverLabels, isEmpty);

        labelMapCompleter.complete({
          'IP Cam 247': {'<cam01@nas.local>'},
        });
        await Future<void>.delayed(Duration.zero);

        expect(notifier.state.messages.first.serverLabels, ['IP Cam 247']);
      },
    );

    testWidgets(
      'Sidebar shows loading state while refreshing labels and aligns account circles vertically on the right',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        ReadingPane.skipBootCooldownForTests = true;
        addTearDown(() => ReadingPane.skipBootCooldownForTests = false);

        final accEmpty = MailAccount(
          id: 'acc_empty',
          providerId: 'gmail',
          name: 'Gmail — dim.sotis',
          email: 'dim.sotis@gmail.com',
          colorHex: '#65A30D',
          badgeLabel: 'DS',
          imapHost: 'imap.gmail.com',
          smtpHost: 'smtp.gmail.com',
          username: 'dim.sotis@gmail.com',
          isDemo: false,
        );
        final loadingNotifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: _BatchCountingMailEngine(),
          initialState: MailStoreState(
            initialized: true,
            accounts: [accEmpty],
            refreshingCustomFoldersAccountIds: const {'acc_empty'},
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [mailStoreProvider.overrideWith((_) => loadingNotifier)],
            child: MaterialApp(
              theme: buildMailWingTheme(),
              home: const MailShellScreen(),
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(const Key('sidebar_labels_loading')), findsOneWidget);
        expect(find.text('Нажмите +, чтобы создать ярлык'), findsNothing);

        // Now render two real accounts so account badges appear on custom labels:
        // one with count 1691 and one with 0 — both badges must align on the right.
        final accLabels = accEmpty.copyWith(
          customFolders: const [
            MailCustomFolder(
              path: '00 - Murad Esenov',
              name: '00 - Murad Esenov',
              totalCount: 0,
              unreadCount: 0,
            ),
            MailCustomFolder(
              path: '00 - SMS',
              name: '00 - SMS',
              totalCount: 1691,
              unreadCount: 0,
            ),
          ],
        );
        final accOther = MailAccount(
          id: 'acc_2',
          providerId: 'yandex',
          name: 'Work',
          email: 'work@yandex.ru',
          colorHex: '#38BDF8',
          badgeLabel: 'WRK',
          imapHost: 'imap.yandex.ru',
          smtpHost: 'smtp.yandex.ru',
          username: 'work@yandex.ru',
          isDemo: false,
        );
        final alignedNotifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: _BatchCountingMailEngine(),
          initialState: MailStoreState(
            initialized: true,
            accounts: [accLabels, accOther],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('aligned_badges_scope'),
            overrides: [mailStoreProvider.overrideWith((_) => alignedNotifier)],
            child: MaterialApp(
              theme: buildMailWingTheme(),
              home: const MailShellScreen(),
            ),
          ),
        );
        await tester.pump();

        final badges = find.byKey(const Key('sidebar_account_badge'));
        expect(badges, findsNWidgets(2));
        final rect0 = tester.getRect(badges.at(0));
        final rect1 = tester.getRect(badges.at(1));
        final countRect = tester.getRect(find.text('1691'));

        expect(rect0.right, closeTo(rect1.right, 0.5));
        expect(rect1.left, greaterThan(countRect.right));
      },
    );

    testWidgets(
      'AppSettings persists bannerAutoDismissSeconds and MailShellScreen auto-hides green status banner',
      (tester) async {
        final jsonMap = const AppSettings(bannerAutoDismissSeconds: 12).toJson();
        final restored = AppSettings.fromJson(jsonMap);
        expect(restored.bannerAutoDismissSeconds, 12);
        expect(AppSettings.fromJson(const {}).bannerAutoDismissSeconds, 5);

        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        ReadingPane.skipBootCooldownForTests = true;
        addTearDown(() => ReadingPane.skipBootCooldownForTests = false);

        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: _BatchCountingMailEngine(),
          initialState: const MailStoreState(
            initialized: true,
            statusMessage: 'Загружено в «IP Cam 247»: 132',
            settings: AppSettings(
              lang: 'ru',
              bannerAutoDismissSeconds: 2,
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
        await tester.pump();

        expect(find.byKey(const Key('status_banner_strip')), findsOneWidget);

        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('status_banner_strip')), findsOneWidget);

        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(find.byKey(const Key('status_banner_strip')), findsNothing);
        expect(notifier.state.statusMessage, isNull);

        // When bannerAutoDismissSeconds is 0 ("Never"), status banner stays visible
        final persistentNotifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: _BatchCountingMailEngine(),
          initialState: const MailStoreState(
            initialized: true,
            statusMessage: 'Постоянное уведомление',
            settings: AppSettings(
              lang: 'ru',
              bannerAutoDismissSeconds: 0,
              aiConfig: AiConfig(enabled: false),
            ),
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('persistent_banner_scope'),
            overrides: [
              mailStoreProvider.overrideWith((_) => persistentNotifier),
            ],
            child: MaterialApp(
              theme: buildMailWingTheme(),
              home: const MailShellScreen(),
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 10));
        expect(find.byKey(const Key('status_banner_strip')), findsOneWidget);
      },
    );

    testWidgets(
      'Desktop Ctrl+A (EN/RU), Shift+Arrows, Space toggle, and Select All button work without hijacking search input',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        ReadingPane.skipBootCooldownForTests = true;
        addTearDown(() => ReadingPane.skipBootCooldownForTests = false);

        final now = DateTime.now().millisecondsSinceEpoch;
        const acc = MailAccount(
          id: 'acc_hotkeys',
          providerId: 'gmail',
          name: 'Main',
          email: 'main@gmail.com',
          colorHex: '#38BDF8',
          imapHost: 'imap.gmail.com',
          smtpHost: 'smtp.gmail.com',
          username: 'main@gmail.com',
          isDemo: false,
        );
        MailMessage makeMsg(String id, int offsetSec, {MailFolder folder = MailFolder.inbox}) =>
            MailMessage(
              id: id,
              accountId: acc.id,
              threadId: 'th_$id',
              remoteFolder: folder == MailFolder.inbox ? 'INBOX' : 'Trash',
              remoteUid: offsetSec + 1,
              folder: folder,
              fromName: 'Sender $id',
              fromEmail: '$id@example.com',
              subject: 'Subject $id',
              bodyText: 'Body $id',
              snippet: 'Body $id',
              isRead: true,
              attachmentsV2Checked: true,
              receivedAtMs: now - offsetSec * 1000,
            );

        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: _BatchCountingMailEngine(),
          initialState: MailStoreState(
            initialized: true,
            accounts: const [acc],
            messages: [
              makeMsg('m1', 1),
              makeMsg('m2', 2),
              makeMsg('m3', 3),
              makeMsg('m_trash', 4, folder: MailFolder.trash),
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

        // 1. Ctrl+A (EN layout) selects all 3 Inbox emails
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(
          LogicalKeyboardKey.keyA,
          physicalKey: PhysicalKeyboardKey.keyA,
        );
        await tester.sendKeyUpEvent(
          LogicalKeyboardKey.keyA,
          physicalKey: PhysicalKeyboardKey.keyA,
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();

        expect(find.byKey(const Key('desktop_batch_actions_bar')), findsOneWidget);
        expect(find.text('Выбрано: 3'), findsOneWidget);

        // Escape clears selection
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(find.byKey(const Key('desktop_batch_actions_bar')), findsNothing);

        // 2. Ctrl+A under non-EN layout (different logicalKey mapped to physical keyA)
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(
          LogicalKeyboardKey.keyF,
          physicalKey: PhysicalKeyboardKey.keyA,
        );
        await tester.sendKeyUpEvent(
          LogicalKeyboardKey.keyF,
          physicalKey: PhysicalKeyboardKey.keyA,
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(find.text('Выбрано: 3'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();

        // 3. Shift+ArrowDown selects range [m1, m2]
        await tester.tap(find.text('Subject m1').first);
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(find.text('Выбрано: 2'), findsOneWidget);

        // 4. Space toggles current active row (m2) off -> 1 left
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(find.text('Выбрано: 1'), findsOneWidget);

        // 5. Select All button in batch bar expands back to 3
        await tester.tap(find.byKey(const Key('desktop_select_all_btn')));
        await tester.pump();
        expect(find.text('Выбрано: 3'), findsOneWidget);

        // 6. Focus search TextField -> Ctrl+A must NOT toggle message multi-select
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.tap(find.byType(TextField).first);
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(
          LogicalKeyboardKey.keyA,
          physicalKey: PhysicalKeyboardKey.keyA,
        );
        await tester.sendKeyUpEvent(
          LogicalKeyboardKey.keyA,
          physicalKey: PhysicalKeyboardKey.keyA,
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(find.byKey(const Key('desktop_batch_actions_bar')), findsNothing);
      },
    );
  });
}

class _TwoPhaseLabelEngine extends MailEngineService {
  final Future<Map<String, Set<String>>> labelMapFuture;

  _TwoPhaseLabelEngine(this.labelMapFuture);

  @override
  Future<List<MailCustomFolder>> listCustomFoldersOnly(
    MailAccount account,
  ) async {
    return const [
      MailCustomFolder(
        path: 'IP Cam 247',
        name: 'IP Cam 247',
        totalCount: 9487,
        unreadCount: 0,
      ),
      MailCustomFolder(
        path: 'Supabase',
        name: 'Supabase',
        totalCount: 2,
        unreadCount: 0,
      ),
    ];
  }

  @override
  Future<Map<String, Set<String>>> fetchCustomFolderLabelMap(
    MailAccount account,
    List<MailCustomFolder> folders, {
    int limitPerLabel = 300,
  }) {
    return labelMapFuture;
  }
}
