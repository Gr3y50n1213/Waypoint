import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'motion.dart';
import 'wp_layout.dart';
import 'wp_controls.dart';
import 'wp_icons.dart';

/// Dialogs and sheets. Screens call these, never `showDialog` or `showModalBottomSheet`.

/// A dialog's buttons in one row, right-aligned, wrapping onto a second line only when they do
/// not fit (the stock layout stacked them in a column once the app typeface made them wider).
Widget wpDialogActions(List<Widget> buttons) => Align(
  alignment: Alignment.centerRight,
  child: Wrap(
    alignment: WrapAlignment.end,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: Sp.s,
    runSpacing: Sp.xs,
    children: buttons,
  ),
);

/// Ask a yes or no question. Returns true only if the person confirms.
Future<bool> showWpConfirm(
  BuildContext context, {
  required String title,
  String? message,
  String confirm = 'OK',
  String cancel = 'Cancel',
  bool destructive = false,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: message == null ? null : Text(message),
      actions: [
        wpDialogActions([
          WpButton.text(
            onPressed: () => Navigator.pop(c, false),
            child: Text(cancel),
          ),
          WpButton.primary(
            onPressed: () => Navigator.pop(c, true),
            destructive: destructive,
            child: Text(confirm),
          ),
        ]),
      ],
    ),
  );
  return ok == true;
}

/// A dialog with your own content (for example a text field). [actions] come back as the
/// value passed to Navigator.pop.
Future<T?> showWpDialog<T>(
  BuildContext context, {
  required String title,
  required WidgetBuilder content,
  required List<Widget> Function(BuildContext) actions,
}) => showDialog<T>(
  context: context,
  builder: (c) =>
      AlertDialog(title: Text(title), content: content(c), actions: actions(c)),
);

/// A sheet that slides up over the screen (layer 3). Scrollable when tall.
Future<T?> showWpSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool tall = false,
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: tall,
  showDragHandle: true,
  useSafeArea: true,
  sheetAnimationStyle: AnimationStyle(
    duration: WpMotion.of(context, WpMotion.spatialDefault.duration),
    curve: WpMotion.spatialDefault.curve,
    reverseDuration: WpMotion.of(context, WpMotion.effectsDefault.duration),
    reverseCurve: WpMotion.effectsDefault.curve,
  ),
  builder: (c) => WpSheetScope(child: Builder(builder: builder)),
);

/// The dialog itself, for screens that build a dialog with its own state (a name prompt).
class WpDialog extends StatelessWidget {
  const WpDialog({super.key, required this.title, this.content, this.actions});
  final Widget title;
  final Widget? content;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) =>
      AlertDialog(title: title, content: content, actions: actions);
}

Future<T?> showWpDialogBuilder<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) => showDialog<T>(context: context, builder: builder);

/// A sheet with a title and a list of choices; the current one is ticked. Returns the choice,
/// or null if the sheet was closed without choosing.
Future<T?> showWpChoiceSheet<T>(
  BuildContext context, {
  required String title,
  required List<(T, String)> options,
  required T selected,

  /// A second line under an option, the same style for each (so every row is the same height).
  Map<T, String> details = const {},
}) => showWpSheet<T>(
  context,
  tall: true,
  builder: (c) => SafeArea(
    child: SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: Sp.xs, bottom: Sp.m),
              child: Text(title, style: Theme.of(c).textTheme.titleLarge),
            ),
            WpGroup([
              for (final (value, label) in options)
                Semantics(
                  selected: value == selected,
                  child: WpGroupRow(
                    label,
                    subtitle: details[value],
                    trailing: value == selected
                        ? Icon(WpIcons.check, color: c.wp.primary)
                        : const SizedBox(width: 24),
                    onTap: () => Navigator.of(c).pop(value),
                  ),
                ),
            ]),
          ],
        ),
      ),
    ),
  ),
);

/// One quick action in [showWpActions]: an icon, a label, and whether it removes something.
class WpAction<T> {
  const WpAction(this.value, this.label, this.icon, {this.destructive = false});
  final T value;
  final String label;
  final IconData icon;
  final bool destructive;
}

/// The quick actions for something held down (a post, a club, an event): a short sheet with
/// a title and one row per action. Returns the chosen action's value, or null when dismissed.
Future<T?> showWpActions<T>(
  BuildContext context, {
  required String title,
  String? subtitle,
  required List<WpAction<T>> actions,
}) => showWpSheet<T>(
  context,
  builder: (c) {
    final w = c.wp;
    final t = Theme.of(c);
    // Scrolls when the rows do not fit (large text); at normal sizes it fits and does not move.
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: Sp.xs, bottom: Sp.m),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.textTheme.titleLarge,
                    ),
                    if (subtitle != null)
                      Text(subtitle, style: t.textTheme.bodySmall),
                  ],
                ),
              ),
              WpGroup([
                for (final a in actions)
                  WpGroupRow(
                    a.label,
                    leading: Icon(
                      a.icon,
                      color: a.destructive ? w.danger : w.ink,
                    ),
                    trailing: const SizedBox.shrink(),
                    onTap: () => Navigator.of(c).pop(a.value),
                  ),
              ]),
            ],
          ),
        ),
      ),
    );
  },
);
