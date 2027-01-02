// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// A list of thousands of rows under a [header], every row as tall as [prototype]: a jump (Windows' scrollbar)
/// builds only the rows it lands on, where a list that doesn't know their height builds all those in between.
class LongList extends StatelessWidget {
  const LongList({
    required this.header,
    required this.prototype,
    required this.itemCount,
    required this.itemBuilder,
    this.padding = EdgeInsets.zero,
    super.key,
  });

  final Widget header;
  final Widget prototype;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => CustomScrollView(
    slivers: <Widget>[
      SliverPadding(
        padding: padding.copyWith(bottom: 0),
        sliver: SliverToBoxAdapter(child: header),
      ),
      SliverPadding(
        padding: padding.copyWith(top: 0),
        sliver: SliverPrototypeExtentList.builder(
          prototypeItem: ExcludeSemantics(child: prototype),
          itemCount: itemCount,
          itemBuilder: itemBuilder,
        ),
      ),
    ],
  );
}
