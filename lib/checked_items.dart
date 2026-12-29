/// How a list shows its checked items: one choice per device, for every list.
library;

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum CheckedItems {
  inPlace('Leave in place'),
  atBottom('Move to the bottom'),
  hidden('Hide');

  const CheckedItems(this.label);

  final String label;
}

/// The current choice, which open lists follow.
final checkedItems = ValueNotifier(CheckedItems.inPlace);

const _key = 'checkedItems';

/// Reads the saved choice into [checkedItems], keeping the default if there is
/// none or it can't be read.
Future<void> loadCheckedItems() async {
  try {
    final saved = await SharedPreferencesAsync().getString(_key);
    final choice = CheckedItems.values.asNameMap()[saved];
    if (choice != null) checkedItems.value = choice;
  } catch (error) {
    debugPrint('Could not load the checked items choice: $error');
  }
}

Future<void> _choose(CheckedItems choice) async {
  checkedItems.value = choice;
  await SharedPreferencesAsync().setString(_key, choice.name);
}

/// Asks how to show checked items; a choice applies at once.
Future<void> showCheckedItemsDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Checked items'),
      children: [
        RadioGroup<CheckedItems>(
          groupValue: checkedItems.value,
          // Null when the current choice is tapped, which closes too.
          onChanged: (choice) {
            Navigator.of(context).pop();
            if (choice != null) _choose(choice);
          },
          child: Column(
            children: [
              for (final choice in CheckedItems.values)
                RadioListTile(
                  value: choice,
                  title: Text(choice.label),
                  toggleable: true,
                ),
            ],
          ),
        ),
      ],
    ),
  );
}
