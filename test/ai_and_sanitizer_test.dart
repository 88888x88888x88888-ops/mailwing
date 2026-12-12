import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mailwing/models/mail_models.dart';
import 'package:mailwing/services/ai_assistant_service.dart';
import 'package:mailwing/services/html_sanitizer.dart';
import 'package:mailwing/services/local_model_manager.dart';

void main() {
  group('HTML Email Sanitizer & Privacy Shield', () {
    test('strips script, iframe, inline handlers, and javascript: links', () {
      const dangerous = '''
        <div onclick="alert(1)">
          <script>evil()</script>
          <iframe src="https://evil.test"></iframe>
          <a href="javascript:steal()">Click</a>
          <p>Safe email paragraph</p>
        </div>
      ''';
      final res = HtmlEmailSanitizer.sanitize(dangerous, blockRemoteImages: true);
      expect(res.html.toLowerCase(), isNot(contains('<script')));
      expect(res.html.toLowerCase(), isNot(contains('<iframe')));
      expect(res.html.toLowerCase(), isNot(contains('onclick')));
      expect(res.html.toLowerCase(), isNot(contains('javascript:')));
      expect(res.html, contains('Safe email paragraph'));
    });

    test('counts and blocks tracking pixels and remote images', () {
      const html = '''
        <div>
          <p>Newsletter</p>
          <img src="https://tracking.example.com/open.gif" width="1" height="1" />
          <img src="https://cdn.example.com/hero.png" width="600" height="200" />
        </div>
      ''';
      final blocked = HtmlEmailSanitizer.sanitize(html, blockRemoteImages: true);
      expect(blocked.trackerPixelsBlocked, 1);
      expect(blocked.blockedRemoteImages, 1);

      final allowed = HtmlEmailSanitizer.sanitize(html, blockRemoteImages: false);
      expect(allowed.trackerPixelsBlocked, 1); // Trackers still blocked!
      expect(allowed.blockedRemoteImages, 0);
      expect(allowed.html, contains('hero.png'));
    });

    test('blocks file:// SMB leaks, uppercase/protocol-relative images, SVG, and CSS url()', () {
      const attack = '''
        <div style="color:#000;background-image:url(file://attacker/share/a.png)">
          <svg onload="alert(1)"><script>x</script></svg>
          <img src="file://attacker/share/leak.png" />
          <img src="asset:assets/app_icon.png" />
          <img src="data:image/svg+xml;base64,PHN2Zz4=" />
          <img src="HTTPS://CDN.EXAMPLE.COM/hero.png" />
          <img src="//cdn.example.com/proto-rel.png" />
          <p style="color:#111">Readable paragraph</p>
        </div>
      ''';
      final res = HtmlEmailSanitizer.sanitize(attack, blockRemoteImages: true);
      expect(res.html.toLowerCase(), isNot(contains('file://')));
      expect(res.html.toLowerCase(), isNot(contains('asset:')));
      expect(res.html.toLowerCase(), isNot(contains('<svg')));
      expect(res.html.toLowerCase(), isNot(contains('url(')));
      expect(res.html.toLowerCase(), isNot(contains('background-image')));
      expect(res.blockedRemoteImages, 2);
      expect(res.html, contains('Readable paragraph'));

      final darkMode = HtmlEmailSanitizer.sanitize(
        attack,
        blockRemoteImages: true,
        preserveStyling: false,
      );
      expect(darkMode.html.toLowerCase(), isNot(contains('style=')));
    });

    test('drops display:none and .desktop-hide duplicate mobile blocks while keeping safe button styles', () {
      const newsletter = '''
        <style>
          .desktop-hide { display: none; }
          @media only screen and (max-width: 500px) { .desktop-hide { display: block !important; } }
        </style>
        <div style="display:none;visibility:hidden;opacity:0">Hidden preheader junk</div>
        <div style="background-color:#e31e24;color:#ffffff;border-radius:20px;padding:8px 16px">
          Кэшбэк 5%
        </div>
        <div class="desktop-hide">
          <img src="https://cdn.example.com/duplicate-mobile-logo.png" width="120" />
          Duplicate Mobile Header
        </div>
        <div style="display:none">
          <img src="https://cdn.example.com/duplicate-inline-logo.png" width="120" />
        </div>
      ''';
      final res = HtmlEmailSanitizer.sanitize(
        newsletter,
        blockRemoteImages: false,
        preserveStyling: true,
      );
      expect(res.html, contains('Кэшбэк 5%'));
      expect(res.html, contains('background-color:#e31e24'));
      expect(res.html, contains('border-radius:20px'));
      expect(res.html, isNot(contains('Hidden preheader junk')));
      expect(res.html, isNot(contains('Duplicate Mobile Header')));
      expect(res.html, isNot(contains('duplicate-mobile-logo.png')));
      expect(res.html, isNot(contains('duplicate-inline-logo.png')));
    });

    test('sanitizeForWebView preserves full CSS/<style>/@media while blocking XSS, file://, @import and forms', () {
      const newsletter = '''
        <!DOCTYPE html>
        <html>
        <head>
          <style>
            @import url("https://evil.example.com/track.css");
            .desktop-hide { display: none !important; }
            .cta { border-radius: 16px; background-color: #ffdd2d; position: fixed; }
            .leak { background-image: url("file://attacker/share/pwn.png"); }
            /* breakout attempt */ </style><script>alert(1)</script><style>
            @media only screen and (max-width: 600px) { .card { width: 100% !important; } }
          </style>
        </head>
        <body bgcolor="#f5f5f5" onload="evil()">
          <script>stealCookies()</script>
          <iframe src="https://evil.test"></iframe>
          <form action="https://phish.test"><input type="password" /></form>
          <table width="600" align="center" cellpadding="0" cellspacing="0">
            <tr>
              <td class="card" style="width:50%;border-radius:12px;background-color:#ffffff">
                <a href="https://fstravel.com/tours" onclick="bad()">Выбрать тур</a>
                <a href="javascript:alert(2)">Bad link</a>
              </td>
            </tr>
          </table>
        </body>
        </html>
      ''';
      final res = HtmlEmailSanitizer.sanitizeForWebView(
        newsletter,
        blockRemoteImages: false,
        lightPaper: true,
      );
      expect(res.html, contains("script-src 'none'"));
      expect(res.html, contains('.desktop-hide { display: none !important; }'));
      expect(res.html, contains('@media only screen and (max-width: 600px)'));
      expect(res.html, contains('border-radius: 16px'));
      expect(res.html, contains('position: relative'));
      expect(res.html, contains('width="600"'));
      expect(res.html, contains('href="https://fstravel.com/tours"'));
      expect(res.html, contains('target="_blank"'));
      expect(res.html, contains('rel="noopener noreferrer"'));
      expect(res.html, contains('bgcolor="#f5f5f5"'));

      final lower = res.html.toLowerCase();
      expect(lower, isNot(contains('<script')));
      expect(lower, isNot(contains('<iframe')));
      expect(lower, isNot(contains('<form')));
      expect(lower, isNot(contains('<input')));
      expect(lower, isNot(contains('onclick')));
      expect(lower, isNot(contains('onload')));
      expect(lower, isNot(contains('javascript:')));
      expect(lower, isNot(contains('file://')));
      expect(lower, isNot(contains('@import')));
      expect(lower, isNot(contains('position: fixed')));

      final dark = HtmlEmailSanitizer.sanitizeForWebView(
        newsletter,
        blockRemoteImages: false,
        lightPaper: false,
      );
      expect(dark.html, contains('id="mailwing-dark-paper"'));
      expect(dark.html, contains('invert(0.90)'));
    });

    test('sanitizeForWebView enforces Privacy Shield for trackers, remote imgs, CSS url(), and td background', () {
      const html = '''
        <style>.hero { background-image: url("https://cdn.example.com/bg.jpg"); }</style>
        <table background="//cdn.example.com/tbl-bg.png">
          <tr><td>
            <img src="https://tracker.example.com/pixel.gif" width="1" height="1" />
            <img src="https://cdn.example.com/banner.jpg" width="600" height="300" />
            <img src="file://evil/share/leak.png" width="100" height="100" />
          </td></tr>
        </table>
      ''';
      final blocked = HtmlEmailSanitizer.sanitizeForWebView(
        html,
        blockRemoteImages: true,
      );
      expect(blocked.trackerPixelsBlocked, 1);
      expect(blocked.blockedRemoteImages, 3); // CSS bg + table background + banner.jpg
      expect(blocked.html, contains('img-src data:;'));
      expect(blocked.html, isNot(contains('banner.jpg')));
      expect(blocked.html, isNot(contains('bg.jpg')));
      expect(blocked.html, isNot(contains('tbl-bg.png')));
      expect(blocked.html, isNot(contains('file://')));

      final allowed = HtmlEmailSanitizer.sanitizeForWebView(
        html,
        blockRemoteImages: false,
      );
      expect(allowed.trackerPixelsBlocked, 1); // Trackers remain blocked
      expect(allowed.blockedRemoteImages, 0);
      expect(allowed.html, contains('img-src https: http: data:;'));
      expect(allowed.html, contains('https://cdn.example.com/banner.jpg'));
      expect(allowed.html, contains('https://cdn.example.com/bg.jpg'));
      expect(allowed.html, contains('https://cdn.example.com/tbl-bg.png'));
      expect(allowed.html, isNot(contains('pixel.gif')));
      expect(allowed.html, isNot(contains('file://')));
    });

    test('sanitizeForWebView defeats noscript RAWTEXT, CSS hex escapes, image-set(), target overwrite, and 0px/hidden trackers', () {
      const adversarial = '''
        <style>
          @\\69mport url("https://evil.test/a.css");
          .x {
            background-image: u\\72l("https://cdn.example.com/escaped.png");
            background: image-set("data:image/svg+xml;base64,PHN2Zz4=" 1x);
            position: f\\69xed;
          }
          .t { background-image: url("https://tracker.evil.com/pixel.gif"); }
        </style>
        <noscript><meta http-equiv="refresh" content="0;url=data:text/html,<script>alert(1)</script>"><img src="https://evil.test/ns.png"></noscript>
        <a href="https://example.com" target="_self" rel="opener" download="pwn.exe">Safe link</a>
        <img src="https://cdn.example.com/p1.png" width="1PX" height="1PX" />
        <img src="https://cdn.example.com/p2.png" style="width: 0px; height: 2px;" />
        <img src="https://cdn.example.com/p3.png" hidden />
        <p>Clean body</p>
      ''';
      final res = HtmlEmailSanitizer.sanitizeForWebView(
        adversarial,
        blockRemoteImages: true,
      );
      final lower = res.html.toLowerCase();
      expect(lower, isNot(contains('<noscript')));
      expect(lower, isNot(contains('http-equiv="refresh"')));
      expect(lower, isNot(contains('escaped.png')));
      expect(lower, isNot(contains('image-set')));
      expect(lower, isNot(contains('data:image/svg')));
      expect(lower, isNot(contains('position: fixed')));
      expect(lower, isNot(contains('@import')));
      expect(lower, isNot(contains('target="_self"')));
      expect(lower, isNot(contains('rel="opener"')));
      expect(lower, isNot(contains('download=')));
      expect(res.html, contains('target="_blank"'));
      expect(res.html, contains('rel="noopener noreferrer"'));
      expect(res.html, contains('name="referrer" content="no-referrer"'));
      expect(res.trackerPixelsBlocked, 4); // 3 hidden/0-1px imgs + CSS tracker url
      expect(res.blockedRemoteImages, 1); // escaped.png blocked
      expect(res.html, contains('Clean body'));
    });

    test('sanitizeForWebView emits auto-fit mobile viewport without locking initial-scale=1.0', () {
      final res = HtmlEmailSanitizer.sanitizeForWebView(
        '<table width="600"><tr><td>Широкое письмо</td></tr></table>',
        blockRemoteImages: false,
      );
      expect(res.html, contains('<meta name="viewport" content="width=device-width">'));
      expect(res.html, isNot(contains('initial-scale=1.0')));
      expect(res.html, contains('@media (max-width: 600px)'));
    });

    test('sanitizeForWebView embeds escaped mobile header cleanly for zero-jitter scroll', () {
      final res = HtmlEmailSanitizer.sanitizeForWebView(
        '<p>Тело письма</p>',
        blockRemoteImages: false,
        lightPaper: false,
        mobileHeader: const MobileEmailHeaderData(
          subject: 'Тема <script>alert(1)</script>',
          fromName: 'Москвёнок',
          fromEmail: 'moskvenok@mos.ru',
          toLine: 'Кому: dim@mail.ru',
          dateLabel: 'Сегодня в 15:34',
          folderLabel: 'Входящие',
          initials: 'МО',
          avatarColorStart: '#10B981',
          avatarColorEnd: '#0D9488',
          isDarkTheme: true,
        ),
      );
      expect(res.html, contains('id="mw-mobile-header"'));
      expect(res.html, contains('id="mw-email-paper"'));
      expect(res.html, contains('&lt;script&gt;alert(1)&lt;/script&gt;'));
      expect(res.html, isNot(contains('<script>alert(1)</script>')));
      expect(res.html, contains('#mw-email-paper {'));
    });
  });

  group('Built-in AI Assistant (Offline NLP + Local GGUF catalog)', () {
    test('classifies Action, Finance, Newsletters, and Updates correctly', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      final urgent = MailMessage(
        id: '1',
        accountId: 'a',
        threadId: 't1',
        fromName: 'Elena',
        fromEmail: 'elena@corp.ru',
        subject: 'Срочно: согласование бюджета до завтра 16:00',
        bodyText: 'Прошу подтвердить бюджет 245 000 ₽ до завтра 16:00 и назначить созвон.',
        snippet: '',
        receivedAtMs: now,
      );
      final urgentRes = AiAssistantService.analyzeOffline(urgent, isRu: true);
      expect(urgentRes.category, SmartCategory.action);
      expect(urgentRes.priorityScore, greaterThanOrEqualTo(90));
      expect(urgentRes.actionItems, isNotEmpty);

      final invoice = MailMessage(
        id: '2',
        accountId: 'a',
        threadId: 't2',
        fromName: 'Cloudflare Billing',
        fromEmail: 'billing@cloudflare.com',
        subject: 'Invoice #INV-8841 for \$49.00',
        bodyText: 'Your monthly invoice #INV-8841 for \$49.00 is ready.',
        snippet: '',
        receivedAtMs: now,
      );
      final invRes = AiAssistantService.analyzeOffline(invoice, isRu: false);
      expect(invRes.category, SmartCategory.finance);

      final newsletter = MailMessage(
        id: '3',
        accountId: 'a',
        threadId: 't3',
        fromName: 'UI Craft Weekly',
        fromEmail: 'digest@uicraft.dev',
        subject: 'Weekly Digest #148',
        bodyText: 'Top design articles this week.',
        snippet: '',
        receivedAtMs: now,
        listUnsubscribe: '<https://uicraft.dev/unsub>',
      );
      final newsRes = AiAssistantService.analyzeOffline(newsletter, isRu: false);
      expect(newsRes.category, SmartCategory.newsletters);
    });

    test('never extracts tracking URLs with ?query into actionItems or tldr', () {
      final promo = MailMessage(
        id: 'promo-1',
        accountId: 'a',
        threadId: 'tp1',
        fromName: 'Дмитрий Зверев',
        fromEmail: 'info@dzverev.ru',
        subject: 'Комплект шаблонов презентаций',
        bodyText: '''
КОМПЛЕКТ ШАБЛОНОВ ПРЕЗЕНТАЦИЙ
[https://dzverev.ru/g/116314278953/3b6c41c3?v=XoZyBXLsBXbvN2L]
[https://dzverev.ru/g/116314278953/3b6c41c3?v=ZvmbpJXZ2p3Ll1mL09yL6MHc0RHa] /
[https://dzverev.ru/g/116314278953/3b6c41c3?v=m8ZulmclZnevUncugXYt9yL6MHc0RHa]
Вы получили это письмо, так как подписаны на рассылку. Отписаться: https://dzverev.ru/unsub?id=1
''',
        snippet: '',
        receivedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      final res = AiAssistantService.analyzeOffline(promo, isRu: true);
      expect(res.category, SmartCategory.newsletters);
      expect(res.actionItems, isEmpty);
      expect(res.tldr, isNot(contains('http')));
      expect(res.bulletPoints.join(' '), isNot(contains('http')));
    });

    test('generates localized reply drafts across all 4 tones', () async {
      final service = AiAssistantService();
      final msg = MailMessage(
        id: 'm1',
        accountId: 'a',
        threadId: 't',
        fromName: 'Дмитрий Козлов',
        fromEmail: 'd.kozlov@studio.ru',
        subject: 'Договор на разработку',
        bodyText: 'Проверьте, пожалуйста, ИНН и реквизиты в договоре.',
        snippet: '',
        receivedAtMs: DateTime.now().millisecondsSinceEpoch,
      );

      for (final tone in AiReplyTone.values) {
        final draft = await service.generateReplyDraft(
          msg,
          tone: tone,
          config: const AiConfig(provider: AiProviderKind.offline),
          isRu: true,
          signature: 'Алексей',
        );
        expect(draft.text, contains('Дмитрий'));
        expect(draft.text, contains('Алексей'));
      }
    });

    test('LocalModelManager exposes Gemma 3 1B and Qwen 3 1.7B with SHA-256 verification', () async {
      expect(LocalModelManager.catalog.length, 2);
      expect(LocalModelManager.findById('gemma3-1b-q4').sha256.length, 64);
      expect(LocalModelManager.findById('qwen3-1.7b-q4').sha256.length, 64);

      final tmp = File('${Directory.systemTemp.path}/mailwing_sha_test.bin');
      await tmp.writeAsString('mailwing-gguf-check');
      try {
        final ok = await LocalModelManager.verifySha256(
          tmp,
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
        );
        expect(ok, isFalse);
      } finally {
        if (await tmp.exists()) await tmp.delete();
      }
    });

    test('stripThinkingBlocks hides both closed and streaming unclosed <think> blocks', () {
      expect(
        AiAssistantService.stripThinkingBlocks('<think>Рассуждаю о письме...'),
        isEmpty,
      );
      expect(
        AiAssistantService.stripThinkingBlocks(
          '<think>Hidden thought</think>Привет! Всё готово.',
        ),
        'Привет! Всё готово.',
      );
    });

    test('extractJsonObject strips Qwen <think> blocks and markdown fences', () {
      const raw = '''
<think>Analyzing newsletter content...</think>
```json
{"category": "newsletters", "priorityScore": 25, "tldr": "Скидка на шаблоны", "bulletPoints": ["50 шаблонов"], "actionItems": []}
```''';
      final parsed = AiAssistantService.extractJsonObject(raw);
      expect(parsed, isNotNull);
      expect(parsed!['category'], 'newsletters');
      expect(parsed['tldr'], 'Скидка на шаблоны');
    });

    test('sortMailMessages separates unread from read and honors pinnedInUnreadId', () {
      MailMessage mk(String id, int ms, {required bool isRead, int prio = 50}) =>
          MailMessage(
            id: id,
            accountId: 'a',
            threadId: 't-$id',
            fromName: 'Sender $id',
            fromEmail: '$id@example.com',
            subject: 'Subject $id',
            bodyText: 'Body $id',
            snippet: 'Snippet $id',
            receivedAtMs: ms,
            isRead: isRead,
            aiAnalysis: AiEmailAnalysis(
              category: SmartCategory.priority,
              priorityScore: prio,
              tldr: 'TLDR $id',
              bulletPoints: const [],
              actionItems: const [],
              analyzedBy: 'local-nlp',
              analyzedAtMs: ms,
            ),
          );

      final items = [
        mk('r-new', 400, isRead: true, prio: 40),
        mk('u-old', 200, isRead: false, prio: 90),
        mk('u-new', 300, isRead: false, prio: 60),
        mk('r-old', 100, isRead: true, prio: 95),
      ];

      // 1. Unread first: [u-new, u-old, r-new, r-old]
      final unreadFirst = sortMailMessages(items, MailSortMode.unreadFirst);
      expect(
        unreadFirst.map((m) => m.id).toList(),
        ['u-new', 'u-old', 'r-new', 'r-old'],
      );

      // 2. When u-new is marked read while still open (pinnedInUnreadId = 'u-new'),
      //    it stays in the unread group instead of jumping away while reading!
      final afterOpen = items
          .map((m) => m.id == 'u-new' ? m.copyWith(isRead: true) : m)
          .toList();
      final whileReading = sortMailMessages(
        afterOpen,
        MailSortMode.unreadFirst,
        pinnedInUnreadId: 'u-new',
      );
      expect(
        whileReading.map((m) => m.id).toList(),
        ['u-new', 'u-old', 'r-new', 'r-old'],
      );

      // 3. Once user moves to u-old (pinnedInUnreadId = 'u-old'), u-new drops
      //    into the Read section right below Unread!
      final afterSwitch = sortMailMessages(
        afterOpen,
        MailSortMode.unreadFirst,
        pinnedInUnreadId: 'u-old',
      );
      expect(
        afterSwitch.map((m) => m.id).toList(),
        ['u-old', 'r-new', 'u-new', 'r-old'],
      );

      // 4. Other sort modes
      expect(
        sortMailMessages(items, MailSortMode.newestFirst).map((m) => m.id).toList(),
        ['r-new', 'u-new', 'u-old', 'r-old'],
      );
      expect(
        sortMailMessages(items, MailSortMode.oldestFirst).map((m) => m.id).toList(),
        ['r-old', 'u-old', 'u-new', 'r-new'],
      );
      expect(
        sortMailMessages(items, MailSortMode.priorityFirst).map((m) => m.id).toList(),
        ['r-old', 'u-old', 'u-new', 'r-new'],
      );
    });
  });
}
