// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:material_ui/material_ui.dart';

const seedColor = Color(0xFF3B6E69);

ThemeData buildTheme(Brightness brightness) => ThemeData(
  colorScheme: ColorScheme.fromSeed(
    seedColor: seedColor,
    brightness: brightness,
  ),
  useMaterial3: true,
  visualDensity: VisualDensity.standard,
  cardTheme: const CardThemeData(clipBehavior: Clip.antiAlias),
);
