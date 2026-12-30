// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/app.dart';
import 'package:lintcrux/domain/models/panel_layout_state.dart';
import 'package:lintcrux/features/viewer/providers/panel_layout_provider.dart';

void main() {
  test('the web scope seeds the panel layout read from browser storage', () {
    const stored = PanelLayoutState(
      ruleBrowserVisible: false,
      ruleBrowserWidth: 333,
      runLogHeight: 145,
    );
    final container = ProviderContainer(
      overrides: lintcruxWebScopeOverrides(panelLayout: stored),
    );
    addTearDown(container.dispose);

    expect(container.read(panelLayoutProvider), stored);
  });
}
