import 'dart:io';

import 'package:aion_launcher/database/app_database.dart';
import 'package:aion_launcher/library/host_access.dart';
import 'package:drift/drift.dart' show Value;
import 'package:aion_launcher/services/background_jobs.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// In-memory machine: files by path, directories derived from them.
class FakeHost {
  final files = <String, String>{};
  final dirs = <String>{};
  final started = <List<Object?>>[];
  ProcessResult Function(String exe, List<String> args)? onRun;

  HostAccess build(String platform, {Map<String, String> env = const {}}) =>
      HostAccess(
        platformKey: platform,
        environment: env,
        readText: (path) async => files[path],
        listFiles: (dir) async => [
          for (final f in files.keys)
            if (_parent(f, platform) == dir) f,
        ],
        listDirs: (dir) async => [
          for (final d in dirs)
            if (_parent(d, platform) == dir) d,
        ],
        dirExists: (dir) async => dirs.contains(dir),
        fileExists: (file) => files.containsKey(file),
        run: (exe, args) async =>
            onRun?.call(exe, args) ?? ProcessResult(0, 1, '', ''),
        start: (exe, args, cwd) async => started.add([exe, args, cwd]),
      );

  static String _parent(String path, String platform) {
    final sep = platform == 'windows' ? r'\' : '/';
    final i = path.lastIndexOf(sep);
    return i < 0 ? '' : path.substring(0, i);
  }
}

String acf({required String id, required String name, String flags = '4'}) =>
    '''
"AppState"
{
\t"appid"\t\t"$id"
\t"name"\t\t"$name"
\t"StateFlags"\t\t"$flags"
\t"installdir"\t\t"x"
}
''';

void main() {
  late File dbFile;
  late String dbPath;
  late FakeHost host;

  setUp(() {
    dbFile = File('${Directory.systemTemp.createTempSync('aion_bg_sync').path}/aion.db');
    dbPath = dbFile.path;
    host = FakeHost();
  });

  tearDown(() async {
    try {
      await dbFile.delete(recursive: true);
    } catch (_) {}
  });

  Future<AppDatabase> openDb() async => AppDatabase.forExecutor(NativeDatabase(dbFile));

  Future<void> seedSteamApp(String appId, String name, {bool favorite = false}) async {
    final db = await openDb();
    try {
      final row = await db.into(db.games).insert(
        GamesCompanion.insert(
          sourceId: const Value('steam'),
          externalId: Value(appId),
          title: name,
          systemId: 'steam',
          launchTarget: Value('steam://rungameid/$appId'),
          filePath: 'steam:$appId',
          isInstalled: Value(true),
        ),
      );
      if (favorite) {
        await db.toggleFavorite(row, false);
      }
    } finally {
      await db.close();
    }
  }

  Future<List<Game>> readGames() async {
    final db = await openDb();
    try {
      final games = await db.select(db.games).get();
      return games;
    } finally {
      await db.close();
    }
  }

  test('runLibrarySyncInBackground upserts games from a fake Steam source', () async {
    // Mock Steam's libraryfolders.vdf and appmanifest_123.acf
    const lib = '/home/me/.local/share/Steam';
    host.dirs.add(lib);
    host.dirs.add('$lib/steamapps');
    host.files['$lib/steamapps/libraryfolders.vdf'] = '''
"libraryfolders"
{
\t"0" { "path" "$lib" "label" "" }
}
''';
    host.files['$lib/steamapps/appmanifest_123.acf'] = acf(id: '123', name: 'Counter-Strike 2');
    host.files['$lib/steamapps/appmanifest_456.acf'] = acf(id: '456', name: 'Dota 2');

    // Run the background sync body with the fake host.
    await runLibrarySyncInBackground(
      dbPath: dbPath,
      storageRoots: const [],
      rootRomPath: null,
      host: host.build('linux', env: {'HOME': '/home/me'}),
    );

    final games = await readGames();
    expect(games.length, 2);
    final cs2 = games.firstWhere((g) => g.externalId == '123');
    expect(cs2.title, 'Counter-Strike 2');
    expect(cs2.sourceId, 'steam');
    expect(cs2.launchTarget, 'steam://rungameid/123');
    expect(cs2.isInstalled, isTrue);
  });

  test('runLibrarySyncInBackground flags missing games uninstalled', () async {
    // Pre-seed a game that the source won't report.
    await seedSteamApp('999', 'Old Game', favorite: true);

    // Mock a source that only returns one game.
    const lib = '/home/me/.local/share/Steam';
    host.dirs.add(lib);
    host.dirs.add('$lib/steamapps');
    host.files['$lib/steamapps/libraryfolders.vdf'] = '''
"libraryfolders"
{
\t"0" { "path" "$lib" "label" "" }
}
''';
    host.files['$lib/steamapps/appmanifest_111.acf'] = acf(id: '111', name: 'New Game');

    await runLibrarySyncInBackground(
      dbPath: dbPath,
      storageRoots: const [],
      rootRomPath: null,
      host: host.build('linux', env: {'HOME': '/home/me'}),
    );

    final games = await readGames();
    expect(games.length, 2);
    final old = games.firstWhere((g) => g.externalId == '999');
    expect(old.isInstalled, isFalse);
    expect(old.isFavorite, isTrue); // favorites preserved
    final fresh = games.firstWhere((g) => g.externalId == '111');
    expect(fresh.isInstalled, isTrue);
  });

  test('runLibrarySyncInBackground tolerates an empty host', () async {
    // Android is the background job's platform: only GameNative is supported
    // there, and an empty host must not throw or invent games.
    final report = await runLibrarySyncInBackground(
      dbPath: dbPath,
      storageRoots: const [],
      rootRomPath: null,
      host: host.build('android'),
    );
    expect(report.failures, isEmpty);
    expect(await readGames(), isEmpty);
  });

}
