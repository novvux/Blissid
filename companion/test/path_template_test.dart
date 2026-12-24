// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:blissid_companion/core/library/path_template.dart';
import 'package:blissid_companion/core/library/sanitizer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('sanitizeComponent', () {
    test('replaces forbidden characters', () {
      expect(sanitizeComponent('AC/DC: Back?'), 'AC_DC_ Back_');
    });

    test('removes trailing dots and spaces', () {
      expect(sanitizeComponent('Album...  '), 'Album');
    });

    test('prefixes reserved Windows names', () {
      expect(sanitizeComponent('CON'), '_CON');
      expect(sanitizeComponent('lpt1'), '_lpt1');
    });

    test('caps the length', () {
      expect(sanitizeComponent('a' * 400).length, 120);
    });

    test('falls back for empty input', () {
      expect(sanitizeComponent('   '), 'Unknown');
    });
  });

  group('PathTemplate', () {
    const fields = TemplateFields({
      'albumArtist': 'Daft Punk',
      'album': 'Discovery',
      'title': 'One More Time',
      'track': '1',
      'year': '2001',
    });

    test('renders the default template with padding and extension', () {
      const template = PathTemplate(PathTemplate.defaultTemplate);
      expect(
        template.render(fields, extension: 'opus'),
        'Daft Punk/2001 - Discovery/01 - One More Time.opus',
      );
    });

    test('uses fallbacks for missing fields', () {
      const template = PathTemplate(
        '{albumArtist}/{album}/{track:02} - {title}.{ext}',
      );
      expect(
        template.render(const TemplateFields({}), extension: 'm4a'),
        'Unknown Artist/Unknown Album/00 - Untitled.m4a',
      );
    });

    test('appends the extension when the template omits it', () {
      const template = PathTemplate('{artist} - {title}');
      expect(
        template.render(fields, extension: 'mp3'),
        'Unknown Artist - One More Time.mp3',
      );
    });

    test('reports unknown fields', () {
      const template = PathTemplate('{artist}/{mood}/{title}.{ext}');
      expect(template.unknownFields(), ['mood']);
    });

    test('sanitizes each rendered component', () {
      const template = PathTemplate('{albumArtist}/{title}.{ext}');
      final rendered = template.render(
        const TemplateFields({
          'albumArtist': 'AC/DC',
          'title': 'Back: In Black?',
        }),
        extension: 'opus',
      );
      expect(rendered, 'AC_DC/Back_ In Black_.opus');
    });
  });

  test('resolveCollision appends a counter', () {
    final existing = {'song.opus', 'song (2).opus'};
    expect(resolveCollision('song.opus', existing.contains), 'song (3).opus');
    expect(resolveCollision('new.opus', existing.contains), 'new.opus');
  });
}
