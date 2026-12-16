// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../services/data_saver_service.dart';

/// A small leaf in the player's top bar while the data saver is on.
class DataSaverBadge extends StatelessWidget {
  const DataSaverBadge({super.key});

  @override
  Widget build(BuildContext context) {
    if (!Get.isRegistered<DataSaverService>()) return const SizedBox.shrink();
    return Obx(
      () => DataSaverService.to.active.value
          ? const Tooltip(
              message: 'Data saver on',
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 4),
                child: Icon(Icons.data_saver_on_rounded, size: 16, color: Colors.white70),
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}
