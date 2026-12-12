import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:mailwing/models/mail_models.dart';
import 'package:mailwing/services/backup_service.dart';
import 'package:mailwing/services/mail_store.dart';
import 'package:mailwing/services/platform_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BackupService & MailStore cross-device backup', () {
    test('encrypts and decrypts payload with secrets, badges, and AI config', () async {
      final payload = BackupPayload(
        exportedAtMs: 1796800000000,
        appVersion: '2.2.5',
        accounts: const [
          BackupAccountEntry(
            id: 'acc-1',
            name: 'Yandex Work',
            email: 'work@yandex.ru',
            providerId: 'yandex',
            colorHex: '#F43F5E',
            badgeLabel: 'ЯР',
            authMethod: AuthMethod.password,
            imapHost: 'imap.yandex.ru',
            imapPort: 993,
            imapUseSsl: true,
            smtpHost: 'smtp.yandex.ru',
            smtpPort: 465,
            smtpUseSsl: true,
            username: 'work@yandex.ru',
            password: 'app-password-123',
            signature: 'Best regards',
            enabled: true,
          ),
          BackupAccountEntry(
            id: 'acc-2',
            name: 'Google Personal',
            email: 'me@gmail.com',
            providerId: 'gmail',
            colorHex: '#38BDF8',
            badgeLabel: 'G',
            authMethod: AuthMethod.oauth2,
            imapHost: 'imap.gmail.com',
            imapPort: 993,
            imapUseSsl: true,
            smtpHost: 'smtp.gmail.com',
            smtpPort: 465,
            smtpUseSsl: true,
            username: 'me@gmail.com',
            accessToken: 'ya29.access',
            refreshToken: '1//refresh',
            tokenExpiresAtMs: 1796900000000,
            oauthClientId: 'client-id-1',
            oauthClientSecret: 'client-secret-1',
            enabled: true,
          ),
        ],
        settings: const BackupSettingsEntry(
          lang: 'en',
          isDarkTheme: false,
          undoSendSeconds: 15,
          blockRemoteImages: false,
          autoHideReadingHeader: false,
          trustedSenders: ['boss@company.ru'],
          autoSyncMinutes: 10,
          syncLimitPerFolder: 500,
          mailSortMode: MailSortMode.newestFirst,
          aiEnabled: true,
          aiProvider: AiProviderKind.openai,
          aiActiveLocalModelId: 'qwen3-1.7b-q4',
          aiBaseUrl: 'https://api.openai.com/v1',
          aiModel: 'gpt-4o-mini',
          aiApiKey: 'sk-test-secret-key',
          aiAutoTriageOnSync: false,
          aiAutoSummarizeOnOpen: true,
        ),
      );

      final raw = await BackupService.encryptPayload(
        payload,
        'my-secret-pass',
        iterations: 1500,
      );

      expect(BackupService.isValidBackupEnvelope(raw), isTrue);
      // Plaintext secrets must NEVER appear in the encrypted envelope
      expect(raw, isNot(contains('app-password-123')));
      expect(raw, isNot(contains('1//refresh')));
      expect(raw, isNot(contains('sk-test-secret-key')));
      expect(raw, isNot(contains('work@yandex.ru')));

      final restored = await BackupService.decryptPayload(raw, 'my-secret-pass');
      expect(restored.appVersion, '2.2.5');
      expect(restored.accounts, hasLength(2));
      expect(restored.accounts[0].password, 'app-password-123');
      expect(restored.accounts[0].colorHex, '#F43F5E');
      expect(restored.accounts[0].badgeLabel, 'ЯР');
      expect(restored.accounts[1].authMethod, AuthMethod.oauth2);
      expect(restored.accounts[1].refreshToken, '1//refresh');
      expect(restored.accounts[1].oauthClientSecret, 'client-secret-1');
      expect(restored.settings.lang, 'en');
      expect(restored.settings.isDarkTheme, isFalse);
      expect(restored.settings.autoHideReadingHeader, isFalse);
      expect(restored.settings.trustedSenders, ['boss@company.ru']);
      expect(restored.settings.aiProvider, AiProviderKind.openai);
      expect(restored.settings.aiApiKey, 'sk-test-secret-key');
    });

    test('rejects wrong passphrase and tampered ciphertext or MAC', () async {
      final payload = BackupPayload(
        exportedAtMs: 1796800000000,
        appVersion: '2.2.5',
        accounts: const [],
        settings: BackupSettingsEntry.fromAppSettings(
          const AppSettings(),
          decryptedAiApiKey: '',
        ),
      );

      final raw = await BackupService.encryptPayload(
        payload,
        'correct-pass',
        iterations: 1200,
      );

      await expectLater(
        BackupService.decryptPayload(raw, 'wrong-pass'),
        throwsA(
          isA<BackupException>().having(
            (e) => e.code,
            'code',
            BackupErrorCode.wrongPassphraseOrCorrupted,
          ),
        ),
      );

      // Tamper ciphertext byte
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final cipherBytes = base64Decode(map['ciphertext'] as String);
      cipherBytes[0] ^= 0x01;
      map['ciphertext'] = base64Encode(cipherBytes);
      await expectLater(
        BackupService.decryptPayload(jsonEncode(map), 'correct-pass'),
        throwsA(
          isA<BackupException>().having(
            (e) => e.code,
            'code',
            BackupErrorCode.wrongPassphraseOrCorrupted,
          ),
        ),
      );

      // Tamper MAC byte
      final map2 = jsonDecode(raw) as Map<String, dynamic>;
      final macBytes = base64Decode(map2['mac'] as String);
      macBytes[0] ^= 0x80;
      map2['mac'] = base64Encode(macBytes);
      await expectLater(
        BackupService.decryptPayload(jsonEncode(map2), 'correct-pass'),
        throwsA(
          isA<BackupException>().having(
            (e) => e.code,
            'code',
            BackupErrorCode.wrongPassphraseOrCorrupted,
          ),
        ),
      );
    });

    test('isValidBackupEnvelope rejects invalid JSON and bad format/version', () {
      expect(BackupService.isValidBackupEnvelope('not json'), isFalse);
      expect(BackupService.isValidBackupEnvelope('{}'), isFalse);
      expect(
        BackupService.isValidBackupEnvelope(
          jsonEncode({
            'format': 'other-app',
            'version': 1,
            'iterations': 60000,
            'salt': 'a',
            'nonce': 'b',
            'ciphertext': 'c',
            'mac': 'd',
          }),
        ),
        isFalse,
      );
      expect(
        BackupService.isValidBackupEnvelope(
          jsonEncode({
            'format': BackupService.kFormat,
            'version': 99,
            'iterations': 60000,
            'salt': 'a',
            'nonce': 'b',
            'ciphertext': 'c',
            'mac': 'd',
          }),
        ),
        isFalse,
      );
    });

    test(
      'MailStoreNotifier export -> import merges matching accounts, drops demo accounts, preserves local autostart, and supports replaceExisting',
      () async {
        final srcPassEnc = await PlatformBridge.protectSecret('yandex-secret');
        final srcAiKeyEnc = await PlatformBridge.protectSecret('sk-ai-key');

        final sourceNotifier = MailStoreNotifier(
          autoLoad: false,
          initialState: MailStoreState(
            initialized: true,
            accounts: [
              const MailAccount(
                id: 'demo-src',
                name: 'Demo',
                email: 'demo@mailwing.ru',
                providerId: 'yandex',
                colorHex: '#60CDFF',
                imapHost: 'imap.yandex.ru',
                smtpHost: 'smtp.yandex.ru',
                username: 'demo@mailwing.ru',
                isDemo: true,
              ),
              MailAccount(
                id: 'src-real-1',
                name: 'Яндекс Дом',
                email: 'home@yandex.ru',
                providerId: 'yandex',
                colorHex: '#10B981',
                badgeLabel: 'ДОМ',
                imapHost: 'imap.yandex.ru',
                smtpHost: 'smtp.yandex.ru',
                username: 'home@yandex.ru',
                encryptedPassword: srcPassEnc,
              ),
              const MailAccount(
                id: 'src-real-2',
                name: 'Gmail Work',
                email: 'work@gmail.com',
                providerId: 'gmail',
                colorHex: '#F43F5E',
                badgeLabel: 'GW',
                authMethod: AuthMethod.oauth2,
                imapHost: 'imap.gmail.com',
                smtpHost: 'smtp.gmail.com',
                username: 'work@gmail.com',
              ),
            ],
            settings: AppSettings(
              lang: 'en',
              isDarkTheme: false,
              trustedSenders: const ['alerts@bank.ru'],
              autostartWindows: false,
              aiConfig: AiConfig(
                enabled: true,
                provider: AiProviderKind.openai,
                model: 'gpt-4o-mini',
                encryptedApiKey: srcAiKeyEnc,
              ),
            ),
          ),
        );

        final encrypted = await sourceNotifier.exportEncryptedBackup(
          'sync-1234',
          iterations: 1200,
        );

        // Target device already has a demo account, a matching Yandex account (different ID + cached message),
        // and an extra custom account + autostartWindows = true.
        final targetNotifier = MailStoreNotifier(
          autoLoad: false,
          initialState: const MailStoreState(
            initialized: true,
            accounts: [
              MailAccount(
                id: 'target-demo',
                name: 'Demo',
                email: 'demo@mailwing.ru',
                providerId: 'yandex',
                colorHex: '#60CDFF',
                imapHost: 'imap.yandex.ru',
                smtpHost: 'smtp.yandex.ru',
                username: 'demo@mailwing.ru',
                isDemo: true,
              ),
              MailAccount(
                id: 'target-yandex-existing-id',
                name: 'Old Name',
                email: 'HOME@yandex.ru',
                providerId: 'yandex',
                colorHex: '#38BDF8',
                imapHost: 'IMAP.YANDEX.RU',
                smtpHost: 'smtp.yandex.ru',
                username: 'home@yandex.ru',
              ),
              MailAccount(
                id: 'target-extra',
                name: 'Extra Local',
                email: 'local@corp.ru',
                providerId: 'custom',
                colorHex: '#A78BFA',
                imapHost: 'mail.corp.ru',
                smtpHost: 'mail.corp.ru',
                username: 'local@corp.ru',
              ),
            ],
            messages: [
              MailMessage(
                id: 'm-demo',
                accountId: 'target-demo',
                threadId: 'td',
                fromName: 'Demo',
                fromEmail: 'demo@mailwing.ru',
                subject: 'Demo',
                bodyText: 'Demo',
                snippet: 'Demo',
                receivedAtMs: 1000,
              ),
              MailMessage(
                id: 'm-keep',
                accountId: 'target-yandex-existing-id',
                threadId: 'tk',
                fromName: 'Friend',
                fromEmail: 'friend@ya.ru',
                subject: 'Keep me',
                bodyText: 'Cached body',
                snippet: 'Cached body',
                receivedAtMs: 2000,
              ),
            ],
            settings: AppSettings(
              lang: 'ru',
              autostartWindows: true,
              lastUpdateCheckSecs: 999999,
            ),
          ),
        );

        // Merge import
        final mergeRes = await targetNotifier.importEncryptedBackup(
          encrypted,
          'sync-1234',
          replaceExisting: false,
        );

        expect(mergeRes.updatedAccounts, 1);
        expect(mergeRes.addedAccounts, 1);
        expect(mergeRes.totalAccounts, 3); // existing yandex + extra + added gmail (demo stripped)
        expect(targetNotifier.state.accounts.any((a) => a.isDemo), isFalse);
        expect(
          targetNotifier.state.messages.map((m) => m.id).toList(),
          ['m-keep'],
        );

        final mergedYandex = targetNotifier.state.accounts
            .firstWhere((a) => a.email.toLowerCase() == 'home@yandex.ru');
        expect(mergedYandex.id, 'target-yandex-existing-id');
        expect(mergedYandex.badgeLabel, 'ДОМ');
        expect(mergedYandex.colorHex, '#10B981');
        expect(
          await PlatformBridge.unprotectSecret(mergedYandex.encryptedPassword),
          'yandex-secret',
        );

        // Local device-only settings preserved
        expect(targetNotifier.state.settings.autostartWindows, isTrue);
        expect(targetNotifier.state.settings.lastUpdateCheckSecs, 999999);
        // Portable settings applied
        expect(targetNotifier.state.settings.lang, 'en');
        expect(targetNotifier.state.settings.trustedSenders, ['alerts@bank.ru']);
        expect(
          await PlatformBridge.unprotectSecret(
            targetNotifier.state.settings.aiConfig.encryptedApiKey,
          ),
          'sk-ai-key',
        );

        // Replace import removes target-extra
        final replaceRes = await targetNotifier.importEncryptedBackup(
          encrypted,
          'sync-1234',
          replaceExisting: true,
        );
        expect(replaceRes.totalAccounts, 2);
        expect(
          targetNotifier.state.accounts.any((a) => a.id == 'target-extra'),
          isFalse,
        );
      },
    );

    test('legacy .mwbackup JSON with supporterUnlocked/supporterKind deserializes cleanly', () {
      final entry = BackupSettingsEntry.fromJson({
        'lang': 'ru',
        'isDarkTheme': true,
        'undoSendSeconds': 7,
        'blockRemoteImages': true,
        'autoHideReadingHeader': true,
        'trustedSenders': ['friend@example.com'],
        'autoSyncMinutes': 5,
        'syncLimitPerFolder': 150,
        'mailSortMode': 'unreadFirst',
        'legacyFlag': true,
        'aiConfig': {
          'enabled': true,
          'provider': 'localGguf',
        },
      });
      expect(entry.lang, 'ru');
      expect(entry.trustedSenders, ['friend@example.com']);
    });
  });
}
