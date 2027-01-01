import 'package:aion_launcher/library/host_access.dart';
import 'package:aion_launcher/library/library_source.dart';
import 'package:aion_launcher/library/sources/gamenative_source.dart';
import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const dir = '/roms/gamenative';

  HostAccess host(Map<String, String> files, {String platform = 'android'}) =>
      HostAccess(
        platformKey: platform,
        environment: const {},
        listFiles: (d) async => d == dir ? files.keys.toList() : const [],
        readText: (f) async => files[f],
      );

  GameNativeSource source(
    Map<String, String> files, {
    String? root = '/roms',
    Set<String> installed = const {'app.gamenative'},
    List<AndroidIntent>? sent,
    String platform = 'android',
  }) => GameNativeSource(
    host(files, platform: platform),
    romRoot: () async => root,
    isInstalled: (p) async => installed.contains(p),
    send: (i) async => sent?.add(i),
    storageRoots: () async => const [],
  );

  test('reads the export files of every store', () async {
    final games = await source({
      '$dir/Batman_ Arkham City.steam': '200260',
      '$dir/Control.epic': '7\n',
      '$dir/Control.gog': '7',
    }).scan();

    expect(games.map((g) => g.externalId), ['STEAM:200260', 'EPIC:7', 'GOG:7']);
    expect(games.first.title, 'Batman: Arkham City');
    expect(games.first.systemId, 'gamenative');
    expect(games.first.coverUrl.toString(), contains('/200260/'));
    expect(games[1].coverUrl, isNull);
  });

  test('keeps titles that start with a dot', () async {
    final games = await source({'$dir/.hack__G.U..steam': '5'}).scan();

    expect(games.single.title, '.hack__G.U.');
  });

  test('skips custom game exports, other files and bad ids', () async {
    final games = await source({
      '$dir/Duplicate.pcgame': '200260',
      '$dir/readme.txt': '1',
      '$dir/._Copied.steam': '2',
      '$dir/Broken.steam': 'abc',
      '$dir/Zero.steam': '0',
    }).scan();

    expect(games, isEmpty);
  });

  test('finds nothing without a ROM folder', () async {
    expect(await source({'$dir/A.steam': '1'}, root: null).scan(), isEmpty);
  });

  test('only runs on Android', () {
    expect(source({}).isSupported, isTrue);
    expect(source({}, platform: 'linux').isSupported, isFalse);
  });

  group('custom games', () {
    const shared = '/storage/0000-0000/GameNative/CustomGames';

    GameNativeSource custom(Map<String, String> files, {String? chosen}) =>
        GameNativeSource(
          HostAccess(
            platformKey: 'android',
            environment: const {},
            listFiles: (d) async => [
              for (final f in files.keys)
                if (f.substring(0, f.lastIndexOf('/')) == d) f,
            ],
            listDirs: (d) async => {
              for (final f in files.keys)
                if (f.startsWith('$d/') &&
                    f.substring(d.length + 1).contains('/'))
                  '$d/${f.substring(d.length + 1).split('/').first}',
            }.toList(),
            readText: (f) async => files[f],
          ),
          romRoot: () async => null,
          customFolder: () async => chosen,
          storageRoots: () async => ['/storage/0000-0000'],
        );

    test('reads the id file and cover of each game folder', () async {
      final games = await custom({
        '$shared/My Game/.gamenative': '{"appId": 11}',
        '$shared/My Game/Cover.jpg': '',
        '$shared/My Game/coverv.png': '',
        '$shared/Old_Game/.gamenative': '12',
      }).scan();

      expect(games.map((g) => g.externalId), [
        'CUSTOM_GAME:11',
        'CUSTOM_GAME:12',
      ]);
      expect(games.map((g) => g.title), ['My Game', 'Old_Game']);
      expect(games.first.coverUrl!.path, endsWith('coverv.png'));
      expect(games.last.coverUrl, isNull);
      expect(
        games.first.launchTarget,
        'gamenative://run?appid=11&gamesource=CUSTOM_GAME',
      );
    });

    test('the chosen folder may be one game or hold several', () async {
      final files = {
        '/sd/Games/A/.gamenative': '{"appId": 1}',
        '/sd/Games/B/.gamenative': '{"appId": 2}',
      };

      expect((await custom(files, chosen: '/sd/Games').scan()).length, 2);
      expect(
        (await custom(files, chosen: '/sd/Games/B').scan()).single.title,
        'B',
      );
    });

    test('skips folders without a usable id', () async {
      final games = await custom({
        '$shared/NoId/game.exe': '',
        '$shared/Bad/.gamenative': '{oops',
        '$shared/Zero/.gamenative': '{"appId": 0}',
      }).scan();

      expect(games, isEmpty);
    });
  });

  const entry = SourceEntry(
    sourceId: 'gamenative',
    externalId: 'EPIC:7',
    title: 'Control',
    systemId: 'gamenative',
    launchTarget: 'gamenative://run?appid=7&gamesource=EPIC',
  );

  test('launches with an integer app id and the store', () async {
    final sent = <AndroidIntent>[];
    await source({}, sent: sent).launch(entry);

    final intent = sent.single;
    expect(intent.action, 'app.gamenative.LAUNCH_GAME');
    expect(intent.package, 'app.gamenative');
    expect(intent.arguments, {'app_id': 7, 'game_source': 'EPIC'});
  });

  test('uses the Gold build when that is the one installed', () async {
    final sent = <AndroidIntent>[];
    await source(
      {},
      installed: {'app.gamenative.gold'},
      sent: sent,
    ).launch(entry);

    expect(sent.single.package, 'app.gamenative.gold');
  });

  test('fails when GameNative is missing', () async {
    final sent = <AndroidIntent>[];
    await expectLater(
      source({}, installed: {}, sent: sent).launch(entry),
      throwsStateError,
    );
    expect(sent, isEmpty);
  });
}
