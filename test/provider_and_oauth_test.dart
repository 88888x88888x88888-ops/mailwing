import 'package:flutter_test/flutter_test.dart';
import 'package:mailwing/data/provider_presets.dart';
import 'package:mailwing/services/mail_engine_service.dart';
import 'package:mailwing/services/oauth2_service.dart';
import 'package:mailwing/services/update_service.dart';

void main() {
  group('Provider detection & presets', () {
    test('detects Gmail, Yandex, Mail.ru, Outlook, iCloud, Rambler, and custom', () {
      expect(detectProviderForEmail('user@gmail.com').id, 'gmail');
      expect(detectProviderForEmail('user@yandex.ru').id, 'yandex');
      expect(detectProviderForEmail('user@ya.ru').id, 'yandex');
      expect(detectProviderForEmail('user@mail.ru').id, 'mailru');
      expect(detectProviderForEmail('user@bk.ru').id, 'mailru');
      expect(detectProviderForEmail('user@outlook.com').id, 'outlook');
      expect(detectProviderForEmail('user@icloud.com').id, 'icloud');
      expect(detectProviderForEmail('user@rambler.ru').id, 'rambler');

      final corp = detectProviderForEmail('ceo@dimsotis.ru');
      expect(corp.id, 'custom');
      expect(corp.imapHost, 'imap.dimsotis.ru');
      expect(corp.smtpHost, 'smtp.dimsotis.ru');
    });

    test('major providers expose OAuth2 specs and App Password URLs', () {
      for (final id in ['gmail', 'yandex', 'mailru', 'outlook']) {
        final preset = findProviderById(id);
        expect(preset.supportsOAuth2, isTrue, reason: '$id should support OAuth2');
        expect(preset.appPasswordUrl, isNotNull);
        expect(preset.appPasswordUrl!.startsWith('https://'), isTrue);
      }
    });
  });

  group('Google / IMAP App Password normalization & error translation', () {
    test('strips spaces from 16-char Google App Password', () {
      expect(
        MailEngineService.normalizeAppPassword('abcd efgh ijkl mnop', 'gmail'),
        'abcdefghijklmnop',
      );
      expect(
        MailEngineService.normalizeAppPassword('  my secret pass  ', 'custom'),
        'my secret pass',
      );
    });

    test('sanitizes untrusted UNC and path-traversal MIME attachment filenames', () {
      expect(
        MailEngineService.sanitizeAttachmentFilename(r'\\attacker\share\invoice.pdf'),
        'invoice.pdf',
      );
      expect(
        MailEngineService.sanitizeAttachmentFilename('../../etc/passwd'),
        'passwd',
      );
      expect(
        MailEngineService.sanitizeAttachmentFilename('...hidden:file?.pdf'),
        'hidden_file_.pdf',
      );
    });

    test('explains Google 185833 Application-specific password error clearly', () {
      final err = MailEngineService.explainError(
        Exception(
          'IMAP authentication failed: Application-specific password required: '
          'https://support.google.com/accounts/answer/185833 (Failure)',
        ),
        providerId: 'gmail',
        isRu: true,
      );
      expect(err.needsAppPassword, isTrue);
      expect(err.message, contains('Пароль приложения'));

      final errEn = MailEngineService.explainError(
        Exception('Application-specific password required'),
        providerId: 'gmail',
        isRu: false,
      );
      expect(errEn.needsAppPassword, isTrue);
      expect(errEn.message, contains('App Password'));
    });

    test('detects expired XOAUTH2 errors', () {
      final err = MailEngineService.explainError(
        Exception('XOAUTH2 invalid_grant token expired'),
        providerId: 'outlook',
        isRu: true,
      );
      expect(err.needsOAuthRelogin, isTrue);
    });
  });

  group('OAuth2 PKCE & Update version comparator', () {
    test('generates valid PKCE verifier, S256 challenge, and authorization URI', () {
      final verifier = OAuth2Service.generateCodeVerifier();
      final challenge = OAuth2Service.computeS256Challenge(verifier);
      expect(verifier.length, greaterThanOrEqualTo(43));
      expect(challenge.length, 43);
      expect(challenge.contains('='), isFalse);

      final gmailSpec = findProviderById('gmail').oauth2!;
      final uri = OAuth2Service.buildAuthorizationUri(
        spec: gmailSpec,
        clientId: 'client-123',
        redirectUri: 'http://127.0.0.1:48912/callback',
        state: 'state-xyz',
        codeChallenge: challenge,
        loginHint: 'user@gmail.com',
      );
      expect(uri.host, 'accounts.google.com');
      expect(uri.queryParameters['code_challenge_method'], 'S256');
      expect(uri.queryParameters['access_type'], 'offline');
      expect(uri.queryParameters['state'], 'state-xyz');
      expect(uri.queryParameters['login_hint'], 'user@gmail.com');
    });

    test('compares semver versions accurately', () {
      expect(AppUpdateService.isNewerVersion('2.1.0', '2.0.0'), isTrue);
      expect(AppUpdateService.isNewerVersion('v2.0.1', '2.0.0'), isTrue);
      expect(AppUpdateService.isNewerVersion('2.0.0', '2.0.0'), isFalse);
      expect(AppUpdateService.isNewerVersion('1.9.9', '2.0.0'), isFalse);
    });

    test('chunks large IMAP mailbox fetches cleanly from newest to oldest', () {
      final ranges = MailEngineService.buildChunkedRanges(
        totalExists: 500,
        countToFetch: 100,
        batchSize: 30,
      );
      expect(ranges, [
        (471, 500),
        (441, 470),
        (411, 440),
        (401, 410),
      ]);
      expect(
        MailEngineService.buildChunkedRanges(
          totalExists: 12,
          countToFetch: 150,
          batchSize: 30,
        ),
        [(1, 12)],
      );
    });
  });
}
