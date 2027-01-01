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
