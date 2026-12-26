// SPDX-License-Identifier: GPL-3.0-or-later
import 'sanitizer.dart';

/// Fields available to a path template.
class TemplateFields {
  const TemplateFields(this.values);

  final Map<String, String> values;

  String? operator [](String key) => values[key];
}

/// A configurable library path template such as
/// `{albumArtist}/{year} - {album}/{track:02} - {title}.{ext}`.
class PathTemplate {
  const PathTemplate(this.template);

  static const defaultTemplate =
      '{albumArtist}/{year} - {album}/{track:02} - {title}.{ext}';

  /// Flat dump into the library root, used when directory layout is disabled.
  static const PathTemplate flatTemplate = PathTemplate('{title}.{ext}');

  static const knownFields = {
    'albumArtist',
    'artist',
    'album',
    'title',
    'track',
    'disc',
    'year',
    'genre',
    'videoId',
    'ext',
  };

  static final _token = RegExp(r'\{(\w+)(?::0?(\d+))?\}');

  final String template;

  /// Unknown `{field}` names, which the settings screen surfaces before saving.
  List<String> unknownFields() {
    final found = <String>{};
    for (final match in _token.allMatches(template)) {
      final name = match.group(1)!;
      if (!knownFields.contains(name)) found.add(name);
    }
    return found.toList()..sort();
  }

  bool get hasExtension => template.contains('{ext}');

  String render(TemplateFields fields, {required String extension}) {
    final rendered = template.replaceAllMapped(_token, (match) {
      final name = match.group(1)!;
      final width = int.tryParse(match.group(2) ?? '');
      var value = name == 'ext' ? extension : fields[name];
      if (value == null || value.trim().isEmpty) {
        value = _fallback(name);
      }
      if (width != null && width > 0) {
        value = value.padLeft(width, '0');
      }
      // A field can itself contain a slash ("AC/DC"); sanitize it as one
      // component before it becomes part of the path.
      return name == 'ext' ? value : sanitizeComponent(value);
    });
    final withExtension = hasExtension
        ? rendered
        : '$rendered.${extension.isEmpty ? 'opus' : extension}';
    return sanitizeRelativePath(withExtension);
  }

  static String _fallback(String field) => switch (field) {
    'albumArtist' || 'artist' => 'Unknown Artist',
    'album' => 'Unknown Album',
    'title' => 'Untitled',
    'track' || 'disc' => '0',
    'year' => 'Unknown Year',
    'genre' => 'Unknown Genre',
    _ => 'Unknown',
  };
}
