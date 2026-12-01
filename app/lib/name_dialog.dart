import 'package:material_ui/material_ui.dart';

import 'design/wp_controls.dart';
import 'design/wp_overlays.dart';

/// Asks for a name. An empty name is refused inside the dialog, next to the field, so the
/// message is never hidden behind other controls. Returns the trimmed name, or null if cancelled.
Future<String?> askForName(
  BuildContext context, {
  required String title,
  required String initial,
  String label = 'Name',
  String? message,
  String confirm = 'Save',
}) {
  return showWpDialogBuilder<String>(
    context: context,
    builder: (c) {
      final ctrl = TextEditingController(text: initial);
      String? error;
      return StatefulBuilder(
        builder: (c, setState) {
          void submit() {
            final v = ctrl.text.trim();
            if (v.isEmpty) {
              setState(() => error = 'Give it a name.');
            } else {
              Navigator.pop(c, v);
            }
          }

          return WpDialog(
            title: Text(title),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (message != null) ...[
                  Text(message),
                  const SizedBox(height: 12),
                ],
                WpTextField(
                  controller: ctrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: label,
                    errorText: error,
                  ),
                  textInputAction: TextInputAction.done,
                  onChanged: (_) {
                    if (error != null) setState(() => error = null);
                  },
                  onSubmitted: (_) => submit(),
                ),
              ],
            ),
            actions: [
              WpButton.text(
                onPressed: () => Navigator.pop(c),
                child: const Text('Cancel'),
              ),
              WpButton.primary(onPressed: submit, child: Text(confirm)),
            ],
          );
        },
      );
    },
  );
}
