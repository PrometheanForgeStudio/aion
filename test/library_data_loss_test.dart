import 'dart:io';

import 'package:aion_launcher/database/app_database.dart';
import 'package:aion_launcher/models/config_models.dart';
import 'package:aion_launcher/services/rom_scanner_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _gba = SystemConfig(
  id: 'gba',
  name: 'Game Boy Advance',
  shortName: 'GBA',
  folderNames: ['gba'],
  accentColor: Color(0xFF000000),
  supportedExtensions: ['.gba', '.cue'],
  defaultEmulatorId: 'x',
);

void main() {
  late Directory root;
  late AppDatabase db;

  setUp(() {
    root = Directory.systemTemp.createTempSync('aion_data_loss');
    db = AppDatabase.forExecutor(NativeDatabase.memory());
  });
  tearDown(() async {
    await db.close();
    Process.runSync('chmod', ['-R', 'u+rwx', root.path]);
    root.deleteSync(recursive: true);
  });

  File rom(String path) =>
      File('${root.path}/$path')..createSync(recursive: true);

  Future<ScanReport> scan() => RomScannerService().scanDirectory(
    rootRomDirectory: root.path,
    systems: const [_gba],
    database: db,
  );

  Future<List<Game>> games() => db.select(db.games).get();

  Future<void> favoriteAll() async {
    for (final g in await games()) {
      await db.toggleFavorite(g.id, false);
    }
  }

  test('an unreadable folder costs no favorites', () async {
    rom('gba/Open.gba');
    rom('gba/locked/Hidden.gba');
    await scan();
    await favoriteAll();

    Process.runSync('chmod', ['000', '${root.path}/gba/locked']);
    rom('gba/New.gba');
    final report = await scan();

    expect(report.errors, isNotEmpty);
    final after = await games();
    expect(after.map((g) => g.title), containsAll(['Open', 'Hidden', 'New']));
    expect(after.where((g) => g.isFavorite), hasLength(2));
  }, testOn: 'posix');

  test('a playlist that cannot be rewritten keeps its entry', () async {
    rom('gba/Big (Disc 1).cue');
    rom('gba/Big (Disc 2).cue');
    await scan();
    await favoriteAll();

    Process.runSync('chmod', ['444', '${root.path}/gba/Big.m3u']);
    final report = await scan();

    expect(report.errors, isNotEmpty);
    expect((await games()).single.isFavorite, isTrue);
  }, testOn: 'posix');

  test('a rescan keeps a cover saved outside the ROM folder', () async {
    rom('gba/Game.gba');
    await scan();
    final cover = rom('private/1.jpg');
    await db.updateScrapedMetadata(
      gameId: (await games()).single.id,
      coverPath: cover.path,
    );

    await scan();
    expect((await games()).single.coverPath, cover.path);

    // A cover whose file is gone is still cleared.
    cover.deleteSync();
    await scan();
    expect((await games()).single.coverPath, isNull);
  });

  test('discs in a locked folder keep their playlist entry', () async {
    rom('gba/Big/Big (Disc 1).cue');
    rom('gba/Big/Big (Disc 2).cue');
    await scan();
    await favoriteAll();

    Process.runSync('chmod', ['000', '${root.path}/gba/Big']);
    await scan();

    expect((await games()).single.isFavorite, isTrue);
  }, testOn: 'posix');

  test('a first playlist that cannot be written keeps the disc', () async {
    rom('gba/Big (Disc 1).cue');
    await scan();
    await favoriteAll();
    rom('gba/Big (Disc 2).cue');
    Directory('${root.path}/gba/Big.m3u').createSync();

    await scan();

    expect((await games()).single.isFavorite, isTrue);
  });

  test('a library larger than the SQLite variable limit scans', () async {
    await db.upsertScannedGames([
      for (var i = 0; i < 40000; i++)
        GamesCompanion.insert(
          systemId: 'gba',
          title: '$i',
          filePath: '/roms/$i.gba',
        ),
    ]);
    expect(await games(), hasLength(40000));
  });
}
