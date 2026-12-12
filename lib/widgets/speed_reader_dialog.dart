import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'glass_widgets.dart';

class SpeedReaderDialog extends StatefulWidget {
  final String subject;
  final String bodyText;
  final bool isRu;

  const SpeedReaderDialog({
    super.key,
    required this.subject,
    required this.bodyText,
    required this.isRu,
  });

  @override
  State<SpeedReaderDialog> createState() => _SpeedReaderDialogState();
}

class _SpeedReaderDialogState extends State<SpeedReaderDialog> {
  late final List<String> _words;
  int _index = 0;
  double _wpm = 380;
  bool _playing = true;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _words = widget.bodyText
        .split(RegExp(r'\s+'))
        .where((w) => w.trim().isNotEmpty)
        .toList();
    if (_words.isEmpty) _words.add(widget.subject);
    _scheduleNext();
  }

  void _scheduleNext() {
    _timer?.cancel();
    if (!_playing || _index >= _words.length - 1) return;
    final current = _words[_index];
    var delayMs = (60000 / _wpm).round();
    if (current.endsWith('.') ||
        current.endsWith('!') ||
        current.endsWith('?')) {
      delayMs = (delayMs * 1.8).round();
    } else if (current.endsWith(',') || current.endsWith(';')) {
      delayMs = (delayMs * 1.35).round();
    }
    _timer = Timer(Duration(milliseconds: delayMs), () {
      if (!mounted) return;
      setState(() {
        if (_index < _words.length - 1) {
          _index++;
        } else {
          _playing = false;
        }
      });
      _scheduleNext();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  int _orpIndex(String word) {
    final len = word.length;
    if (len <= 1) return 0;
    if (len <= 5) return 1;
    if (len <= 9) return 2;
    if (len <= 13) return 3;
    return 4;
  }

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final word = _words[_index.clamp(0, _words.length - 1)];
    final orp = _orpIndex(word).clamp(0, word.length - 1);
    final left = word.substring(0, orp);
    final focus = word.substring(orp, orp + 1);
    final right = word.substring(orp + 1);
    final progress = _words.length <= 1 ? 1.0 : _index / (_words.length - 1);

    return Dialog(
      backgroundColor: pal.cardElevated,
      insetPadding: const EdgeInsets.all(18),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: pal.accent.withValues(alpha: 0.4)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.bolt_rounded, color: pal.accent, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.isRu
                          ? 'Скорочтение (RSVP · ORP)'
                          : 'Speed Reader (RSVP · ORP)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: pal.textTitle,
                        fontWeight: FontWeight.w700,
                        fontSize: 15.5,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, color: pal.textMeta),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              FrostedPanel(
                padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 18),
                backgroundColor: pal.isDark ? null : pal.toolbarBg,
                borderColor: pal.accent.withValues(alpha: 0.3),
                child: Column(
                  children: [
                    Text.rich(
                      maxLines: 1,
                      TextSpan(
                        style: const TextStyle(
                          fontSize: 34,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                        ),
                        children: [
                          TextSpan(
                            text: left,
                            style: TextStyle(color: pal.textPrimary),
                          ),
                          TextSpan(
                            text: focus,
                            style: TextStyle(color: pal.rose),
                          ),
                          TextSpan(
                            text: right,
                            style: TextStyle(color: pal.textPrimary),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    LinearProgressIndicator(
                      value: progress,
                      backgroundColor: pal.chipBg,
                      color: pal.accent,
                      minHeight: 4,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${_index + 1} / ${_words.length}',
                      style: TextStyle(
                        color: pal.textMeta,
                        fontSize: 12,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Text(
                    '${_wpm.round()} WPM',
                    style: TextStyle(
                      color: pal.accent,
                      fontWeight: FontWeight.w700,
                      fontSize: 12.5,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      value: _wpm,
                      min: 150,
                      max: 900,
                      divisions: 15,
                      activeColor: pal.accent,
                      onChanged: (v) {
                        setState(() => _wpm = v);
                        if (_playing) _scheduleNext();
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  GlassPillButton(
                    icon: Icons.replay_rounded,
                    label: widget.isRu ? 'Сначала' : 'Restart',
                    onTap: () {
                      setState(() {
                        _index = 0;
                        _playing = true;
                      });
                      _scheduleNext();
                    },
                  ),
                  GlassPillButton(
                    icon: _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    label: _playing
                        ? (widget.isRu ? 'Пауза' : 'Pause')
                        : (widget.isRu ? 'Старт' : 'Play'),
                    filled: true,
                    accent: pal.accent,
                    onTap: () {
                      setState(() => _playing = !_playing);
                      if (_playing) {
                        if (_index >= _words.length - 1) _index = 0;
                        _scheduleNext();
                      } else {
                        _timer?.cancel();
                      }
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
