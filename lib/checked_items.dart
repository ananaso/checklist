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
  try {
    await SharedPreferencesAsync().setString(_key, choice.name);
  } catch (error) {
    debugPrint('Could not save the checked items choice: $error');
  }
}

/// Asks how to show checked items; a choice applies at once.
///
/// Not radio buttons: a radio group picks as the arrow keys move through it,
/// which would close the dialog before the keyboard reached the other choices.
Future<void> showCheckedItemsDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Checked items'),
      children: [
        for (final choice in CheckedItems.values)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: Text(choice.label),
            selected: choice == checkedItems.value,
            autofocus: choice == checkedItems.value,
            trailing: choice == checkedItems.value
                ? const Icon(Icons.check)
                : null,
            onTap: () {
              Navigator.of(context).pop();
              _choose(choice);
            },
          ),
      ],
    ),
  );
}
