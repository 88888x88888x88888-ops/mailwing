import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/oauth_app_config.dart';
import '../data/provider_presets.dart';
import '../models/mail_models.dart';
import '../services/mail_engine_service.dart';
import '../services/oauth2_service.dart';
import '../services/platform_bridge.dart';
import '../theme/app_theme.dart';
import 'glass_widgets.dart';

class AddAccountResult {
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
  final String plainPassword;
  final String accessToken;
  final String refreshToken;
  final int tokenExpiresAtMs;
  final String oauthClientId;
  final String oauthClientSecret;
  final String signature;

  const AddAccountResult({
    required this.name,
    required this.email,
    required this.providerId,
    required this.colorHex,
    this.badgeLabel = '',
    required this.authMethod,
    required this.imapHost,
    required this.imapPort,
    required this.imapUseSsl,
    required this.smtpHost,
    required this.smtpPort,
    required this.smtpUseSsl,
    required this.username,
    this.plainPassword = '',
    this.accessToken = '',
    this.refreshToken = '',
    this.tokenExpiresAtMs = 0,
    this.oauthClientId = '',
    this.oauthClientSecret = '',
    this.signature = '',
  });
}

/// 2-step zero-friction onboarding:
/// Step 1: Enter email -> automatic provider detection.
/// Step 2:
///   - If built-in DiM-SoTiS OAuth2 (direct or Cloudflare Broker) is active:
///     1-click "Sign in with Google / Yandex / Outlook / Mail.ru" -> browser -> Done!
///   - Otherwise: calm human 2-step App Password flow with 1-click direct link
///     and Clipboard Paste button (zero Google Cloud Console / developer jargon).
/// Advanced IMAP/SMTP & custom developer OAuth2 stay neatly tucked away.
class AddAccountDialog extends StatefulWidget {
  final bool isRu;
  final MailEngineService mailEngine;

  const AddAccountDialog({
    super.key,
    required this.isRu,
    required this.mailEngine,
  });

  @override
  State<AddAccountDialog> createState() => _AddAccountDialogState();
}

class _AddAccountDialogState extends State<AddAccountDialog> {
  final _emailCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _badgeLabelCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _imapHostCtrl = TextEditingController(text: 'imap.gmail.com');
  final _imapPortCtrl = TextEditingController(text: '993');
  final _smtpHostCtrl = TextEditingController(text: 'smtp.gmail.com');
  final _smtpPortCtrl = TextEditingController(text: '465');
  final _oauthClientIdCtrl = TextEditingController();
  final _oauthClientSecretCtrl = TextEditingController();
  final _signatureCtrl = TextEditingController();

  int _step = 0; // 0 = enter email, 1 = sign in
  ProviderPreset _preset = kProviderPresets.first;
  bool _providerDetected = false;
  bool _imapSsl = true;
  bool _smtpSsl = true;
  bool _obscurePassword = true;
  bool _showAdvanced = false;
  bool _usePasswordFallback = false;
  String _selectedColor = '#38BDF8';

  bool _connecting = false;
  bool _oauthInProgress = false;
  OAuth2CancelToken? _oauthCancelToken;
  MailErrorDetails? _errorDetails;
  Map<String, BuiltInOAuthEntry> _builtInOAuth = {};

  @override
  void initState() {
    super.initState();
    _loadBuiltInOAuth();
  }

  Future<void> _loadBuiltInOAuth() async {
    final discovered = await OAuthAppConfig.discoverFromBroker();
    if (mounted && discovered.isNotEmpty) {
      setState(() => _builtInOAuth = discovered);
    }
  }

  BuiltInOAuthEntry? get _activeBuiltInOAuth {
    final live = _builtInOAuth[_preset.id];
    if (live != null && live.clientId.isNotEmpty) return live;
    return OAuthAppConfig.getCachedEntry(_preset.id);
  }

  bool get _hasOneClickBrowserSignIn =>
      _preset.supportsOAuth2 && _activeBuiltInOAuth != null;

  @override
  void dispose() {
    _oauthCancelToken?.cancel();
    _emailCtrl.dispose();
    _nameCtrl.dispose();
    _badgeLabelCtrl.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _imapHostCtrl.dispose();
    _imapPortCtrl.dispose();
    _smtpHostCtrl.dispose();
    _smtpPortCtrl.dispose();
    _oauthClientIdCtrl.dispose();
    _oauthClientSecretCtrl.dispose();
    _signatureCtrl.dispose();
    super.dispose();
  }

  void _applyPreset(ProviderPreset p, {bool markDetected = true}) {
    setState(() {
      _preset = p;
      _providerDetected = markDetected;
      _imapHostCtrl.text = p.imapHost;
      _imapPortCtrl.text = '${p.imapPort}';
      _imapSsl = p.imapUseSsl;
      _smtpHostCtrl.text = p.smtpHost;
      _smtpPortCtrl.text = '${p.smtpPort}';
      _smtpSsl = p.smtpUseSsl;
      _selectedColor = p.colorHex;
      _errorDetails = null;
    });
  }

  void _onEmailChanged(String value) {
    final trimmed = value.trim();
    if (trimmed.contains('@') && trimmed.split('@').last.contains('.')) {
      final detected = detectProviderForEmail(trimmed);
      _applyPreset(detected, markDetected: true);
    } else if (_providerDetected) {
      setState(() => _providerDetected = false);
    }
  }

  void _goToStepTwo() {
    final email = _emailCtrl.text.trim();
    if (!email.contains('@') || !email.split('@').last.contains('.')) {
      setState(() {
        _errorDetails = MailErrorDetails(
          message: widget.isRu
              ? 'Введите корректный email, например ivan@gmail.com или anna@yandex.ru.'
              : 'Enter a valid email address, e.g. alex@gmail.com or user@outlook.com.',
        );
      });
      return;
    }
    final detected = detectProviderForEmail(email);
    _applyPreset(detected, markDetected: true);
    setState(() {
      _step = 1;
      _errorDetails = null;
      _usePasswordFallback = false;
    });

    // 1-click OAuth2: if 1-click browser sign-in is ready for this provider,
    // trigger browser authorization immediately on Continue!
    if (_hasOneClickBrowserSignIn) {
      unawaited(_runOneClickOAuthAndConnect());
    }
  }

  Future<void> _pastePasswordFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (!mounted || text.isEmpty) return;
    _passwordCtrl.text =
        MailEngineService.normalizeAppPassword(text, _preset.id);
    setState(() => _errorDetails = null);
  }

  Future<void> _runOneClickOAuthAndConnect({
    String? customClientId,
    String? customClientSecret,
  }) async {
    final spec = _preset.oauth2;
    if (spec == null) return;

    final builtIn = _activeBuiltInOAuth;
    final clientId = (customClientId ?? builtIn?.clientId ?? '').trim();
    final brokerUrl =
        customClientId != null ? null : builtIn?.brokerUrl;
    if (clientId.isEmpty) {
      setState(() {
        _errorDetails = MailErrorDetails(
          message: widget.isRu
              ? 'Укажите OAuth2 Client ID в расширенных настройках или используйте быстрый пароль приложения.'
              : 'Provide an OAuth2 Client ID in Advanced settings or sign in with an App Password.',
        );
      });
      return;
    }

    final cancelToken = OAuth2CancelToken();
    _oauthCancelToken?.cancel();
    _oauthCancelToken = cancelToken;

    setState(() {
      _oauthInProgress = true;
      _errorDetails = null;
    });

    try {
      final bundle = await OAuth2Service().authorizeInteractive(
        spec: spec,
        clientId: clientId,
        clientSecret: (customClientSecret ?? '').trim(),
        providerId: _preset.id,
        brokerUrl: brokerUrl,
        loginHint: _emailCtrl.text.trim(),
        isRu: widget.isRu,
        cancelToken: cancelToken,
      );
      if (!mounted) return;

      // Verify IMAP immediately and finish in 1 step.
      final email = _emailCtrl.text.trim();
      final user = _usernameCtrl.text.trim().isEmpty
          ? email
          : _usernameCtrl.text.trim();
      await widget.mailEngine.testConnection(
        host: _imapHostCtrl.text.trim(),
        port: int.tryParse(_imapPortCtrl.text.trim()) ?? 993,
        useSsl: _imapSsl,
        username: user,
        secret: bundle.accessToken,
        isOAuth: true,
        providerId: _preset.id,
      );
      if (!mounted) return;

      Navigator.of(context).pop(
        AddAccountResult(
          name: _nameCtrl.text.trim().isEmpty
              ? '${_preset.shortLabel} — ${email.split('@').first}'
              : _nameCtrl.text.trim(),
          email: email,
          providerId: _preset.id,
          colorHex: _selectedColor,
          badgeLabel: _badgeLabelCtrl.text.trim(),
          authMethod: AuthMethod.oauth2,
          imapHost: _imapHostCtrl.text.trim(),
          imapPort: int.tryParse(_imapPortCtrl.text.trim()) ?? 993,
          imapUseSsl: _imapSsl,
          smtpHost: _smtpHostCtrl.text.trim(),
          smtpPort: int.tryParse(_smtpPortCtrl.text.trim()) ?? 465,
          smtpUseSsl: _smtpSsl,
          username: user,
          accessToken: bundle.accessToken,
          refreshToken: bundle.refreshToken,
          tokenExpiresAtMs: bundle.expiresAtMs,
          oauthClientId: clientId,
          oauthClientSecret: (customClientSecret ?? '').trim(),
          signature: _signatureCtrl.text.trim(),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorDetails = MailEngineService.explainError(
          e,
          providerId: _preset.id,
          isRu: widget.isRu,
        );
      });
    } finally {
      if (mounted) setState(() => _oauthInProgress = false);
    }
  }

  Future<void> _connectWithPassword({bool skipVerify = false}) async {
    final email = _emailCtrl.text.trim();
    final user = _usernameCtrl.text.trim().isEmpty
        ? email
        : _usernameCtrl.text.trim();
    final pass =
        MailEngineService.normalizeAppPassword(_passwordCtrl.text, _preset.id);

    if (pass.isEmpty) {
      setState(() {
        _errorDetails = MailErrorDetails(
          needsAppPassword: _preset.appPasswordUrl != null,
          message: widget.isRu
              ? 'Вставьте пароль для почтового приложения (нажмите кнопку шага 1 выше, чтобы создать его за 10 секунд).'
              : 'Paste your App Password (tap Step 1 above to create one in 10 seconds).',
        );
      });
      return;
    }

    if (!skipVerify) {
      setState(() {
        _connecting = true;
        _errorDetails = null;
      });
      try {
        await widget.mailEngine.testConnection(
          host: _imapHostCtrl.text.trim(),
          port: int.tryParse(_imapPortCtrl.text.trim()) ?? 993,
          useSsl: _imapSsl,
          username: user,
          secret: pass,
          isOAuth: false,
          providerId: _preset.id,
        );
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _connecting = false;
          _errorDetails = MailEngineService.explainError(
            e,
            providerId: _preset.id,
            isRu: widget.isRu,
          );
        });
        return;
      }
      if (!mounted) return;
      setState(() => _connecting = false);
    }

    Navigator.of(context).pop(
      AddAccountResult(
        name: _nameCtrl.text.trim().isEmpty
            ? '${_preset.shortLabel} — ${email.split('@').first}'
            : _nameCtrl.text.trim(),
        email: email,
        providerId: _preset.id,
        colorHex: _selectedColor,
        badgeLabel: _badgeLabelCtrl.text.trim(),
        authMethod: AuthMethod.password,
        imapHost: _imapHostCtrl.text.trim(),
        imapPort: int.tryParse(_imapPortCtrl.text.trim()) ?? 993,
        imapUseSsl: _imapSsl,
        smtpHost: _smtpHostCtrl.text.trim(),
        smtpPort: int.tryParse(_smtpPortCtrl.text.trim()) ?? 465,
        smtpUseSsl: _smtpSsl,
        username: user,
        plainPassword: pass,
        signature: _signatureCtrl.text.trim(),
      ),
    );
  }

  String _providerActionTitle(bool isRu) => switch (_preset.id) {
        'gmail' => isRu ? 'Войти через Google' : 'Sign in with Google',
        'yandex' => isRu ? 'Войти через Яндекс' : 'Sign in with Yandex',
        'outlook' => isRu ? 'Войти через Microsoft' : 'Sign in with Microsoft',
        'mailru' => isRu ? 'Войти через Mail.ru' : 'Sign in with Mail.ru',
        _ => isRu ? 'Войти через браузер' : 'Sign in via Browser',
      };

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final isRu = widget.isRu;
    final accent = parseAccountColor(_selectedColor);

    return Dialog(
      backgroundColor: pal.cardElevated,
      insetPadding: const EdgeInsets.all(14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: pal.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 720),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Clean minimal header
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: accent.withValues(alpha: 0.48)),
                    ),
                    child: Icon(
                      Icons.mail_rounded,
                      color: accent,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isRu ? 'Подключить почту' : 'Connect your email',
                          style: TextStyle(
                            color: pal.textTitle,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          _step == 0
                              ? (isRu
                                  ? 'Введите email — сервер определится сам'
                                  : 'Enter your email — settings are detected automatically')
                              : _emailCtrl.text.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: pal.textMeta,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, color: pal.textMeta),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: pal.hairline),

            // Body
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: _step == 0
                    ? _buildStepOneEmail(isRu, accent, pal)
                    : _buildStepTwoSignIn(isRu, accent, pal),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStepOneEmail(bool isRu, Color accent, MailPalette pal) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _emailCtrl,
          autofocus: true,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.done,
          onChanged: _onEmailChanged,
          onSubmitted: (_) => _goToStepTwo(),
          style: TextStyle(color: pal.textTitle, fontSize: 15),
          decoration: InputDecoration(
            labelText: isRu ? 'Ваш email' : 'Your email address',
            hintText: 'ivan@gmail.com / anna@yandex.ru',
            prefixIcon: Icon(
              Icons.alternate_email_rounded,
              size: 19,
              color: pal.accent,
            ),
          ),
        ),
        const SizedBox(height: 12),

        if (_providerDetected)
          FrostedPanel(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            borderColor: accent.withValues(alpha: 0.45),
            backgroundColor: accent.withValues(alpha: 0.10),
            child: Row(
              children: [
                Icon(Icons.check_circle_rounded, color: accent, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isRu
                        ? 'Определён провайдер: ${_preset.label}'
                        : 'Detected provider: ${_preset.label}',
                    style: TextStyle(
                      color: pal.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              for (final p in kProviderPresets.take(6))
                GlassFilterChip(
                  label: p.shortLabel,
                  active: _preset.id == p.id,
                  accent: parseAccountColor(p.colorHex),
                  onTap: () => _applyPreset(p, markDetected: false),
                ),
            ],
          ),

        if (_errorDetails != null) ...[
          const SizedBox(height: 12),
          Text(
            _errorDetails!.message,
            style: TextStyle(color: pal.rose, fontSize: 12.5),
          ),
        ],

        const SizedBox(height: 18),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _goToStepTwo,
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: accountBadgeForeground(accent),
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: Icon(
              _hasOneClickBrowserSignIn
                  ? Icons.open_in_browser_rounded
                  : Icons.arrow_forward_rounded,
              size: 18,
            ),
            label: Text(
              _hasOneClickBrowserSignIn
                  ? _providerActionTitle(isRu)
                  : (isRu ? 'Продолжить' : 'Continue'),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Icon(Icons.lock_outline_rounded, size: 14, color: pal.emerald),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                isRu
                    ? 'Данные хранятся локально в защищённом хранилище устройства (DPAPI / Keystore).'
                    : 'Credentials are stored encrypted locally (DPAPI / Android Keystore).',
                style: TextStyle(
                  color: pal.textMuted,
                  fontSize: 11.5,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildStepTwoSignIn(bool isRu, Color accent, MailPalette pal) {
    final showOAuthPrimary = _hasOneClickBrowserSignIn && !_usePasswordFallback;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Back + provider pill (responsive Wrap for narrow Android screens)
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            TextButton.icon(
              onPressed: _oauthInProgress || _connecting
                  ? null
                  : () {
                      _oauthCancelToken?.cancel();
                      setState(() {
                        _step = 0;
                        _errorDetails = null;
                      });
                    },
              icon: const Icon(Icons.arrow_back_rounded, size: 16),
              label: Text(isRu ? 'Назад' : 'Back'),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: accent.withValues(alpha: 0.45)),
              ),
              child: Text(
                _preset.shortLabel,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  color: accent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Mode A: 1-click Browser Sign-In
        if (showOAuthPrimary) ...[
          FrostedPanel(
            padding: const EdgeInsets.all(16),
            backgroundColor: pal.isDark ? null : pal.toolbarBg,
            borderColor: accent.withValues(alpha: 0.4),
            child: Column(
              children: [
                if (_oauthInProgress) ...[
                  const SizedBox(height: 6),
                  CircularProgressIndicator(color: accent),
                  const SizedBox(height: 14),
                  Text(
                    isRu
                        ? 'Подтвердите вход в открывшемся окне браузера…'
                        : 'Confirm sign-in in the browser window that just opened…',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: pal.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    isRu
                        ? 'После нажатия «Разрешить» MailWing подключится автоматически.'
                        : 'Once you tap Allow, MailWing connects automatically.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: pal.textMeta,
                      fontSize: 12.5,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextButton(
                    onPressed: () => _oauthCancelToken?.cancel(),
                    child: Text(
                      isRu ? 'Отменить ожидание' : 'Cancel',
                      style: TextStyle(color: pal.rose),
                    ),
                  ),
                ] else ...[
                  Text(
                    isRu
                        ? 'Нажмите кнопку ниже, чтобы войти через официальное окно ${_preset.shortLabel} без ввода пароля.'
                        : 'Tap below to sign in securely via the official ${_preset.shortLabel} browser screen.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: pal.textBody,
                      fontSize: 13,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: () => _runOneClickOAuthAndConnect(),
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: accountBadgeForeground(accent),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: const Icon(Icons.open_in_browser_rounded, size: 19),
                      label: Text(
                        _providerActionTitle(isRu),
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: TextButton(
              onPressed: () => setState(() => _usePasswordFallback = true),
              child: Text(
                isRu
                    ? 'Или войти по паролю приложения'
                    : 'Or sign in with an App Password',
                style: TextStyle(color: pal.textMeta, fontSize: 12),
              ),
            ),
          ),
        ] else ...[
          // Mode B: Simple 2-step personal password guide (ZERO developer consoles!)
          if (_preset.appPasswordUrl != null) ...[
            FrostedPanel(
              padding: const EdgeInsets.all(14),
              backgroundColor: pal.isDark ? null : pal.toolbarBg,
              borderColor: accent.withValues(alpha: 0.35),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isRu
                        ? 'Быстрый вход за 2 шага (без сложных настроек)'
                        : 'Quick 2-step sign-in',
                    style: TextStyle(
                      color: pal.textTitle,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    isRu
                        ? '1. Откройте личную страницу ${_preset.shortLabel} и нажмите «Создать пароль» (обычный пароль от аккаунта почтовые серверы не принимают).'
                        : '1. Open your ${_preset.shortLabel} security page and create a 1-time app password (mail servers block regular account passwords).',
                    style: TextStyle(
                      color: pal.textBody,
                      fontSize: 12.5,
                      height: 1.42,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: GlassPillButton(
                      icon: Icons.vpn_key_rounded,
                      label: isRu
                          ? 'Открыть пароли ${_preset.shortLabel} ↗'
                          : 'Open ${_preset.shortLabel} App Passwords ↗',
                      accent: pal.amber,
                      filled: true,
                      compact: true,
                      onTap: () => PlatformBridge.openExternalUrl(
                        _preset.appPasswordUrl!,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],

          TextField(
            controller: _passwordCtrl,
            obscureText: _obscurePassword,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _connectWithPassword(),
            style: TextStyle(color: pal.textPrimary),
            decoration: InputDecoration(
              labelText: _preset.appPasswordUrl != null
                  ? (isRu
                      ? '2. Вставьте полученный пароль приложения'
                      : '2. Paste your App Password')
                  : (isRu ? 'Пароль от почты' : 'Mailbox password'),
              hintText: _preset.id == 'gmail'
                  ? 'xxxx xxxx xxxx xxxx'
                  : '••••••••••••',
              prefixIcon: Icon(
                Icons.lock_outline_rounded,
                size: 18,
                color: pal.textMeta,
              ),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: isRu ? 'Вставить из буфера' : 'Paste',
                    icon: Icon(
                      Icons.content_paste_rounded,
                      size: 18,
                      color: pal.accent,
                    ),
                    onPressed: _pastePasswordFromClipboard,
                  ),
                  IconButton(
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: 18,
                      color: pal.textMeta,
                    ),
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _connecting ? null : () => _connectWithPassword(),
              style: FilledButton.styleFrom(
                backgroundColor: accent,
                foregroundColor: accountBadgeForeground(accent),
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: _connecting
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: accountBadgeForeground(accent),
                      ),
                    )
                  : const Icon(Icons.check_circle_outline_rounded, size: 18),
              label: Text(
                _connecting
                    ? (isRu ? 'Подключаем почту…' : 'Connecting…')
                    : (isRu ? 'Войти и подключить почту' : 'Sign in & Connect'),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
              ),
            ),
          ),
          if (_hasOneClickBrowserSignIn) ...[
            const SizedBox(height: 6),
            Center(
              child: TextButton(
                onPressed: () => setState(() => _usePasswordFallback = false),
                child: Text(
                  '← ${_providerActionTitle(isRu)}',
                  style: TextStyle(color: pal.accent, fontSize: 12),
                ),
              ),
            ),
          ],
        ],

        if (_errorDetails != null) ...[
          const SizedBox(height: 12),
          FrostedPanel(
            padding: const EdgeInsets.all(12),
            borderColor: pal.rose.withValues(alpha: 0.55),
            backgroundColor: pal.rose.withValues(alpha: 0.12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      color: pal.rose,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _errorDetails!.message,
                            style: TextStyle(
                              color: pal.textPrimary,
                              fontSize: 12.5,
                              height: 1.4,
                            ),
                          ),
                          if (_errorDetails!.rawDetail != null &&
                              _errorDetails!.rawDetail!.isNotEmpty) ...[
                            const SizedBox(height: 5),
                            SelectableText(
                              _errorDetails!.rawDetail!,
                              style: TextStyle(
                                color: pal.textMuted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                if (_errorDetails!.needsAppPassword &&
                    _preset.appPasswordUrl != null) ...[
                  const SizedBox(height: 8),
                  GlassPillButton(
                    icon: Icons.vpn_key_rounded,
                    label: isRu
                        ? 'Открыть пароли ${_preset.shortLabel} ↗'
                        : 'Open ${_preset.shortLabel} App Passwords ↗',
                    accent: pal.amber,
                    filled: true,
                    compact: true,
                    onTap: () => PlatformBridge.openExternalUrl(
                      _preset.appPasswordUrl!,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],

        const SizedBox(height: 14),
        // Collapsed Advanced / Developer settings (hidden by default!)
        InkWell(
          onTap: () => setState(() => _showAdvanced = !_showAdvanced),
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
            child: Row(
              children: [
                Icon(
                  _showAdvanced
                      ? Icons.expand_less_rounded
                      : Icons.tune_rounded,
                  size: 16,
                  color: pal.textMuted,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    isRu
                        ? 'Дополнительные настройки (IMAP/SMTP, цвет, свой OAuth2)'
                        : 'Advanced settings (IMAP/SMTP, color, custom OAuth2)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: pal.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),

        if (_showAdvanced) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _nameCtrl,
                  style: TextStyle(color: pal.textPrimary),
                  decoration: InputDecoration(
                    labelText: isRu ? 'Название ящика' : 'Mailbox display name',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _badgeLabelCtrl,
                  maxLength: 3,
                  textCapitalization: TextCapitalization.characters,
                  style: TextStyle(color: pal.textPrimary),
                  decoration: InputDecoration(
                    counterText: '',
                    labelText: isRu ? 'Буквы в кружке' : 'Circle letters',
                    hintText: isRu ? 'Я, G, Д…' : 'G, W…',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 7,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                isRu ? 'Цвет метки:' : 'Badge color:',
                style: TextStyle(
                  color: pal.textMeta,
                  fontSize: 12.5,
                ),
              ),
              for (final hex in kAccountColorPalette)
                GestureDetector(
                  onTap: () => setState(() => _selectedColor = hex),
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: parseAccountColor(hex),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _selectedColor == hex
                            ? (pal.isDark ? Colors.white : pal.textTitle)
                            : Colors.transparent,
                        width: 2.2,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _imapHostCtrl,
                  style: TextStyle(color: pal.textPrimary),
                  decoration: const InputDecoration(labelText: 'IMAP Host'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _imapPortCtrl,
                  keyboardType: TextInputType.number,
                  style: TextStyle(color: pal.textPrimary),
                  decoration: const InputDecoration(labelText: 'Port'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _smtpHostCtrl,
                  style: TextStyle(color: pal.textPrimary),
                  decoration: const InputDecoration(labelText: 'SMTP Host'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _smtpPortCtrl,
                  keyboardType: TextInputType.number,
                  style: TextStyle(color: pal.textPrimary),
                  decoration: const InputDecoration(labelText: 'Port'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _usernameCtrl,
            style: TextStyle(color: pal.textPrimary),
            decoration: InputDecoration(
              labelText: isRu
                  ? 'Логин IMAP (если отличается от email)'
                  : 'IMAP Username (leave empty to use email)',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _signatureCtrl,
            maxLines: 2,
            style: TextStyle(color: pal.textPrimary),
            decoration: InputDecoration(
              labelText: isRu ? 'Подпись писем' : 'Email signature',
            ),
          ),
          if (_preset.supportsOAuth2) ...[
            const SizedBox(height: 12),
            Text(
              isRu
                  ? 'Свой OAuth2 Client ID (для разработчиков)'
                  : 'Custom OAuth2 Client ID (developers only)',
              style: TextStyle(
                color: pal.textMeta,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _oauthClientIdCtrl,
              style: TextStyle(color: pal.textPrimary),
              decoration: const InputDecoration(
                labelText: 'OAuth2 Client ID',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _oauthClientSecretCtrl,
              obscureText: true,
              style: TextStyle(color: pal.textPrimary),
              decoration: const InputDecoration(
                labelText: 'Client Secret (optional)',
              ),
            ),
            const SizedBox(height: 8),
            GlassPillButton(
              icon: Icons.open_in_browser_rounded,
              label: _providerActionTitle(isRu),
              accent: pal.accent,
              compact: true,
              onTap: _oauthInProgress
                  ? null
                  : () => _runOneClickOAuthAndConnect(
                        customClientId: _oauthClientIdCtrl.text.trim(),
                        customClientSecret: _oauthClientSecretCtrl.text.trim(),
                      ),
            ),
          ],
        ],
      ],
    );
  }
}
