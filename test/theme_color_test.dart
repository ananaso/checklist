import 'package:checklist/app.dart';
import 'package:checklist/checklists_screen.dart';
import 'package:checklist/theme_color.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// A store with nothing in it.
class _Store implements ChecklistStore {
  @override
  Stream<List<Checklist>> watchChecklists() => Stream.value([]);

  @override
  Stream<List<ChecklistGroup>> watchGroups() => Stream.value([]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The primary color a theme made from [color] has.
Color _primary(ThemeColor color) =>
    ColorScheme.fromSeed(seedColor: color.seed!).primary;

void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    themeColor.value = ThemeColor.wallpaper;
  });

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(
    ChecklistApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showThemeColorDialog(context),
          child: const Text('open'),
        ),
      ),
    ),
  );

  Color current(WidgetTester tester) =>
      Theme.of(tester.element(find.text('open'))).colorScheme.primary;

  testWidgets('a saved choice recolors the app and is remembered', (
    tester,
  ) async {
    await pump(tester);
    expect(current(tester), _primary(ThemeColor.teal));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Green'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(current(tester), _primary(ThemeColor.green));
    themeColor.value = ThemeColor.teal;
    await loadThemeColor();
    expect(themeColor.value, ThemeColor.green);
  });

  testWidgets('cancelling changes nothing', (tester) async {
    await pump(tester);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Blue'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(current(tester), _primary(ThemeColor.teal));
  });

  /// Makes the system report wallpaper colors, or none.
  void mockWallpaper(WidgetTester tester, {required bool present}) {
    const channel = MethodChannel('io.material.plugins/dynamic_color');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async =>
          present && call.method == 'getAccentColor' ? 0xFF112233 : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  Future<void> choose(WidgetTester tester, String label) async {
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
  }

  testWidgets('the wallpaper is followed until another color is chosen', (
    tester,
  ) async {
    mockWallpaper(tester, present: true);
    await pump(tester);
    await tester.pumpAndSettle();
    final wallpaper = current(tester);
    expect(wallpaper, isNot(_primary(ThemeColor.teal)));

    await choose(tester, 'Green');
    expect(current(tester), _primary(ThemeColor.green));

    await choose(tester, 'Wallpaper');
    expect(current(tester), wallpaper);
    expect(themeColor.value, ThemeColor.wallpaper);

    themeColor.value = ThemeColor.green;
    await loadThemeColor();
    expect(themeColor.value, ThemeColor.wallpaper);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('open'))).colorScheme.brightness,
      Brightness.dark,
    );
  });

  testWidgets('without a wallpaper it is not offered, nor replaced by Save', (
    tester,
  ) async {
    mockWallpaper(tester, present: false);
    await pump(tester);
    await choose(tester, 'Teal');

    expect(themeColor.value, ThemeColor.wallpaper);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Wallpaper'), findsNothing);
  });

  testWidgets('the menu offers Color', (tester) async {
    mockWallpaper(tester, present: true);
    await tester.pumpWidget(
      Provider<ChecklistStore>.value(
        value: _Store(),
        child: const ChecklistApp(home: ChecklistsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();

    expect(find.text('Color'), findsOneWidget);
  });

  test('an unknown saved choice keeps the default', () async {
    await SharedPreferencesAsync().setString('themeColor', 'mauve');
    await loadThemeColor();
    expect(themeColor.value, ThemeColor.wallpaper);
  });
}
