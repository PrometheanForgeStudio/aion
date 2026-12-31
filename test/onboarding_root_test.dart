import 'package:aion_launcher/database/app_database.dart';
import 'package:aion_launcher/models/config_models.dart';
import 'package:aion_launcher/providers/app_providers.dart';
import 'package:aion_launcher/screens/onboarding_screen.dart';
import 'package:aion_launcher/services/emulator_launcher_service.dart';
import 'package:aion_launcher/services/rom_scanner_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'test_support.dart';

class _Db extends StubDb {
  _Db() : super(const []);
  final saved = <String, String>{};
  @override
  Future<String?> getSetting(String key) async => saved[key];
  @override
  Future<void> setSetting(String key, String value) async => saved[key] = value;
}

class _Scanner extends RomScannerService {
  @override
  Future<bool> requestStoragePermissions() async => true;
  @override
  Future<ScanReport> scanDirectory({
    required String rootRomDirectory,
    required List<SystemConfig> systems,
    required AppDatabase database,
  }) async => const ScanReport(
    totalFound: 0,
    m3uPlaylistsCreated: 0,
    countsBySystem: {},
    errors: [],
  );
}

void main() {
  testWidgets('the folder picked during setup is seen right away', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(_Db()),
        scannerServiceProvider.overrideWithValue(_Scanner()),
        launcherServiceProvider.overrideWithValue(
          AndroidEmulatorLauncherService(),
        ),
        systemsConfigProvider.overrideWith((ref) async => const []),
        emulatorInstallStatusProvider.overrideWith((ref) async => const {}),
        // As the real provider does, through the data packs.
        emulatorsConfigProvider.overrideWith((ref) async {
          await ref.watch(rootRomPathProvider.future);
          return const [];
        }),
      ],
    );
    addTearDown(container.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: OnboardingScreen(pickFolder: () async => '/roms'),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(container.read(rootRomPathProvider).value, isNull);

    await t.tap(find.text('Grant Access'));
    await t.pumpAndSettle();
    await t.tap(find.text('Browse ROMs Directory'));
    await t.pumpAndSettle();

    expect(await container.read(rootRomPathProvider.future), '/roms');
  });
}
