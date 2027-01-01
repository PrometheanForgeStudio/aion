import 'dart:async';
import 'dart:io';

import 'package:aion_launcher/database/app_database.dart';
import 'package:aion_launcher/providers/app_providers.dart';
import 'package:aion_launcher/screens/achievements_screen.dart';
import 'package:aion_launcher/screens/library_home_screen.dart';
import 'package:aion_launcher/screens/scraper_screen.dart';
import 'package:aion_launcher/widgets/aion_scaffold.dart';
import 'package:aion_launcher/widgets/folder_browser.dart';
import 'package:aion_launcher/widgets/gamepad_focus_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'test_support.dart';

/// Games arrive after the screen, as they do from a real database.
class _LateDb extends StubDb {
  _LateDb([List<Game>? games]) : super(games ?? testGames);
  final toggled = <int>[];
  @override
  Stream<List<Game>> watchAllGames() => Stream.fromFuture(
    Future.delayed(const Duration(milliseconds: 50), () => seed),
  );
  @override
  Future<void> toggleFavorite(int gameId, bool currentStatus) async =>
      toggled.add(gameId);
}

void main() {
  setUpAll(loadTestConfig);

  Future<void> pump(
    WidgetTester t,
    Widget screen, {
    AppDatabase? database,
    String layout = 'grid',
  }) async {
    t.view.physicalSize = const Size(1280, 720);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...testOverrides(database: database),
          appearanceProvider.overrideWith(
            (ref) => AppearanceState(layoutMode: layout),
          ),
        ],
        child: MaterialApp(home: screen),
      ),
    );
    await t.pump(const Duration(milliseconds: 100));
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await t.pumpAndSettle();
  }

  /// Text inside the focused [GamepadFocusCard]; null when no card has focus.
  String? focusedCard() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context?.findAncestorWidgetOfExactType<GamepadFocusCard>() == null) {
      return null;
    }
    final texts = <String>[];
    void visit(Element e) {
      final w = e.widget;
      if (w is Text && w.data != null) texts.add(w.data!);
      e.visitChildren(visit);
    }

    context!.visitChildElements(visit);
    return texts.join('|');
  }

  for (final layout in ['grid', 'carousel', 'list']) {
    testWidgets('$layout: a game is focused once the library loads', (t) async {
      await pump(
        t,
        const LibraryHomeScreen(),
        database: _LateDb(),
        layout: layout,
      );
      expect(focusedCard(), contains('Shadow of the Colossus'));
    });
  }

  testWidgets('a game stays focused across system tabs', (t) async {
    await pump(t, const LibraryHomeScreen(), database: _LateDb());
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.arrowRight);
    // PS2 (third card), GC, PSP: the focused card disappears each time.
    for (final title in ['Final Fantasy X', 'Metroid Prime', 'God of War']) {
      await press(t, LogicalKeyboardKey.gameButtonRight1);
      expect(focusedCard(), contains(title));
    }
  });

  testWidgets('Y favorites a game in the list layout', (t) async {
    final db = _LateDb();
    await pump(t, const LibraryHomeScreen(), database: db, layout: 'list');
    await press(t, LogicalKeyboardKey.gameButtonY);
    expect(db.toggled, [1]);
  });

  testWidgets('search can be left with a gamepad', (t) async {
    await pump(t, const LibraryHomeScreen(), database: _LateDb());

    await press(t, LogicalKeyboardKey.gameButtonX);
    expect(find.byType(TextField), findsOneWidget);
    await press(t, LogicalKeyboardKey.arrowDown);
    expect(focusedCard(), isNotNull);

    await press(t, LogicalKeyboardKey.gameButtonB);
    expect(find.byType(TextField), findsNothing);
    expect(focusedCard(), isNotNull);

    // The screen's buttons still work.
    await press(t, LogicalKeyboardKey.gameButtonX);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('A on a scraper switch flips it', (t) async {
    await pump(t, const ScraperScreen());
    final boxArt = find.widgetWithText(SwitchListTile, 'Box Art');
    final before = t.widget<SwitchListTile>(boxArt).value;
    Focus.of(t.element(find.text('Box Art'))).requestFocus();
    await t.pumpAndSettle();
    await press(t, LogicalKeyboardKey.gameButtonA);
    expect(t.widget<SwitchListTile>(boxArt).value, !before);
  });

  testWidgets('a screen with nothing to focus still takes buttons', (t) async {
    await pump(t, const AchievementsScreen());
    // Only Back is focusable; the D-pad reaches it.
    expect(focusedCard(), isNull);
    await press(t, LogicalKeyboardKey.arrowDown);
    expect(focusedCard(), 'Back');
  });

  testWidgets('the folder picker keeps focus in an empty folder', (t) async {
    final root = Directory.systemTemp.createTempSync('aion_browser');
    addTearDown(() => root.deleteSync(recursive: true));
    Directory('${root.path}/a').createSync();
    Directory('${root.path}/b').createSync();
    await pump(
      t,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => unawaited(
            showFolderBrowser(context, title: 'Pick', start: root.path),
          ),
          child: const Text('open'),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(focusedCard(), '.. (up)');

    // Enter the third row, an empty folder: that row no longer exists.
    await press(t, LogicalKeyboardKey.arrowDown);
    await press(t, LogicalKeyboardKey.arrowDown);
    expect(focusedCard(), 'b');
    await press(t, LogicalKeyboardKey.gameButtonA);
    expect(find.text('No subfolders'), findsOneWidget);

    // B goes up a folder instead of closing the picker.
    await press(t, LogicalKeyboardKey.gameButtonB);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('a'), findsOneWidget);
    expect(focusedCard(), isNotNull);
  });

  testWidgets('content that arrives late takes focus over Back', (t) async {
    var loaded = false;
    late StateSetter update;
    await pump(
      t,
      StatefulBuilder(
        builder: (context, setState) {
          update = setState;
          return AionScaffold(
            title: 'Late',
            legend: const [],
            body: loaded
                ? GamepadFocusCard(
                    autofocus: true,
                    onActivate: () {},
                    child: const Text('Trophy'),
                  )
                : const SizedBox(),
          );
        },
      ),
    );
    update(() => loaded = true);
    await t.pumpAndSettle();
    expect(focusedCard(), 'Trophy');
  });

  testWidgets('search moves down to a result that is on screen', (t) async {
    final db = _LateDb([
      for (var i = 0; i < 80; i++)
        testGame(i + 1, 'ps2', 'Game ${'$i'.padLeft(2, '0')}'),
    ]);
    await pump(t, const LibraryHomeScreen(), database: db);
    for (var i = 0; i < 14; i++) {
      await press(t, LogicalKeyboardKey.arrowDown);
    }
    for (var i = 0; i < 14; i++) {
      await press(t, LogicalKeyboardKey.arrowUp);
    }
    await press(t, LogicalKeyboardKey.gameButtonX);
    await press(t, LogicalKeyboardKey.arrowDown);
    expect(focusedCard(), contains('Game 00'));
  });

  testWidgets('Down in a search without results stays in the field', (t) async {
    await pump(t, const LibraryHomeScreen(), database: _LateDb());
    await press(t, LogicalKeyboardKey.gameButtonX);
    await t.enterText(find.byType(TextField), 'zzz');
    await t.pumpAndSettle();
    await press(t, LogicalKeyboardKey.arrowDown);
    expect(
      FocusManager.instance.primaryFocus!.context!
          .findAncestorStateOfType<EditableTextState>(),
      isNotNull,
    );
  });
}
