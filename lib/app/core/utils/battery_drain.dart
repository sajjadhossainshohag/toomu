/// One reading of the battery (Android's BatteryManager through `toomu/diagnostics` `battery`).
class BatterySample {
  const BatterySample({required this.at, this.currentNow, this.chargeCounter, this.level, this.plugged = false});

  final DateTime at;

  /// BATTERY_PROPERTY_CURRENT_NOW as the phone reports it: µA on most phones, mA on some, negative or positive
  /// while discharging depending on the maker; 0 or Long.MIN_VALUE when it doesn't know.
  final int? currentNow;

  /// BATTERY_PROPERTY_CHARGE_COUNTER: what is left, in µAh (mAh on a few phones).
  final int? chargeCounter;

  /// Battery level in %.
  final int? level;

  /// On a charger (USB, AC, wireless, dock): the drain means nothing then.
  final bool plugged;

  factory BatterySample.fromMap(Map<Object?, Object?>? m, DateTime at) => BatterySample(
        at: at,
        currentNow: (m?['currentNow'] as num?)?.toInt(),
        chargeCounter: (m?['chargeCounter'] as num?)?.toInt(),
        level: (m?['level'] as num?)?.toInt(),
        plugged: ((m?['plugged'] as num?)?.toInt() ?? 0) != 0,
      );

  /// The current drawn in mA, whatever unit and sign the phone uses (null when unknown). A phone draws well
  /// under 20 A, so a larger number is µA; a phone reporting µA below 20 mA would be misread, but nothing
  /// playing video draws that little.
  double? get currentMa {
    final c = currentNow;
    if (c == null || c == 0 || c <= -0x7fffffff || c >= 0x7fffffff) return null;
    final a = c.abs();
    return a > 20000 ? a / 1000 : a.toDouble();
  }

  /// What is left in mAh (null when unknown).
  double? get chargeMah {
    final c = chargeCounter;
    if (c == null || c <= 0 || c >= 0x7fffffff) return null;
    return c >= 100000 ? c / 1000 : c.toDouble();
  }

  /// The battery's full charge in mAh, from what is left at this level.
  double? get fullMah {
    final mah = chargeMah, pct = level;
    if (mah == null || pct == null || pct < 5 || pct > 100) return null;
    return mah * 100 / pct;
  }
}

/// The battery drain while a video plays, over one health-line interval: samples taken every ~30 s while it
/// plays, averaged into mA and % of the battery per hour; "charging" when it was on a charger meanwhile.
class BatteryDrain {
  final _currents = <double>[];
  bool _charging = false;
  double? _fullMah;
  BatterySample? _last;
  double _counterMah = 0;
  Duration _counterTime = Duration.zero;

  /// Two readings further apart than this (a pause in between) aren't used for the charge counter's drop.
  static const maxGap = Duration(seconds: 90);

  void add(BatterySample s) {
    final last = _last;
    _last = s;
    if (s.plugged) {
      _charging = true;
      return;
    }
    _fullMah = s.fullMah ?? _fullMah;
    final ma = s.currentMa;
    if (ma != null) _currents.add(ma);
    final now = s.chargeMah, before = last?.chargeMah;
    final gap = last == null ? null : s.at.difference(last.at);
    if (now != null && before != null && !last!.plugged && gap != null && gap > Duration.zero && gap <= maxGap) {
      _counterMah += before - now;
      _counterTime += gap;
    }
  }

  /// Average current in mA: the phone's own current readings, else the charge counter's drop over time.
  double? get averageMa {
    if (_currents.isNotEmpty) return _currents.reduce((a, b) => a + b) / _currents.length;
    if (_counterTime >= const Duration(minutes: 1) && _counterMah > 0) {
      return _counterMah / (_counterTime.inMicroseconds / Duration.microsecondsPerHour);
    }
    return null;
  }

  /// "battery 412 mA (9.8%/h)", "battery 412 mA" (capacity unknown), "battery charging", or null (no readings).
  String? line() {
    if (_charging) return 'battery charging';
    final ma = averageMa;
    if (ma == null) return null;
    final full = _fullMah;
    final perHour = full == null || full <= 0 ? '' : ' (${(ma * 100 / full).toStringAsFixed(1)}%/h)';
    return 'battery ${ma.round()} mA$perHour';
  }

  void reset() {
    _currents.clear();
    _charging = false;
    _last = null;
    _counterMah = 0;
    _counterTime = Duration.zero;
  }
}
