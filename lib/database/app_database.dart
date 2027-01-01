import 'dart:io';

import 'dart:io' show File;

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path/path.dart' as p;

part 'app_database.g.dart';

class Games extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get systemId => text()();
  TextColumn get title => text()();
  TextColumn get filePath => text().unique()();
  TextColumn get coverPath => text().nullable()();
  TextColumn get releaseYear => text().withDefault(const Constant('Unknown'))();
  TextColumn get developer =>
      text().withDefault(const Constant('Unknown Studio'))();
  TextColumn get synopsis => text().withDefault(
    const Constant(
      'No synopsis available. Run the Artwork Scraper or launch to play.',
    ),
  )();
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();
  IntColumn get playCount => integer().withDefault(const Constant(0))();
  DateTimeColumn get lastPlayedAt => dateTime().nullable()();
  TextColumn get emulatorOverrideId => text().nullable()();

  /// Which [LibrarySource] produced the row: `roms` for scanned ROMs, or a
  /// store id such as `steam`, `epic`, `gog`.
  TextColumn get sourceId => text().withDefault(const Constant('roms'))();

  /// Id inside the source (Steam app id, Epic app name, GOG game id).
  /// Null for ROMs, which are identified by [filePath].
  TextColumn get externalId => text().nullable()();

  /// What starts a store game: a URI (`steam://rungameid/1`) or an
  /// executable path. Null for ROMs.
  TextColumn get launchTarget => text().nullable()();

  /// False once a source stops reporting the game (uninstalled, drive
  /// unplugged). The row is kept so favorites, play counts and collections
  /// survive a reinstall.
  BoolColumn get isInstalled => boolean().withDefault(const Constant(true))();
}

class AppSettings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

class Collections extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

class CollectionGames extends Table {
  IntColumn get collectionId =>
      integer().references(Collections, #id, onDelete: KeyAction.cascade)();
  IntColumn get gameId =>
      integer().references(Games, #id, onDelete: KeyAction.cascade)();

  @override
  Set<Column> get primaryKey => {collectionId, gameId};
}

/// `Games.sourceId` of GameNative games, shared with the scraper: the only store
/// source whose games can come without artwork that the scraper should fill.
const gameNativeSourceId = 'gamenative';

/// `Games.sourceId` of scanned ROMs.
const romsSourceId = 'roms';

/// Settings key holding the emulator/core chosen for every game of a system.
String systemEmulatorSettingKey(String systemId) => 'emulator_$systemId';

@DriftDatabase(tables: [Games, AppSettings, Collections, CollectionGames])
class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(driftDatabase(name: 'aion_library'));

  /// For tests (e.g. `NativeDatabase.memory()`).
  AppDatabase.forExecutor(super.executor);

  @override
  int get schemaVersion => 3;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => m.createAll(),
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.createTable(collections);
        await m.createTable(collectionGames);
      }
      if (from < 3) {
        await m.addColumn(games, games.sourceId);
        await m.addColumn(games, games.externalId);
        await m.addColumn(games, games.launchTarget);
        await m.addColumn(games, games.isInstalled);
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  // ---- custom collections ----
  Stream<List<Collection>> watchCollections() => (select(
    collections,
  )..orderBy([(t) => OrderingTerm(expression: t.name)])).watch();

  /// collectionId -> game ids
  Stream<Map<int, Set<int>>> watchCollectionMembers() =>
      select(collectionGames).watch().map((rows) {
        final map = <int, Set<int>>{};
        for (final r in rows) {
          map.putIfAbsent(r.collectionId, () => {}).add(r.gameId);
        }
        return map;
      });

  Future<int> createCollection(String name) =>
      into(collections).insert(CollectionsCompanion.insert(name: name));

  Future<void> deleteCollection(int id) =>
      (delete(collections)..where((t) => t.id.equals(id))).go();

  Future<void> setGameInCollection(
    int collectionId,
    int gameId,
    bool member,
  ) async {
    if (member) {
      await into(collectionGames).insertOnConflictUpdate(
        CollectionGamesCompanion.insert(
          collectionId: collectionId,
          gameId: gameId,
        ),
      );
    } else {
      await (delete(collectionGames)..where(
            (t) =>
                t.collectionId.equals(collectionId) & t.gameId.equals(gameId),
          ))
          .go();
    }
  }

  /// Games to show: ROMs plus store games that are still installed.
  Stream<List<Game>> watchAllGames() {
    return (select(games)
          ..where((t) => t.isInstalled.equals(true))
          ..orderBy([
            (t) =>
                OrderingTerm(expression: t.isFavorite, mode: OrderingMode.desc),
            (t) => OrderingTerm(expression: t.title, mode: OrderingMode.asc),
          ]))
        .watch();
  }

  /// A cover the scan didn't find (one saved outside the ROM folder) is kept
  /// while its file exists.
  Future<void> upsertScannedGames(List<GamesCompanion> entries) async {
    await _dropMissingCovers([for (final e in entries) e.filePath.value]);
    await batch((b) {
      for (final entry in entries) {
        b.insert(
          games,
          entry,
          onConflict: DoUpdate(
            (old) => GamesCompanion(
              title: entry.title,
              systemId: entry.systemId,
              coverPath: entry.coverPath.value == null
                  ? const Value.absent()
                  : entry.coverPath,
            ),
            target: [games.filePath],
          ),
        );
      }
    });
  }

  /// Points a game's row at another file, keeping its favorite, play count
  /// and collections. Does nothing if [to] already has a row.
  Future<void> moveGame(String from, String to) async {
    final taken = await (select(
      games,
    )..where((t) => t.filePath.equals(to))).get();
    if (taken.isNotEmpty) return;
    await (update(games)..where((t) => t.filePath.equals(from))).write(
      GamesCompanion(filePath: Value(to)),
    );
  }

  /// Removes ROM rows whose file is gone. Store games are left alone: they
  /// are reconciled by [markSourceGamesMissing].
  ///
  /// With [scannedSystemIds], a game of any other system is kept while its file
  /// exists: its data pack is off, and its favorites and play count must
  /// survive until it is back. Games under [unreadableDirs] are always kept,
  /// because the scan could not tell whether they are still there.
  Future<void> deleteMissingGames(
    Set<String> validFilePaths, {
    Set<String>? scannedSystemIds,
    Set<String> unreadableDirs = const {},
  }) async {
    final query = select(games)..where((t) => t.sourceId.equals(romsSourceId));
    final stale = [
      for (final g in await query.get())
        if (!validFilePaths.contains(g.filePath) &&
            !unreadableDirs.any(
              (d) =>
                  p.isWithin(d, g.filePath) ||
                  // A playlist sits above the folder holding its discs.
                  (g.filePath.endsWith('.m3u') &&
                      p.isWithin(p.dirname(g.filePath), d)),
            ) &&
            (scannedSystemIds == null ||
                scannedSystemIds.contains(g.systemId) ||
                !File(g.filePath).existsSync()))
          g.id,
    ];
    await batch((b) {
      for (final id in stale) {
        b.deleteWhere(games, (t) => t.id.equals(id));
      }
    });
  }

  /// Inserts new store games and refreshes known ones (matched by source and
  /// external id). User data (favorite, play count, override, scraped
  /// metadata) is never overwritten; a source's cover only fills an empty one,
  /// and an uninstalled game that is reported again becomes installed.
  Future<void> upsertSourceGames(List<GamesCompanion> entries) async {
    await _dropMissingCovers([for (final e in entries) e.filePath.value]);
    await batch((b) {
      for (final entry in entries) {
        b.insert(
          games,
          entry,
          onConflict: DoUpdate<$GamesTable, Game>(
            (old) => GamesCompanion.custom(
              title: Variable(entry.title.value),
              systemId: Variable(entry.systemId.value),
              launchTarget: Variable(entry.launchTarget.value),
              isInstalled: const Constant(true),
              coverPath: coalesce([
                old.coverPath,
                Variable<String>(entry.coverPath.value),
              ]),
            ),
            target: [games.filePath],
          ),
        );
      }
    });
  }

  /// Forgets cover files that no longer exist (a renamed game folder or
  /// image), so the source or the scraper can fill them again.
  Future<void> _dropMissingCovers(List<String> filePaths) async {
    // Filtered here rather than with `IN`: a large library has more paths
    // than SQLite accepts as variables.
    final wanted = filePaths.toSet();
    final rows = await (select(
      games,
    )..where((t) => t.coverPath.isNotNull())).get();
    for (final game in rows.where((g) => wanted.contains(g.filePath))) {
      final cover = game.coverPath!;
      if (cover.startsWith('http') || File(cover).existsSync()) continue;
      await (update(games)..where((t) => t.id.equals(game.id))).write(
        const GamesCompanion(coverPath: Value(null)),
      );
    }
  }

  /// Flags [sourceId]'s games that are not in [presentExternalIds] as not
  /// installed. Returns how many rows changed.
  Future<int> markSourceGamesMissing(
    String sourceId,
    Set<String> presentExternalIds,
  ) {
    final stmt = update(games)
      ..where((t) => t.sourceId.equals(sourceId) & t.isInstalled.equals(true));
    if (presentExternalIds.isNotEmpty) {
      stmt.where((t) => t.externalId.isNotIn(presentExternalIds));
    }
    return stmt.write(const GamesCompanion(isInstalled: Value(false)));
  }

  Future<void> updateScrapedMetadata({
    required int gameId,
    String? coverPath,
    String? releaseYear,
    String? developer,
    String? synopsis,
  }) async {
    await (update(games)..where((t) => t.id.equals(gameId))).write(
      GamesCompanion(
        coverPath: coverPath != null ? Value(coverPath) : const Value.absent(),
        releaseYear: releaseYear != null
            ? Value(releaseYear)
            : const Value.absent(),
        developer: developer != null ? Value(developer) : const Value.absent(),
        synopsis: synopsis != null ? Value(synopsis) : const Value.absent(),
      ),
    );
  }

  Future<void> toggleFavorite(int gameId, bool currentStatus) async {
    await (update(games)..where((t) => t.id.equals(gameId))).write(
      GamesCompanion(isFavorite: Value(!currentStatus)),
    );
  }

  Future<void> setEmulatorOverride(int gameId, String? emulatorId) async {
    await (update(games)..where((t) => t.id.equals(gameId))).write(
      GamesCompanion(emulatorOverrideId: Value(emulatorId)),
    );
  }

  Future<void> setSystemEmulator(String systemId, String? emulatorId) async {
    final key = systemEmulatorSettingKey(systemId);
    if (emulatorId == null) {
      await (delete(appSettings)..where((t) => t.key.equals(key))).go();
    } else {
      await setSetting(key, emulatorId);
    }
  }

  Future<void> recordGameLaunch(int gameId, int currentPlayCount) async {
    await (update(games)..where((t) => t.id.equals(gameId))).write(
      GamesCompanion(
        playCount: Value(currentPlayCount + 1),
        lastPlayedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<String?> getSetting(String key) async {
    final row = await (select(
      appSettings,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Stream<String?> watchSetting(String key) =>
      (select(appSettings)..where((t) => t.key.equals(key))).watch().map(
        (rows) => rows.isEmpty ? null : rows.first.value,
      );

  Future<void> deleteSetting(String key) async {
    await (delete(appSettings)..where((t) => t.key.equals(key))).go();
  }

  Future<void> setSetting(String key, String value) async {
    await into(appSettings).insertOnConflictUpdate(
      AppSettingsCompanion(key: Value(key), value: Value(value)),
    );
  }
}
