import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Offset scrollbarThumbStart(WidgetTester tester, Finder bar) {
  final scrollbar = tester.widget<RawScrollbar>(bar);
  final padding = scrollbar.padding!.resolve(
    Directionality.of(tester.element(bar)),
  );
  return tester.getTopRight(bar) +
      Offset(-padding.right - scrollbar.thickness! / 2, padding.top + 10);
}
