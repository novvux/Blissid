// SPDX-License-Identifier: GPL-3.0-or-later

/// Per-entry pipeline states. The first group is ordered: each stage only
/// advances after the previous one succeeded. The second group is terminal.
enum EntryState {
  resolved,
  queued,
  downloading,
  downloaded,
  probed,
  metadataMatched,
  tagged,
  lyricsMatched,
  done,
  unavailable,
  private,
  ageRestricted,
  geoBlocked,
  live,
  noAudio,
  downloadFailed,
  tagFailed,
  failed;

  String get wireName => switch (this) {
    EntryState.metadataMatched => 'metadata_matched',
    EntryState.lyricsMatched => 'lyrics_matched',
    EntryState.ageRestricted => 'age_restricted',
    EntryState.geoBlocked => 'geo_blocked',
    EntryState.noAudio => 'no_audio',
    EntryState.downloadFailed => 'download_failed',
    EntryState.tagFailed => 'tag_failed',
    _ => name,
  };

  static EntryState fromWire(String value) {
    for (final state in EntryState.values) {
      if (state.wireName == value) return state;
    }
    return EntryState.failed;
  }

  bool get isFailure => switch (this) {
    EntryState.unavailable ||
    EntryState.private ||
    EntryState.ageRestricted ||
    EntryState.geoBlocked ||
    EntryState.live ||
    EntryState.noAudio ||
    EntryState.downloadFailed ||
    EntryState.tagFailed ||
    EntryState.failed => true,
    _ => false,
  };

  bool get isTerminal => this == EntryState.done || isFailure;

  bool get isActive =>
      this == EntryState.downloading ||
      this == EntryState.downloaded ||
      this == EntryState.probed ||
      this == EntryState.metadataMatched ||
      this == EntryState.tagged ||
      this == EntryState.lyricsMatched;

  /// Position in the happy-path pipeline, or null for terminal states.
  int? get stage => switch (this) {
    EntryState.resolved => 0,
    EntryState.queued => 1,
    EntryState.downloading => 2,
    EntryState.downloaded => 3,
    EntryState.probed => 4,
    EntryState.metadataMatched => 5,
    EntryState.tagged => 6,
    EntryState.lyricsMatched => 7,
    EntryState.done => 8,
    _ => null,
  };

  /// The stage a resumed entry should continue from. A file that exists on disk
  /// lets us skip the download; the orchestrator checks that separately.
  EntryState get resumeFrom => this;

  String get label => switch (this) {
    EntryState.resolved => 'Resolved',
    EntryState.queued => 'Queued',
    EntryState.downloading => 'Downloading',
    EntryState.downloaded => 'Downloaded',
    EntryState.probed => 'Probed',
    EntryState.metadataMatched => 'Metadata matched',
    EntryState.tagged => 'Tagged',
    EntryState.lyricsMatched => 'Lyrics matched',
    EntryState.done => 'Done',
    EntryState.unavailable => 'Unavailable',
    EntryState.private => 'Private',
    EntryState.ageRestricted => 'Age restricted',
    EntryState.geoBlocked => 'Geo blocked',
    EntryState.live => 'Live',
    EntryState.noAudio => 'No audio',
    EntryState.downloadFailed => 'Download failed',
    EntryState.tagFailed => 'Tagging failed',
    EntryState.failed => 'Failed',
  };
}

/// The only allowed moves. Forward stages may skip ahead when resuming, but a
/// terminal success can never go back to downloading.
bool canTransition(EntryState from, EntryState to) {
  if (from == to) return true;
  if (from == EntryState.done) return false;
  if (to == EntryState.queued) {
    // Retry of a failure or a cancelled download.
    return from.isFailure ||
        from == EntryState.resolved ||
        from == EntryState.downloading;
  }
  if (to.isFailure) {
    // A failure can interrupt any non-done stage.
    return from != EntryState.done;
  }
  final fromStage = from.stage;
  final toStage = to.stage;
  if (fromStage == null || toStage == null) return false;
  // Only forward, and only to a later stage.
  return toStage > fromStage;
}

/// Rows left in an active state by a crash or kill. Downloads are the only
/// stage that cannot be resumed safely, so they become failed/interrupted.
/// Later stages resume from their last completed step instead.
EntryState recoverState(EntryState state) {
  if (state == EntryState.downloading) return EntryState.failed;
  return state;
}
