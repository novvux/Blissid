// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:blissid_companion/core/metadata/metadata_matcher.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const matcher = MetadataMatcher();
  const daftPunk = RecordingCandidate(
    mbid: 'rec-1',
    title: 'One More Time',
    artist: 'Daft Punk',
    durationMs: 320000,
    album: 'Discovery',
    albumArtist: 'Daft Punk',
    releaseMbid: 'rel-1',
    year: 2001,
  );

  test('an exact title/artist/duration match scores high and is accepted', () {
    final decision = matcher.decide(
      artist: 'Daft Punk',
      title: 'One More Time',
      sourceDurationMs: 320000,
      candidates: const [daftPunk],
    );
    expect(decision.confidence, greaterThan(0.9));
    expect(decision.accepted, isTrue);
    expect(decision.candidate?.album, 'Discovery');
  });

  test('unrelated candidates are rejected', () {
    final decision = matcher.decide(
      artist: 'Aphex Twin',
      title: 'Windowlicker',
      sourceDurationMs: 360000,
      candidates: const [daftPunk],
    );
    expect(decision.accepted, isFalse);
    expect(decision.candidate, isNull);
  });

  test('a duration mismatch lowers the score', () {
    final close = matcher.score(
      artist: 'Daft Punk',
      title: 'One More Time',
      sourceDurationMs: 320000,
      candidate: daftPunk,
    );
    final far = matcher.score(
      artist: 'Daft Punk',
      title: 'One More Time',
      sourceDurationMs: 400000,
      candidate: daftPunk,
    );
    expect(far, lessThan(close));
  });

  test('missing durations are neutral, not fatal', () {
    final decision = matcher.decide(
      artist: 'Daft Punk',
      title: 'One More Time',
      candidates: const [daftPunk],
    );
    expect(decision.accepted, isTrue);
  });

  test('picks the best of several candidates', () {
    const cover = RecordingCandidate(
      mbid: 'rec-2',
      title: 'One More Time (Live)',
      artist: 'Cover Band',
      durationMs: 350000,
    );
    final decision = matcher.decide(
      artist: 'Daft Punk',
      title: 'One More Time',
      sourceDurationMs: 320000,
      candidates: const [cover, daftPunk],
    );
    expect(decision.candidate?.mbid, 'rec-1');
  });
}
