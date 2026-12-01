import 'package:flutter/services.dart' show TextInputFormatter;
import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'motion.dart';
import 'wp_haptics.dart';
import 'wp_connected.dart';
import 'wp_press.dart';
import 'wp_icons.dart';
import 'wp_loading.dart';

// The only place Material controls are used. Screens call these wrappers (UI-SPEC section 2.6,
// skill section 0). This file is the Android implementation (Material 3 Expressive look through
// our tokens). An iOS implementation with native controls is added next to it later; screens
// will not change.

enum WpButtonKind { primary, secondary, text, tonal }

/// A button. Primary is the one filled action on a screen (accent colour), secondary is outlined,
/// text is an underlined link-style action.
class WpButton extends StatelessWidget {
  const WpButton._(
    this.kind,
    this.onPressed,
    this.child,
    this.icon,
    this.compact,
    this.destructive, {
    super.key,
    this.haptic = WpHaptic.tap,
  });

  const WpButton.primary({
    Key? key,
    required VoidCallback? onPressed,
    required Widget child,
    bool compact = false,
    bool destructive = false,
    WpHaptic? haptic = WpHaptic.tap,
  }) : this._(
         WpButtonKind.primary,
         onPressed,
         child,
         null,
         compact,
         destructive,
         key: key,
         haptic: haptic,
       );
  const WpButton.secondary({
    Key? key,
    required VoidCallback? onPressed,
    required Widget child,
    bool compact = false,
  }) : this._(
         WpButtonKind.secondary,
         onPressed,
         child,
         null,
         compact,
         false,
         key: key,
       );

  /// A tonal pill (Add a goal, Change): the selected colour, or the surface with [surface].
  const WpButton.tonal({
    Key? key,
    required VoidCallback? onPressed,
    required Widget child,
    bool surface = false,
  }) : this._(
         WpButtonKind.tonal,
         onPressed,
         child,
         null,
         surface,
         false,
         key: key,
       );
  const WpButton.text({
    Key? key,
    required VoidCallback? onPressed,
    required Widget child,
    bool destructive = false,
  }) : this._(
         WpButtonKind.text,
         onPressed,
         child,
         null,
         false,
         destructive,
         key: key,
       );
  const WpButton.primaryIcon({
    Key? key,
    required VoidCallback? onPressed,
    required Widget icon,
    required Widget label,
    bool compact = false,
    WpHaptic? haptic = WpHaptic.tap,
  }) : this._(
         WpButtonKind.primary,
         onPressed,
         label,
         icon,
         compact,
         false,
         key: key,
         haptic: haptic,
       );
  const WpButton.secondaryIcon({
    Key? key,
    required VoidCallback? onPressed,
    required Widget icon,
    required Widget label,
    bool compact = false,
  }) : this._(
         WpButtonKind.secondary,
         onPressed,
         label,
         icon,
         compact,
         false,
         key: key,
       );

  final WpButtonKind kind;
  final VoidCallback? onPressed;
  final Widget child;
  final Widget? icon;
  final bool compact;
  final bool destructive;

  /// Played when the button is pressed; [WpHaptic.confirm] for actions that complete something.
  final WpHaptic? haptic;

  /// Android (Material 3 Expressive): round at rest, the corners tighten to 12 while pressed.
  /// iPhone keeps its shape; the press is the dip in scale.
  static WidgetStateProperty<OutlinedBorder> _shape(BuildContext context) {
    final morph = Theme.of(context).platform != TargetPlatform.iOS;
    return WidgetStateProperty.resolveWith(
      (s) => morph && s.contains(WidgetState.pressed)
          ? const RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(Rad.inner)),
            )
          : const StadiumBorder(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final min = compact ? const Size(48, 48) : null;
    final tap = withHaptic(onPressed, haptic);
    final Widget button;
    switch (kind) {
      case WpButtonKind.primary:
        final style = FilledButton.styleFrom(
          minimumSize: min,
          backgroundColor: destructive ? c.danger : null,
          foregroundColor: destructive ? c.paper : null,
          animationDuration: WpMotion.spatialDefault.duration,
        ).copyWith(shape: _shape(context));
        button = icon == null
            ? FilledButton(onPressed: tap, style: style, child: child)
            : FilledButton.icon(
                onPressed: tap,
                style: style,
                icon: icon,
                label: child,
              );
      case WpButtonKind.secondary:
        final style = OutlinedButton.styleFrom(
          minimumSize: min,
          animationDuration: WpMotion.spatialDefault.duration,
        ).copyWith(shape: _shape(context));
        button = icon == null
            ? OutlinedButton(onPressed: tap, style: style, child: child)
            : OutlinedButton.icon(
                onPressed: tap,
                style: style,
                icon: icon,
                label: child,
              );
      case WpButtonKind.tonal:
        // [compact] carries "on the surface" for this kind.
        button = FilledButton(
          onPressed: tap,
          style: FilledButton.styleFrom(
            minimumSize: const Size(48, 44),
            // Room above and below for a label that wraps at large text; one line stays 44 high.
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
            backgroundColor: compact ? c.surface : c.selected,
            foregroundColor: compact ? c.ink : c.onSelected,
            textStyle: const TextStyle(
              fontFamily: wpFontFamily,
              fontWeight: FontWeight.w600,
              fontSize: 16,
            ),
          ).copyWith(shape: _shape(context)),
          child: child,
        );
      case WpButtonKind.text:
        button = TextButton(
          onPressed: tap,
          style: destructive
              ? TextButton.styleFrom(
                  foregroundColor: c.danger,
                  textStyle: TextStyle(
                    fontFamily: wpFontFamily,
                    fontWeight: FontWeight.w700,
                    fontSize: 20,
                    fontFeatures: wpTabular,
                  ),
                )
              : null,
          child: child,
        );
    }
    return WpPress(enabled: onPressed != null, child: button);
  }
}

class WpIconButton extends StatelessWidget {
  const WpIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.constraints,
    this.circled = false,
    this.size,
  });
  final Widget icon;

  /// The icon size when it is not [circled] (a plain top-bar icon is 28).
  final double? size;
  final VoidCallback? onPressed;
  final String? tooltip;
  final BoxConstraints? constraints;

  /// Drawn as a round button (a filled circle with a hairline edge), for actions in a page's
  /// top bar such as the Feed's search, messages and notifications.
  final bool circled;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return WpPress(
      scale: 0.88,
      enabled: onPressed != null,
      child: IconButton(
        icon: icon,
        onPressed: withHaptic(onPressed, WpHaptic.tap),
        tooltip: tooltip,
        constraints: constraints,
        iconSize: circled ? 22 : size,
        style: circled
            ? IconButton.styleFrom(
                backgroundColor: c.surface,
                foregroundColor: c.ink,
                side: BorderSide(color: c.contour),
                fixedSize: const Size.square(44),
                minimumSize: const Size.square(44),
                padding: EdgeInsets.zero,
              )
            : null,
      ),
    );
  }
}

/// A choice that is either selected or not (filters, sports, periods). Selection uses the accent.
class WpChip extends StatelessWidget {
  const WpChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
    this.avatar,
  });
  final Widget label;
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final Widget? avatar;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);
    final fg = selected ? c.onSelected : c.ink;
    return Semantics(
      button: true,
      selected: selected,
      enabled: onSelected != null,
      child: WpPress(
        haptic: WpHaptic.select,
        enabled: onSelected != null,
        onTap: onSelected == null ? null : () => onSelected!(!selected),
        // Drawn 47 high; the half point above and below makes the place to tap 48 (the
        // Android minimum) without changing how it looks.
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 0.5),
          child: AnimatedContainer(
            duration: duration,
            curve: curve,
            height: 47,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            decoration: BoxDecoration(
              color: selected ? c.selected : null,
              borderRadius: BorderRadius.circular(Rad.pill),
              border: Border.all(
                color: selected ? const Color(0x00000000) : c.outline,
              ),
            ),
            child: IconTheme.merge(
              data: IconThemeData(color: fg, size: 21),
              child: DefaultTextStyle.merge(
                style: TextStyle(
                  fontFamily: wpFontFamily,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: fg,
                  fontFeatures: wpTabular,
                ),
                maxLines: 1,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (selected) ...[
                      Icon(WpIcons.check, size: 17, color: fg),
                      const SizedBox(width: 8),
                    ],
                    if (avatar != null) ...[avatar!, const SizedBox(width: 8)],
                    label,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class WpSegment<T> {
  const WpSegment(this.value, this.label);
  final T value;
  final String label;
}

/// Two to four exclusive choices in a row. With very large text it scrolls sideways instead of
/// overflowing.
class WpSegmented<T> extends StatelessWidget {
  const WpSegmented({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.disabled = const {},
    this.pill = false,
  });
  final List<WpSegment<T>> segments;

  /// A rounded track with the chosen choice as a filled pill inside it.
  final bool pill;
  final T selected;
  final ValueChanged<T> onChanged;

  /// Choices shown but not available yet (greyed out).
  final Set<T> disabled;

  void _pick(T v) {
    if (v == selected) return;
    WpHaptics.play(WpHaptic.select);
    onChanged(v);
  }

  @override
  Widget build(BuildContext context) {
    if (pill) return _pill(context);
    // The Material 3 Expressive connected group: the chosen one rounds its corners (ADR 0014).
    return WpConnectedChoice<T>(
      choices: [for (final s in segments) WpChoice(s.value, s.label)],
      selected: selected,
      onChanged: onChanged,
      disabled: disabled,
      height: 48,
      fontSize: 15,
    );
  }

  Widget _pill(BuildContext context) {
    final c = context.wp;
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsFast);
    return SizedBox(
      child: Row(
        children: [
          for (final s in segments)
            Expanded(
              // A longer label gets a little more room; none ever breaks over two lines.
              flex: s.label.length + 6,
              child: Semantics(
                button: true,
                selected: s.value == selected,
                enabled: !disabled.contains(s.value),
                // The chosen pill fades in its colour; choices not available are dimmed.
                child: AnimatedOpacity(
                  opacity: disabled.contains(s.value) ? 0.4 : 1,
                  duration: duration,
                  curve: curve,
                  child: AnimatedContainer(
                    duration: duration,
                    curve: curve,
                    margin: const EdgeInsets.symmetric(horizontal: 2.5),
                    decoration: BoxDecoration(
                      color: s.value == selected
                          ? c.selected
                          : c.selected.withValues(alpha: 0),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      borderRadius: BorderRadius.circular(99),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(99),
                        onTap: disabled.contains(s.value)
                            ? null
                            : () => _pick(s.value),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 50),
                          child: Center(
                            child: AnimatedDefaultTextStyle(
                              duration: duration,
                              curve: curve,
                              style: TextStyle(
                                fontFamily: wpFontFamily,
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: s.value == selected
                                    ? c.onSelected
                                    : c.inkMuted,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: Sp.s,
                                ),
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    s.label,
                                    maxLines: 1,
                                    softWrap: false,
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class WpSwitchRow extends StatelessWidget {
  const WpSwitchRow({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
    this.contentPadding,
  });
  final Widget title;
  final Widget? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context) => SwitchListTile(
    contentPadding: contentPadding ?? EdgeInsets.zero,
    title: title,
    subtitle: subtitle,
    value: value,
    onChanged: onChanged == null
        ? null
        : (v) {
            WpHaptics.play(v ? WpHaptic.toggleOn : WpHaptic.toggleOff);
            onChanged!(v);
          },
  );
}

/// A row in a list: leading, title, subtitle, trailing, tap.
class WpRow extends StatelessWidget {
  const WpRow({
    super.key,
    this.leading,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.contentPadding,
    this.minVerticalPadding,
    this.selected = false,
    this.enabled = true,
    this.isThreeLine = false,
  });
  final Widget? leading;
  final Widget title;
  final Widget? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry? contentPadding;
  final double? minVerticalPadding;
  final bool selected;
  final bool enabled;
  final bool isThreeLine;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: leading,
    title: title,
    subtitle: subtitle,
    trailing: trailing,
    onTap: onTap,
    contentPadding: contentPadding,
    minVerticalPadding: minVerticalPadding,
    selected: selected,
    enabled: enabled,
    isThreeLine: isThreeLine,
  );
}

class WpMenuItem<T> {
  const WpMenuItem(
    this.value,
    this.label, {
    this.destructive = false,
    this.dividerBefore = false,
    this.icon,
  });
  final T value;
  final String label;
  final bool destructive;
  final bool dividerBefore;
  final IconData? icon;
}

/// An overflow menu. Destructive items are last and set apart.
class WpMenuButton<T> extends StatelessWidget {
  const WpMenuButton({
    super.key,
    required this.items,
    required this.onSelected,
    this.tooltip = 'More actions',
  });
  final List<WpMenuItem<T>> items;
  final ValueChanged<T> onSelected;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return PopupMenuButton<T>(
      tooltip: tooltip,
      icon: const Icon(WpIcons.more),
      onSelected: onSelected,
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Rad.card),
        side: BorderSide(color: c.contour),
      ),
      itemBuilder: (_) => [
        for (final i in items) ...[
          if (i.dividerBefore) const PopupMenuDivider(),
          PopupMenuItem<T>(
            value: i.value,
            child: Text(
              i.label,
              style: i.destructive
                  ? TextStyle(color: c.danger, fontWeight: FontWeight.w700)
                  : null,
            ),
          ),
        ],
      ],
    );
  }
}

class WpSlider extends StatelessWidget {
  const WpSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.label,
    this.semanticFormatterCallback,
  });
  final double value;
  final ValueChanged<double>? onChanged;
  final double min;
  final double max;
  final int? divisions;
  final String? label;

  /// What a screen reader says for a value ("400 metres").
  final String Function(double)? semanticFormatterCallback;

  /// The Material 3 Expressive slider (the 2024 design: a slim handle with a gap in the track).
  /// The value shows above the handle while dragging, and a stepped slider gives a light tick
  /// at each step it passes (ADR 0014, rule 4). The thumb follows the finger without lag.
  @override
  Widget build(BuildContext context) {
    final f = onChanged;
    return Slider(
      value: value,
      onChanged: f == null
          ? null
          : (v) {
              if (divisions != null && v != value) {
                WpHaptics.play(WpHaptic.select);
              }
              f(v);
            },
      min: min,
      max: max,
      divisions: divisions,
      label: label,
      showValueIndicator: label == null ? null : ShowValueIndicator.onDrag,
      semanticFormatterCallback: semanticFormatterCallback,
    );
  }
}

/// An icon button that plays no sound or haptic of its own, for controls that choose their
/// own (sound on and off, play and pause) or sit over a photo or video.
class WpPlainIconButton extends StatelessWidget {
  const WpPlainIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.visualDensity,
  });
  final Widget icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final VisualDensity? visualDensity;

  @override
  Widget build(BuildContext context) => IconButton(
    icon: icon,
    onPressed: onPressed,
    tooltip: tooltip,
    visualDensity: visualDensity,
  );
}

class WpRangeSlider extends StatelessWidget {
  const WpRangeSlider({
    super.key,
    required this.values,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.labels,
    this.onChangeEnd,
  });
  final RangeValues values;
  final ValueChanged<RangeValues>? onChanged;

  /// When the finger lets go: for work too slow to do on every move.
  final ValueChanged<RangeValues>? onChangeEnd;
  final double min;
  final double max;
  final int? divisions;
  final RangeLabels? labels;

  /// As [WpSlider]: the 2024 design, values shown while dragging, a tick per step.
  @override
  Widget build(BuildContext context) {
    final f = onChanged;
    return RangeSlider(
      values: values,
      onChanged: f == null
          ? null
          : (v) {
              if (divisions != null && v != values) {
                WpHaptics.play(WpHaptic.select);
              }
              f(v);
            },
      onChangeEnd: onChangeEnd,
      min: min,
      max: max,
      divisions: divisions,
      labels: labels,
    );
  }
}

/// A text field. Wrapper so screens never use the Material field directly.
class WpTextField extends StatelessWidget {
  const WpTextField({
    super.key,
    this.controller,
    this.decoration,
    this.keyboardType,
    this.textInputAction,
    this.autofocus = false,
    this.onChanged,
    this.onSubmitted,
    this.maxLines = 1,
    this.minLines,
    this.inputFormatters,
    this.obscureText = false,
    this.autofillHints,
    this.enabled = true,
    this.textCapitalization = TextCapitalization.none,
    this.autocorrect = true,
    this.enableSuggestions = true,
    this.style,
    this.focusNode,
    this.maxLength,
  });

  /// Most characters allowed (no counter is shown unless the decoration asks).
  final int? maxLength;
  final TextEditingController? controller;
  final InputDecoration? decoration;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final bool autofocus;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final int? maxLines;
  final int? minLines;
  final List<TextInputFormatter>? inputFormatters;

  /// Hides what is typed (a password). Suggestions and autocorrect are then switched off too.
  final bool obscureText;
  final Iterable<String>? autofillHints;
  final bool enabled;
  final TextCapitalization textCapitalization;
  final bool autocorrect;
  final bool enableSuggestions;
  final TextStyle? style;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => TextField(
    maxLength: maxLength,
    obscureText: obscureText,
    autofillHints: autofillHints,
    enabled: enabled,
    textCapitalization: textCapitalization,
    autocorrect: autocorrect && !obscureText,
    enableSuggestions: enableSuggestions && !obscureText,
    style: style,
    focusNode: focusNode,
    controller: controller,
    decoration: decoration,
    keyboardType: keyboardType,
    textInputAction: textInputAction,
    autofocus: autofocus,
    onChanged: onChanged,
    onSubmitted: onSubmitted,
    maxLines: maxLines,
    minLines: minLines,
    inputFormatters: inputFormatters,
  );
}

/// A tick box with a sentence beside it, for an acknowledgement ("I understand ...").
/// A checkbox on its own (at the end of a row), with the selection tick when it changes.
class WpCheckbox extends StatelessWidget {
  const WpCheckbox({
    super.key,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
  });
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final f = onChanged;
    return Semantics(
      label: semanticLabel,
      child: Checkbox(
        value: value,
        onChanged: f == null
            ? null
            : (v) {
                WpHaptics.play(WpHaptic.select);
                f(v ?? false);
              },
      ),
    );
  }
}

class WpCheckRow extends StatelessWidget {
  const WpCheckRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => CheckboxListTile(
    contentPadding: EdgeInsets.zero,
    controlAffinity: ListTileControlAffinity.leading,
    title: Text(label, style: Theme.of(context).textTheme.bodyMedium),
    value: value,
    onChanged: onChanged == null
        ? null
        : (v) {
            WpHaptics.play(
              (v ?? false) ? WpHaptic.toggleOn : WpHaptic.toggleOff,
            );
            onChanged!(v ?? false);
          },
  );
}

/// A small round progress mark for inside a button while it works.
class WpSpinner extends StatelessWidget {
  const WpSpinner({super.key, this.size = 16});
  final double size;

  @override
  // The Expressive morphing shape (ADR 0014, rule 9), small.
  Widget build(BuildContext context) => WpLoading(size: size);
}

/// Four bars that fill with password length, with a short word beneath.
class WpStrengthMeter extends StatelessWidget {
  const WpStrengthMeter({super.key, required this.level, required this.label});
  final int level;
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      label: 'Password strength: $label',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              for (var i = 0; i < 4; i++) ...[
                if (i > 0) const SizedBox(width: Sp.xs),
                Expanded(
                  child: Container(
                    height: 4,
                    decoration: BoxDecoration(
                      color: i < level ? c.positive : c.contour,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: Sp.xs),
          Text(label, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// A choice menu opened by tapping your own trigger widget (for example a sport selector).
class WpChooser<T> extends StatelessWidget {
  const WpChooser({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    required this.child,
    this.tooltip,
  });
  final List<WpMenuItem<T>> items;
  final T selected;
  final ValueChanged<T> onSelected;
  final Widget child;
  final String? tooltip;

  @override
  Widget build(BuildContext context) => PopupMenuButton<T>(
    tooltip: tooltip,
    initialValue: selected,
    onSelected: onSelected,
    color: context.wp.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(Rad.card),
      side: BorderSide(color: context.wp.contour),
    ),
    itemBuilder: (_) => [
      for (final i in items)
        PopupMenuItem<T>(
          value: i.value,
          child: Row(
            children: [
              if (i.icon != null) ...[Icon(i.icon), const SizedBox(width: 12)],
              Text(i.label),
            ],
          ),
        ),
    ],
    child: child,
  );
}
