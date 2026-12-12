enum AuthMethod {
  password,
  oauth2;

  static AuthMethod fromString(String? raw) =>
      raw == 'oauth2' ? AuthMethod.oauth2 : AuthMethod.password;
}

enum MailFolder {
  inbox,
  starred,
  snoozed,
  sent,
  drafts,
  archive,
  spam,
  trash,
  custom;

  static MailFolder fromString(String? raw) {
    for (final v in MailFolder.values) {
      if (v.name == raw) return v;
    }
    return MailFolder.inbox;
  }
}

enum SmartCategory {
  all,
  priority,
  action,
  finance,
  updates,
  newsletters;

  static SmartCategory fromString(String? raw) {
    for (final v in SmartCategory.values) {
      if (v.name == raw) return v;
    }
    return SmartCategory.priority;
  }
}

enum AiProviderKind {
  localGguf,
  offline,
  ollama,
  openai,
  gemini,
  openrouter,
  deepseek,
  custom;

  static AiProviderKind fromString(String? raw) {
    for (final v in AiProviderKind.values) {
      if (v.name == raw) return v;
    }
    return AiProviderKind.localGguf;
  }
}

enum AiReplyTone {
  professional,
  friendly,
  concise,
  decline;
}

enum MailSortMode {
  unreadFirst,
  newestFirst,
  oldestFirst,
  priorityFirst;

  static MailSortMode fromString(String? raw) {
    for (final v in MailSortMode.values) {
      if (v.name == raw) return v;
    }
    return MailSortMode.unreadFirst;
  }
}

/// Pure, immutable message sorting helper.
/// When [mode] is [MailSortMode.unreadFirst], [pinnedInUnreadId] keeps the
/// currently open message in the unread section until the user moves to another
/// message, preventing jarring layout jumps while reading.
List<MailMessage> sortMailMessages(
  Iterable<MailMessage> items,
  MailSortMode mode, {
  String? pinnedInUnreadId,
}) {
  final list = items.toList(growable: false);
  bool treatAsUnread(MailMessage m) =>
      !m.isRead || (pinnedInUnreadId != null && m.id == pinnedInUnreadId);

  list.sort((a, b) {
    switch (mode) {
      case MailSortMode.unreadFirst:
        final aUnread = treatAsUnread(a);
        final bUnread = treatAsUnread(b);
        if (aUnread != bUnread) return aUnread ? -1 : 1;
        return b.receivedAtMs.compareTo(a.receivedAtMs);
      case MailSortMode.newestFirst:
        return b.receivedAtMs.compareTo(a.receivedAtMs);
      case MailSortMode.oldestFirst:
        return a.receivedAtMs.compareTo(b.receivedAtMs);
      case MailSortMode.priorityFirst:
        final pa = a.aiAnalysis?.priorityScore ?? 50;
        final pb = b.aiAnalysis?.priorityScore ?? 50;
        if (pa != pb) return pb.compareTo(pa);
        return b.receivedAtMs.compareTo(a.receivedAtMs);
    }
  });
  return list;
}

class MailAttachment {
  final String id;
  final String filename;
  final String mimeType;
  final int sizeBytes;
  final String? localPath;
  final String? contentId;
  final bool isInline;

  const MailAttachment({
    required this.id,
    required this.filename,
    required this.mimeType,
    required this.sizeBytes,
    this.localPath,
    this.contentId,
    this.isInline = false,
  });

  MailAttachment copyWith({
    String? id,
    String? filename,
    String? mimeType,
    int? sizeBytes,
    String? localPath,
    String? contentId,
    bool? isInline,
  }) {
    return MailAttachment(
      id: id ?? this.id,
      filename: filename ?? this.filename,
      mimeType: mimeType ?? this.mimeType,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      localPath: localPath ?? this.localPath,
      contentId: contentId ?? this.contentId,
      isInline: isInline ?? this.isInline,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'filename': filename,
        'mimeType': mimeType,
        'sizeBytes': sizeBytes,
        'localPath': localPath,
        'contentId': contentId,
        'isInline': isInline,
      };

  factory MailAttachment.fromJson(Map<String, dynamic> j) => MailAttachment(
        id: (j['id'] as String?) ?? '',
        filename: (j['filename'] as String?) ?? 'attachment.bin',
        mimeType: (j['mimeType'] as String?) ?? 'application/octet-stream',
        sizeBytes: (j['sizeBytes'] as num?)?.toInt() ?? 0,
        localPath: j['localPath'] as String?,
        contentId: j['contentId'] as String?,
        isInline: (j['isInline'] as bool?) ?? false,
      );
}

class AiEmailAnalysis {
  final SmartCategory category;
  final int priorityScore;
  final String tldr;
  final List<String> bulletPoints;
  final List<String> actionItems;
  final String? urgencyBadge;
  final String analyzedBy;
  final int analyzedAtMs;

  const AiEmailAnalysis({
    required this.category,
    required this.priorityScore,
    required this.tldr,
    required this.bulletPoints,
    required this.actionItems,
    this.urgencyBadge,
    required this.analyzedBy,
    required this.analyzedAtMs,
  });

  AiEmailAnalysis copyWith({
    SmartCategory? category,
    int? priorityScore,
    String? tldr,
    List<String>? bulletPoints,
    List<String>? actionItems,
    String? urgencyBadge,
    String? analyzedBy,
    int? analyzedAtMs,
  }) {
    return AiEmailAnalysis(
      category: category ?? this.category,
      priorityScore: priorityScore ?? this.priorityScore,
      tldr: tldr ?? this.tldr,
      bulletPoints: bulletPoints ?? this.bulletPoints,
      actionItems: actionItems ?? this.actionItems,
      urgencyBadge: urgencyBadge ?? this.urgencyBadge,
      analyzedBy: analyzedBy ?? this.analyzedBy,
      analyzedAtMs: analyzedAtMs ?? this.analyzedAtMs,
    );
  }

  Map<String, dynamic> toJson() => {
        'category': category.name,
        'priorityScore': priorityScore,
        'tldr': tldr,
        'bulletPoints': bulletPoints,
        'actionItems': actionItems,
        'urgencyBadge': urgencyBadge,
        'analyzedBy': analyzedBy,
        'analyzedAtMs': analyzedAtMs,
      };

  factory AiEmailAnalysis.fromJson(Map<String, dynamic> j) => AiEmailAnalysis(
        category: SmartCategory.fromString(j['category'] as String?),
        priorityScore: (j['priorityScore'] as num?)?.toInt() ?? 50,
        tldr: (j['tldr'] as String?) ?? '',
        bulletPoints: ((j['bulletPoints'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        actionItems: ((j['actionItems'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        urgencyBadge: j['urgencyBadge'] as String?,
        analyzedBy: (j['analyzedBy'] as String?) ?? 'local-nlp',
        analyzedAtMs: (j['analyzedAtMs'] as num?)?.toInt() ?? 0,
      );
}

class MailCustomFolder {
  final String path;
  final String encodedPath;
  final String name;
  final int totalCount;
  final int unreadCount;
  final int lastSyncAtMs;

  const MailCustomFolder({
    required this.path,
    this.encodedPath = '',
    required this.name,
    this.totalCount = 0,
    this.unreadCount = 0,
    this.lastSyncAtMs = 0,
  });

  MailCustomFolder copyWith({
    String? path,
    String? encodedPath,
    String? name,
    int? totalCount,
    int? unreadCount,
    int? lastSyncAtMs,
  }) {
    return MailCustomFolder(
      path: path ?? this.path,
      encodedPath: encodedPath ?? this.encodedPath,
      name: name ?? this.name,
      totalCount: totalCount ?? this.totalCount,
      unreadCount: unreadCount ?? this.unreadCount,
      lastSyncAtMs: lastSyncAtMs ?? this.lastSyncAtMs,
    );
  }

  Map<String, dynamic> toJson() => {
        'path': path,
        'encodedPath': encodedPath,
        'name': name,
        'totalCount': totalCount,
        'unreadCount': unreadCount,
        'lastSyncAtMs': lastSyncAtMs,
      };

  factory MailCustomFolder.fromJson(Map<String, dynamic> j) => MailCustomFolder(
        path: (j['path'] as String?) ?? '',
        encodedPath: (j['encodedPath'] as String?) ?? '',
        name: (j['name'] as String?) ?? ((j['path'] as String?) ?? ''),
        totalCount: (j['totalCount'] as num?)?.toInt() ?? 0,
        unreadCount: (j['unreadCount'] as num?)?.toInt() ?? 0,
        lastSyncAtMs: (j['lastSyncAtMs'] as num?)?.toInt() ?? 0,
      );
}

class MailAccount {
  final String id;
  final String name;
  final String email;
  final String providerId;
  final String colorHex;
  final String badgeLabel;
  final AuthMethod authMethod;
  final String imapHost;
  final int imapPort;
  final bool imapUseSsl;
  final String smtpHost;
  final int smtpPort;
  final bool smtpUseSsl;
  final String username;
  final String encryptedPassword;
  final String encryptedAccessToken;
  final String encryptedRefreshToken;
  final int tokenExpiresAtMs;
  final String oauthClientId;
  final String encryptedOauthClientSecret;
  final String signature;
  final bool isDemo;
  final int lastSyncAtMs;
  final String? syncError;
  final bool enabled;
  final List<MailCustomFolder> customFolders;
  final List<String> fullyLoadedFolders;

  const MailAccount({
    required this.id,
    required this.name,
    required this.email,
    required this.providerId,
    required this.colorHex,
    this.badgeLabel = '',
    this.authMethod = AuthMethod.password,
    required this.imapHost,
    this.imapPort = 993,
    this.imapUseSsl = true,
    required this.smtpHost,
    this.smtpPort = 465,
    this.smtpUseSsl = true,
    required this.username,
    this.encryptedPassword = '',
    this.encryptedAccessToken = '',
    this.encryptedRefreshToken = '',
    this.tokenExpiresAtMs = 0,
    this.oauthClientId = '',
    this.encryptedOauthClientSecret = '',
    this.signature = '',
    this.isDemo = false,
    this.lastSyncAtMs = 0,
    this.syncError,
    this.enabled = true,
    this.customFolders = const [],
    this.fullyLoadedFolders = const [],
  });

  static String historyFolderKey(
    MailFolder folder, {
    String? customFolderPath,
  }) {
    if (customFolderPath != null && customFolderPath.trim().isNotEmpty) {
      return 'custom:${customFolderPath.trim()}';
    }
    final normalized =
        (folder == MailFolder.starred || folder == MailFolder.snoozed)
            ? MailFolder.inbox
            : folder;
    return normalized.name;
  }

  MailAccount copyWith({
    String? id,
    String? name,
    String? email,
    String? providerId,
    String? colorHex,
    String? badgeLabel,
    AuthMethod? authMethod,
    String? imapHost,
    int? imapPort,
    bool? imapUseSsl,
    String? smtpHost,
    int? smtpPort,
    bool? smtpUseSsl,
    String? username,
    String? encryptedPassword,
    String? encryptedAccessToken,
    String? encryptedRefreshToken,
    int? tokenExpiresAtMs,
    String? oauthClientId,
    String? encryptedOauthClientSecret,
    String? signature,
    bool? isDemo,
    int? lastSyncAtMs,
    String? syncError,
    bool clearSyncError = false,
    bool? enabled,
    List<MailCustomFolder>? customFolders,
    List<String>? fullyLoadedFolders,
  }) {
    return MailAccount(
      id: id ?? this.id,
      name: name ?? this.name,
      email: email ?? this.email,
      providerId: providerId ?? this.providerId,
      colorHex: colorHex ?? this.colorHex,
      badgeLabel: badgeLabel ?? this.badgeLabel,
      authMethod: authMethod ?? this.authMethod,
      imapHost: imapHost ?? this.imapHost,
      imapPort: imapPort ?? this.imapPort,
      imapUseSsl: imapUseSsl ?? this.imapUseSsl,
      smtpHost: smtpHost ?? this.smtpHost,
      smtpPort: smtpPort ?? this.smtpPort,
      smtpUseSsl: smtpUseSsl ?? this.smtpUseSsl,
      username: username ?? this.username,
      encryptedPassword: encryptedPassword ?? this.encryptedPassword,
      encryptedAccessToken: encryptedAccessToken ?? this.encryptedAccessToken,
      encryptedRefreshToken:
          encryptedRefreshToken ?? this.encryptedRefreshToken,
      tokenExpiresAtMs: tokenExpiresAtMs ?? this.tokenExpiresAtMs,
      oauthClientId: oauthClientId ?? this.oauthClientId,
      encryptedOauthClientSecret:
          encryptedOauthClientSecret ?? this.encryptedOauthClientSecret,
      signature: signature ?? this.signature,
      isDemo: isDemo ?? this.isDemo,
      lastSyncAtMs: lastSyncAtMs ?? this.lastSyncAtMs,
      syncError: clearSyncError ? null : (syncError ?? this.syncError),
      enabled: enabled ?? this.enabled,
      customFolders: customFolders ?? this.customFolders,
      fullyLoadedFolders: fullyLoadedFolders ?? this.fullyLoadedFolders,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'email': email,
        'providerId': providerId,
        'colorHex': colorHex,
        'badgeLabel': badgeLabel,
        'authMethod': authMethod.name,
        'imapHost': imapHost,
        'imapPort': imapPort,
        'imapUseSsl': imapUseSsl,
        'smtpHost': smtpHost,
        'smtpPort': smtpPort,
        'smtpUseSsl': smtpUseSsl,
        'username': username,
        'encryptedPassword': encryptedPassword,
        'encryptedAccessToken': encryptedAccessToken,
        'encryptedRefreshToken': encryptedRefreshToken,
        'tokenExpiresAtMs': tokenExpiresAtMs,
        'oauthClientId': oauthClientId,
        'encryptedOauthClientSecret': encryptedOauthClientSecret,
        'signature': signature,
        'isDemo': isDemo,
        'lastSyncAtMs': lastSyncAtMs,
        'syncError': syncError,
        'enabled': enabled,
        'customFolders': customFolders.map((f) => f.toJson()).toList(),
        'fullyLoadedFolders': fullyLoadedFolders,
      };

  factory MailAccount.fromJson(Map<String, dynamic> j) => MailAccount(
        id: (j['id'] as String?) ?? '',
        name: (j['name'] as String?) ?? '',
        email: (j['email'] as String?) ?? '',
        providerId: (j['providerId'] as String?) ?? 'custom',
        colorHex: (j['colorHex'] as String?) ?? '#38BDF8',
        badgeLabel: (j['badgeLabel'] as String?) ?? '',
        authMethod: AuthMethod.fromString(j['authMethod'] as String?),
        imapHost: (j['imapHost'] as String?) ?? '',
        imapPort: (j['imapPort'] as num?)?.toInt() ?? 993,
        imapUseSsl: (j['imapUseSsl'] as bool?) ?? true,
        smtpHost: (j['smtpHost'] as String?) ?? '',
        smtpPort: (j['smtpPort'] as num?)?.toInt() ?? 465,
        smtpUseSsl: (j['smtpUseSsl'] as bool?) ?? true,
        username: (j['username'] as String?) ?? '',
        encryptedPassword: (j['encryptedPassword'] as String?) ?? '',
        encryptedAccessToken: (j['encryptedAccessToken'] as String?) ?? '',
        encryptedRefreshToken: (j['encryptedRefreshToken'] as String?) ?? '',
        tokenExpiresAtMs: (j['tokenExpiresAtMs'] as num?)?.toInt() ?? 0,
        oauthClientId: (j['oauthClientId'] as String?) ?? '',
        encryptedOauthClientSecret:
            (j['encryptedOauthClientSecret'] as String?) ?? '',
        signature: (j['signature'] as String?) ?? '',
        isDemo: (j['isDemo'] as bool?) ?? false,
        lastSyncAtMs: (j['lastSyncAtMs'] as num?)?.toInt() ?? 0,
        syncError: j['syncError'] as String?,
        enabled: (j['enabled'] as bool?) ?? true,
        customFolders: ((j['customFolders'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(MailCustomFolder.fromJson)
            .where((f) => f.path.isNotEmpty)
            .toList(),
        fullyLoadedFolders: ((j['fullyLoadedFolders'] as List?) ?? const [])
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toSet()
            .toList(),
      );
}

class MailMessage {
  final String id;
  final String accountId;
  final String threadId;
  final String remoteFolder;
  final int remoteUid;
  final String messageIdHeader;
  final String? inReplyTo;
  final MailFolder folder;
  final String fromName;
  final String fromEmail;
  final List<String> to;
  final List<String> cc;
  final List<String> bcc;
  final String subject;
  final String bodyText;
  final String bodyHtml;
  final String snippet;
  final int receivedAtMs;
  final bool isRead;
  final bool isStarred;
  final int? snoozedUntilMs;
  final String? listUnsubscribe;
  final List<MailAttachment> attachments;
  final AiEmailAnalysis? aiAnalysis;
  final bool remoteImagesAllowed;
  final List<String> serverLabels;
  final bool attachmentsV2Checked;

  const MailMessage({
    required this.id,
    required this.accountId,
    required this.threadId,
    this.remoteFolder = 'INBOX',
    this.remoteUid = 0,
    this.messageIdHeader = '',
    this.inReplyTo,
    this.folder = MailFolder.inbox,
    required this.fromName,
    required this.fromEmail,
    this.to = const [],
    this.cc = const [],
    this.bcc = const [],
    required this.subject,
    required this.bodyText,
    this.bodyHtml = '',
    required this.snippet,
    required this.receivedAtMs,
    this.isRead = false,
    this.isStarred = false,
    this.snoozedUntilMs,
    this.listUnsubscribe,
    this.attachments = const [],
    this.aiAnalysis,
    this.remoteImagesAllowed = false,
    this.serverLabels = const [],
    this.attachmentsV2Checked = false,
  });

  MailMessage copyWith({
    String? id,
    String? accountId,
    String? threadId,
    String? remoteFolder,
    int? remoteUid,
    String? messageIdHeader,
    String? inReplyTo,
    MailFolder? folder,
    String? fromName,
    String? fromEmail,
    List<String>? to,
    List<String>? cc,
    List<String>? bcc,
    String? subject,
    String? bodyText,
    String? bodyHtml,
    String? snippet,
    int? receivedAtMs,
    bool? isRead,
    bool? isStarred,
    int? snoozedUntilMs,
    bool clearSnooze = false,
    String? listUnsubscribe,
    List<MailAttachment>? attachments,
    AiEmailAnalysis? aiAnalysis,
    bool? remoteImagesAllowed,
    List<String>? serverLabels,
    bool? attachmentsV2Checked,
  }) {
    return MailMessage(
      id: id ?? this.id,
      accountId: accountId ?? this.accountId,
      threadId: threadId ?? this.threadId,
      remoteFolder: remoteFolder ?? this.remoteFolder,
      remoteUid: remoteUid ?? this.remoteUid,
      messageIdHeader: messageIdHeader ?? this.messageIdHeader,
      inReplyTo: inReplyTo ?? this.inReplyTo,
      folder: folder ?? this.folder,
      fromName: fromName ?? this.fromName,
      fromEmail: fromEmail ?? this.fromEmail,
      to: to ?? this.to,
      cc: cc ?? this.cc,
      bcc: bcc ?? this.bcc,
      subject: subject ?? this.subject,
      bodyText: bodyText ?? this.bodyText,
      bodyHtml: bodyHtml ?? this.bodyHtml,
      snippet: snippet ?? this.snippet,
      receivedAtMs: receivedAtMs ?? this.receivedAtMs,
      isRead: isRead ?? this.isRead,
      isStarred: isStarred ?? this.isStarred,
      snoozedUntilMs:
          clearSnooze ? null : (snoozedUntilMs ?? this.snoozedUntilMs),
      listUnsubscribe: listUnsubscribe ?? this.listUnsubscribe,
      attachments: attachments ?? this.attachments,
      aiAnalysis: aiAnalysis ?? this.aiAnalysis,
      remoteImagesAllowed: remoteImagesAllowed ?? this.remoteImagesAllowed,
      serverLabels: serverLabels ?? this.serverLabels,
      attachmentsV2Checked: attachmentsV2Checked ?? this.attachmentsV2Checked,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'accountId': accountId,
        'threadId': threadId,
        'remoteFolder': remoteFolder,
        'remoteUid': remoteUid,
        'messageIdHeader': messageIdHeader,
        'inReplyTo': inReplyTo,
        'folder': folder.name,
        'fromName': fromName,
        'fromEmail': fromEmail,
        'to': to,
        'cc': cc,
        'bcc': bcc,
        'subject': subject,
        'bodyText': bodyText,
        'bodyHtml': bodyHtml,
        'snippet': snippet,
        'receivedAtMs': receivedAtMs,
        'isRead': isRead,
        'isStarred': isStarred,
        'snoozedUntilMs': snoozedUntilMs,
        'listUnsubscribe': listUnsubscribe,
        'attachments': attachments.map((a) => a.toJson()).toList(),
        'aiAnalysis': aiAnalysis?.toJson(),
        'remoteImagesAllowed': remoteImagesAllowed,
        'serverLabels': serverLabels,
        'attachmentsV2Checked': attachmentsV2Checked,
      };

  factory MailMessage.fromJson(Map<String, dynamic> j) => MailMessage(
        id: (j['id'] as String?) ?? '',
        accountId: (j['accountId'] as String?) ?? '',
        threadId: (j['threadId'] as String?) ?? '',
        remoteFolder: (j['remoteFolder'] as String?) ?? 'INBOX',
        remoteUid: (j['remoteUid'] as num?)?.toInt() ?? 0,
        messageIdHeader: (j['messageIdHeader'] as String?) ?? '',
        inReplyTo: j['inReplyTo'] as String?,
        folder: MailFolder.fromString(j['folder'] as String?),
        fromName: (j['fromName'] as String?) ?? '',
        fromEmail: (j['fromEmail'] as String?) ?? '',
        to: ((j['to'] as List?) ?? const []).map((e) => e.toString()).toList(),
        cc: ((j['cc'] as List?) ?? const []).map((e) => e.toString()).toList(),
        bcc: ((j['bcc'] as List?) ?? const []).map((e) => e.toString()).toList(),
        subject: (j['subject'] as String?) ?? '(No Subject)',
        bodyText: (j['bodyText'] as String?) ?? '',
        bodyHtml: (j['bodyHtml'] as String?) ?? '',
        snippet: (j['snippet'] as String?) ?? '',
        receivedAtMs: (j['receivedAtMs'] as num?)?.toInt() ?? 0,
        isRead: (j['isRead'] as bool?) ?? false,
        isStarred: (j['isStarred'] as bool?) ?? false,
        snoozedUntilMs: (j['snoozedUntilMs'] as num?)?.toInt(),
        listUnsubscribe: j['listUnsubscribe'] as String?,
        attachments: ((j['attachments'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(MailAttachment.fromJson)
            .toList(),
        aiAnalysis: j['aiAnalysis'] is Map<String, dynamic>
            ? AiEmailAnalysis.fromJson(j['aiAnalysis'] as Map<String, dynamic>)
            : null,
        remoteImagesAllowed: (j['remoteImagesAllowed'] as bool?) ?? false,
        serverLabels: ((j['serverLabels'] as List?) ?? const [])
            .map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList(),
        attachmentsV2Checked: (j['attachmentsV2Checked'] as bool?) ?? false,
      );
}

class AiConfig {
  final bool enabled;
  final AiProviderKind provider;
  final String activeLocalModelId;
  final String baseUrl;
  final String model;
  final String encryptedApiKey;
  final bool autoTriageOnSync;
  final bool autoSummarizeOnOpen;

  const AiConfig({
    this.enabled = true,
    this.provider = AiProviderKind.localGguf,
    this.activeLocalModelId = 'gemma3-1b-q4',
    this.baseUrl = 'http://127.0.0.1:11434/v1',
    this.model = 'qwen2.5:7b',
    this.encryptedApiKey = '',
    this.autoTriageOnSync = true,
    this.autoSummarizeOnOpen = true,
  });

  AiConfig copyWith({
    bool? enabled,
    AiProviderKind? provider,
    String? activeLocalModelId,
    String? baseUrl,
    String? model,
    String? encryptedApiKey,
    bool? autoTriageOnSync,
    bool? autoSummarizeOnOpen,
  }) {
    return AiConfig(
      enabled: enabled ?? this.enabled,
      provider: provider ?? this.provider,
      activeLocalModelId: activeLocalModelId ?? this.activeLocalModelId,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      encryptedApiKey: encryptedApiKey ?? this.encryptedApiKey,
      autoTriageOnSync: autoTriageOnSync ?? this.autoTriageOnSync,
      autoSummarizeOnOpen: autoSummarizeOnOpen ?? this.autoSummarizeOnOpen,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'provider': provider.name,
        'activeLocalModelId': activeLocalModelId,
        'baseUrl': baseUrl,
        'model': model,
        'encryptedApiKey': encryptedApiKey,
        'autoTriageOnSync': autoTriageOnSync,
        'autoSummarizeOnOpen': autoSummarizeOnOpen,
      };

  factory AiConfig.fromJson(Map<String, dynamic> j) => AiConfig(
        enabled: (j['enabled'] as bool?) ?? true,
        provider: AiProviderKind.fromString(j['provider'] as String?),
        activeLocalModelId: (j['activeLocalModelId'] as String?) ?? 'gemma3-1b-q4',
        baseUrl: (j['baseUrl'] as String?) ?? 'http://127.0.0.1:11434/v1',
        model: (j['model'] as String?) ?? 'qwen2.5:7b',
        encryptedApiKey: (j['encryptedApiKey'] as String?) ?? '',
        autoTriageOnSync: (j['autoTriageOnSync'] as bool?) ?? true,
        autoSummarizeOnOpen: (j['autoSummarizeOnOpen'] as bool?) ?? true,
      );
}

const double kDefaultSidebarWidth = 244.0;
const double kDefaultMessageListWidth = 390.0;
const double kDefaultQuickReplyHeight = 148.0;

class AppSettings {
  final String lang;
  final bool isDarkTheme;
  final int undoSendSeconds;
  final int bannerAutoDismissSeconds;
  final bool blockRemoteImages;
  final bool autoHideReadingHeader;
  final List<String> trustedSenders;
  final List<String> cleanupProtectedSenders;
  final int autoSyncMinutes;
  final int syncLimitPerFolder;
  final MailSortMode mailSortMode;
  final bool autostartWindows;
  final AiConfig aiConfig;
  final int lastUpdateCheckSecs;
  final double sidebarWidth;
  final double messageListWidth;
  final double quickReplyHeight;

  const AppSettings({
    this.lang = 'ru',
    this.isDarkTheme = true,
    this.undoSendSeconds = 7,
    this.bannerAutoDismissSeconds = 5,
    this.blockRemoteImages = true,
    this.autoHideReadingHeader = true,
    this.trustedSenders = const [],
    this.cleanupProtectedSenders = const [],
    this.autoSyncMinutes = 5,
    this.syncLimitPerFolder = 150,
    this.mailSortMode = MailSortMode.unreadFirst,
    this.autostartWindows = false,
    this.aiConfig = const AiConfig(),
    this.lastUpdateCheckSecs = 0,
    this.sidebarWidth = kDefaultSidebarWidth,
    this.messageListWidth = kDefaultMessageListWidth,
    this.quickReplyHeight = kDefaultQuickReplyHeight,
  });

  AppSettings copyWith({
    String? lang,
    bool? isDarkTheme,
    int? undoSendSeconds,
    int? bannerAutoDismissSeconds,
    bool? blockRemoteImages,
    bool? autoHideReadingHeader,
    List<String>? trustedSenders,
    List<String>? cleanupProtectedSenders,
    int? autoSyncMinutes,
    int? syncLimitPerFolder,
    MailSortMode? mailSortMode,
    bool? autostartWindows,
    AiConfig? aiConfig,
    int? lastUpdateCheckSecs,
    double? sidebarWidth,
    double? messageListWidth,
    double? quickReplyHeight,
  }) {
    return AppSettings(
      lang: lang ?? this.lang,
      isDarkTheme: isDarkTheme ?? this.isDarkTheme,
      undoSendSeconds: undoSendSeconds ?? this.undoSendSeconds,
      bannerAutoDismissSeconds:
          bannerAutoDismissSeconds ?? this.bannerAutoDismissSeconds,
      blockRemoteImages: blockRemoteImages ?? this.blockRemoteImages,
      autoHideReadingHeader:
          autoHideReadingHeader ?? this.autoHideReadingHeader,
      trustedSenders: trustedSenders ?? this.trustedSenders,
      cleanupProtectedSenders:
          cleanupProtectedSenders ?? this.cleanupProtectedSenders,
      autoSyncMinutes: autoSyncMinutes ?? this.autoSyncMinutes,
      syncLimitPerFolder: syncLimitPerFolder ?? this.syncLimitPerFolder,
      mailSortMode: mailSortMode ?? this.mailSortMode,
      autostartWindows: autostartWindows ?? this.autostartWindows,
      aiConfig: aiConfig ?? this.aiConfig,
      lastUpdateCheckSecs: lastUpdateCheckSecs ?? this.lastUpdateCheckSecs,
      sidebarWidth: sidebarWidth ?? this.sidebarWidth,
      messageListWidth: messageListWidth ?? this.messageListWidth,
      quickReplyHeight: quickReplyHeight ?? this.quickReplyHeight,
    );
  }

  Map<String, dynamic> toJson() => {
        'lang': lang,
        'isDarkTheme': isDarkTheme,
        'undoSendSeconds': undoSendSeconds,
        'bannerAutoDismissSeconds': bannerAutoDismissSeconds,
        'blockRemoteImages': blockRemoteImages,
        'autoHideReadingHeader': autoHideReadingHeader,
        'trustedSenders': trustedSenders,
        'cleanupProtectedSenders': cleanupProtectedSenders,
        'autoSyncMinutes': autoSyncMinutes,
        'syncLimitPerFolder': syncLimitPerFolder,
        'mailSortMode': mailSortMode.name,
        'autostartWindows': autostartWindows,
        'aiConfig': aiConfig.toJson(),
        'lastUpdateCheckSecs': lastUpdateCheckSecs,
        'sidebarWidth': sidebarWidth,
        'messageListWidth': messageListWidth,
        'quickReplyHeight': quickReplyHeight,
      };

  factory AppSettings.fromJson(Map<String, dynamic> j) => AppSettings(
        lang: (j['lang'] as String?) ?? 'ru',
        isDarkTheme: (j['isDarkTheme'] as bool?) ?? true,
        undoSendSeconds: (j['undoSendSeconds'] as num?)?.toInt() ?? 7,
        bannerAutoDismissSeconds:
            (j['bannerAutoDismissSeconds'] as num?)?.toInt() ?? 5,
        blockRemoteImages: (j['blockRemoteImages'] as bool?) ?? true,
        autoHideReadingHeader: (j['autoHideReadingHeader'] as bool?) ?? true,
        trustedSenders: ((j['trustedSenders'] as List?) ?? const [])
            .map((e) => e.toString().trim().toLowerCase())
            .where((e) => e.isNotEmpty)
            .toSet()
            .toList(),
        cleanupProtectedSenders:
            ((j['cleanupProtectedSenders'] as List?) ?? const [])
                .map((e) => e.toString().trim().toLowerCase())
                .where((e) => e.isNotEmpty)
                .toSet()
                .toList(),
        autoSyncMinutes: (j['autoSyncMinutes'] as num?)?.toInt() ?? 5,
        syncLimitPerFolder: (j['syncLimitPerFolder'] as num?)?.toInt() ?? 150,
        mailSortMode: MailSortMode.fromString(j['mailSortMode'] as String?),
        autostartWindows: (j['autostartWindows'] as bool?) ?? false,
        aiConfig: j['aiConfig'] is Map<String, dynamic>
            ? AiConfig.fromJson(j['aiConfig'] as Map<String, dynamic>)
            : const AiConfig(),
        lastUpdateCheckSecs: (j['lastUpdateCheckSecs'] as num?)?.toInt() ?? 0,
        sidebarWidth: ((j['sidebarWidth'] as num?)?.toDouble() ??
                kDefaultSidebarWidth)
            .clamp(170.0, 380.0),
        messageListWidth: ((j['messageListWidth'] as num?)?.toDouble() ??
                kDefaultMessageListWidth)
            .clamp(260.0, 640.0),
        quickReplyHeight: ((j['quickReplyHeight'] as num?)?.toDouble() ??
                kDefaultQuickReplyHeight)
            .clamp(122.0, 440.0),
      );
}

class ComposeDraft {
  final String accountId;
  final List<String> to;
  final List<String> cc;
  final List<String> bcc;
  final String subject;
  final String bodyText;
  final String? inReplyTo;
  final String? threadId;
  final List<MailAttachment> attachments;

  const ComposeDraft({
    required this.accountId,
    required this.to,
    this.cc = const [],
    this.bcc = const [],
    required this.subject,
    required this.bodyText,
    this.inReplyTo,
    this.threadId,
    this.attachments = const [],
  });
}

class PendingSend {
  final String id;
  final ComposeDraft draft;
  final int sendAtMs;

  const PendingSend({
    required this.id,
    required this.draft,
    required this.sendAtMs,
  });
}

/// Resolves display names for all IMAP server labels attached to [msg].
List<String> resolveServerLabelNames(MailMessage msg, MailAccount? account) {
  final rawPaths = <String>[
    ...msg.serverLabels,
    if (msg.folder == MailFolder.custom && msg.remoteFolder.isNotEmpty)
      msg.remoteFolder,
  ];
  if (rawPaths.isEmpty) return const [];
  final customByPath = <String, MailCustomFolder>{
    if (account != null)
      for (final cf in account.customFolders) cf.path: cf,
  };
  final out = <String>[];
  final seen = <String>{};
  for (final path in rawPaths) {
    final cleanPath = path.trim();
    if (cleanPath.isEmpty) continue;
    final cf = customByPath[cleanPath];
    final display = (cf != null && cf.name.trim().isNotEmpty)
        ? cf.name.trim()
        : cleanPath.split('/').last.trim();
    if (display.isNotEmpty && seen.add(display.toLowerCase())) {
      out.add(display);
    }
  }
  return out;
}
