import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../models/mail_models.dart';
import '../services/platform_bridge.dart';
import '../theme/app_theme.dart';

class FrostedPanel extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;
  final Color? backgroundColor;
  final double borderRadius;

  const FrostedPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.borderColor,
    this.backgroundColor,
    this.borderRadius = 12,
  });

  @override
  Widget build(BuildContext context) {
    final p = MailPalette.of(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: backgroundColor ?? p.cardBg,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: borderColor ?? p.border),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: child,
      ),
    );
  }
}

class GlassPillButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final Color? accent;
  final bool filled;
  final bool compact;
  final VoidCallback? onTap;

  const GlassPillButton({
    super.key,
    required this.label,
    this.icon,
    this.accent,
    this.filled = false,
    this.compact = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = MailPalette.of(context);
    final effectiveAccent = accent ?? p.accent;
    final fillBg = filled ? effectiveAccent : p.chipBg;
    final fillFg = effectiveAccent.computeLuminance() > 0.45
        ? const Color(0xFF09090B)
        : Colors.white;
    final fg = filled ? fillFg : p.textPrimary;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        hoverColor: p.hoverBg,
        child: Opacity(
          opacity: onTap == null ? 0.5 : 1.0,
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 10 : 13,
              vertical: compact ? 6 : 8,
            ),
            decoration: BoxDecoration(
              color: fillBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: filled
                    ? effectiveAccent
                    : (accent?.withValues(alpha: 0.35) ?? p.border),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    size: compact ? 14 : 15,
                    color: filled ? fillFg : (accent ?? p.textMeta),
                  ),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontSize: compact ? 12 : 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class GlassFilterChip extends StatelessWidget {
  final String label;
  final int? count;
  final bool active;
  final Color? accent;
  final bool showDot;
  final VoidCallback onTap;

  const GlassFilterChip({
    super.key,
    required this.label,
    this.count,
    required this.active,
    this.accent,
    this.showDot = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = MailPalette.of(context);
    final activeBg = p.accent;
    final activeFg = p.onAccent;
    final dotColor = accent ?? p.accent;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        hoverColor: p.hoverBg,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          decoration: BoxDecoration(
            color: active ? activeBg : p.chipBg,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active ? activeBg : Colors.transparent,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showDot && !active) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: active ? activeFg : p.textBody,
                    fontSize: 11.5,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
              if (count != null && count! > 0) ...[
                const SizedBox(width: 5),
                Text(
                  '$count',
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    color: active
                        ? activeFg.withValues(alpha: 0.78)
                        : p.textMeta,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

Color smartCategoryColor(SmartCategory cat) => switch (cat) {
      SmartCategory.all => const Color(0xFF3B82F6),
      SmartCategory.priority => const Color(0xFF3B82F6),
      SmartCategory.action => const Color(0xFFEF4444),
      SmartCategory.finance => const Color(0xFF10B981),
      SmartCategory.updates => const Color(0xFF06B6D4),
      SmartCategory.newsletters => const Color(0xFF8B5CF6),
    };

class SmartCategoryBadge extends StatelessWidget {
  final SmartCategory category;
  final AppStrings s;

  const SmartCategoryBadge({
    super.key,
    required this.category,
    required this.s,
  });

  @override
  Widget build(BuildContext context) {
    final c = smartCategoryColor(category);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        s.categoryLabel(category),
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: c,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Windows 11 Fluent Title Bar matching the prototype:
/// Left: Sidebar toggle ☰ + App Icon + Title + version pill
/// Center: Live sync dot + status text + manual sync button
/// Right: Light/Dark Theme toggle + RU/EN pill + Windows 11 caption controls
class FramelessTitleBar extends StatelessWidget {
  final String version;
  final bool isRu;
  final bool isDark;
  final bool isSyncing;
  final String? syncScopeLabel;
  final VoidCallback? onToggleSidebar;
  final VoidCallback onToggleTheme;
  final VoidCallback onToggleLang;
  final VoidCallback onSync;

  const FramelessTitleBar({
    super.key,
    required this.version,
    required this.isRu,
    required this.isDark,
    required this.isSyncing,
    this.syncScopeLabel,
    this.onToggleSidebar,
    required this.onToggleTheme,
    required this.onToggleLang,
    required this.onSync,
  });

  @override
  Widget build(BuildContext context) {
    final p = MailPalette.of(context);
    return Container(
      height: 40,
      padding: const EdgeInsets.only(left: 10),
      decoration: BoxDecoration(
        color: p.titleBarBg,
        border: Border(bottom: BorderSide(color: p.hairline)),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => PlatformBridge.windowStartDrag(),
              onDoubleTap: () => PlatformBridge.windowToggleMaximize(),
            ),
          ),
          Center(
            child: Row(
              children: [
            // Left: Sidebar collapse toggle + App icon + Title + version pill
            if (onToggleSidebar != null) ...[
              Tooltip(
                message: isRu
                    ? 'Свернуть или развернуть панель навигации'
                    : 'Toggle navigation sidebar',
                child: InkWell(
                  onTap: onToggleSidebar,
                  borderRadius: BorderRadius.circular(6),
                  hoverColor: p.hoverBg,
                  child: SizedBox(
                    width: 28,
                    height: 28,
                    child: Icon(
                      Icons.menu_rounded,
                      size: 16,
                      color: p.textBody,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
            ],
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.asset(
                'assets/app_icon.png',
                width: 20,
                height: 20,
                errorBuilder: (_, _, _) => Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [AppColors.winBlue, AppColors.cyan],
                    ),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Icon(
                    Icons.mail_outline_rounded,
                    size: 13,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              'MailWing',
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                color: p.textTitle,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.1,
              ),
            ),
            const SizedBox(width: 7),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: p.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: p.accent.withValues(alpha: 0.25)),
              ),
              child: Text(
                'v$version',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  color: p.accent,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),

            // Center: Live Sync Status indicator + prominent scope-aware Sync button
            Expanded(
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!isSyncing) ...[
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: p.emerald,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          isRu ? 'Синхронизировано' : 'Synced',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.textMeta,
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Tooltip(
                      message: (syncScopeLabel != null &&
                              syncScopeLabel!.isNotEmpty)
                          ? (isRu
                              ? 'Синхронизировать ящик: $syncScopeLabel'
                              : 'Sync mailbox: $syncScopeLabel')
                          : (isRu
                              ? 'Синхронизировать все ящики'
                              : 'Sync all mailboxes'),
                      child: InkWell(
                        key: const Key('titlebar_sync_btn'),
                        onTap: isSyncing ? null : onSync,
                        borderRadius: BorderRadius.circular(6),
                        hoverColor: p.hoverBg,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: p.accent
                                .withValues(alpha: isSyncing ? 0.08 : 0.12),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: p.accent.withValues(alpha: 0.28),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isSyncing)
                                SizedBox(
                                  width: 11,
                                  height: 11,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.8,
                                    color: p.accent,
                                  ),
                                )
                              else
                                Icon(
                                  Icons.sync_rounded,
                                  size: 13.5,
                                  color: p.accent,
                                ),
                              const SizedBox(width: 5),
                              Text(
                                isSyncing
                                    ? (isRu ? 'Синхронизация…' : 'Syncing…')
                                    : (isRu ? 'Синхронизировать' : 'Sync'),
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  color: p.accent,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Right: Light/Dark Theme toggle + Language + Win11 Caption buttons
            InkWell(
              onTap: onToggleTheme,
              borderRadius: BorderRadius.circular(6),
              hoverColor: p.hoverBg,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: p.chipBg,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: p.hairline),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isDark
                          ? Icons.light_mode_outlined
                          : Icons.dark_mode_outlined,
                      size: 13.5,
                      color: isDark ? const Color(0xFFFBBF24) : const Color(0xFF4F46E5),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      isDark
                          ? (isRu ? 'Светлая' : 'Light')
                          : (isRu ? 'Тёмная' : 'Dark'),
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            InkWell(
              onTap: onToggleLang,
              borderRadius: BorderRadius.circular(6),
              hoverColor: p.hoverBg,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                decoration: BoxDecoration(
                  color: p.chipBg,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: p.hairline),
                ),
                child: Text(
                  isRu ? 'RU' : 'EN',
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            _WinCtrlBtn(
              icon: Icons.remove_rounded,
              onTap: PlatformBridge.windowMinimize,
            ),
            _WinCtrlBtn(
              icon: Icons.crop_square_rounded,
              size: 12.5,
              onTap: PlatformBridge.windowToggleMaximize,
            ),
            _WinCtrlBtn(
              icon: Icons.close_rounded,
              isClose: true,
              onTap: PlatformBridge.windowClose,
            ),
          ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WinCtrlBtn extends StatefulWidget {
  final IconData icon;
  final double size;
  final bool isClose;
  final VoidCallback onTap;

  const _WinCtrlBtn({
    required this.icon,
    this.size = 15,
    this.isClose = false,
    required this.onTap,
  });

  @override
  State<_WinCtrlBtn> createState() => _WinCtrlBtnState();
}

class _WinCtrlBtnState extends State<_WinCtrlBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = MailPalette.of(context);
    final bg = _hovered
        ? (widget.isClose ? const Color(0xFFE81123) : p.hoverBg)
        : Colors.transparent;
    final fg = (_hovered && widget.isClose) ? Colors.white : p.textBody;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          width: 44,
          height: 40,
          color: bg,
          alignment: Alignment.center,
          child: Icon(widget.icon, size: widget.size, color: fg),
        ),
      ),
    );
  }
}

class PaneSplitter extends StatefulWidget {
  final Axis axis;
  final ValueChanged<double> onDelta;
  final VoidCallback? onDragStart;
  final VoidCallback? onDragEnd;
  final VoidCallback? onDoubleTap;
  final String? tooltip;

  const PaneSplitter({
    super.key,
    required this.axis,
    required this.onDelta,
    this.onDragStart,
    this.onDragEnd,
    this.onDoubleTap,
    this.tooltip,
  });

  @override
  State<PaneSplitter> createState() => _PaneSplitterState();
}

class _PaneSplitterState extends State<PaneSplitter> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final pal = MailPalette.of(context);
    final isVertical = widget.axis == Axis.vertical;
    final active = _hovered || _dragging;

    final splitter = MouseRegion(
      cursor: isVertical
          ? SystemMouseCursors.resizeLeftRight
          : SystemMouseCursors.resizeUpDown,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: isVertical
            ? (_) {
                setState(() => _dragging = true);
                widget.onDragStart?.call();
              }
            : null,
        onHorizontalDragUpdate: isVertical
            ? (details) => widget.onDelta(details.delta.dx)
            : null,
        onHorizontalDragEnd: isVertical
            ? (_) {
                setState(() => _dragging = false);
                widget.onDragEnd?.call();
              }
            : null,
        onHorizontalDragCancel: isVertical
            ? () {
                setState(() => _dragging = false);
                widget.onDragEnd?.call();
              }
            : null,
        onVerticalDragStart: !isVertical
            ? (_) {
                setState(() => _dragging = true);
                widget.onDragStart?.call();
              }
            : null,
        onVerticalDragUpdate: !isVertical
            ? (details) => widget.onDelta(details.delta.dy)
            : null,
        onVerticalDragEnd: !isVertical
            ? (_) {
                setState(() => _dragging = false);
                widget.onDragEnd?.call();
              }
            : null,
        onVerticalDragCancel: !isVertical
            ? () {
                setState(() => _dragging = false);
                widget.onDragEnd?.call();
              }
            : null,
        onDoubleTap: widget.onDoubleTap,
        child: SizedBox(
          width: isVertical ? 7.0 : double.infinity,
          height: isVertical ? double.infinity : 7.0,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: isVertical ? (active ? 2.0 : 1.0) : double.infinity,
                height: isVertical ? double.infinity : (active ? 2.0 : 1.0),
                color: active ? pal.accent : pal.hairline,
              ),
              if (active)
                Container(
                  width: isVertical ? 3.0 : 32.0,
                  height: isVertical ? 28.0 : 3.0,
                  decoration: BoxDecoration(
                    color: pal.accent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    if (widget.tooltip != null) {
      return Tooltip(
        message: widget.tooltip!,
        waitDuration: const Duration(milliseconds: 600),
        child: splitter,
      );
    }
    return splitter;
  }
}
