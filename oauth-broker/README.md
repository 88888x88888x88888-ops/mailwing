# MailWing OAuth2 Broker (1-клик вход через браузер)

Чтобы **обычные пользователи** MailWing никогда не видели Google Cloud Console, Azure или Client ID — а просто вводили `ivan@gmail.com` / `anna@yandex.ru` / `petr@outlook.com` и нажимали **«Войти через Google / Яндекс / Outlook»** — разработчик один раз регистрирует OAuth-приложение и разворачивает этот бесплатный stateless Cloudflare Worker.

Worker **не хранит и не видит письма** — он только добавляет серверный `Client Secret` при обмене кода на токен (и принимает только локальный `http://127.0.0.1:<port>/callback`).

## Развёртывание за 5 минут

1. **Задеплойте Worker:**
   ```powershell
   cd C:\_Projects\mailwing\oauth-broker
   npx wrangler deploy
   ```
   Вы получите URL вида `https://mailwing-oauth-broker.<ваш-аккаунт>.workers.dev`.

2. **Добавьте секреты провайдеров (можно подключать по одному):**
   - **Яндекс Почта** ([oauth.yandex.ru/client/new](https://oauth.yandex.ru/client/new), права `mail:imap_full`, `mail:smtp`, Callback `http://127.0.0.1:48912/callback`):
     ```powershell
     npx wrangler secret put YANDEX_CLIENT_ID
     npx wrangler secret put YANDEX_CLIENT_SECRET
     ```
   - **Outlook / Microsoft 365** ([Azure App Registrations](https://portal.azure.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade), Redirect URI `http://127.0.0.1:48912/callback`, права `IMAP.AccessAsUser.All`, `SMTP.Send`, `offline_access`):
     ```powershell
     npx wrangler secret put OUTLOOK_CLIENT_ID
     ```
   - **Gmail / Google** ([Google Cloud Console](https://console.cloud.google.com/apis/credentials), Desktop App Client ID):
     ```powershell
     npx wrangler secret put GOOGLE_CLIENT_ID
     npx wrangler secret put GOOGLE_CLIENT_SECRET
     ```
   - **Mail.ru** ([o2.mail.ru/app](https://o2.mail.ru/app/), право `mail.imap`, Redirect URI `http://127.0.0.1:48912/callback`):
     ```powershell
     npx wrangler secret put MAILRU_CLIENT_ID
     npx wrangler secret put MAILRU_CLIENT_SECRET
     ```

3. **Соберите релиз MailWing с вашим Broker URL (или впишите URL в `lib/data/oauth_app_config.dart`):**
   ```powershell
   flutter build windows --release --dart-define=MAILWING_OAUTH_BROKER_URL=https://mailwing-oauth-broker.<ваш-аккаунт>.workers.dev
   flutter build apk --release --dart-define=MAILWING_OAUTH_BROKER_URL=https://mailwing-oauth-broker.<ваш-аккаунт>.workers.dev
   ```

После этого **все пользователи MailWing** получают вход в 1 клик через браузер без ручной настройки паролей приложений!
