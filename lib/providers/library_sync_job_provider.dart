import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../library/library_sync_service.dart';
import '../providers/app_providers.dart';
import '../services/background_jobs.dart';

/// Snapshot of one sync run shown by callers that wait on it.
class LibrarySyncRunState {
  final bool isRunning;
  final SyncReport? report;
  final Object? error;

  const LibrarySyncRunState({this.isRunning = false, this.report, this.error});

  LibrarySyncRunState copyWith({bool? isRunning, SyncReport? report, Object? error}) =>
      LibrarySyncRunState(
        isRunning: isRunning ?? this.isRunning,
        report: report ?? this.report,
        error: error ?? this.error,
      );
}

/// Runs the library sync in-process for instant feedback and keeps a durable
/// WorkManager job as a fallback that survives process death. The fallback is
/// cancelled once the in-process run finishes; if the app is killed mid-run the
/// job keeps going and the next launch reconciles the same store games.
class LibrarySyncJobController extends Notifier<LibrarySyncRunState> {
  bool _running = false;

  @override
  LibrarySyncRunState build() => const LibrarySyncRunState();

  Future<void> sync() async {
    if (_running) return;
    _running = true;
    state = state.copyWith(isRunning: true, error: null);

    // Durable fallback; cancelled when the in-process run settles.
    final background = ref.read(backgroundLibrarySyncServiceProvider);
    try {
      await background.start();
    } catch (_) {
      // Scheduling is best-effort; the in-process run still proceeds.
    }

    final db = ref.read(databaseProvider);
    final sources = ref.read(librarySourcesProvider);
    try {
      final report = await ref.read(librarySyncServiceProvider).sync(sources, db);
      state = state.copyWith(isRunning: false, report: report);
    } catch (e) {
      state = state.copyWith(isRunning: false, error: e);
    } finally {
      _running = false;
      try {
        await background.cancel();
      } catch (_) {}
    }
  }

  /// Durable job only: a sync that keeps going after the app is closed.
  Future<void> enqueue() async {
    try {
      await ref.read(backgroundLibrarySyncServiceProvider).start();
    } catch (_) {
      // Scheduling is best-effort.
    }
  }
}

final librarySyncJobProvider = NotifierProvider<LibrarySyncJobController, LibrarySyncRunState>(
  LibrarySyncJobController.new,
);