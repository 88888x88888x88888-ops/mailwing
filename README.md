# MailWing

> **[Русский ↓](#русский)** | **[English ↓](#english)**

Кроссплатформенный почтовый клиент (**Windows Desktop + Android**), собравший все лучшие фичи от других почтовых клиентов, созданный на **Flutter** в стиле **Frosted Translucent Glass** с единым ящиком, реальным **IMAP/SMTP + OAuth2 (XOAUTH2)**, встроенным **100% оффлайн ИИ-помощником (`llama.cpp` GGUF)** и полностью бесплатным функционалом без ограничений.

---

<a id="русский"></a>
## Русский

| Windows Desktop | Android |
| :---: | :---: |
| <img src="assets/screenshot-main-ru.png" alt="MailWing — Windows Desktop (RU)" width="560" /> | <img src="assets/screenshot-android-ru.png" alt="MailWing — Android (RU)" width="220" /> |

### Основные возможности (v2.2.22)

1. **Единый ящик (Unified Inbox) + реальный IMAP/SMTP и OAuth2 (XOAUTH2):**
   - Подключение ящиков **Gmail**, **Яндекс Почта**, **Mail.ru / VK Почта**, **Outlook / Microsoft 365**, **iCloud**, **Rambler** и любых корпоративных IMAP/SMTP серверов.
   - Автоопределение провайдера и портов по email, цветовые метки аккаунтов и синхронизация папок (`Входящие`, `Отправленные`, `Черновики`, `Архив`, `Спам`, `Корзина`), а также **серверные ярлыки/папки IMAP** (раздел **«ЯРЛЫКИ ПОЧТЫ»** с автоподгрузкой ярлыков, точными счётчиками непрочитанных и общего числа писем, вертикальным выравниванием кружков ящиков, сворачиванием/разворачиванием после 8 ярлыков и ленивой подгрузкой писем без дублей во Входящих).
   - Точные счётчики писем в бейджах (без усечения `99+`), кнопка **«Синхронизировать»** с учётом контекста (все ящики / выбранный ящик / активный ярлык), кнопка **«Скачать всю почту»** (полная выгрузка всех 6 системных папок и всех серверных ярлыков без лимита по 200 батчам, с ретраями и изоляцией по каждому ящику) + `+100` и кнопкой остановки.
   - **Мастер безопасной чистки («Безопасная чистка»):** группировка рассылок и уведомлений с автоматической защитой переписок из Отправленных, возможностью защищать отправителя и безопасным переносом в Корзину с отменой (`Undo`), а также восстановление писем из **Корзины** и **Спама** обратно во Входящие (баннер, тулбар, ПКМ, массовое выделение).
   - **Полноценный OAuth2 PKCE (XOAUTH2)** через системный браузер с автоматическим обновлением токенов, расширенной диагностикой `invalid_grant`/сетевых сбоев при импорте ящиков на Android, а также удобный режим **Паролей приложений** с прямой кнопкой **«Открыть пароли приложений ↗»**, автоубиранием пробелов в 16-значных паролях Google и понятной расшифровкой ошибок IMAP.
   - Шифрование паролей и OAuth-токенов на устройстве через **Windows DPAPI** (`CryptProtectData`) на Windows и **Android Keystore (`AES-256-GCM`)** на Android.
   - **Перенос настроек и ящиков между ПК и телефоном (`.mwbackup`):** экспорт всех ящиков, паролей/OAuth2-токенов, цветов и букв кружков, доверенных отправителей и настроек ИИ/интерфейса в зашифрованный паролем файл (PBKDF2-HMAC-SHA256 + Encrypt-then-MAC) и импорт на второе устройство в один клик с перешифрованием в локальное хранилище.
2. **Встроенный 100% оффлайн ИИ-помощник:**
   - Локальные GGUF-нейросети на движке **`fllama_cpp` (`llama.cpp`)** прямо на устройстве (Windows и Android): **Gemma 3 1B Q4_K_M** (769 МБ) и **Qwen 3 1.7B Q4_K_M** (1.03 ГБ) с докачкой (`Range`) и проверкой целостности `SHA-256`. Письма никогда не покидают ваш ПК или смартфон.
   - До скачивания весов мгновенно работает встроенный оффлайн-NLP (умная сортировка, выжимка, извлечение сумм/дедлайнов и черновики ответов).
   - Также поддерживаются **Ollama**, **OpenAI**, **Google Gemini**, **OpenRouter**, **DeepSeek** и любые OpenAI-совместимые серверы.
   - **Функции ИИ:** саммари цепочек и список дел, умная сортировка Входящих (`Важное`, `К действию`, `Финансы`, `Сервисы`, `Рассылки`), генерация ответов в 4 тонах (`Деловой`, `Дружелюбный`, `Краткий`, `Вежливый отказ`) с вашей инструкцией, улучшение/сокращение/перевод `RU ↔ EN` прямо в редакторе.
3. **Продуктивность, гибкий интерфейс и приватность:**
   - **Privacy Shield + Chromium-движок и встроенный прокси картинок:** точный рендеринг сложных HTML-писем и рассылок через встроенный **Edge WebView2** (Windows) и **Android System WebView** (Android) с полностью отключённым JavaScript, строгим CSP, перехватом ссылок в системный браузер, встроенным в `mailwing.exe` прокси картинок (подгружает изображения даже через split-tunnel VPN) и автоматической блокировкой скрытых трекинг-пикселей и внешних изображений (с кнопкой «Показать картинки» для конкретного письма).
   - **Настраиваемые зоны рабочего пространства и быстрое управление (Desktop):** плавное изменение ширины боковой панели, ширины списка писем и высоты панели быстрого ответа перетаскиванием разделителей мышью с сохранением в настройках (двойной клик сбрасывает размер), контекстное меню ПКМ («Выделить похожие», ярлыки, «Восстановить во Входящие»), массовые хоткеи `Ctrl+A` (RU/EN), `Shift+↑`/`↓`, `Space` и подтверждение/отмена диалогов удаления клавишами `Delete` → `Enter` / `Escape`.
   - **Клавиатурная навигация по колонкам (`↑`/`↓`/`←`/`→`), автосброс фильтра «Непрочитанные» при смене папки/ящика, единая тема (`Light` / `Dark`)** во всех модальных окнах и **плавный нативный сплэш-экран с логотипом** (Win32 + Android), остающийся до показа готового главного окна.
   - **Скорочтение (Speed Reader / RSVP):** чтение длинных писем в 2–3 раза быстрее с фокусом ORP (150–900 WPM).
   - **Undo Send (5–30 сек)**, **Отложенные письма (Snooze)**, **Отписка в один клик (`List-Unsubscribe`)**, быстрый inline-ответ под письмом и **Глобальный поиск по вложениям**.
4. **100% бесплатно и без ограничений:**
   - **Все функции и неограниченное количество почтовых ящиков** доступны сразу и бесплатно — без подписок, рекламы, ключей активации и каких-либо ограничений.
5. **Нативность Windows и Android + портативное хранение:**
   - Настоящее матовое стекло Windows 11 Acrylic (`DWMSBT_TRANSIENTWINDOW`), безрамочный заголовок, Single Instance, автозапуск с Windows (`HKCU\...\Run`), встроенный проверяльщик обновлений GitHub Releases и двуязычный интерфейс `RU | EN`.
   - **Портативное хранение в папке программы (Windows):** письма, настройки и вложения хранятся в `<папка_программы>\users\<имя_пользователя>\` (для каждого пользователя своя папка, вложения разложены по ящикам с переносимыми относительными путями), а общие GGUF-нейросети и GPU-бэкенды — в `<папка_программы>\models\` и `<папка_программы>\gpu_packs\`. При первом запуске автоматически выполняется безопасный перенос данных из `%APPDATA%\MailWing\`.

### Быстрая сборка

```powershell
flutter test
flutter build windows --release
flutter build apk --release
```

### Обратная связь и другие проекты

Утилита бесплатна и с открытым исходным кодом:

- Поставьте звезду (`★ Star`) этому репозиторию — это помогает другим пользователям найти утилиту.
- Загляните в наш общий каталог релизов: [88888x88888x88888-ops/apps-catalog](https://github.com/88888x88888x88888-ops/apps-catalog) ([Веб-витрина](https://88888x88888x88888-ops.github.io/apps-catalog/))
- Нашли баг или есть идея для новой функции? Создайте [Issue](https://github.com/88888x88888x88888-ops/mailwing/issues).

---

<a id="english"></a>
## English

| Windows Desktop | Android |
| :---: | :---: |
| <img src="assets/screenshot-main-en.png" alt="MailWing — Windows Desktop (EN)" width="560" /> | <img src="assets/screenshot-android-en.png" alt="MailWing — Android (EN)" width="220" /> |

**MailWing** is a cross-platform (**Windows Desktop + Android**) email client bringing together the best features from other email clients, built with **Flutter** in the **Frosted Translucent Glass** aesthetic, featuring a Unified Inbox, real **IMAP/SMTP + OAuth2 (XOAUTH2)**, a **100% offline on-device AI Assistant (`llama.cpp` GGUF)**, and completely free unrestricted access to every feature.

### Key Features (v2.2.22)

- **Unified Inbox + Real IMAP/SMTP & OAuth2 (XOAUTH2):** Unlimited folder sync for Gmail, Yandex Mail, Mail.ru, Outlook / Microsoft 365, iCloud, Rambler, and custom IMAP/SMTP servers, including **auto-loaded server IMAP labels/folders** (`MAIL LABELS` section with exact total & unread counters, vertically aligned account circles, expand/collapse after 8 labels, and lazy-loading without Inbox duplicates), exact folder badge counts (no `99+` cap), full-mailbox **Download all mail** across all 6 system folders and all server labels without a 200-batch limit (plus per-account background load isolation, retry logic, and `+100` / Stop controls), **Safe Mailbox Cleanup** wizard shielding personal correspondence, one-click **Restore to Inbox** from Trash/Spam with Undo, and context-aware **Sync** + improved mobile post-import sync & OAuth2 diagnostics. Full browser-based OAuth2 PKCE + XOAUTH2 with automatic token refresh, guided App Password flow with 1-click provider security links and automatic whitespace stripping, native credential encryption (**Windows DPAPI** + **Android Keystore AES-256-GCM**), and **encrypted cross-device `.mwbackup` export/import** (PBKDF2-HMAC-SHA256 + Encrypt-then-MAC) to transfer mailboxes, circle badges, trusted senders, and AI/UI settings seamlessly between Windows and Android.
- **100% Offline On-Device AI Assistant (`fllama_cpp` / `llama.cpp`):** Run **Gemma 3 1B Q4_K_M** (769 MB) or **Qwen 3 1.7B Q4_K_M** (1.03 GB) completely locally on Windows & Android with resumable downloads and SHA-256 verification — plus instant zero-download NLP fallback and optional Ollama / OpenAI / Gemini / OpenRouter / DeepSeek support. Summarizes emails, extracts action items, smart-triages your inbox (`Priority`, `Action`, `Finance`, `Updates`, `Newsletters`), drafts replies in 4 tones, and polishes/shortens/translates drafts.
- **Productivity, Resizable Desktop Panes, Chromium HTML Proxy & Privacy:** Pixel-accurate rendering of complex HTML newsletters via embedded **Microsoft Edge WebView2** (Windows GPU texture) and **Android System WebView** with JavaScript disabled, strict CSP, external browser link handling, in-process remote image proxy for split-tunnel VPNs, Privacy Shield (blocks hidden tracking pixels and remote images by default), drag-to-resize panes with persistence (double-click to reset), right-click context menu, `Ctrl+A` (EN/RU), `Shift+Arrows`, `Space`, `Delete` → `Enter` / `Escape` confirmation hotkeys, auto-resetting Unread filter on folder/account switch, unified Light/Dark modal themes, native launch splash (Win32 + Android), RSVP Speed Reader (150–900 WPM), Undo Send (5–30s), Snooze, 1-click Unsubscribe, inline quick reply, and Global Attachment Explorer.
- **100% Free & Unrestricted:** Every feature and **unlimited email accounts** are available out of the box with zero ads, subscriptions, or paywalls.
- **Native Windows & Android Polish + Portable Storage:** Windows 11 Acrylic Frosted Glass, frameless titlebar, Single Instance guard, Start with Windows autostart (`HKCU\...\Run`), `RU | EN` interface, built-in GitHub Releases updater (`.zip` / `.apk`), and portable per-user Windows storage right inside the program folder (`users/<username>/` for mail store & attachments + shared `models/` and `gpu_packs/`, with automatic one-time migration from `%APPDATA%\MailWing`).

### Feedback & Other Projects

- Give this repository a `★ Star` to help others discover the utility.
- Explore our catalog of other free releases: [88888x88888x88888-ops/apps-catalog](https://github.com/88888x88888x88888-ops/apps-catalog)
- Found a bug or have a feature idea? Open an [Issue](https://github.com/88888x88888x88888-ops/mailwing/issues).
