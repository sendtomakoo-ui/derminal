import 'package:material_ui/material_ui.dart';

import 'motion.dart';

class UnsavedChanges extends StatelessWidget {
  const UnsavedChanges({
    super.key,
    required this.dirty,
    required this.child,
    this.saving = false,
  });
  final bool dirty;
  final bool saving;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: !dirty && !saving,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop || saving || !dirty) return;
      final discard = await appDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Discard unsaved changes?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Discard'),
            ),
          ],
        ),
      );
      if (discard == true && context.mounted) Navigator.pop(context);
    },
    child: child,
  );
}
