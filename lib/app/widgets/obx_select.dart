import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

/// How far [position] is into [total], 0 to 1, in steps of one of a bar's [pixels]: it changes only when the bar
/// would look different.
double wholePixels(num position, num total, double pixels) {
  if (total <= 0 || pixels < 1) return 0;
  final steps = pixels.floor();
  return ((position / total).clamp(0, 1) * steps).floor() / steps;
}

/// Like [Obx], but rebuilds only when [select]'s result changes, not on every change of the values it reads.
/// The player's time reads a position that moves 10 times a second, but its text changes once a second; the
/// chapter title changes once per chapter.
class ObxSelect<T> extends StatefulWidget {
  const ObxSelect({super.key, required this.select, required this.builder});

  /// Reads the observables (tracked like in [Obx]) and returns what [builder] needs.
  final T Function() select;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<ObxSelect<T>> createState() => _ObxSelectState<T>();
}

class _ObxSelectState<T> extends State<ObxSelect<T>> {
  final _observer = RxNotifier();
  late final StreamSubscription<dynamic> _changes;
  late T _value;

  T _read() => RxInterface.notifyChildren(_observer, widget.select);

  @override
  void initState() {
    super.initState();
    _value = _read();
    _changes = _observer.listen((_) {
      if (!mounted) return;
      final v = _read();
      if (v != _value) setState(() => _value = v);
    });
  }

  @override
  void didUpdateWidget(ObxSelect<T> old) {
    super.didUpdateWidget(old);
    _value = _read();
  }

  @override
  void dispose() {
    _changes.cancel();
    _observer.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _value);
}
