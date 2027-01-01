import 'dart:io';

import 'package:aion_launcher/services/content_uri.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const cache = '/data/user/0/dev.prometheanforge.aion_launcher/cache';

  String? uri(String path) => contentUriFor(path, cacheDir: cache);

  test('a game on internal storage or an SD card becomes a content link', () {
    final link = uri('/storage/emulated/0/ROMs/psp/God of War #1 (100%).iso')!;
    expect(link, startsWith('content://$fileProviderAuthority/storage/'));
    // The provider decodes each segment back to the file name.
    expect(Uri.parse(link).pathSegments, [
      'storage',
      'emulated',
      '0',
      'ROMs',
      'psp',
      'God of War #1 (100%).iso',
    ]);
    expect(uri('/storage/1A2B-3C4D/g.iso'), isNotNull);
  });

  test('an extracted zip is shared from the cache', () {
    expect(
      uri('$cache/extracted/Game-abc/g.cue'),
      'content://$fileProviderAuthority/extracted/Game-abc/g.cue',
    );
  });

  test('other files are not shared', () {
    expect(uri('/data/user/0/dev.prometheanforge.aion_launcher/db'), isNull);
    expect(uri('$cache/other.bin'), isNull);
    expect(uri('/storage/../data/secret'), isNull);
  });

  test('the manifest and path list match the code', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final paths = File('android/app/src/main/res/xml/aion_file_paths.xml')
        .readAsStringSync();

    final appId = RegExp('applicationId = "([^"]+)"')
        .firstMatch(gradle)!
        .group(1);
    expect(fileProviderAuthority, '$appId.files');
    expect(manifest, contains(r'android:authorities="${applicationId}.files"'));
    expect(paths, contains('name="storage" path="storage/"'));
    expect(paths, contains('name="extracted" path="extracted/"'));
  });
}
