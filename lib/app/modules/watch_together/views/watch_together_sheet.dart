// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../services/watch_together_service.dart';
import '../../../widgets/app_dialog.dart';
import '../../../widgets/app_snackbar.dart';
import '../../../widgets/gradient_pill.dart';
import '../../../widgets/option_sheet.dart';
import '../room.dart';

/// Watch together: start a room with the video playing ([fromPlayer]), join a friend's room nearby, or see
/// who is in the room and leave it.
class WatchTogetherSheet extends StatefulWidget {
  const WatchTogetherSheet({required this.fromPlayer, super.key});

  final bool fromPlayer;

  static Future<void> show({bool fromPlayer = false}) =>
      Get.bottomSheet<void>(WatchTogetherSheet(fromPlayer: fromPlayer), isScrollControlled: true);

  @override
  State<WatchTogetherSheet> createState() => _WatchTogetherSheetState();
}

class _WatchTogetherSheetState extends State<WatchTogetherSheet> {
  final service = WatchTogetherService.to;
  List<FoundRoom>? rooms;
  bool searching = false, joining = false;

  @override
  void initState() {
    super.initState();
    if (service.role.value == TogetherRole.none) _search();
  }

  Future<void> _search() async {
    setState(() => searching = true);
    final found = await service.findRooms();
    if (mounted) {
      setState(() {
        rooms = found;
        searching = false;
      });
    }
  }

  Future<void> _join(Future<bool> Function() how, String who) async {
    setState(() => joining = true);
    final ok = await how();
    if (!mounted) return;
    setState(() => joining = false);
    if (ok) {
      Get.back();
      showSnack('Watch together', "Joined $who's room");
    } else {
      showSnack('Watch together', "Couldn't join. Both phones must be on the same Wi-Fi or hotspot.");
    }
  }

  Future<void> _typeAddress() async {
    final text = TextEditingController();
    final address = await showAppDialog<String>(
      title: "Friend's address",
      child: TextField(
        controller: text,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: const InputDecoration(hintText: '192.168.0.5'),
        onSubmitted: (v) => Get.back(result: v),
      ),
      actions: (_) => <Widget>[
        Expanded(child: GradientPill(label: 'Join', height: 40, onTap: () => Get.back(result: text.text))),
      ],
    );
    if (address != null && address.trim().isNotEmpty) {
      await _join(() => service.joinAddress(address), address.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final muted = ink.withValues(alpha: 0.6);
    Text note(String s) => Text(s, style: TextStyle(fontSize: 13.5 * scale, color: muted, height: 1.35));
    Widget person(String name) => ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(Icons.person_rounded, color: muted),
          title: Text(name, style: TextStyle(color: ink, fontWeight: FontWeight.w600)),
        );

    return AppSheet(
      title: 'Watch together',
      child: Obx(() {
        switch (service.role.value) {
          case TogetherRole.host:
            return ListView(shrinkWrap: true, children: <Widget>[
              note('Friends on the same Wi-Fi or your hotspot open Toomu → Videos → Watch together and tap your '
                  'phone. Play, pause and seek on any phone and everyone follows.'),
              if (service.addresses.isNotEmpty) ...[
                SizedBox(height: 8 * scale),
                note('If they don\'t see it, they can type: ${service.addresses.join(' or ')}'),
              ],
              SizedBox(height: 12 * scale),
              if (service.friends.isEmpty)
                note('Waiting for friends…')
              else
                for (final f in service.friends) person(f),
              SizedBox(height: 16 * scale),
              GradientPill(label: 'End the room', icon: Icons.close_rounded, onTap: () {
                service.leave();
                Get.back();
              }),
            ]);
          case TogetherRole.guest:
            return ListView(shrinkWrap: true, children: <Widget>[
              note('Watching with ${service.hostName.value ?? 'your friend'}. Play, pause and seek here and everyone '
                  'follows.'),
              SizedBox(height: 8 * scale),
              for (final f in service.friends) person(f),
              SizedBox(height: 16 * scale),
              GradientPill(label: 'Leave', icon: Icons.logout_rounded, onTap: () {
                service.leave();
                Get.back();
              }),
            ]);
          case TogetherRole.none:
            final canHost = widget.fromPlayer && service.canHost;
            return ListView(shrinkWrap: true, children: <Widget>[
              if (widget.fromPlayer) ...[
                if (canHost)
                  GradientPill(
                    label: 'Start a room with this video',
                    icon: Icons.groups_rounded,
                    onTap: () async {
                      await service.startHosting();
                      if (mounted) setState(() {});
                    },
                  )
                else
                  note("This video can't be shared (private folder or a web stream). You can still join a friend."),
                SizedBox(height: 18 * scale),
              ],
              Row(children: <Widget>[
                Expanded(
                  child: Text('Join a friend nearby',
                      style: TextStyle(fontSize: 15 * scale, fontWeight: FontWeight.w700, color: ink)),
                ),
                if (searching)
                  SizedBox.square(dimension: 18 * scale, child: const CircularProgressIndicator(strokeWidth: 2))
                else
                  IconButton(onPressed: _search, tooltip: 'Search again', icon: Icon(Icons.refresh_rounded, color: muted)),
              ]),
              if (searching && rooms == null)
                note('Looking on this Wi-Fi or hotspot…')
              else if (rooms?.isEmpty ?? true)
                note('No rooms found. Both phones need the same Wi-Fi (or one phone\'s hotspot), and your friend '
                    'starts a room from the player.')
              else
                for (final r in rooms!)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    enabled: !joining,
                    leading: Icon(Icons.smartphone_rounded, color: muted),
                    title: Text(r.name, style: TextStyle(color: ink, fontWeight: FontWeight.w600)),
                    subtitle: r.title == null ? null : Text(r.title!, maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: joining ? null : Icon(Icons.chevron_right_rounded, color: muted),
                    onTap: () => _join(() => service.join(r.address, r.port), r.name),
                  ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(onPressed: joining ? null : _typeAddress, child: const Text('Type an address')),
              ),
            ]);
        }
      }),
    );
  }
}
