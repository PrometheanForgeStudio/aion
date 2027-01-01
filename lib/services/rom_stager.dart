import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Copies a game into a folder an emulator can read. A playlist or cue sheet
/// only names other files, so those are copied with it.
class RomStager {
  /// Largest game copied; bigger ones keep their original path.
  final int maxBytes;
  const RomStager({this.maxBytes = 256 * 1024 * 1024});

  static const _sourcesFile = '.aion_sources';

  /// Returns the path to launch: the copy in [stageDir], or [path] itself when
  /// the game is missing or too big. Only this game is kept in [stageDir].
  Future<String> stage(String path, Directory stageDir) async {
    if (p.isWithin(stageDir.path, path)) return path;
    if (!await File(path).exists()) return path;
    final files = await filesOf(path);

    var total = 0;
    final signature = StringBuffer();
    for (final f in files) {
      final stat = await f.stat();
      total += stat.size;
      signature.writeln(
        '${f.path}|${stat.size}|${stat.modified.millisecondsSinceEpoch}',
      );
    }
    if (total > maxBytes) return path;

    final from = p.dirname(path);
    final target = p.join(stageDir.path, p.basename(path));
    final sources = File(p.join(stageDir.path, _sourcesFile));
    final copies = [
      for (final f in files)
        File(p.join(stageDir.path, p.relative(f.path, from: from))),
    ];
    // Same source files, unchanged, and every copy still there.
    if (await sources.exists() &&
        await sources.readAsString() == '$signature' &&
        copies.every((c) => c.existsSync())) {
      return target;
    }

    if (await stageDir.exists()) {
      await for (final e in stageDir.list()) {
        await e.delete(recursive: true);
      }
    }
    for (final (i, f) in files.indexed) {
      await copies[i].parent.create(recursive: true);
      await f.copy(copies[i].path);
    }
    await sources.writeAsString('$signature');
    return target;
  }

  /// [path] and every file it refers to (`.m3u`, `.cue` and `.gdi`), limited
  /// to files inside its folder.
  static Future<List<File>> filesOf(String path) async {
    final root = p.dirname(path);
    final seen = <String>{};
    final files = <File>[];
    Future<void> add(String file) async {
      if (!seen.add(file) || !await File(file).exists()) return;
      files.add(File(file));
      for (final name in await _references(file)) {
        final next = p.normalize(p.join(p.dirname(file), name));
        if (p.isWithin(root, next)) await add(next);
      }
    }

    await add(path);
    return files;
  }

  static final _cueFile = RegExp(
    r'^\s*FILE\s+(?:"([^"]+)"|(\S+))',
    caseSensitive: false,
  );
  static final _gdiTrack = RegExp(
    r'^\s*\d+\s+\d+\s+\d+\s+\d+\s+(?:"([^"]+)"|(\S+))',
  );

  static Future<List<String>> _references(String path) async {
    final ext = p.extension(path).toLowerCase();
    // A .ccd doesn't name its data: it is the files of the same name.
    if (ext == '.ccd') {
      final stem = p.basenameWithoutExtension(path);
      return ['$stem.img', '$stem.sub'];
    }
    if (ext != '.m3u' && ext != '.cue' && ext != '.gdi') return const [];
    final text = utf8.decode(
      await File(path).readAsBytes(),
      allowMalformed: true,
    );
    final lines = const LineSplitter().convert(text);
    if (ext == '.m3u') {
      return [
        for (final l in lines)
          if (l.trim().isNotEmpty && !l.startsWith('#')) l.trim(),
      ];
    }
    final pattern = ext == '.cue' ? _cueFile : _gdiTrack;
    return [
      for (final l in lines)
        if (pattern.firstMatch(l) case final m?) m.group(1) ?? m.group(2)!,
    ];
  }
}
