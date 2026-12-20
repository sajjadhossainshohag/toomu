import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../core/theme/brand_colors.dart';
import '../../../core/theme/color_constants.dart';
import '../../../core/theme/design_metrics.dart';
import '../../../core/utils/formatters.dart';
import '../../../services/audio_player_service.dart';
import '../../../services/jora_speaker_service.dart';
import '../../../widgets/app_dialog.dart';
import '../../../widgets/app_snackbar.dart';
import '../../../widgets/gradient_pill.dart';
import '../../../widgets/option_sheet.dart';
import '../../../widgets/outline_pill.dart';
import '../../../widgets/round_icon_button.dart';
import '../../watch_together/room.dart';
import '../speaker_session.dart';
import '../speaker_sync.dart';

/// Jora Speaker: start a room with the music player's song (from the player or the Music tab), join a friend's room nearby; in a room, the
/// host plays, pauses and gives each phone a side, a friend's phone shows what it plays.
class JoraSpeakerSheet extends StatefulWidget {
  const JoraSpeakerSheet({required this.fromPlayer, super.key});

  final bool fromPlayer;

  static Future<void> show({bool fromPlayer = false}) =>
      Get.bottomSheet<void>(JoraSpeakerSheet(fromPlayer: fromPlayer), isScrollControlled: true);

  @override
  State<JoraSpeakerSheet> createState() => _JoraSpeakerSheetState();
}

class _JoraSpeakerSheetState extends State<JoraSpeakerSheet> {
  final service = JoraSpeakerService.to;
  List<FoundRoom>? rooms;
  bool searching = false, joining = false, starting = false;

  @override
  void initState() {
    super.initState();
    if (service.role.value == SpeakerRole.none) _search();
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
      showSnack('Jora Speaker', "Joined $who's speaker");
    } else {
      showSnack('Jora Speaker', "Couldn't join. Both phones must be on the same Wi-Fi or hotspot.");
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

  Future<void> _start() async {
    setState(() => starting = true);
    await service.startHosting();
    if (mounted) setState(() => starting = false);
  }

  @override
  Widget build(BuildContext context) {
    return AppSheet(
      title: 'Jora Speaker',
      trailing: Icon(Icons.speaker_group_rounded, color: BrandColors.of(context).primary),
      child: Obx(() => switch (service.role.value) {
            SpeakerRole.host => _HostView(service: service),
            SpeakerRole.guest => _GuestView(service: service),
            SpeakerRole.none => _lobby(context),
          }),
    );
  }

  Widget _lobby(BuildContext context) {
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final muted = ink.withValues(alpha: 0.6);
    return ListView(shrinkWrap: true, children: <Widget>[
      _note(context, 'Phones on the same Wi-Fi (or one phone\'s hotspot) play the same song at the same moment, '
          'as one loud speaker. With two phones, one can play the left side and the other the right.'),
      SizedBox(height: 14 * scale),
      // From the Music tab too: it is where people look for it.
      if (service.canHost) ...[
        GradientPill(
          label: 'Start with this song',
          icon: Icons.speaker_group_rounded,
          busy: starting,
          onTap: starting ? null : _start,
        ),
        if (!widget.fromPlayer) ...[
          SizedBox(height: 6 * scale),
          _note(context, 'In the player: ${AudioPlayerService.to.current?.title ?? ''}'),
        ],
      ] else
        _note(context, "Play a song saved on this phone to share it (YouTube songs can't be shared). You can "
            'still join a friend.'),
      SizedBox(height: 18 * scale),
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
        _note(context, 'Looking on this Wi-Fi or hotspot…')
      else if (rooms?.isEmpty ?? true)
        _note(context, 'No speakers found. Both phones need the same Wi-Fi (or one phone\'s hotspot), and your '
            'friend starts Jora Speaker with a song.')
      else
        for (final r in rooms!)
          ListTile(
            contentPadding: EdgeInsets.zero,
            enabled: !joining,
            leading: Icon(Icons.speaker_rounded, color: muted),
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
}

Widget _note(BuildContext context, String s) => Text(
      s,
      style: TextStyle(
        fontSize: 13.5 * context.scale,
        color: ColorConstants.textOn(context.isDark).withValues(alpha: 0.6),
        height: 1.35,
      ),
    );

/// The host: the room's song with its controls, the phones and their sides, and ending the room.
class _HostView extends StatelessWidget {
  const _HostView({required this.service});

  final JoraSpeakerService service;

  @override
  Widget build(BuildContext context) => Obx(() => _build(context));

  Widget _build(BuildContext context) {
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final members = service.members;
    final stereo = members.length == 2 &&
        members.first.channel == SpeakerChannel.left &&
        members.last.channel == SpeakerChannel.right;
    final split = members.any((m) => m.channel != SpeakerChannel.both);
    return ListView(shrinkWrap: true, children: <Widget>[
      _NowPlaying(service: service),
      SizedBox(height: 16 * scale),
      Text('Phones', style: TextStyle(fontSize: 15 * scale, fontWeight: FontWeight.w700, color: ink)),
      SizedBox(height: 4 * scale),
      for (final m in members) _MemberRow(member: m, onChannel: (c) => service.setChannel(m.id, c)),
      if (members.length < 2)
        Padding(
          padding: EdgeInsets.only(top: 4 * scale),
          child: _note(
              context,
              'Waiting for friends… They open Toomu → Music → Jora Speaker on the same Wi-Fi or your hotspot'
              '${service.addresses.isEmpty ? '.' : ', or type ${service.addresses.join(' or ')}.'}'),
        ),
      SizedBox(height: 12 * scale),
      if (service.canStereo && !stereo)
        GradientPill(
          label: 'Stereo: this phone Left, friend Right',
          icon: Icons.surround_sound_rounded,
          onTap: service.stereo,
        )
      else if (split)
        OutlinePill(label: 'Every phone plays both sides', icon: Icons.speaker_rounded, onTap: service.allBoth),
      SizedBox(height: 12 * scale),
      _FineTune(service: service),
      SizedBox(height: 16 * scale),
      OutlinePill(
        label: 'End Jora Speaker',
        icon: Icons.close_rounded,
        tone: ColorConstants.error,
        onTap: () {
          service.leave();
          Get.back();
        },
      ),
    ]);
  }
}

/// A friend's phone: what plays, whose room it is, its side, and leaving.
class _GuestView extends StatelessWidget {
  const _GuestView({required this.service});

  final JoraSpeakerService service;

  @override
  Widget build(BuildContext context) => Obx(() => _build(context));

  Widget _build(BuildContext context) {
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final brand = BrandColors.of(context);
    final side = service.channel.value;
    final problem = service.reconnecting.value
        ? 'Connection lost, reconnecting to ${service.hostName.value ?? 'the host'}…'
        : service.problem.value;
    final playing = service.timeline.value?.playing ?? false;
    return ListView(shrinkWrap: true, children: <Widget>[
      _SongCard(
        title: service.title.value ?? 'Waiting for the song…',
        line: 'Playing with ${service.hostName.value ?? 'your friend'}',
        icon: playing ? Icons.graphic_eq_rounded : Icons.pause_rounded,
      ),
      SizedBox(height: 14 * scale),
      Row(children: <Widget>[
        Icon(_channelIcon(side), color: brand.primary, size: 28 * scale),
        SizedBox(width: 12 * scale),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            Text(
              side == SpeakerChannel.both ? 'This phone plays both sides' : 'This phone plays the ${side.label.toLowerCase()} side',
              style: TextStyle(fontSize: 15 * scale, fontWeight: FontWeight.w700, color: ink),
            ),
            SizedBox(height: 2 * scale),
            Text(
              problem ?? (playing ? describeSync(service.errorMs.value) : 'Paused by ${service.hostName.value ?? 'the host'}'),
              style: TextStyle(fontSize: 13 * scale, color: problem != null ? ColorConstants.error : ink.withValues(alpha: 0.6)),
            ),
          ]),
        ),
      ]),
      if (service.friends.isNotEmpty) ...[
        SizedBox(height: 10 * scale),
        _note(context, 'Also playing: ${service.friends.join(', ')}'),
      ],
      SizedBox(height: 12 * scale),
      _FineTune(service: service),
      SizedBox(height: 8 * scale),
      _note(context, 'Keep Toomu open on this phone while it plays.'),
      SizedBox(height: 16 * scale),
      OutlinePill(
        label: 'Leave',
        icon: Icons.logout_rounded,
        onTap: () {
          service.leave();
          Get.back();
        },
      ),
    ]);
  }
}

IconData _channelIcon(SpeakerChannel c) => switch (c) {
      SpeakerChannel.both => Icons.speaker_rounded,
      SpeakerChannel.left => Icons.west_rounded,
      SpeakerChannel.right => Icons.east_rounded,
    };

class _SongCard extends StatelessWidget {
  const _SongCard({required this.title, required this.line, required this.icon, this.child});

  final String title, line;
  final IconData icon;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final dark = context.isDark;
    final ink = ColorConstants.textOn(dark);
    final brand = BrandColors.of(context);
    return Container(
      padding: EdgeInsets.all(14 * scale),
      decoration: BoxDecoration(
        color: ColorConstants.groupOn(dark),
        borderRadius: BorderRadius.circular(20 * scale),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
        Row(children: <Widget>[
          Container(
            width: 44 * scale,
            height: 44 * scale,
            decoration: BoxDecoration(gradient: brand.pillGradient, borderRadius: BorderRadius.circular(12 * scale)),
            child: Icon(icon, color: ColorConstants.white, size: 24 * scale),
          ),
          SizedBox(width: 12 * scale),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15.5 * scale, fontWeight: FontWeight.w700, color: ink)),
              SizedBox(height: 2 * scale),
              Text(line, style: TextStyle(fontSize: 12.5 * scale, color: ink.withValues(alpha: 0.6))),
            ]),
          ),
        ]),
        ?child,
      ]),
    );
  }
}

/// The host's song, with a seek bar and previous / play / next for every phone.
class _NowPlaying extends StatefulWidget {
  const _NowPlaying({required this.service});

  final JoraSpeakerService service;

  @override
  State<_NowPlaying> createState() => _NowPlayingState();
}

class _NowPlayingState extends State<_NowPlaying> {
  Timer? _tick;
  double? _drag;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted && _drag == null) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.service;
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final time = TextStyle(
      fontSize: 12 * scale,
      fontWeight: FontWeight.w600,
      color: ink.withValues(alpha: 0.55),
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    return Obx(() {
      final playing = s.timeline.value?.playing ?? false;
      final total = s.duration.inMilliseconds.toDouble();
      final pos = _drag ?? s.position.inMilliseconds.clamp(0, total > 0 ? total : 0).toDouble();
      return _SongCard(
        title: s.title.value ?? '',
        line: 'Song ${s.index.value + 1} of ${s.count.value} · ${s.members.length} '
            '${s.members.length == 1 ? 'phone' : 'phones'}',
        icon: playing ? Icons.graphic_eq_rounded : Icons.pause_rounded,
        child: Column(children: <Widget>[
          SizedBox(height: 4 * scale),
          Slider(
            value: total <= 0 ? 0 : pos,
            max: total <= 0 ? 1 : total,
            onChanged: total <= 0 ? null : (v) => setState(() => _drag = v),
            onChangeEnd: total <= 0
                ? null
                : (v) {
                    s.seek(Duration(milliseconds: v.round()));
                    setState(() => _drag = null);
                  },
          ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 12 * scale),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: <Widget>[
              Text(Formatters.duration(Duration(milliseconds: pos.round())), style: time),
              Text(Formatters.duration(s.duration), style: time),
            ]),
          ),
          SizedBox(height: 6 * scale),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: <Widget>[
            RoundIconButton(icon: Icons.skip_previous_rounded, size: 48, iconSize: 30, onTap: s.previous, tooltip: 'Previous'),
            RoundIconButton(
              icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 60,
              iconSize: 34,
              filled: true,
              onTap: s.togglePlay,
              tooltip: playing ? 'Pause for everyone' : 'Play for everyone',
            ),
            RoundIconButton(icon: Icons.skip_next_rounded, size: 48, iconSize: 30, onTap: s.next, tooltip: 'Next'),
          ]),
        ]),
      );
    });
  }
}

/// One phone: its name, how in step it is, and its side.
class _MemberRow extends StatelessWidget {
  const _MemberRow({required this.member, required this.onChannel});

  final SpeakerMember member;
  final ValueChanged<SpeakerChannel> onChannel;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final muted = ink.withValues(alpha: 0.6);
    final refused = member.plays != member.channel;
    final status = refused ? "Plays both sides: its player can't play one" : describeSync(member.errorMs);
    final picker = _ChannelPicker(selected: member.channel, onSelect: onChannel);
    final name = Row(children: <Widget>[
      Icon(member.isHost ? Icons.smartphone_rounded : Icons.phone_android_rounded, color: muted, size: 22 * scale),
      SizedBox(width: 10 * scale),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
          Text(member.isHost ? '${member.name} (this phone)' : member.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 14 * scale, color: ink, fontWeight: FontWeight.w600)),
          Text(status,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12 * scale, color: refused ? ColorConstants.warning : muted)),
        ]),
      ),
    ]);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 6 * scale),
      // A narrow sheet puts the sides under the name; a wide one (landscape, Windows) beside it.
      child: LayoutBuilder(
        builder: (_, c) => c.maxWidth < 420 * scale
            ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
                name,
                SizedBox(height: 6 * scale),
                picker,
              ])
            : Row(children: <Widget>[
                Expanded(child: name),
                SizedBox(width: 12 * scale),
                SizedBox(width: 220 * scale, child: picker),
              ]),
      ),
    );
  }
}

/// Both / Left / Right, as small pills.
class _ChannelPicker extends StatelessWidget {
  const _ChannelPicker({required this.selected, required this.onSelect});

  final SpeakerChannel selected;
  final ValueChanged<SpeakerChannel> onSelect;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final dark = context.isDark;
    final ink = ColorConstants.textOn(dark);
    final brand = BrandColors.of(context);
    return Row(children: <Widget>[
      for (final c in SpeakerChannel.values) ...<Widget>[
        if (c != SpeakerChannel.both) SizedBox(width: 6 * scale),
        Expanded(
          child: Semantics(
            button: true,
            selected: c == selected,
            label: '${c.label} side',
            child: GestureDetector(
              onTap: () => onSelect(c),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                height: 34 * scale,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  gradient: c == selected ? brand.pillGradient : null,
                  color: c == selected ? null : ColorConstants.groupOn(dark),
                  borderRadius: BorderRadius.circular(10 * scale),
                ),
                child: Text(
                  c.label,
                  style: TextStyle(
                    fontSize: 13 * scale,
                    fontWeight: FontWeight.w600,
                    color: c == selected ? ColorConstants.white : ink.withValues(alpha: 0.7),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ]);
  }
}

/// For a phone whose speaker is a little behind or ahead of the others (its player can't know every delay).
class _FineTune extends StatelessWidget {
  const _FineTune({required this.service});

  final JoraSpeakerService service;

  @override
  Widget build(BuildContext context) => Obx(() => _build(context));

  Widget _build(BuildContext context) {
    final scale = context.scale;
    final ink = ColorConstants.textOn(context.isDark);
    final ms = service.delayMs.value;
    return Row(children: <Widget>[
      Expanded(
        child: Text(
          ms == 0 ? 'This phone sounds early or late?' : 'This phone: ${ms > 0 ? '+' : ''}$ms ms',
          style: TextStyle(fontSize: 13.5 * scale, color: ink.withValues(alpha: 0.7)),
        ),
      ),
      RoundIconButton(icon: Icons.remove_rounded, size: 36, onTap: () => service.nudge(-10), tooltip: 'Sound 10 ms earlier'),
      SizedBox(width: 8 * scale),
      RoundIconButton(icon: Icons.add_rounded, size: 36, onTap: () => service.nudge(10), tooltip: 'Sound 10 ms later'),
    ]);
  }
}
