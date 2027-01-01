import 'dart:convert';

import 'package:android_intent_plus/android_intent.dart';
import 'package:android_intent_plus/flag.dart';
import 'package:installed_apps/installed_apps.dart';
import 'package:path_provider/path_provider.dart';

import '../../database/app_database.dart' show gameNativeSourceId;
import '../host_access.dart';
import '../library_source.dart';

/// PC games installed in GameNative (`app.gamenative`) on Android.
///
/// GameNative's data is private to it, so this reads the files its frontend
/// export writes: one `<title>.<store>` file per installed game, holding the
/// game's numeric id. The user points those export folders at
/// `<ROM root>/gamenative`.
///
/// Custom games have no usable export, so they are read from their folders:
/// GameNative writes the id into a `.gamenative` file in each one. Folders
/// GameNative keeps in its private storage can't be read by any other app.
class GameNativeSource implements LibrarySource {
  GameNativeSource(
    this.host, {
    required this._romRoot,
    Future<String?> Function()? customFolder,
    Future<List<String>> Function()? storageRoots,
    Future<bool> Function(String package)? isInstalled,
    Future<void> Function(AndroidIntent intent)? send,
  }) : _customFolder = customFolder ?? (() async => null),
       _storageRoots = storageRoots ?? _defaultStorageRoots,
       _isInstalled = isInstalled ?? _defaultIsInstalled,
       _send = send ?? ((intent) => intent.launch());

  static const sourceId = gameNativeSourceId;

  /// Settings key of the user's own custom games folder.
  static const customFolderSettingKey = 'gamenative_custom_folder';

  /// Folder under the ROM root that GameNative exports into.
  static const folderName = 'gamenative';

  /// The regular build and the Gold build.
  static const packages = ['app.gamenative', 'app.gamenative.gold'];

  /// Export file extension to GameNative's `game_source` name. `.pcgame`
  /// (custom games) is left out: GameNative fills that export with Steam games,
  /// so [_scanCustomGames] finds them instead.
  static const _stores = {
    '.steam': 'STEAM',
    '.epic': 'EPIC',
    '.gog': 'GOG',
    '.amazon': 'AMAZON',
    '.ea': 'EA',
    '.ubisoft': 'UBISOFT',
  };

  final HostAccess host;
  final Future<String?> Function() _romRoot;
  final Future<String?> Function() _customFolder;
  final Future<List<String>> Function() _storageRoots;
  final Future<bool> Function(String package) _isInstalled;
  final Future<void> Function(AndroidIntent intent) _send;

  @override
  String get id => sourceId;
  @override
  String get displayName => 'GameNative';
  @override
  bool get isSupported => host.platformKey == 'android';

  @override
  Future<List<SourceEntry>> scan() async => [
    ...await _scanExports(),
    ...await _scanCustomGames(),
  ];

  Future<List<SourceEntry>> _scanExports() async {
    final root = await _romRoot();
    if (root == null) return const [];
    // Android storage ignores case, so `GameNative` matches too.
    final folder = host.path.join(root, folderName);
    final entries = <SourceEntry>[];
    for (final file in await host.listFiles(folder)) {
      final name = host.path.basename(file);
      final extension = host.path.extension(name).toLowerCase();
      final store = _stores[extension];
      // `._` files are macOS metadata; a lone leading dot can be a title
      // (`.hack`).
      if (store == null || name.startsWith('._')) continue;
      final appId = int.tryParse((await host.readText(file))?.trim() ?? '');
      if (appId == null || appId <= 0) continue;
      entries.add(
        SourceEntry(
          sourceId: sourceId,
          // Ids are only unique within a store.
          externalId: '$store:$appId',
          title: _title(host.path.basenameWithoutExtension(name)),
          systemId: sourceId,
          launchTarget: 'gamenative://run?appid=$appId&gamesource=$store',
          coverUrl: store == 'STEAM'
              ? Uri.parse(
                  'https://cdn.cloudflare.steamstatic.com/steam/apps/$appId/library_600x900.jpg',
                )
              : null,
        ),
      );
    }
    return entries;
  }

  /// The user's folder (a game, or a folder of games) and GameNative's shared
  /// `CustomGames` folder on every storage volume.
  Future<List<SourceEntry>> _scanCustomGames() async {
    final chosen = await _customFolder();
    final roots = [
      ?chosen,
      for (final volume in await _storageRoots())
        host.path.join(volume, 'GameNative', 'CustomGames'),
    ];
    final folders = <String>{
      ?chosen,
      for (final root in roots) ...await host.listDirs(root),
    };
    final entries = <SourceEntry>[];
    for (final folder in folders) {
      final appId = _customGameId(
        await host.readText(host.path.join(folder, '.gamenative')),
      );
      if (appId == null) continue;
      final cover = await _folderCover(folder);
      entries.add(
        SourceEntry(
          sourceId: sourceId,
          externalId: 'CUSTOM_GAME:$appId',
          title: host.path.basename(folder),
          systemId: sourceId,
          launchTarget: 'gamenative://run?appid=$appId&gamesource=CUSTOM_GAME',
          coverUrl: cover == null
              ? null
              : Uri.file(cover, windows: host.isWindows),
        ),
      );
    }
    return entries;
  }

  /// `{"appId": 123}`, or the bare number older GameNative versions wrote.
  static int? _customGameId(String? text) {
    if (text == null) return null;
    try {
      final json = jsonDecode(text);
      final id = json is Map ? json['appId'] : json;
      return id is int && id > 0 ? id : null;
    } on FormatException {
      return null;
    }
  }

  /// The portrait art GameNative itself looks for in a custom game's folder.
  Future<String?> _folderCover(String folder) async {
    final files = {
      for (final f in await host.listFiles(folder))
        host.path.basename(f).toLowerCase(): f,
    };
    for (final base in const ['coverv', 'cover']) {
      for (final extension in const ['png', 'jpg', 'jpeg', 'webp']) {
        final file = files['$base.$extension'];
        if (file != null) return file;
      }
    }
    return null;
  }

  /// Internal storage and SD cards: the part of each app folder before
  /// `/Android/data/`.
  static Future<List<String>> _defaultStorageRoots() async => [
    for (final dir in await getExternalStorageDirectories() ?? const [])
      if (dir.path.contains('/Android/data/'))
        dir.path.split('/Android/data/').first,
  ];

  /// GameNative writes `_` for characters a file name can't hold; `_ ` is
  /// almost always a subtitle colon.
  static String _title(String fileName) => fileName.replaceAll('_ ', ': ');

  @override
  Future<void> launch(SourceEntry entry) async {
    final query = Uri.parse(entry.launchTarget).queryParameters;
    final appId = int.parse(query['appid']!);
    for (final package in packages) {
      if (!await _isInstalled(package)) continue;
      await _send(
        AndroidIntent(
          action: 'app.gamenative.LAUNCH_GAME',
          package: package,
          arguments: {'app_id': appId, 'game_source': query['gamesource']},
          flags: const [
            Flag.FLAG_ACTIVITY_NEW_TASK,
            Flag.FLAG_ACTIVITY_CLEAR_TOP,
          ],
        ),
      );
      return;
    }
    throw StateError('GameNative is not installed');
  }

  static Future<bool> _defaultIsInstalled(String package) async =>
      await InstalledApps.isAppInstalled(package) ?? false;
}
