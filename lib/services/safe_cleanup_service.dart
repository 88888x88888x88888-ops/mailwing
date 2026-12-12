import 'dart:convert';

import '../models/mail_models.dart';

enum CleanupWave {
  allSafe,
  newsletters,
  alerts,
  unreadOnly,
  large,
}

enum CleanupAgeFilter {
  any,
  days30,
  months6,
  year1,
  years2,
}

enum CleanupSortMode {
  byCount,
  bySize,
  byOldest,
}

enum CleanupSafetyLevel {
  high,
  medium,
}

enum CleanupShieldReason {
  personalContact,
  repliedThread,
  manualWhitelist,
  starred,
  userLabeled,
  financeOrDocs,
}

/// Extracts and normalizes an email address from raw headers such as
/// `"Alice Example <Alice@Example.COM>"` or bare `"alice@example.com"`.
/// Returns an empty string if no `@` address can be extracted.
String extractNormalizedEmail(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final angleMatch = RegExp(r'<([^<>@\s]+@[^<>@\s]+)>').firstMatch(trimmed);
  final candidate =
      (angleMatch?.group(1) ?? trimmed).trim().toLowerCase();
  final simpleMatch =
      RegExp(r'([a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z0-9.\-]+|[a-z0-9._%+\-]+@[^\s<>,;]+)')
          .firstMatch(candidate);
  if (simpleMatch != null) {
    return simpleMatch.group(1)!.toLowerCase();
  }
  return candidate.contains('@') && !candidate.contains(' ') ? candidate : '';
}

/// Estimates total stored payload size for [m] in bytes.
int estimateMessageSizeBytes(MailMessage m) {
  var total = 0;
  for (final att in m.attachments) {
    if (att.sizeBytes > 0) {
      total += att.sizeBytes;
    }
  }
  if (m.bodyHtml.isNotEmpty) {
    total += utf8.encode(m.bodyHtml).length;
  }
  if (m.bodyText.isNotEmpty) {
    total += utf8.encode(m.bodyText).length;
  }
  return total;
}

/// Formats byte count cleanly for Russian or English UI.
String formatBytes(int bytes, {required bool isRu}) {
  final safeBytes = bytes < 0 ? 0 : bytes;
  if (safeBytes < 1024) {
    return '$safeBytes ${isRu ? 'Б' : 'B'}';
  }
  final kb = safeBytes / 1024.0;
  if (kb < 1024) {
    return '${kb.round()} ${isRu ? 'КБ' : 'KB'}';
  }
  final mb = kb / 1024.0;
  if (mb < 1024) {
    final text = mb >= 10 ? mb.toStringAsFixed(0) : mb.toStringAsFixed(1);
    return '$text ${isRu ? 'МБ' : 'MB'}';
  }
  final gb = mb / 1024.0;
  return '${gb.toStringAsFixed(2)} ${isRu ? 'ГБ' : 'GB'}';
}

class SafeCleanupOptions {
  final String? accountId;
  final CleanupWave wave;
  final CleanupAgeFilter ageFilter;
  final CleanupSortMode sortMode;
  final String searchQuery;
  final bool protectStarred;
  final bool protectLabeled;
  final bool protectFinanceAndDocs;
  final bool includeArchive;

  const SafeCleanupOptions({
    this.accountId,
    this.wave = CleanupWave.allSafe,
    this.ageFilter = CleanupAgeFilter.any,
    this.sortMode = CleanupSortMode.byCount,
    this.searchQuery = '',
    this.protectStarred = true,
    this.protectLabeled = true,
    this.protectFinanceAndDocs = true,
    this.includeArchive = true,
  });

  SafeCleanupOptions copyWith({
    String? accountId,
    bool clearAccountId = false,
    CleanupWave? wave,
    CleanupAgeFilter? ageFilter,
    CleanupSortMode? sortMode,
    String? searchQuery,
    bool? protectStarred,
    bool? protectLabeled,
    bool? protectFinanceAndDocs,
    bool? includeArchive,
  }) {
    return SafeCleanupOptions(
      accountId: clearAccountId ? null : (accountId ?? this.accountId),
      wave: wave ?? this.wave,
      ageFilter: ageFilter ?? this.ageFilter,
      sortMode: sortMode ?? this.sortMode,
      searchQuery: searchQuery ?? this.searchQuery,
      protectStarred: protectStarred ?? this.protectStarred,
      protectLabeled: protectLabeled ?? this.protectLabeled,
      protectFinanceAndDocs:
          protectFinanceAndDocs ?? this.protectFinanceAndDocs,
      includeArchive: includeArchive ?? this.includeArchive,
    );
  }
}

class CleanupSenderGroup {
  final String senderEmail;
  final String displayName;
  final String domain;
  final List<String> accountIds;
  final List<MailMessage> messages;
  final int totalCount;
  final int unreadCount;
  final int totalSizeBytes;
  final int oldestAtMs;
  final int newestAtMs;
  final bool hasUnsubscribe;
  final bool isNoreply;
  final CleanupSafetyLevel safetyLevel;

  const CleanupSenderGroup({
    required this.senderEmail,
    required this.displayName,
    required this.domain,
    required this.accountIds,
    required this.messages,
    required this.totalCount,
    required this.unreadCount,
    required this.totalSizeBytes,
    required this.oldestAtMs,
    required this.newestAtMs,
    required this.hasUnsubscribe,
    required this.isNoreply,
    required this.safetyLevel,
  });

  List<String> get messageIds =>
      messages.map((m) => m.id).toList(growable: false);
}

class SafeCleanupReport {
  final int scannedCount;
  final int protectedCount;
  final int protectedPersonalCount;
  final int protectedStarredCount;
  final int protectedLabeledCount;
  final int protectedFinanceDocsCount;
  final int protectedManualCount;
  final int protectedContactsCount;
  final int candidateCount;
  final int candidateSizeBytes;
  final List<CleanupSenderGroup> groups;

  const SafeCleanupReport({
    required this.scannedCount,
    required this.protectedCount,
    required this.protectedPersonalCount,
    required this.protectedStarredCount,
    required this.protectedLabeledCount,
    required this.protectedFinanceDocsCount,
    required this.protectedManualCount,
    required this.protectedContactsCount,
    required this.candidateCount,
    required this.candidateSizeBytes,
    required this.groups,
  });
}

/// Pure, immutable analyzer that shields personal/important mail before
/// grouping safe bulk-cleanup candidates by sender.
class SafeCleanupService {
  static final RegExp _docExtRe = RegExp(
    r'\.(pdf|docx?|xlsx?|rtf|odt|sig|p7s)$',
    caseSensitive: false,
  );

  static final RegExp _financeOrDocsRe = RegExp(
    r'(чек|квитанц|договор|сч[её]т\b|оплат|налог|паспорт|билет|бронь|выписк|гаранти|полис|госуслуг|заказ\s*№|receipt|invoice|contract|statement|tax\b|passport|ticket|booking|warranty|policy|order\s*#|order confirmation|payment confirmation)',
    caseSensitive: false,
  );

  static final RegExp _newsletterLocalRe = RegExp(
    r'(newsletter|promo|digest|marketing|sale|offers|subscribe|mailing|news|deals)',
    caseSensitive: false,
  );

  static final RegExp _noreplyLocalRe = RegExp(
    r'(no-?reply|donotreply|mailer-daemon|notification|notify|alerts?|robot|bot|system|daemon|monitoring|surveillance|auto)',
    caseSensitive: false,
  );

  static bool _isFinanceOrDocument(MailMessage m) {
    if (m.aiAnalysis?.category == SmartCategory.finance) return true;
    for (final att in m.attachments) {
      if (_docExtRe.hasMatch(att.filename.trim())) return true;
    }
    if (_financeOrDocsRe.hasMatch(m.subject) ||
        _financeOrDocsRe.hasMatch(m.snippet)) {
      return true;
    }
    return false;
  }

  static bool _isNewsletter(MailMessage m, String senderEmail) {
    if ((m.listUnsubscribe ?? '').trim().isNotEmpty) return true;
    if (m.aiAnalysis?.category == SmartCategory.newsletters) return true;
    final atIdx = senderEmail.indexOf('@');
    final local = atIdx > 0 ? senderEmail.substring(0, atIdx) : senderEmail;
    return _newsletterLocalRe.hasMatch(local);
  }

  static bool _isNoreplyOrAlert(MailMessage m, String senderEmail) {
    final atIdx = senderEmail.indexOf('@');
    final local = atIdx > 0 ? senderEmail.substring(0, atIdx) : senderEmail;
    if (_noreplyLocalRe.hasMatch(local)) return true;
    return m.aiAnalysis?.category == SmartCategory.updates;
  }

  static int? _ageCutoffMs(CleanupAgeFilter filter, DateTime now) {
    final days = switch (filter) {
      CleanupAgeFilter.any => null,
      CleanupAgeFilter.days30 => 30,
      CleanupAgeFilter.months6 => 180,
      CleanupAgeFilter.year1 => 365,
      CleanupAgeFilter.years2 => 730,
    };
    if (days == null) return null;
    return now.subtract(Duration(days: days)).millisecondsSinceEpoch;
  }

  static SafeCleanupReport analyze({
    required List<MailMessage> messages,
    required List<MailAccount> accounts,
    required List<String> manualProtectedSenders,
    required SafeCleanupOptions options,
    DateTime? now,
  }) {
    final currentTime = now ?? DateTime.now();
    final cutoffMs = _ageCutoffMs(options.ageFilter, currentTime);

    final ownEmails = <String>{};
    for (final acc in accounts) {
      final email = extractNormalizedEmail(acc.email);
      if (email.isNotEmpty) ownEmails.add(email);
      final userEmail = extractNormalizedEmail(acc.username);
      if (userEmail.isNotEmpty) ownEmails.add(userEmail);
    }

    final sentContacts = <String>{};
    final repliedThreadIds = <String>{};
    for (final m in messages) {
      final sender = extractNormalizedEmail(m.fromEmail);
      final isOutgoing = m.folder == MailFolder.sent ||
          (sender.isNotEmpty && ownEmails.contains(sender));
      if (!isOutgoing) continue;

      if (m.threadId.trim().isNotEmpty) {
        repliedThreadIds.add(m.threadId.trim());
      }
      for (final rawRecipient in <String>[...m.to, ...m.cc, ...m.bcc]) {
        final recipient = extractNormalizedEmail(rawRecipient);
        if (recipient.isNotEmpty && !ownEmails.contains(recipient)) {
          sentContacts.add(recipient);
        }
      }
    }

    final manualProtectedSet = manualProtectedSenders
        .map(extractNormalizedEmail)
        .where((e) => e.isNotEmpty)
        .toSet();

    final query = options.searchQuery.trim().toLowerCase();

    var scannedCount = 0;
    var protectedCount = 0;
    var protectedPersonalCount = 0;
    var protectedStarredCount = 0;
    var protectedLabeledCount = 0;
    var protectedFinanceDocsCount = 0;
    var protectedManualCount = 0;

    final buckets = <String, List<MailMessage>>{};
    final bucketSizes = <String, int>{};

    for (final m in messages) {
      if (options.accountId != null && m.accountId != options.accountId) {
        continue;
      }
      if (m.folder == MailFolder.sent ||
          m.folder == MailFolder.drafts ||
          m.folder == MailFolder.trash ||
          m.folder == MailFolder.spam) {
        continue;
      }
      if (!options.includeArchive && m.folder == MailFolder.archive) {
        continue;
      }

      scannedCount++;

      final sender = extractNormalizedEmail(m.fromEmail);

      // Evaluate White Shield protection.
      CleanupShieldReason? shieldReason;
      if (sender.isNotEmpty && manualProtectedSet.contains(sender)) {
        shieldReason = CleanupShieldReason.manualWhitelist;
      } else if (sender.isNotEmpty &&
          (sentContacts.contains(sender) || ownEmails.contains(sender))) {
        shieldReason = CleanupShieldReason.personalContact;
      } else if (m.threadId.trim().isNotEmpty &&
          repliedThreadIds.contains(m.threadId.trim())) {
        shieldReason = CleanupShieldReason.repliedThread;
      } else if (options.protectStarred && m.isStarred) {
        shieldReason = CleanupShieldReason.starred;
      } else if (options.protectLabeled &&
          (m.serverLabels.isNotEmpty || m.folder == MailFolder.custom)) {
        shieldReason = CleanupShieldReason.userLabeled;
      } else if (options.protectFinanceAndDocs && _isFinanceOrDocument(m)) {
        shieldReason = CleanupShieldReason.financeOrDocs;
      }

      if (shieldReason != null) {
        protectedCount++;
        switch (shieldReason) {
          case CleanupShieldReason.manualWhitelist:
            protectedManualCount++;
          case CleanupShieldReason.personalContact:
          case CleanupShieldReason.repliedThread:
            protectedPersonalCount++;
          case CleanupShieldReason.starred:
            protectedStarredCount++;
          case CleanupShieldReason.userLabeled:
            protectedLabeledCount++;
          case CleanupShieldReason.financeOrDocs:
            protectedFinanceDocsCount++;
        }
        continue;
      }

      if (cutoffMs != null && m.receivedAtMs > cutoffMs) {
        continue;
      }

      final msgSize = estimateMessageSizeBytes(m);

      final matchesWave = switch (options.wave) {
        CleanupWave.allSafe => true,
        CleanupWave.newsletters => _isNewsletter(m, sender),
        CleanupWave.alerts => _isNoreplyOrAlert(m, sender),
        CleanupWave.unreadOnly => !m.isRead,
        CleanupWave.large =>
          msgSize >= 512 * 1024 || m.attachments.isNotEmpty,
      };
      if (!matchesWave) continue;

      if (query.isNotEmpty) {
        final haystack =
            '${m.fromName} ${m.fromEmail} ${m.subject} ${m.snippet}'
                .toLowerCase();
        if (!haystack.contains(query)) continue;
      }

      final groupKey = sender.isNotEmpty ? sender : 'unknown@local';
      buckets.putIfAbsent(groupKey, () => <MailMessage>[]).add(m);
      bucketSizes[groupKey] = (bucketSizes[groupKey] ?? 0) + msgSize;
    }

    var candidateCount = 0;
    var candidateSizeBytes = 0;
    final groups = <CleanupSenderGroup>[];

    for (final entry in buckets.entries) {
      final senderEmail = entry.key;
      final groupMessages = List<MailMessage>.from(entry.value)
        ..sort((a, b) => b.receivedAtMs.compareTo(a.receivedAtMs));

      var displayName = '';
      var unreadCount = 0;
      var oldestAtMs = groupMessages.first.receivedAtMs;
      var newestAtMs = groupMessages.first.receivedAtMs;
      var hasUnsubscribe = false;
      var isNoreply = false;
      final accountIdSet = <String>{};

      for (final m in groupMessages) {
        if (displayName.isEmpty && m.fromName.trim().isNotEmpty) {
          displayName = m.fromName.trim();
        }
        if (!m.isRead) unreadCount++;
        if (m.receivedAtMs < oldestAtMs) oldestAtMs = m.receivedAtMs;
        if (m.receivedAtMs > newestAtMs) newestAtMs = m.receivedAtMs;
        if (_isNewsletter(m, senderEmail)) hasUnsubscribe = true;
        if (_isNoreplyOrAlert(m, senderEmail)) isNoreply = true;
        if (m.accountId.isNotEmpty) accountIdSet.add(m.accountId);
      }

      if (displayName.isEmpty) {
        displayName = senderEmail;
      }

      final atIdx = senderEmail.indexOf('@');
      final domain = atIdx >= 0 && atIdx + 1 < senderEmail.length
          ? senderEmail.substring(atIdx + 1)
          : senderEmail;

      final totalSizeBytes = bucketSizes[senderEmail] ?? 0;
      final totalCount = groupMessages.length;
      final safetyLevel = (hasUnsubscribe ||
              isNoreply ||
              (unreadCount == totalCount && totalCount >= 3))
          ? CleanupSafetyLevel.high
          : CleanupSafetyLevel.medium;

      candidateCount += totalCount;
      candidateSizeBytes += totalSizeBytes;

      groups.add(
        CleanupSenderGroup(
          senderEmail: senderEmail,
          displayName: displayName,
          domain: domain,
          accountIds: accountIdSet.toList(growable: false),
          messages: List<MailMessage>.unmodifiable(groupMessages),
          totalCount: totalCount,
          unreadCount: unreadCount,
          totalSizeBytes: totalSizeBytes,
          oldestAtMs: oldestAtMs,
          newestAtMs: newestAtMs,
          hasUnsubscribe: hasUnsubscribe,
          isNoreply: isNoreply,
          safetyLevel: safetyLevel,
        ),
      );
    }

    groups.sort((a, b) {
      final cmp = switch (options.sortMode) {
        CleanupSortMode.byCount => b.totalCount.compareTo(a.totalCount),
        CleanupSortMode.bySize => b.totalSizeBytes.compareTo(a.totalSizeBytes),
        CleanupSortMode.byOldest => a.oldestAtMs.compareTo(b.oldestAtMs),
      };
      if (cmp != 0) return cmp;
      return a.senderEmail.compareTo(b.senderEmail);
    });

    return SafeCleanupReport(
      scannedCount: scannedCount,
      protectedCount: protectedCount,
      protectedPersonalCount: protectedPersonalCount,
      protectedStarredCount: protectedStarredCount,
      protectedLabeledCount: protectedLabeledCount,
      protectedFinanceDocsCount: protectedFinanceDocsCount,
      protectedManualCount: protectedManualCount,
      protectedContactsCount: sentContacts.length,
      candidateCount: candidateCount,
      candidateSizeBytes: candidateSizeBytes,
      groups: List<CleanupSenderGroup>.unmodifiable(groups),
    );
  }
}
