//    OpenFetch
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.

import 'package:material_ui/material_ui.dart';

/// The accents a user can choose from. The first is the one the app comes with.
const accents = <String, (Color, Color)>{
  'Ember': (Color(0xFFE2512A), Color(0xFFFF7A52)),
  'Blue': (Color(0xFF2463EB), Color(0xFF6BA1FF)),
  'Green': (Color(0xFF0F8A5F), Color(0xFF4FD1A1)),
  'Violet': (Color(0xFF7447E0), Color(0xFFA78BFA)),
  'Rose': (Color(0xFFD6336C), Color(0xFFFF7EA8)),
  'Graphite': (Color(0xFF3F444D), Color(0xFFC9CED6)),
};

/// Every colour the app uses. One accent, three states, the rest is greys.
class Tone extends ThemeExtension<Tone> {
  final Color paper, side, surface, raised, ink, muted, faint, line, accent, onAccent, soft, good, warn, bad, track;
  final bool dark;
  const Tone({
    required this.paper,
    required this.side,
    required this.surface,
    required this.raised,
    required this.ink,
    required this.muted,
    required this.faint,
    required this.line,
    required this.accent,
    required this.onAccent,
    required this.soft,
    required this.good,
    required this.warn,
    required this.bad,
    required this.track,
    required this.dark,
  });

  /// [black] is for screens that switch dark pixels off: the dark look with true black behind it.
  factory Tone.make(Brightness b, String accentName, {bool black = false}) {
    final pair = accents[accentName] ?? accents.values.first;
    if (b == Brightness.dark) {
      final a = pair.$2;
      return Tone(
        paper: black ? const Color(0xFF000000) : const Color(0xFF121316),
        side: black ? const Color(0xFF000000) : const Color(0xFF0C0D0F),
        surface: black ? const Color(0xFF0B0C0E) : const Color(0xFF1A1C20),
        raised: black ? const Color(0xFF17191C) : const Color(0xFF23262B),
        ink: const Color(0xFFECEDEF),
        muted: const Color(0xFF9A9FA8),
        faint: const Color(0xFF666B74),
        line: black ? const Color(0xFF1E2024) : const Color(0xFF282B31),
        accent: a,
        onAccent: const Color(0xFF101114),
        soft: Color.alphaBlend(a.withValues(alpha: 0.16), black ? const Color(0xFF0B0C0E) : const Color(0xFF1A1C20)),
        good: const Color(0xFF4CC38A),
        warn: const Color(0xFFE5A84B),
        bad: const Color(0xFFF2726A),
        track: black ? const Color(0xFF202327) : const Color(0xFF2A2D33),
        dark: true,
      );
    }
    final a = pair.$1;
    return Tone(
      paper: const Color(0xFFF6F6F8),
      side: const Color(0xFFEDEDF0),
      surface: const Color(0xFFFFFFFF),
      raised: const Color(0xFFFFFFFF),
      ink: const Color(0xFF16181C),
      muted: const Color(0xFF636872),
      faint: const Color(0xFF9A9FA8),
      line: const Color(0xFFE3E4E8),
      accent: a,
      onAccent: const Color(0xFFFFFFFF),
      soft: Color.alphaBlend(a.withValues(alpha: 0.10), const Color(0xFFFFFFFF)),
      good: const Color(0xFF16855B),
      warn: const Color(0xFFB26A0A),
      bad: const Color(0xFFC6342C),
      track: const Color(0xFFE6E7EB),
      dark: false,
    );
  }

  static Tone of(BuildContext c) => Theme.of(c).extension<Tone>()!;

  /// A colour for each kind of file, so the list can be read at a glance.
  Color kind(String type) => switch (type) {
    'video' => dark ? const Color(0xFFB79CFF) : const Color(0xFF7447E0),
    'music' => dark ? const Color(0xFFFF8FB4) : const Color(0xFFD6336C),
    'pictures' => dark ? const Color(0xFF5FD0C5) : const Color(0xFF0E8C82),
    'documents' => dark ? const Color(0xFF7FB0FF) : const Color(0xFF2463EB),
    'archives' => dark ? const Color(0xFFE5B567) : const Color(0xFFA9690C),
    'programs' => dark ? const Color(0xFF9BD27A) : const Color(0xFF4E8A22),
    'folder' || 'torrents' => dark ? const Color(0xFFFF9A76) : const Color(0xFFD2521F),
    _ => muted,
  };

  @override
  Tone copyWith() => this;
  @override
  Tone lerp(ThemeExtension<Tone>? other, double t) => t < 0.5 || other is! Tone ? this : other;
}

const mono = TextStyle(
  fontFamily: 'monospace',
  fontFamilyFallback: ['SF Mono', 'Menlo', 'Consolas', 'Roboto Mono', 'DejaVu Sans Mono'],
  fontSize: 12,
  height: 1.45,
);
const figures = [FontFeature.tabularFigures()];

ThemeData themeOf(Tone t) {
  final b = t.dark ? Brightness.dark : Brightness.light;
  final scheme = ColorScheme.fromSeed(seedColor: t.accent, brightness: b).copyWith(
    primary: t.accent,
    onPrimary: t.onAccent,
    surface: t.surface,
    onSurface: t.ink,
    onSurfaceVariant: t.muted,
    outline: t.line,
    outlineVariant: t.line,
    error: t.bad,
    surfaceContainerHighest: t.track,
    surfaceContainerHigh: t.raised,
    surfaceContainer: t.surface,
    surfaceContainerLow: t.surface,
    secondaryContainer: t.soft,
    onSecondaryContainer: t.ink,
    surfaceTint: Colors.transparent,
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(8));
  const label = TextStyle(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 0);
  OutlineInputBorder edge(Color c, [double w = 1]) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: BorderSide(color: c, width: w),
  );
  final base = Typography.material2021(colorScheme: scheme);
  return ThemeData(
    colorScheme: scheme,
    brightness: b,
    scaffoldBackgroundColor: t.paper,
    canvasColor: t.surface,
    extensions: [t],
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: t.ink.withValues(alpha: 0.05),
    visualDensity: VisualDensity.standard,
    dividerTheme: DividerThemeData(color: t.line, thickness: 1, space: 1),
    textTheme: _even(t.dark ? base.white : base.black).apply(bodyColor: t.ink, displayColor: t.ink),
    iconTheme: IconThemeData(color: t.muted, size: 20),
    appBarTheme: AppBarTheme(
      backgroundColor: t.paper,
      foregroundColor: t.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: t.ink),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: shape,
        elevation: 0,
        textStyle: label,
        minimumSize: const Size(0, 38),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        disabledBackgroundColor: t.track,
        disabledForegroundColor: t.faint,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        side: BorderSide(color: t.line),
        foregroundColor: t.ink,
        backgroundColor: t.surface,
        textStyle: label,
        minimumSize: const Size(0, 38),
        padding: const EdgeInsets.symmetric(horizontal: 14),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: shape,
        foregroundColor: t.accent,
        textStyle: label,
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 12),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: t.muted, shape: shape, minimumSize: const Size(36, 36)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: t.dark ? t.raised : t.surface,
      hintStyle: TextStyle(color: t.faint, fontSize: 13),
      labelStyle: TextStyle(color: t.muted, fontSize: 13),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      border: edge(t.line),
      enabledBorder: edge(t.line),
      focusedBorder: edge(t.accent, 1.5),
      errorBorder: edge(t.bad),
      focusedErrorBorder: edge(t.bad, 1.5),
      errorStyle: TextStyle(color: t.bad, fontSize: 12),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: t.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: t.line),
      ),
      titleTextStyle: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: t.ink),
      contentTextStyle: TextStyle(fontSize: 13.5, color: t.muted, height: 1.4),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: t.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: t.dark ? t.raised : t.ink,
      contentTextStyle: TextStyle(color: t.dark ? t.ink : t.paper, fontSize: 13),
      shape: shape,
      width: 420,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: t.surface,
      indicatorColor: t.soft,
      surfaceTintColor: Colors.transparent,
      height: 62,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => TextStyle(
          fontSize: 11.5,
          fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500,
          color: s.contains(WidgetState.selected) ? t.ink : t.muted,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(size: 22, color: s.contains(WidgetState.selected) ? t.accent : t.muted),
      ),
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: t.ink,
      unselectedLabelColor: t.muted,
      indicatorColor: t.accent,
      dividerColor: t.line,
      tabAlignment: TabAlignment.start,
      labelStyle: label,
      unselectedLabelStyle: label.copyWith(fontWeight: FontWeight.w500),
      labelPadding: const EdgeInsets.symmetric(horizontal: 14),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: t.raised,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shadowColor: Colors.black.withValues(alpha: 0.25),
      textStyle: TextStyle(fontSize: 13, color: t.ink),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: t.line),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? t.onAccent : t.muted),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? t.accent : t.track),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      side: BorderSide(color: t.faint, width: 1.5),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 500),
      decoration: BoxDecoration(color: t.dark ? t.raised : t.ink, borderRadius: BorderRadius.circular(6)),
      textStyle: TextStyle(color: t.dark ? t.ink : t.paper, fontSize: 12),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: const WidgetStatePropertyAll(6),
      radius: const Radius.circular(3),
      thumbColor: WidgetStatePropertyAll(t.faint.withValues(alpha: 0.5)),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: t.accent,
      foregroundColor: t.onAccent,
      elevation: 2,
      highlightElevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      extendedTextStyle: label.copyWith(fontSize: 14),
    ),
  );
}

/// Material spreads small letters apart. Here they sit the way the system font was drawn.
TextTheme _even(TextTheme t) {
  TextStyle? f(TextStyle? s) => s?.copyWith(letterSpacing: 0);
  return t.copyWith(
    displayLarge: f(t.displayLarge),
    displayMedium: f(t.displayMedium),
    displaySmall: f(t.displaySmall),
    headlineLarge: f(t.headlineLarge),
    headlineMedium: f(t.headlineMedium),
    headlineSmall: f(t.headlineSmall),
    titleLarge: f(t.titleLarge),
    titleMedium: f(t.titleMedium),
    titleSmall: f(t.titleSmall),
    bodyLarge: f(t.bodyLarge),
    bodyMedium: f(t.bodyMedium),
    bodySmall: f(t.bodySmall),
    labelLarge: f(t.labelLarge),
    labelMedium: f(t.labelMedium),
    labelSmall: f(t.labelSmall),
  );
}
