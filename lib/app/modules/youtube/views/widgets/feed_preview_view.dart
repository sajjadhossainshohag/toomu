// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../core/theme/design_metrics.dart';
import '../../controllers/feed_preview_controller.dart';

/// Over a feed card's picture: tells the preview where the picture is, and shows the playing preview there (muted,
/// with YouTube's muted sign) once it has a picture.
class FeedPreviewView extends StatefulWidget {
  const FeedPreviewView({required this.videoId, super.key});

  final String videoId;

  @override
  State<FeedPreviewView> createState() => _FeedPreviewViewState();
}

class _FeedPreviewViewState extends State<FeedPreviewView> {
  FeedPreviewController? _c;

  @override
  void initState() {
    super.initState();
    _c = FeedPreviewController.maybe?..attach(widget.videoId, context);
  }

  @override
  void didUpdateWidget(FeedPreviewView old) {
    super.didUpdateWidget(old);
    if (old.videoId != widget.videoId) {
      _c?.detach(old.videoId, context);
      _c?.attach(widget.videoId, context);
    }
  }

  @override
  void dispose() {
    _c?.detach(widget.videoId, context);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (c == null) return const SizedBox.expand();
    final scale = context.scale;
    return Obx(() {
      final on = c.showing.value == widget.videoId;
      return IgnorePointer(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          child: on
              ? Stack(
                  key: const ValueKey(true),
                  fit: StackFit.expand,
                  children: <Widget>[
                    c.player.view(),
                    Positioned(
                      top: 8 * scale,
                      right: 8 * scale,
                      child: Container(
                        padding: EdgeInsets.all(6 * scale),
                        decoration: const BoxDecoration(color: Color(0x99000000), shape: BoxShape.circle),
                        child: Icon(Icons.volume_off_rounded, size: 18 * scale, color: Colors.white),
                      ),
                    ),
                  ],
                )
              : const SizedBox.expand(key: ValueKey(false)),
        ),
      );
    });
  }
}
