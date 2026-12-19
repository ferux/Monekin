import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monekin/app/layout/indexed_stacks/fade_indexed_stack.dart';

const _duration = Duration(milliseconds: 240);
const _slideDistance = 20.0;

Widget _phoneLayout(
  Widget stack, {
  bool disableAnimations = false,
  TextDirection textDirection = TextDirection.ltr,
}) {
  const phoneSize = Size(400, 600);
  return MediaQuery(
    data: MediaQueryData(size: phoneSize, disableAnimations: disableAnimations),
    child: Directionality(
      textDirection: textDirection,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox.fromSize(size: phoneSize, child: stack),
      ),
    ),
  );
}

Widget _stack(int index, List<Widget> children) {
  return FadeIndexedStack(
    index: index,
    duration: _duration,
    slideDistance: _slideDistance,
    children: children,
  );
}

double _opacity(WidgetTester tester) {
  return tester.widget<Opacity>(find.byType(Opacity)).opacity;
}

void main() {
  testWidgets('a different tab enters visibly and accepts taps immediately', (
    tester,
  ) async {
    const first = ValueKey('first');
    const second = ValueKey('second');
    var taps = 0;
    final children = [
      const SizedBox.expand(key: first),
      GestureDetector(
        key: second,
        behavior: HitTestBehavior.opaque,
        onTap: () => taps++,
        child: const SizedBox.expand(),
      ),
    ];
    final firstPage = find.byKey(first);
    final secondPage = find.byKey(second);

    await tester.pumpWidget(_phoneLayout(_stack(0, children)));
    expect(_opacity(tester), 1);
    expect(tester.getTopLeft(firstPage), Offset.zero);

    await tester.pumpWidget(_phoneLayout(_stack(0, children)));
    expect(_opacity(tester), 1);
    expect(tester.getTopLeft(firstPage), Offset.zero);

    await tester.pumpWidget(_phoneLayout(_stack(1, children)));
    final initialOpacity = _opacity(tester);
    expect(initialOpacity, inInclusiveRange(0.35, 0.45));
    expect(tester.getTopLeft(secondPage).dx, _slideDistance);
    expect(firstPage, findsNothing);
    await tester.tap(secondPage);
    expect(taps, 1);

    await tester.pump(const Duration(milliseconds: 40));
    expect(_opacity(tester), allOf(greaterThan(initialOpacity), lessThan(1)));
    expect(
      tester.getTopLeft(secondPage).dx,
      allOf(greaterThan(0), lessThan(_slideDistance)),
    );

    await tester.pump(_duration);
    expect(_opacity(tester), 1);
    expect(tester.getTopLeft(secondPage), Offset.zero);
  });

  testWidgets(
    'rapid selection follows tab order in RTL and settles on the last tab',
    (tester) async {
      const first = ValueKey('first');
      const second = ValueKey('second');
      const third = ValueKey('third');
      const children = [
        SizedBox.expand(key: first),
        SizedBox.expand(key: second),
        SizedBox.expand(key: third),
      ];

      Future<void> select(int index) => tester.pumpWidget(
        _phoneLayout(_stack(index, children), textDirection: TextDirection.rtl),
      );

      await select(0);
      await select(1);
      expect(tester.getTopLeft(find.byKey(second)).dx, -_slideDistance);
      await tester.pump(const Duration(milliseconds: 40));
      await select(2);
      expect(tester.getTopLeft(find.byKey(third)).dx, -_slideDistance);
      await select(0);
      expect(tester.getTopLeft(find.byKey(first)).dx, _slideDistance);

      await tester.pump(_duration);
      expect(tester.getTopLeft(find.byKey(first)), Offset.zero);
      expect(_opacity(tester), 1);
      expect(find.byKey(second), findsNothing);
      expect(find.byKey(third), findsNothing);
    },
  );

  testWidgets(
    'reduced motion switches tabs immediately and ends active motion',
    (tester) async {
      const first = ValueKey('first');
      const second = ValueKey('second');
      const children = [
        SizedBox.expand(key: first),
        SizedBox.expand(key: second),
      ];
      final firstTab = _stack(0, children);
      final secondTab = _stack(1, children);
      final firstPage = find.byKey(first);
      final secondPage = find.byKey(second);

      await tester.pumpWidget(_phoneLayout(firstTab, disableAnimations: true));
      await tester.pumpWidget(_phoneLayout(secondTab, disableAnimations: true));
      expect(tester.getTopLeft(secondPage), Offset.zero);
      expect(_opacity(tester), 1);

      await tester.pumpWidget(_phoneLayout(firstTab));
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.getTopLeft(firstPage).dx, lessThan(0));
      expect(_opacity(tester), lessThan(1));

      await tester.pumpWidget(_phoneLayout(firstTab, disableAnimations: true));
      expect(tester.getTopLeft(firstPage), Offset.zero);
      expect(_opacity(tester), 1);

      await tester.pumpWidget(_phoneLayout(firstTab));
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.getTopLeft(firstPage), Offset.zero);
      expect(_opacity(tester), 1);
    },
  );

  testWidgets('tabs mount lazily and retain their scroll state', (
    tester,
  ) async {
    final first = GlobalKey();
    final second = GlobalKey();
    final children = [
      ListView.builder(
        key: first,
        itemExtent: 60,
        itemCount: 30,
        itemBuilder: (context, index) => Text('Row $index'),
      ),
      SizedBox.expand(key: second),
    ];

    await tester.pumpWidget(_phoneLayout(_stack(0, children)));
    expect(second.currentContext, isNull);
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    scroll.position.jumpTo(180);
    await tester.pump();

    await tester.pumpWidget(_phoneLayout(_stack(1, children)));
    expect(second.currentContext, isNotNull);
    expect(first.currentContext, isNotNull);
    await tester.pumpWidget(_phoneLayout(_stack(0, children)));
    await tester.pump(_duration);

    expect(
      tester.state<ScrollableState>(find.byType(Scrollable)),
      same(scroll),
    );
    expect(scroll.position.pixels, 180);
  });
}
