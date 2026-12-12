import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../models/mail_models.dart';

enum BackupErrorCode {
  invalidFormat,
  unsupportedVersion,
  emptyPassphrase,
  wrongPassphraseOrCorrupted,
}

class BackupException implements Exception {
  final BackupErrorCode code;
  final String message;

  const BackupException(this.code, this.message);

  @override
  String toString() => 'BackupException($code): $message';
}

class BackupAccountEntry {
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
  final String password;
  final String accessToken;
  final String refreshToken;
  final int tokenExpiresAtMs;
  final String oauthClientId;
  final String oauthClientSecret;
  final String signature;
  final bool enabled;

  const BackupAccountEntry({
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
    this.password = '',
    this.accessToken = '',
    this.refreshToken = '',
    this.tokenExpiresAtMs = 0,
    this.oauthClientId = '',
    this.oauthClientSecret = '',
    this.signature = '',
    this.enabled = true,
  });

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
        'password': password,
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'tokenExpiresAtMs': tokenExpiresAtMs,
        'oauthClientId': oauthClientId,
        'oauthClientSecret': oauthClientSecret,
        'signature': signature,
        'enabled': enabled,
      };

  factory BackupAccountEntry.fromJson(Map<String, dynamic> j) =>
      BackupAccountEntry(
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
        password: (j['password'] as String?) ?? '',
        accessToken: (j['accessToken'] as String?) ?? '',
        refreshToken: (j['refreshToken'] as String?) ?? '',
        tokenExpiresAtMs: (j['tokenExpiresAtMs'] as num?)?.toInt() ?? 0,
        oauthClientId: (j['oauthClientId'] as String?) ?? '',
        oauthClientSecret: (j['oauthClientSecret'] as String?) ?? '',
        signature: (j['signature'] as String?) ?? '',
        enabled: (j['enabled'] as bool?) ?? true,
      );
}

class BackupSettingsEntry {
  final String lang;
  final bool isDarkTheme;
  final int undoSendSeconds;
  final bool blockRemoteImages;
  final bool autoHideReadingHeader;
  final List<String> trustedSenders;
  final int autoSyncMinutes;
  final int syncLimitPerFolder;
  final MailSortMode mailSortMode;
  final bool aiEnabled;
  final AiProviderKind aiProvider;
  final String aiActiveLocalModelId;
  final String aiBaseUrl;
  final String aiModel;
  final String aiApiKey;
  final bool aiAutoTriageOnSync;
  final bool aiAutoSummarizeOnOpen;

  const BackupSettingsEntry({
    required this.lang,
    required this.isDarkTheme,
    required this.undoSendSeconds,
    required this.blockRemoteImages,
    required this.autoHideReadingHeader,
    required this.trustedSenders,
    required this.autoSyncMinutes,
    required this.syncLimitPerFolder,
    required this.mailSortMode,
    required this.aiEnabled,
    required this.aiProvider,
    required this.aiActiveLocalModelId,
    required this.aiBaseUrl,
    required this.aiModel,
    this.aiApiKey = '',
    required this.aiAutoTriageOnSync,
    required this.aiAutoSummarizeOnOpen,
  });

  factory BackupSettingsEntry.fromAppSettings(
    AppSettings settings, {
    required String decryptedAiApiKey,
  }) {
    final ai = settings.aiConfig;
    return BackupSettingsEntry(
      lang: settings.lang,
      isDarkTheme: settings.isDarkTheme,
      undoSendSeconds: settings.undoSendSeconds,
      blockRemoteImages: settings.blockRemoteImages,
      autoHideReadingHeader: settings.autoHideReadingHeader,
      trustedSenders: List<String>.unmodifiable(settings.trustedSenders),
      autoSyncMinutes: settings.autoSyncMinutes,
      syncLimitPerFolder: settings.syncLimitPerFolder,
      mailSortMode: settings.mailSortMode,
      aiEnabled: ai.enabled,
      aiProvider: ai.provider,
      aiActiveLocalModelId: ai.activeLocalModelId,
      aiBaseUrl: ai.baseUrl,
      aiModel: ai.model,
      aiApiKey: decryptedAiApiKey,
      aiAutoTriageOnSync: ai.autoTriageOnSync,
      aiAutoSummarizeOnOpen: ai.autoSummarizeOnOpen,
    );
  }

  AppSettings toAppSettings({
    required bool preserveAutostartWindows,
    required int preserveLastUpdateCheckSecs,
    required String encryptedAiApiKey,
  }) {
    return AppSettings(
      lang: lang,
      isDarkTheme: isDarkTheme,
      undoSendSeconds: undoSendSeconds,
      blockRemoteImages: blockRemoteImages,
      autoHideReadingHeader: autoHideReadingHeader,
      trustedSenders: List<String>.unmodifiable(trustedSenders),
      autoSyncMinutes: autoSyncMinutes,
      syncLimitPerFolder: syncLimitPerFolder,
      mailSortMode: mailSortMode,
      autostartWindows: preserveAutostartWindows,
      aiConfig: AiConfig(
        enabled: aiEnabled,
        provider: aiProvider,
        activeLocalModelId: aiActiveLocalModelId,
        baseUrl: aiBaseUrl,
        model: aiModel,
        encryptedApiKey: encryptedAiApiKey,
        autoTriageOnSync: aiAutoTriageOnSync,
        autoSummarizeOnOpen: aiAutoSummarizeOnOpen,
      ),
      lastUpdateCheckSecs: preserveLastUpdateCheckSecs,
    );
  }

  Map<String, dynamic> toJson() => {
        'lang': lang,
        'isDarkTheme': isDarkTheme,
        'undoSendSeconds': undoSendSeconds,
        'blockRemoteImages': blockRemoteImages,
        'autoHideReadingHeader': autoHideReadingHeader,
        'trustedSenders': trustedSenders,
        'autoSyncMinutes': autoSyncMinutes,
        'syncLimitPerFolder': syncLimitPerFolder,
        'mailSortMode': mailSortMode.name,
        'aiConfig': {
          'enabled': aiEnabled,
          'provider': aiProvider.name,
          'activeLocalModelId': aiActiveLocalModelId,
          'baseUrl': aiBaseUrl,
          'model': aiModel,
          'apiKey': aiApiKey,
          'autoTriageOnSync': aiAutoTriageOnSync,
          'autoSummarizeOnOpen': aiAutoSummarizeOnOpen,
        },
      };

  factory BackupSettingsEntry.fromJson(Map<String, dynamic> j) {
    final ai = j['aiConfig'] is Map<String, dynamic>
        ? j['aiConfig'] as Map<String, dynamic>
        : const <String, dynamic>{};
    return BackupSettingsEntry(
      lang: (j['lang'] as String?) ?? 'ru',
      isDarkTheme: (j['isDarkTheme'] as bool?) ?? true,
      undoSendSeconds: (j['undoSendSeconds'] as num?)?.toInt() ?? 7,
      blockRemoteImages: (j['blockRemoteImages'] as bool?) ?? true,
      autoHideReadingHeader: (j['autoHideReadingHeader'] as bool?) ?? true,
      trustedSenders: ((j['trustedSenders'] as List?) ?? const [])
          .map((e) => e.toString().trim().toLowerCase())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList(),
      autoSyncMinutes: (j['autoSyncMinutes'] as num?)?.toInt() ?? 5,
      syncLimitPerFolder: (j['syncLimitPerFolder'] as num?)?.toInt() ?? 150,
      mailSortMode: MailSortMode.fromString(j['mailSortMode'] as String?),
      aiEnabled: (ai['enabled'] as bool?) ?? true,
      aiProvider: AiProviderKind.fromString(ai['provider'] as String?),
      aiActiveLocalModelId:
          (ai['activeLocalModelId'] as String?) ?? 'gemma3-1b-q4',
      aiBaseUrl: (ai['baseUrl'] as String?) ?? 'http://127.0.0.1:11434/v1',
      aiModel: (ai['model'] as String?) ?? 'qwen2.5:7b',
      aiApiKey: (ai['apiKey'] as String?) ?? '',
      aiAutoTriageOnSync: (ai['autoTriageOnSync'] as bool?) ?? true,
      aiAutoSummarizeOnOpen: (ai['autoSummarizeOnOpen'] as bool?) ?? true,
    );
  }
}

class BackupPayload {
  final int exportedAtMs;
  final String appVersion;
  final List<BackupAccountEntry> accounts;
  final BackupSettingsEntry settings;

  const BackupPayload({
    required this.exportedAtMs,
    required this.appVersion,
    required this.accounts,
    required this.settings,
  });

  Map<String, dynamic> toJson() => {
        'exportedAtMs': exportedAtMs,
        'appVersion': appVersion,
        'accounts': accounts.map((a) => a.toJson()).toList(),
        'settings': settings.toJson(),
      };

  factory BackupPayload.fromJson(Map<String, dynamic> j) => BackupPayload(
        exportedAtMs: (j['exportedAtMs'] as num?)?.toInt() ?? 0,
        appVersion: (j['appVersion'] as String?) ?? '',
        accounts: ((j['accounts'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(BackupAccountEntry.fromJson)
            .toList(),
        settings: j['settings'] is Map<String, dynamic>
            ? BackupSettingsEntry.fromJson(
                j['settings'] as Map<String, dynamic>,
              )
            : BackupSettingsEntry.fromJson(const <String, dynamic>{}),
      );
}

class BackupImportResult {
  final int addedAccounts;
  final int updatedAccounts;
  final int totalAccounts;
  final bool settingsApplied;

  const BackupImportResult({
    required this.addedAccounts,
    required this.updatedAccounts,
    required this.totalAccounts,
    required this.settingsApplied,
  });
}

class BackupService {
  static const String kFormat = 'mailwing-backup';
  static const int kVersion = 1;
  static const int kDefaultIterations = 60000;
  static const int kMinIterations = 1000;
  static const int kMaxIterations = 500000;
  static const int kMaxBackupBytes = 5 * 1024 * 1024;
  static const String _macDomain = 'mailwing-backup-v1';

  static Map<String, dynamic>? _parseEnvelopeMap(String raw) {
    if (raw.isEmpty || utf8.encode(raw).length > kMaxBackupBytes) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return decoded;
    } catch (_) {
      return null;
    }
  }

  static bool isValidBackupEnvelope(String raw) {
    final map = _parseEnvelopeMap(raw);
    if (map == null) return false;
    if (map['format'] != kFormat) return false;
    if (map['version'] != kVersion) return false;
    final iterations = map['iterations'];
    if (iterations is! int ||
        iterations < kMinIterations ||
        iterations > kMaxIterations) {
      return false;
    }
    for (final field in const ['salt', 'nonce', 'ciphertext', 'mac']) {
      final v = map[field];
      if (v is! String || v.isEmpty) return false;
    }
    return true;
  }

  static Future<String> encryptPayload(
    BackupPayload payload,
    String passphrase, {
    int iterations = kDefaultIterations,
  }) async {
    if (passphrase.isEmpty) {
      throw const BackupException(
        BackupErrorCode.emptyPassphrase,
        'Passphrase cannot be empty.',
      );
    }
    if (iterations < kMinIterations || iterations > kMaxIterations) {
      throw const BackupException(
        BackupErrorCode.invalidFormat,
        'Invalid KDF iteration count.',
      );
    }
    final payloadJson = jsonEncode(payload.toJson());
    return Isolate.run(() => _encryptSync(payloadJson, passphrase, iterations));
  }

  static Future<BackupPayload> decryptPayload(
    String raw,
    String passphrase,
  ) async {
    if (passphrase.isEmpty) {
      throw const BackupException(
        BackupErrorCode.emptyPassphrase,
        'Passphrase cannot be empty.',
      );
    }
    final map = _parseEnvelopeMap(raw);
    if (map == null || map['format'] != kFormat) {
      throw const BackupException(
        BackupErrorCode.invalidFormat,
        'Invalid MailWing backup file.',
      );
    }
    final version = map['version'];
    if (version != kVersion) {
      throw const BackupException(
        BackupErrorCode.unsupportedVersion,
        'Unsupported MailWing backup version.',
      );
    }
    if (!isValidBackupEnvelope(raw)) {
      throw const BackupException(
        BackupErrorCode.invalidFormat,
        'Corrupted MailWing backup envelope.',
      );
    }

    final iterations = map['iterations'] as int;
    final saltB64 = map['salt'] as String;
    final nonceB64 = map['nonce'] as String;
    final ciphertextB64 = map['ciphertext'] as String;
    final macB64 = map['mac'] as String;

    final plainJson = await Isolate.run(
      () => _decryptSync(
        passphrase: passphrase,
        iterations: iterations,
        saltB64: saltB64,
        nonceB64: nonceB64,
        ciphertextB64: ciphertextB64,
        macB64: macB64,
      ),
    );
    final decoded = jsonDecode(plainJson);
    if (decoded is! Map<String, dynamic>) {
      throw const BackupException(
        BackupErrorCode.wrongPassphraseOrCorrupted,
        'Decrypted payload is malformed.',
      );
    }
    return BackupPayload.fromJson(decoded);
  }

  static String _encryptSync(
    String payloadJson,
    String passphrase,
    int iterations,
  ) {
    final rng = Random.secure();
    final salt = Uint8List.fromList(
      List<int>.generate(16, (_) => rng.nextInt(256)),
    );
    final nonce = Uint8List.fromList(
      List<int>.generate(16, (_) => rng.nextInt(256)),
    );

    final keys = _pbkdf2HmacSha256(
      utf8.encode(passphrase),
      salt,
      iterations,
      64,
    );
    final encKey = keys.sublist(0, 32);
    final macKey = keys.sublist(32, 64);

    final plainBytes = utf8.encode(payloadJson);
    final ciphertext = _xorPrfCtr(encKey, nonce, plainBytes);
    final mac = _computeMac(macKey, salt, nonce, ciphertext);

    final envelope = <String, dynamic>{
      'format': kFormat,
      'version': kVersion,
      'kdf': 'pbkdf2-hmac-sha256',
      'iterations': iterations,
      'salt': base64Encode(salt),
      'nonce': base64Encode(nonce),
      'ciphertext': base64Encode(ciphertext),
      'mac': base64Encode(mac),
    };
    return const JsonEncoder.withIndent('  ').convert(envelope);
  }

  static String _decryptSync({
    required String passphrase,
    required int iterations,
    required String saltB64,
    required String nonceB64,
    required String ciphertextB64,
    required String macB64,
  }) {
    late final Uint8List salt;
    late final Uint8List nonce;
    late final Uint8List ciphertext;
    late final Uint8List mac;
    try {
      salt = base64Decode(saltB64);
      nonce = base64Decode(nonceB64);
      ciphertext = base64Decode(ciphertextB64);
      mac = base64Decode(macB64);
    } catch (_) {
      throw const BackupException(
        BackupErrorCode.invalidFormat,
        'Invalid base64 encoding in backup envelope.',
      );
    }
    if (salt.length < 16 || nonce.length < 16 || mac.length != 32) {
      throw const BackupException(
        BackupErrorCode.invalidFormat,
        'Invalid cryptographic parameter lengths.',
      );
    }

    final keys = _pbkdf2HmacSha256(
      utf8.encode(passphrase),
      salt,
      iterations,
      64,
    );
    final encKey = keys.sublist(0, 32);
    final macKey = keys.sublist(32, 64);

    final expectedMac = _computeMac(macKey, salt, nonce, ciphertext);
    if (!_constantTimeEquals(expectedMac, mac)) {
      throw const BackupException(
        BackupErrorCode.wrongPassphraseOrCorrupted,
        'Incorrect passphrase or corrupted backup file.',
      );
    }

    final plainBytes = _xorPrfCtr(encKey, nonce, ciphertext);
    try {
      return utf8.decode(plainBytes);
    } catch (_) {
      throw const BackupException(
        BackupErrorCode.wrongPassphraseOrCorrupted,
        'Decrypted payload is not valid UTF-8.',
      );
    }
  }

  static Uint8List _pbkdf2HmacSha256(
    List<int> passwordBytes,
    Uint8List salt,
    int iterations,
    int derivedLength,
  ) {
    final hmac = Hmac(sha256, passwordBytes);
    const hashLen = 32;
    final blockCount = (derivedLength + hashLen - 1) ~/ hashLen;
    final out = Uint8List(blockCount * hashLen);

    final blockInput = Uint8List(salt.length + 4);
    blockInput.setRange(0, salt.length, salt);

    for (var blockIndex = 1; blockIndex <= blockCount; blockIndex++) {
      blockInput[salt.length] = (blockIndex >> 24) & 0xff;
      blockInput[salt.length + 1] = (blockIndex >> 16) & 0xff;
      blockInput[salt.length + 2] = (blockIndex >> 8) & 0xff;
      blockInput[salt.length + 3] = blockIndex & 0xff;

      var u = Uint8List.fromList(hmac.convert(blockInput).bytes);
      final t = Uint8List.fromList(u);

      for (var iter = 1; iter < iterations; iter++) {
        u = Uint8List.fromList(hmac.convert(u).bytes);
        for (var j = 0; j < hashLen; j++) {
          t[j] ^= u[j];
        }
      }
      out.setRange((blockIndex - 1) * hashLen, blockIndex * hashLen, t);
    }

    return Uint8List.sublistView(out, 0, derivedLength);
  }

  static Uint8List _xorPrfCtr(
    List<int> encKey,
    Uint8List nonce,
    List<int> input,
  ) {
    final hmac = Hmac(sha256, encKey);
    final out = Uint8List(input.length);
    final counterInput = Uint8List(nonce.length + 4);
    counterInput.setRange(0, nonce.length, nonce);

    var offset = 0;
    var counter = 0;
    while (offset < input.length) {
      counterInput[nonce.length] = (counter >> 24) & 0xff;
      counterInput[nonce.length + 1] = (counter >> 16) & 0xff;
      counterInput[nonce.length + 2] = (counter >> 8) & 0xff;
      counterInput[nonce.length + 3] = counter & 0xff;

      final keystream = hmac.convert(counterInput).bytes;
      final chunkLen = min(keystream.length, input.length - offset);
      for (var i = 0; i < chunkLen; i++) {
        out[offset + i] = input[offset + i] ^ keystream[i];
      }
      offset += chunkLen;
      counter++;
    }
    return out;
  }

  static Uint8List _computeMac(
    List<int> macKey,
    Uint8List salt,
    Uint8List nonce,
    Uint8List ciphertext,
  ) {
    final domain = utf8.encode(_macDomain);
    final data = Uint8List(
      domain.length + salt.length + nonce.length + ciphertext.length,
    );
    var offset = 0;
    data.setRange(offset, offset + domain.length, domain);
    offset += domain.length;
    data.setRange(offset, offset + salt.length, salt);
    offset += salt.length;
    data.setRange(offset, offset + nonce.length, nonce);
    offset += nonce.length;
    data.setRange(offset, offset + ciphertext.length, ciphertext);
    return Uint8List.fromList(Hmac(sha256, macKey).convert(data).bytes);
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
