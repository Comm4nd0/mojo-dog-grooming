import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../constants/app_colors.dart';
import '../models/models.dart';
import '../services/api_client.dart';

/// Keeps a page's content readable on a big screen.
///
/// Every screen here was laid out for a phone, and the app ships to iPad too
/// (`TARGETED_DEVICE_FAMILY = "1,2"`, all orientations). A form field or a
/// list row stretched across 1,300 logical pixels is not more usable, it is a
/// line of text you turn your head to read — so on anything wider than
/// [maxWidth] the content is top-centred at [maxWidth] and the rest is
/// margin.
///
/// On a phone this returns the child **unchanged** — no extra layout, no
/// shifted pixels — which is what keeps every existing screen and golden test
/// byte-identical below the threshold.
///
/// Deliberately not used by the diary (`calendar_screen.dart`): a time axis
/// is the one screen that gets *better* with width, and week view exists for
/// exactly that. The document viewer and the fullscreen photo keep the full
/// width for the same reason.
class PageBody extends StatelessWidget {
  const PageBody({super.key, required this.child, this.maxWidth = 720});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    // Padding, deliberately not Align + ConstrainedBox. `Align` without a
    // heightFactor expands to its incoming constraints — the same trap that
    // once let the dog profile's book bar grow to the whole screen height and
    // squeeze the body to zero (see `_bookBar`). Scaffold measures
    // bottomNavigationBar against the full screen height, and this widget
    // wraps bars as well as bodies, so it must add width margins and change
    // nothing else. Padding passes height straight through.
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      if (!width.isFinite || width <= maxWidth) return child;
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: (width - maxWidth) / 2),
        child: child,
      );
    });
  }
}

/// The Mojo & Co logo, in the colourway that reads on the current theme.
///
/// From the designer's pack, not drawn here: dark green on a light surface,
/// the pale green colourway on a dark one — the same swap as the `accent`
/// role, and for the same reason: the dark green sits at roughly 3.5:1 on
/// #121212, and the pale version exists precisely for dark grounds.
class BrandLogo extends StatelessWidget {
  const BrandLogo({super.key, this.height = 120});

  final double height;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Image.asset(
      dark ? 'assets/logo_light_green.png' : 'assets/logo_dark_green.png',
      height: height,
      fit: BoxFit.contain,
      semanticLabel: 'Mojo & Co',
    );
  }
}

/// Temperament badge. Staff-only — [temperament] is null for client logins,
/// in which case this renders nothing at all.
class TemperamentChip extends StatelessWidget {
  const TemperamentChip({super.key, required this.temperament, this.label, this.compact = false});

  final String? temperament;
  final String? label;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (temperament == null) return const SizedBox.shrink();
    final color = context.temperamentColour(temperament);
    final text = temperament!.isEmpty
        ? 'Not assessed'
        : label ?? _defaultLabel(temperament!);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 8, vertical: compact ? 2 : 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: compact ? 10.5 : 11.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
        ),
      ),
    );
  }

  /// Wording of last resort, for a caller with no [label] to hand.
  ///
  /// Jess renames the grades in Settings, so the server's
  /// `temperament_display` is the real answer and every screen that has one
  /// passes it in. These are the seed names, used only when there is nothing
  /// better.
  ///
  /// **The fallback returns the code itself, not "Easy".** It used to be
  /// `_ => 'Easy'`, so a build that had not heard of a grade — an older phone
  /// against a newer server — would quietly label a bitey dog as easy. An
  /// unfamiliar code shown raw is odd-looking; the same code shown as "Easy"
  /// gets someone bitten.
  static String _defaultLabel(String temperament) => switch (temperament) {
        'EASY' => 'Easy',
        'WRIGGLY' => 'Wriggly',
        'FIDGETY' => 'Fidgety',
        'BITEY' => 'Bitey',
        'FEISTY' => 'Feisty',
        _ => temperament,
      };
}

/// Small pale-green flag, e.g. "Chatty" on an owner.
class InfoTag extends StatelessWidget {
  const InfoTag({super.key, required this.label, this.icon, this.color});

  final String label;
  final IconData? icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? context.mojo.accent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.10),
        border: Border.all(color: tint.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: tint),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              color: tint, fontSize: 11.5, fontWeight: FontWeight.w700, letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );
  }
}

/// Section heading in the brand display face.
class SectionHeader extends StatelessWidget {
  const SectionHeader({super.key, required this.title, this.action});

  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 8, 8),
      child: Row(
        children: [
          Expanded(child: Text(title, style: Theme.of(context).textTheme.headlineSmall)),
          ?action,
        ],
      ),
    );
  }
}

/// A [TextFormField] that selects its contents when you tap into it.
///
/// Jess asked for "type to reset across the board — click on then not have to
/// delete text to enter details". Every form here is mostly *editing* existing
/// details rather than filling in blanks, and Flutter's default puts the caret
/// where you tapped, so correcting a phone number meant holding backspace.
///
/// The selection is set once per focus gain, not on every rebuild: doing it in
/// `build` would fight the user the moment they tried to place the caret
/// deliberately. Tapping a second time inside an already-focused field behaves
/// normally, which is the escape hatch for editing one character.
///
/// Owns its [FocusNode] unless given one, so migrating a field is renaming the
/// widget and nothing else.
class MojoTextField extends StatefulWidget {
  const MojoTextField({
    super.key,
    required this.controller,
    this.decoration,
    this.focusNode,
    this.keyboardType,
    this.textCapitalization = TextCapitalization.none,
    this.textInputAction,
    this.maxLines = 1,
    this.minLines,
    this.enabled = true,
    this.autofocus = false,
    this.validator,
    this.onChanged,
    this.onFieldSubmitted,
    this.selectOnFocus,
  });

  final TextEditingController controller;
  final InputDecoration? decoration;
  final FocusNode? focusNode;
  final TextInputType? keyboardType;
  final TextCapitalization textCapitalization;
  final TextInputAction? textInputAction;
  final int? maxLines;
  final int? minLines;
  final bool enabled;
  final bool autofocus;
  final String? Function(String?)? validator;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onFieldSubmitted;

  /// Defaults to on for single-line fields only.
  ///
  /// A phone number or a price is a value you replace; a notes box is one you
  /// add to, and selecting several paragraphs on focus would put the lot one
  /// keystroke from being wiped. Pass it explicitly to override either way.
  final bool? selectOnFocus;

  @override
  State<MojoTextField> createState() => _MojoTextFieldState();
}

class _MojoTextFieldState extends State<MojoTextField> {
  FocusNode? _owned;
  FocusNode get _focus => widget.focusNode ?? (_owned ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChanged);
    _owned?.dispose();
    super.dispose();
  }

  bool get _selectOnFocus => widget.selectOnFocus ?? widget.maxLines == 1;

  void _onFocusChanged() {
    if (!_selectOnFocus || !_focus.hasFocus) return;
    final text = widget.controller.text;
    if (text.isEmpty) return;
    widget.controller.selection =
        TextSelection(baseOffset: 0, extentOffset: text.length);
  }

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: widget.controller,
      focusNode: _focus,
      decoration: widget.decoration,
      keyboardType: widget.keyboardType,
      textCapitalization: widget.textCapitalization,
      textInputAction: widget.textInputAction,
      maxLines: widget.maxLines,
      minLines: widget.minLines,
      enabled: widget.enabled,
      autofocus: widget.autofocus,
      validator: widget.validator,
      onChanged: widget.onChanged,
      onFieldSubmitted: widget.onFieldSubmitted,
    );
  }
}

/// Label/value row used throughout the profiles. Hides itself when empty.
class DetailRow extends StatelessWidget {
  const DetailRow({super.key, required this.label, required this.value, this.hideWhenEmpty = true});

  final String label;
  final String? value;
  final bool hideWhenEmpty;

  @override
  Widget build(BuildContext context) {
    final text = value?.trim() ?? '';
    if (text.isEmpty && hideWhenEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 108,
            child: Text(label, style: Theme.of(context).textTheme.bodySmall),
          ),
          Expanded(
            child: Text(
              text.isEmpty ? '—' : text,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}

/// Placeholder for an empty list, with an optional call to action.
/// A dog photo or profile image, cached on disk.
///
/// `cached_network_image` has been in pubspec.yaml the whole time and was never
/// imported by anything — every image site used a bare `Image.network`, which
/// keeps nothing between builds. Scrolling the Doguments list re-fetched every
/// thumbnail over the salon's wifi each time the screen was opened.
///
/// These are safe to cache and safe to fetch without the auth header: dog
/// photos live under `MEDIA_URL` and are served by Caddy directly. **Scanned
/// paperwork is not** — that goes through the gated download view and
/// `ApiClient.getBytes`, and must never be pointed at this.
class MojoNetworkImage extends StatelessWidget {
  const MojoNetworkImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.errorWidget,
  });

  final String url;
  final BoxFit fit;
  final double? width;
  final double? height;
  final Widget? errorWidget;

  @override
  Widget build(BuildContext context) {
    return CachedNetworkImage(
      imageUrl: url,
      fit: fit,
      width: width,
      height: height,
      // A quiet tinted block rather than a spinner: these are thumbnails in a
      // grid, and a dozen spinners reads as an error state.
      placeholder: (context, _) => Container(color: context.mojo.tint),
      errorWidget: (context, _, _) =>
          errorWidget ??
          Container(
            color: context.mojo.tint,
            child: Icon(Icons.broken_image_outlined, color: context.mojo.onTint),
          ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: context.mojo.muted.withValues(alpha: 0.5)),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            if (message != null) ...[
              const SizedBox(height: 8),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    );
  }
}

/// Error state with a retry, phrased for the failure that actually happened.
class ErrorRetry extends StatelessWidget {
  const ErrorRetry({super.key, required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final offline = error is NoConnectionException;
    return EmptyState(
      icon: offline ? Icons.wifi_off : Icons.error_outline,
      title: offline ? 'No connection' : 'Something went wrong',
      message: error.toString(),
      action: OutlinedButton(onPressed: onRetry, child: const Text('TRY AGAIN')),
    );
  }
}

/// Confirm dialog for the advisory booking warnings.
///
/// The affirmative action is always available — these warnings inform the
/// decision, they never take it away.
Future<bool> showWarningsDialog(
  BuildContext context,
  BookingCheck check, {
  String title = 'Before you book',
  String confirmLabel = 'BOOK ANYWAY',
  String cancelLabel = 'GO BACK',
}) async {
  if (!check.hasWarnings) return true;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final warning in check.warnings)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.warning_amber_rounded, size: 20, color: AppColors.warning),
                  const SizedBox(width: 10),
                  Expanded(child: Text(warning.message)),
                ],
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(cancelLabel),
        ),
        // Never disabled, under any condition. Every rule in scheduling.py
        // warns and none of them refuse, and this button is where that
        // promise is kept.
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// A snackbar with a way back.
///
/// Used after a booking is dragged to a new time: a finger slips, and without
/// this the only way back is remembering what the old time was.
void showSnackWithUndo(
  BuildContext context,
  String message, {
  required VoidCallback onUndo,
}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(label: 'UNDO', onPressed: onUndo),
      ),
    );
}

/// Monday to Sunday, one letter each. Shared by the day strip and the week
/// header so they cannot drift apart.
String weekdayInitial(int weekday) =>
    const ['M', 'T', 'W', 'T', 'F', 'S', 'S'][weekday - 1];

/// Runs a save that has no form of its own to stay on, and says so if it
/// failed. True when it went through.
///
/// A switch or a one-box prompt that failed used to say nothing at all: the
/// figure went back to what it was and looked as if it had never been typed.
Future<bool> trySave(BuildContext context, Future<void> Function() save) async {
  try {
    await save();
    return true;
  } catch (error) {
    if (context.mounted) showSnack(context, 'Not saved. $error', isError: true);
    return false;
  }
}

/// Asks before a form with something typed in it is thrown away.
///
/// [listenable] is the form's text controllers; anything else on the form
/// changes through `setState`, which rebuilds this too. While nothing has
/// changed the route can be left as usual, swipe-back included, so opening a
/// record to look at it never costs a question.
///
/// Saving is not leaving: `Navigator.pop` goes straight through.
class UnsavedChangesGuard extends StatelessWidget {
  const UnsavedChangesGuard({
    super.key,
    required this.listenable,
    required this.isDirty,
    required this.child,
  });

  final Listenable listenable;
  final bool Function() isDirty;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: listenable,
        builder: (context, child) => PopScope<Object?>(
          canPop: !isDirty(),
          onPopInvokedWithResult: (didPop, result) async {
            if (didPop) return;
            final leave = await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('Leave without saving?'),
                content: const Text('What you have changed here will be lost.'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('KEEP EDITING'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context, true),
                    style: TextButton.styleFrom(foregroundColor: AppColors.error),
                    child: const Text('LEAVE'),
                  ),
                ],
              ),
            );
            if (leave == true && context.mounted) Navigator.of(context).pop(result);
          },
          child: child!,
        ),
        child: child,
      );
}

void showSnack(BuildContext context, String message, {bool isError = false}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      // Only the error colour is forced. The ordinary background comes from
      // snackBarTheme, which picks a shade that separates from the scaffold in
      // whichever theme is in force — passing ink here unconditionally made the
      // bar all but invisible in dark mode.
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? AppColors.error : null,
      ),
    );
}

/// Ask for a single line of text. Returns null if the dialog was cancelled,
/// otherwise the trimmed text (which may be empty).
///
/// The controller belongs to the dialog's own State rather than the caller.
/// `await showDialog(...)` completes the moment `Navigator.pop` runs, while
/// the route is still animating out and the field is still on screen, so a
/// caller that disposes its controller on the next line kills it underneath a
/// live TextField: "A TextEditingController was used after being disposed."
Future<String?> promptForText(
  BuildContext context, {
  required String title,
  String? message,
  String initialValue = '',
  String? labelText,
  String? hintText,
  String? helperText,
  String? suffixText,
  TextInputType? keyboardType,
  TextCapitalization textCapitalization = TextCapitalization.sentences,
  String confirmLabel = 'SAVE',
  int maxLines = 1,
}) {
  return showDialog<String>(
    context: context,
    builder: (context) => _TextPromptDialog(
      title: title,
      message: message,
      initialValue: initialValue,
      labelText: labelText,
      hintText: hintText,
      helperText: helperText,
      suffixText: suffixText,
      keyboardType: keyboardType,
      textCapitalization: textCapitalization,
      confirmLabel: confirmLabel,
      maxLines: maxLines,
    ),
  );
}

class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    required this.title,
    required this.message,
    required this.initialValue,
    required this.labelText,
    required this.hintText,
    required this.helperText,
    required this.suffixText,
    required this.keyboardType,
    required this.textCapitalization,
    required this.confirmLabel,
    this.maxLines = 1,
  });

  final String title;
  final String? message;
  final String initialValue;
  final String? labelText;
  final String? hintText;
  final String? helperText;
  final String? suffixText;
  final TextInputType? keyboardType;
  final TextCapitalization textCapitalization;
  final String confirmLabel;
  final int maxLines;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialValue);

  @override
  void initState() {
    super.initState();
    // The field autofocuses with the caret at the end, so editing a phase's
    // minutes meant backspacing over the existing number first. Pre-selecting
    // it means typing replaces — same as [MojoTextField].
    _controller.selection =
        TextSelection(baseOffset: 0, extentOffset: _controller.text.length);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _controller.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.message != null) ...[
            Text(widget.message!),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: widget.keyboardType,
            textCapitalization: widget.textCapitalization,
            maxLines: widget.maxLines,
            minLines: 1,
            decoration: InputDecoration(
              labelText: widget.labelText,
              hintText: widget.hintText,
              helperText: widget.helperText,
              suffixText: widget.suffixText,
            ),
            // Multi-line text takes Return as a new line, not as SAVE.
            onSubmitted: widget.maxLines == 1 ? (_) => _submit() : null,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('CANCEL'),
        ),
        ElevatedButton(onPressed: _submit, child: Text(widget.confirmLabel)),
      ],
    );
  }
}
