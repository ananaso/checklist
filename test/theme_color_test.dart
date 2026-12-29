import 'package:checklist/app.dart';
import 'package:checklist/theme_color.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// The primary color a theme made from [color] has.
Color _primary(ThemeColor color) =>
    ColorScheme.fromSeed(seedColor: color.seed).primary;

void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    themeColor.value = ThemeColor.teal;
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

  test('an unknown saved choice keeps the default', () async {
    await SharedPreferencesAsync().setString('themeColor', 'mauve');
    await loadThemeColor();
    expect(themeColor.value, ThemeColor.teal);
  });
}
