import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../database/app_database.dart';
import '../models/config_models.dart';

/// One `*.json` file in the packs folder: user-made systems and emulator
/// profiles. See `docs/configuration.md`.
class DataPack {
  final String fileName;

  /// Digest of the file contents. Enabling a pack remembers it, so an edited
  /// file stays off until the user has looked at it again.
  final String hash;
  final String name;
  final List<SystemConfig> systems;
  final List<EmulatorProfile> emulators;

  /// Why the file was rejected; null when it is valid.
  final String? error;
  final bool isEnabled;

  const DataPack({
    required this.fileName,
    required this.hash,
    required this.name,
    this.systems = const [],
    this.emulators = const [],
    this.error,
    this.isEnabled = false,
  });

  bool get isActive => isEnabled && error == null;
}

/// The bundled config with every active pack applied.
class MergedConfig {
  final List<SystemConfig> systems;
  final List<EmulatorProfile> emulators;

  /// Entries of active packs that clash with another pack and were left out.
  final List<String> skipped;

  const MergedConfig(this.systems, this.emulators, [this.skipped = const []]);
}

class DataPackService {
  static const folderName = 'aion_packs';
  static const maxFileBytes = 256 * 1024;

  static String enabledSettingKey(String fileName) => 'data_pack_$fileName';

  static final _id = RegExp(r'^[a-z0-9][a-z0-9_]{0,39}$');
  static final _packageName = RegExp(
    r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$',
  );
  static final _className = RegExp(r'^\.?[A-Za-z_$][A-Za-z0-9_$.]*$');
  static final _color = RegExp(r'^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$');
  static final _extension = RegExp(r'^\.[a-z0-9]{1,10}$');

  /// The only intent actions a pack may send: opening an app or a file.
  static const allowedActions = {
    'android.intent.action.MAIN',
    'android.intent.action.VIEW',
  };

  /// Reads every pack under [romRoot], sorted by file name. A bad file is
  /// returned with its [DataPack.error] set; it never fails the whole load.
  Future<List<DataPack>> loadPacks({
    required String romRoot,
    required AppDatabase database,
    required List<SystemConfig> builtInSystems,
    required List<EmulatorProfile> builtInEmulators,
  }) async {
    final files = <File>[];
    try {
      final dir = Directory(p.join(romRoot, folderName));
      if (!await dir.exists()) return const [];
      await for (final e in dir.list(followLinks: false)) {
        final name = p.basename(e.path);
        if (e is File &&
            !name.startsWith('.') &&
            name.toLowerCase().endsWith('.json')) {
          files.add(e);
        }
      }
    } on FileSystemException {
      return const [];
    }
    files.sort((a, b) => a.path.compareTo(b.path));

    final packs = <DataPack>[];
    for (final file in files) {
      final fileName = p.basename(file.path);
      var hash = '';
      try {
        if (await file.length() > maxFileBytes) {
          throw const FormatException('file is larger than 256 KB');
        }
        final bytes = await file.readAsBytes();
        hash = sha256.convert(bytes).toString();
        final enabled =
            await database.getSetting(enabledSettingKey(fileName)) == hash;
        packs.add(
          parse(
            fileName: fileName,
            hash: hash,
            content: utf8.decode(bytes),
            builtInSystems: builtInSystems,
            builtInEmulators: builtInEmulators,
            isEnabled: enabled,
          ),
        );
      } on FormatException catch (e) {
        packs.add(_rejected(fileName, hash, e.message));
      } on FileSystemException {
        packs.add(_rejected(fileName, hash, 'the file could not be read'));
      }
    }
    return packs;
  }

  static DataPack _rejected(String fileName, String hash, String error) =>
      DataPack(fileName: fileName, hash: hash, name: fileName, error: error);

  /// Validates one pack. Throws nothing: problems end up in [DataPack.error].
  static DataPack parse({
    required String fileName,
    required String hash,
    required String content,
    required List<SystemConfig> builtInSystems,
    required List<EmulatorProfile> builtInEmulators,
    bool isEnabled = false,
  }) {
    try {
      final json = _object(jsonDecode(content), 'the file');
      final rawSystems = _list(json, 'systems');
      final rawEmulators = _list(json, 'emulators');
      if (rawSystems.isEmpty && rawEmulators.isEmpty) {
        throw const FormatException('it has no "systems" or "emulators"');
      }

      final systems = [
        for (final (i, s) in rawSystems.indexed) _system(s, 'systems[$i]'),
      ];
      final emulators = [
        for (final (i, e) in rawEmulators.indexed)
          _emulator(e, 'emulators[$i]'),
      ];

      final systemIds = {for (final s in builtInSystems) s.id};
      final reserved = {...systemIds, for (final s in storeSystems) s.id};
      final folders = {
        for (final s in builtInSystems)
          for (final f in s.folderNames) f.toLowerCase(),
      };
      for (final s in systems) {
        if (!reserved.add(s.id)) {
          throw FormatException(
            'system "${s.id}" already exists; packs can only add systems',
          );
        }
        systemIds.add(s.id);
        for (final f in s.folderNames) {
          if (!folders.add(f.toLowerCase())) {
            throw FormatException('folder "$f" already belongs to a system');
          }
        }
      }

      final emulatorIds = <String>{};
      for (final e in emulators) {
        if (!emulatorIds.add(e.id)) {
          throw FormatException('emulator "${e.id}" is listed twice');
        }
        for (final id in e.systemIds) {
          if (!systemIds.contains(id)) {
            throw FormatException(
              'emulator "${e.id}" names an unknown system "$id"',
            );
          }
        }
      }
      for (final e in builtInEmulators) {
        emulatorIds.add(e.id);
      }
      for (final s in systems) {
        if (!emulatorIds.contains(s.defaultEmulatorId)) {
          throw FormatException(
            'system "${s.id}" uses an unknown emulator '
            '"${s.defaultEmulatorId}"',
          );
        }
      }

      final name = json['name'];
      return DataPack(
        fileName: fileName,
        hash: hash,
        name: name is String && name.trim().isNotEmpty ? name : fileName,
        systems: systems,
        emulators: emulators,
        isEnabled: isEnabled,
      );
    } on FormatException catch (e) {
      return _rejected(fileName, hash, e.message);
    }
  }

  /// Applies the active [packs] in order. A later emulator replaces an earlier
  /// one with the same id; a system that clashes with an earlier pack is
  /// skipped.
  static MergedConfig merge({
    required List<SystemConfig> systems,
    required List<EmulatorProfile> emulators,
    required List<DataPack> packs,
  }) {
    final outSystems = [...systems];
    final byId = {for (final e in emulators) e.id: e};
    final skipped = <String>[];
    final ids = {for (final s in systems) s.id};
    final folders = {
      for (final s in systems)
        for (final f in s.folderNames) f.toLowerCase(),
    };
    for (final pack in packs.where((p) => p.isActive)) {
      for (final s in pack.systems) {
        final names = s.folderNames.map((f) => f.toLowerCase()).toSet();
        if (ids.contains(s.id) || names.any(folders.contains)) {
          skipped.add('${pack.fileName}: system "${s.id}" clashes');
          continue;
        }
        ids.add(s.id);
        folders.addAll(names);
        outSystems.add(s);
      }
      for (final e in pack.emulators) {
        byId[e.id] = e;
      }
    }
    return MergedConfig(outSystems, byId.values.toList(), skipped);
  }

  static SystemConfig _system(Object? raw, String at) {
    final j = _object(raw, at);
    final folderNames = _strings(j, 'folderNames', at);
    for (final f in folderNames) {
      if (f.contains('/') || f.contains(r'\') || f.startsWith('.')) {
        throw FormatException('$at: "$f" is not a folder name');
      }
    }
    final extensions = _strings(j, 'supportedExtensions', at);
    if (extensions.any((e) => !_extension.hasMatch(e))) {
      throw FormatException(
        '$at: extensions look like ".iso" (lower case, with the dot)',
      );
    }
    final scraperId = j['screenscraperId'];
    if (scraperId != null && scraperId is! int) {
      throw FormatException('$at: "screenscraperId" must be a number');
    }
    _match(j, 'id', _id, at);
    _text(j, 'name', at);
    _text(j, 'shortName', at);
    _match(j, 'accentColor', _color, at);
    _match(j, 'defaultEmulatorId', _id, at);
    return SystemConfig.fromJson(j);
  }

  static EmulatorProfile _emulator(Object? raw, String at) {
    final j = _object(raw, at);
    _match(j, 'id', _id, at);
    _text(j, 'displayName', at);
    _strings(j, 'systemIds', at);
    _bool(j, 'readsZip', at);

    final platforms = j['platforms'];
    final spec = platforms == null
        ? j
        : _object(
            _object(platforms, '$at.platforms')['android'],
            '$at.platforms.android',
          );
    _match(spec, 'packageName', _packageName, at);
    if (!allowedActions.contains(spec['intentAction'])) {
      throw FormatException(
        '$at: "intentAction" must be one of ${allowedActions.join(', ')}',
      );
    }
    _bool(spec, 'useDataUri', at);
    if (spec['activity'] != null) _match(spec, 'activity', _className, at);
    final extras = spec['extras'];
    if (extras != null &&
        _object(
          extras,
          '$at.extras',
        ).values.any((v) => v is! String && v is! num && v is! bool)) {
      throw FormatException('$at: "extras" values must be text or numbers');
    }
    final url = spec['downloadUrl'];
    if (url != null && (url is! String || !url.startsWith('https://'))) {
      throw FormatException('$at: "downloadUrl" must start with https://');
    }

    // Only the Android block is kept: packs are an Android feature.
    return EmulatorProfile.fromJson({
      'id': j['id'],
      'displayName': j['displayName'],
      'systemIds': j['systemIds'],
      'readsZip': j['readsZip'],
      'platforms': {'android': spec},
    });
  }

  static Map<String, dynamic> _object(Object? v, String at) {
    if (v is Map<String, dynamic>) return v;
    throw FormatException('$at must be a JSON object');
  }

  static List<Object?> _list(Map<String, dynamic> j, String key) {
    final v = j[key];
    if (v == null) return const [];
    if (v is List) return v;
    throw FormatException('"$key" must be a list');
  }

  static String _text(Map<String, dynamic> j, String key, String at) {
    final v = j[key];
    if (v is String && v.trim().isNotEmpty) return v;
    throw FormatException('$at: "$key" is missing or empty');
  }

  static void _match(
    Map<String, dynamic> j,
    String key,
    RegExp pattern,
    String at,
  ) {
    if (!pattern.hasMatch(_text(j, key, at))) {
      throw FormatException('$at: "$key" is not valid');
    }
  }

  static List<String> _strings(Map<String, dynamic> j, String key, String at) {
    final v = j[key];
    if (v is List &&
        v.isNotEmpty &&
        v.every((e) => e is String && e.trim().isNotEmpty)) {
      return v.cast<String>();
    }
    throw FormatException('$at: "$key" must be a list of names');
  }

  static void _bool(Map<String, dynamic> j, String key, String at) {
    if (j[key] != null && j[key] is! bool) {
      throw FormatException('$at: "$key" must be true or false');
    }
  }
}
