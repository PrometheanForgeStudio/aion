import 'dart:convert';
import 'dart:io';

import 'package:aion_launcher/database/app_database.dart';
import 'package:aion_launcher/models/config_models.dart';
import 'package:aion_launcher/services/data_pack_service.dart';
import 'package:aion_launcher/services/rom_scanner_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> system([Map<String, dynamic> changes = const {}]) => {
  'id': 'mysys',
  'name': 'My System',
  'shortName': 'MYS',
  'folderNames': ['mysys'],
  'accentColor': '#112233',
  'supportedExtensions': ['.mys'],
  'defaultEmulatorId': 'myemu',
  ...changes,
};

Map<String, dynamic> emulator([Map<String, dynamic> changes = const {}]) => {
  'id': 'myemu',
  'displayName': 'My Emulator',
  'systemIds': ['mysys'],
  'packageName': 'com.example.emu',
  'intentAction': 'android.intent.action.VIEW',
  'useDataUri': true,
  ...changes,
};

String pack({List<Object>? systems, List<Object>? emulators}) => jsonEncode({
  'name': 'Mine',
  'systems': systems ?? [system()],
  'emulators': emulators ?? [emulator()],
});

void main() {
  late List<SystemConfig> systems;
  late List<EmulatorProfile> emulators;

  setUpAll(() {
    List<dynamic> read(String name) =>
        jsonDecode(File('assets/config/$name').readAsStringSync())
            as List<dynamic>;
    systems = [
      for (final s in read('systems.json'))
        SystemConfig.fromJson(s as Map<String, dynamic>),
    ];
    emulators = [
      for (final e in read('emulators.json'))
        EmulatorProfile.fromJson(e as Map<String, dynamic>),
    ];
  });

  DataPack parse(String content, {bool enabled = true}) =>
      DataPackService.parse(
        fileName: 'mine.json',
        hash: 'h',
        content: content,
        builtInSystems: systems,
        builtInEmulators: emulators,
        isEnabled: enabled,
      );

  MergedConfig merge(List<DataPack> packs) => DataPackService.merge(
    systems: systems,
    emulators: emulators,
    packs: packs,
  );

  test('a valid pack adds its system and emulator', () {
    final p = parse(pack());
    expect(p.error, isNull);
    final merged = merge([p]);
    expect(merged.systems.last.id, 'mysys');
    expect(merged.emulators.last.android!.packageName, 'com.example.emu');
    expect(merged.emulators, hasLength(emulators.length + 1));
  });

  test('a pack that is off changes nothing', () {
    final merged = merge([parse(pack(), enabled: false)]);
    expect(merged.systems, hasLength(systems.length));
    expect(merged.emulators, hasLength(emulators.length));
  });

  test('an emulator with a bundled id replaces it in place', () {
    final target = emulators.first;
    final p = parse(
      pack(
        systems: [],
        emulators: [
          emulator({'id': target.id, 'systemIds': target.systemIds}),
        ],
      ),
    );
    final merged = merge([p]);
    expect(merged.emulators, hasLength(emulators.length));
    expect(merged.emulators.first.android!.packageName, 'com.example.emu');
  });

  test('a system two packs both add is kept once and reported', () {
    final merged = merge([parse(pack()), parse(pack())]);
    expect(merged.systems.where((s) => s.id == 'mysys'), hasLength(1));
    expect(merged.skipped, hasLength(1));
  });

  test('the example in the configuration guide is valid', () {
    final guide = File('docs/configuration.md').readAsStringSync();
    final example = guide
        .split('## Data packs')[1]
        .split('```json')[1]
        .split('```')
        .first;
    expect(parse(example).error, isNull);
  });

  final invalid = <String, String>{
    'not JSON': '{',
    'not an object': '[]',
    'empty': '{}',
    'a bundled system id': pack(
      systems: [
        system({'id': 'ps2'}),
      ],
    ),
    'a store tab id': pack(
      systems: [
        system({'id': 'steam'}),
      ],
    ),
    'a bundled folder': pack(
      systems: [
        system({
          'folderNames': ['PS2'],
        }),
      ],
    ),
    'a bad color': pack(
      systems: [
        system({'accentColor': 'red'}),
      ],
    ),
    'an unknown default emulator': pack(
      systems: [
        system({'defaultEmulatorId': 'nope'}),
      ],
    ),
    'an unknown system': pack(
      emulators: [
        emulator({
          'systemIds': ['nope'],
        }),
      ],
    ),
    'another intent action': pack(
      emulators: [
        emulator({'intentAction': 'android.intent.action.DELETE'}),
      ],
    ),
    'a bad package name': pack(
      emulators: [
        emulator({'packageName': 'com.retroarch/../x'}),
      ],
    ),
    'a non-https download': pack(
      emulators: [
        emulator({'downloadUrl': 'http://example.com/a.apk'}),
      ],
    ),
    'a nested extra': pack(
      emulators: [
        emulator({
          'extras': {
            'a': {'b': 1},
          },
        }),
      ],
    ),
    'a wrong type': pack(
      emulators: [
        emulator({'readsZip': 'yes'}),
      ],
    ),
    'no Android block': pack(
      emulators: [
        emulator({'platforms': <String, dynamic>{}}),
      ],
    ),
  };
  for (final MapEntry(key: name, value: content) in invalid.entries) {
    test('rejects $name', () {
      final p = parse(content);
      expect(p.error, isNotNull);
      expect(p.isActive, isFalse);
    });
  }

  group('with files', () {
    late Directory root;
    late AppDatabase db;
    final service = DataPackService();

    setUp(() {
      root = Directory.systemTemp.createTempSync('aion_packs_test');
      db = AppDatabase.forExecutor(NativeDatabase.memory());
    });
    tearDown(() async {
      await db.close();
      root.deleteSync(recursive: true);
    });

    File write(String name, String content) =>
        File('${root.path}/aion_packs/$name')
          ..createSync(recursive: true)
          ..writeAsStringSync(content);

    Future<List<DataPack>> load() => service.loadPacks(
      romRoot: root.path,
      database: db,
      builtInSystems: systems,
      builtInEmulators: emulators,
    );

    test('no folder means no packs', () async {
      expect(await load(), isEmpty);
    });

    test('a bad file does not hide a good one', () async {
      write('a.json', 'nonsense');
      write('b.json', pack());
      write('notes.txt', 'ignored');
      final packs = await load();
      expect(packs.map((p) => p.fileName), ['a.json', 'b.json']);
      expect(packs.first.error, isNotNull);
      expect(packs.last.error, isNull);
    });

    test('editing an enabled pack turns it off again', () async {
      final file = write('mine.json', pack());
      var loaded = (await load()).single;
      expect(loaded.isEnabled, isFalse);

      await db.setSetting(
        DataPackService.enabledSettingKey('mine.json'),
        loaded.hash,
      );
      expect((await load()).single.isEnabled, isTrue);

      file.writeAsStringSync(
        pack(
          emulators: [
            emulator({'readsZip': true}),
          ],
        ),
      );
      expect((await load()).single.isEnabled, isFalse);
    });

    test('rescanning with a pack off keeps its games and favorites', () async {
      File('${root.path}/mysys/Game.mys').createSync(recursive: true);
      final merged = merge([parse(pack())]);
      final scanner = RomScannerService();
      Future<void> scan(List<SystemConfig> s) => scanner.scanDirectory(
        rootRomDirectory: root.path,
        systems: s,
        database: db,
      );
      Future<List<Game>> games() => db.select(db.games).get();

      await scan(merged.systems);
      final game = (await games()).single;
      await db.toggleFavorite(game.id, false);

      await scan(systems);
      expect((await games()).single.isFavorite, isTrue);

      File(game.filePath).deleteSync();
      await scan(systems);
      expect(await games(), isEmpty);
    });
  });
}
