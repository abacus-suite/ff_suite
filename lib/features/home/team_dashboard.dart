import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/format.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../widgets/common.dart';
import '../../widgets/skeleton.dart';
import '../team/team_live_screen.dart';
import '../team/team_beat_plan_screen.dart';
import '../team/team_target_screen.dart';
import 'manager_cards.dart';
import 'manager_home.dart' show PeopleScreen, workingOnLeave;
import 'team_attendance_screen.dart';

/// The manager's Home when "Team" is chosen: who is in, what the team has done, what needs an eye,
/// and each person to drill into.
class TeamDashboard extends StatefulWidget {
  const TeamDashboard({super.key, this.approvals});

  /// The approvals card, shown just under the attendance card.
  final Widget? approvals;

  @override
  State<TeamDashboard> createState() => _TeamDashboardState();
}

class _TeamDashboardState extends State<TeamDashboard> with WidgetsBindingObserver {
  /// Alerts and figures follow what the team does: read again every two minutes while Home is on screen.
  Timer? _ticker;

  /// Today's figures: the beat plan summary, target and alerts. They never follow the chips on the blue card.
  Map<String, dynamic>? _data;
  Map<String, dynamic>? _todayData;

  /// The team's month-to-date target and what it has achieved; null when the server has none.
  Map<String, dynamic>? _target;

  /// Today's overdue block from the team home call: it does not follow the chips either.
  Map<String, dynamic>? _overdueHome;

  /// The blue card: who was present, late, absent or on leave for the chosen period or day.
  Map<String, dynamic>? _home;
  bool _homeLoading = false;
  String? _homeError;
  bool _loading = true;
  String? _error;

  /// today | yesterday | week | month, or 'date' with [_date] set from the calendar.
  String _period = 'today';
  String? _date;

  static const _periods = [('today', 'Today'), ('yesterday', 'Yesterday'), ('week', 'This week'), ('month', 'This month')];

  @override
  void initState() {
    super.initState();
    Services.refresh.addListener(_quiet);
    WidgetsBinding.instance.addObserver(this);
    _ticker = Timer.periodic(const Duration(minutes: 2), (_) {
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
        _quiet();
        // The cards with their own reads (Tasks assigned by me) follow too.
        AssignedTasksCard.reload();
      }
    });
    _load();
    _loadHome();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _quiet();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    Services.refresh.removeListener(_quiet);
    super.dispose();
  }

  void _quiet() {
    if (!mounted) return;
    if (!_loading) _load(silent: true);
    if (!_homeLoading) _loadHome();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) setState(() => _loading = _data == null);
    try {
      _target = await Services.api.get('/api/v1/team/target') as Map<String, dynamic>;
    } catch (_) {
      // No targets module: the card says so.
    }
    try {
      _overdueHome = await Services.api.get('/api/v1/team/home', query: {'period': 'today'}) as Map<String, dynamic>;
    } catch (_) {
      // No overdue block: the card stays away.
    }
    try {
      final data = await Services.api.get('/api/v1/team/dashboard', query: {'period': 'today'}) as Map<String, dynamic>;
      if (mounted) {
        setState(() {
          _data = data;
          _todayData = data;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Only the blue card reloads when a chip or the calendar is used.
  Future<void> _loadHome() async {
    final period = _period;
    final date = _date;
    setState(() {
      _homeLoading = true;
      _homeError = null;
    });
    try {
      final home = await Services.api.get('/api/v1/team/home', query: {if (date != null) 'date': date else 'period': period})
          as Map<String, dynamic>;
      if (mounted && _period == period && _date == date) setState(() => _home = home);
    } catch (e) {
      if (mounted) setState(() => _homeError = e.toString());
    } finally {
      if (mounted) setState(() => _homeLoading = false);
    }
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date == null ? DateTime.now() : DateTime.parse(_date!),
      firstDate: DateTime(2024),
      lastDate: DateTime.now(),
    );
    if (picked == null) return;
    setState(() {
      _date = fmtDate(picked);
      _period = 'date';
    });
    _loadHome();
  }

  /// A box's number from the team home call, whichever way the server writes it: a number, {count},
  /// {people: [...]} or a list ("leave" may also come as "on_leave"). Null when the call has no such figure.
  int? _homeCount(String key) {
    final att = _home?['attendance'];
    if (att is! Map) return null;
    final raw = att[key] ?? (key == 'leave' ? att['on_leave'] : null);
    // A person on leave who checked in and works is Present only: they come off the On Leave number.
    final off = key == 'leave' ? workingOnLeave(att) : 0;
    final n = switch (raw) {
      num v => v.toInt(),
      List v => v.length,
      Map v => (v['count'] as num?)?.toInt() ?? (v['people'] as List?)?.length,
      _ => null,
    };
    return n == null ? null : (n - off).clamp(0, 1 << 30);
  }

  /// Today's people from the dashboard call: each marked in, out, absent or on leave, with minutes late.
  List<Map<String, dynamic>> get _members =>
      (((_todayData ?? _data)?['members'] as List?) ?? []).whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();

  /// The same rule as the people list: in or out is present, late is any minutes late (also counted as present).
  int _memberCount(String key) => _members.where((m) => switch (key) {
        'present' => m['state'] == 'in' || m['state'] == 'out',
        'late' => ((m['late_minutes'] as num?) ?? 0) > 0,
        'absent' => m['state'] == 'absent',
        _ => m['state'] == 'leave',
      }).length;

  /// Today, when the home call gives no figures, the boxes are counted from today's people instead of showing 0.
  bool get _fromMembers =>
      _period == 'today' && _date == null && _members.isNotEmpty && ['present', 'absent', 'leave'].every((k) => _homeCount(k) == null);

  int _count(String key) => _fromMembers ? _memberCount(key) : (_homeCount(key) ?? 0);

  int get _teamSize {
    final size = (_home?['team_size'] as num?)?.toInt();
    if (size != null && size > 0) return size;
    return _fromMembers ? _members.length : (size ?? 0);
  }

  // ------------------------------------------------------------------ attendance (period chips + team today)
  void _openPeople(String key) {
    // Counted from today's people: their list opens with the same people, so the box and the list agree.
    if (_fromMembers) {
      Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => TeamAttendanceScreen(members: _members, initialTab: key)));
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PeopleScreen(initial: key, period: _period, date: _date)));
  }

  Widget _hero() {
    final team = _teamSize;
    final present = _count('present');
    final late = _count('late');
    final absent = _count('absent');
    final leave = _count('leave');
    final share = team == 0 ? 0.0 : (present / team).clamp(0.0, 1.0).toDouble();
    Widget tile(String label, int value, Color c, String key) => Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => _openPeople(key),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 3),
              padding: const EdgeInsets.symmetric(vertical: 11),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
              child: Column(children: [
                Text('$value', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 20, color: c)),
                Text(label, maxLines: 1, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: c)),
              ]),
            ),
          ),
        );
    // The calendar and the four periods share one line inside the card: each pill takes an equal part of the
    // width and its text shrinks to fit, so nothing runs off the edge or needs a swipe.
    Widget chip(String key, String label) {
      final on = _date == null && _period == key;
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.only(left: 5),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () {
              setState(() {
                _period = key;
                _date = null;
              });
              _loadHome();
            },
            child: Container(
              height: 34,
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(
                color: on ? Colors.white : Colors.white.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Colors.white.withValues(alpha: 0.5)),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label,
                    maxLines: 1,
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w700, color: on ? const Color(0xFF1D4ED8) : Colors.white)),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
            colors: [Color(0xFF1B3A7A), Color(0xFF2563EB), Color(0xFF06B6D4)], begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(26),
        boxShadow: [BoxShadow(color: const Color(0xFF2563EB).withValues(alpha: 0.28), blurRadius: 22, offset: const Offset(0, 10))],
      ),
      child: Column(children: [
        SizedBox(
          height: 34,
          child: Row(children: [
            Padding(
              padding: EdgeInsets.zero,
              child: InkWell(
                onTap: _pickDate,
                borderRadius: BorderRadius.circular(18),
                child: Container(
                  width: 34,
                  decoration: BoxDecoration(
                    color: _date != null ? Colors.white : Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.5)),
                  ),
                  child: Icon(Icons.calendar_month_rounded, size: 18, color: _date != null ? const Color(0xFF1D4ED8) : Colors.white),
                ),
              ),
            ),
            for (final (key, label) in _periods) chip(key, label),
          ]),
        ),
        const SizedBox(height: 12),
        InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => _openPeople('present'),
          child: Row(children: [
            SizedBox(
              width: 96,
              height: 96,
              child: Stack(alignment: Alignment.center, children: [
                SizedBox(
                  width: 96,
                  height: 96,
                  child: CircularProgressIndicator(
                      value: share, strokeWidth: 9, color: Colors.white, backgroundColor: Colors.white.withValues(alpha: 0.22)),
                ),
                Column(mainAxisSize: MainAxisSize.min, children: [
                  Text('$present', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 26, height: 1)),
                  Text('of $team', style: const TextStyle(color: Colors.white, fontSize: 11)),
                ]),
              ]),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_period == 'today' ? 'Your team today' : (_date != null ? 'Your team on $_date' : 'Your team'),
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12.5)),
                const SizedBox(height: 3),
                Text('$present present${_period == 'today' ? ' now' : ''}',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 18)),
                const SizedBox(height: 6),
                Text('$absent absent · $leave on leave', style: const TextStyle(color: Colors.white, fontSize: 12.5)),
              ]),
            ),
            const Icon(Icons.chevron_right_rounded, color: Colors.white),
          ]),
        ),
        const SizedBox(height: 14),
        Row(children: [
          tile('Present', present, AppColors.success, 'present'),
          tile('Late', late, AppColors.warning, 'late'),
          tile('Absent', absent, AppColors.danger, 'absent'),
          tile('On Leave', leave, AppColors.primary, 'leave'),
        ]),
        if (_homeLoading) const Padding(padding: EdgeInsets.only(top: 10), child: LinearProgressIndicator(minHeight: 2)),
        if (_homeError != null && _home == null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_homeError!, style: const TextStyle(color: Colors.white, fontSize: 12)),
          ),
      ]),
    );
  }

  List<Map<String, dynamic>> _list(String key) => (((_todayData ?? _data)?[key] as List?) ?? []).cast<Map<String, dynamic>>();

  String _monthLabel() {
    const m = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
    return m[DateTime.now().month - 1];
  }

  Widget _beatSummary() {
    final today = _todayData ?? _data;
    final t = (today?['totals'] as Map?)?.cast<String, dynamic>() ?? {};
    return BeatPlanSummaryCard(
      planned: (t['planned'] as num?) ?? 0,
      visited: (t['planned_done'] as num?) ?? 0,
      cancelled: (t['cancelled'] as num?) ?? 0,
      onViewAll: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TeamBeatPlanScreen())),
      onOpen: (status) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => TeamBeatPlanScreen(only: status))),
    );
  }

  // ------------------------------------------------------------------ shortcuts
  Widget _shortcuts() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 4, bottom: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFE6F4EA),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFCEEAD6)),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const TeamLiveScreen(startOnMap: true)),
          ),
          child: const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.map_rounded, size: 28, color: Color(0xFF1E8E3E)),
                SizedBox(height: 6),
                Text(
                  'Live map',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13.5,
                    color: Color(0xFF1E293B),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Padding(padding: EdgeInsets.all(40), child: LoadingView());
    if (_error != null && _data == null) {
      return Card(child: ErrorView(message: _error!, onRetry: _load));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _hero(),
      const SizedBox(height: 12),
      if (widget.approvals != null) ...[
        widget.approvals!,
        const SizedBox(height: 12),
      ],
      _beatSummary(),
      TeamTargetCard(
        monthLabel: _monthLabel(),
        data: _target,
        onTap: _target == null ? null : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TeamTargetScreen())),
      ),
      OverdueCard(block: (_overdueHome?['overdue'] as Map?)?.cast<String, dynamic>(), currency: _overdueHome?['currency'] as String?),
      const AssignedTasksCard(),
      WorkAlertsCard(
        members: _members,
        alerts: _list('work_alerts').isNotEmpty
            ? _list('work_alerts')
            : (((_overdueHome?['alerts'] ?? _overdueHome?['work_alerts'] as List?) ?? [])
                .cast<Map<String, dynamic>>()),
      ),
      _shortcuts(),
      // The bar at the bottom floats over the page: leave its height free.
      SizedBox(height: 40 + MediaQuery.of(context).padding.bottom),
    ]);
  }
}

String fmtCompact(num v) {
  final n = v.toDouble();
  if (n >= 10000000) return '${(n / 10000000).toStringAsFixed(1)}Cr';
  if (n >= 100000) return '${(n / 100000).toStringAsFixed(1)}L';
  if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
  return n.toStringAsFixed(0);
}
