import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fllama_cpp/fllama_cpp.dart';

import '../models/mail_models.dart';
import 'local_model_manager.dart';
import 'platform_bridge.dart';

class AiComposeActionResult {
  final String text;
  final String poweredBy;

  const AiComposeActionResult({
    required this.text,
    required this.poweredBy,
  });
}

/// Built-in Hybrid AI Assistant:
/// 1) 100% offline deterministic multilingual (RU/EN) NLP engine that works
///    instantly with zero API keys (smart triage, summaries, action extraction,
///    and 4-tone reply drafts).
/// 2) Real LLM integration (Ollama local, OpenAI, Gemini, OpenRouter, DeepSeek,
///    or any OpenAI-compatible server) with graceful automatic fallback.
class AiAssistantService {
  final Dio _dio;
  final LocalModelManager _modelManager;
  int? _activeSummaryRequestId;
  int _summaryGeneration = 0;
  Future<GpuAccelerationStatus>? _gpuEnsureFuture;

  AiAssistantService({Dio? dio, LocalModelManager? modelManager})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 12),
                receiveTimeout: const Duration(seconds: 45),
                headers: const {'Content-Type': 'application/json'},
              ),
            ),
        _modelManager = modelManager ?? LocalModelManager();

  static final _financeRx = RegExp(
    r'(сч[её]т|оплат|квитанц|чек|invoice|receipt|billing|payment|руб|₽|\$|usd|eur|подписк|банк|тариф|договор|акт сверки|списан)',
    caseSensitive: false,
  );
  static final _actionRx = RegExp(
    r'(срочно|urgent|asap|дедлайн|deadline|до завтра|согласов|подтверд|проверь|прошу|please review|approve|action required|нужны|назначить созвон|подписать|reply today|жд[уё]м ответ)',
    caseSensitive: false,
  );
  static final _newsletterRx = RegExp(
    r'(дайджест|рассылк|подборка|digest|weekly|newsletter|unsubscribe|отписаться|скидк|промокод|распродаж|special offer)',
    caseSensitive: false,
  );
  static final _updatesRx = RegExp(
    r'(github|ci build|notification|уведомлен|сборка|workflow|security alert|login from|билет|рейс|flight|доставка|заказ #|tracking)',
    caseSensitive: false,
  );
  static final _moneyRx = RegExp(
    r'(\d[\d\s.,]{1,12}\s?(?:₽|руб\.?|RUB|USD|EUR|\$|€)|\$\d[\d,.\s]{1,10})',
    caseSensitive: false,
  );
  static final _deadlineRx = RegExp(
    r'(до\s+(?:завтра|сегодня|пятниц\w*|четверг\w*|среды|вторник\w*|понедельник\w*|\d{1,2}\s+[а-я]+|\d{1,2}:\d{2})|by\s+(?:tomorrow|today|friday|thursday|monday|\d{1,2}:\d{2})|\d{1,2}\s+(?:декабря|января|февраля|марта|апреля|мая|июня|июля|августа|сентября|октября|ноября)|december\s+\d{1,2})',
    caseSensitive: false,
  );

  static final _urlRx = RegExp(
    r'(\[?\s*https?://[^\s\]\)>]+\s*\]?|<https?://[^>]+>|www\.[^\s\]\)>]+)',
    caseSensitive: false,
  );
  static final _boilerplateLineRx = RegExp(
    r'(отписаться|unsubscribe|веб-верси|открыть в браузере|view in browser|вы получили это письмо|политика конфиденциальности|privacy policy|all rights reserved|все права защищены|©\s*\d{4}|не отвечайте на это письмо|do not reply)',
    caseSensitive: false,
  );

  /// Strips tracking URLs, link brackets, mail dividers, and newsletter footers
  /// before extracting human-readable summary bullets and action items.
  static String cleanEmailTextForAnalysis(String raw) {
    if (raw.trim().isEmpty) return '';
    final noUrls = raw
        .replaceAll(_urlRx, ' ')
        .replaceAll(RegExp(r'[\[\]<>|]{2,}'), ' ')
        .replaceAll(RegExp(r'[-=_*]{4,}'), ' ');
    final keptLines = <String>[];
    for (final line in noUrls.split(RegExp(r'[\n\r]+'))) {
      final clean = line
          .replaceAll(RegExp(r'\s+'), ' ')
          .replaceFirst(RegExp(r'^[/\\•\-\*\s]+'), '')
          .replaceFirst(RegExp(r'[/\\\s]+$'), '')
          .trim();
      if (clean.length < 8) continue;
      if (_boilerplateLineRx.hasMatch(clean)) continue;
      // Require at least 2 real words (letters, not just IDs/punctuation)
      final wordCount = RegExp(r'[A-Za-zА-Яа-яЁё]{2,}').allMatches(clean).length;
      if (wordCount < 2) continue;
      keptLines.add(clean);
    }
    return keptLines.join('\n');
  }

  static bool _isRealHumanQuestion(String sentence) {
    final trimmed = sentence.trim();
    if (!trimmed.endsWith('?')) return false;
    final words = RegExp(r'[A-Za-zА-Яа-яЁё]{2,}').allMatches(trimmed).length;
    return words >= 3;
  }

  /// Fast synchronous local triage & extractive summarization (always available).
  static AiEmailAnalysis analyzeOffline(MailMessage msg, {bool isRu = true}) {
    final cleanBody = cleanEmailTextForAnalysis(msg.bodyText);
    final full = '${msg.subject}\n$cleanBody';
    final lower = full.toLowerCase();
    final hasUnsub =
        msg.listUnsubscribe != null && msg.listUnsubscribe!.trim().isNotEmpty;

    final isNewsletter = hasUnsub ||
        _newsletterRx.hasMatch(lower) ||
        _boilerplateLineRx.hasMatch(msg.bodyText);
    final isFinance = _financeRx.hasMatch(lower);
    final isAction = !isNewsletter && _actionRx.hasMatch(lower);
    final isUpdate = _updatesRx.hasMatch(lower) ||
        msg.fromEmail.toLowerCase().contains('noreply') ||
        msg.fromEmail.toLowerCase().contains('no-reply') ||
        msg.fromEmail.toLowerCase().contains('notifications@');

    SmartCategory category;
    int score;
    String? urgency;

    if (isNewsletter && !isFinance) {
      category = SmartCategory.newsletters;
      score = 22;
    } else if (isAction) {
      category = SmartCategory.action;
      score = 88;
      if (lower.contains('срочно') || lower.contains('urgent') || lower.contains('asap')) {
        score = 96;
        urgency = isRu ? 'Срочно' : 'Urgent';
      } else if (_deadlineRx.hasMatch(full)) {
        urgency = isRu ? 'Есть дедлайн' : 'Deadline';
      } else {
        urgency = isRu ? 'Ждёт ответа' : 'Reply needed';
      }
    } else if (isFinance) {
      category = SmartCategory.finance;
      score = 74;
      if (_moneyRx.hasMatch(full)) {
        urgency = _moneyRx.firstMatch(full)?.group(0)?.trim();
      }
    } else if (isUpdate) {
      category = SmartCategory.updates;
      score = 45;
    } else {
      category = SmartCategory.priority;
      score = msg.isStarred ? 82 : 66;
    }

    // Split cleaned human text into sentences for extractive bullets & action items
    final rawLines = cleanBody
        .split(RegExp(r'[\n\r]+|(?<=[.!?])\s+'))
        .map((s) => s.replaceFirst(RegExp(r'^[•\-\*\d\.\)\s]+'), '').trim())
        .where((s) =>
            s.length >= 16 &&
            RegExp(r'[A-Za-zА-Яа-яЁё]{2,}').allMatches(s).length >= 3)
        .toList();

    final bullets = <String>[];
    final actions = <String>[];

    for (final line in rawLines) {
      final lineLower = line.toLowerCase();
      // Never invent "Action items" from promotional newsletters
      if (category != SmartCategory.newsletters) {
        if (_actionRx.hasMatch(lineLower) ||
            _isRealHumanQuestion(line) ||
            lineLower.startsWith('подтверд') ||
            lineLower.startsWith('проверь') ||
            lineLower.startsWith('назнач') ||
            lineLower.startsWith('approve') ||
            lineLower.startsWith('confirm') ||
            lineLower.startsWith('review') ||
            lineLower.startsWith('please ')) {
          if (actions.length < 3 && !actions.contains(line)) {
            actions.add(_trimSentence(line, 125));
          }
        }
      }
      if (bullets.length < 3 &&
          (_moneyRx.hasMatch(line) ||
              _deadlineRx.hasMatch(line) ||
              _actionRx.hasMatch(lineLower) ||
              bullets.isEmpty)) {
        bullets.add(_trimSentence(line, 140));
      }
    }

    if (bullets.isEmpty && rawLines.isNotEmpty) {
      bullets.addAll(rawLines.take(2).map((s) => _trimSentence(s, 140)));
    }
    if (bullets.isEmpty) {
      final fallback = category == SmartCategory.newsletters
          ? (isRu
              ? 'Рассылка от ${msg.fromName}: ${msg.subject}'
              : 'Newsletter from ${msg.fromName}: ${msg.subject}')
          : msg.subject;
      bullets.add(_trimSentence(fallback, 140));
    }

    final money = _moneyRx.firstMatch(full)?.group(0)?.trim();
    final deadline = _deadlineRx.firstMatch(full)?.group(0)?.trim();
    final tldrParts = <String>[bullets.first];
    if (money != null && !bullets.first.contains(money)) {
      tldrParts.add(isRu ? 'Сумма: $money' : 'Amount: $money');
    }
    if (deadline != null && !bullets.first.toLowerCase().contains(deadline.toLowerCase())) {
      tldrParts.add(isRu ? 'Срок: $deadline' : 'Due: $deadline');
    }

    return AiEmailAnalysis(
      category: category,
      priorityScore: score,
      tldr: tldrParts.join(' · '),
      bulletPoints: bullets,
      actionItems: actions,
      urgencyBadge: urgency,
      analyzedBy: 'local-nlp',
      analyzedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  static final String _summaryJsonSchema = jsonEncode({
    'type': 'object',
    'properties': {
      'category': {
        'type': 'string',
        'enum': ['priority', 'action', 'finance', 'updates', 'newsletters'],
      },
      'priorityScore': {'type': 'integer'},
      'tldr': {'type': 'string'},
      'bulletPoints': {
        'type': 'array',
        'items': {'type': 'string'},
      },
      'actionItems': {
        'type': 'array',
        'items': {'type': 'string'},
      },
      'urgencyBadge': {
        'type': ['string', 'null'],
      },
    },
    'required': [
      'category',
      'priorityScore',
      'tldr',
      'bulletPoints',
      'actionItems',
    ],
  });

  /// Strips both complete `<think>...</think>` blocks and any in-progress
  /// unclosed `<think>...` block during streaming so raw chain-of-thought
  /// reasoning is never shown in the UI.
  static String stripThinkingBlocks(String raw) {
    var cleaned = raw.replaceAll(
      RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false),
      '',
    );
    final openIdx = cleaned.toLowerCase().indexOf('<think>');
    if (openIdx >= 0) {
      cleaned = cleaned.substring(0, openIdx);
    }
    return cleaned
        .replaceAll(RegExp(r'</think>', caseSensitive: false), '')
        .trim();
  }

  /// Resets the cached GPU backend probe future after manually switching GPU packs.
  void resetGpuEnsureCache() {
    _gpuEnsureFuture = null;
  }

  /// Cancels any currently running local GGUF summary job (e.g. when the user
  /// switches to another email).
  void cancelActiveSummary() {
    _summaryGeneration++;
    final reqId = _activeSummaryRequestId;
    _activeSummaryRequestId = null;
    if (reqId != null) {
      try {
        fllamaCancelInference(reqId);
      } catch (_) {}
    }
  }

  /// Runs local GGUF inference via fllama_cpp (CPU NEON on Android,
  /// auto GPU/CPU on Windows).
  Future<String?> _runLocalGgufIfInstalled({
    required AiConfig config,
    required String systemPrompt,
    required String userPrompt,
    double temperature = 0.25,
    int maxTokens = 384,
    int? contextSize,
    String? jsonSchema,
    bool trackAsSummary = false,
    void Function(String partial)? onToken,
  }) async {
    final spec = LocalModelManager.findById(config.activeLocalModelId);
    if (!await _modelManager.isModelInstalled(spec)) {
      return null;
    }
    final modelFile = await _modelManager.getModelFile(spec);
    if (!await modelFile.exists()) return null;

    int? myGen;
    if (trackAsSummary) {
      cancelActiveSummary();
      myGen = _summaryGeneration;
    }

    final isQwen3 = spec.id.startsWith('qwen3');
    final finalUserPrompt = isQwen3 ? '$userPrompt\n/no_think' : userPrompt;
    final ctxSize = contextSize ?? 2048;

    // Ensure Windows GPU acceleration (Vulkan/CUDA pack) is loaded before first inference
    if (Platform.isWindows) {
      _gpuEnsureFuture ??=
          _modelManager.ensureWindowsGpuBackend(downloadIfMissing: true);
      await _gpuEnsureFuture;
    }

    // Leave at least half of CPU cores free so Flutter UI stays at 60 FPS
    final gentleThreads = Platform.isAndroid
        ? 4
        : (Platform.numberOfProcessors ~/ 2).clamp(2, 4);

    final openAiReq = OpenAiRequest(
      modelPath: modelFile.path,
      messages: [
        Message(Role.system, systemPrompt),
        Message(Role.user, finalUserPrompt),
      ],
      contextSize: ctxSize,
      maxTokens: maxTokens,
      temperature: temperature,
      topP: 0.9,
      repeatPenalty: 1.1,
      numGpuLayers: Platform.isAndroid ? 0 : -1,
      enableThinking: isQwen3 ? false : null,
      jsonSchema: jsonSchema,
    );

    final inferenceReq = FllamaInferenceRequest.fromOpenAiRequest(openAiReq)
      ..numThreads = gentleThreads;

    final completer = Completer<String?>();
    var latest = '';
    final reqId =
        await fllamaInference(inferenceReq, (response, responseJson, done, error) {
      if (trackAsSummary && myGen != _summaryGeneration) {
        if (!completer.isCompleted) completer.complete(null);
        return;
      }
      if (error != null) {
        if (error.type == FllamaErrorType.cancelled) {
          if (!completer.isCompleted) completer.complete(null);
          return;
        }
        if (!completer.isCompleted) {
          completer.completeError(Exception(error.toString()));
        }
        return;
      }
      latest = response;
      onToken?.call(stripThinkingBlocks(response));
      if (done && !completer.isCompleted) {
        completer.complete(stripThinkingBlocks(latest));
      }
    });
    if (trackAsSummary) {
      if (myGen == _summaryGeneration) {
        _activeSummaryRequestId = reqId;
      } else {
        try {
          fllamaCancelInference(reqId);
        } catch (_) {}
        return null;
      }
    }
    try {
      return await completer.future.timeout(const Duration(seconds: 90));
    } finally {
      if (trackAsSummary && _activeSummaryRequestId == reqId) {
        _activeSummaryRequestId = null;
      }
    }
  }

  /// Summarizes and categorizes a message via local GGUF LLM (llama.cpp),
  /// remote OpenAI-compatible LLM, or instant local NLP fallback.
  /// Returns `null` if superseded/cancelled by a newer summary request.
  Future<AiEmailAnalysis?> summarizeMessage(
    MailMessage msg, {
    required AiConfig config,
    required bool isRu,
    bool cancelPrevious = true,
    void Function(String partial)? onToken,
    void Function(String error)? onError,
  }) async {
    if (!config.enabled) {
      return null;
    }
    final offline = analyzeOffline(msg, isRu: isRu);
    if (config.provider == AiProviderKind.offline) {
      return offline;
    }

    final langName = isRu ? 'Russian' : 'English';
    final cleanedBody = cleanEmailTextForAnalysis(msg.bodyText);
    final bodyForLlm =
        cleanedBody.isNotEmpty ? cleanedBody : msg.bodyText;
    final systemPrompt =
        'You are MailWing AI email analyst. Respond strictly with valid compact JSON in $langName without markdown fences.';
    final prompt = '''Analyze this email and return ONLY valid JSON with keys:
"category" (one of: priority, action, finance, updates, newsletters),
"priorityScore" (integer 0..100),
"tldr" (1 concise sentence in $langName),
"bulletPoints" (array of 2-3 short strings in $langName),
"actionItems" (array of 0-3 concrete next steps in $langName; empty array [] for newsletters/ads),
"urgencyBadge" (short 1-2 word badge in $langName or null).

From: ${msg.fromName} <${msg.fromEmail}>
Subject: ${msg.subject}
Body:
${_trimSentence(bodyForLlm, 1400)}''';

    try {
      String? raw;
      String analyzedBy;
      if (config.provider == AiProviderKind.localGguf) {
        final spec = LocalModelManager.findById(config.activeLocalModelId);
        if (!await _modelManager.isModelInstalled(spec)) {
          return offline;
        }
        final genBefore = _summaryGeneration + (cancelPrevious ? 1 : 0);
        raw = await _runLocalGgufIfInstalled(
          config: config,
          systemPrompt: systemPrompt,
          userPrompt: prompt,
          temperature: 0.2,
          maxTokens: 384,
          jsonSchema: _summaryJsonSchema,
          trackAsSummary: cancelPrevious,
          onToken: onToken,
        );
        if (raw == null) {
          // Superseded/cancelled while switching emails -> don't overwrite or error
          if (cancelPrevious && _summaryGeneration > genBefore) {
            return null;
          }
          return offline;
        }
        analyzedBy = 'llama.cpp/${config.activeLocalModelId}';
      } else {
        final apiKey =
            await PlatformBridge.unprotectSecret(config.encryptedApiKey);
        raw = await _callOpenAiCompatible(
          config: config,
          apiKey: apiKey,
          systemPrompt: systemPrompt,
          userPrompt: prompt,
        );
        analyzedBy = '${config.provider.name}/${config.model}';
      }

      if (raw.trim().isNotEmpty) {
        final parsed = extractJsonObject(raw);
        if (parsed != null) {
          return AiEmailAnalysis(
            category: SmartCategory.fromString(parsed['category'] as String?),
            priorityScore: ((parsed['priorityScore'] as num?)?.toInt() ??
                    offline.priorityScore)
                .clamp(0, 100),
            tldr: ((parsed['tldr'] as String?)?.trim().isNotEmpty ?? false)
                ? (parsed['tldr'] as String).trim()
                : offline.tldr,
            bulletPoints: ((parsed['bulletPoints'] as List?) ?? const [])
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .take(4)
                .toList(),
            actionItems: ((parsed['actionItems'] as List?) ?? const [])
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .take(4)
                .toList(),
            urgencyBadge: (parsed['urgencyBadge'] as String?)?.trim(),
            analyzedBy: analyzedBy,
            analyzedAtMs: DateTime.now().millisecondsSinceEpoch,
          );
        }
        onError?.call(
          isRu
              ? 'Нейросеть вернула нестандартный формат — использован быстрый NLP.'
              : 'LLM returned non-JSON output — fell back to fast NLP.',
        );
      }
    } catch (e) {
      onError?.call(e.toString());
    }
    return offline;
  }

  /// Generates a ready-to-send reply draft matching tone + optional user instruction.
  Future<AiComposeActionResult> generateReplyDraft(
    MailMessage msg, {
    required AiReplyTone tone,
    required AiConfig config,
    required bool isRu,
    String customInstruction = '',
    String signature = '',
    void Function(String partial)? onToken,
  }) async {
    final looksRu = _looksRussian('${msg.subject} ${msg.bodyText}') || isRu;

    if (config.enabled && config.provider != AiProviderKind.offline) {
      try {
        final langLabel = looksRu ? 'Russian' : 'English';
        const systemPrompt =
            'You are MailWing AI writing assistant. Produce concise, natural, human email replies.';
        final prompt = '''Write a ready-to-send email reply in $langLabel.
Tone: ${tone.name}
${customInstruction.trim().isNotEmpty ? 'User instruction: ${customInstruction.trim()}\n' : ''}
Original email:
From: ${msg.fromName} <${msg.fromEmail}>
Subject: ${msg.subject}
Body:
${_trimSentence(msg.bodyText, 1800)}

Return ONLY the email body text without subject line.''';

        String? text;
        String poweredBy;
        if (config.provider == AiProviderKind.localGguf) {
          text = await _runLocalGgufIfInstalled(
            config: config,
            systemPrompt: systemPrompt,
            userPrompt: prompt,
            temperature: 0.4,
            maxTokens: 320,
            onToken: onToken,
          );
          poweredBy = 'llama.cpp/${config.activeLocalModelId}';
        } else {
          final apiKey =
              await PlatformBridge.unprotectSecret(config.encryptedApiKey);
          text = await _callOpenAiCompatible(
            config: config,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            userPrompt: prompt,
          );
          poweredBy = '${config.provider.name}/${config.model}';
        }

        if (text != null && text.trim().isNotEmpty) {
          final withSig = signature.trim().isNotEmpty
              ? '${text.trim()}\n\n${signature.trim()}'
              : text.trim();
          return AiComposeActionResult(
            text: withSig,
            poweredBy: poweredBy,
          );
        }
      } catch (_) {}
    }

    final draft = _buildOfflineReplyDraft(
      msg,
      tone: tone,
      isRu: looksRu,
      customInstruction: customInstruction,
      signature: signature,
    );
    return AiComposeActionResult(text: draft, poweredBy: 'local-nlp');
  }

  /// Transforms text inside the composer: polish, shorten, or translate RU<->EN.
  Future<AiComposeActionResult> transformDraftText(
    String input, {
    required String action,
    required AiConfig config,
    required bool isRu,
  }) async {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      return const AiComposeActionResult(text: '', poweredBy: 'local-nlp');
    }

    if (config.enabled && config.provider != AiProviderKind.offline) {
      try {
        final instruction = switch (action) {
          'shorten' =>
            'Make this email draft concise and crisp while keeping all key facts, dates, and numbers.',
          'translate' => _looksRussian(trimmed)
              ? 'Translate this email naturally into professional English.'
              : 'Translate this email naturally into polite, idiomatic Russian.',
          _ =>
            'Polish grammar, clarity, and polite professional tone of this email in the same language.',
        };
        const sys = 'Return only the rewritten email body, no explanations.';
        String? out;
        String poweredBy;
        if (config.provider == AiProviderKind.localGguf) {
          out = await _runLocalGgufIfInstalled(
            config: config,
            systemPrompt: sys,
            userPrompt: '$instruction\n\n$trimmed',
            temperature: 0.3,
            maxTokens: 380,
          );
          poweredBy = 'llama.cpp/${config.activeLocalModelId}';
        } else {
          final apiKey =
              await PlatformBridge.unprotectSecret(config.encryptedApiKey);
          out = await _callOpenAiCompatible(
            config: config,
            apiKey: apiKey,
            systemPrompt: sys,
            userPrompt: '$instruction\n\n$trimmed',
          );
          poweredBy = '${config.provider.name}/${config.model}';
        }
        if (out != null && out.trim().isNotEmpty) {
          return AiComposeActionResult(
            text: out.trim(),
            poweredBy: poweredBy,
          );
        }
      } catch (_) {}
    }

    // Offline smart transform fallback
    if (action == 'shorten') {
      final sentences = trimmed
          .split(RegExp(r'(?<=[.!?])\s+|\n+'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      final shortened = sentences.length <= 2
          ? trimmed
          : '${sentences.first}\n\n${sentences.last}';
      return AiComposeActionResult(text: shortened, poweredBy: 'local-nlp');
    }
    if (action == 'polish') {
      final lines = trimmed
          .split('\n')
          .map((l) => l.trimRight())
          .join('\n')
          .replaceAll(RegExp(r' {2,}'), ' ');
      final hasGreeting = RegExp(r'^(привет|здравствуй|добрый|hi|hello|dear)',
              caseSensitive: false)
          .hasMatch(lines);
      final polished = hasGreeting
          ? lines
          : (_looksRussian(lines)
              ? 'Добрый день!\n\n$lines\n\nС уважением,'
              : 'Hello,\n\n$lines\n\nBest regards,');
      return AiComposeActionResult(text: polished, poweredBy: 'local-nlp');
    }
    final note = isRu
        ? '[Скачайте локальную GGUF-модель (Gemma 3 / Qwen 3) или подключите LLM в Настройках → ИИ для нейронного перевода]\n\n$trimmed'
        : '[Download a local GGUF model (Gemma 3 / Qwen 3) or connect an LLM in Settings → AI for neural translation]\n\n$trimmed';
    return AiComposeActionResult(text: note, poweredBy: 'local-nlp');
  }

  /// Tests connectivity to the configured LLM engine (local GGUF or OpenAI-compat).
  Future<String> testLlmConnection(AiConfig config, {required bool isRu}) async {
    if (config.provider == AiProviderKind.offline) {
      return isRu
          ? 'Встроенный мгновенный NLP активен и готов к работе.'
          : 'Built-in instant NLP engine is active and ready.';
    }
    if (config.provider == AiProviderKind.localGguf) {
      final spec = LocalModelManager.findById(config.activeLocalModelId);
      if (!await _modelManager.isModelInstalled(spec)) {
        return isRu
            ? 'Модель ${spec.name(true)} ещё не скачана. Нажмите «Скачать модель» ниже (до этого работает мгновенный NLP).'
            : 'Model ${spec.name(false)} is not downloaded yet. Tap Download Model below (instant NLP is active meanwhile).';
      }
      final res = await _runLocalGgufIfInstalled(
        config: config,
        systemPrompt: 'Reply with a single word: OK.',
        userPrompt: 'Ping',
        maxTokens: 16,
        contextSize: 256,
      );
      return isRu
          ? 'Локальная LLM (${spec.id}) ответила: ${(res ?? "OK").trim()}'
          : 'Local LLM (${spec.id}) replied: ${(res ?? "OK").trim()}';
    }
    final apiKey = await PlatformBridge.unprotectSecret(config.encryptedApiKey);
    final reply = await _callOpenAiCompatible(
      config: config,
      apiKey: apiKey,
      systemPrompt: 'Reply with a single word: OK.',
      userPrompt: 'Ping',
    );
    return isRu
        ? 'Подключено (${config.model}): ${reply.trim()}'
        : 'Connected (${config.model}): ${reply.trim()}';
  }

  Future<String> _callOpenAiCompatible({
    required AiConfig config,
    required String apiKey,
    required String systemPrompt,
    required String userPrompt,
  }) async {
    final base = config.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) {
      throw Exception('AI Base URL is empty');
    }
    final url = base.endsWith('/chat/completions')
        ? base
        : '$base/chat/completions';

    final headers = <String, dynamic>{
      'Content-Type': 'application/json',
    };
    if (apiKey.trim().isNotEmpty) {
      headers['Authorization'] = 'Bearer ${apiKey.trim()}';
    }

    final resp = await _dio.post<Map<String, dynamic>>(
      url,
      options: Options(headers: headers),
      data: {
        'model': config.model.trim(),
        'temperature': 0.3,
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          {'role': 'user', 'content': userPrompt},
        ],
      },
    );

    final choices = resp.data?['choices'];
    if (choices is List && choices.isNotEmpty) {
      final first = choices.first;
      if (first is Map && first['message'] is Map) {
        return (first['message']['content'] as String?) ?? '';
      }
    }
    throw Exception('Unexpected AI response payload');
  }

  static String _buildOfflineReplyDraft(
    MailMessage msg, {
    required AiReplyTone tone,
    required bool isRu,
    String customInstruction = '',
    String signature = '',
  }) {
    final firstName = _extractFirstName(msg.fromName, msg.fromEmail);
    final analysis = analyzeOffline(msg, isRu: isRu);
    final extra = customInstruction.trim();
    final buf = StringBuffer();

    if (isRu) {
      switch (tone) {
        case AiReplyTone.professional:
          buf.writeln(firstName.isNotEmpty ? '$firstName, добрый день!' : 'Добрый день!');
          buf.writeln();
          buf.writeln('Благодарю за письмо по теме «${msg.subject}».');
          if (extra.isNotEmpty) {
            buf.writeln(extra);
          } else if (analysis.actionItems.isNotEmpty) {
            buf.writeln('Взял в работу следующие пункты:');
            for (final item in analysis.actionItems.take(2)) {
              buf.writeln('• $item');
            }
            buf.writeln('Вернусь с подтверждением в ближайшее время.');
          } else {
            buf.writeln('Ознакомился с деталями, всё принято в работу. Сообщу, как только будут обновления.');
          }
          break;
        case AiReplyTone.friendly:
          buf.writeln(firstName.isNotEmpty ? 'Привет, $firstName!' : 'Привет!');
          buf.writeln();
          buf.writeln('Спасибо, что написал(а) по «${msg.subject}»!');
          if (extra.isNotEmpty) {
            buf.writeln(extra);
          } else {
            buf.writeln('Всё посмотрел, отлично выглядит! Чуть позже напишу финальное подтверждение.');
          }
          break;
        case AiReplyTone.concise:
          buf.writeln(firstName.isNotEmpty ? '$firstName, принято!' : 'Принято!');
          if (extra.isNotEmpty) {
            buf.writeln(extra);
          } else if (analysis.actionItems.isNotEmpty) {
            buf.writeln('Проверю и отвечу по пунктам сегодня.');
          } else {
            buf.writeln('Спасибо, всё получил, в работе.');
          }
          break;
        case AiReplyTone.decline:
          buf.writeln(firstName.isNotEmpty ? '$firstName, добрый день!' : 'Добрый день!');
          buf.writeln();
          buf.writeln('Спасибо за обращение по теме «${msg.subject}».');
          if (extra.isNotEmpty) {
            buf.writeln(extra);
          } else {
            buf.writeln(
                'К сожалению, сейчас не смогу взять это в работу из-за плотного графика. Если вопрос останется актуальным позже — буду рад вернуться к обсуждению.');
          }
          break;
      }
    } else {
      switch (tone) {
        case AiReplyTone.professional:
          buf.writeln(firstName.isNotEmpty ? 'Hi $firstName,' : 'Hello,');
          buf.writeln();
          buf.writeln('Thank you for your email regarding "${msg.subject}".');
          if (extra.isNotEmpty) {
            buf.writeln(extra);
          } else if (analysis.actionItems.isNotEmpty) {
            buf.writeln('I have noted the key items:');
            for (final item in analysis.actionItems.take(2)) {
              buf.writeln('• $item');
            }
            buf.writeln('I will follow up with confirmation shortly.');
          } else {
            buf.writeln('I have reviewed the details and will keep you posted.');
          }
          break;
        case AiReplyTone.friendly:
          buf.writeln(firstName.isNotEmpty ? 'Hey $firstName!' : 'Hey!');
          buf.writeln();
          buf.writeln('Thanks for reaching out about "${msg.subject}".');
          buf.writeln(
            extra.isNotEmpty
                ? extra
                : 'Looks great — I will review everything and get back to you soon!',
          );
          break;
        case AiReplyTone.concise:
          buf.writeln(firstName.isNotEmpty ? 'Hi $firstName,' : 'Hi,');
          buf.writeln(
            extra.isNotEmpty
                ? extra
                : 'Got it, thanks! Reviewing now and will confirm today.',
          );
          break;
        case AiReplyTone.decline:
          buf.writeln(firstName.isNotEmpty ? 'Hi $firstName,' : 'Hello,');
          buf.writeln();
          buf.writeln('Thank you for reaching out regarding "${msg.subject}".');
          buf.writeln(
            extra.isNotEmpty
                ? extra
                : 'Unfortunately I will not be able to take this on right now due to current commitments. Thanks for understanding.',
          );
          break;
      }
    }

    if (signature.trim().isNotEmpty) {
      buf.writeln();
      buf.write(signature.trim());
    }
    return buf.toString().trim();
  }

  static String _extractFirstName(String fromName, String fromEmail) {
    final cleaned = fromName.trim();
    if (cleaned.isNotEmpty && !cleaned.contains('@')) {
      final token = cleaned.split(RegExp(r'\s+')).first;
      if (token.length >= 2) return token;
    }
    return '';
  }

  static bool _looksRussian(String text) => RegExp(r'[А-Яа-яЁё]').hasMatch(text);

  static String _trimSentence(String s, int maxLen) {
    final cleaned = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.length <= maxLen) return cleaned;
    return '${cleaned.substring(0, maxLen - 1).trimRight()}…';
  }

  static Map<String, dynamic>? extractJsonObject(String raw) {
    final cleaned = stripThinkingBlocks(raw);
    final start = cleaned.indexOf('{');
    final end = cleaned.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    try {
      final decoded = jsonDecode(cleaned.substring(start, end + 1));
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return null;
  }
}
