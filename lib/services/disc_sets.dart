import 'dart:io';

import 'package:path/path.dart' as p;

/// A playlist to write, named without its `.m3u` extension.
typedef DiscSet = ({String name, List<File> discs});

/// How the disc files sharing one title are listed in the library. No file is
/// dropped: it is in a playlist, a single entry, or the data file of a disc
/// whose cue sheet is listed.
class DiscSets {
  final List<DiscSet> playlists;
  final List<File> singles;

  /// The entry that takes over from `<title>.m3u` when no playlist has that
  /// name any more; null when one does.
  final File? successor;

  const DiscSets(this.playlists, this.singles, this.successor);

  static final _region = RegExp(
    r'\((USA|Europe|Japan|World|Asia|Korea|Brazil|Australia|France|Germany|Spain|Italy)\b[^)]*\)',
    caseSensitive: false,
  );

  /// Lower stands for the disc when it has several files (`.cue` + `.bin`).
  static int _rank(File f) => switch (p.extension(f.path).toLowerCase()) {
    '.cue' || '.gdi' || '.ccd' => 0,
    '.bin' || '.img' || '.raw' || '.sub' => 2,
    _ => 1,
  };

  static bool isDescriptor(File f) => _rank(f) == 0;

  /// [files] are (disc number, file). [covered] are the files that the cue
  /// sheets among them name. [previousFirst] is the first disc of the
  /// `<title>.m3u` already on disk: its release keeps that name, so the
  /// entry's favorite and play count stay with the same game.
  factory DiscSets.plan(
    String title,
    List<(int, File)> files, {
    Set<String> covered = const {},
    String? previousFirst,
  }) {
    String regionOf(File f) =>
        _region.firstMatch(p.basename(f.path))?.group(1)?.toLowerCase() ?? '';

    // A data file belongs to a cue sheet that names it or shares its name.
    final stems = {
      for (final (_, f) in files)
        if (isDescriptor(f)) p.withoutExtension(f.path),
    };
    bool hasDescriptor(File f) =>
        covered.contains(f.path) || stems.contains(p.withoutExtension(f.path));
    final sorted = [...files]
      ..sort((a, b) {
        final rank = _rank(a.$2).compareTo(_rank(b.$2));
        return rank != 0 ? rank : a.$2.path.compareTo(b.$2.path);
      });

    final releases = <String, Map<int, File>>{};
    final singles = <File>[];
    for (final (number, f) in sorted) {
      final region = regionOf(f);
      // The data of a disc that a cue sheet already stands for.
      if (_rank(f) == 2 && hasDescriptor(f)) continue;
      final discs = releases.putIfAbsent(region, () => {});
      if (discs.containsKey(number)) {
        singles.add(f); // Another language or revision of this disc.
      } else {
        discs[number] = f;
      }
    }

    // Discs without a region tag belong to the only tagged release, if they
    // fill its gaps.
    final untagged = releases[''];
    if (untagged != null && releases.length == 2) {
      final other = releases.entries.firstWhere((e) => e.key.isNotEmpty).value;
      if (!untagged.keys.any(other.containsKey)) {
        other.addAll(untagged);
        releases.remove('');
      }
    }

    final regions = releases.keys.toList()
      ..sort((a, b) {
        if (a == 'usa' || b == 'usa') return a == 'usa' ? -1 : 1;
        return a.compareTo(b);
      });
    final primary =
        regions
            .where(
              (r) => releases[r]!.values.any(
                (f) => previousFirst != null && p.equals(f.path, previousFirst),
              ),
            )
            .firstOrNull ??
        regions.firstOrNull;

    final playlists = <DiscSet>[];
    File? successor;
    for (final region in regions) {
      final discs = releases[region]!;
      final ordered = [for (final n in discs.keys.toList()..sort()) discs[n]!];
      if (ordered.length == 1) {
        singles.add(ordered.single);
        if (region == primary) successor = ordered.single;
        continue;
      }
      final suffix = region.isEmpty ? '2' : region.toUpperCase();
      playlists.add((
        name: region == primary ? title : '$title ($suffix)',
        discs: ordered,
      ));
    }
    return DiscSets(playlists, singles, successor);
  }
}
