// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:crux_settings/crux_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lintcrux/domain/models/panel_layout_state.dart';
import 'package:lintcrux/services/persistence/panel_layout_settings_provider.dart';

/// How long the layout must sit unchanged before it is written.
///
/// A splitter drag calls `setRuleBrowserWidth` / `setRunLogHeight` on every
/// frame; one write at the end of the drag, not one per frame.
const Duration kPanelLayoutPersistDebounce = Duration(milliseconds: 400);

/// Manages panel visibility and size state for the viewer screen.
///
/// External callers (toolbar buttons, menu items, keyboard shortcut
/// handlers, and the command palette) use the toggle / set methods to
/// drive the panel layout. The viewer screen bidirectionally syncs the
/// underlying `panes.IdeController`:
///
/// - drag-to-resize fires the `setRuleBrowserWidth` / `setRunLogHeight`
///   side mutators via `IdeLayout.onPaneStateChanged` and
///   `IdeLayout.onSizeChanged`.
/// - programmatic toggles applied to `IdeController` via `ref.listen`.
///
/// **Persistence.** Initial state is [launchPanelLayoutProvider], which
/// `bootstrap` fills from the previous launch; a `ProviderScope` without that
/// override (widget tests, the web viewer) starts at the model defaults. A
/// change to the three visibility flags or the three sizes is written through
/// [panelLayoutSettingsServiceProvider] [kPanelLayoutPersistDebounce] after
/// the last change, and once more when the container is disposed.
/// [PanelLayoutState.crossProbeVisible] is session-only and never written.
///
/// **Scope.** Root-scoped: one layout shared by every tab, so that one layout
/// is the one saved. (The provider is not re-bound in
/// `lintcruxTabOverridesFactory`.)
final NotifierProvider<PanelLayoutNotifier, PanelLayoutState>
panelLayoutProvider = NotifierProvider<PanelLayoutNotifier, PanelLayoutState>(
  PanelLayoutNotifier.new,
);

/// Notifier backing [panelLayoutProvider].
class PanelLayoutNotifier extends Notifier<PanelLayoutState> {
  Timer? _debounce;
  PanelLayoutState? _unsaved;
  late PanelLayoutState _lastWritten;
  late SettingsService<PanelLayoutState> _service;

  @override
  PanelLayoutState build() {
    final launched = ref.read(launchPanelLayoutProvider);
    _lastWritten = _persisted(launched);
    // Captured here: `ref` cannot be read from `onDispose`.
    _service = ref.read(panelLayoutSettingsServiceProvider);
    ref.onDispose(_flush);
    listenSelf((_, next) => _schedule(next));
    return launched;
  }

  /// The part of [layout] that is stored.
  static PanelLayoutState _persisted(PanelLayoutState layout) =>
      layout.copyWith(crossProbeVisible: false);

  void _schedule(PanelLayoutState next) {
    final persisted = _persisted(next);
    if (persisted == _lastWritten) {
      _debounce?.cancel();
      _debounce = null;
      _unsaved = null;
      return;
    }
    _unsaved = persisted;
    _debounce?.cancel();
    _debounce = Timer(kPanelLayoutPersistDebounce, _flush);
  }

  void _flush() {
    _debounce?.cancel();
    _debounce = null;
    final pending = _unsaved;
    if (pending == null) return;
    _unsaved = null;
    _lastWritten = pending;
    unawaited(_write(pending));
  }

  Future<void> _write(PanelLayoutState layout) async {
    try {
      await _service.save(layout);
    } on Object {
      // No preferences backend. The in-memory layout already changed, so the
      // panes still resize for the running session; a layout is never worth
      // an error.
    }
  }

  /// Toggles the visibility of the left rule-browser pane.
  void toggleRuleBrowser() =>
      state = state.copyWith(ruleBrowserVisible: !state.ruleBrowserVisible);

  /// Toggles the visibility of the right violation-details pane.
  void toggleViolationDetails() => state = state.copyWith(
    violationDetailsVisible: !state.violationDetailsVisible,
  );

  /// Toggles the visibility of the bottom run-log pane.
  void toggleRunLog() =>
      state = state.copyWith(runLogVisible: !state.runLogVisible);

  /// Sets the rule-browser visibility explicitly. Used by the
  /// `IdeController`→state sync to mirror user drag-to-collapse actions.
  void setRuleBrowserVisible({required bool visible}) =>
      state = state.copyWith(ruleBrowserVisible: visible);

  /// Sets the violation-details visibility explicitly.
  void setViolationDetailsVisible({required bool visible}) =>
      state = state.copyWith(violationDetailsVisible: visible);

  /// Sets the run-log visibility explicitly.
  void setRunLogVisible({required bool visible}) =>
      state = state.copyWith(runLogVisible: visible);

  /// Toggles the docked cross-probe side-panel. Driven by the ⌘/Ctrl+Shift+X
  /// cross-probe action and the toolbar toggle button.
  void toggleCrossProbe() =>
      state = state.copyWith(crossProbeVisible: !state.crossProbeVisible);

  /// Sets the cross-probe side-panel visibility explicitly. Used by the
  /// shared panel's close chevron (`onClose`) and its `onOpenPanel` command.
  void setCrossProbeVisible({required bool visible}) =>
      state = state.copyWith(crossProbeVisible: visible);

  /// Sets the rule-browser pane width (logical pixels). Driven by the
  /// `IdeController`'s drag-resize callback; the resulting layout is
  /// persisted once the drag settles.
  void setRuleBrowserWidth(double width) =>
      state = state.copyWith(ruleBrowserWidth: width);

  /// Sets the violation-details pane width (logical pixels).
  void setViolationDetailsWidth(double width) =>
      state = state.copyWith(violationDetailsWidth: width);

  /// Sets the run-log pane height (logical pixels).
  void setRunLogHeight(double height) =>
      state = state.copyWith(runLogHeight: height);

  /// Replaces the whole state. Kept as a method rather than a setter so the
  /// standard notifier call pattern `ref.read(...).replace(next)` reads
  /// cleanly at every call site; the no-op identity guard short-circuits a
  /// redundant rebuild when the new state equals the current one.
  void replace(PanelLayoutState next) {
    if (state == next) return;
    state = next;
  }
}
