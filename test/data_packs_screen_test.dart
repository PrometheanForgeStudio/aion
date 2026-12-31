import 'dart:convert';

import 'package:aion_launcher/models/config_models.dart';
import 'package:aion_launcher/providers/app_providers.dart';
import 'package:aion_launcher/screens/data_packs_screen.dart';
import 'package:aion_launcher/services/data_pack_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'test_support.dart';

const _ps2 = [
  SystemConfig(
    id: 'ps2',
    name: 'PlayStation 2',
    shortName: 'PS2',
    folderNames: ['ps2'],
    accentColor: Color(0xFF000000),
    supportedExtensions: ['.iso'],
    defaultEmulatorId: 'nethersx2',
  ),
];

class _Db extends StubDb {
  _Db() : super(const []);
  final saved = <String, String>{};
  @override
  Future<void> setSetting(String key, String value) async => saved[key] = value;
}

void main() {
  setUpAll(loadTestConfig);

  testWidgets('a pack is turned on only after confirming', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final db = _Db();
    final pack = DataPackService.parse(
      fileName: 'mine.json',
      hash: 'abc',
      content:
          '{"name":"Mine","emulators":[{"id":"myemu","displayName":"My Emu",'
          '"systemIds":["ps2"],"packageName":"com.example.emu",'
          '"intentAction":"android.intent.action.VIEW"}]}',
      builtInSystems: _ps2,
      builtInEmulators: const [],
    );
    expect(pack.error, isNull);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...testOverrides(database: db),
          dataPacksProvider.overrideWith((ref) async => [pack]),
        ],
        child: const MaterialApp(home: DataPacksScreen()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('OFF'), findsOneWidget);

    await t.tap(find.text('Mine'));
    await t.pumpAndSettle();
    expect(find.textContaining('opens com.example.emu'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
    await t.pumpAndSettle();
    expect(db.saved, isEmpty);

    await t.tap(find.text('Mine'));
    await t.pumpAndSettle();
    await t.tap(find.text('Turn on'));
    await t.pumpAndSettle();
    expect(db.saved, {'data_pack_mine.json': 'abc'});
  });

  testWidgets('a long pack can be read with a controller', (t) async {
    t.view.physicalSize = const Size(900, 420);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final pack = DataPackService.parse(
      fileName: 'long.json',
      hash: 'abc',
      content: jsonEncode({
        'name': 'Long',
        'emulators': [
          for (var i = 0; i < 20; i++)
            {
              'id': 'emu$i',
              'displayName': 'Emu $i',
              'systemIds': ['ps2'],
              'packageName': 'com.example.emu$i',
              'intentAction': 'android.intent.action.VIEW',
              'downloadUrl': 'https://example.com/$i.apk',
            },
        ],
      }),
      builtInSystems: _ps2,
      builtInEmulators: const [],
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...testOverrides(),
          dataPacksProvider.overrideWith((ref) async => [pack]),
        ],
        child: const MaterialApp(home: DataPacksScreen()),
      ),
    );
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Long'));
    await t.tap(find.text('Long'));
    await t.pumpAndSettle();
    final last = find.textContaining('https://example.com/19.apk');
    expect(last.hitTestable(), findsNothing);

    Future<void> press(LogicalKeyboardKey key) async {
      await t.sendKeyEvent(key);
      await t.pumpAndSettle();
    }

    // D-pad: up from the buttons into the list, then down through it.
    await press(LogicalKeyboardKey.arrowUp);
    for (var i = 0; i < 30 && last.hitTestable().evaluate().isEmpty; i++) {
      await press(LogicalKeyboardKey.arrowDown);
    }
    expect(last.hitTestable(), findsOneWidget);
  });
}
