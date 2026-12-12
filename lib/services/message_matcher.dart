import '../models/mail_models.dart';

/// Pure helpers for grouping and matching similar messages (e.g. alert bursts).
String normalizeSubjectForGrouping(String subject) {
  var s = subject.trim();
  final prefixRe = RegExp(
    r'^(?:re|fwd|fw|ответ|пересл)(?:\[\d+\])?:\s*',
    caseSensitive: false,
  );
  while (prefixRe.hasMatch(s)) {
    s = s.replaceFirst(prefixRe, '').trim();
  }
  return s.replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
}

/// Returns true when [a] and [b] share the same sender email (case-insensitive)
/// and the same normalized subject.
bool areMessagesSimilar(MailMessage a, MailMessage b) {
  final senderA = a.fromEmail.trim().toLowerCase();
  final senderB = b.fromEmail.trim().toLowerCase();
  if (senderA.isEmpty || senderA != senderB) return false;
  final subjA = normalizeSubjectForGrouping(a.subject);
  final subjB = normalizeSubjectForGrouping(b.subject);
  if (subjA.isEmpty || subjB.isEmpty) return false;
  return subjA == subjB;
}

/// Collects IDs of all messages in [visibleMessages] that match [anchor]
/// by sender and normalized subject (always including [anchor.id]).
Set<String> findSimilarMessageIds(
  MailMessage anchor,
  Iterable<MailMessage> visibleMessages,
) {
  final ids = <String>{anchor.id};
  for (final msg in visibleMessages) {
    if (areMessagesSimilar(anchor, msg)) {
      ids.add(msg.id);
    }
  }
  return ids;
}

/// Collects IDs of all messages in [visibleMessages] from the same sender
/// as [anchor] (always including [anchor.id]).
Set<String> findSameSenderMessageIds(
  MailMessage anchor,
  Iterable<MailMessage> visibleMessages,
) {
  final sender = anchor.fromEmail.trim().toLowerCase();
  final ids = <String>{anchor.id};
  if (sender.isEmpty) return ids;
  for (final msg in visibleMessages) {
    if (msg.fromEmail.trim().toLowerCase() == sender) {
      ids.add(msg.id);
    }
  }
  return ids;
}
