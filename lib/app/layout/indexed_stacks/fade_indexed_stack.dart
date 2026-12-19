import 'package:material_ui/material_ui.dart';
import 'package:monekin/app/layout/indexed_stacks/lazy_indexed_stack.dart';

class FadeIndexedStack extends StatefulWidget {
  final int index;
  final List<Widget> children;
  final Duration duration;
  final double slideDistance;
  final AlignmentGeometry alignment;
  final TextDirection? textDirection;
  final StackFit sizing;

  const FadeIndexedStack({
    super.key,
    required this.index,
    required this.children,
    this.duration = const Duration(milliseconds: 250),
    this.slideDistance = 0,
    this.alignment = AlignmentDirectional.topStart,
    this.textDirection,
    this.sizing = StackFit.loose,
  });

  @override
  FadeIndexedStackState createState() => FadeIndexedStackState();
}

class FadeIndexedStackState extends State<FadeIndexedStack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: 1,
  );
  double _slideDirection = 1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    if (MediaQuery.disableAnimationsOf(context) && _controller.isAnimating) {
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(FadeIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.duration = widget.duration;

    if (widget.duration == Duration.zero ||
        MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
      return;
    }

    if (widget.index != oldWidget.index) {
      _slideDirection = widget.index > oldWidget.index ? 1 : -1;
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final textDirection = widget.textDirection ?? Directionality.of(context);
    final slideOffset = widget.slideDistance * _slideDirection;
    final startOffset = textDirection == TextDirection.rtl
        ? -slideOffset
        : slideOffset;

    return ClipRect(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final progress = Curves.easeOutCubic.transform(_controller.value);

          return Transform.translate(
            offset: Offset(startOffset * (1 - progress), 0),
            child: Opacity(opacity: 0.4 + 0.6 * progress, child: child),
          );
        },
        child: LazyIndexedStack(
          index: widget.index,
          alignment: widget.alignment,
          textDirection: widget.textDirection,
          sizing: widget.sizing,
          children: widget.children,
        ),
      ),
    );
  }
}
