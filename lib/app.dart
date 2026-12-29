import 'package:checklist/checklists_screen.dart';
import 'package:checklist/layout.dart';
import 'package:checklist/theme_color.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// Where messages that don't belong to one screen are shown.
final messengerKey = GlobalKey<ScaffoldMessengerState>();

class NoStretchScrollBehavior extends MaterialScrollBehavior {
  const NoStretchScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;
}

ThemeData _theme(ColorScheme colors) => ThemeData(
  colorScheme: colors,
  dialogTheme: const DialogThemeData(
    constraints: BoxConstraints(minWidth: 280, maxWidth: 560),
  ),
  listTileTheme: ListTileThemeData(
    selectedColor: colors.onSecondaryContainer,
    selectedTileColor: colors.secondaryContainer,
  ),
  snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
);

/// The app's theme and navigator around [home].
class ChecklistApp extends StatelessWidget {
  const ChecklistApp({
    super.key,
    this.home = const ChecklistsScreen(),
    this.navigatorKey,
    this.builder,
  });

  final Widget home;
  final GlobalKey<NavigatorState>? navigatorKey;
  final TransitionBuilder? builder;

  @override
  Widget build(BuildContext context) {
    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) => Provider.value(
        value: WallpaperColors(lightDynamic != null),
        child: ValueListenableBuilder(
          valueListenable: themeColor,
          builder: (context, color, _) => MaterialApp(
            title: 'Checklist',
            navigatorKey: navigatorKey,
            scaffoldMessengerKey: messengerKey,
            builder: builder,
            scrollBehavior: const NoStretchScrollBehavior(),
            theme: _theme(
              lightDynamic ?? ColorScheme.fromSeed(seedColor: color.seed),
            ),
            darkTheme: _theme(
              darkDynamic ??
                  ColorScheme.fromSeed(
                    seedColor: color.seed,
                    brightness: Brightness.dark,
                  ),
            ),
            home: home,
          ),
        ),
      ),
    );
  }
}

/// Calls [onResume] and catches the store up whenever the app returns to the
/// foreground, since phones drop the live-update connection of backgrounded
/// apps.
class RefreshOnResume extends StatefulWidget {
  const RefreshOnResume({super.key, this.onResume, required this.child});

  final VoidCallback? onResume;
  final Widget child;

  @override
  State<RefreshOnResume> createState() => _RefreshOnResumeState();
}

class _RefreshOnResumeState extends State<RefreshOnResume> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        final store = Provider.of<ChecklistStore>(context, listen: false);
        if (store is RemoteChecklistStore) store.refresh();
        widget.onResume?.call();
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Shown in place of data that couldn't be loaded.
class LoadError extends StatelessWidget {
  const LoadError({super.key, required this.error, this.onRetry});

  final Object error;

  /// What Retry does, if fetching from the server again isn't enough.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return StatusMessage(
      icon: Icons.error_outline,
      title: 'Couldn\'t load',
      detail: '$error',
      actions: [
        FilledButton(
          onPressed: () {
            final store = Provider.of<ChecklistStore>(context, listen: false);
            if (store is RemoteChecklistStore) store.refresh();
            onRetry?.call();
          },
          child: const Text('Retry'),
        ),
      ],
    );
  }
}
