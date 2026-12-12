import '../models/mail_models.dart';

class DemoSeedData {
  static ({List<MailAccount> accounts, List<MailMessage> messages}) build({
    required bool isRu,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    const hour = 3600 * 1000;
    const day = 24 * hour;

    const accYandex = 'demo-yandex-work';
    const accGmail = 'demo-gmail-personal';
    const accMailru = 'demo-mailru-projects';

    final accounts = [
      MailAccount(
        id: accYandex,
        name: isRu ? 'Работа — Яндекс' : 'Work — Yandex',
        email: 'alex.volkov@yandex.ru',
        providerId: 'yandex',
        colorHex: '#F59E0B',
        authMethod: AuthMethod.oauth2,
        imapHost: 'imap.yandex.ru',
        imapPort: 993,
        imapUseSsl: true,
        smtpHost: 'smtp.yandex.ru',
        smtpPort: 465,
        smtpUseSsl: true,
        username: 'alex.volkov@yandex.ru',
        signature: isRu
            ? 'С уважением,\nАлексей Волков · Product Lead'
            : 'Best regards,\nAlex Volkov · Product Lead',
        isDemo: true,
        lastSyncAtMs: now - 120000,
      ),
      MailAccount(
        id: accGmail,
        name: isRu ? 'Личная — Gmail' : 'Personal — Gmail',
        email: 'alex.volkov.dev@gmail.com',
        providerId: 'gmail',
        colorHex: '#38BDF8',
        authMethod: AuthMethod.oauth2,
        imapHost: 'imap.gmail.com',
        imapPort: 993,
        imapUseSsl: true,
        smtpHost: 'smtp.gmail.com',
        smtpPort: 465,
        smtpUseSsl: true,
        username: 'alex.volkov.dev@gmail.com',
        signature: isRu ? 'Отправлено из MailWing' : 'Sent from MailWing',
        isDemo: true,
        lastSyncAtMs: now - 180000,
      ),
      MailAccount(
        id: accMailru,
        name: isRu ? 'Проекты — Mail.ru' : 'Projects — Mail.ru',
        email: 'studio@mail.ru',
        providerId: 'mailru',
        colorHex: '#A78BFA',
        authMethod: AuthMethod.password,
        imapHost: 'imap.mail.ru',
        imapPort: 993,
        imapUseSsl: true,
        smtpHost: 'smtp.mail.ru',
        smtpPort: 465,
        smtpUseSsl: true,
        username: 'studio@mail.ru',
        signature: 'DiM-SoTiS Studio · Windows & Android',
        isDemo: true,
        lastSyncAtMs: now - 240000,
      ),
    ];

    final messages = <MailMessage>[
      MailMessage(
        id: 'demo-msg-1',
        accountId: accYandex,
        threadId: 'thread-welcome',
        fromName: 'MailWing Team',
        fromEmail: 'hello@mailwing.app',
        to: ['alex.volkov@yandex.ru'],
        subject: isRu
            ? 'Добро пожаловать в MailWing v2.0 — Почта + ИИ для Windows и Android'
            : 'Welcome to MailWing v2.0 — Unified Mail + AI for Windows & Android',
        bodyText: isRu
            ? 'Привет! Вы открыли MailWing v2.0 — быстрый кроссплатформенный почтовый клиент в стиле Frosted Glass.\n\n'
                'Что можно попробовать прямо сейчас:\n'
                '1. Единый ящик (Unified Inbox) объединяет Яндекс, Gmail и Mail.ru с цветовыми метками и поддержкой реального IMAP/SMTP + OAuth2 (XOAUTH2).\n'
                '2. Встроенный ИИ-помощник: нажмите «ИИ-резюме» или «ИИ-черновик» прямо в письме, чтобы получить выжимку, задачи и готовый ответ в нужном тоне. Работает локально сразу и поддерживает Ollama / OpenAI / Gemini / DeepSeek.\n'
                '3. Умная сортировка автоматически распределяет письма по категориям: Важное, К действию, Финансы, Уведомления, Рассылки.\n'
                '4. Защита от трекеров автоматически блокирует скрытые пиксели, а Speed Reader помогает читать длинные цепочки в 2–3 раза быстрее.\n\n'
                'Чтобы подключить свой реальный ящик, нажмите «+» в левой панели аккаунтов.'
            : 'Hi! Welcome to MailWing v2.0 — a fast cross-platform Frosted Glass email client for Windows and Android.\n\n'
                'Try these right away:\n'
                '1. Unified Inbox combines Yandex, Gmail, and Mail.ru with real IMAP/SMTP + OAuth2 (XOAUTH2) support.\n'
                '2. Built-in AI Assistant: tap AI Summary or AI Reply Draft inside any thread for TL;DR bullets, action items, and ready replies. Works offline out of the box or via Ollama / OpenAI / Gemini / DeepSeek.\n'
                '3. Smart Triage sorts incoming mail into Priority, Action, Finance, Updates, and Newsletters.\n'
                '4. Privacy Shield blocks hidden tracking pixels by default, and Speed Reader helps you fly through long emails.\n\n'
                'Tap + in the account rail to connect your real mailbox.',
        bodyHtml: isRu
            ? '''<div>
                <h3>Добро пожаловать в MailWing v2.0</h3>
                <p>Перед вами демонстрационное рабочее пространство с тремя ящиками (<strong>Яндекс</strong>, <strong>Gmail</strong>, <strong>Mail.ru</strong>), чтобы сразу оценить все функции:</p>
                <ul>
                  <li><strong>Единый ящик + OAuth2 (XOAUTH2)</strong> — реальный IMAP/SMTP движок с шифрованием паролей и токенов в Windows DPAPI / Android Keystore.</li>
                  <li><strong>Встроенный ИИ-помощник</strong> — мгновенное саммари писем, извлечение задач, умная сортировка и генерация ответов в 4 тонах.</li>
                  <li><strong>Privacy Shield &amp; Speed Reader</strong> — блокировка скрытых трекинг-пикселей и скорочтение RSVP.</li>
                </ul>
                <img src="https://tracking.demo-mailwing.invalid/open-pixel.gif" width="1" height="1" alt="" />
              </div>'''
            : '''<div>
                <h3>Welcome to MailWing v2.0</h3>
                <p>This demo workspace includes three mailboxes (<strong>Yandex</strong>, <strong>Gmail</strong>, <strong>Mail.ru</strong>) so you can test every feature immediately:</p>
                <ul>
                  <li><strong>Unified Inbox + OAuth2 (XOAUTH2)</strong> — real IMAP/SMTP engine with Windows DPAPI / Android Keystore encryption.</li>
                  <li><strong>Built-in AI Assistant</strong> — instant summaries, action extraction, smart triage, and 4-tone reply drafts.</li>
                  <li><strong>Privacy Shield &amp; Speed Reader</strong> — tracker pixel blocking and RSVP speed reading.</li>
                </ul>
                <img src="https://tracking.demo-mailwing.invalid/open-pixel.gif" width="1" height="1" alt="" />
              </div>''',
        snippet: isRu
            ? 'Единый ящик с OAuth2, встроенный ИИ-помощник, умная сортировка и Privacy Shield готовы к работе.'
            : 'Unified Inbox with OAuth2, built-in AI Assistant, smart triage, and Privacy Shield ready to explore.',
        receivedAtMs: now - 15 * 60 * 1000,
        isRead: false,
        isStarred: true,
      ),
      MailMessage(
        id: 'demo-msg-2',
        accountId: accYandex,
        threadId: 'thread-q4-release',
        fromName: isRu ? 'Елена Смирнова' : 'Elena Smirnova',
        fromEmail: 'e.smirnova@partner-corp.ru',
        to: ['alex.volkov@yandex.ru'],
        cc: ['pm@partner-corp.ru'],
        subject: isRu
            ? 'Срочно: согласование релизного макета до завтра 16:00'
            : 'Urgent: Release design sign-off needed by tomorrow 16:00',
        bodyText: isRu
            ? 'Алексей, добрый день!\n\n'
                'Команда закончила финальную сборку мобильного приложения и Windows-клиента. Прошу до завтра (до 16:00 МСК) проверить макеты онбординга и подтвердить финальный бюджет 245 000 ₽ на рекламный запуск.\n\n'
                'Нужны два действия с вашей стороны:\n'
                '1. Подтвердить список экранов в прикреплённом PDF.\n'
                '2. Назначить созвон на четверг в 11:00 для демо инвесторам.\n\n'
                'Жду ваш ответ сегодня вечером, чтобы команда не простаивала.'
            : 'Hi Alex,\n\n'
                'The team wrapped up the final Windows & Android builds. Please review the onboarding specs by tomorrow 16:00 and approve the \$2,850 launch budget.\n\n'
                'Two action items needed from you:\n'
                '1. Approve the screen checklist in the attached PDF.\n'
                '2. Confirm the investor demo call for Thursday at 11:00.\n\n'
                'Please reply today so the team stays unblocked.',
        snippet: isRu
            ? 'Прошу до завтра 16:00 проверить макеты онбординга и подтвердить бюджет 245 000 ₽.'
            : 'Please review onboarding specs by tomorrow 16:00 and approve the \$2,850 launch budget.',
        receivedAtMs: now - 52 * 60 * 1000,
        isRead: false,
        isStarred: true,
        attachments: [
          const MailAttachment(
            id: 'att-1',
            filename: 'Release_Checklist_v2.pdf',
            mimeType: 'application/pdf',
            sizeBytes: 1842200,
          ),
        ],
      ),
      MailMessage(
        id: 'demo-msg-3',
        accountId: accGmail,
        threadId: 'thread-invoice-cloud',
        fromName: 'Cloudflare Billing',
        fromEmail: 'billing@cloudflare.com',
        to: ['alex.volkov.dev@gmail.com'],
        subject: isRu
            ? 'Счёт #INV-2026-8841 на оплату 4 950 ₽ — Cloud Workers Pro'
            : 'Invoice #INV-2026-8841 for \$49.00 — Workers Pro Plan',
        bodyText: isRu
            ? 'Здравствуйте!\n\n'
                'Сформирован ежемесячный счёт #INV-2026-8841 на сумму 4 950 ₽ (52.00 USD) за тариф Workers Pro + D1 Storage.\n'
                'Дата автоматического списания: 10 декабря 2026.\n'
                'Квитанция PDF приложена к этому письму. Если нужно обновить реквизиты карты, перейдите в раздел Billing.'
            : 'Hello,\n\n'
                'Your monthly invoice #INV-2026-8841 for \$49.00 (Workers Pro + D1 Storage) is ready.\n'
                'Auto-payment date: December 10, 2026.\n'
                'Your PDF receipt is attached to this email.',
        snippet: isRu
            ? 'Ежемесячный счёт #INV-2026-8841 на сумму 4 950 ₽. Автосписание 10 декабря.'
            : 'Monthly invoice #INV-2026-8841 for \$49.00. Auto-payment on December 10.',
        receivedAtMs: now - 3 * hour,
        isRead: false,
        attachments: [
          const MailAttachment(
            id: 'att-2',
            filename: 'Invoice_INV-2026-8841.pdf',
            mimeType: 'application/pdf',
            sizeBytes: 248120,
          ),
        ],
      ),
      MailMessage(
        id: 'demo-msg-4',
        accountId: accMailru,
        threadId: 'thread-github-pr',
        fromName: 'GitHub Notifications',
        fromEmail: 'notifications@github.com',
        to: ['studio@mail.ru'],
        subject: '[mailwing] Release workflow passed: Windows ZIP + Android APK',
        bodyText: isRu
            ? 'Сборка CI #412 успешно завершена за 3 мин 18 сек.\n'
                'Артефакты: mailwing-v2.0.0-win64.zip (13.4 MB) и MailWing-v2.0.0.apk (48.2 MB).\n'
                'Все 42 unit-теста и анализатор кода прошли без ошибок.'
            : 'CI build #412 succeeded in 3m 18s.\n'
                'Artifacts: mailwing-v2.0.0-win64.zip (13.4 MB) and MailWing-v2.0.0.apk (48.2 MB).\n'
                'All 42 unit tests and static analysis checks passed.',
        snippet: isRu
            ? 'Сборка CI #412 успешно завершена: Windows ZIP + Android APK готовы.'
            : 'CI build #412 succeeded: Windows ZIP + Android APK artifacts ready.',
        receivedAtMs: now - 5 * hour,
        isRead: true,
      ),
      MailMessage(
        id: 'demo-msg-5',
        accountId: accGmail,
        threadId: 'thread-newsletter-design',
        fromName: 'UI Craft Weekly',
        fromEmail: 'digest@uicraft.dev',
        to: ['alex.volkov.dev@gmail.com'],
        subject: isRu
            ? 'Дайджест недели: Acrylic Glass в Windows 11 и тренды Flutter 3.47'
            : 'Weekly Digest: Windows 11 Acrylic Glass & Flutter 3.47 Patterns',
        bodyText: isRu
            ? 'В свежем выпуске рассылки:\n'
                '• Как добиться высокой читаемости текста на матовом стекле без потери эстетики.\n'
                '• Сравнение локальных LLM (Qwen 2.5 vs Llama 3.3) для приватной сортировки почты.\n'
                '• 7 шорткатов, которые экономят по 40 минут в день при разборе входящих.\n\n'
                'Вы получили это письмо, так как подписаны на дайджест UI Craft Weekly.'
            : 'In this week\'s newsletter:\n'
                '• Achieving crisp high-contrast typography over frosted translucent glass.\n'
                '• Local LLMs (Qwen 2.5 vs Llama 3.3) for private on-device inbox triage.\n'
                '• 7 keyboard workflows that save 40 minutes every day.\n\n'
                'Unsubscribe anytime in one click.',
        bodyHtml: isRu
            ? '''<div>
                <p><strong>UI Craft Weekly #148</strong> — свежая подборка статей про Frosted Glass, Flutter Desktop и локальный ИИ.</p>
                <p>Читайте полную подборку и делитесь с командой.</p>
                <img src="https://open-track.uicraft.dev/pixel.gif?id=9981" width="1" height="1" alt="" />
                <img src="https://cdn.uicraft.dev/banner-glass-2026.png" alt="Banner" />
              </div>'''
            : '''<div>
                <p><strong>UI Craft Weekly #148</strong> — curated essays on Frosted Glass, Flutter Desktop, and local AI.</p>
                <img src="https://open-track.uicraft.dev/pixel.gif?id=9981" width="1" height="1" alt="" />
                <img src="https://cdn.uicraft.dev/banner-glass-2026.png" alt="Banner" />
              </div>''',
        snippet: isRu
            ? 'Матовое стекло Windows 11, локальные LLM для почты и шорткаты продуктивности.'
            : 'Windows 11 frosted glass, local LLMs for email triage, and productivity shortcuts.',
        receivedAtMs: now - 9 * hour,
        isRead: true,
        listUnsubscribe: '<https://uicraft.dev/unsubscribe?token=demo123>',
      ),
      MailMessage(
        id: 'demo-msg-6',
        accountId: accMailru,
        threadId: 'thread-contract-sign',
        fromName: isRu ? 'Дмитрий Козлов' : 'Dmitry Kozlov',
        fromEmail: 'd.kozlov@legal-studio.ru',
        to: ['studio@mail.ru'],
        subject: isRu
            ? 'Договор на разработку и акт сверки — проверьте реквизиты'
            : 'Development contract & reconciliation statement — please verify',
        bodyText: isRu
            ? 'Привет! Присылаю обновлённый договор и акт сверки на сумму 180 000 ₽.\n'
                'Проверь, пожалуйста, ИНН и расчётный счёт во втором разделе. Если всё корректно — напиши «Согласовано», и я отправлю оригинал по ЭДО завтра утром.'
            : 'Hi! Sending the updated development contract and statement for \$2,100.\n'
                'Please verify the tax ID and banking details in section 2. Reply "Approved" if everything looks right so I can finalize tomorrow morning.',
        snippet: isRu
            ? 'Обновлённый договор на 180 000 ₽ — проверьте ИНН и счёт до завтрашнего утра.'
            : 'Updated contract for \$2,100 — please verify section 2 details by tomorrow morning.',
        receivedAtMs: now - day - 2 * hour,
        isRead: false,
        attachments: [
          const MailAttachment(
            id: 'att-3',
            filename: 'Contract_DiM-SoTiS_2026.docx',
            mimeType:
                'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
            sizeBytes: 94500,
          ),
        ],
      ),
      MailMessage(
        id: 'demo-msg-7',
        accountId: accYandex,
        threadId: 'thread-flight-ticket',
        fromName: 'Aeroflot Tickets',
        fromEmail: 'tickets@aeroflot.ru',
        to: ['alex.volkov@yandex.ru'],
        subject: isRu
            ? 'Маршрутная квитанция SU-1124 · Москва → Сочи · Оплачено 14 200 ₽'
            : 'Flight Receipt SU-1124 · Moscow → Sochi · Paid 14,200 RUB',
        bodyText: isRu
            ? 'Ваш электронный билет оформлен и оплачен (14 200 ₽).\n'
                'Рейс SU-1124, вылет 18 декабря в 09:40 из Шереметьево (терминал B).\n'
                'Онлайн-регистрация откроется за 24 часа до вылета.'
            : 'Your e-ticket is confirmed and paid (14,200 RUB).\n'
                'Flight SU-1124 departing Dec 18 at 09:40 from SVO Terminal B.\n'
                'Online check-in opens 24 hours before departure.',
        snippet: isRu
            ? 'Билет SU-1124 Москва → Сочи, вылет 18 декабря в 09:40. Оплачено 14 200 ₽.'
            : 'Flight SU-1124 Moscow → Sochi, departing Dec 18 at 09:40. Paid 14,200 RUB.',
        receivedAtMs: now - 2 * day,
        isRead: true,
        folder: MailFolder.inbox,
      ),
      MailMessage(
        id: 'demo-msg-8',
        accountId: accYandex,
        threadId: 'thread-sent-demo',
        folder: MailFolder.sent,
        fromName: isRu ? 'Алексей Волков' : 'Alex Volkov',
        fromEmail: 'alex.volkov@yandex.ru',
        to: ['team@dimsotis.ru'],
        subject: isRu
            ? 'План релиза MailWing v2.0 (Windows + Android)'
            : 'MailWing v2.0 Release Plan (Windows + Android)',
        bodyText: isRu
            ? 'Коллеги, переводим MailWing на единую кодовую базу Flutter для Windows и Android с поддержкой OAuth2 (XOAUTH2) и встроенным ИИ-помощником!'
            : 'Team, we are shipping MailWing v2.0 on Flutter for Windows & Android with OAuth2 (XOAUTH2) and a built-in AI assistant!',
        snippet: isRu
            ? 'Переводим MailWing на Windows + Android с OAuth2 и встроенным ИИ.'
            : 'Shipping MailWing v2.0 for Windows & Android with OAuth2 and built-in AI.',
        receivedAtMs: now - 6 * hour,
        isRead: true,
      ),
    ];

    return (accounts: accounts, messages: messages);
  }
}
