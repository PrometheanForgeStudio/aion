import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:workmanager/workmanager.dart';

import '../database/app_database.dart';
import '../library/host_access.dart';
import '../library/library_sync_service.dart';
import '../library/sources/gamenative_source.dart';
import '../services/config_loader_service.dart';
import '../services/data_pack_service.dart';
import '../services/metadata_scraper_service.dart';
import '../services/scrape_worker.dart';

/// Task name for the durable scrape job.
const _scrapeTaskName = 'aion_scrape';

/// Task name for the durable library sync job.
const _syncTaskName = 'aion_library_sync';

/// Input data key for the database file path.
const _dbPathKey = 'dbPath';

/// Input data key for external storage roots (sync only).
const _storageRootsKey = 'storageRoots';

/// Computes the path to the library database using the same default as drift_flutter.
/// This must match the foreground DB location: Documents/aion_library.sqlite.
Future<String> _libraryDatabasePath() async {
  final dir = await getApplicationDocumentsDirectory();
  return p.join(dir.path, 'aion_library.sqlite');
}

/// Computes the external storage roots for GameNative custom games.
/// Mirrors [GameNativeSource._defaultStorageRoots].
Future<List<String>> _computeStorageRoots() async {
  final dirs = await getExternalStorageDirectories();
  if (dirs == null) return const [];
  final roots = <String>{};
  for (final dir in dirs) {
    final i = dir.path.indexOf('/Android/data/');
    if (i > 0) {
      roots.add(dir.path.substring(0, i));
    }
  }
  return roots.toList();
}

/// Unified headless entrypoint invoked by WorkManager in a fresh background isolate.
/// Dispatches to the correct task handler based on [task].
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    switch (task) {
      case _scrapeTaskName:
        return _runScrapeTask(inputData);
      case _syncTaskName:
        return _runSyncTask(inputData);
      default:
        return Future.value(false);
    }
  });
}

/// Runs the scrape job from [inputData].
Future<bool> _runScrapeTask(Map<String, dynamic>? inputData) async {
  final path = inputData?[_dbPathKey] as String?;
  if (path == null || path.isEmpty) return Future.value(false);

  final db = AppDatabase.forExecutor(NativeDatabase(File(path)));
  try {
    var systems = await ConfigLoaderService.loadSystems();
    final root = await db.getSetting('root_rom_path');
    if (root != null) {
      final emulators = await ConfigLoaderService.loadEmulators();
      systems = DataPackService.merge(
        systems: systems,
        emulators: emulators,
        packs: await DataPackService().loadPacks(
          romRoot: root,
          database: db,
          builtInSystems: systems,
          builtInEmulators: emulators,
        ),
      ).systems;
    }
    final worker = ScrapeWorker(
      database: db,
      scraper: MetadataScraperService(),
      systems: systems,
    );
    await worker.run();
  } finally {
    await db.close();
  }
  return Future.value(true);
}

/// Runs the library sync job from [inputData].
Future<bool> _runSyncTask(Map<String, dynamic>? inputData) async {
  final dbPath = inputData?[_dbPathKey] as String?;
  final storageRoots = (inputData?[_storageRootsKey] as List?)?.cast<String>() ?? const [];

  if (dbPath == null || dbPath.isEmpty) return Future.value(false);

  final db = AppDatabase.forExecutor(NativeDatabase(File(dbPath)));
  try {
    final root = await db.getSetting('root_rom_path');

    final host = HostAccess(platformKey: 'android');
    final sources = defaultLibrarySources(
      host,
      romRoot: () async => root,
      gameNativeCustomFolder: () async =>
          db.getSetting(GameNativeSource.customFolderSettingKey),
      storageRoots: () async => storageRoots,
    );

    await LibrarySyncService().sync(sources, db);
  } finally {
    await db.close();
  }
  return Future.value(true);
}

/// Durable background scrape enqueue.
Future<void> startBackgroundScrape() async {
  final dbPath = await _libraryDatabasePath();

  await Workmanager().initialize(callbackDispatcher);
  await Workmanager().registerOneOffTask(
    _scrapeTaskName,
    _scrapeTaskName,
    inputData: {_dbPathKey: dbPath},
    initialDelay: const Duration(seconds: 30),
    constraints: Constraints(networkType: NetworkType.connected),
    existingWorkPolicy: ExistingWorkPolicy.replace,
    backoffPolicy: BackoffPolicy.exponential,
    backoffPolicyDelay: const Duration(seconds: 30),
    foregroundServiceConfig: ForegroundServiceConfig(
      notificationTitle: 'AION Artwork Scraper',
      notificationText: 'Fetching box art & metadata...',
      notificationChannelId: 'aion_scrape',
      notificationChannelName: 'Artwork Scraper',
    ),
  );
}

/// Cancel the pending/running background scrape job.
Future<void> cancelBackgroundScrape() async {
  await Workmanager().cancelByUniqueName(_scrapeTaskName);
}

/// Durable background library sync enqueue.
Future<void> startBackgroundLibrarySync() async {
  final dbPath = await _libraryDatabasePath();
  final storageRoots = await _computeStorageRoots();

  await Workmanager().initialize(callbackDispatcher);
  await Workmanager().registerOneOffTask(
    _syncTaskName,
    _syncTaskName,
    inputData: {
      _dbPathKey: dbPath,
      _storageRootsKey: storageRoots,
    },
    initialDelay: const Duration(seconds: 10),
    constraints: Constraints(networkType: NetworkType.notRequired),
    existingWorkPolicy: ExistingWorkPolicy.keep,
  );
}

/// Cancel the pending/running background library sync job.
Future<void> cancelBackgroundLibrarySync() async {
  await Workmanager().cancelByUniqueName(_syncTaskName);
}

/// Durable background enqueue for library sync, injectable so tests can swap in a no-op.
class BackgroundLibrarySyncService {
  Future<void> start() => startBackgroundLibrarySync();
  Future<void> cancel() => cancelBackgroundLibrarySync();
}

final backgroundLibrarySyncServiceProvider =
    Provider<BackgroundLibrarySyncService>((ref) => BackgroundLibrarySyncService());

/// Pure sync function used by the headless callback and tests.
/// Opens the database at [dbPath], builds sources from [host] + [storageRoots],
/// runs sync, closes DB.
Future<SyncReport> runLibrarySyncInBackground({
  required String dbPath,
  required List<String> storageRoots,
  required String? rootRomPath,
  required HostAccess host,
}) async {
  final db = AppDatabase.forExecutor(NativeDatabase(File(dbPath)));
  try {
    final sources = defaultLibrarySources(
      host,
      romRoot: () async => rootRomPath,
      gameNativeCustomFolder: () async => null,
      storageRoots: () async => storageRoots,
    );
    final report = await LibrarySyncService().sync(sources, db);
    return report;
  } finally {
    await db.close();
  }
}