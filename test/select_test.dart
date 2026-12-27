import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/components/components.dart';

void main() {
  testWidgets('a dropdown choice made after its page is gone is ignored', (
    tester,
  ) async {
    var shown = true;
    final chosen = <int>[];
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return shown
                  ? Select(
                      current: 'a',
                      values: const ['a', 'b'],
                      onTap: chosen.add,
                    )
                  : const SizedBox();
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byType(Select));
    await tester.pumpAndSettle();
    rebuild(() => shown = false); // The menu stays open.
    await tester.pump();
    await tester.tap(find.text('b'));
    await tester.pumpAndSettle();
    expect(chosen, isEmpty);
  });
}
