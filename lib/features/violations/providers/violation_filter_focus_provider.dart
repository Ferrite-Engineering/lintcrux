// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Per-tab [FocusNode] for the rule-substring filter text field in the
/// violation table's filter chip strip.
///
/// Owned by Riverpod so code outside the widget tree can request focus into a
/// tab's filter field. Bound per tab in `lintcruxTabOverridesFactory`: each
/// tab container constructs its own FocusNode, so focus state never leaks
/// across tabs, and with two panes split each pane's field keeps its own node
/// (a single node shared by two fields attaches to the last one built, and Tab
/// never reaches the other).
///
/// The FocusNode is disposed when the per-tab provider container is
/// torn down (tab close).
final Provider<FocusNode> violationFilterRuleFocusProvider =
    Provider<FocusNode>(buildViolationFilterRuleFocus);

/// The body of [violationFilterRuleFocusProvider], shared with its per-tab
/// override so the two can never build different nodes.
FocusNode buildViolationFilterRuleFocus(Ref ref) {
  final node = FocusNode(debugLabel: 'violationFilterRuleField');
  ref.onDispose(node.dispose);
  return node;
}
