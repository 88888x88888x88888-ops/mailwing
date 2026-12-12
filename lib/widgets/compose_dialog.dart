import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../l10n/app_strings.dart';
import '../models/mail_models.dart';
import '../services/ai_assistant_service.dart';
import '../services/platform_bridge.dart';
import '../theme/app_theme.dart';
import 'glass_widgets.dart';

class ComposeDialog extends StatefulWidget {
  final bool isRu;
  final List<MailAccount> accounts;
  final String? initialAccountId;
  final String? initialTo;
  final String? initialSubject;
  final String? initialBody;
  final String? inReplyTo;
  final String? threadId;
  final Future<AiComposeActionResult> Function(String text, String action)
      onAiTransform;

  const ComposeDialog({
    super.key,
    required this.isRu,
    required this.accounts,
    this.initialAccountId,
    this.initialTo,
    this.initialSubject,
    this.initialBody,
    this.inReplyTo,
    this.threadId,
    required this.onAiTransform,
  });

  @override
  State<ComposeDialog> createState() => _ComposeDialogState();
}

class _ComposeDialogState extends State<ComposeDialog> {
  static const _uuid = Uuid();
  late String _accountId;
  late final TextEditingController _toCtrl;
  final _ccCtrl = TextEditingController();
  final _bccCtrl = TextEditingController();
  late final TextEditingController _subjectCtrl;
  late final TextEditingController _bodyCtrl;

  bool _showCcBcc = false;
  bool _aiBusy = false;
  String? _aiBadge;
  final List<MailAttachment> _attachments = [];

  @override
  void initState() {
    super.initState();
    _accountId = widget.initialAccountId ??
        (widget.accounts.isNotEmpty ? widget.accounts.first.id : '');
    _toCtrl = TextEditingController(text: widget.initialTo ?? '');
    _subjectCtrl = TextEditingController(text: widget.initialSubject ?? '');
    final acc = _currentAccount;
    final defaultBody = widget.initialBody ??
        (acc != null && acc.signature.isNotEmpty ? '\n\n${acc.signature}' : '');
    _bodyCtrl = TextEditingController(text: defaultBody);
  }

  MailAccount? get _currentAccount {
    for (final a in widget.accounts) {
      if (a.id == _accountId) return a;
    }
    return widget.accounts.isNotEmpty ? widget.accounts.first : null;
  }

  @override
  void dispose() {
    _toCtrl.dispose();
    _ccCtrl.dispose();
    _bccCtrl.dispose();
    _subjectCtrl.dispose();
    _bodyCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickAttachment() async {
    final path = await PlatformBridge.pickAttachmentPath();
    if (path == null) return;
    final f = File(path);
    if (!await f.exists()) return;
    final size = await f.length();
    if (!mounted) return;
    setState(() {
      _attachments.add(
        MailAttachment(
          id: _uuid.v4(),
          filename: p.basename(path),
          mimeType: _guessMime(path),
          sizeBytes: size,
          localPath: path,
        ),
      );
    });
  }

  String _guessMime(String path) {
    final ext = p.extension(path).toLowerCase();
    return switch (ext) {
      '.pdf' => 'application/pdf',
      '.png' => 'image/png',
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.txt' => 'text/plain',
      '.zip' => 'application/zip',
      '.docx' =>
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      '.xlsx' =>
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      _ => 'application/octet-stream',
    };
  }

  Future<void> _runAi(String action) async {
    if (_bodyCtrl.text.trim().isEmpty) return;
    setState(() => _aiBusy = true);
    try {
      final res = await widget.onAiTransform(_bodyCtrl.text, action);
      if (!mounted) return;
      if (res.text.isNotEmpty) {
        _bodyCtrl.text = res.text;
        setState(() => _aiBadge = res.poweredBy);
      }
    } finally {
      if (mounted) setState(() => _aiBusy = false);
    }
  }

  List<String> _parseEmails(String raw) => raw
      .split(RegExp(r'[,;\s]+'))
      .map((e) => e.trim())
      .where((e) => e.contains('@'))
      .toList();

  void _send() {
    final to = _parseEmails(_toCtrl.text);
    if (to.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.isRu
                ? 'Укажите хотя бы одного получателя.'
                : 'Please enter at least one recipient email.',
          ),
        ),
      );
      return;
    }
    Navigator.of(context).pop(
      ComposeDraft(
        accountId: _accountId,
        to: to,
        cc: _parseEmails(_ccCtrl.text),
        bcc: _parseEmails(_bccCtrl.text),
        subject: _subjectCtrl.text.trim().isEmpty
            ? (widget.isRu ? '(Без темы)' : '(No Subject)')
            : _subjectCtrl.text.trim(),
        bodyText: _bodyCtrl.text,
        inReplyTo: widget.inReplyTo,
        threadId: widget.threadId,
        attachments: List<MailAttachment>.from(_attachments),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final s = AppStrings(widget.isRu);
    final isRu = widget.isRu;

    return Dialog(
      backgroundColor: pal.cardElevated,
      insetPadding: const EdgeInsets.all(14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: pal.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 720),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 12),
              child: Row(
                children: [
                  Icon(
                    Icons.edit_note_rounded,
                    color: pal.accent,
                    size: 22,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    isRu ? 'Новое письмо' : 'New Message',
                    style: TextStyle(
                      color: pal.textTitle,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  if (_aiBadge != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: pal.violet.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'AI · $_aiBadge',
                          style: TextStyle(
                            color: pal.violet,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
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

            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // From account dropdown
                    DropdownButtonFormField<String>(
                      initialValue: widget.accounts.any((a) => a.id == _accountId)
                          ? _accountId
                          : null,
                      isExpanded: true,
                      dropdownColor: pal.cardElevated,
                      decoration: InputDecoration(
                        labelText: isRu ? 'От кого' : 'From',
                      ),
                      items: widget.accounts
                          .map(
                            (a) => DropdownMenuItem(
                              value: a.id,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 9,
                                    height: 9,
                                    decoration: BoxDecoration(
                                      color: parseAccountColor(a.colorHex),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      '${a.name} (${a.email})',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: pal.textPrimary,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (val) {
                        if (val != null) setState(() => _accountId = val);
                      },
                    ),
                    const SizedBox(height: 10),

                    // To + CC/BCC toggle
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _toCtrl,
                            style: TextStyle(color: pal.textPrimary),
                            decoration: InputDecoration(
                              labelText: isRu ? 'Кому' : 'To',
                              hintText: 'recipient@domain.com',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () =>
                              setState(() => _showCcBcc = !_showCcBcc),
                          child: Text(
                            'CC/BCC',
                            style: TextStyle(
                              color: pal.textMeta,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_showCcBcc) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _ccCtrl,
                              style: TextStyle(color: pal.textPrimary),
                              decoration: InputDecoration(
                                labelText: isRu ? 'Копия (CC)' : 'CC',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: _bccCtrl,
                              style: TextStyle(color: pal.textPrimary),
                              decoration: InputDecoration(
                                labelText: isRu ? 'Скрытая (BCC)' : 'BCC',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 10),

                    TextField(
                      controller: _subjectCtrl,
                      style: TextStyle(color: pal.textPrimary),
                      decoration: InputDecoration(
                        labelText: isRu ? 'Тема письма' : 'Subject',
                      ),
                    ),
                    const SizedBox(height: 12),

                    // AI Compose Assist Strip
                    Wrap(
                      spacing: 7,
                      runSpacing: 7,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Icon(
                          Icons.auto_awesome_rounded,
                          size: 16,
                          color: pal.violet,
                        ),
                        GlassPillButton(
                          label: s.aiPolish,
                          accent: pal.violet,
                          compact: true,
                          onTap: _aiBusy ? null : () => _runAi('polish'),
                        ),
                        GlassPillButton(
                          label: s.aiShorten,
                          accent: pal.accent,
                          compact: true,
                          onTap: _aiBusy ? null : () => _runAi('shorten'),
                        ),
                        GlassPillButton(
                          label: s.aiTranslate,
                          accent: pal.emerald,
                          compact: true,
                          onTap: _aiBusy ? null : () => _runAi('translate'),
                        ),
                        if (_aiBusy)
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: pal.violet,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    TextField(
                      controller: _bodyCtrl,
                      minLines: 8,
                      maxLines: 14,
                      style: TextStyle(
                        color: pal.textPrimary,
                        height: 1.48,
                        fontSize: 13.5,
                      ),
                      decoration: InputDecoration(
                        hintText: isRu
                            ? 'Напишите письмо или улучшите черновик через ИИ выше…'
                            : 'Write your message or polish it with AI above…',
                        alignLabelWithHint: true,
                      ),
                    ),

                    if (_attachments.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final att in _attachments)
                            Chip(
                              backgroundColor: pal.chipBg,
                              side: BorderSide(color: pal.border),
                              label: Text(
                                '${att.filename} (${(att.sizeBytes / 1024).ceil()} KB)',
                                style: TextStyle(
                                  color: pal.textBody,
                                  fontSize: 12,
                                ),
                              ),
                              deleteIcon: Icon(
                                Icons.close_rounded,
                                size: 15,
                                color: pal.textMeta,
                              ),
                              onDeleted: () => setState(
                                () => _attachments
                                    .removeWhere((x) => x.id == att.id),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),

            Divider(height: 1, color: pal.hairline),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  GlassPillButton(
                    icon: Icons.attach_file_rounded,
                    label: isRu ? 'Файл' : 'Attach',
                    onTap: _pickAttachment,
                  ),
                  const Spacer(),
                  GlassPillButton(
                    label: s.cancel,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 8),
                  GlassPillButton(
                    icon: Icons.send_rounded,
                    label: s.send,
                    filled: true,
                    accent: pal.accent,
                    onTap: _send,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
