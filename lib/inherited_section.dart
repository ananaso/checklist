import 'package:checklist_core/checklist_core.dart';
import 'package:material_ui/material_ui.dart';

/// The items one other list brings into the list being edited. They can't be
/// changed here, so they're set apart from the list's own rows, with a button
/// to edit the list they come from.
class InheritedSection extends StatelessWidget {
  const InheritedSection({
    super.key,
    required this.section,
    required this.expanded,
    required this.onToggle,
    required this.onEdit,
  });

  final ChecklistSection section;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final count = section.items.length;
    return Card.filled(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            expanded: expanded,
            child: ListTile(
              onTap: onToggle,
              leading: Icon(expanded ? Icons.expand_less : Icons.expand_more),
              title: Text('From ${section.label}'),
              subtitle: Text(switch (count) {
                0 => 'No items',
                1 => '1 item',
                _ => '$count items',
              }),
              trailing: IconButton(
                icon: const Icon(Icons.edit),
                tooltip: 'Edit ${section.label}',
                onPressed: onEdit,
              ),
            ),
          ),
          if (expanded)
            for (final item in section.items)
              Padding(
                // Lined up with the header's title.
                padding: const EdgeInsets.fromLTRB(56, 0, 16, 12),
                child: Text(
                  item.title,
                  style: theme.textTheme.bodyLarge?.copyWith(color: muted),
                ),
              ),
        ],
      ),
    );
  }
}
