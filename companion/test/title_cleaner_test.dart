// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:blissid_companion/core/metadata/title_cleaner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const cleaner = TitleCleaner();

  test('splits Artist - Title and drops official-video noise', () {
    final result = cleaner.clean('Daft Punk - One More Time (Official Video)');
    expect(result.artist, 'Daft Punk');
    expect(result.title, 'One More Time');
  });

  test('strips bracketed and trailing noise', () {
    final result = cleaner.clean('Nightcall [HD] (Lyrics) | Official Audio');
    expect(result.title, 'Nightcall');
  });

  test('trusts a Topic channel as the artist', () {
    final result = cleaner.clean('One More Time', uploader: 'Daft Punk - Topic');
    expect(result.artist, 'Daft Punk');
    expect(result.title, 'One More Time');
  });

  test('normalizes feat variants', () {
    final result = cleaner.clean('Get Lucky (ft. Pharrell Williams)');
    expect(result.title.toLowerCase(), contains('pharrell'));
    expect(result.featured.join(' ').toLowerCase(), contains('pharrell'));
  });

  test('removes a leading track number', () {
    final result = cleaner.clean('01 - Around the World');
    expect(result.title, 'Around the World');
  });

  test('falls back to the raw title when cleaning empties it', () {
    final result = cleaner.clean('(Official Video)');
    expect(result.title, isNotEmpty);
  });
}
