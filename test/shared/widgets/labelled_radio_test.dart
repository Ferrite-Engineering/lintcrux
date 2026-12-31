// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_material/crux_material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/shared/widgets/labelled_radio.dart';

enum _Pick { first, second }

Widget _host({
  required _Pick value,
  required ValueChanged<_Pick?> onChanged,
  String? subtitle,
}) => MaterialApp(
  home: Scaffold(
    body: RadioGroup<_Pick>(
      groupValue: value,
      onChanged: onChanged,
      child: Column(
        children: [
          const LabelledRadio<_Pick>(value: _Pick.first, title: 'First'),
          LabelledRadio<_Pick>(
            value: _Pick.second,
            title: 'Second',
            subtitle: subtitle,
          ),
        ],
      ),
    ),
  ),
);

void main() {
  testWidgets('a click on the text chooses the value, as the tile did', (
    tester,
  ) async {
    _Pick? chosen;
    await tester.pumpWidget(
      _host(value: _Pick.first, onChanged: (v) => chosen = v),
    );
    await tester.tap(find.text('Second'));
    await tester.pump();
    expect(chosen, _Pick.second);
  });

  testWidgets('a click on the radio itself chooses it too', (tester) async {
    _Pick? chosen;
    await tester.pumpWidget(
      _host(value: _Pick.first, onChanged: (v) => chosen = v),
    );
    await tester.tap(find.byType(CruxRadio<_Pick>).last);
    await tester.pump();
    expect(chosen, _Pick.second);
  });

  testWidgets('one radio per choice, named by its title and subtitle, and '
      'the selected one is checked', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(value: _Pick.first, onChanged: (_) {}, subtitle: 'Careful'),
    );
    expect(find.byType(CruxRadio<_Pick>), findsNWidgets(2));
    final first = tester.getSemantics(find.byType(CruxRadio<_Pick>).first);
    final second = tester.getSemantics(find.byType(CruxRadio<_Pick>).last);
    // The checked flag is read through SemanticsFlag, the only reader here.
    // ignore: deprecated_member_use
    expect(first.hasFlag(SemanticsFlag.isChecked), isTrue);
    expect(first.label, 'First');
    // The checked flag is read through SemanticsFlag, the only reader here.
    // ignore: deprecated_member_use
    expect(second.hasFlag(SemanticsFlag.isChecked), isFalse);
    expect(second.label, 'Second. Careful');
    // The visible text adds no second node of its own.
    expect(find.bySemanticsLabel('Second'), findsNothing);
    handle.dispose();
  });

  testWidgets('Tab lands on the radio, never on the text', (tester) async {
    await tester.pumpWidget(_host(value: _Pick.first, onChanged: (_) {}));
    bool inRadio(int index) {
      final focus = FocusManager.instance.primaryFocus?.context;
      if (focus == null) return false;
      return find
          .descendant(
            of: find.byType(CruxRadio<_Pick>).at(index),
            matching: find.byType(Focus),
          )
          .evaluate()
          .any((e) => e == focus || e.widget == focus.widget);
    }

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      inRadio(0),
      isTrue,
      reason: 'the first Tab lands on the first radio',
    );

    // A radio group is one Tab stop (the unselected radio is reached with the
    // arrow keys), so a second Tab finds no other stop in the group: the text
    // of the first choice is not one, and focus wraps back to the radio.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      inRadio(0),
      isTrue,
      reason: 'the text of the first choice is not a second Tab stop',
    );
    expect(inRadio(1), isFalse, reason: 'the group is one Tab stop');
  });
}
