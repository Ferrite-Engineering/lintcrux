// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_material/crux_material.dart';

/// One choice of a `RadioGroup<T>`: a [CruxRadio] with its [title] (and an
/// optional [subtitle]) beside it, where Material's `RadioListTile` was.
///
/// A click on the text chooses the value, as it did on the tile. The text
/// is left out of the semantics tree and the radio is named by it instead
/// (the title, then the subtitle), so a screen reader reads one radio button
/// per choice, and the only Tab stop is the radio's.
class LabelledRadio<T> extends StatelessWidget {
  /// Creates a choice for [value].
  const LabelledRadio({
    required this.value,
    required this.title,
    this.subtitle,
    super.key,
  });

  /// The value this choice stands for.
  final T value;

  /// The localized choice text, also the radio's accessible name.
  final String title;

  /// An optional second line under the title, such as a warning.
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final registry = RadioGroup.maybeOf<T>(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: registry == null ? null : () => registry.onChanged(value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CruxRadio<T>(
              value: value,
              semanticLabel: subtitle == null ? title : '$title. $subtitle',
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.bodyMedium),
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
