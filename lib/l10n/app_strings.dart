import '../models/mail_models.dart';

class AppStrings {
  final bool isRu;
  const AppStrings(this.isRu);

  String get appTitle => 'MailWing';
  String get subtitle => isRu
      ? 'Единый почтовый центр + ИИ-помощник'
      : 'Unified Mail Hub + AI Assistant';

  // Navigation & Folders
  String get unifiedInbox => isRu ? 'Единый ящик' : 'Unified Inbox';
  String get allAccounts => isRu ? 'Все ящики' : 'All Mailboxes';
  String get compose => isRu ? 'Написать' : 'Compose';
  String get syncNow => isRu ? 'Обновить' : 'Sync';
  String get syncing => isRu ? 'Синхронизация…' : 'Syncing…';
  String get searchHint => isRu
      ? 'Поиск по письмам, отправителям, вложениям…'
      : 'Search emails, senders, attachments…';
  String get addAccount => isRu ? 'Добавить ящик' : 'Add Mailbox';
  String get aiWorkspace => isRu ? 'ИИ-сортировка' : 'AI Triage';
  String get attachmentsTab => isRu ? 'Вложения' : 'Attachments';
  String get cleanupTab => isRu ? 'Безопасная чистка' : 'Safe Cleanup';
  String get settingsTab => isRu ? 'Настройки' : 'Settings';
  String get aboutTab => isRu ? 'Об утилите' : 'About';

  String folderLabel(MailFolder folder) => switch (folder) {
        MailFolder.inbox => isRu ? 'Входящие' : 'Inbox',
        MailFolder.starred => isRu ? 'Избранные' : 'Starred',
        MailFolder.snoozed => isRu ? 'Отложенные' : 'Snoozed',
        MailFolder.sent => isRu ? 'Отправленные' : 'Sent',
        MailFolder.drafts => isRu ? 'Черновики' : 'Drafts',
        MailFolder.archive => isRu ? 'Архив' : 'Archive',
        MailFolder.spam => isRu ? 'Спам' : 'Spam',
        MailFolder.trash => isRu ? 'Корзина' : 'Trash',
        MailFolder.custom => isRu ? 'Ярлык' : 'Label',
      };

  String categoryLabel(SmartCategory cat) => switch (cat) {
        SmartCategory.all => isRu ? 'Все' : 'All',
        SmartCategory.priority => isRu ? 'Важное' : 'Priority',
        SmartCategory.action => isRu ? 'К действию' : 'Action',
        SmartCategory.finance => isRu ? 'Финансы' : 'Finance',
        SmartCategory.updates => isRu ? 'Сервисы' : 'Updates',
        SmartCategory.newsletters => isRu ? 'Рассылки' : 'Newsletters',
      };

  String toneLabel(AiReplyTone tone) => switch (tone) {
        AiReplyTone.professional => isRu ? 'Деловой' : 'Professional',
        AiReplyTone.friendly => isRu ? 'Дружелюбный' : 'Friendly',
        AiReplyTone.concise => isRu ? 'Краткий' : 'Concise',
        AiReplyTone.decline => isRu ? 'Вежливый отказ' : 'Polite Decline',
      };

  String sortModeLabel(MailSortMode mode) => switch (mode) {
        MailSortMode.unreadFirst =>
          isRu ? 'Непрочитанные сверху' : 'Unread first',
        MailSortMode.newestFirst => isRu ? 'Сначала новые' : 'Newest first',
        MailSortMode.oldestFirst => isRu ? 'Сначала старые' : 'Oldest first',
        MailSortMode.priorityFirst =>
          isRu ? 'По важности ИИ' : 'AI priority',
      };

  // Message Actions
  String get reply => isRu ? 'Ответить' : 'Reply';
  String get forward => isRu ? 'Переслать' : 'Forward';
  String get archive => isRu ? 'В архив' : 'Archive';
  String get delete => isRu ? 'Удалить' : 'Delete';
  String get snooze => isRu ? 'Отложить' : 'Snooze';
  String get markRead => isRu ? 'Прочитано' : 'Mark Read';
  String get markUnread => isRu ? 'Непрочитано' : 'Mark Unread';
  String get speedReader => isRu ? 'Скорочтение' : 'Speed Reader';
  String get unsubscribe => isRu ? 'Отписаться' : 'Unsubscribe';
  String get quickReplyHint => isRu
      ? 'Быстрый ответ прямо в цепочке…'
      : 'Quick inline reply…';
  String get send => isRu ? 'Отправить' : 'Send';
  String get cancel => isRu ? 'Отмена' : 'Cancel';
  String get save => isRu ? 'Сохранить' : 'Save';
  String get close => isRu ? 'Закрыть' : 'Close';
  String get undoSend => isRu ? 'Отменить отправку' : 'Undo Send';

  // AI Assistant
  String get aiSummaryTitle => isRu ? 'ИИ-резюме письма' : 'AI Email Summary';
  String get aiSummarize => isRu ? 'ИИ-резюме' : 'AI Summary';
  String get aiDraftReply => isRu ? 'ИИ-ответ' : 'AI Draft';
  String get aiSmartSortAll => isRu ? 'ИИ-сортировка всех' : 'AI Sort All';
  String get aiActionItems => isRu ? 'Что нужно сделать' : 'Action Items';
  String get aiKeyPoints => isRu ? 'Главное' : 'Key Points';
  String get aiPolish => isRu ? 'Улучшить текст' : 'Polish';
  String get aiShorten => isRu ? 'Сократить' : 'Shorten';
  String get aiTranslate => isRu ? 'Перевести RU↔EN' : 'Translate RU↔EN';
  String get aiCustomPromptHint => isRu
      ? 'Инструкция для ИИ (напр.: перенести встречу на пятницу)'
      : 'Instruction for AI (e.g. reschedule meeting to Friday)';

  // Privacy Shield
  String trackersBlocked(int count) => isRu
      ? 'Заблокировано трекеров: $count'
      : 'Trackers blocked: $count';
  String remoteImagesBlocked(int count) => isRu
      ? 'Скрыто внешних картинок: $count'
      : 'Remote images hidden: $count';
  String get loadImagesOnce => isRu ? 'Показать картинки' : 'Load images';

  // Add Account & OAuth2
  String get authAppPassword => isRu ? 'Пароль приложения' : 'App Password';
  String get authOAuth2 => isRu ? 'OAuth2 (XOAUTH2)' : 'OAuth2 (XOAUTH2)';
  String get openAppPasswordPage =>
      isRu ? 'Открыть пароли приложений ↗' : 'Open App Passwords ↗';
  String get signInWithBrowser =>
      isRu ? 'Войти через браузер (OAuth2)' : 'Sign in via Browser (OAuth2)';
  String get testConnection => isRu ? 'Проверить IMAP' : 'Test IMAP';
  String get connectMailbox => isRu ? 'Подключить ящик' : 'Connect Mailbox';

  // Settings & Updates
  String get autostartWindows =>
      isRu ? 'Загружать с Windows' : 'Start with Windows';
  String get blockRemoteImagesSetting =>
      isRu ? 'Блокировать внешние изображения и трекеры' : 'Block remote images & trackers';
  String get checkUpdates => isRu ? 'Проверить обновления' : 'Check for updates';
  String get upToDate => isRu ? 'У вас последняя версия' : 'You are up to date';
  String get updateAvailable => isRu ? 'Доступна новая версия' : 'Update available';
  String get downloadUpdate => isRu ? 'Скачать обновление' : 'Download update';
  String get removeDemoWorkspace =>
      isRu ? 'Очистить демо-ящики' : 'Clear demo mailboxes';
  String get restoreDemoWorkspace =>
      isRu ? 'Загрузить демо-ящики' : 'Load demo mailboxes';
  String get noMessages => isRu ? 'В этой папке пусто' : 'No messages here';
  String get selectMessagePrompt => isRu
      ? 'Выберите письмо для чтения, ИИ-резюме или быстрого ответа'
      : 'Select a message to read, summarize with AI, or reply';
}
