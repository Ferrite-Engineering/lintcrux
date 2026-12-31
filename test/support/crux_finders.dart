// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_material/crux_material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The [CruxButton] whose label is [label], and whose icon is [icon] when
/// one is given (a dialog's "Delete" and a row's "Delete" can share a label).
///
/// A button with an icon draws its icon and label as one rich-text run, which
/// `find.text` does not match, so tests find the button by its `label`.
Finder findCruxButton(String label, {IconData? icon}) => find.byWidgetPredicate(
  (widget) =>
      widget is CruxButton &&
      widget.label == label &&
      (icon == null || widget.icon == icon),
  description: 'CruxButton "$label"',
);

/// The [CruxChip] whose label is [label].
///
/// A selected chip draws its check mark and label as one rich-text run, which
/// `find.text` does not match, so tests find the chip by its `label`.
Finder findCruxChip(String label) => find.byWidgetPredicate(
  (widget) => widget is CruxChip && widget.label == label,
  description: 'CruxChip "$label"',
);
