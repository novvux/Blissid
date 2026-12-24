// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:blissid_companion/core/youtube/entry_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the pipeline only moves forward', () {
    expect(canTransition(EntryState.queued, EntryState.downloading), isTrue);
    expect(canTransition(EntryState.downloading, EntryState.downloaded), isTrue);
    expect(canTransition(EntryState.probed, EntryState.tagged), isTrue);
    expect(canTransition(EntryState.downloaded, EntryState.queued), isFalse);
    expect(canTransition(EntryState.done, EntryState.downloading), isFalse);
  });

  test('failures interrupt any unfinished stage and can be retried', () {
    expect(canTransition(EntryState.downloading, EntryState.private), isTrue);
    expect(
      canTransition(EntryState.downloading, EntryState.downloadFailed),
      isTrue,
    );
    expect(canTransition(EntryState.tagged, EntryState.tagFailed), isTrue);
    expect(canTransition(EntryState.private, EntryState.queued), isTrue);
    expect(canTransition(EntryState.done, EntryState.failed), isFalse);
  });

  test('wire names round-trip', () {
    for (final state in EntryState.values) {
      expect(EntryState.fromWire(state.wireName), state);
    }
    expect(EntryState.fromWire('metadata_matched'), EntryState.metadataMatched);
    expect(EntryState.fromWire('nonsense'), EntryState.failed);
  });

  test('recovery only fails an interrupted download', () {
    expect(recoverState(EntryState.downloading), EntryState.failed);
    expect(recoverState(EntryState.probed), EntryState.probed);
    expect(recoverState(EntryState.tagged), EntryState.tagged);
    expect(recoverState(EntryState.done), EntryState.done);
  });

  test('terminal states are recognized', () {
    expect(EntryState.done.isTerminal, isTrue);
    expect(EntryState.unavailable.isTerminal, isTrue);
    expect(EntryState.queued.isTerminal, isFalse);
    expect(EntryState.downloading.isActive, isTrue);
  });
}
