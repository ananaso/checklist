/// The color the app is themed from where the system provides no wallpaper
/// colors (the web, and Android before 12): one choice per device.
///
/// The web app doesn't follow the system accent color through CSS's
/// `AccentColor`, as browsers don't reliably give a page the real one.
library;

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum ThemeColor {
  teal('Teal', Colors.teal),
  blue('Blue', Color(0xFF1565C0)),
  green('Green', Color(0xFF2E7D32)),
  purple('Purple', Colors.deepPurple);

  const ThemeColor(this.label, this.seed);

  final String label;
  final Color seed;
}

/// The current choice, which the app's theme follows.
final themeColor = ValueNotifier(ThemeColor.teal);

/// Whether the theme comes from the wallpaper instead, leaving nothing to
/// choose.
class WallpaperColors {
  const WallpaperColors(this.inUse);

  final bool inUse;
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
  var selected = themeColor.value;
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
              for (final choice in ThemeColor.values)
                RadioListTile(
                  value: choice,
                  title: Text(choice.label),
                  secondary: CircleAvatar(
                    radius: 12,
                    backgroundColor: ColorScheme.fromSeed(
                      seedColor: choice.seed,
                      brightness: brightness,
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
  if (choice != null) await _choose(choice);
}
