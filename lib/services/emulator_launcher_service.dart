import 'package:android_intent_plus/android_intent.dart';

import 'dart:io';

import 'package:android_intent_plus/flag.dart';
import 'package:installed_apps/installed_apps.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/config_models.dart';
import '../platform/emulator_launcher.dart';
import '../platform/launch_spec.dart';
import 'archive_extraction_service.dart';
import 'content_uri.dart';
import 'rom_stager.dart';

class AndroidEmulatorLauncherService implements EmulatorLauncher {
  final _archives = ArchiveExtractionService();

  @override
  String get platformKey => 'android';

  @override
  Future<Map<String, bool>> checkInstalled(
    List<EmulatorProfile> emulators,
  ) async {
    final result = <String, bool>{};
    for (final e in emulators) {
      final spec = e.android;
      if (spec == null) {
        result[e.id] = false;
        continue;
      }
      try {
        result[e.id] =
            await InstalledApps.isAppInstalled(spec.packageName) ?? false;
      } catch (_) {
        result[e.id] = false;
      }
    }
    return result;
  }

  /// Opens the emulator's download page: its explicit `downloadUrl` if set,
  /// otherwise the Play Store listing (falling back to the Play web page when
  /// no Play Store is present).
  @override
  Future<void> openInstallPage(EmulatorProfile emulator) async {
    Future<void> view(String url) => AndroidIntent(
      action: 'android.intent.action.VIEW',
      data: url,
      flags: const [Flag.FLAG_ACTIVITY_NEW_TASK],
    ).launch();
    final spec = emulator.android;
    if (spec == null) return;
    final direct = spec.downloadUrl;
    if (direct != null) return view(direct);
    try {
      await view('market://details?id=${spec.packageName}');
    } catch (_) {
      await view(
        'https://play.google.com/store/apps/details?id=${spec.packageName}',
      );
    }
  }

  bool _isRetroArch(AndroidLaunchSpec spec) =>
      spec.packageName.startsWith('com.retroarch');

  /// RetroArch from Google Play uses scoped storage and requests no storage
  /// permission, so it cannot open ROMs outside its own folders (it shows a
  /// black screen). Aion has "All files access", so it copies the ROM into
  /// `Android/media/<retroarch package>/aion_roms`, which RetroArch can read.
  /// Only the game being launched is kept there.
  Future<String> _stageForRetroArch(AndroidLaunchSpec spec, String path) async {
    final external =
        await getExternalStorageDirectory(); // …/Android/data/<aion>/files
    if (external == null) return path;
    final parts = p.split(external.path);
    final i = parts.indexOf('data');
    if (i < 1 || parts[i - 1] != 'Android') return path;
    final stageDir = Directory(
      p.joinAll([
        ...parts.sublist(0, i),
        'media',
        spec.packageName,
        'aion_roms',
      ]),
    );
    return const RomStager().stage(path, stageDir);
  }

  /// Direct download of the RetroArch build from retroarch.com. Unlike the
  /// Google Play build it can read ROM paths directly (no copy needed). It has
  /// a different signature, so the Play build must be uninstalled first.
  static const retroArchDirectDownloadUrl =
      'https://buildbot.libretro.com/stable/1.22.2/android/RetroArch_aarch64.apk';

  static Future<void> openRetroArchDirectDownload() => AndroidIntent(
    action: 'android.intent.action.VIEW',
    data: retroArchDirectDownloadUrl,
    flags: const [Flag.FLAG_ACTIVITY_NEW_TASK],
  ).launch();

  @override
  Future<void> launch(LaunchRequest request) async {
    final emulator = request.emulator;
    final spec = emulator.android;
    if (spec == null) {
      throw StateError('${emulator.displayName} has no Android launch spec');
    }
    final systemExtensions = request.systemExtensions;
    var path = request.filePath;
    final passZipThrough =
        emulator.readsZip && path.toLowerCase().endsWith('.zip');
    if (!passZipThrough && _archives.needsExtraction(path, systemExtensions)) {
      path = await _archives.extract(path, systemExtensions);
    }
    if (_isRetroArch(spec)) path = await _stageForRetroArch(spec, path);
    final extras = <String, dynamic>{
      for (final entry in spec.extras.entries)
        entry.key: entry.value is String
            ? (entry.value as String).replaceAll('{file.path}', path)
            : entry.value,
    };
    String? data;
    if (spec.useDataUri) {
      data = path.startsWith('content://')
          ? path
          : contentUriFor(
              path,
              cacheDir: (await getApplicationCacheDirectory()).path,
            );
      if (data == null) {
        throw StateError(
          '${emulator.displayName} can only open games on internal storage '
          'or an SD card.',
        );
      }
    }

    final intent = AndroidIntent(
      action: spec.intentAction,
      package: spec.packageName,
      componentName: spec.activity,
      data: data,
      arguments: extras.isEmpty ? null : extras,
      flags: [
        Flag.FLAG_ACTIVITY_NEW_TASK,
        if (data != null) Flag.FLAG_GRANT_READ_URI_PERMISSION,
        // RetroArch shows a black screen if an old RetroActivity instance is
        // reused; the documented launch uses a fresh task (`am start` with
        // --activity-clear-task --activity-clear-top).
        if (_isRetroArch(spec)) ...[
          Flag.FLAG_ACTIVITY_CLEAR_TOP,
          Flag.FLAG_ACTIVITY_CLEAR_TASK,
        ],
      ],
    );
    await intent.launch();
  }
}
