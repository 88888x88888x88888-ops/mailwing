import 'package:flutter/material.dart';

/// Static accent & dark fallback constants kept for backwards compatibility
/// while dynamic Light/Dark colors come from [MailPalette.of].
class AppColors {
  static const desktopGlassVeil = Color(0xEB202020);
  static const mobileBgTop = Color(0xFF1A1A1A);
  static const mobileBgBottom = Color(0xFF202020);
  static const railBg = Color(0xFF1A1A1A);
  static const sidebarBg = Color(0xCC202020);
  static const listPaneBg = Color(0xD6272727);
  static const cardBg = Color(0x10FFFFFF);
  static const cardHover = Color(0x14FFFFFF);
  static const cardElevated = Color(0xFF2C2C2C);
  static const hairline = Color(0x14FFFFFF);
  static const border = Color(0x1FFFFFFF);

  static const textTitle = Color(0xFFFAFAFA);
  static const textPrimary = Color(0xFFF4F4F5);
  static const textBody = Color(0xFFD4D4D8);
  static const textMeta = Color(0xFFA1A1AA);
  static const textMuted = Color(0xFF71717A);

  // Windows 11 Fluent accents
  static const cyan = Color(0xFF60CDFF);
  static const winBlue = Color(0xFF0078D4);
  static const emerald = Color(0xFF22C55E);
  static const amber = Color(0xFFF59E0B);
  static const violet = Color(0xFFA78BFA);
  static const rose = Color(0xFFF87171);
}

/// Complete Windows 11 Mica / Fluent color palette for both Dark and Light themes.
@immutable
class MailPalette extends ThemeExtension<MailPalette> {
  final bool isDark;
  final Color windowBg;
  final Color titleBarBg;
  final Color sidebarBg;
  final Color listPaneBg;
  final Color readingPaneBg;
  final Color toolbarBg;
  final Color cardBg;
  final Color cardElevated;
  final Color inputBg;
  final Color chipBg;
  final Color hoverBg;
  final Color selectedRowBg;
  final Color hairline;
  final Color border;

  final Color accent;
  final Color accentHover;
  final Color onAccent;

  final Color textTitle;
  final Color textPrimary;
  final Color textBody;
  final Color textMeta;
  final Color textMuted;

  final Color emerald;
  final Color amber;
  final Color violet;
  final Color rose;

  const MailPalette({
    required this.isDark,
    required this.windowBg,
    required this.titleBarBg,
    required this.sidebarBg,
    required this.listPaneBg,
    required this.readingPaneBg,
    required this.toolbarBg,
    required this.cardBg,
    required this.cardElevated,
    required this.inputBg,
    required this.chipBg,
    required this.hoverBg,
    required this.selectedRowBg,
    required this.hairline,
    required this.border,
    required this.accent,
    required this.accentHover,
    required this.onAccent,
    required this.textTitle,
    required this.textPrimary,
    required this.textBody,
    required this.textMeta,
    required this.textMuted,
    required this.emerald,
    required this.amber,
    required this.violet,
    required this.rose,
  });

  static const dark = MailPalette(
    isDark: true,
    windowBg: Color(0xEA202020),
    titleBarBg: Color(0xCC1E1E1E),
    sidebarBg: Color(0x9E202020),
    listPaneBg: Color(0xCC272727),
    readingPaneBg: Color(0xEB1F1F1F),
    toolbarBg: Color(0xE0252525),
    cardBg: Color(0xFF2B2B2B),
    cardElevated: Color(0xFF2C2C2C),
    inputBg: Color(0xE81E1E1E),
    chipBg: Color(0x14FFFFFF),
    hoverBg: Color(0x0EFFFFFF),
    selectedRowBg: Color(0x1F60CDFF),
    hairline: Color(0x12FFFFFF),
    border: Color(0x1EFFFFFF),
    accent: Color(0xFF60CDFF),
    accentHover: Color(0xFF4CC2FF),
    onAccent: Color(0xFF09090B),
    textTitle: Color(0xFFFAFAFA),
    textPrimary: Color(0xFFF4F4F5),
    textBody: Color(0xFFD4D4D8),
    textMeta: Color(0xFFA1A1AA),
    textMuted: Color(0xFF71717A),
    emerald: Color(0xFF34D399),
    amber: Color(0xFFFBBF24),
    violet: Color(0xFFA78BFA),
    rose: Color(0xFFF87171),
  );

  static const light = MailPalette(
    isDark: false,
    windowBg: Color(0xF2F3F3F3),
    titleBarBg: Color(0xE8F3F3F3),
    sidebarBg: Color(0xB8F7F7F7),
    listPaneBg: Color(0xDDFBFBFB),
    readingPaneBg: Color(0xFAFFFFFF),
    toolbarBg: Color(0xF5F8FAFC),
    cardBg: Color(0xFFFFFFFF),
    cardElevated: Color(0xFFFFFFFF),
    inputBg: Color(0xFFFFFFFF),
    chipBg: Color(0x0D000000),
    hoverBg: Color(0x0A000000),
    selectedRowBg: Color(0x180078D4),
    hairline: Color(0x12000000),
    border: Color(0x1C000000),
    accent: Color(0xFF0078D4),
    accentHover: Color(0xFF106EBE),
    onAccent: Color(0xFFFFFFFF),
    textTitle: Color(0xFF18181B),
    textPrimary: Color(0xFF27272A),
    textBody: Color(0xFF3F3F46),
    textMeta: Color(0xFF71717A),
    textMuted: Color(0xFF94A3B8),
    emerald: Color(0xFF059669),
    amber: Color(0xFFD97706),
    violet: Color(0xFF7C3AED),
    rose: Color(0xFFDC2626),
  );

  static MailPalette of(BuildContext context) {
    final ext = Theme.of(context).extension<MailPalette>();
    if (ext != null) return ext;
    return Theme.of(context).brightness == Brightness.light ? light : dark;
  }

  @override
  MailPalette copyWith({bool? isDark}) => (isDark ?? this.isDark) ? dark : light;

  @override
  MailPalette lerp(ThemeExtension<MailPalette>? other, double t) {
    if (other is! MailPalette) return this;
    return t < 0.5 ? this : other;
  }
}

const List<String> kAccountColorPalette = <String>[
  '#0EA5E9', // Sky Blue
  '#38BDF8', // Cyan
  '#10B981', // Emerald
  '#84CC16', // Lime
  '#F59E0B', // Amber
  '#F97316', // Orange
  '#F43F5E', // Rose
  '#EC4899', // Pink
  '#A855F7', // Violet
  '#6366F1', // Indigo
];

Color parseAccountColor(String hex) {
  final cleaned = hex.trim().replaceFirst('#', '');
  if (cleaned.length == 6) {
    final v = int.tryParse('FF$cleaned', radix: 16);
    if (v != null) return Color(v);
  }
  return AppColors.cyan;
}

Color accountBadgeForeground(Color bg) =>
    bg.computeLuminance() > 0.58 ? const Color(0xFF09090B) : Colors.white;

const _avatarGradients = <List<Color>>[
  [Color(0xFF8B5CF6), Color(0xFF6366F1)], // violet-indigo
  [Color(0xFF10B981), Color(0xFF0D9488)], // emerald-teal
  [Color(0xFFF59E0B), Color(0xFFEA580C)], // amber-orange
  [Color(0xFF0EA5E9), Color(0xFF2563EB)], // sky-blue
  [Color(0xFFEC4899), Color(0xFFE11D48)], // pink-rose
  [Color(0xFF06B6D4), Color(0xFF1D4ED8)], // cyan-blue
  [Color(0xFFD946EF), Color(0xFF9333EA)], // fuchsia-purple
];

List<Color> avatarGradientFor(String seed) {
  final h = seed.codeUnits.fold<int>(0, (acc, c) => (acc * 31 + c) & 0x7fffffff);
  return _avatarGradients[h % _avatarGradients.length];
}

String initialsFor(String name, String email) {
  final clean = name.trim().replaceAll(RegExp(r'["<>()]'), '');
  if (clean.isNotEmpty && !clean.contains('@')) {
    final parts = clean
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (parts.length >= 2) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    }
    if (parts.isNotEmpty) {
      final w = parts.first;
      return (w.length >= 2 ? w.substring(0, 2) : w).toUpperCase();
    }
  }
  final e = email.trim();
  if (e.isNotEmpty) {
    return (e.length >= 2 ? e.substring(0, 2) : e).toUpperCase();
  }
  return '?';
}

/// Resolves the 1–3 character label inside an account's colored circle.
/// Uses the user's custom [badgeLabel] when set, falling back to [initialsFor].
String accountBadgeText(
  String name,
  String email, {
  String badgeLabel = '',
}) {
  final custom = badgeLabel.trim();
  if (custom.isNotEmpty) {
    return String.fromCharCodes(custom.runes.take(3));
  }
  return initialsFor(name, email);
}

ThemeData buildMailWingTheme({bool isDark = true}) {
  final p = isDark ? MailPalette.dark : MailPalette.light;
  final scheme = isDark
      ? ColorScheme.dark(
          primary: p.accent,
          secondary: p.accent,
          surface: p.cardElevated,
          error: p.rose,
          onPrimary: p.onAccent,
          onSecondary: p.onAccent,
          onSurface: p.textPrimary,
        )
      : ColorScheme.light(
          primary: p.accent,
          secondary: p.accent,
          surface: p.cardElevated,
          error: p.rose,
          onPrimary: p.onAccent,
          onSecondary: p.onAccent,
          onSurface: p.textPrimary,
        );

  return ThemeData(
    useMaterial3: true,
    brightness: isDark ? Brightness.dark : Brightness.light,
    colorScheme: scheme,
    extensions: [p],
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: p.cardElevated,
    fontFamily: 'Segoe UI',
    fontFamilyFallback: const ['Roboto', 'Segoe UI Emoji', 'Segoe UI Symbol'],
    dividerColor: p.hairline,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.inputBg,
      hintStyle: TextStyle(color: p.textMuted, fontSize: 12.5),
      labelStyle: TextStyle(color: p.textMeta, fontSize: 12.5),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: p.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: p.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: p.accent, width: 1.5),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: p.cardElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: p.border),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.cardElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: p.border),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: isDark ? const Color(0xFF18181B) : const Color(0xFF27272A),
      contentTextStyle: const TextStyle(color: Color(0xFFFAFAFA), fontSize: 12.5),
      actionTextColor: AppColors.cyan,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(color: Color(0x22FFFFFF)),
      ),
      behavior: SnackBarBehavior.floating,
    ),
  );
}
