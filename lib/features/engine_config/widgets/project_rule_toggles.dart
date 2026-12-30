// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_settings_ui/crux_settings_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/engines/netlist/enable_rules.dart';
import 'package:lintcrux/services/engines/netlist/netlist_rules.dart';
import 'package:lintcrux/services/project/current_project_provider.dart';
import 'package:lintcrux/services/project/project_file_codec.dart';

/// One switch per rule that is off by default (the netlist engine's), each
/// saved in the open project's `.lintcrux` file under
/// `perEngineOptions.netlist.rules`, and the settings those rules read
/// (`strobeNames`, `enableFanOut`) beside their switches.
///
/// The same lines a user can write by hand: the switch is the project file,
/// so CI and the rest of the team run what this shows. Without an open
/// project the switches and fields are shown off and disabled, with a line
/// saying why.
class ProjectRuleToggles extends ConsumerWidget {
  /// Creates the list.
  const ProjectRuleToggles({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10N.of(context);
    final project = ref.watch(currentProjectProvider);
    final options =
        project?.perEngineOptions[NetlistRules.engineId] ??
        const <String, Object?>{};
    final enabled = NetlistRules.selectionFrom(options).enabled;
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          l10n.engineConfigProjectRulesHeader,
          style: textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        Text(
          project == null
              ? l10n.engineConfigProjectRulesNoProject
              : l10n.engineConfigProjectRulesHelp,
          style: textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        for (final rule in NetlistRules.all) ...[
          CruxFormRow.toggle(
            key: ValueKey('projectRule-${rule.id}'),
            label: rule.id,
            help: _helpFor(l10n, rule),
            value: enabled.contains(rule),
            onChanged: project == null
                ? null
                : (on) => unawaited(_save(context, ref, rule, on)),
          ),
          if (rule == NetlistRules.strobeFromLogic)
            _ProjectOptionField(
              key: const ValueKey('projectOption-strobeNames'),
              optionKey: NetlistRules.strobeNamesOption,
              label: l10n.engineConfigStrobeNamesLabel,
              help: l10n.engineConfigStrobeNamesHelp,
              hint: StrobeNamePatterns.defaults.join(', '),
              shown: _namesShown(options[NetlistRules.strobeNamesOption]),
              enabled: project != null,
              parse: _parseNames,
              invalidText: l10n.engineConfigStrobeNamesInvalid,
            ),
          if (rule == NetlistRules.enableFromLogic)
            _ProjectOptionField(
              key: const ValueKey('projectOption-enableFanOut'),
              optionKey: NetlistRules.enableFanOutOption,
              label: l10n.engineConfigEnableFanOutLabel,
              help: l10n.engineConfigEnableFanOutHelp(
                EnableFromLogicRule.defaultThreshold,
              ),
              hint: '${EnableFromLogicRule.defaultThreshold}',
              shown: _shown(options[NetlistRules.enableFanOutOption]),
              enabled: project != null,
              parse: _parseFanOut,
              invalidText: l10n.engineConfigEnableFanOutInvalid,
              numeric: true,
            ),
        ],
        const SizedBox(height: 8),
        CruxFormRow(
          label: l10n.engineConfigTargetFamilyLabel,
          help: l10n.engineConfigTargetFamilyHelp,
          child: CruxPopUpButton<NetlistTargetFamily?>(
            key: const ValueKey('projectRule-targetFamily'),
            value: NetlistRules.targetFamilyFrom(options).$1,
            expand: true,
            semanticLabel: l10n.engineConfigTargetFamilyLabel,
            placeholder: l10n.engineConfigTargetFamilyNone,
            onChanged: (family) {
              if (project == null) return;
              unawaited(_saveFamily(context, ref, family));
            },
            items: [
              CruxPopUpItem<NetlistTargetFamily?>(
                value: null,
                label: l10n.engineConfigTargetFamilyNone,
                enabled: project != null,
              ),
              for (final family in NetlistTargetFamily.values)
                CruxPopUpItem<NetlistTargetFamily?>(
                  value: family,
                  label: _familyLabel(l10n, family),
                  enabled: project != null,
                ),
            ],
          ),
        ),
      ],
    );
  }

  static String _helpFor(L10N l10n, NetlistRule rule) => switch (rule.name) {
    'initial-value' => l10n.engineConfigRuleInitialValueHelp,
    'unreset-control' => l10n.engineConfigRuleUnresetControlHelp,
    'strobe-from-logic' => l10n.engineConfigRuleStrobeFromLogicHelp,
    'enable-from-logic' => l10n.engineConfigRuleEnableFromLogicHelp,
    'iob-flop' => l10n.engineConfigRuleIobFlopHelp,
    'sync-in-srl' => l10n.engineConfigRuleSyncInSrlHelp,
    _ => '',
  };

  static String _familyLabel(L10N l10n, NetlistTargetFamily family) =>
      switch (family) {
        NetlistTargetFamily.xilinx => l10n.engineConfigTargetFamilyXilinx,
      };

  /// The names as the field shows them: the project's list joined by
  /// commas, or empty (the hint then shows the defaults).
  static String _namesShown(Object? raw) =>
      raw is List ? raw.map((e) => '$e').join(', ') : _shown(raw);

  static String _shown(Object? raw) => raw == null ? '' : '$raw';

  /// The field's text as a `strobeNames` value: a list of the comma- or
  /// space-separated patterns, `null` (the defaults) for an empty field, or
  /// [_unsaveable] for text with no pattern in it.
  static Object? _parseNames(String text) {
    if (text.trim().isEmpty) return null;
    final names = <String>[
      for (final part in text.split(RegExp(r'[,\s]+')))
        if (part.isNotEmpty) part,
    ];
    return names.isEmpty ? _unsaveable : List<String>.unmodifiable(names);
  }

  /// The field's text as an `enableFanOut` value: a whole number of 1 or
  /// more, `null` (the default) for an empty field, or [_unsaveable].
  static Object? _parseFanOut(String text) {
    if (text.trim().isEmpty) return null;
    final n = int.tryParse(text.trim());
    return n == null || n < 1 ? _unsaveable : n;
  }
}

/// What a parse returns for text it cannot save.
const Object _unsaveable = Object();

/// A text field for one `perEngineOptions.netlist` setting, saved to the
/// project file when submitted, when it loses focus, or when it goes away
/// with text not yet saved (Settings closed while it had focus). Text the
/// setting cannot take is not saved; the field says why.
class _ProjectOptionField extends ConsumerStatefulWidget {
  const _ProjectOptionField({
    required this.optionKey,
    required this.label,
    required this.help,
    required this.hint,
    required this.shown,
    required this.enabled,
    required this.parse,
    required this.invalidText,
    this.numeric = false,
    super.key,
  });

  final String optionKey;
  final String label;
  final String help;
  final String hint;
  final String shown;
  final bool enabled;
  final Object? Function(String text) parse;
  final String invalidText;
  final bool numeric;

  @override
  ConsumerState<_ProjectOptionField> createState() =>
      _ProjectOptionFieldState();
}

class _ProjectOptionFieldState extends ConsumerState<_ProjectOptionField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.shown,
  );
  final FocusNode _focus = FocusNode();
  bool _invalid = false;

  /// Held from the start, for the save in [dispose], when `ref` and the
  /// context can no longer be used.
  late final CurrentProjectNotifier _project;
  NavigatorState? _navigator;

  /// The text last sent to the project file, so a save in flight is not
  /// sent again by [dispose].
  String? _sent;

  @override
  void initState() {
    super.initState();
    _project = ref.read(currentProjectProvider.notifier);
    _focus.addListener(() {
      if (!_focus.hasFocus) unawaited(_commit());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _navigator = Navigator.maybeOf(context, rootNavigator: true);
  }

  @override
  void didUpdateWidget(_ProjectOptionField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The project changed under the field (another tab, the file): show it,
    // unless the user is typing.
    if (widget.shown != oldWidget.shown && !_focus.hasFocus) {
      _controller.text = widget.shown;
      _invalid = false;
    }
  }

  @override
  void dispose() {
    // Disposing the focus node drops its listener before the field's loss of
    // focus is delivered, so typed text would otherwise be lost.
    _saveUnsaved();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// The field's text when it differs from the project file and from what
  /// was last sent; `null` when there is nothing to send.
  String? get _unsent {
    final text = _controller.text;
    if (text.trim() == widget.shown.trim() || text == _sent) return null;
    return text;
  }

  Future<void> _commit() async {
    if (!widget.enabled) return;
    final value = widget.parse(_controller.text);
    if (identical(value, _unsaveable)) {
      setState(() => _invalid = true);
      return;
    }
    if (_invalid) setState(() => _invalid = false);
    final text = _unsent;
    if (text == null) return;
    _sent = text;
    try {
      await _project.saveEngineOption(
        NetlistRules.engineId,
        widget.optionKey,
        value,
      );
    } on ProjectFileException catch (e) {
      // Not saved: the same text may be sent again.
      if (_sent == text) _sent = null;
      if (!mounted) return;
      showCruxErrorSnack(context, e.message);
    }
  }

  /// The save of [dispose]: text the setting can take and that is not yet
  /// in the project file is written once the tree has finished changing (a
  /// provider cannot change while it does). A failure is said over the root
  /// navigator the field was shown under, its own context being gone.
  void _saveUnsaved() {
    if (!widget.enabled) return;
    final text = _unsent;
    if (text == null) return;
    final value = widget.parse(text);
    if (identical(value, _unsaveable)) return;
    _sent = text;
    unawaited(
      _saveDetached(_project, _navigator, widget.optionKey, value),
    );
  }

  static Future<void> _saveDetached(
    CurrentProjectNotifier project,
    NavigatorState? navigator,
    String optionKey,
    Object? value,
  ) async {
    await Future<void>(() {});
    try {
      await project.saveEngineOption(NetlistRules.engineId, optionKey, value);
    } on ProjectFileException catch (e) {
      if (navigator == null || !navigator.mounted) return;
      showCruxErrorSnack(navigator.context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 24, bottom: 8),
      child: CruxFormRow(
        label: widget.label,
        help: widget.help,
        child: TextField(
          controller: _controller,
          focusNode: _focus,
          enabled: widget.enabled,
          keyboardType: widget.numeric ? TextInputType.number : null,
          decoration: InputDecoration(
            hintText: widget.hint,
            errorText: _invalid ? widget.invalidText : null,
          ),
          onSubmitted: (_) => unawaited(_commit()),
        ),
      ),
    );
  }
}

Future<void> _save(
  BuildContext context,
  WidgetRef ref,
  NetlistRule rule,
  bool enabled,
) async {
  try {
    await ref
        .read(currentProjectProvider.notifier)
        .saveEnabledRule(NetlistRules.engineId, rule.name, enabled);
  } on ProjectFileException catch (e) {
    if (!context.mounted) return;
    showCruxErrorSnack(context, e.message);
  }
}

Future<void> _saveFamily(
  BuildContext context,
  WidgetRef ref,
  NetlistTargetFamily? family,
) async {
  try {
    await ref
        .read(currentProjectProvider.notifier)
        .saveEngineOption(
          NetlistRules.engineId,
          NetlistRules.targetFamilyOption,
          family?.id,
        );
  } on ProjectFileException catch (e) {
    if (!context.mounted) return;
    showCruxErrorSnack(context, e.message);
  }
}
