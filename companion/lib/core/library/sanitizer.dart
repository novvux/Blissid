// SPDX-License-Identifier: GPL-3.0-or-later

const _reservedWindowsNames = {
  'CON', 'PRN', 'AUX', 'NUL', //
  'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9',
  'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9',
};

/// Makes one path component safe on every supported platform: no forbidden
/// characters, no reserved Windows names, no trailing dots or spaces, and a
/// hard length cap.
String sanitizeComponent(String input, {int maxLength = 120}) {
  var value = input
      .replaceAll(RegExp(r'[\x00-\x1F\x7F<>:"/\\|?*]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  value = value.replaceAll(RegExp(r'[. ]+$'), '');
  if (value.isEmpty) return 'Unknown';
  if (_reservedWindowsNames.contains(value.toUpperCase())) {
    value = '_$value';
  }
  if (value.length > maxLength) {
    value = value.substring(0, maxLength).trimRight();
    value = value.replaceAll(RegExp(r'[. ]+$'), '');
    if (value.isEmpty) value = 'Unknown';
  }
  return value;
}

/// Sanitizes every component of a relative path while keeping the separators.
String sanitizeRelativePath(String relativePath) {
  final parts = relativePath
      .split('/')
      .where((part) => part.isNotEmpty)
      .map((part) => sanitizeComponent(part))
      .toList();
  return parts.join('/');
}

/// Adds ` (2)`, ` (3)`… to a file name until it no longer collides.
String resolveCollision(String fileName, bool Function(String) exists) {
  if (!exists(fileName)) return fileName;
  final dot = fileName.lastIndexOf('.');
  final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
  final extension = dot > 0 ? fileName.substring(dot) : '';
  for (var index = 2; index < 1000; index++) {
    final candidate = '$stem ($index)$extension';
    if (!exists(candidate)) return candidate;
  }
  return fileName;
}
