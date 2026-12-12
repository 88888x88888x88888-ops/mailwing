import 'dart:io';

import 'package:flutter/material.dart';

import '../models/mail_models.dart';
import '../services/platform_bridge.dart';
import '../theme/app_theme.dart';
import '../widgets/glass_widgets.dart';

class AttachmentsScreen extends StatefulWidget {
  final bool isRu;
  final List<MailMessage> messages;
  final List<MailAccount> accounts;
  final void Function(String messageId) onOpenMessage;

  const AttachmentsScreen({
    super.key,
    required this.isRu,
    required this.messages,
    required this.accounts,
    required this.onOpenMessage,
  });

  @override
  State<AttachmentsScreen> createState() => _AttachmentsScreenState();
}

class _AttachmentsScreenState extends State<AttachmentsScreen> {
  String _query = '';
  String _filter = 'all';

  bool _matchesFilter(MailAttachment att) {
    final name = att.filename.toLowerCase();
    final mime = att.mimeType.toLowerCase();
    return switch (_filter) {
      'pdf' => name.endsWith('.pdf') || mime.contains('pdf'),
      'images' => mime.startsWith('image/') ||
          name.endsWith('.png') ||
          name.endsWith('.jpg') ||
          name.endsWith('.jpeg') ||
          name.endsWith('.webp'),
      'docs' => name.endsWith('.doc') ||
          name.endsWith('.docx') ||
          name.endsWith('.xls') ||
          name.endsWith('.xlsx') ||
          name.endsWith('.txt'),
      _ => true,
    };
  }

  Future<void> _save(MailAttachment att) async {
    final file = await PlatformBridge.resolveAttachmentFile(att.localPath);
    if (file == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.isRu
                  ? 'Демо-файл «${att.filename}» — реальные вложения появятся после синхронизации IMAP.'
                  : 'Demo file "${att.filename}" — real attachments are saved during IMAP sync.',
            ),
          ),
        );
      }
      return;
    }
    if (Platform.isWindows) {
      final dest = await PlatformBridge.saveAttachmentPath(att.filename);
      if (dest != null) {
        await file.copy(dest);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${att.filename} → $dest')),
          );
        }
      }
    } else if (Platform.isAndroid) {
      final saved = await PlatformBridge.saveAttachmentPath(
        att.filename,
        sourcePath: file.path,
        mimeType: att.mimeType,
      );
      if (saved != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.isRu
                  ? 'Файл «${att.filename}» сохранён.'
                  : 'Saved "${att.filename}".',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final isRu = widget.isRu;
    final items = <(MailMessage, MailAttachment)>[];
    final q = _query.trim().toLowerCase();

    for (final m in widget.messages) {
      for (final a in m.attachments) {
        if (!_matchesFilter(a)) continue;
        if (q.isNotEmpty &&
            !a.filename.toLowerCase().contains(q) &&
            !m.subject.toLowerCase().contains(q) &&
            !m.fromName.toLowerCase().contains(q)) {
          continue;
        }
        items.add((m, a));
      }
    }

    return Container(
      color: pal.readingPaneBg,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isRu ? 'ВСЕ ВЛОЖЕНИЯ' : 'GLOBAL ATTACHMENTS',
            style: TextStyle(
              color: pal.textMeta,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.0,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            isRu
                ? 'Файлы из всех подключённых ящиков (${items.length})'
                : 'Files across all mailboxes (${items.length})',
            style: TextStyle(
              color: pal.textTitle,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            onChanged: (v) => setState(() => _query = v),
            style: TextStyle(color: pal.textPrimary, fontSize: 13),
            decoration: InputDecoration(
              hintText: isRu
                  ? 'Поиск по имени файла, отправителю или теме…'
                  : 'Search filename, sender, or subject…',
              prefixIcon: Icon(
                Icons.search_rounded,
                size: 18,
                color: pal.textMeta,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              GlassFilterChip(
                label: isRu ? 'Все' : 'All',
                active: _filter == 'all',
                onTap: () => setState(() => _filter = 'all'),
              ),
              GlassFilterChip(
                label: 'PDF',
                active: _filter == 'pdf',
                accent: pal.rose,
                onTap: () => setState(() => _filter = 'pdf'),
              ),
              GlassFilterChip(
                label: isRu ? 'Документы' : 'Docs',
                active: _filter == 'docs',
                accent: pal.accent,
                onTap: () => setState(() => _filter = 'docs'),
              ),
              GlassFilterChip(
                label: isRu ? 'Изображения' : 'Images',
                active: _filter == 'images',
                accent: pal.emerald,
                onTap: () => setState(() => _filter = 'images'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Text(
                      isRu ? 'Вложений не найдено' : 'No attachments found',
                      style: TextStyle(color: pal.textMeta),
                    ),
                  )
                : ListView.separated(
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, idx) {
                      final (msg, att) = items[idx];
                      final acc = widget.accounts
                          .where((a) => a.id == msg.accountId)
                          .firstOrNull;
                      final col =
                          parseAccountColor(acc?.colorHex ?? '#38BDF8');
                      return FrostedPanel(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 11,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                color: col.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                Icons.description_outlined,
                                color: col,
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    att.filename,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: pal.textPrimary,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                  Text(
                                    '${msg.fromName} · ${msg.subject} · ${(att.sizeBytes / 1024).ceil()} KB',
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
                            const SizedBox(width: 8),
                            GlassPillButton(
                              label: isRu ? 'Письмо' : 'Open',
                              compact: true,
                              onTap: () => widget.onOpenMessage(msg.id),
                            ),
                            const SizedBox(width: 6),
                            IconButton(
                              onPressed: () => _save(att),
                              icon: Icon(
                                Icons.download_rounded,
                                color: pal.accent,
                                size: 20,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
