import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mailwing/models/mail_models.dart';
import 'package:mailwing/screens/mail_shell_screen.dart';
import 'package:mailwing/services/mail_store.dart';
import 'package:mailwing/services/safe_cleanup_service.dart';
import 'package:mailwing/theme/app_theme.dart';

MailAccount _acc({
  String id = 'acc_1',
  String name = 'Main',
  String email = 'me@gmail.com',
  bool isDemo = true,
}) {
  return MailAccount(
    id: id,
    name: name,
    email: email,
    providerId: 'gmail',
    colorHex: '#38BDF8',
    imapHost: 'imap.gmail.com',
    smtpHost: 'smtp.gmail.com',
    username: email,
    isDemo: isDemo,
  );
}

MailMessage _msg({
  required String id,
  String accountId = 'acc_1',
  String? threadId,
  MailFolder folder = MailFolder.inbox,
  String fromName = 'Sender',
  String fromEmail = 'sender@example.com',
  List<String> to = const ['me@gmail.com'],
  List<String> cc = const [],
  List<String> bcc = const [],
  String subject = 'Hello',
  String bodyText = 'Body text',
  String bodyHtml = '',
  String snippet = 'Snippet',
  int? receivedAtMs,
  bool isRead = true,
  bool isStarred = false,
  String? listUnsubscribe,
  List<MailAttachment> attachments = const [],
  AiEmailAnalysis? aiAnalysis,
  List<String> serverLabels = const [],
}) {
  return MailMessage(
    id: id,
    accountId: accountId,
    threadId: threadId ?? 'thr_$id',
    folder: folder,
    fromName: fromName,
    fromEmail: fromEmail,
    to: to,
    cc: cc,
    bcc: bcc,
    subject: subject,
    bodyText: bodyText,
    bodyHtml: bodyHtml,
    snippet: snippet,
    receivedAtMs:
        receivedAtMs ?? DateTime(2025, 6, 1).millisecondsSinceEpoch,
    isRead: isRead,
    isStarred: isStarred,
    listUnsubscribe: listUnsubscribe,
    attachments: attachments,
    aiAnalysis: aiAnalysis,
    serverLabels: serverLabels,
    attachmentsV2Checked: true,
  );
}

void main() {
  group('extractNormalizedEmail & formatBytes', () {
    test('extracts normalized address from display-name headers and bare strings', () {
      expect(
        extractNormalizedEmail('Alice Smith <ALICE.Smith@Gmail.com>'),
        'alice.smith@gmail.com',
      );
      expect(
        extractNormalizedEmail('  support@Vendor.RU '),
        'support@vendor.ru',
      );
      expect(extractNormalizedEmail('invalid header'), '');
      expect(extractNormalizedEmail(''), '');
    });

    test('formats byte sizes in RU and EN', () {
      expect(formatBytes(512, isRu: true), '512 Б');
      expect(formatBytes(512, isRu: false), '512 B');
      expect(formatBytes(2048, isRu: true), '2 КБ');
      expect(formatBytes(3 * 1024 * 1024, isRu: false), '3.0 MB');
    });
  });

  group('SafeCleanupService.analyze White Shield & filters', () {
    final now = DateTime(2026, 6, 1);

    test('protects Sent contacts (to/cc/bcc), replied threads, and system folders', () {
      final accounts = [_acc()];
      final messages = [
        // Outgoing mail in Sent -> protects bob@friend.com, carol@cc.com, dave@bcc.com
        _msg(
          id: 'sent_1',
          threadId: 'thr_personal',
          folder: MailFolder.sent,
          fromEmail: 'me@gmail.com',
          to: const ['Bob <bob@friend.com>'],
          cc: const ['carol@cc.com'],
          bcc: const ['dave@bcc.com'],
        ),
        // Incoming from bob -> protected as personalContact
        _msg(
          id: 'in_bob',
          threadId: 'thr_bob',
          fromName: 'Bob',
          fromEmail: 'bob@friend.com',
          subject: 'Weekend plans',
        ),
        // Incoming from carol (CC in Sent) -> protected
        _msg(
          id: 'in_carol',
          threadId: 'thr_carol',
          fromEmail: 'carol@cc.com',
          subject: 'Photo',
        ),
        // Incoming from dave (BCC in Sent) -> protected
        _msg(
          id: 'in_dave',
          threadId: 'thr_dave',
          fromEmail: 'dave@bcc.com',
          subject: 'Note',
        ),
        // Different sender but inside a thread we replied to -> protected
        _msg(
          id: 'in_thread_reply',
          threadId: 'thr_personal',
          fromEmail: 'teammate@company.com',
          subject: 'Re: project',
        ),
        // Drafts, Trash, Spam are excluded from scan
        _msg(id: 'draft_1', folder: MailFolder.drafts, fromEmail: 'x@promo.io'),
        _msg(id: 'trash_1', folder: MailFolder.trash, fromEmail: 'x@promo.io'),
        _msg(id: 'spam_1', folder: MailFolder.spam, fromEmail: 'x@promo.io'),
        // Safe promo candidate
        _msg(
          id: 'promo_1',
          fromName: 'Shop Promo',
          fromEmail: 'promo@shop.ru',
          subject: 'Big sale 50%',
          listUnsubscribe: '<mailto:unsub@shop.ru>',
        ),
      ];

      final report = SafeCleanupService.analyze(
        messages: messages,
        accounts: accounts,
        manualProtectedSenders: const [],
        options: const SafeCleanupOptions(),
        now: now,
      );

      expect(report.scannedCount, 5);
      expect(report.protectedCount, 4);
      expect(report.protectedPersonalCount, 4);
      expect(report.protectedContactsCount, 3);
      expect(report.candidateCount, 1);
      expect(report.groups.map((g) => g.senderEmail), ['promo@shop.ru']);
    });

    test('protects starred, labeled, finance/documents, and manual whitelist with toggle support', () {
      final accounts = [_acc()];
      final messages = [
        _msg(
          id: 'star_1',
          fromEmail: 'star@news.io',
          subject: 'Interesting read',
          isStarred: true,
        ),
        _msg(
          id: 'lbl_1',
          fromEmail: 'label@service.io',
          subject: 'Labelled alert',
          serverLabels: const ['ImportantWork'],
        ),
        _msg(
          id: 'doc_pdf',
          fromEmail: 'billing@cloud.io',
          subject: 'Monthly summary',
          attachments: const [
            MailAttachment(
              id: 'a1',
              filename: 'act_2025.pdf',
              mimeType: 'application/pdf',
              sizeBytes: 12000,
            ),
          ],
        ),
        _msg(
          id: 'fin_kw',
          fromEmail: 'store@market.ru',
          subject: 'Чек оплаты заказа № 12345',
        ),
        _msg(
          id: 'manual_1',
          fromEmail: 'keepme@digest.io',
          subject: 'Weekly digest',
        ),
        _msg(
          id: 'safe_1',
          fromEmail: 'noreply@alerts.io',
          subject: 'System notice',
        ),
      ];

      final defaultReport = SafeCleanupService.analyze(
        messages: messages,
        accounts: accounts,
        manualProtectedSenders: const ['KeepMe@Digest.io'],
        options: const SafeCleanupOptions(),
        now: now,
      );

      expect(defaultReport.protectedStarredCount, 1);
      expect(defaultReport.protectedLabeledCount, 1);
      expect(defaultReport.protectedFinanceDocsCount, 2);
      expect(defaultReport.protectedManualCount, 1);
      expect(defaultReport.candidateCount, 1);
      expect(defaultReport.groups.single.senderEmail, 'noreply@alerts.io');

      // Disabling toggleable shields exposes starred, labeled, finance/docs,
      // while manual whitelist stays always protected.
      final unlockedReport = SafeCleanupService.analyze(
        messages: messages,
        accounts: accounts,
        manualProtectedSenders: const ['KeepMe@Digest.io'],
        options: const SafeCleanupOptions(
          protectStarred: false,
          protectLabeled: false,
          protectFinanceAndDocs: false,
        ),
        now: now,
      );

      expect(unlockedReport.protectedManualCount, 1);
      expect(unlockedReport.candidateCount, 5);
    });

    test('applies wave, age, account, archive, search filters and sorting accurately', () {
      final accounts = [
        _acc(id: 'a1', name: 'One', email: 'one@gmail.com'),
        _acc(id: 'a2', name: 'Two', email: 'two@yandex.ru'),
      ];
      final old2y = DateTime(2024, 1, 10).millisecondsSinceEpoch;
      final old6m = DateTime(2025, 10, 1).millisecondsSinceEpoch;
      final recent5d = DateTime(2026, 5, 27).millisecondsSinceEpoch;

      final messages = [
        _msg(
          id: 'n1',
          accountId: 'a1',
          fromName: 'Daily News',
          fromEmail: 'news@media.com',
          subject: 'Promo #1',
          listUnsubscribe: '<https://media.com/unsub>',
          receivedAtMs: old2y,
          isRead: false,
        ),
        _msg(
          id: 'n2',
          accountId: 'a1',
          fromName: 'Daily News',
          fromEmail: 'news@media.com',
          subject: 'Promo #2',
          listUnsubscribe: '<https://media.com/unsub>',
          receivedAtMs: old6m,
          isRead: true,
        ),
        _msg(
          id: 'bot1',
          accountId: 'a2',
          fromName: 'NAS Monitor',
          fromEmail: 'noreply@nas.local',
          subject: 'Disk OK',
          receivedAtMs: recent5d,
          isRead: false,
        ),
        _msg(
          id: 'big_arch',
          accountId: 'a1',
          folder: MailFolder.archive,
          fromName: 'Old Photos',
          fromEmail: 'photos@album.org',
          subject: 'Holiday archive',
          receivedAtMs: old2y,
          attachments: const [
            MailAttachment(
              id: 'zip1',
              filename: 'album.zip',
              mimeType: 'application/zip',
              sizeBytes: 2 * 1024 * 1024,
            ),
          ],
        ),
      ];

      // Wave: newsletters
      final newsReport = SafeCleanupService.analyze(
        messages: messages,
        accounts: accounts,
        manualProtectedSenders: const [],
        options: const SafeCleanupOptions(wave: CleanupWave.newsletters),
        now: now,
      );
      expect(newsReport.groups.map((g) => g.senderEmail), ['news@media.com']);
      expect(newsReport.groups.single.totalCount, 2);

      // Wave: alerts
      final alertsReport = SafeCleanupService.analyze(
        messages: messages,
        accounts: accounts,
        manualProtectedSenders: const [],
        options: const SafeCleanupOptions(wave: CleanupWave.alerts),
        now: now,
      );
      expect(alertsReport.groups.map((g) => g.senderEmail), ['noreply@nas.local']);

      // Wave: unreadOnly
      final unreadReport = SafeCleanupService.analyze(
        messages: messages,
        accounts: accounts,
        manualProtectedSenders: const [],
        options: const SafeCleanupOptions(wave: CleanupWave.unreadOnly),
        now: now,
      );
      expect(unreadReport.candidateCount, 2);

      // Wave: large + sort bySize
      final largeReport = SafeCleanupService.analyze(
        messages: messages,
        accounts: accounts,
        manualProtectedSenders: const [],
        options: const SafeCleanupOptions(
          wave: CleanupWave.large,
          sortMode: CleanupSortMode.bySize,
        ),
        now: now,
      );
      expect(largeReport.groups.map((g) => g.senderEmail), ['photos@album.org']);

      // Age > 1 year excludes 6m & 5d
      final age1yReport = SafeCleanupService.analyze(
        messages: messages,
        accounts: accounts,
        manualProtectedSenders: const [],
        options: const SafeCleanupOptions(ageFilter: CleanupAgeFilter.year1),
        now: now,
      );
      expect(age1yReport.candidateCount, 2);

      // Exclude Archive
      final noArchReport = SafeCleanupService.analyze(
        messages: messages,
        accounts: accounts,
        manualProtectedSenders: const [],
        options: const SafeCleanupOptions(includeArchive: false),
        now: now,
      );
      expect(
        noArchReport.groups.any((g) => g.senderEmail == 'photos@album.org'),
        isFalse,
      );

      // Account filter a2
      final acc2Report = SafeCleanupService.analyze(
        messages: messages,
        accounts: accounts,
        manualProtectedSenders: const [],
        options: const SafeCleanupOptions(accountId: 'a2'),
        now: now,
      );
      expect(acc2Report.groups.map((g) => g.senderEmail), ['noreply@nas.local']);

      // Search query & sort oldest
      final searchReport = SafeCleanupService.analyze(
        messages: messages,
        accounts: accounts,
        manualProtectedSenders: const [],
        options: const SafeCleanupOptions(
          searchQuery: 'promo',
          sortMode: CleanupSortMode.byOldest,
        ),
        now: now,
      );
      expect(searchReport.candidateCount, 2);
    });
  });

  group('AppSettings & MailStoreNotifier Safe Cleanup persistence', () {
    test('serializes cleanupProtectedSenders and preserves backwards compatibility', () {
      final oldJson = const AppSettings().toJson()
        ..remove('cleanupProtectedSenders');
      final legacyRestored = AppSettings.fromJson(oldJson);
      expect(legacyRestored.cleanupProtectedSenders, isEmpty);

      final updated = const AppSettings(
        cleanupProtectedSenders: ['vip@example.com'],
      );
      final restored = AppSettings.fromJson(updated.toJson());
      expect(restored.cleanupProtectedSenders, ['vip@example.com']);
    });

    test('add/remove protected sender & bulkRestoreFolders work immutably', () async {
      final acc = _acc();
      final messages = [
        _msg(id: 'm1', folder: MailFolder.inbox, fromEmail: 'promo@shop.ru'),
        _msg(id: 'm2', folder: MailFolder.archive, fromEmail: 'promo@shop.ru'),
      ];
      final notifier = MailStoreNotifier(
        autoLoad: false,
        initialState: MailStoreState(
          initialized: true,
          accounts: [acc],
          messages: messages,
          settings: const AppSettings(lang: 'ru'),
        ),
      );
      addTearDown(notifier.dispose);

      await notifier.addCleanupProtectedSender('  PROMO@Shop.RU ');
      expect(
        notifier.state.settings.cleanupProtectedSenders,
        ['promo@shop.ru'],
      );

      await notifier.removeCleanupProtectedSender('promo@shop.ru');
      expect(notifier.state.settings.cleanupProtectedSenders, isEmpty);

      final originalFolders = {
        'm1': MailFolder.inbox,
        'm2': MailFolder.archive,
      };
      await notifier.bulkMoveToFolder({'m1', 'm2'}, MailFolder.trash);
      expect(
        notifier.state.messages.every((m) => m.folder == MailFolder.trash),
        isTrue,
      );

      final restoredCount = await notifier.bulkRestoreFolders(originalFolders);
      expect(restoredCount, 2);
      expect(
        notifier.state.messages.firstWhere((m) => m.id == 'm1').folder,
        MailFolder.inbox,
      );
      expect(
        notifier.state.messages.firstWhere((m) => m.id == 'm2').folder,
        MailFolder.archive,
      );
    });
  });

  group('SafeCleanupScreen widget integration', () {
    testWidgets(
      'opens from sidebar, shields Sent contacts, protects sender, trashes batch, and undoes',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final acc = _acc();
        final messages = [
          // Personal friend in Sent + Inbox
          _msg(
            id: 'sent_friend',
            threadId: 'thr_friend',
            folder: MailFolder.sent,
            fromEmail: 'me@gmail.com',
            to: const ['friend@personal.ru'],
          ),
          _msg(
            id: 'in_friend',
            threadId: 'thr_friend',
            fromName: 'Иван Друг',
            fromEmail: 'friend@personal.ru',
            subject: 'Привет!',
          ),
          // Bulk promo 1 (2 emails)
          _msg(
            id: 'promo_1',
            fromName: 'Магазин',
            fromEmail: 'promo@store.ru',
            subject: 'Скидка дня 1',
            listUnsubscribe: '<mailto:u@store.ru>',
          ),
          _msg(
            id: 'promo_2',
            fromName: 'Магазин',
            fromEmail: 'promo@store.ru',
            subject: 'Скидка дня 2',
            listUnsubscribe: '<mailto:u@store.ru>',
          ),
          // Robot alerts (1 email)
          _msg(
            id: 'bot_1',
            fromName: 'System Bot',
            fromEmail: 'noreply@service.io',
            subject: 'Weekly stats',
          ),
        ];

        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            messages: messages,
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

        // Open Safe Cleanup wizard via desktop sidebar
        await tester.ensureVisible(find.byKey(const Key('sidebar_cleanup_btn')));
        await tester.tap(find.byKey(const Key('sidebar_cleanup_btn')));
        await tester.pumpAndSettle();

        expect(find.text('МАСТЕР БЕЗОПАСНОЙ ЧИСТКИ'), findsOneWidget);
        // Sent personal contact must never appear as candidate group
        expect(
          find.byKey(const Key('cleanup_group_friend@personal.ru')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('cleanup_group_promo@store.ru')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('cleanup_group_noreply@service.io')),
          findsOneWidget,
        );

        // Protect noreply@service.io forever -> disappears and persists in whitelist
        final protectBtn =
            find.byKey(const Key('cleanup_protect_noreply@service.io'));
        await tester.ensureVisible(protectBtn);
        await tester.tap(protectBtn);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('cleanup_group_noreply@service.io')),
          findsNothing,
        );
        expect(
          notifier.state.settings.cleanupProtectedSenders,
          contains('noreply@service.io'),
        );

        // Select remaining promo@store.ru group and move 2 emails to Trash
        await tester.tap(find.byKey(const Key('cleanup_select_all_btn')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('cleanup_trash_btn')), findsOneWidget);
        await tester.tap(find.byKey(const Key('cleanup_trash_btn')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('cleanup_confirm_dialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('cleanup_confirm_exec_btn')));
        await tester.pumpAndSettle();

        expect(
          notifier.state.messages
              .where((m) => m.fromEmail == 'promo@store.ru')
              .every((m) => m.folder == MailFolder.trash),
          isTrue,
        );
        expect(
          notifier.state.messages
              .firstWhere((m) => m.id == 'in_friend')
              .folder,
          MailFolder.inbox,
        );

        // Click Undo button in banner -> restores both promo emails back to Inbox
        expect(find.text('Вернуть'), findsOneWidget);
        await tester.tap(find.text('Вернуть'));
        await tester.pumpAndSettle();

        expect(
          notifier.state.messages
              .where((m) => m.fromEmail == 'promo@store.ru')
              .every((m) => m.folder == MailFolder.inbox),
          isTrue,
        );
      },
    );
  });
}
