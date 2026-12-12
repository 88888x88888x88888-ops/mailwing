import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mailwing/models/mail_models.dart';
import 'package:mailwing/screens/mail_shell_screen.dart';
import 'package:mailwing/services/ai_assistant_service.dart';
import 'package:mailwing/services/mail_engine_service.dart';
import 'package:mailwing/services/mail_store.dart';
import 'package:mailwing/theme/app_theme.dart';
import 'package:mailwing/widgets/add_account_dialog.dart';
import 'package:mailwing/widgets/compose_dialog.dart';
import 'package:mailwing/widgets/glass_widgets.dart';
import 'package:mailwing/widgets/mobile_mail_views.dart';
import 'package:mailwing/widgets/reading_pane.dart';

MailAccount _makeAcc(String id, {required bool isDemo}) => MailAccount(
      id: id,
      name: 'Account $id',
      email: '$id@example.com',
      providerId: 'gmail',
      colorHex: '#38BDF8',
      imapHost: 'imap.gmail.com',
      smtpHost: 'smtp.gmail.com',
      username: '$id@example.com',
      isDemo: isDemo,
    );

class _FakeMailEngine extends MailEngineService {
  String? lastTestedUsername;
  String? lastTestedSecret;
  final List<MailFolder> emptiedRemoteFolders = [];
  final List<(String messageId, MailFolder target)> movedRemoteMessages = [];
  List<MailMessage> nextSyncMessages = const [];
  List<MailMessage> Function(int beforeUid, int count)? onLoadOlder;
  final List<int> loadOlderBeforeUids = [];
  final List<String> syncedAccountIds = [];
  final List<(String accountId, String path)> syncedCustomFolders = [];
  List<MailMessage> Function(MailAccount account, MailCustomFolder folder)?
      onSyncCustomFolder;

  @override
  Future<ConnectionTestResult> testConnection({
    required String host,
    required int port,
    required bool useSsl,
    required String username,
    required String secret,
    required bool isOAuth,
    required String providerId,
  }) async {
    lastTestedUsername = username;
    lastTestedSecret = secret;
    return const ConnectionTestResult(folders: ['INBOX'], latencyMs: 42);
  }

  @override
  Future<int> emptyRemoteFolder(MailAccount account, MailFolder folder) async {
    emptiedRemoteFolders.add(folder);
    return 3;
  }

  @override
  Future<({String remoteFolder, int remoteUid})?> syncMoveToFolder(
    MailAccount account,
    MailMessage message,
    MailFolder targetFolder,
  ) async {
    movedRemoteMessages.add((message.id, targetFolder));
    return (
      remoteFolder: targetFolder == MailFolder.inbox ? 'INBOX' : targetFolder.name,
      remoteUid: message.remoteUid + 100,
    );
  }

  @override
  Future<SyncResult> syncAccount(
    MailAccount account, {
    required Map<String, int> maxUidByFolder,
    Map<String, int> minUidByFolder = const {},
    Map<String, int> existingCountByFolder = const {},
    int limitPerFolder = 150,
    void Function(List<MailCustomFolder> folders)? onCustomFoldersDiscovered,
    void Function(List<MailMessage> batch)? onMessagesBatch,
  }) async {
    syncedAccountIds.add(account.id);
    final batch = List<MailMessage>.from(nextSyncMessages);
    nextSyncMessages = const [];
    if (batch.isNotEmpty) {
      onMessagesBatch?.call(batch);
    }
    return SyncResult(
      updatedAccount: account,
      newMessages: batch,
      foldersChecked: const ['INBOX', '[Gmail]/Spam'],
    );
  }

  @override
  Future<SyncResult> loadOlderForFolder(
    MailAccount account, {
    required MailFolder folder,
    required String? preferredRemoteFolder,
    required int beforeUid,
    int count = 100,
  }) async {
    loadOlderBeforeUids.add(beforeUid);
    return SyncResult(
      updatedAccount: account,
      newMessages: onLoadOlder?.call(beforeUid, count) ?? const [],
      foldersChecked: [preferredRemoteFolder ?? 'INBOX'],
    );
  }

  @override
  Future<SyncResult> syncCustomFolder(
    MailAccount account, {
    required MailCustomFolder customFolder,
    int maxUid = 0,
    int minUid = 0,
    int existingCount = 0,
    int limit = MailEngineService.defaultLimitPerFolder,
  }) async {
    syncedCustomFolders.add((account.id, customFolder.path));
    final msgs = onSyncCustomFolder?.call(account, customFolder) ?? const [];
    final now = DateTime.now().millisecondsSinceEpoch;
    final updatedCustom = account.customFolders
        .map(
          (cf) => cf.path == customFolder.path
              ? cf.copyWith(lastSyncAtMs: now)
              : cf,
        )
        .toList();
    return SyncResult(
      updatedAccount: account.copyWith(customFolders: updatedCustom),
      newMessages: msgs,
      foldersChecked: [customFolder.path],
    );
  }
}

void main() {
  group('Free & Unlimited Mailboxes', () {
    test('allows unlimited real and demo mailboxes without any paywall', () {
      final state = MailStoreState(
        accounts: [
          _makeAcc('d1', isDemo: true),
          _makeAcc('r1', isDemo: false),
          _makeAcc('r2', isDemo: false),
          _makeAcc('r3', isDemo: false),
          _makeAcc('r4', isDemo: false),
          _makeAcc('r5', isDemo: false),
        ],
        settings: const AppSettings(),
      );
      expect(state.realAccountCount, 5);
      expect(state.canAddRealAccount, isTrue);
    });

    test('legacy settings JSON with deprecated keys loads cleanly', () {
      final settings = AppSettings.fromJson({
        'lang': 'ru',
        'supporterUnlocked': true,
        'supporterKind': 'legacy',
      });
      expect(settings.lang, 'ru');
    });
  });

  group('Widgets smoke & interaction tests', () {

    testWidgets('AddAccountDialog auto-detects Gmail and hides developer OAuth jargon',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildMailWingTheme(),
          home: Scaffold(
            body: AddAccountDialog(
              isRu: true,
              mailEngine: MailEngineService(),
            ),
          ),
        ),
      );

      // Step 1: Just enter email — zero Google Cloud Console jargon visible!
      expect(find.textContaining('Google Cloud Console'), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'ivan@gmail.com');
      await tester.pump();
      expect(find.textContaining('Gmail / Google Workspace'), findsOneWidget);

      // Continue to Step 2
      await tester.tap(find.text('Продолжить'));
      await tester.pumpAndSettle();

      // Step 2 shows human 2-step flow with direct link, still no developer console!
      expect(find.textContaining('Открыть пароли Gmail ↗'), findsOneWidget);
      expect(find.textContaining('Google Cloud Console'), findsNothing);
    });

    testWidgets('AddAccountDialog renders on Android portrait (390x844) without overflow',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildMailWingTheme(),
          home: Scaffold(
            body: AddAccountDialog(
              isRu: true,
              mailEngine: MailEngineService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.enterText(find.byType(TextField).first, 'anna@yandex.ru');
      await tester.tap(find.text('Продолжить'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('typing email incrementally sends full email (never truncated) to IMAP',
        (tester) async {
      final fakeEngine = _FakeMailEngine();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildMailWingTheme(),
          home: Scaffold(
            body: AddAccountDialog(
              isRu: true,
              mailEngine: fakeEngine,
            ),
          ),
        ),
      );

      // Simulate typing character-by-character past the dot before finishing domain
      await tester.enterText(find.byType(TextField).first, 'ivan@gmail.');
      await tester.pump();
      await tester.enterText(find.byType(TextField).first, 'ivan@gmail.com');
      await tester.pump();

      await tester.tap(find.text('Продолжить'));
      await tester.pumpAndSettle();

      // Enter 16-char Google App Password with spaces & NBSP
      await tester.enterText(
        find.byType(TextField).first,
        'abcd\u00A0efgh ijkl mnop',
      );
      await tester.tap(find.text('Войти и подключить почту'));
      await tester.pumpAndSettle();

      expect(fakeEngine.lastTestedUsername, 'ivan@gmail.com');
      expect(fakeEngine.lastTestedSecret, 'abcdefghijklmnop');
    });

    testWidgets(
        'ReadingPane triggers active LLM only after idle delay, hides AI when disabled, and hides raw thinking/JSON',
        (tester) async {
      ReadingPane.skipBootCooldownForTests = true;
      addTearDown(() => ReadingPane.skipBootCooldownForTests = false);

      var summaryTriggered = 0;
      void Function(String partial)? capturedOnToken;
      final completer = Completer<AiEmailAnalysis?>();

      final msg = MailMessage(
        id: 'm-1',
        accountId: 'acc-1',
        threadId: 't-1',
        fromName: 'Sender',
        fromEmail: 'sender@example.com',
        subject: 'Test Subject',
        bodyText: 'Hello world body text',
        snippet: 'Hello world',
        receivedAtMs: DateTime.now().millisecondsSinceEpoch,
        aiAnalysis: const AiEmailAnalysis(
          category: SmartCategory.priority,
          priorityScore: 70,
          tldr: 'Cached local NLP summary',
          bulletPoints: ['Cached local NLP summary'],
          actionItems: [],
          analyzedBy: 'local-nlp',
          analyzedAtMs: 1,
        ),
      );

      // 1. When AI is disabled, AI panel is completely hidden and never fires!
      await tester.pumpWidget(
        MaterialApp(
          theme: buildMailWingTheme(),
          home: Scaffold(
            body: ReadingPane(
              message: msg,
              account: _makeAcc('acc-1', isDemo: true),
              isRu: true,
              blockRemoteImagesGlobal: true,
              aiEnabled: false,
              hasActiveLlm: true,
              activeLlmLabel: 'Qwen 3 1.7B',
              idleAnalyzeDelay: const Duration(milliseconds: 50),
              onToggleStar: () {},
              onToggleRead: () {},
              onArchive: () {},
              onDelete: () {},
              onSnooze: (_) {},
              onAllowRemoteImages: () {},
              onRunAiSummary: (_) async {
                summaryTriggered++;
                return msg.aiAnalysis;
              },
              onGenerateAiReply: (_, _, _) async =>
                  const AiComposeActionResult(text: '', poweredBy: 'local-nlp'),
              onSendQuickReply: (_) {},
              onOpenFullReply: ({prefillBody, replyAll = false}) {},
              onForward: () {},
              onOpenAiSettings: () {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('ИИ-резюме письма'), findsNothing);
      expect(summaryTriggered, 0);

      // 2. When AI is enabled, LLM waits for idle delay instead of blocking frame 1!
      await tester.pumpWidget(
        MaterialApp(
          theme: buildMailWingTheme(),
          home: Scaffold(
            body: ReadingPane(
              key: const ValueKey('enabled-pane'),
              message: msg,
              account: _makeAcc('acc-1', isDemo: true),
              isRu: true,
              blockRemoteImagesGlobal: true,
              aiEnabled: true,
              autoSummarizeOnOpen: true,
              hasActiveLlm: true,
              activeLlmLabel: 'Qwen 3 1.7B',
              idleAnalyzeDelay: const Duration(milliseconds: 80),
              onToggleStar: () {},
              onToggleRead: () {},
              onArchive: () {},
              onDelete: () {},
              onSnooze: (_) {},
              onAllowRemoteImages: () {},
              onRunAiSummary: (onToken) {
                summaryTriggered++;
                capturedOnToken = onToken;
                return completer.future;
              },
              onGenerateAiReply: (_, _, _) async =>
                  const AiComposeActionResult(text: '', poweredBy: 'local-nlp'),
              onSendQuickReply: (_) {},
              onOpenFullReply: ({prefillBody, replyAll = false}) {},
              onForward: () {},
              onOpenAiSettings: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(summaryTriggered, 0); // Has NOT blocked opening frame!

      // After idle delay -> auto-runs with progress bar!
      await tester.pump(const Duration(milliseconds: 100));
      expect(summaryTriggered, 1);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.textContaining('Скачать локальную нейросеть'), findsNothing);

      // Simulate streaming raw thinking + JSON tokens -> must NOT leak to UI!
      capturedOnToken?.call('<think>Secret reasoning</think>{"category":"priority","tldr":"Важно"}');
      await tester.pump();
      expect(find.textContaining('Secret reasoning'), findsNothing);
      expect(find.textContaining('"category"'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      completer.complete(msg.aiAnalysis);
      await tester.pumpAndSettle();
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    test('emptyFolder purges Trash and Spam both locally and on the IMAP server', () async {
      final fakeEngine = _FakeMailEngine();
      final acc = _makeAcc('real-1', isDemo: false);
      final now = DateTime.now().millisecondsSinceEpoch;
      final notifier = MailStoreNotifier(
        autoLoad: false,
        mailEngine: fakeEngine,
        initialState: MailStoreState(
          initialized: true,
          accounts: [acc],
          messages: [
            MailMessage(
              id: 't1',
              accountId: acc.id,
              threadId: 'th1',
              folder: MailFolder.trash,
              fromName: 'A',
              fromEmail: 'a@test.com',
              subject: 'Trash 1',
              bodyText: 'body',
              snippet: 'body',
              receivedAtMs: now,
            ),
            MailMessage(
              id: 's1',
              accountId: acc.id,
              threadId: 'th2',
              folder: MailFolder.spam,
              fromName: 'B',
              fromEmail: 'b@test.com',
              subject: 'Spam 1',
              bodyText: 'body',
              snippet: 'body',
              receivedAtMs: now,
            ),
            MailMessage(
              id: 'i1',
              accountId: acc.id,
              threadId: 'th3',
              folder: MailFolder.inbox,
              fromName: 'C',
              fromEmail: 'c@test.com',
              subject: 'Inbox 1',
              bodyText: 'body',
              snippet: 'body',
              receivedAtMs: now,
            ),
          ],
        ),
      );

      await notifier.emptyFolder(MailFolder.trash);
      expect(notifier.state.messages.any((m) => m.folder == MailFolder.trash), isFalse);
      expect(notifier.state.messages.any((m) => m.id == 'i1'), isTrue);
      expect(fakeEngine.emptiedRemoteFolders, [MailFolder.trash]);

      await notifier.emptyFolder(MailFolder.spam);
      expect(notifier.state.messages.any((m) => m.folder == MailFolder.spam), isFalse);
      expect(fakeEngine.emptiedRemoteFolders, [MailFolder.trash, MailFolder.spam]);
    });

    testWidgets(
        'Delete key moves selected email to Trash, skips when search is focused, and unread drops on switch',
        (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final acc = _makeAcc('acc-1', isDemo: true);
      final now = DateTime.now().millisecondsSinceEpoch;
      MailMessage makeMsg(String id, String subj, int offsetMs, bool isRead) =>
          MailMessage(
            id: id,
            accountId: acc.id,
            threadId: 'thr-$id',
            fromName: 'Author $id',
            fromEmail: '$id@example.com',
            subject: subj,
            bodyText: 'Body of $subj',
            snippet: 'Body of $subj',
            receivedAtMs: now - offsetMs,
            isRead: isRead,
          );

      final notifier = MailStoreNotifier(
        autoLoad: false,
        initialState: MailStoreState(
          initialized: true,
          accounts: [acc],
          installedModelIds: const {'qwen3-1.7b-q4'},
          settings: const AppSettings(
            lang: 'ru',
            mailSortMode: MailSortMode.unreadFirst,
            aiConfig: AiConfig(provider: AiProviderKind.offline),
          ),
          messages: [
            makeMsg('m1', 'Fresh Unread One', 1000, false),
            makeMsg('m2', 'Fresh Unread Two', 2000, false),
            makeMsg('m3', 'Already Read Three', 3000, true),
          ],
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

      // Section headers separate Unread and Read
      expect(find.text('НЕПРОЧИТАННЫЕ · 2'), findsOneWidget);
      expect(find.text('ПРОЧИТАННЫЕ · 1'), findsOneWidget);

      // Click m1 -> marked read, stays pinned in Unread while reading!
      await tester.tap(find.text('Fresh Unread One').first);
      await tester.pumpAndSettle();
      expect(notifier.state.messages.firstWhere((m) => m.id == 'm1').isRead, isTrue);
      expect(find.text('НЕПРОЧИТАННЫЕ · 2'), findsOneWidget);

      // Switch to m2 -> m1 drops into Read section!
      await tester.tap(find.text('Fresh Unread Two').first);
      await tester.pumpAndSettle();
      expect(find.text('НЕПРОЧИТАННЫЕ · 1'), findsOneWidget);
      expect(find.text('ПРОЧИТАННЫЕ · 2'), findsOneWidget);

      // Press Delete key while Search TextField is focused -> must NOT delete!
      final searchField = find.byType(TextField).first;
      await tester.tap(searchField);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(
        notifier.state.messages.firstWhere((m) => m.id == 'm2').folder,
        MailFolder.inbox,
      );

      // Unfocus search field and press Delete key -> m2 moves to Trash!
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(
        notifier.state.messages.firstWhere((m) => m.id == 'm2').folder,
        MailFolder.trash,
      );
      expect(find.text('Письмо перемещено в Корзину'), findsOneWidget);

      // Deleting an email already in Trash removes it permanently
      final permRes = await notifier.deleteMessage('m2');
      expect(permRes?.permanent, isTrue);
      expect(notifier.state.messages.any((m) => m.id == 'm2'), isFalse);

      // Quick filter chips & theme toggle work cleanly in both Dark and Light modes
      expect(find.text('Непрочитанные'), findsOneWidget);
      expect(find.text('С вложениями'), findsOneWidget);
      await notifier.toggleTheme();
      await tester.pumpAndSettle();
      expect(notifier.state.settings.isDarkTheme, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'S key toggles star only when not editing text, and toolbar Star button works',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final acc = MailAccount(
          id: 'acc-star',
          name: 'Work',
          email: 'work@example.com',
          providerId: 'gmail',
          colorHex: '#60CDFF',
          imapHost: 'imap.gmail.com',
          imapPort: 993,
          smtpHost: 'smtp.gmail.com',
          smtpPort: 465,
          username: 'work@example.com',
          isDemo: true,
        );
        final msg = MailMessage(
          id: 'ms1',
          accountId: acc.id,
          threadId: 't-ms1',
          fromName: 'Ivan',
          fromEmail: 'ivan@example.com',
          subject: 'Star Hotkey Test',
          bodyText: 'Check S hotkey behavior',
          snippet: 'Check S hotkey behavior',
          receivedAtMs: DateTime.now().millisecondsSinceEpoch,
          isRead: true,
          isStarred: false,
        );
        final notifier = MailStoreNotifier(
          autoLoad: false,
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

        // Focus search TextField -> pressing S must NOT toggle star
        await tester.tap(find.byType(TextField).first);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
        await tester.pumpAndSettle();
        expect(notifier.state.messages.first.isStarred, isFalse);

        // Unfocus -> pressing S toggles star ON, pressing S again toggles OFF
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
        await tester.pumpAndSettle();
        expect(notifier.state.messages.first.isStarred, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
        await tester.pumpAndSettle();
        expect(notifier.state.messages.first.isStarred, isFalse);

        // Toolbar Star button (left-aligned after Speed Reader) also toggles star
        final starBtn = find.byKey(const Key('toolbar_star_btn'));
        await tester.ensureVisible(starBtn);
        await tester.tap(starBtn);
        await tester.pumpAndSettle();
        expect(notifier.state.messages.first.isStarred, isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Mobile Fluent UI (390x844) renders cleanly and Android Back steps back instead of exiting',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final now = DateTime.now().millisecondsSinceEpoch;
        final acc = MailAccount(
          id: 'acc-mob',
          name: 'Mobile',
          email: 'mobile@mailwing.ru',
          providerId: 'yandex',
          colorHex: '#60CDFF',
          imapHost: 'imap.yandex.ru',
          imapPort: 993,
          smtpHost: 'smtp.yandex.ru',
          smtpPort: 465,
          username: 'mobile@mailwing.ru',
          isDemo: true,
        );
        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 'mob1',
                accountId: acc.id,
                threadId: 'tm1',
                fromName: 'Екатерина Морозова',
                fromEmail: 'k@mailwing.ru',
                subject: 'Мобильный дизайн MailWing',
                bodyText: 'Проверка мобильного интерфейса и кнопки назад.',
                snippet: 'Проверка мобильного интерфейса...',
                receivedAtMs: now - 1000,
                isRead: false,
              ),
              MailMessage(
                id: 'mob2',
                accountId: acc.id,
                threadId: 'tm2',
                fromName: 'Дмитрий Волков',
                fromEmail: 'd@mailwing.ru',
                subject: 'Второе письмо',
                bodyText: 'Текст второго письма.',
                snippet: 'Текст второго письма.',
                receivedAtMs: now - 2000,
                isRead: true,
              ),
            ],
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

        // Bottom one-handed bar renders cleanly
        expect(find.text('Папки'), findsOneWidget);
        expect(find.text('Поиск'), findsOneWidget);
        expect(find.text('Написать'), findsOneWidget);

        // Tap message card -> opens Mobile Reading Screen with position counter & 6-button bar
        await tester.tap(find.text('Мобильный дизайн MailWing'));
        await tester.pumpAndSettle();
        expect(find.text('1 из 2'), findsOneWidget);
        expect(find.text('Ответить'), findsOneWidget);
        expect(find.text('Ещё'), findsOneWidget);

        // System Android Back from Reading Screen -> returns to Inbox list (NOT exit!)
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Папки'), findsOneWidget);
        expect(find.text('1 из 2'), findsNothing);

        // Toggle search open -> System Back closes search first
        await tester.tap(find.text('Поиск'));
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsNothing);

        // System Back at root Inbox -> shows double-back exit warning instead of exiting
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Нажмите «Назад» ещё раз для выхода'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Mobile reading supports swipe prev/next, compact tracker shield pill, and toggleable auto-hide header on scroll',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        ReadingPane.skipBootCooldownForTests = true;
        addTearDown(() => ReadingPane.skipBootCooldownForTests = false);

        final now = DateTime.now().millisecondsSinceEpoch;
        const acc = MailAccount(
          id: 'acc_mob_ux',
          name: 'Mobile UX',
          email: 'mobux@mailwing.ru',
          providerId: 'yandex',
          colorHex: '#60CDFF',
          imapHost: 'imap.yandex.ru',
          imapPort: 993,
          smtpHost: 'smtp.yandex.ru',
          smtpPort: 465,
          username: 'mobux@mailwing.ru',
          isDemo: true,
        );
        final longBody = List.generate(
          45,
          (i) => 'Абзац письма №${i + 1}: подробный текст уведомления для проверки прокрутки и скрытия верхней шапки.',
        ).join('\n\n');
        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            settings: const AppSettings(
              lang: 'ru',
              autoHideReadingHeader: true,
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 'sw1',
                accountId: acc.id,
                threadId: 'tsw1',
                fromName: 'Москвёнок',
                fromEmail: 'moskvenok@mos.ru',
                subject: 'Выход из детского сада',
                bodyText: longBody,
                bodyHtml:
                    '<img src="https://tracker.mos.ru/pixel.gif" width="1" height="1"><p>Первое письмо с трекером</p>',
                snippet: 'Первое письмо...',
                receivedAtMs: now - 1000,
                isRead: false,
              ),
              MailMessage(
                id: 'sw2',
                accountId: acc.id,
                threadId: 'tsw2',
                fromName: 'Команда MailWing',
                fromEmail: 'team@mailwing.ru',
                subject: 'Длинное текстовое письмо',
                bodyText: longBody,
                snippet: 'Второе длинное письмо...',
                receivedAtMs: now - 2000,
                isRead: true,
              ),
            ],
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

        // Open first email (has 1 tracker pixel)
        await tester.tap(find.text('Выход из детского сада'));
        await tester.pumpAndSettle();

        // Compact green shield pill shows count "1", bulky tracker banner text is gone
        expect(find.byKey(const Key('tracker_shield_badge')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('tracker_shield_badge')),
            matching: find.text('1'),
          ),
          findsOneWidget,
        );
        expect(find.text('Заблокировано трекеров: 1'), findsNothing);
        expect(find.text('1 из 2'), findsOneWidget);

        // Swipe LEFT -> navigates to next message (2 из 2)
        await tester.fling(
          find.byType(ReadingPane),
          const Offset(-220, 0),
          900,
        );
        await tester.pumpAndSettle();
        expect(find.text('2 из 2'), findsOneWidget);
        expect(find.text('Длинное текстовое письмо'), findsOneWidget);

        // Scroll DOWN long plain-text email -> auto-hides top header and shows reveal handle
        expect(find.byKey(const Key('mobile_reading_top_bar')), findsOneWidget);
        await tester.dragFrom(const Offset(195, 500), const Offset(0, -320));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('mobile_reading_top_bar')), findsNothing);
        expect(
          find.byKey(const Key('reading_header_reveal_handle')),
          findsOneWidget,
        );

        // Wait past debounce cooldown, tap reveal handle -> header returns smoothly
        await tester.pump(const Duration(milliseconds: 320));
        await tester.tap(find.byKey(const Key('reading_header_reveal_handle')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('mobile_reading_top_bar')), findsOneWidget);

        // Disable autoHideReadingHeader -> scrolling down keeps top header visible
        await notifier.updateSettings(
          notifier.state.settings.copyWith(autoHideReadingHeader: false),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 320));
        await tester.dragFrom(const Offset(195, 500), const Offset(0, -320));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('mobile_reading_top_bar')), findsOneWidget);

        // Swipe RIGHT -> navigates back to previous message (1 из 2)
        await tester.fling(
          find.byType(ReadingPane),
          const Offset(220, 0),
          900,
        );
        await tester.pumpAndSettle();
        expect(find.text('1 из 2'), findsOneWidget);
        expect(find.text('Выход из детского сада'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'markNotSpam moves Spam message to Inbox on IMAP, trusts sender, and auto-rescues future emails from that sender',
      () async {
        final fakeEngine = _FakeMailEngine();
        final acc = _makeAcc('gmail-1', isDemo: false);
        final now = DateTime.now().millisecondsSinceEpoch;
        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: fakeEngine,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            messages: [
              MailMessage(
                id: 'sp1',
                accountId: acc.id,
                threadId: 'tsp1',
                remoteFolder: '[Gmail]/Spam',
                remoteUid: 42,
                messageIdHeader: '<sp1@trusted.ru>',
                folder: MailFolder.spam,
                fromName: 'Полезная рассылка',
                fromEmail: 'News@Trusted.RU',
                subject: 'Важный чек',
                bodyText: 'Чек об оплате.',
                snippet: 'Чек об оплате.',
                receivedAtMs: now - 5000,
              ),
            ],
          ),
        );

        await notifier.markNotSpam('sp1');
        await Future<void>.delayed(Duration.zero);

        final rescued = notifier.state.messages.firstWhere((m) => m.id == 'sp1');
        expect(rescued.folder, MailFolder.inbox);
        expect(rescued.remoteFolder, 'INBOX');
        expect(notifier.state.settings.trustedSenders, contains('news@trusted.ru'));
        expect(
          fakeEngine.movedRemoteMessages,
          contains(('sp1', MailFolder.inbox)),
        );

        // Next sync: server puts a new email from the same sender in Spam -> auto-rescued to Inbox!
        fakeEngine.nextSyncMessages = [
          MailMessage(
            id: 'sp2',
            accountId: acc.id,
            threadId: 'tsp2',
            remoteFolder: '[Gmail]/Spam',
            remoteUid: 43,
            messageIdHeader: '<sp2@trusted.ru>',
            folder: MailFolder.spam,
            fromName: 'Полезная рассылка',
            fromEmail: 'news@trusted.ru',
            subject: 'Следующий чек',
            bodyText: 'Новый чек.',
            snippet: 'Новый чек.',
            receivedAtMs: now,
          ),
        ];
        await notifier.syncAccount(acc.id);
        await Future<void>.delayed(Duration.zero);

        final autoRescued = notifier.state.messages.firstWhere((m) => m.id == 'sp2');
        expect(autoRescued.folder, MailFolder.inbox);
        expect(
          fakeEngine.movedRemoteMessages,
          contains(('sp2', MailFolder.inbox)),
        );

        // Explicitly moving back to Spam removes sender from trustedSenders
        await notifier.moveToFolder('sp2', MailFolder.spam);
        expect(
          notifier.state.settings.trustedSenders,
          isNot(contains('news@trusted.ru')),
        );
      },
    );

    testWidgets(
      'Spam email shows "Не спам" button in Desktop toolbar & banner and Mobile bottom bar',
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
        final acc = _makeAcc('spam-ui', isDemo: true);
        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 'sp_ui_1',
                accountId: acc.id,
                threadId: 'tspu1',
                folder: MailFolder.spam,
                fromName: 'Интернет-магазин',
                fromEmail: 'order@shop.ru',
                subject: 'Ваш заказ подтверждён',
                bodyText: 'Номер заказа #777.',
                snippet: 'Номер заказа #777.',
                receivedAtMs: now,
              ),
            ],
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

        // Open Spam folder on Desktop -> first spam email opens automatically
        await tester.tap(find.text('Спам'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('toolbar_not_spam_btn')), findsOneWidget);
        expect(find.byKey(const Key('spam_banner_not_spam_btn')), findsOneWidget);

        // Tap "Не спам" -> moves to Inbox & adds order@shop.ru to trustedSenders
        await tester.tap(find.byKey(const Key('spam_banner_not_spam_btn')));
        await tester.pumpAndSettle();

        expect(
          notifier.state.messages.firstWhere((m) => m.id == 'sp_ui_1').folder,
          MailFolder.inbox,
        );
        expect(
          notifier.state.settings.trustedSenders,
          contains('order@shop.ru'),
        );

        // Move back to Spam and verify Mobile bottom bar shows "Не спам" instead of "В архив"
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await notifier.moveToFolder('sp_ui_1', MailFolder.spam);
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Ваш заказ подтверждён').first);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('mobile_not_spam_btn')), findsOneWidget);
        expect(find.byKey(const Key('spam_banner_not_spam_btn')), findsOneWidget);
        await tester.tap(find.byKey(const Key('mobile_not_spam_btn')));
        await tester.pumpAndSettle();
        expect(
          notifier.state.messages.firstWhere((m) => m.id == 'sp_ui_1').folder,
          MailFolder.inbox,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Account circle color can be customized in Settings and appears in bottom-right of Desktop and Mobile email cards',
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
          id: 'acc_col_1',
          name: 'Яндекс Дом',
          email: 'home@yandex.ru',
          providerId: 'yandex',
          colorHex: '#10B981',
          imapHost: 'imap.yandex.ru',
          smtpHost: 'smtp.yandex.ru',
          username: 'home@yandex.ru',
          isDemo: true,
        );
        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 'col_m1',
                accountId: acc.id,
                threadId: 'tc1',
                folder: MailFolder.inbox,
                fromName: 'Москвёнок',
                fromEmail: 'moskvenok@mos.ru',
                subject: 'Проверка цвета аккаунта',
                bodyText: 'Текст письма.',
                snippet: 'Текст письма.',
                receivedAtMs: now,
              ),
            ],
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

        // Desktop card displays mini account badge in bottom-right corner
        expect(
          find.byKey(const Key('email_account_badge_col_m1')),
          findsOneWidget,
        );

        // Open Settings -> customize BOTH letters ("ДОМ") and circle color (#F43F5E)
        await tester.tap(find.text('Настройки').first);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('account_color_btn_acc_col_1')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('account_badge_label_field')),
          'ДОМ',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('color_swatch_#F43F5E')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('save_account_badge_btn')));
        await tester.pumpAndSettle();

        final updatedAcc =
            notifier.state.accounts.firstWhere((a) => a.id == 'acc_col_1');
        expect(updatedAcc.colorHex, '#F43F5E');
        expect(updatedAcc.badgeLabel, 'ДОМ');

        // Return to Inbox and check Mobile card renders the mini account badge with new color & custom letters
        await tester.ensureVisible(find.text('Входящие').first);
        await tester.tap(find.text('Входящие').first);
        await tester.pumpAndSettle();
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpAndSettle();

        final badgeFinder = find.byKey(const Key('email_account_badge_col_m1'));
        expect(badgeFinder, findsOneWidget);
        expect(
          find.descendant(of: badgeFinder, matching: find.text('ДОМ')),
          findsOneWidget,
        );
        final container = tester.widget<Container>(badgeFinder);
        final dec = container.decoration as BoxDecoration;
        expect(dec.color, parseAccountColor('#F43F5E'));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Settings screen renders cross-device Export and Import (.mwbackup) buttons',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: const MailStoreState(
            initialized: true,
            settings: AppSettings(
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

        await tester.tap(find.text('Настройки').first);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('settings_export_backup_btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings_import_backup_btn')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Desktop ArrowDown/ArrowUp navigates messages after clicking a message, including under Unread filter',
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
          id: 'acc_nav_1',
          name: 'Work',
          email: 'work@example.com',
          providerId: 'yandex',
          colorHex: '#38BDF8',
          imapHost: 'imap.yandex.ru',
          smtpHost: 'smtp.yandex.ru',
          username: 'work@example.com',
          isDemo: true,
        );
        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 'm1',
                accountId: acc.id,
                threadId: 't1',
                folder: MailFolder.inbox,
                fromName: 'Отправитель 1',
                fromEmail: 's1@example.com',
                subject: 'Письмо 1',
                bodyText: 'Тело 1',
                snippet: 'Сниппет 1',
                receivedAtMs: now - 1000,
                isRead: false,
              ),
              MailMessage(
                id: 'm2',
                accountId: acc.id,
                threadId: 't2',
                folder: MailFolder.inbox,
                fromName: 'Отправитель 2',
                fromEmail: 's2@example.com',
                subject: 'Письмо 2',
                bodyText: 'Тело 2',
                snippet: 'Сниппет 2',
                receivedAtMs: now - 2000,
                isRead: false,
              ),
              MailMessage(
                id: 'm3',
                accountId: acc.id,
                threadId: 't3',
                folder: MailFolder.inbox,
                fromName: 'Отправитель 3',
                fromEmail: 's3@example.com',
                subject: 'Письмо 3',
                bodyText: 'Тело 3',
                snippet: 'Сниппет 3',
                receivedAtMs: now - 3000,
                isRead: false,
              ),
              MailMessage(
                id: 'm4',
                accountId: acc.id,
                threadId: 't4',
                folder: MailFolder.inbox,
                fromName: 'Отправитель 4',
                fromEmail: 's4@example.com',
                subject: 'Письмо 4',
                bodyText: 'Тело 4',
                snippet: 'Сниппет 4',
                receivedAtMs: now - 4000,
                isRead: false,
              ),
            ],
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

        // Click sidebar folder first (reproduces sidebar InkWell focus capture),
        // then switch to Unread chip and click Письмо 1.
        await tester.ensureVisible(find.text('Входящие').first);
        await tester.tap(find.text('Входящие').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Непрочитанные').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Письмо 1').first);
        await tester.pumpAndSettle();

        expect(notifier.state.messages.firstWhere((m) => m.id == 'm1').isRead, isTrue);
        expect(find.text('Тело 1'), findsWidgets);

        // Press ArrowDown -> should advance to Письмо 2 (not jump folders!)
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();

        expect(find.text('Отправленные'), findsOneWidget); // only in sidebar, not header
        expect(notifier.state.messages.firstWhere((m) => m.id == 'm2').isRead, isTrue);
        expect(find.text('Тело 2'), findsWidgets);

        // Press ArrowDown again -> should advance to Письмо 3
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();

        expect(notifier.state.messages.firstWhere((m) => m.id == 'm3').isRead, isTrue);
        expect(find.text('Тело 3'), findsWidgets);

        // Switch to All filter, tap Письмо 3, then press ArrowUp -> Письмо 2
        await tester.tap(find.text('Все').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Письмо 3').first);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();

        expect(find.text('Тело 2'), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Desktop ArrowDown/ArrowUp navigates folders after clicking a folder, and switches back to messages on message click',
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
          id: 'acc_nav_2',
          name: 'Work',
          email: 'work@example.com',
          providerId: 'yandex',
          colorHex: '#38BDF8',
          imapHost: 'imap.yandex.ru',
          smtpHost: 'smtp.yandex.ru',
          username: 'work@example.com',
          isDemo: true,
        );
        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 'in1',
                accountId: acc.id,
                threadId: 'tin1',
                folder: MailFolder.inbox,
                fromName: 'Inbox 1',
                fromEmail: 'in1@example.com',
                subject: 'Входящее 1',
                bodyText: 'Контент входящего 1',
                snippet: 'Сниппет входящего 1',
                receivedAtMs: now - 1000,
              ),
              MailMessage(
                id: 'in2',
                accountId: acc.id,
                threadId: 'tin2',
                folder: MailFolder.inbox,
                fromName: 'Inbox 2',
                fromEmail: 'in2@example.com',
                subject: 'Входящее 2',
                bodyText: 'Контент входящего 2',
                snippet: 'Сниппет входящего 2',
                receivedAtMs: now - 2000,
              ),
              MailMessage(
                id: 'sent1',
                accountId: acc.id,
                threadId: 'ts1',
                folder: MailFolder.sent,
                fromName: 'Я',
                fromEmail: 'work@example.com',
                subject: 'Исходящее 1',
                bodyText: 'Контент исходящего 1',
                snippet: 'Сниппет исходящего 1',
                receivedAtMs: now - 3000,
              ),
            ],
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

        // Click Inbox in sidebar -> ArrowDown moves folder to Sent
        await tester.ensureVisible(find.text('Входящие').first);
        await tester.tap(find.text('Входящие').first);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();

        expect(find.text('Исходящее 1'), findsWidgets);
        expect(find.text('Контент исходящего 1'), findsWidgets);

        // ArrowUp returns to Inbox
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();

        expect(find.text('Входящее 1'), findsWidgets);

        // Click an Inbox message -> ArrowDown moves to next Inbox message, staying in Inbox
        await tester.tap(find.text('Входящее 1').first);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();

        expect(find.text('Контент входящего 2'), findsWidgets);
        expect(find.text('Исходящее 1'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Desktop ArrowDown/ArrowUp does not hijack navigation while Search TextField is focused',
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
          id: 'acc_nav_3',
          name: 'Work',
          email: 'work@example.com',
          providerId: 'yandex',
          colorHex: '#38BDF8',
          imapHost: 'imap.yandex.ru',
          smtpHost: 'smtp.yandex.ru',
          username: 'work@example.com',
          isDemo: true,
        );
        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 's1',
                accountId: acc.id,
                threadId: 'ts_1',
                folder: MailFolder.inbox,
                fromName: 'Sender 1',
                fromEmail: 's1@example.com',
                subject: 'Первое письмо',
                bodyText: 'Первое тело',
                snippet: 'Первый сниппет',
                receivedAtMs: now - 1000,
              ),
              MailMessage(
                id: 's2',
                accountId: acc.id,
                threadId: 'ts_2',
                folder: MailFolder.inbox,
                fromName: 'Sender 2',
                fromEmail: 's2@example.com',
                subject: 'Второе письмо',
                bodyText: 'Второе тело',
                snippet: 'Второй сниппет',
                receivedAtMs: now - 2000,
              ),
            ],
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

        await tester.tap(find.text('Первое письмо').first);
        await tester.pumpAndSettle();
        expect(find.text('Первое тело'), findsWidgets);

        await tester.tap(find.byType(TextField).first);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();

        expect(find.text('Первое тело'), findsWidgets);
        expect(find.text('Второе тело'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'All modal dialogs follow active Light and Dark app theme',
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
          id: 'acc_theme_1',
          name: 'Work',
          email: 'work@example.com',
          providerId: 'yandex',
          colorHex: '#38BDF8',
          imapHost: 'imap.yandex.ru',
          smtpHost: 'smtp.yandex.ru',
          username: 'work@example.com',
          isDemo: true,
        );
        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            settings: const AppSettings(
              lang: 'ru',
              isDarkTheme: false,
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 'theme_m1',
                accountId: acc.id,
                threadId: 'tt1',
                folder: MailFolder.inbox,
                fromName: 'Отправитель',
                fromEmail: 'sender@example.com',
                subject: 'Проверка светлой темы',
                bodyText: 'Текст для проверки темы и скорочтения.',
                snippet: 'Сниппет',
                receivedAtMs: now - 1000,
              ),
            ],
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
        await tester.pumpAndSettle();

        // 1. ComposeDialog in Light theme
        await tester.tap(find.text('Написать').first);
        await tester.pumpAndSettle();
        final composeDialog = tester.widget<Dialog>(find.byType(Dialog));
        expect(composeDialog.backgroundColor, MailPalette.light.cardElevated);
        final composeTitle = tester.widget<Text>(find.text('Новое письмо'));
        expect(composeTitle.style?.color, MailPalette.light.textTitle);
        await tester.tap(find.byIcon(Icons.close_rounded).last);
        await tester.pumpAndSettle();

        // 2. SpeedReaderDialog in Light theme
        await tester.ensureVisible(find.text('Скорочтение').first);
        await tester.tap(find.text('Скорочтение').first);
        await tester.pumpAndSettle();
        final speedDialog = tester.widget<Dialog>(find.byType(Dialog));
        expect(speedDialog.backgroundColor, MailPalette.light.cardElevated);
        await tester.tap(find.byIcon(Icons.close_rounded).last);
        await tester.pumpAndSettle();

        // 4. AddAccountDialog in Light theme
        await tester.pumpWidget(
          MaterialApp(
            theme: buildMailWingTheme(isDark: false),
            home: Scaffold(
              body: AddAccountDialog(
                isRu: true,
                mailEngine: MailEngineService(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final addDialog = tester.widget<Dialog>(find.byType(Dialog));
        expect(addDialog.backgroundColor, MailPalette.light.cardElevated);
        final addTitle = tester.widget<Text>(find.text('Подключить почту'));
        expect(addTitle.style?.color, MailPalette.light.textTitle);

        // 5. ComposeDialog in Dark theme
        await tester.pumpWidget(
          MaterialApp(
            theme: buildMailWingTheme(isDark: true),
            home: Scaffold(
              body: ComposeDialog(
                isRu: true,
                accounts: const [acc],
                onAiTransform: (text, action) async => AiComposeActionResult(
                  text: text,
                  poweredBy: 'test',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final darkComposeDialog = tester.widget<Dialog>(find.byType(Dialog));
        expect(darkComposeDialog.backgroundColor, MailPalette.dark.cardElevated);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Folder badges display exact counts above 99 instead of 99+',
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
        final acc = _makeAcc('badge_acc', isDemo: true);
        final msgs = List<MailMessage>.generate(
          125,
          (i) => MailMessage(
            id: 'b_m_$i',
            accountId: acc.id,
            threadId: 'tb_$i',
            folder: MailFolder.inbox,
            fromName: 'Sender $i',
            fromEmail: 's$i@example.com',
            subject: 'Subject $i',
            bodyText: 'Body $i',
            snippet: 'Snippet $i',
            receivedAtMs: now - i * 1000,
            isRead: false,
          ),
        );
        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
            messages: msgs,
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

        expect(find.text('125'), findsWidgets);
        expect(find.text('99+'), findsNothing);

        // Resize to Mobile and verify mobile badges also show exact count 125
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpAndSettle();

        expect(find.text('125'), findsWidgets);
        expect(find.text('99+'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'loadAllOlderMessages downloads all older batches down to UID 1 and UI exposes Load all older button',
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
        final acc1 = _makeAcc('real_1', isDemo: false);
        final acc2 = _makeAcc('real_2', isDemo: false);
        final fakeEngine = _FakeMailEngine()
          ..onLoadOlder = (beforeUid, count) {
            if (beforeUid <= 1) return const [];
            final start = beforeUid - 1;
            final stop = (beforeUid - count) < 1 ? 1 : (beforeUid - count);
            final out = <MailMessage>[];
            for (var uid = start; uid >= stop; uid--) {
              out.add(
                MailMessage(
                  id: 'old_$uid',
                  accountId: acc1.id,
                  threadId: 'to_$uid',
                  remoteFolder: 'INBOX',
                  remoteUid: uid,
                  messageIdHeader: '<old_$uid@example.com>',
                  folder: MailFolder.inbox,
                  fromName: 'Old $uid',
                  fromEmail: 'old$uid@example.com',
                  subject: 'Old Subject $uid',
                  bodyText: 'Old Body $uid',
                  snippet: 'Old Snippet $uid',
                  receivedAtMs: now - (300 - uid) * 1000,
                ),
              );
            }
            return out;
          };

        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: fakeEngine,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc1],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 'cur_250',
                accountId: acc1.id,
                threadId: 'tc_250',
                remoteFolder: 'INBOX',
                remoteUid: 250,
                messageIdHeader: '<cur_250@example.com>',
                folder: MailFolder.inbox,
                fromName: 'Latest',
                fromEmail: 'latest@example.com',
                subject: 'Latest 250',
                bodyText: 'Body 250',
                snippet: 'Snippet 250',
                receivedAtMs: now,
              ),
            ],
          ),
        );

        final added = await notifier.loadAllOlderMessages(
          folder: MailFolder.inbox,
          batchSize: 100,
        );
        expect(added, 249);
        expect(notifier.state.messages.length, 250);
        expect(fakeEngine.loadOlderBeforeUids, [250, 150, 50]);
        expect(notifier.state.loadingOlder, isFalse);
        expect(notifier.state.loadingAllOlder, isFalse);
        expect(notifier.state.statusMessage, contains('249'));

        // Pump UI in All Mailboxes mode with 2 real accounts -> verify explicit "+100 / ящик" & "Скачать все старые"
        final uiNotifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: fakeEngine,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc1, acc2],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 'ui_m1',
                accountId: acc1.id,
                threadId: 'tui_1',
                remoteFolder: 'INBOX',
                remoteUid: 10,
                folder: MailFolder.inbox,
                fromName: 'Sender',
                fromEmail: 's@example.com',
                subject: 'Msg 1',
                bodyText: 'Body 1',
                snippet: 'Snippet 1',
                receivedAtMs: now,
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [mailStoreProvider.overrideWith((_) => uiNotifier)],
            child: MaterialApp(
              theme: buildMailWingTheme(),
              home: const MailShellScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('load_all_older_btn')), findsOneWidget);
        expect(find.textContaining('+100 / ящик'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Desktop resizable splitters change sidebar width, message list width, and quick reply height and persist',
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
        final acc = _makeAcc('split_acc', isDemo: true);
        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 'sp_msg_1',
                accountId: acc.id,
                threadId: 'tsp_1',
                folder: MailFolder.inbox,
                fromName: 'Alice',
                fromEmail: 'alice@example.com',
                subject: 'Resizable Layout',
                bodyText: 'Email body text for resize check.',
                snippet: 'Email body text',
                receivedAtMs: now,
              ),
            ],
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

        expect(find.byKey(const Key('splitter_sidebar')), findsOneWidget);
        expect(find.byKey(const Key('splitter_message_list')), findsOneWidget);
        expect(find.byKey(const Key('splitter_quick_reply')), findsOneWidget);

        await tester.drag(
          find.byKey(const Key('splitter_sidebar')),
          const Offset(80, 0),
        );
        await tester.pumpAndSettle();
        expect(notifier.state.settings.sidebarWidth, closeTo(304.0, 2.0));

        await tester.drag(
          find.byKey(const Key('splitter_message_list')),
          const Offset(70, 0),
        );
        await tester.pumpAndSettle();
        expect(notifier.state.settings.messageListWidth, closeTo(440.0, 2.0));

        await tester.drag(
          find.byKey(const Key('splitter_quick_reply')),
          const Offset(0, -100),
        );
        await tester.pumpAndSettle();
        expect(notifier.state.settings.quickReplyHeight, closeTo(228.0, 2.0));

        await tester.tap(find.byKey(const Key('splitter_sidebar')));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.byKey(const Key('splitter_sidebar')));
        await tester.pumpAndSettle();
        expect(notifier.state.settings.sidebarWidth, closeTo(244.0, 1.0));

        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Sync button syncs all accounts in All Mailboxes mode and only the selected account when one mailbox is active',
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
        final fakeEngine = _FakeMailEngine();
        const accA = MailAccount(
          id: 'acc_a',
          name: 'Яндекс Работа',
          email: 'work@yandex.ru',
          providerId: 'yandex',
          colorHex: '#F59E0B',
          imapHost: 'imap.yandex.ru',
          smtpHost: 'smtp.yandex.ru',
          username: 'work@yandex.ru',
          isDemo: false,
        );
        const accB = MailAccount(
          id: 'acc_b',
          name: 'Gmail Личная',
          email: 'me@gmail.com',
          providerId: 'gmail',
          colorHex: '#38BDF8',
          imapHost: 'imap.gmail.com',
          smtpHost: 'smtp.gmail.com',
          username: 'me@gmail.com',
          isDemo: false,
        );
        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: fakeEngine,
          initialState: MailStoreState(
            initialized: true,
            accounts: const [accA, accB],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 'sync_m1',
                accountId: accA.id,
                threadId: 'tsync_1',
                folder: MailFolder.inbox,
                fromName: 'Sender',
                fromEmail: 'sender@example.com',
                subject: 'Sync Scope Check',
                bodyText: 'Body',
                snippet: 'Body',
                receivedAtMs: now,
              ),
            ],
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

        await tester.tap(find.byKey(const Key('list_header_sync_btn')));
        await tester.pumpAndSettle();
        expect(fakeEngine.syncedAccountIds, ['acc_a', 'acc_b']);

        fakeEngine.syncedAccountIds.clear();
        await tester.tap(find.text('Все ящики').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Gmail Личная').last);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('list_header_sync_btn')));
        await tester.pumpAndSettle();
        expect(fakeEngine.syncedAccountIds, ['acc_b']);

        var titlebarSynced = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildMailWingTheme(isDark: false),
            home: Scaffold(
              body: FramelessTitleBar(
                version: '2.2.21',
                isRu: true,
                isDark: false,
                isSyncing: false,
                syncScopeLabel: 'Gmail Личная',
                onToggleTheme: () {},
                onToggleLang: () {},
                onSync: () => titlebarSynced = true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('titlebar_sync_btn')), findsOneWidget);
        expect(find.text('Синхронизировать'), findsOneWidget);
        await tester.tap(find.byKey(const Key('titlebar_sync_btn')));
        await tester.pumpAndSettle();
        expect(titlebarSynced, isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Server labels appear in sidebar with exact unread counts, lazy-load without Inbox duplicates, and expand/collapse',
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
        final fakeEngine = _FakeMailEngine();
        const customList = <MailCustomFolder>[
          MailCustomFolder(
            path: 'WordPress',
            name: 'WordPress',
            totalCount: 120,
            unreadCount: 42,
          ),
          MailCustomFolder(
            path: 'skladchik.com',
            name: 'skladchik.com',
            totalCount: 20,
            unreadCount: 6,
          ),
          MailCustomFolder(
            path: 'Регистрации',
            name: 'Регистрации',
            totalCount: 15,
            unreadCount: 0,
          ),
          MailCustomFolder(path: 'Label 4', name: 'Label 4'),
          MailCustomFolder(path: 'Label 5', name: 'Label 5'),
          MailCustomFolder(path: 'Label 6', name: 'Label 6'),
          MailCustomFolder(path: 'Label 7', name: 'Label 7'),
          MailCustomFolder(path: 'Label 8', name: 'Label 8'),
          MailCustomFolder(path: 'Label 9', name: 'Label 9'),
          MailCustomFolder(path: 'Label 10', name: 'Label 10'),
        ];
        const acc = MailAccount(
          id: 'gmail_lbl_1',
          name: 'Gmail',
          email: 'user@gmail.com',
          providerId: 'gmail',
          colorHex: '#38BDF8',
          imapHost: 'imap.gmail.com',
          smtpHost: 'smtp.gmail.com',
          username: 'user@gmail.com',
          isDemo: false,
          customFolders: customList,
        );
        fakeEngine.onSyncCustomFolder = (account, folder) {
          if (folder.path != 'WordPress') return const [];
          return [
            MailMessage(
              id: 'dup_from_wp',
              accountId: account.id,
              threadId: 't_shared',
              remoteFolder: 'WordPress',
              remoteUid: 501,
              messageIdHeader: '<shared@example.com>',
              folder: MailFolder.custom,
              fromName: 'Shared Sender',
              fromEmail: 'shared@example.com',
              subject: 'Shared Subject',
              bodyText: 'Shared body',
              snippet: 'Shared snippet',
              receivedAtMs: now - 1000,
              serverLabels: const ['WordPress'],
            ),
            MailMessage(
              id: 'wp_only_1',
              accountId: account.id,
              threadId: 't_wp',
              remoteFolder: 'WordPress',
              remoteUid: 502,
              messageIdHeader: '<wp_only@example.com>',
              folder: MailFolder.custom,
              fromName: 'WP Bot',
              fromEmail: 'wp@example.com',
              subject: 'WP Only Subject',
              bodyText: 'WP only body',
              snippet: 'WP only snippet',
              receivedAtMs: now - 2000,
              serverLabels: const ['WordPress'],
            ),
          ];
        };

        final notifier = MailStoreNotifier(
          autoLoad: false,
          mailEngine: fakeEngine,
          initialState: MailStoreState(
            initialized: true,
            accounts: const [acc],
            settings: const AppSettings(
              lang: 'ru',
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              MailMessage(
                id: 'in_shared',
                accountId: acc.id,
                threadId: 't_shared',
                remoteFolder: 'INBOX',
                remoteUid: 100,
                messageIdHeader: '<shared@example.com>',
                folder: MailFolder.inbox,
                fromName: 'Shared Sender',
                fromEmail: 'shared@example.com',
                subject: 'Shared Subject',
                bodyText: 'Shared body',
                snippet: 'Shared snippet',
                receivedAtMs: now - 1000,
              ),
            ],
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

        expect(find.text('WordPress'), findsOneWidget);
        expect(find.text('42'), findsOneWidget);
        expect(find.text('skladchik.com'), findsOneWidget);
        expect(find.text('6'), findsOneWidget);
        expect(find.text('Ещё (2)'), findsOneWidget);

        await tester.ensureVisible(find.text('Ещё (2)').first);
        await tester.tap(find.text('Ещё (2)').first);
        await tester.pumpAndSettle();
        expect(find.text('Свернуть'), findsOneWidget);
        expect(find.text('Label 10'), findsOneWidget);

        await tester.ensureVisible(find.text('WordPress').first);
        await tester.tap(find.text('WordPress').first);
        await tester.pumpAndSettle();

        expect(fakeEngine.syncedCustomFolders, [(acc.id, 'WordPress')]);
        expect(find.text('Shared Subject'), findsWidgets);
        expect(find.text('WP Only Subject'), findsWidgets);
        expect(notifier.state.messages.length, 2);

        await tester.drag(find.byType(ListView).first, const Offset(0, 600));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Входящие').first);
        await tester.tap(find.text('Входящие').first);
        await tester.pumpAndSettle();
        expect(find.text('Shared Subject'), findsWidgets);
        expect(find.text('WP Only Subject'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Unified Inbox mobile swipe preserves exact feed order across accounts, unreadFirst, and unread quick filter',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        ReadingPane.skipBootCooldownForTests = true;
        addTearDown(() => ReadingPane.skipBootCooldownForTests = false);

        final now = DateTime.now().millisecondsSinceEpoch;
        final acc1 = _makeAcc('uni_1', isDemo: true);
        final acc2 = _makeAcc('uni_2', isDemo: true).copyWith(
          name: 'Yandex',
          email: 'uni2@yandex.ru',
          providerId: 'yandex',
          colorHex: '#F59E0B',
        );

        final notifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [acc1, acc2],
            settings: const AppSettings(
              lang: 'ru',
              mailSortMode: MailSortMode.unreadFirst,
              aiConfig: AiConfig(enabled: false),
            ),
            messages: [
              // 1st in unreadFirst feed (unread, newer) — acc1
              MailMessage(
                id: 'u_m1',
                accountId: acc1.id,
                threadId: 'tu1',
                fromName: 'Отправитель 1',
                fromEmail: 's1@example.com',
                subject: 'Единый поток 1',
                bodyText: 'Содержимое первого письма',
                snippet: 'Сниппет 1',
                receivedAtMs: now - 1000,
                isRead: false,
              ),
              // 2nd in unreadFirst feed (unread, older) — acc2
              MailMessage(
                id: 'u_m2',
                accountId: acc2.id,
                threadId: 'tu2',
                fromName: 'Отправитель 2',
                fromEmail: 's2@yandex.ru',
                subject: 'Единый поток 2',
                bodyText: 'Содержимое второго письма',
                snippet: 'Сниппет 2',
                receivedAtMs: now - 3000,
                isRead: false,
              ),
              // 3rd in unreadFirst feed (already read, timestamp BETWEEN m1 & m2!) — acc1
              MailMessage(
                id: 'u_m3',
                accountId: acc1.id,
                threadId: 'tu3',
                fromName: 'Отправитель 3',
                fromEmail: 's3@example.com',
                subject: 'Единый поток 3',
                bodyText: 'Содержимое третьего письма',
                snippet: 'Сниппет 3',
                receivedAtMs: now - 2000,
                isRead: true,
              ),
            ],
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

        // Tap 1st email in Unified Inbox feed
        await tester.tap(find.text('Единый поток 1'));
        await tester.pumpAndSettle();
        expect(find.text('1 из 3'), findsOneWidget);

        // Swipe LEFT -> goes strictly to 2nd in feed (u_m2 from acc2), NOT u_m3!
        await tester.fling(
          find.byType(ReadingPane),
          const Offset(-160, 0),
          900,
        );
        await tester.pumpAndSettle();
        expect(find.text('2 из 3'), findsOneWidget);
        expect(find.text('Единый поток 2'), findsOneWidget);

        // Swipe LEFT again -> goes to 3rd in feed (u_m3)
        await tester.fling(
          find.byType(ReadingPane),
          const Offset(-160, 0),
          900,
        );
        await tester.pumpAndSettle();
        expect(find.text('3 из 3'), findsOneWidget);
        expect(find.text('Единый поток 3'), findsOneWidget);

        // Swipe RIGHT -> returns cleanly to 2nd (even though m1 & m2 are now read!)
        await tester.fling(
          find.byType(ReadingPane),
          const Offset(160, 0),
          900,
        );
        await tester.pumpAndSettle();
        expect(find.text('2 из 3'), findsOneWidget);
        expect(find.text('Единый поток 2'), findsOneWidget);

        // Swipe RIGHT -> returns cleanly to 1st
        await tester.fling(
          find.byType(ReadingPane),
          const Offset(160, 0),
          900,
        );
        await tester.pumpAndSettle();
        expect(find.text('1 из 3'), findsOneWidget);
        expect(find.text('Единый поток 1'), findsOneWidget);

        // Go back, switch to newestFirst + Unread filter, verify swipe across unread feed
        await tester.tap(find.text('Назад'));
        await tester.pumpAndSettle();
        await notifier.markRead('u_m1', false);
        await notifier.markRead('u_m2', false);
        await notifier.updateSettings(
          notifier.state.settings.copyWith(mailSortMode: MailSortMode.newestFirst),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Непрочитанные').first);
        await tester.pumpAndSettle();
        expect(find.text('Единый поток 1'), findsOneWidget);
        expect(find.text('Единый поток 2'), findsOneWidget);
        expect(find.text('Единый поток 3'), findsNothing);

        await tester.tap(find.text('Единый поток 1'));
        await tester.pumpAndSettle();
        expect(find.text('1 из 2'), findsOneWidget);

        await tester.fling(
          find.byType(ReadingPane),
          const Offset(-160, 0),
          900,
        );
        await tester.pumpAndSettle();
        expect(find.text('2 из 2'), findsOneWidget);
        expect(find.text('Единый поток 2'), findsOneWidget);

        await tester.fling(
          find.byType(ReadingPane),
          const Offset(160, 0),
          900,
        );
        await tester.pumpAndSettle();
        expect(find.text('1 из 2'), findsOneWidget);
        expect(find.text('Единый поток 1'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'MobileEmailCard places account badge under avatar and inline labels/attachments without bottom row',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final now = DateTime.now().millisecondsSinceEpoch;
        final msg = MailMessage(
          id: 'compact_m1',
          accountId: 'acc_1',
          threadId: 'tc1',
          fromName: 'Очень длинный отправитель сервиса доставки',
          fromEmail: 'sender@example.com',
          subject: 'Уведомление: запись к врачу и расписание визита на неделю',
          bodyText: 'Текст письма',
          snippet:
              'Первая строка сниппета и достаточно длинный второй фрагмент текста письма',
          receivedAtMs: now - 1000,
          isRead: false,
          attachments: const [
            MailAttachment(
              id: 'att1',
              filename: 'document_report_final_v2.pdf',
              mimeType: 'application/pdf',
              sizeBytes: 24576,
            ),
            MailAttachment(
              id: 'att2',
              filename: 'photo.jpg',
              mimeType: 'image/jpeg',
              sizeBytes: 12000,
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildMailWingTheme(),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 336,
                  child: MobileEmailCard(
                  message: msg,
                  initials: 'ОД',
                  avatarGradient: const [Color(0xFF38BDF8), Color(0xFF0284C7)],
                  timeLabel: 'Вчера',
                  isSelected: false,
                  selectionModeActive: false,
                  isRu: true,
                  labelText: 'Рассылки',
                  labelColor: const Color(0xFFA78BFA),
                  serverLabelNames: const ['Очень длинный серверный ярлык'],
                  accountColor: const Color(0xFF22C55E),
                  accountInitials: 'DS',
                  accountTooltip: 'DiM SoTiS',
                  onTapCard: () {},
                  onToggleSelect: () {},
                  onToggleStar: () {},
                  onSwipeArchive: () {},
                  onSwipeDelete: () {},
                ),
              ),
            ),
          ),
          ),
        );
        await tester.pumpAndSettle();

        final cardRect = tester.getRect(find.byType(MobileEmailCard));
        final badgeFinder = find.byKey(const Key('email_account_badge_compact_m1'));
        final attFinder = find.byKey(const Key('email_attachment_badge_compact_m1'));
        final avatarTextRect = tester.getRect(find.text('ОД'));
        final badgeRect = tester.getRect(badgeFinder);
        final attRect = tester.getRect(attFinder);
        final catRect = tester.getRect(find.text('Рассылки'));
        final snippetRect = tester.getRect(
          find.text(
            'Первая строка сниппета и достаточно длинный второй фрагмент текста письма',
          ),
        );

        // Account badge sits directly beneath the avatar on the left column
        expect(badgeRect.top, greaterThan(avatarTextRect.bottom));
        expect(badgeRect.right, lessThan(snippetRect.left));

        // Category pill shares the snippet row inline (not below snippet)
        expect(catRect.top, lessThanOrEqualTo(snippetRect.bottom));
        // Attachment badge shares the subject row (above snippet)
        expect(attRect.bottom, lessThanOrEqualTo(snippetRect.top + 4));

        // Compact total height (3 rows + tight padding, no 4th badge row)
        expect(cardRect.height, lessThanOrEqualTo(96.0));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
