// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:blissid_companion/core/lyrics/lrclib_result.dart';
import 'package:blissid_companion/core/lyrics/lyrics_matcher.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const matcher = LyricsMatcher();
  const result = LrclibResult(
    id: 1,
    trackName: 'One More Time',
    artistName: 'Daft Punk',
    albumName: 'Discovery',
    durationSec: 320,
    plainLyrics: 'One more time',
    syncedLyrics: '[00:12.00] One more time',
  );

  test('accepts a matching candidate with close duration', () {
    final match = matcher.best(
      artist: 'Daft Punk',
      title: 'One More Time',
      durationSec: 320,
      candidates: const [result],
    );
    expect(match, isNotNull);
    expect(match!.synced, isTrue);
    expect(match.text, contains('[00:12.00]'));
  });

  test('rejects a candidate whose duration is off by more than five seconds', () {
    final match = matcher.best(
      artist: 'Daft Punk',
      title: 'One More Time',
      durationSec: 400,
      candidates: const [result],
    );
    expect(match, isNull);
  });

  test('rejects a candidate with a different artist and title', () {
    final match = matcher.best(
      artist: 'Aphex Twin',
      title: 'Windowlicker',
      durationSec: 320,
      candidates: const [result],
    );
    expect(match, isNull);
  });

  test('prefers the synced text when present', () {
    const plainOnly = LrclibResult(
      id: 2,
      trackName: 'One More Time',
      artistName: 'Daft Punk',
      durationSec: 320,
      plainLyrics: 'plain only',
    );
    final match = matcher.best(
      artist: 'Daft Punk',
      title: 'One More Time',
      durationSec: 320,
      candidates: const [plainOnly],
    );
    expect(match!.synced, isFalse);
    expect(match.text, 'plain only');
  });

  test('ignores candidates without lyrics', () {
    const empty = LrclibResult(
      id: 3,
      trackName: 'One More Time',
      artistName: 'Daft Punk',
      durationSec: 320,
    );
    expect(
      matcher.best(
        artist: 'Daft Punk',
        title: 'One More Time',
        durationSec: 320,
        candidates: const [empty],
      ),
      isNull,
    );
  });
}
