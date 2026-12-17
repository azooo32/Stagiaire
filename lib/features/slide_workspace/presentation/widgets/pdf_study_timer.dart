import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Platform colours of the PDF workspace sheets (see "تفاعلات الشاشة").
const _kPurple = Color(0xFF7C5CFC);
const _kSheetBg = Color(0xFF242038);
const _kDanger = Color(0xFFFF3B30);
const _kWarn = Color(0xFFFF9F0A);

/// Student's countdown for finishing a PDF lecture.
///
/// "Enabled" and the duration are kept on the device. While enabled, the
/// countdown starts with the saved duration every time a PDF is opened.
class PdfStudyTimer extends ChangeNotifier {
  static const _enabledKey = 'pdf_study_timer_enabled';
  static const _minutesKey = 'pdf_study_timer_minutes';
  static const int maxMinutes = 12 * 60;

  bool enabled = false;
  int durationMinutes = 60;

  /// Called once when the countdown reaches zero.
  VoidCallback? onFinished;

  DateTime? _endsAt;
  Timer? _ticker;
  bool _disposed = false;

  bool get isRunning => _endsAt != null;

  Duration get remaining {
    final end = _endsAt;
    if (end == null) return Duration.zero;
    final left = end.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// Reads the saved settings and starts the countdown when enabled.
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled = prefs.getBool(_enabledKey) ?? false;
      durationMinutes =
          (prefs.getInt(_minutesKey) ?? 60).clamp(1, maxMinutes);
    } catch (_) {}
    if (_disposed) return;
    if (enabled) {
      start();
    } else {
      notifyListeners();
    }
  }

  void _save() {
    final on = enabled;
    final minutes = durationMinutes;
    unawaited(SharedPreferences.getInstance().then((prefs) async {
      await prefs.setBool(_enabledKey, on);
      await prefs.setInt(_minutesKey, minutes);
    }).catchError((_) {}));
  }

  void setEnabled(bool value) {
    enabled = value;
    if (!value) _stopTicker();
    _save();
    notifyListeners();
  }

  /// Saves [minutes] as the preferred duration and starts counting down.
  void startWith(int minutes) {
    durationMinutes = minutes.clamp(1, maxMinutes);
    enabled = true;
    _save();
    start();
  }

  void start() {
    _endsAt = DateTime.now().add(Duration(minutes: durationMinutes));
    _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    notifyListeners();
  }

  /// Adds time after the end (or to a running countdown).
  void extend(int minutes) {
    final now = DateTime.now();
    final end = _endsAt;
    final base = (end != null && end.isAfter(now)) ? end : now;
    _endsAt = base.add(Duration(minutes: minutes));
    _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    notifyListeners();
  }

  void stop() {
    _stopTicker();
    notifyListeners();
  }

  void _stopTicker() {
    _endsAt = null;
    _ticker?.cancel();
    _ticker = null;
  }

  void _tick() {
    if (_endsAt == null || _disposed) return;
    if (remaining == Duration.zero) {
      _stopTicker();
      notifyListeners();
      onFinished?.call();
    } else {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    super.dispose();
  }

  static String format(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  static String describe(int minutes) {
    final h = minutes ~/ 60;
    final m = minutes % 60;
    if (h == 0) return (m >= 3 && m <= 10) ? '$m دقائق' : '$m دقيقة';
    if (m == 0) return h == 1 ? 'ساعة' : (h == 2 ? 'ساعتان' : '$h ساعات');
    return '$h:${m.toString().padLeft(2, '0')} ساعة';
  }
}

/// Countdown pill shown in the workspace header while the timer runs.
class PdfStudyTimerChip extends StatelessWidget {
  final PdfStudyTimer timer;
  final bool isDark;
  final VoidCallback onTap;

  const PdfStudyTimerChip({
    super.key,
    required this.timer,
    required this.isDark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: timer,
      builder: (context, _) {
        final left = timer.remaining;
        final accent = left.inMinutes < 1
            ? _kDanger
            : (left.inMinutes < 5
                ? _kWarn
                : (isDark ? const Color(0xFF9E86FF) : const Color(0xFF5B35F5)));
        return Tooltip(
          message: 'مؤقت المحاضرة',
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(18),
              child: Container(
                height: 32,
                constraints: const BoxConstraints(minWidth: 78),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: isDark ? 0.18 : 0.10),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: accent.withValues(alpha: 0.45)),
                ),
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.timer_outlined, size: 16, color: accent),
                      const SizedBox(width: 5),
                      Text(
                        PdfStudyTimer.format(left),
                        style: TextStyle(
                          color: accent,
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Dark / light mode row of the PDF "⋮" menu. [onToggle] should close the
/// menu (its colours are fixed while open) and switch the app theme.
class PdfMenuThemeTile extends StatelessWidget {
  final bool isDark;
  final VoidCallback onToggle;

  const PdfMenuThemeTile({
    super.key,
    required this.isDark,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final fg = isDark ? Colors.white : const Color(0xFF151044);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: _kPurple.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(
              isDark ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
              color: _kPurple,
              size: 18,
            ),
          ),
          const SizedBox(width: 10),
          Text(
            'الوضع الداكن',
            style: TextStyle(
              fontFamily: 'Cairo',
              fontWeight: FontWeight.w600,
              fontSize: 13,
              color: fg,
            ),
          ),
          const SizedBox(width: 18),
          const Spacer(),
          _MenuSwitch(
            value: isDark,
            isDark: isDark,
            onChanged: (_) {
              HapticFeedback.selectionClick();
              onToggle();
            },
          ),
        ],
      ),
    );
  }
}

/// Purple switch shared by the "⋮" menu rows.
class _MenuSwitch extends StatelessWidget {
  final bool value;
  final bool isDark;
  final ValueChanged<bool> onChanged;

  const _MenuSwitch({
    required this.value,
    required this.isDark,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Switch(
      value: value,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onChanged: onChanged,
      activeThumbColor: _kPurple,
      activeTrackColor: _kPurple.withValues(alpha: 0.4),
      inactiveThumbColor: isDark ? Colors.white54 : const Color(0xFF9E9EBF),
      inactiveTrackColor: isDark ? Colors.white12 : const Color(0xFFE6E1F3),
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    );
  }
}

/// "مؤقت المحاضرة" row of the PDF "⋮" menu, with an on/off switch.
/// Switching on starts the countdown with the saved duration; off stops it.
class PdfStudyTimerMenuTile extends StatelessWidget {
  final PdfStudyTimer timer;
  final bool isDark;

  const PdfStudyTimerMenuTile({
    super.key,
    required this.timer,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final fg = isDark ? Colors.white : const Color(0xFF151044);
    return ListenableBuilder(
      listenable: timer,
      builder: (context, _) {
        final on = timer.enabled;
        final subtitle = timer.isRunning
            ? 'متبقٍ ${PdfStudyTimer.format(timer.remaining)}'
            : PdfStudyTimer.describe(timer.durationMinutes);
        return Directionality(
          textDirection: TextDirection.rtl,
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: on
                      ? _kPurple.withValues(alpha: 0.15)
                      : fg.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(Icons.timer_outlined,
                    color: on ? _kPurple : fg.withValues(alpha: 0.5),
                    size: 18),
              ),
              const SizedBox(width: 10),
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'مؤقت المحاضرة',
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                      color: fg,
                    ),
                  ),
                  Directionality(
                    textDirection: TextDirection.rtl,
                    child: Text(
                      subtitle,
                      style: TextStyle(
                        fontFamily: 'Cairo',
                        fontSize: 10.5,
                        fontWeight:
                            timer.isRunning ? FontWeight.w700 : FontWeight.w500,
                        color: timer.isRunning
                            ? _kPurple
                            : fg.withValues(alpha: 0.5),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 18),
              const Spacer(),
              _MenuSwitch(
                value: on,
                isDark: isDark,
                onChanged: (value) {
                  HapticFeedback.selectionClick();
                  if (value) {
                    timer.startWith(timer.durationMinutes);
                  } else {
                    timer.setEnabled(false);
                  }
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Settings sheet: enable switch, hours / minutes and start / stop.
Future<void> showPdfStudyTimerSheet(BuildContext context, PdfStudyTimer timer) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => _PdfStudyTimerSheet(timer: timer),
  );
}

class _PdfStudyTimerSheet extends StatefulWidget {
  final PdfStudyTimer timer;
  const _PdfStudyTimerSheet({required this.timer});

  @override
  State<_PdfStudyTimerSheet> createState() => _PdfStudyTimerSheetState();
}

class _PdfStudyTimerSheetState extends State<_PdfStudyTimerSheet> {
  static const _presets = [30, 45, 60, 90, 120];

  late int _hours = widget.timer.durationMinutes ~/ 60;
  late int _minutes = widget.timer.durationMinutes % 60;

  int get _total => _hours * 60 + _minutes;

  void _setTotal(int total) => setState(() {
        _hours = total ~/ 60;
        _minutes = total % 60;
      });

  @override
  Widget build(BuildContext context) {
    final timer = widget.timer;
    return ListenableBuilder(
      listenable: timer,
      builder: (context, _) {
        return Container(
          decoration: const BoxDecoration(
            color: _kSheetBg,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(
              top: BorderSide(color: _kPurple, width: 1.5),
              left: BorderSide(color: _kPurple, width: 1.5),
              right: BorderSide(color: _kPurple, width: 1.5),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black54,
                blurRadius: 20,
                offset: Offset(0, -4),
              ),
            ],
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: SafeArea(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 16),
                        decoration: BoxDecoration(
                          color: Colors.white24,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    _header(context),
                    const SizedBox(height: 16),
                    const Divider(color: Colors.white12, height: 1),
                    const SizedBox(height: 10),
                    _enableTile(timer),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      alignment: Alignment.topCenter,
                      child: timer.enabled
                          ? _picker(context, timer)
                          : const SizedBox(width: double.infinity),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _header(BuildContext context) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: _kPurple.withValues(alpha: 0.2),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.timer_outlined, color: _kPurple, size: 22),
        ),
        const SizedBox(width: 12),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'مؤقت المحاضرة',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              Text(
                'حدّد وقتاً لإنجاز المحاضرة وتابع العدّ التنازلي في الأعلى',
                style: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 12,
                  color: Colors.white60,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close_rounded, color: Colors.white54, size: 20),
        ),
      ],
    );
  }

  Widget _enableTile(PdfStudyTimer timer) {
    final on = timer.enabled;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: on
                  ? _kPurple.withValues(alpha: 0.2)
                  : Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.alarm_rounded,
              color: on ? _kPurple : Colors.white54,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'تفعيل المؤقت',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                Text(
                  'يُحفظ الوقت ويبدأ العدّ تلقائياً كلما فتحت محاضرة',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 11,
                    color: Colors.white54,
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: on,
            onChanged: timer.setEnabled,
            activeThumbColor: _kPurple,
            activeTrackColor: _kPurple.withValues(alpha: 0.4),
            inactiveThumbColor: Colors.white54,
            inactiveTrackColor: Colors.white12,
          ),
        ],
      ),
    );
  }

  Widget _picker(BuildContext context, PdfStudyTimer timer) {
    final canStart = _total > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 14),
        // Clock digits read left-to-right: hours : minutes.
        Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _TimeStepper(
                label: 'ساعة',
                value: _hours,
                onUp: () => setState(() => _hours = (_hours + 1) % 13),
                onDown: () => setState(() => _hours = (_hours + 12) % 13),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 10),
                child: Text(
                  ':',
                  style: TextStyle(
                    color: Colors.white38,
                    fontSize: 34,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              _TimeStepper(
                label: 'دقيقة',
                value: _minutes,
                onUp: () => setState(() => _minutes = (_minutes + 5) % 60),
                onDown: () => setState(() => _minutes = (_minutes + 55) % 60),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final p in _presets)
              _PresetChip(
                label: PdfStudyTimer.describe(p),
                selected: _total == p,
                onTap: () => _setTotal(p),
              ),
          ],
        ),
        const SizedBox(height: 18),
        if (timer.isRunning)
          Row(
            children: [
              Expanded(
                child: _PrimaryButton(
                  icon: Icons.restart_alt_rounded,
                  label: 'إعادة البدء',
                  onPressed: canStart
                      ? () {
                          timer.startWith(_total);
                          Navigator.pop(context);
                        }
                      : null,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _OutlineButton(
                  icon: Icons.stop_rounded,
                  label: 'إيقاف',
                  color: _kDanger,
                  onPressed: () {
                    timer.stop();
                    Navigator.pop(context);
                  },
                ),
              ),
            ],
          )
        else
          _PrimaryButton(
            icon: Icons.play_arrow_rounded,
            label: canStart
                ? 'ابدأ • ${PdfStudyTimer.describe(_total)}'
                : 'اختر وقتاً أولاً',
            onPressed: canStart
                ? () {
                    timer.startWith(_total);
                    Navigator.pop(context);
                  }
                : null,
          ),
      ],
    );
  }
}

class _TimeStepper extends StatelessWidget {
  final String label;
  final int value;
  final VoidCallback onUp;
  final VoidCallback onDown;

  const _TimeStepper({
    required this.label,
    required this.value,
    required this.onUp,
    required this.onDown,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 96,
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            onPressed: () {
              HapticFeedback.selectionClick();
              onUp();
            },
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.keyboard_arrow_up_rounded,
                color: _kPurple, size: 26),
          ),
          Text(
            value.toString().padLeft(2, '0'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 34,
              fontWeight: FontWeight.w800,
              height: 1.1,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          Text(
            label,
            style: const TextStyle(
              fontFamily: 'Cairo',
              color: Colors.white54,
              fontSize: 11,
            ),
          ),
          IconButton(
            onPressed: () {
              HapticFeedback.selectionClick();
              onDown();
            },
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.keyboard_arrow_down_rounded,
                color: _kPurple, size: 26),
          ),
        ],
      ),
    );
  }
}

class _PresetChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _PresetChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? _kPurple.withValues(alpha: 0.25)
                : Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected ? _kPurple : Colors.white12,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontFamily: 'Cairo',
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? Colors.white : Colors.white70,
            ),
          ),
        ),
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  const _PrimaryButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: _kPurple,
        disabledBackgroundColor: Colors.white12,
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white38,
        minimumSize: const Size.fromHeight(48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      icon: Icon(icon, size: 20),
      label: Text(
        label,
        style: const TextStyle(
          fontFamily: 'Cairo',
          fontWeight: FontWeight.bold,
          fontSize: 14,
        ),
      ),
    );
  }
}

class _OutlineButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onPressed;

  const _OutlineButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: color,
        side: BorderSide(color: color.withValues(alpha: 0.6)),
        minimumSize: const Size.fromHeight(48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      icon: Icon(icon, size: 20),
      label: Text(
        label,
        style: const TextStyle(
          fontFamily: 'Cairo',
          fontWeight: FontWeight.bold,
          fontSize: 14,
        ),
      ),
    );
  }
}

/// Shown when the countdown ends. Returns minutes to add, -1 to end the
/// lecture, or null if dismissed.
Future<int?> showPdfStudyTimerFinishedDialog(BuildContext context) {
  HapticFeedback.heavyImpact();
  return showDialog<int>(
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (ctx) => Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Container(
          padding: const EdgeInsets.fromLTRB(22, 24, 22, 18),
          decoration: BoxDecoration(
            color: _kSheetBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: _kPurple, width: 1.5),
            boxShadow: const [
              BoxShadow(color: Colors.black54, blurRadius: 24),
            ],
          ),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: _kWarn.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                      border: Border.all(color: _kWarn.withValues(alpha: 0.5)),
                    ),
                    child: const Icon(Icons.alarm_rounded,
                        color: _kWarn, size: 32),
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'انتهى وقت المحاضرة',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'انتهى الوقت الذي حدّدته. هل تحتاج وقتاً إضافياً؟',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 13,
                    color: Colors.white60,
                  ),
                ),
                const SizedBox(height: 20),
                _PrimaryButton(
                  icon: Icons.more_time_rounded,
                  label: 'أضف 5 دقائق',
                  onPressed: () => Navigator.pop(ctx, 5),
                ),
                const SizedBox(height: 12),
                const Text(
                  'أو أضف وقتاً آخر',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 11,
                    color: Colors.white54,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final m in const [10, 15, 30, 60])
                      _PresetChip(
                        label: PdfStudyTimer.describe(m),
                        selected: false,
                        onTap: () => Navigator.pop(ctx, m),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                _OutlineButton(
                  icon: Icons.logout_rounded,
                  label: 'إنهاء المحاضرة',
                  color: _kDanger,
                  onPressed: () => Navigator.pop(ctx, -1),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
