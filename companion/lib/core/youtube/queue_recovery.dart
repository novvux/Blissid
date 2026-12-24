// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:drift/drift.dart';

import '../db/app_database.dart';
import 'entry_state.dart';

/// Launch recovery: an entry left in an active state by a crash or kill is
/// never silently re-downloaded. `downloading` rows become failed/interrupted
/// and stay retryable; later stages keep their completed work.
class QueueRecovery {
  const QueueRecovery._();

  static Future<int> recover(AppDatabase db) async {
    return db.transaction(() async {
      final rows =
          await (db.select(db.playlistEntries)..where(
                (t) => t.state.isIn([
                  EntryState.downloading.wireName,
                ]),
              ))
              .get();
      for (final row in rows) {
        final next = recoverState(EntryState.fromWire(row.state));
        await (db.update(db.playlistEntries)
              ..where((t) => t.id.equals(row.id)))
            .write(
              PlaylistEntriesCompanion(
                state: Value(next.wireName),
                errorCode: const Value('interrupted'),
                errorMessage: const Value('Interrupted by app restart'),
                progress: const Value(0),
                updatedAt: Value(DateTime.now()),
              ),
            );
      }
      return rows.length;
    });
  }
}
