// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The folder the user chose for the source preview to resolve relative
/// paths against, or `null` when none was chosen.
///
/// Offered by the desktop preview when an imported report's file is neither
/// where the report says (`uriBaseId` and `originalUriBaseIds`) nor beside
/// the report. Root-scoped, so the choice holds for every finding of the
/// report; a new import clears it.
final NotifierProvider<SourcePreviewRootNotifier, String?>
sourcePreviewRootProvider =
    NotifierProvider<SourcePreviewRootNotifier, String?>(
      SourcePreviewRootNotifier.new,
      name: 'sourcePreviewRoot',
    );

/// Holds the chosen source folder.
class SourcePreviewRootNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Records [directory] as the source folder; `null` clears it.
  // ignore: use_setters_to_change_properties
  void choose(String? directory) => state = directory;
}

/// Opens the platform folder picker for the source folder. A class so widget
/// tests can override [sourceRootPickerProvider] without the plugin.
class SourceRootPicker {
  /// Creates the picker.
  const SourceRootPicker();

  /// The folder the user picked, or `null` when they cancelled.
  Future<String?> pickDirectory({required String confirmButtonText}) =>
      getDirectoryPath(confirmButtonText: confirmButtonText);
}

/// The [SourceRootPicker] the preview uses.
final Provider<SourceRootPicker> sourceRootPickerProvider =
    Provider<SourceRootPicker>(
      (ref) => const SourceRootPicker(),
      name: 'sourceRootPicker',
    );
