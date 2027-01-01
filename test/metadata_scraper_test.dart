import 'dart:convert';

import 'package:aion_launcher/services/metadata_scraper_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late int developerCalls;
  late int developerStatus;

  setUp(() {
    developerCalls = 0;
    developerStatus = 200;
  });

  MetadataScraperService service(List<Object?> developerIds) =>
      MetadataScraperService(
        client: MockClient((request) async {
          if (request.url.path == '/v1/Developers') {
            developerCalls++;
            return http.Response(
              jsonEncode({
                'data': {
                  'count': 1,
                  'developers': {
                    '1296': {'id': 1296, 'name': 'Sega'},
                  },
                },
              }),
              developerStatus,
            );
          }
          return http.Response(
            jsonEncode({
              'data': {
                'games': [
                  for (final (i, id) in developerIds.indexed)
                    {
                      'id': i,
                      'game_title': 'Game $i',
                      if (id != null) 'developers': [id],
                    },
                ],
              },
            }),
            200,
          );
        }),
      );

  Future<List<String>> developers(MetadataScraperService s) async => [
    for (final c in await s.searchCandidates(
      gameTitle: 'Game',
      systemId: 'ps2',
      apiKey: 'key',
    ))
      c.developer,
  ];

  test('developer ids become names, fetched once', () async {
    final s = service([1296, 7, null]);
    expect(await developers(s), ['Sega', 'Unknown Studio', 'Unknown Studio']);
    await developers(s);
    expect(developerCalls, 1);
  });

  test('no developer ids means no lookup', () async {
    await developers(service([null]));
    expect(developerCalls, 0);
  });

  test('a failed lookup is retried next time', () async {
    final s = service([1296]);
    developerStatus = 403;
    expect(await developers(s), ['Unknown Studio']);
    developerStatus = 200;
    expect(await developers(s), ['Sega']);
  });
}
