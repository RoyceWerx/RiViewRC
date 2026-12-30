// MAX-speed glass card must never overflow its fixed-height column.
//
// Regression: the set-speed number inherited nothing that stopped wrapping, so
// with a wide fallback font (widget-test Ahem, or any wide system fallback) a
// 2-digit set speed wrapped onto a second line and the Column overflowed by
// ~44 px at 1920x1080 (49 px on the Tab A11+ 1920x1200, 43 px on iPad
// 1366x1024, 34 px on the Fire tablet 1280x800). These tests intentionally use
// the default (wide) test font so the regression stays covered.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';

import 'golden/mock_ui_state.dart';

void main() {
  const viewports = <String, Size>{
    'Galaxy Tab A11+ 1920x1200': Size(1920, 1200),
    'Fire tablet 1280x800': Size(1280, 800),
    'M4 iPad Pro 1366x1024': Size(1366, 1024),
    'Full HD 1920x1080': Size(1920, 1080),
    'compact phone landscape 844x390': Size(844, 390),
  };

  for (final vp in viewports.entries) {
    for (final metric in [false, true]) {
      for (final cruiseKph in [50.0, 113.0, 200.0]) {
        testWidgets(
            'MAX column fits ${vp.key} metric=$metric cruise=$cruiseKph',
            (tester) async {
          tester.view.physicalSize = vp.value;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final state = createMockUIState(vCruiseCluster: cruiseKph);
          state.isMetric = metric;

          final overflows = <String>[];
          final previous = FlutterError.onError;
          FlutterError.onError = (details) {
            final text = details.toString();
            if (text.contains('overflowed')) {
              overflows.add(text.split('\n').first);
            }
          };
          await tester.pumpWidget(
            MaterialApp(home: AugmentedRoadView(uiState: state)),
          );
          await tester.pump(const Duration(milliseconds: 50));
          FlutterError.onError = previous;

          expect(overflows, isEmpty, reason: overflows.join('; '));
          expect(tester.takeException(), isNull);

          // Set-speed digits stay on one line.
          final column = tester.renderObject<RenderFlex>(
            find.ancestor(of: find.text('MAX'), matching: find.byType(Column)).first,
          );
          final lines = <double>[];
          RenderBox? child = column.firstChild;
          while (child != null) {
            if (child is RenderParagraph) lines.add(child.size.height);
            child = (child.parentData as FlexParentData).nextSibling;
          }
          expect(lines.length, 2);
          final scale = vp.value.height / 1080.0;
          // One line of the 90 px set-speed font is ~97 px; two lines ~194 px.
          expect(lines[1], lessThan(130 * scale),
              reason: 'set speed wrapped onto a second line');

          // The MAX card content stays inside the card bounds.
          final fitted = tester.renderObject<RenderBox>(
            find.ancestor(of: find.text('MAX'), matching: find.byType(FittedBox)).first,
          );
          final card = tester.renderObject<RenderBox>(
            find.ancestor(of: find.text('MAX'), matching: find.byType(Container)).first,
          );
          expect(fitted.size.height, lessThanOrEqualTo(card.size.height + 0.01));
          expect(fitted.size.width, lessThanOrEqualTo(card.size.width + 0.01));

          await tester.pumpWidget(const SizedBox());
        });
      }
    }
  }
}
