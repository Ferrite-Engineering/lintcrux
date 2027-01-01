// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_license/crux_license.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_table/crux_table.dart';
import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/domain/models/violation_table_state.dart';
import 'package:lintcrux/features/bookmarks/widgets/bookmark_leading_cell.dart';
import 'package:lintcrux/features/violations/providers/selected_violation_provider.dart';
import 'package:lintcrux/features/violations/providers/violation_column_layout_provider.dart';
import 'package:lintcrux/features/violations/providers/violation_table_provider.dart';
import 'package:lintcrux/features/violations/widgets/severity_chip.dart';
import 'package:lintcrux/features/violations/widgets/violation_row_focus.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/plugins/violation_context_menu_provider.dart';
import 'package:lintcrux/services/editor/editor_command_provider.dart';
import 'package:lintcrux/services/project/current_project_provider.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:lintcrux/shared/widgets/lintcrux_feature_tier_badge.dart';
import 'package:path/path.dart' as p;

/// One row in the violation table, [kCruxTableRowHeight] tall: the stable
/// row extent the virtualized list is built on.
///
/// The keyboard does what the pointer does. Focus arriving on the row selects
/// the violation, as a click does, so the Details pane follows the arrow
/// keys; Enter opens it in the editor, as a double-click does; Shift+F10 or
/// the Menu key opens the context menu, as a right-click does; Space toggles
/// the check box.
class ViolationTableRow extends ConsumerStatefulWidget {
  /// Creates a [ViolationTableRow].
  const ViolationTableRow({required this.violation, this.focus, super.key});

  /// The violation to render.
  final Violation violation;

  /// The table's roving focus, which keeps the list to one Tab stop and
  /// moves between rows. Null for a row rendered outside a table, which is
  /// then an ordinary Tab stop.
  final ViolationRowFocus? focus;

  @override
  ConsumerState<ViolationTableRow> createState() => _ViolationTableRowState();
}

class _ViolationTableRowState extends ConsumerState<ViolationTableRow> {
  late final FocusNode _node = FocusNode(
    debugLabel: 'Violation row',
    onKeyEvent: _onKeyEvent,
  );

  @override
  void initState() {
    super.initState();
    _node.addListener(_onFocusChange);
    widget.focus?.attach(widget.violation, _node);
  }

  @override
  void didUpdateWidget(ViolationTableRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focus != widget.focus ||
        oldWidget.violation != widget.violation) {
      oldWidget.focus?.detach(oldWidget.violation, _node);
      widget.focus?.attach(widget.violation, _node);
    }
  }

  @override
  void dispose() {
    widget.focus?.detach(widget.violation, _node);
    _node
      ..removeListener(_onFocusChange)
      ..dispose();
    super.dispose();
  }

  /// Whether the row held primary focus when its node last notified.
  bool _hadPrimaryFocus = false;

  void _onFocusChange() {
    // A node also notifies when one of its properties changes — including
    // the Tab stop moving off it while it is still focused, as an arrow key
    // does — so only the arrival of focus counts.
    final hasPrimaryFocus = _node.hasPrimaryFocus;
    if (hasPrimaryFocus == _hadPrimaryFocus) return;
    _hadPrimaryFocus = hasPrimaryFocus;
    if (!hasPrimaryFocus) return;
    // Deferred: focus listeners run while the focus manager is still
    // iterating its dirty nodes, and moving the Tab stop changes
    // `skipTraversal`, which marks nodes dirty and throws there.
    scheduleMicrotask(() {
      if (!mounted || !_node.hasPrimaryFocus) return;
      widget.focus?.moveTabStopTo(widget.violation);
      ref.read(selectedViolationProvider.notifier).select(widget.violation);
    });
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      final keyboard = HardwareKeyboard.instance;
      final modified =
          keyboard.isControlPressed ||
          keyboard.isMetaPressed ||
          keyboard.isAltPressed;
      final key = event.logicalKey;
      if (!modified &&
          !keyboard.isShiftPressed &&
          (key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter)) {
        unawaited(_openInEditor());
        return KeyEventResult.handled;
      }
      if (!modified && isCruxContextMenuKey(event)) {
        _showContextMenuFromKeyboard();
        return KeyEventResult.handled;
      }
    }
    return widget.focus?.handleKey(event) ?? KeyEventResult.ignored;
  }

  /// Selects the violation and opens it in the editor — the double-click
  /// and Enter action — reporting a launch failure the way the Details
  /// pane's Open in editor button does. A path an imported report wrote
  /// relative to its base opens the file the source preview shows.
  Future<void> _openInEditor() async {
    final l10n = L10N.of(context);
    ref.read(selectedViolationProvider.notifier).select(widget.violation);
    // A finding with no source file has nothing to open.
    if (widget.violation.location.file.isEmpty) return;
    final result = await openFindingInEditor(
      ref,
      widget.violation,
      widget.violation.location,
    );
    if (!mounted || result.success) return;
    showCruxErrorSnack(context, l10n.editorLaunchFailed('${result.command}'));
  }

  void _showContextMenuFromKeyboard() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    unawaited(
      _showContextMenu(box.localToGlobal(Offset(40, box.size.height))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final violation = widget.violation;
    final l10n = L10N.of(context);
    final id = ViolationTableState.idOf(violation);
    final selected = ref.watch(
      violationTableStateProvider.select(
        (s) => s.selectedRuleIds.contains(id),
      ),
    );
    final isInspected = ref.watch(
      selectedViolationProvider.select((v) => v == violation),
    );
    final notifier = ref.read(violationTableStateProvider.notifier);
    final selectionNotifier = ref.read(selectedViolationProvider.notifier);
    final leadingCells = watchViolationLeadingCells(ref);
    final layout = ref.watch(violationColumnLayoutProvider);
    final projectRoot = ref.watch(
      currentProjectProvider.select((p) => p?.rootPath),
    );
    final scheme = Theme.of(context).colorScheme;
    // ONE announcement per row, not five.
    //
    // The cells are five separate `Text` widgets, which a screen reader reads
    // as five disconnected fragments with no column context — "verible",
    // "line-length", "top.sv", "42", "Line too long". Each is technically
    // labelled and the row is unusable. So the cells are excluded from
    // semantics and the row is read as this sentence instead.
    //
    // The sentence is the name of the row's check box, because the check box
    // is the row's one keyboard focus stop: a label anywhere else left Tab
    // landing on a bare "check box not checked" while the sentence sat on a
    // node focus never reaches. Severity resolves through `severityLabel`
    // rather than `.name` so the reader hears "Warning", not "warning"
    // spelled from an enum.
    //
    // A finding with no source file (a layout check from an imported
    // implementation-flow report) is read without a file and a line: the
    // reader's placeholder line 1 is not a place in any file.
    final hasFile = violation.location.file.isNotEmpty;
    final rowSentence = hasFile
        ? l10n.accessibilityViolationRow(
            severityLabel(l10n, violation.severity),
            violation.ruleId,
            violation.location.file,
            violation.location.line,
            violation.message,
          )
        : l10n.accessibilityViolationRowNoLocation(
            severityLabel(l10n, violation.severity),
            violation.ruleId,
            violation.message,
          );
    // A finding several engines reported reads as one row; the sentence
    // names the other engines, as the Engine cell shows them.
    final others = alsoReportedBy(violation);
    final spoken = others.isEmpty
        ? rowSentence
        : l10n.accessibilityViolationRowAlsoReportedBy(
            rowSentence,
            others.join(', '),
          );
    final row = SizedBox(
      height: kCruxTableRowHeight,
      child: DecoratedBox(
        key: const ValueKey('violationRowBackground'),
        decoration: violationRowDecoration(
          scheme,
          highContrast: MediaQuery.highContrastOf(context),
          inspected: isInspected,
          checked: selected,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 32,
              child: CruxCheckbox(
                key: ValueKey('violationRowCheckbox-$id'),
                focusNode: _node,
                value: selected,
                semanticLabel: spoken,
                onChanged: (_) => notifier.toggleSelection(id),
              ),
            ),
            if (leadingCells.isNotEmpty)
              _LeadingCells(
                focus: widget.focus,
                violation: violation,
                children: [
                  for (final cell in leadingCells)
                    SizedBox(
                      width: cell.width,
                      child: Builder(
                        builder: (ctx) => cell.bodyBuilder(ctx, ref, violation),
                      ),
                    ),
                ],
              ),
            Expanded(
              // Shared "long-press = right-click" wrapper (crux_ide_layout).
              // isTouchLayout is false: LintCrux ships only desktop and a
              // desktop-class read-only web viewer and has no touch device
              // class, so long-press is auto-enabled only on genuine
              // iOS/Android hosts (which LintCrux does not target) — desktop
              // and web get right-click without the 500 ms long-press delay.
              //
              // Excluded from semantics as a whole: the check box already
              // speaks the row, and the only semantics action this gesture
              // area could contribute is the long-press menu on touch hosts,
              // which would otherwise surface as a second, nameless node.
              child: ExcludeSemantics(
                child: PlatformContextMenu(
                  onContextMenu: (position) =>
                      unawaited(_showContextMenu(position)),
                  // Select on primary-button pointer-down rather than through
                  // `GestureDetector.onTap`. `onTap` only fires once the tap
                  // recognizer WINS the gesture arena, and the `onDoubleTap`
                  // handler below keeps that arena open for the whole
                  // `kDoubleTapTimeout` (~300 ms). The observable result was
                  // the "left-click doesn't select" beta bug: a single click
                  // looked dead for a third of a second, and any second click
                  // inside that window was consumed as a double-tap — which
                  // opens the editor and never selects — so a normal
                  // click-a-row → see-source flow never produced a highlight,
                  // a rule-details pane or a source preview. Selecting on
                  // pointer-down is also what VS Code / IntelliJ do, and it
                  // makes double-click select AND open.
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: (event) {
                      if (event.buttons == kPrimaryButton) {
                        selectionNotifier.select(violation);
                        // A later Tab into the list returns to the row the
                        // user clicked.
                        widget.focus?.moveTabStopTo(violation);
                        // And the arrow keys work at once, as in VS Code or
                        // Finder: a click that selected a row but left focus
                        // where it was made Down do nothing until the user
                        // had tabbed into the list.
                        _node.requestFocus();
                      }
                    },
                    // Inner detector must NOT be opaque: opaque hit-testing
                    // claims long-press and would shadow the wrapper's context
                    // menu on touch hosts (the suite gesture-bubbling rule).
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onDoubleTap: () {
                        if (!hasFile) return;
                        unawaited(_openInEditor());
                      },
                      // The visual cells stay exactly as they are: excluding
                      // them changes what is announced, not what is drawn.
                      // Widths follow the header's, from the shared layout.
                      // Every text cell (`CruxTableCell`) carries its full
                      // value as a hover tooltip, so a truncated rule ID or
                      // path is still readable.
                      child: Row(
                        children: [
                          Expanded(
                            flex: layout.flexOf(ViolationTableColumn.severity),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: kCruxTableCellPadding,
                              ),
                              child: SeverityIcon(
                                severity: violation.severity,
                              ),
                            ),
                          ),
                          CruxTableCell(
                            // Every engine that reported it, the kept one
                            // first: `cdc, checkrtl`.
                            text: reportingEngines(violation).join(', '),
                            flex: layout.flexOf(ViolationTableColumn.engine),
                          ),
                          CruxTableCell(
                            text: violation.ruleId,
                            flex: layout.flexOf(ViolationTableColumn.rule),
                          ),
                          CruxTableCell(
                            text: hasFile
                                ? displayPath(
                                    violation.location.file,
                                    projectRoot,
                                  )
                                : l10n.violationNoSourceLocation,
                            flex: layout.flexOf(ViolationTableColumn.file),
                            tooltip: hasFile
                                ? violation.location.file
                                : l10n.violationNoSourceLocation,
                          ),
                          CruxTableCell(
                            text: hasFile ? '${violation.location.line}' : '',
                            flex: layout.flexOf(ViolationTableColumn.line),
                          ),
                          CruxTableCell(
                            text: violation.message,
                            flex: layout.flexOf(ViolationTableColumn.message),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    // The keyboard focus highlight: a ring around the whole row, not only the
    // check box's small focus overlay, so a sighted keyboard user can see
    // which row the arrow keys are on.
    return ListenableBuilder(
      listenable: _node,
      builder: (context, child) => DecoratedBox(
        key: const ValueKey('violationRowFocusRing'),
        position: DecorationPosition.foreground,
        decoration: _node.hasFocus
            ? BoxDecoration(border: Border.all(color: scheme.primary, width: 2))
            : const BoxDecoration(),
        child: child,
      ),
      child: row,
    );
  }

  Future<void> _showContextMenu(Offset position) async {
    final violation = widget.violation;
    final entries = ref.read(violationContextMenuEntriesProvider);
    if (entries.isEmpty) return;
    // The menu shows on the root navigator, so [position] (a global position)
    // is converted against the root overlay. Each file tab has a navigator of
    // its own whose overlay starts below the toolbar and tab bar, and the menu
    // would open that far below the pointer.
    final overlay = Overlay.of(
      context,
      rootOverlay: true,
    ).context.findRenderObject();
    if (overlay is! RenderBox) return;
    final local = overlay.globalToLocal(position);
    // Select the row so the menu acts on the right-clicked violation,
    // not whatever was previously focused. Mirrors VS Code / IntelliJ.
    ref.read(selectedViolationProvider.notifier).select(violation);
    final selected = await showMenu<String>(
      context: context,
      useRootNavigator: true,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(local.dx, local.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: [
        for (final entry in entries)
          PopupMenuItem<String>(
            value: entry.id,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Expanded(child: Text(entry.labelBuilder(context))),
                if (entry.requiredTier != LicenseTier.openCore) ...[
                  const SizedBox(width: 8),
                  LintCruxFeatureTierBadge(requiredTier: entry.requiredTier),
                ],
              ],
            ),
          ),
      ],
    );
    if (selected == null) return;
    final entry = entries.firstWhere(
      (e) => e.id == selected,
      orElse: () => entries.first,
    );
    if (!mounted) return;
    await Future.sync(() => entry.onActivate(context, ref, violation));
  }
}

/// The leading cells beside the check box, in the Tab order only while their
/// row holds the table's Tab stop. Without this, a per-row control there (the
/// bookmark toggle) put one Tab stop per violation
/// back into a list that is meant to be one.
class _LeadingCells extends StatelessWidget {
  const _LeadingCells({
    required this.focus,
    required this.violation,
    required this.children,
  });

  final ViolationRowFocus? focus;
  final Violation violation;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final focus = this.focus;
    final cells = Row(mainAxisSize: MainAxisSize.min, children: children);
    if (focus == null) return cells;
    return ListenableBuilder(
      listenable: focus,
      builder: (context, child) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        descendantsAreTraversable: focus.isTabStop(violation),
        child: child!,
      ),
      child: cells,
    );
  }
}

/// The background of a violation row that is [inspected] (the Details pane
/// shows it) or [checked] (its check box is ticked), under [scheme].
///
/// The standard theme fills the inspected row with the primary container and
/// a checked row with the secondary container, under the cells' text, which
/// is the surface's (`onSurface`). Under [highContrast] those containers run
/// the other way from that text (light on dark, dark on light) and it falls
/// to about 2:1, so the row keeps the surface: the inspected row gets a 2 px
/// ring in the text colour, and a checked row's check box marks it.
BoxDecoration violationRowDecoration(
  ColorScheme scheme, {
  required bool highContrast,
  required bool inspected,
  required bool checked,
}) {
  final divider = Border(
    bottom: BorderSide(color: scheme.outlineVariant.withAlpha(96)),
  );
  if (highContrast) {
    return BoxDecoration(
      border: inspected
          ? Border.all(color: scheme.onSurface, width: 2)
          : divider,
    );
  }
  return BoxDecoration(
    color: inspected
        ? scheme.primaryContainer
        : (checked ? scheme.secondaryContainer : null),
    border: divider,
  );
}

/// [file] relative to [projectRoot] when it lies inside it, else [file]
/// unchanged. The File column shows this, and so does the inspector's
/// Related locations list; the tooltip carries the full path in both.
String displayPath(String file, String? projectRoot) {
  if (projectRoot == null || projectRoot.isEmpty) return file;
  return p.isWithin(projectRoot, file)
      ? p.relative(file, from: projectRoot)
      : file;
}
