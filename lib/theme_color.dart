/// The color the app is themed from: one choice per device. By default that is
/// the wallpaper's colors (Android 12 and later), and teal where there are none.
///
/// The web app doesn't follow the system accent color through CSS's
/// `AccentColor`, as browsers don't reliably give a page the real one.
library;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum ThemeColor {
  wallpaper('Wallpaper', null),
  teal('Teal', Colors.teal),
  blue('Blue', Color(0xFF1565C0)),
  green('Green', Color(0xFF2E7D32)),
  purple('Purple', Colors.deepPurple);

  const ThemeColor(this.label, this.seed);

  final String label;

  /// Null for the wallpaper's colors, which are not made from one seed here.
  final Color? seed;
}

/// The current choice, which the app's theme follows.
final themeColor = ValueNotifier(ThemeColor.wallpaper);

/// The wallpaper's color schemes, both null where the system provides none.
class WallpaperColors {
  const WallpaperColors(this.light, this.dark);

  final ColorScheme? light;
  final ColorScheme? dark;
}

/// The theme colors for [choice]. Teal stands in for the wallpaper's where
/// there are none.
ColorScheme themeColorScheme(
  ThemeColor choice,
  WallpaperColors? wallpaper,
  Brightness brightness,
) {
  final fromWallpaper = brightness == Brightness.dark
      ? wallpaper?.dark
      : wallpaper?.light;
  if (choice == ThemeColor.wallpaper && fromWallpaper != null) {
    return fromWallpaper;
  }
  return ColorScheme.fromSeed(
    seedColor: choice.seed ?? ThemeColor.teal.seed!,
    brightness: brightness,
  );
}

const _key = 'themeColor';

/// Reads the saved choice into [themeColor], keeping the default if there is
/// none or it can't be read.
Future<void> loadThemeColor() async {
  try {
    final saved = await SharedPreferencesAsync().getString(_key);
    final choice = ThemeColor.values.asNameMap()[saved];
    if (choice != null) themeColor.value = choice;
  } catch (error) {
    debugPrint('Could not load the color choice: $error');
  }
}

Future<void> _choose(ThemeColor choice) async {
  themeColor.value = choice;
  try {
    await SharedPreferencesAsync().setString(_key, choice.name);
  } catch (error) {
    debugPrint('Could not save the color choice: $error');
  }
}

/// Asks for the app's color; a choice applies when saved, not on selection, as
/// in the checked items dialog.
Future<void> showThemeColorDialog(BuildContext context) async {
  final wallpaper = context.read<WallpaperColors?>();
  final choices = [
    for (final choice in ThemeColor.values)
      if (choice != ThemeColor.wallpaper || wallpaper?.light != null) choice,
  ];
  final current = choices.contains(themeColor.value)
      ? themeColor.value
      : ThemeColor.teal;
  var selected = current;
  final brightness = Theme.of(context).brightness;
  final choice = await showDialog<ThemeColor>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Color'),
        scrollable: true,
        // The choices' own padding lines them up with the title.
        contentPadding: const EdgeInsets.only(top: 16),
        content: RadioGroup<ThemeColor>(
          groupValue: selected,
          onChanged: (value) => setState(() => selected = value!),
          child: Column(
            children: [
              for (final choice in choices)
                RadioListTile(
                  value: choice,
                  title: Text(choice.label),
                  secondary: CircleAvatar(
                    radius: 12,
                    backgroundColor: themeColorScheme(
                      choice,
                      wallpaper,
                      brightness,
                    ).primary,
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(selected),
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  // Saving what was already selected must not turn the default into a choice:
  // a phone upgraded to Android 12 should then follow its wallpaper.
  if (choice != null && choice != current) await _choose(choice);
}
