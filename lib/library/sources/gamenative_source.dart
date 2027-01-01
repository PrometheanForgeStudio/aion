import 'package:android_intent_plus/android_intent.dart';
import 'package:android_intent_plus/flag.dart';
import 'package:installed_apps/installed_apps.dart';

import '../host_access.dart';
import '../library_source.dart';

/// PC games installed in GameNative (`app.gamenative`) on Android.
///
/// GameNative's data is private to it, so this reads the files its frontend
/// export writes: one `<title>.<store>` file per installed game, holding the
/// game's numeric id. The user points those export folders at
/// `<ROM root>/gamenative`.
class GameNativeSource implements LibrarySource {
  GameNativeSource(
    this.host, {
    required this._romRoot,
    Future<bool> Function(String package)? isInstalled,
    Future<void> Function(AndroidIntent intent)? send,
  }) : _isInstalled = isInstalled ?? _defaultIsInstalled,
       _send = send ?? ((intent) => intent.launch());

  static const sourceId = 'gamenative';

  /// Folder under the ROM root that GameNative exports into.
  static const folderName = 'gamenative';

  /// The regular build and the Gold build.
  static const packages = ['app.gamenative', 'app.gamenative.gold'];

  /// Export file extension to GameNative's `game_source` name. `.pcgame`
  /// (custom games) is left out: GameNative fills that export with Steam games.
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
  final Future<bool> Function(String package) _isInstalled;
  final Future<void> Function(AndroidIntent intent) _send;

  @override
  String get id => sourceId;
  @override
  String get displayName => 'GameNative';
  @override
  bool get isSupported => host.platformKey == 'android';

  @override
  Future<List<SourceEntry>> scan() async {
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
