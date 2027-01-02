import 'package:material_ui/material_ui.dart';

import '../theme/aion_theme.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/app_database.dart';
import '../models/config_models.dart';
import '../providers/app_providers.dart';
import '../widgets/controller_legend_bar.dart';
import '../widgets/focus_keeper.dart';
import '../widgets/game_cover.dart';
import '../widgets/gamepad_focus_card.dart';
import '../widgets/system_menu_overlay.dart';
import 'android_apps_screen.dart';
import 'game_detail_screen.dart';
import 'settings_screen.dart';

class LibraryHomeScreen extends ConsumerStatefulWidget {
  const LibraryHomeScreen({super.key});
  @override
  ConsumerState<LibraryHomeScreen> createState() => _LibraryHomeScreenState();
}

class _LibraryHomeScreenState extends ConsumerState<LibraryHomeScreen> {
  final _appsKey = GlobalKey<AndroidAppsViewState>();
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();
  final _keeper = GlobalKey<FocusKeeperState>();
  final _tabBarKey = GlobalKey<_TabBarState>();
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    // Pick up installed/uninstalled store games (no-op where no store runs).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Best effort: a failing store must never break the library screen.
      ref
          .read(librarySyncServiceProvider)
          .sync(ref.read(librarySourcesProvider), ref.read(databaseProvider))
          .then<void>((_) {}, onError: (Object _) {});
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    setState(() => _searching = !_searching);
    if (_searching) {
      _searchFocus.requestFocus();
    } else {
      _searchController.clear();
      ref.read(searchQueryProvider.notifier).state = '';
    }
  }

  List<String?> _tabIds(List<SystemConfig> systems) => [
    null,
    ...systems.map((s) => s.id),
    kAndroidAppsFilter,
  ];

  void _cycle(int delta, List<SystemConfig> systems) {
    final tabs = _tabIds(systems);
    final cur = ref.read(selectedSystemFilterProvider);
    var i = tabs.indexOf(cur);
    if (i < 0) i = 0;
    ref.read(selectedSystemFilterProvider.notifier).state =
        tabs[(i + delta) % tabs.length];
    // After the rebuild lands, scroll the system bar so the selected tab is
    // in view: L1/R1 cycle many systems and the strip scrolls, not the page.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _tabBarKey.currentState?.scrollToSelected();
    });
  }

  void _openDetail(Game g) => Navigator.of(context)
      .push(MaterialPageRoute(builder: (_) => GameDetailScreen(gameId: g.id)));

  void _quickOptions(Game g) {
    ref.read(databaseProvider).toggleFavorite(g.id, g.isFavorite);
  }

  @override
  Widget build(BuildContext context) {
    final systems =
        ref.watch(systemsConfigProvider).value ?? const <SystemConfig>[];
    final tabSystems = ref.watch(systemsWithGamesProvider);
    final selected = ref.watch(selectedSystemFilterProvider);
    final ap = ref.watch(appearanceProvider);
    final gamesAsync = ref.watch(filteredGamesProvider);
    final isApps = selected == kAndroidAppsFilter;
    final colorFor = {for (final s in systems) s.id: s.accentColor};
    final shortFor = {for (final s in systems) s.id: s.shortName};

    final bindings = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.gameButtonLeft1): () =>
          _cycle(-1, tabSystems),
      const SingleActivator(LogicalKeyboardKey.gameButtonRight1): () =>
          _cycle(1, tabSystems),
      const SingleActivator(LogicalKeyboardKey.gameButtonSelect): () =>
          showAionSystemMenuOverlay(context, ref),
      const SingleActivator(LogicalKeyboardKey.gameButtonStart): () =>
          Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
      const SingleActivator(LogicalKeyboardKey.gameButtonY): () =>
          _appsKey.currentState?.openInfo(),
      const SingleActivator(LogicalKeyboardKey.gameButtonX): _toggleSearch,
      // The library is the root screen, so B only means "close search".
      if (_searching)
        const SingleActivator(LogicalKeyboardKey.gameButtonB): _toggleSearch,
    };

    return CallbackShortcuts(
      bindings: bindings,
      child: Scaffold(
        body: SafeArea(
          child: FocusKeeper(
            key: _keeper,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(28, 14, 28, 8),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.sports_esports_rounded,
                        size: 30,
                        color: Colors.white70,
                      ),
                      const SizedBox(width: 10),
                      Image.asset(
                        'assets/images/aion-wordmark.png',
                        height: 21,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 28),
                      Expanded(
                        child: _TabBar(
                          key: _tabBarKey,
                          tabs: [
                            ('All Games', null),
                            for (final s in tabSystems) (s.shortName, s.id),
                            ('Android Apps', kAndroidAppsFilter),
                          ],
                          selected: selected,
                          accent: ap.accentColor,
                          onSelect: (id) =>
                              ref
                                      .read(
                                        selectedSystemFilterProvider.notifier,
                                      )
                                      .state =
                                  id,
                        ),
                      ),
                      const SizedBox(width: 16),
                      if (_searching && !isApps)
                        SizedBox(
                          width: 220,
                          // A text field keeps the arrow keys to itself; Down
                          // leaves it for the results.
                          child: CallbackShortcuts(
                            bindings: {
                              const SingleActivator(
                                LogicalKeyboardKey.arrowDown,
                              ): () =>
                                  _keeper.currentState?.focusFirst(),
                            },
                            child: TextField(
                              controller: _searchController,
                              focusNode: _searchFocus,
                              decoration: const InputDecoration(
                                hintText: 'Search games',
                                isDense: true,
                                border: InputBorder.none,
                              ),
                              onChanged: (v) =>
                                  ref.read(searchQueryProvider.notifier).state =
                                      v,
                              onSubmitted: (_) =>
                                  _keeper.currentState?.focusFirst(),
                            ),
                          ),
                        ),
                      if (!isApps)
                        // Touch only: a gamepad uses X.
                        ExcludeFocus(
                          child: IconButton(
                            tooltip: _searching ? 'Close search' : 'Search',
                            icon: Icon(
                              _searching ? Icons.close : Icons.search,
                              color: Colors.white70,
                            ),
                            onPressed: _toggleSearch,
                          ),
                        ),
                      const SizedBox(width: 10),
                      const Icon(Icons.wifi, color: Colors.white70),
                      const SizedBox(width: 10),
                      const Icon(Icons.battery_5_bar, color: Colors.white70),
                    ],
                  ),
                ),
                Expanded(
                  child: isApps
                      ? AndroidAppsView(
                          key: _appsKey,
                          columns: ap.gridColumns,
                          accent: ap.accentColor,
                        )
                      : gamesAsync.when(
                          loading: () =>
                              const Center(child: CircularProgressIndicator()),
                          error: (e, _) => Center(child: Text('Error: $e')),
                          data: (games) => games.isEmpty
                              ? Center(
                                  child: Text(
                                    _searchController.text.isNotEmpty
                                        ? 'No games match "${_searchController.text}".'
                                        : 'No games found. Press START → Settings to scan your ROMs folder.',
                                    style: const TextStyle(
                                      color: Colors.white54,
                                      fontSize: 16,
                                    ),
                                  ),
                                )
                              : _GameGrid(
                                  games: games,
                                  columns: ap.gridColumns,
                                  layout: ap.layoutMode,
                                  accent: ap.accentColor,
                                  showBadges: ap.showPlatformBadges,
                                  colorFor: colorFor,
                                  shortFor: shortFor,
                                  onOpen: _openDetail,
                                  onQuick: _quickOptions,
                                ),
                        ),
                ),
                ControllerLegendBar(
                  bindings: bindings,
                  prompts: [
                    const LegendPrompt(
                      buttonLabel: 'L1 / R1',
                      actionLabel: 'Switch System',
                    ),
                    LegendPrompt(
                      buttonLabel: 'A',
                      actionLabel: isApps ? 'Launch App' : 'Details',
                    ),
                    LegendPrompt(
                      buttonLabel: 'Y',
                      actionLabel: isApps ? 'App Info' : 'Quick Options',
                    ),
                    const LegendPrompt(buttonLabel: 'X', actionLabel: 'Search'),
                    const LegendPrompt(
                      buttonLabel: 'SELECT',
                      actionLabel: 'Menu',
                    ),
                    const LegendPrompt(
                      buttonLabel: 'START',
                      actionLabel: 'Settings',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TabBar extends StatefulWidget {
  final List<(String, String?)> tabs;
  final String? selected;
  final Color accent;
  final ValueChanged<String?> onSelect;
  const _TabBar({
    super.key,
    required this.tabs,
    required this.selected,
    required this.accent,
    required this.onSelect,
  });

  @override
  State<_TabBar> createState() => _TabBarState();
}

class _TabBarState extends State<_TabBar> {
  /// Scrolls the system bar so the selected tab is in view.
  void scrollToSelected() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final index =
          widget.tabs.indexWhere((t) => t.$2 == widget.selected);
      if (index < 0) return;
      final context = _contexts[index];
      if (context == null) return;
      Scrollable.ensureVisible(
        context,
        alignment: 0.5,
        duration: const Duration(milliseconds: 150),
        curve: Curves.fastOutSlowIn,
      );
    });
  }

  final _contexts = <BuildContext?>[];

  @override
  Widget build(BuildContext context) {
    _contexts.clear();
    _contexts.addAll(List.filled(widget.tabs.length, null));
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: context.aion.card,
        borderRadius: BorderRadius.circular(30),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: AlwaysScrollableScrollPhysics(),
        child: Row(
          children: [
            for (var i = 0; i < widget.tabs.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: GestureDetector(
                  onTap: () => widget.onSelect(widget.tabs[i].$2),
                  child: Builder(
                    builder: (ctx) {
                      _contexts[i] = ctx;
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 22,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: widget.tabs[i].$2 == widget.selected
                              ? widget.accent
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(24),
                          boxShadow: widget.tabs[i].$2 == widget.selected
                              ? [
                                  BoxShadow(
                                    color:
                                        widget.accent.withValues(alpha: 0.5),
                                    blurRadius: 14,
                                  ),
                                ]
                              : null,
                        ),
                        child: Text(
                          widget.tabs[i].$1,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: widget.tabs[i].$2 == widget.selected
                                ? Colors.black
                                : Colors.white70,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _GameGrid extends StatelessWidget {
  final List<Game> games;
  final int columns;
  final String layout;
  final Color accent;
  final bool showBadges;
  final Map<String, Color> colorFor;
  final Map<String, String> shortFor;
  final void Function(Game) onOpen;
  final void Function(Game) onQuick;

  const _GameGrid({
    required this.games,
    required this.columns,
    required this.layout,
    required this.accent,
    required this.showBadges,
    required this.colorFor,
    required this.shortFor,
    required this.onOpen,
    required this.onQuick,
  });

  Widget _card(BuildContext context, Game g, int i) {
    final color = colorFor[g.systemId] ?? accent;
    final isM3u = g.filePath.toLowerCase().endsWith('.m3u');
    return _QuickOptionsFocus(
      onQuick: () => onQuick(g),
      child: GamepadFocusCard(
        autofocus: i == 0,
        accentColor: accent,
        onActivate: () => onOpen(g),
        child: Container(
          color: context.aion.cardAlt,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    GameCover(
                      coverPath: g.coverPath,
                      title: g.title,
                      color: color,
                    ),
                    if (showBadges)
                      Positioned(
                        left: 8,
                        top: 8,
                        child: StatusBadge(
                          isM3u
                              ? 'MULTI-DISC • .M3U'
                              : (shortFor[g.systemId] ?? g.systemId),
                          color,
                        ),
                      ),
                    if (g.isFavorite)
                      const Positioned(
                        right: 8,
                        top: 8,
                        child: Icon(
                          Icons.favorite,
                          color: Colors.pinkAccent,
                          size: 22,
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(10),
                child: Text(
                  g.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (layout == 'list') {
      return ListView.separated(
        padding: const EdgeInsets.fromLTRB(28, 12, 28, 16),
        itemCount: games.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, i) => SizedBox(
          height: 64,
          child: _QuickOptionsFocus(
            onQuick: () => onQuick(games[i]),
            child: GamepadFocusCard(
              autofocus: i == 0,
              accentColor: accent,
              onActivate: () => onOpen(games[i]),
              child: Container(
                color: context.aion.cardAlt,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        games[i].title,
                        style: const TextStyle(fontSize: 18),
                      ),
                    ),
                    if (games[i].isFavorite)
                      const Padding(
                        padding: EdgeInsets.only(right: 12),
                        child: Icon(Icons.favorite, color: Colors.pinkAccent),
                      ),
                    Text(
                      shortFor[games[i].systemId] ?? '',
                      style: const TextStyle(color: Colors.white54),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    if (layout == 'carousel') {
      return ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
        itemCount: games.length,
        separatorBuilder: (_, _) => const SizedBox(width: 18),
        itemBuilder: (_, i) =>
            AspectRatio(aspectRatio: 0.72, child: _card(context, games[i], i)),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(28, 12, 28, 16),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        childAspectRatio: 0.72,
        crossAxisSpacing: 16,
        mainAxisSpacing: 16,
      ),
      itemCount: games.length,
      itemBuilder: (_, i) => _card(context, games[i], i),
    );
  }
}

/// Fires [onQuick] when Y is pressed while the child holds focus.
class _QuickOptionsFocus extends StatelessWidget {
  final Widget child;
  final VoidCallback onQuick;
  const _QuickOptionsFocus({required this.child, required this.onQuick});

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    onKeyEvent: (_, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.gameButtonY) {
        onQuick();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: child,
  );
}

class StatusBadge extends StatelessWidget {
  final String label;
  final Color color;
  const StatusBadge(this.label, this.color, {super.key});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.7),
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: color),
    ),
    child: Text(
      label,
      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
    ),
  );
}
