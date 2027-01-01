import 'dart:io';

import 'package:aion_launcher/database/app_database.dart';
import 'package:aion_launcher/models/config_models.dart';
import 'package:aion_launcher/services/archive_extraction_service.dart';
import 'package:aion_launcher/services/rom_scanner_service.dart';
import 'package:aion_launcher/services/rom_stager.dart';
import 'package:archive/archive_io.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _psx = SystemConfig(
  id: 'psx',
  name: 'PlayStation',
  shortName: 'PS1',
  folderNames: ['psx'],
  accentColor: Color(0xFF000000),
  supportedExtensions: ['.cue', '.bin', '.chd'],
  defaultEmulatorId: 'x',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('aion_discs'));
  tearDown(() => root.deleteSync(recursive: true));

  File write(String path, [String content = 'x']) => File('${root.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  Future<List<Game>> scan() async {
    final db = AppDatabase.forExecutor(NativeDatabase.memory());
    addTearDown(db.close);
    await RomScannerService().scanDirectory(
      rootRomDirectory: root.path,
      systems: const [_psx],
      database: db,
    );
    return db.select(db.games).get();
  }

  test('a playlist lists the cue sheets, not their tracks', () async {
    for (final d in [1, 2]) {
      write('psx/FF (USA) (Disc $d).cue', 'FILE "FF (USA) (Disc $d).bin"');
      write('psx/FF (USA) (Disc $d).bin');
    }
    final game = (await scan()).single;
    expect(File(game.filePath).readAsLinesSync(), [
      'FF (USA) (Disc 1).cue',
      'FF (USA) (Disc 2).cue',
    ]);
  });

  test('each region gets its own playlist', () async {
    for (final r in ['Japan', 'USA']) {
      write('psx/G ($r) (Disc 1).chd');
      write('psx/G ($r) (Disc 2).chd');
    }
    final games = await scan();
    expect(games.map((g) => g.title), ['G', 'G']);
    final playlists = {
      for (final g in games)
        g.filePath.split('/').last: File(g.filePath).readAsLinesSync(),
    };
    expect(playlists, {
      'G.m3u': ['G (USA) (Disc 1).chd', 'G (USA) (Disc 2).chd'],
      'G (JAPAN).m3u': ['G (Japan) (Disc 1).chd', 'G (Japan) (Disc 2).chd'],
    });
  });

  group('a rescan keeps the entry of a playlist', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase.forExecutor(NativeDatabase.memory()));
    tearDown(() => db.close());

    Future<void> rescan() => RomScannerService().scanDirectory(
      rootRomDirectory: root.path,
      systems: const [_psx],
      database: db,
    );
    Future<List<Game>> games() => db.select(db.games).get();

    /// A favorited `G.m3u` as an earlier version listed [discs].
    Future<void> oldPlaylist(List<String> discs) async {
      for (final d in discs) {
        write('psx/$d');
      }
      write('psx/G.m3u', discs.join('\n'));
      await db.upsertScannedGames([
        GamesCompanion.insert(
          systemId: 'psx',
          title: 'G',
          filePath: '${root.path}/psx/G.m3u',
        ),
      ]);
      await db.toggleFavorite((await games()).single.id, false);
    }

    Future<String> favorite() async =>
        (await games()).singleWhere((g) => g.isFavorite).filePath;

    test('that listed one disc as cue and bin', () async {
      await oldPlaylist(['G (Disc 1).bin', 'G (Disc 1).cue']);
      await rescan();
      expect(await games(), hasLength(1));
      expect(await favorite(), endsWith('G (Disc 1).cue'));
    });

    test('that listed one disc of two regions', () async {
      await oldPlaylist(['G (Japan) (Disc 1).chd', 'G (USA) (Disc 1).chd']);
      await rescan();
      expect(await games(), hasLength(2));
      expect(await favorite(), endsWith('G (Japan) (Disc 1).chd'));
    });

    test('of another region when a region sorting first is added', () async {
      await oldPlaylist(['G (Europe) (Disc 1).chd', 'G (Europe) (Disc 2).chd']);
      write('psx/G (Asia) (Disc 1).chd');
      write('psx/G (Asia) (Disc 2).chd');
      await rescan();
      final kept = await favorite();
      expect(kept, endsWith('G.m3u'));
      expect(File(kept).readAsLinesSync().first, 'G (Europe) (Disc 1).chd');
    });
  });

  test('a partial rescan keeps the entries beside an old playlist', () async {
    final db = AppDatabase.forExecutor(NativeDatabase.memory());
    addTearDown(db.close);
    Future<void> rescan() => RomScannerService().scanDirectory(
      rootRomDirectory: root.path,
      systems: const [_psx],
      database: db,
    );
    write('psx/G (Japan) (Disc 1).chd');
    write('psx/G (USA) (Disc 1).chd');
    write('psx/G.m3u', 'G (Japan) (Disc 1).chd\nG (USA) (Disc 1).chd\n');
    await rescan();
    final locked = Directory('${root.path}/psx/locked')..createSync();

    Process.runSync('chmod', ['000', locked.path]);
    await rescan();
    Process.runSync('chmod', ['755', locked.path]);

    expect(await db.select(db.games).get(), hasLength(2));
  }, testOn: 'posix');

  test('a track file with no cue sheet of its own stays listed', () async {
    write('psx/H (Disc 1).cue', 'FILE "H (Disc 1).bin" BINARY');
    write('psx/H (Disc 1).bin');
    write('psx/H (Disc 1) (Rev 1).bin');
    expect((await scan()).map((g) => g.filePath.split('/').last).toSet(), {
      'H (Disc 1).cue',
      'H (Disc 1) (Rev 1).bin',
    });
  });

  test('no disc file disappears', () async {
    for (final language in ['Fr', 'De']) {
      write('psx/G (Europe) ($language) (Disc 1).chd');
      write('psx/G (Europe) ($language) (Disc 2).chd');
    }
    final games = await scan();
    final listed = [
      for (final g in games)
        if (g.filePath.endsWith('.m3u'))
          ...File(g.filePath).readAsLinesSync()
        else
          g.filePath.split('/').last,
    ];
    expect(listed, hasLength(4));
  });

  test('discs with and without a region tag share a playlist', () async {
    write('psx/G (USA) (Disc 1).chd');
    write('psx/G (Disc 2).chd');
    expect(
      File((await scan()).single.filePath).readAsLinesSync(),
      hasLength(2),
    );
  });

  test('staging copies everything a playlist refers to', () async {
    write('psx/G.m3u', 'D1.cue\n');
    write('psx/D1.cue', 'FILE "D1.bin" BINARY\n');
    write('psx/D1.bin', 'one');
    write('psx/other.bin');
    final stage = Directory('${root.path}/stage');

    final path = await const RomStager().stage('${root.path}/psx/G.m3u', stage);

    expect(path, '${stage.path}/G.m3u');
    expect(File('${stage.path}/D1.cue').existsSync(), isTrue);
    expect(File('${stage.path}/D1.bin').readAsStringSync(), 'one');
    expect(File('${stage.path}/other.bin').existsSync(), isFalse);
  });

  test('staging replaces a same-named, same-sized game', () async {
    final a = write('a/Game.sfc', 'AAAA');
    final b = write('b/Game.sfc', 'BBBB');
    final stage = Directory('${root.path}/stage');

    await const RomStager().stage(a.path, stage);
    final path = await const RomStager().stage(b.path, stage);

    expect(File(path).readAsStringSync(), 'BBBB');
  });

  test('a game over the limit keeps its own path', () async {
    final cue = write('psx/Big.cue', 'FILE "Big.bin" BINARY\n');
    write('psx/Big.bin', 'x' * 100);
    final stage = Directory('${root.path}/stage');

    expect(
      await const RomStager(maxBytes: 50).stage(cue.path, stage),
      cue.path,
    );
  });

  test('zips with the same name do not share a cache', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => '${root.path}/cache',
        );
    String zip(String path, String content) {
      final archive = Archive()..addFile(ArchiveFile.string('g.chd', content));
      return (write(path)..writeAsBytesSync(ZipEncoder().encode(archive))).path;
    }

    final service = ArchiveExtractionService();
    Future<String> extract(String path) async =>
        File(await service.extract(path, ['.chd'])).readAsStringSync();

    expect(await extract(zip('psx/Game.zip', 'psx')), 'psx');
    expect(await extract(zip('saturn/Game.zip', 'saturn')), 'saturn');
    // A replaced zip is extracted again.
    expect(await extract(zip('psx/Game.zip', 'patched')), 'patched');
  });
}
