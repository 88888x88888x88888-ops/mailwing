class OAuth2ProviderSpec {
  final String authEndpoint;
  final String tokenEndpoint;
  final List<String> scopes;
  final bool supportsPkce;
  final bool clientSecretOptional;
  final String consoleUrl;
  final String setupHintRu;
  final String setupHintEn;

  const OAuth2ProviderSpec({
    required this.authEndpoint,
    required this.tokenEndpoint,
    required this.scopes,
    this.supportsPkce = true,
    this.clientSecretOptional = true,
    required this.consoleUrl,
    required this.setupHintRu,
    required this.setupHintEn,
  });
}

class ProviderPreset {
  final String id;
  final String label;
  final String shortLabel;
  final String imapHost;
  final int imapPort;
  final bool imapUseSsl;
  final String smtpHost;
  final int smtpPort;
  final bool smtpUseSsl;
  final String colorHex;
  final String helpRu;
  final String helpEn;
  final String? appPasswordUrl;
  final OAuth2ProviderSpec? oauth2;

  const ProviderPreset({
    required this.id,
    required this.label,
    required this.shortLabel,
    required this.imapHost,
    required this.imapPort,
    required this.imapUseSsl,
    required this.smtpHost,
    required this.smtpPort,
    required this.smtpUseSsl,
    required this.colorHex,
    required this.helpRu,
    required this.helpEn,
    this.appPasswordUrl,
    this.oauth2,
  });

  bool get supportsOAuth2 => oauth2 != null;
}

const List<ProviderPreset> kProviderPresets = [
  ProviderPreset(
    id: 'gmail',
    label: 'Gmail / Google Workspace',
    shortLabel: 'Gmail',
    imapHost: 'imap.gmail.com',
    imapPort: 993,
    imapUseSsl: true,
    smtpHost: 'smtp.gmail.com',
    smtpPort: 465,
    smtpUseSsl: true,
    colorHex: '#38BDF8',
    helpRu:
        'Обычный пароль Google не подойдёт для IMAP! Войдите через OAuth2 (XOAUTH2) или создайте 16-значный пароль приложения Google (пробелы убираются автоматически).',
    helpEn:
        'Regular Google passwords are rejected by IMAP! Use OAuth2 (XOAUTH2) or generate a 16-char Google App Password (spaces are stripped automatically).',
    appPasswordUrl: 'https://myaccount.google.com/apppasswords',
    oauth2: OAuth2ProviderSpec(
      authEndpoint: 'https://accounts.google.com/o/oauth2/v2/auth',
      tokenEndpoint: 'https://oauth2.googleapis.com/token',
      scopes: ['https://mail.google.com/', 'email', 'profile'],
      supportsPkce: true,
      clientSecretOptional: true,
      consoleUrl: 'https://console.cloud.google.com/apis/credentials',
      setupHintRu:
          'В Google Cloud Console создайте OAuth Client ID типа Desktop App и укажите его здесь — MailWing выполнит PKCE-вход через системный браузер.',
      setupHintEn:
          'Create a Desktop App OAuth Client ID in Google Cloud Console and paste it here — MailWing runs loopback PKCE sign-in in your browser.',
    ),
  ),
  ProviderPreset(
    id: 'yandex',
    label: 'Яндекс Почта / Yandex',
    shortLabel: 'Яндекс',
    imapHost: 'imap.yandex.ru',
    imapPort: 993,
    imapUseSsl: true,
    smtpHost: 'smtp.yandex.ru',
    smtpPort: 465,
    smtpUseSsl: true,
    colorHex: '#F59E0B',
    helpRu:
        'Включите IMAP в настройках Яндекс Почты и войдите через OAuth2 либо создайте пароль приложения в Яндекс ID → Безопасность.',
    helpEn:
        'Enable IMAP in Yandex Mail settings and use OAuth2 or an App Password from Yandex ID → Security.',
    appPasswordUrl: 'https://id.yandex.ru/security/app-passwords',
    oauth2: OAuth2ProviderSpec(
      authEndpoint: 'https://oauth.yandex.ru/authorize',
      tokenEndpoint: 'https://oauth.yandex.ru/token',
      scopes: ['mail:imap_full', 'mail:smtp'],
      supportsPkce: true,
      clientSecretOptional: false,
      consoleUrl: 'https://oauth.yandex.ru/client/new',
      setupHintRu:
          'Создайте приложение на oauth.yandex.ru с правами mail:imap_full и mail:smtp и Callback URI http://127.0.0.1:48912/callback.',
      setupHintEn:
          'Register an app at oauth.yandex.ru with mail:imap_full & mail:smtp scopes and Callback URI http://127.0.0.1:48912/callback.',
    ),
  ),
  ProviderPreset(
    id: 'mailru',
    label: 'Mail.ru / VK Почта',
    shortLabel: 'Mail.ru',
    imapHost: 'imap.mail.ru',
    imapPort: 993,
    imapUseSsl: true,
    smtpHost: 'smtp.mail.ru',
    smtpPort: 465,
    smtpUseSsl: true,
    colorHex: '#A78BFA',
    helpRu:
        'Используйте OAuth2 или создайте пароль для внешнего приложения в настройках безопасности Mail.ru.',
    helpEn:
        'Use OAuth2 or create an external app password in Mail.ru Security Settings.',
    appPasswordUrl: 'https://account.mail.ru/user/2-step-auth/passwords/',
    oauth2: OAuth2ProviderSpec(
      authEndpoint: 'https://oauth.mail.ru/login',
      tokenEndpoint: 'https://oauth.mail.ru/token',
      scopes: ['userinfo', 'mail.imap'],
      supportsPkce: false,
      clientSecretOptional: false,
      consoleUrl: 'https://o2.mail.ru/app/',
      setupHintRu:
          'Зарегистрируйте OAuth-приложение в o2.mail.ru с правом mail.imap и Redirect URI http://127.0.0.1:48912/callback.',
      setupHintEn:
          'Register an OAuth app at o2.mail.ru with mail.imap scope and Redirect URI http://127.0.0.1:48912/callback.',
    ),
  ),
  ProviderPreset(
    id: 'outlook',
    label: 'Outlook / Microsoft 365',
    shortLabel: 'Outlook',
    imapHost: 'outlook.office365.com',
    imapPort: 993,
    imapUseSsl: true,
    smtpHost: 'smtp.office365.com',
    smtpPort: 587,
    smtpUseSsl: false,
    colorHex: '#0EA5E9',
    helpRu:
        'Для Outlook.com и Microsoft 365 рекомендуется современный вход OAuth2 (XOAUTH2) с автоматическим обновлением токена.',
    helpEn:
        'Modern OAuth2 (XOAUTH2) with automatic token refresh is recommended for Outlook.com and Microsoft 365.',
    appPasswordUrl: 'https://account.live.com/proofs/AppPassword',
    oauth2: OAuth2ProviderSpec(
      authEndpoint:
          'https://login.microsoftonline.com/common/oauth2/v2.0/authorize',
      tokenEndpoint:
          'https://login.microsoftonline.com/common/oauth2/v2.0/token',
      scopes: [
        'https://outlook.office.com/IMAP.AccessAsUser.All',
        'https://outlook.office.com/SMTP.Send',
        'offline_access',
      ],
      supportsPkce: true,
      clientSecretOptional: true,
      consoleUrl:
          'https://portal.azure.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade',
      setupHintRu:
          'В Azure App Registrations добавьте Mobile/Desktop Redirect URI http://127.0.0.1:48912/callback и права IMAP.AccessAsUser.All + SMTP.Send.',
      setupHintEn:
          'In Azure App Registrations add Mobile/Desktop Redirect URI http://127.0.0.1:48912/callback with IMAP.AccessAsUser.All + SMTP.Send.',
    ),
  ),
  ProviderPreset(
    id: 'icloud',
    label: 'iCloud Mail',
    shortLabel: 'iCloud',
    imapHost: 'imap.mail.me.com',
    imapPort: 993,
    imapUseSsl: true,
    smtpHost: 'smtp.mail.me.com',
    smtpPort: 587,
    smtpUseSsl: false,
    colorHex: '#22C55E',
    helpRu:
        'Создайте пароль приложения на appleid.apple.com → Вход и безопасность → Пароли приложений.',
    helpEn:
        'Generate an App-Specific Password at appleid.apple.com → Sign-In and Security → App-Specific Passwords.',
    appPasswordUrl: 'https://appleid.apple.com/account/manage',
  ),
  ProviderPreset(
    id: 'rambler',
    label: 'Rambler Почта',
    shortLabel: 'Rambler',
    imapHost: 'imap.rambler.ru',
    imapPort: 993,
    imapUseSsl: true,
    smtpHost: 'smtp.rambler.ru',
    smtpPort: 465,
    smtpUseSsl: true,
    colorHex: '#FB7185',
    helpRu:
        'Включите доступ к ящику через почтовые программы в настройках Рамблер/почты.',
    helpEn: 'Enable IMAP/SMTP email client access in Rambler Mail settings.',
  ),
  ProviderPreset(
    id: 'custom',
    label: 'Custom IMAP / SMTP',
    shortLabel: 'IMAP',
    imapHost: '',
    imapPort: 993,
    imapUseSsl: true,
    smtpHost: '',
    smtpPort: 465,
    smtpUseSsl: true,
    colorHex: '#38BDF8',
    helpRu:
        'Укажите адреса IMAP и SMTP серверов, порты и режим шифрования (SSL/TLS или STARTTLS).',
    helpEn:
        'Provide your IMAP and SMTP hostnames, ports, and TLS mode (SSL/TLS or STARTTLS).',
  ),
];

ProviderPreset findProviderById(String id) {
  for (final p in kProviderPresets) {
    if (p.id == id) return p;
  }
  return kProviderPresets.last;
}

ProviderPreset detectProviderForEmail(String email) {
  final parts = email.trim().toLowerCase().split('@');
  if (parts.length < 2 || parts.last.isEmpty) {
    return findProviderById('custom');
  }
  final domain = parts.last;
  switch (domain) {
    case 'gmail.com':
    case 'googlemail.com':
      return findProviderById('gmail');
    case 'yandex.ru':
    case 'yandex.com':
    case 'yandex.by':
    case 'yandex.kz':
    case 'ya.ru':
    case 'narod.ru':
      return findProviderById('yandex');
    case 'mail.ru':
    case 'inbox.ru':
    case 'list.ru':
    case 'bk.ru':
    case 'internet.ru':
      return findProviderById('mailru');
    case 'outlook.com':
    case 'hotmail.com':
    case 'live.com':
    case 'msn.com':
      return findProviderById('outlook');
    case 'icloud.com':
    case 'me.com':
    case 'mac.com':
      return findProviderById('icloud');
    case 'rambler.ru':
    case 'lenta.ru':
    case 'myrambler.ru':
    case 'ro.ru':
      return findProviderById('rambler');
    default:
      final base = findProviderById('custom');
      if (domain.contains('.')) {
        return ProviderPreset(
          id: base.id,
          label: base.label,
          shortLabel: base.shortLabel,
          imapHost: 'imap.$domain',
          imapPort: 993,
          imapUseSsl: true,
          smtpHost: 'smtp.$domain',
          smtpPort: 465,
          smtpUseSsl: true,
          colorHex: base.colorHex,
          helpRu: base.helpRu,
          helpEn: base.helpEn,
        );
      }
      return base;
  }
}

class AiProviderPreset {
  final String id;
  final String label;
  final String defaultBaseUrl;
  final String defaultModel;
  final bool requiresApiKey;
  final String hintRu;
  final String hintEn;

  const AiProviderPreset({
    required this.id,
    required this.label,
    required this.defaultBaseUrl,
    required this.defaultModel,
    required this.requiresApiKey,
    required this.hintRu,
    required this.hintEn,
  });
}

const List<AiProviderPreset> kAiProviderPresets = [
  AiProviderPreset(
    id: 'localGguf',
    label: '100% Оффлайн LLM (локально)',
    defaultBaseUrl: '',
    defaultModel: 'gemma3-1b-q4',
    requiresApiKey: false,
    hintRu:
        'Локальная нейросеть прямо на устройстве через llama.cpp (Gemma 3 1B или Qwen 3 1.7B). Письма не покидают ПК и телефон! До скачивания модели мгновенно работает встроенный NLP.',
    hintEn:
        '100% on-device GGUF LLM via llama.cpp (Gemma 3 1B or Qwen 3 1.7B). Emails never leave your device! Instant built-in NLP works until a model is downloaded.',
  ),
  AiProviderPreset(
    id: 'offline',
    label: 'Быстрый NLP (без загрузки)',
    defaultBaseUrl: '',
    defaultModel: 'local-nlp-v2',
    requiresApiKey: false,
    hintRu:
        'Моментальная сортировка, выжимка, дедлайны и черновики без загрузки весов модели и без интернета.',
    hintEn:
        'Instant zero-download triage, summaries, action extraction, and reply drafts completely offline.',
  ),
  AiProviderPreset(
    id: 'ollama',
    label: 'Ollama (Локальная LLM)',
    defaultBaseUrl: 'http://127.0.0.1:11434/v1',
    defaultModel: 'qwen2.5:7b',
    requiresApiKey: false,
    hintRu:
        'Приватная локальная нейросеть на вашем ПК (Ollama). Письма не покидают компьютер.',
    hintEn:
        'Private local LLM via Ollama. Your email content never leaves your device.',
  ),
  AiProviderPreset(
    id: 'openai',
    label: 'OpenAI (GPT-4o / GPT-4.1)',
    defaultBaseUrl: 'https://api.openai.com/v1',
    defaultModel: 'gpt-4o-mini',
    requiresApiKey: true,
    hintRu: 'Подключение напрямую к OpenAI Chat Completions API.',
    hintEn: 'Connect directly to OpenAI Chat Completions API.',
  ),
  AiProviderPreset(
    id: 'gemini',
    label: 'Google Gemini (OpenAI-compat)',
    defaultBaseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    defaultModel: 'gemini-2.5-flash',
    requiresApiKey: true,
    hintRu: 'Быстрые и точные модели Google Gemini с ключом из AI Studio.',
    hintEn: 'Fast Google Gemini models using your AI Studio API key.',
  ),
  AiProviderPreset(
    id: 'openrouter',
    label: 'OpenRouter (Claude / GPT / Llama)',
    defaultBaseUrl: 'https://openrouter.ai/api/v1',
    defaultModel: 'openai/gpt-4o-mini',
    requiresApiKey: true,
    hintRu: 'Доступ к сотням моделей через единый ключ OpenRouter.',
    hintEn: 'Access hundreds of LLMs with a single OpenRouter API key.',
  ),
  AiProviderPreset(
    id: 'deepseek',
    label: 'DeepSeek API',
    defaultBaseUrl: 'https://api.deepseek.com/v1',
    defaultModel: 'deepseek-chat',
    requiresApiKey: true,
    hintRu: 'Экономичная модель DeepSeek с отличным русским языком.',
    hintEn: 'Cost-effective DeepSeek chat model with strong multilingual support.',
  ),
  AiProviderPreset(
    id: 'custom',
    label: 'Custom OpenAI-Compatible Endpoint',
    defaultBaseUrl: 'http://127.0.0.1:1234/v1',
    defaultModel: 'local-model',
    requiresApiKey: false,
    hintRu: 'LM Studio, vLLM, LocalAI или любой OpenAI-совместимый сервер.',
    hintEn: 'LM Studio, vLLM, LocalAI, or any OpenAI-compatible server.',
  ),
];
