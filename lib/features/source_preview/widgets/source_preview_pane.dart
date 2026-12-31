// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_theme/crux_theme.dart' show kCruxTechnicalValueStyle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lintcrux/features/violations/providers/selected_violation_provider.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/source_preview/source_preview_provider.dart';
import 'package:lintcrux/services/source_preview/source_preview_service.dart';
import 'package:lintcrux/services/source_preview/source_root_provider.dart';

/// Read-only source preview that shows the lines surrounding the
/// currently inspected violation.
///
/// Highlights the violation's primary line with the surface's
/// primary-container color and any related-location lines that share
/// the file with a secondary highlight. Renders in a monospace font
/// with 1-indexed gutter line numbers.
///
/// Updates live as the user changes the selection in the table — this
/// feature widget watches [selectedViolationProvider] (feature-layer
/// selection state) and passes the violation into the services-layer
/// [sourcePreviewWindowProvider] family, so the rebuild is automatic.
class SourcePreviewPane extends ConsumerWidget {
  /// Creates a [SourcePreviewPane].
  const SourcePreviewPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10N.of(context);
    final selected = ref.watch(selectedViolationProvider);
    final asyncWindow = ref.watch(
      sourcePreviewWindowProvider(SourcePreviewRequest.of(selected)),
    );
    return asyncWindow.when(
      loading: () => const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
      error: (e, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            l10n.sourcePreviewFileMissing('$e'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ),
      data: (window) {
        if (window == null) {
          return CruxPanelEmptyState(message: l10n.sourcePreviewEmpty);
        }
        if (window.isEmpty) {
          return CruxPanelEmptyState(
            message: l10n.sourcePreviewFileMissing(window.file),
            action: window.canChooseSourceRoot
                ? const _ChooseSourceRootButton()
                : null,
          );
        }
        return _SourceListing(window: window);
      },
    );
  }
}

/// Says the listing below is the excerpt the SARIF report carries, not the
/// file: the file could not be read (always so in the browser). On the
/// desktop, when the path is relative, offers to choose the source folder.
class _ReportExcerptBanner extends StatelessWidget {
  const _ReportExcerptBanner({required this.window});

  final SourceWindow window;

  @override
  Widget build(BuildContext context) {
    final l10n = L10N.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.secondaryContainer.withAlpha(96),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              l10n.sourcePreviewFromReport,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (window.canChooseSourceRoot) const _ChooseSourceRootButton(),
        ],
      ),
    );
  }
}

/// Lets the user choose the folder an imported report's relative paths are
/// resolved against, when the file is neither where the report says nor
/// beside the report. Desktop only: the provider never offers it in the
/// browser.
class _ChooseSourceRootButton extends ConsumerWidget {
  const _ChooseSourceRootButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10N.of(context);
    return CruxButton(
      label: l10n.sourcePreviewChooseSourceRoot,
      onPressed: () async {
        // Read through `ref` before the await: the pane can be rebuilt or
        // gone by the time the picker returns.
        final picker = ref.read(sourceRootPickerProvider);
        final root = ref.read(sourcePreviewRootProvider.notifier);
        final picked = await picker.pickDirectory(
          confirmButtonText: l10n.sourcePreviewChooseSourceRootConfirm,
        );
        if (picked != null) root.choose(picked);
      },
      variant: CruxButtonVariant.tertiary,
    );
  }
}

/// The listing, scrolled so the violation's own line is on screen.
///
/// The window starts several lines above the violation, so in a short pane the
/// violation line starts below the visible part. After each layout of a new
/// window the line is brought to the middle of the viewport: with context on
/// both sides while the window is longer than the pane, and simply in place
/// when everything fits.
///
/// Rows are built eagerly (a window is a few dozen lines at most), so the
/// highlighted row always exists to be scrolled to.
class _SourceListing extends StatefulWidget {
  const _SourceListing({required this.window});
  final SourceWindow window;

  @override
  State<_SourceListing> createState() => _SourceListingState();
}

class _SourceListingState extends State<_SourceListing> {
  final _scrollController = ScrollController();
  final GlobalKey _primaryKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _revealPrimaryLine();
  }

  @override
  void didUpdateWidget(_SourceListing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.window, widget.window)) _revealPrimaryLine();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _revealPrimaryLine() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final primary = _primaryKey.currentContext;
      if (primary == null) return;
      // Jump, never animate: a selection change should land on its line, and
      // an animation would still be running when the user selects the next
      // row.
      Scrollable.ensureVisible(primary, alignment: 0.5);
    });
  }

  @override
  Widget build(BuildContext context) {
    final window = widget.window;
    final scheme = Theme.of(context).colorScheme;
    final textStyle = kCruxTechnicalValueStyle.copyWith(
      fontSize: 12,
      color: scheme.onSurface,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: scheme.surfaceContainerHighest,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Text(
            window.file,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (window.fromReport) _ReportExcerptBanner(window: window),
        Expanded(
          child: Scrollbar(
            controller: _scrollController,
            child: SingleChildScrollView(
              controller: _scrollController,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < window.lines.length; i++)
                    _row(
                      scheme: scheme,
                      textStyle: textStyle,
                      lineNumber: window.startLine + i,
                      text: window.lines[i],
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _row({
    required ColorScheme scheme,
    required TextStyle textStyle,
    required int lineNumber,
    required String text,
  }) {
    final window = widget.window;
    final isPrimary = lineNumber == window.highlightLine;
    final isRelated = window.highlightedRelated.contains(lineNumber);
    final bg = isPrimary
        ? scheme.primaryContainer
        : (isRelated ? scheme.secondaryContainer : null);
    return Container(
      key: isPrimary ? _primaryKey : null,
      color: bg,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 48,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            color: scheme.surfaceContainerHighest.withAlpha(96),
            child: Text(
              '$lineNumber',
              textAlign: TextAlign.right,
              style: textStyle.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: SelectableText(text, style: textStyle)),
        ],
      ),
    );
  }
}
