import 'package:flutter/material.dart';

import '../../core/format.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../widgets/common.dart';
import '../../widgets/skeleton.dart';
import 'manager_home.dart' show OverdueScreen;
import '../approvals/approvals_screen.dart';
import '../tasks/tasks_screen.dart';
import '../team/team_beat_plan_screen.dart';

Widget _shell(String title, IconData icon, Widget child, {Widget? trailing}) => Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [BoxShadow(color: const Color(0xFF1B3A7A).withValues(alpha: 0.06), blurRadius: 12, offset: const Offset(0, 4))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 19, color: AppColors.primary),
          const SizedBox(width: 8),
          Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15.5))),
          if (trailing != null) trailing,
        ]),
        const SizedBox(height: 12),
        child,
      ]),
    );

/// Team Target, month to date: bottles and outlets onboarded against the month's target. Tap for the
/// month / week view by employee and each person's share.
///
/// Reads `/api/v1/team/target` (`bottles`, `bottle_target`, `outlets`, `outlet_target`).
class TeamTargetCard extends StatelessWidget {
  const TeamTargetCard({
    super.key,
    required this.monthLabel,
    required this.data,
    this.onTap,
  });

  final String monthLabel;

  /// The server's answer, or null when it could not be loaded.
  final Map<String, dynamic>? data;
  final VoidCallback? onTap;

  static String _qty(num v) => v.round().toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

  Widget _bar(String label, int actual, int target, String unit) {
    // The figure is the real one (125% stays 125%); only the bar stops at full.
    final ratio = target == 0 ? 0.0 : actual / target;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
          Text(target == 0 ? 'No target' : '${(ratio * 100).round()}%',
              style: const TextStyle(fontWeight: FontWeight.w900, color: AppColors.warning)),
        ]),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
              value: ratio.clamp(0.0, 1.0).toDouble(),
              minHeight: 9,
              color: ratio >= 1 ? AppColors.success : AppColors.warning,
              backgroundColor: AppColors.border),
        ),
        const SizedBox(height: 3),
        Text('${_qty(actual)} of ${_qty(target)} $unit', style: const TextStyle(fontSize: 11.5, color: AppColors.muted)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = data;
    final title = 'Team Target – $monthLabel\n(month to date)';
    if (t == null) {
      return _shell(
        'Team Target – $monthLabel',
        Icons.track_changes_rounded,
        const Text('No team target has been set for this month yet. Set one from Tasks → Assign → Assign Target.',
            style: TextStyle(fontSize: 12, color: AppColors.muted)),
      );
    }
    int n(String key) => ((t[key] as num?) ?? 0).toInt();
    return InkWell(
      borderRadius: BorderRadius.circular(22),
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          boxShadow: [BoxShadow(color: const Color(0xFF1B3A7A).withValues(alpha: 0.06), blurRadius: 12, offset: const Offset(0, 4))],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.track_changes_rounded, size: 20, color: AppColors.danger),
            const SizedBox(width: 8),
            Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14.5, height: 1.25))),
            if (onTap != null) const Icon(Icons.chevron_right_rounded, color: AppColors.muted),
          ]),
          const SizedBox(height: 12),
          _bar('No. of bottles', n('bottles'), n('bottle_target'), 'bottles'),
          _bar('No. of outlets onboarded', n('outlets'), n('outlet_target'), 'outlets'),
        ]),
      ),
    );
  }
}

/// Planned / Visited / Pending / Cancelled for the team's beat plans, with a way in to who owes what.
class BeatPlanSummaryCard extends StatelessWidget {
  const BeatPlanSummaryCard(
      {super.key, required this.planned, required this.visited, required this.cancelled, this.onViewAll, this.onOpen});

  final num planned;
  final num visited;
  final num cancelled;
  final VoidCallback? onViewAll;

  /// A box was tapped: 'planned', 'visited', 'pending' or 'cancelled'. Each opens only its own list.
  final void Function(String status)? onOpen;

  @override
  Widget build(BuildContext context) {
    final pending = (planned - visited - cancelled).clamp(0, double.infinity);
    Widget tile(String label, num v, Color c) {
      final pct = planned <= 0 ? 0 : (v / planned * 100).round();
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onOpen == null ? null : () => onOpen!(label.toLowerCase()),
          child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 3),
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
          decoration: BoxDecoration(color: c.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(14)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Align(alignment: Alignment.centerRight, child: Text('$pct%', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: c))),
            Text('$v', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 20, color: Color(0xFF0F172A))),
            Text(label, style: const TextStyle(fontSize: 11, color: Color(0xFF334155))),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(value: planned <= 0 ? 0 : (v / planned).clamp(0, 1).toDouble(), minHeight: 3, backgroundColor: Colors.white, color: c),
            ),
          ]),
          ),
        ),
      );
    }

    return _shell(
      'Team Beat Plan Summary',
      Icons.fact_check_rounded,
      Row(children: [
        tile('Planned', planned, AppColors.primary),
        tile('Visited', visited, AppColors.success),
        tile('Pending', pending, AppColors.warning),
        tile('Cancelled', cancelled, AppColors.danger),
      ]),
      trailing: onViewAll == null ? null : TextButton(onPressed: onViewAll, child: const Text('View All')),
    );
  }
}

/// Money the team's outlets and distributors still owe, past due. The figures are the server's `overdue` block
/// of `/api/v1/team/home` (`total`, `outlet`, `distributor` and the `items` behind them).
class OverdueCard extends StatelessWidget {
  const OverdueCard({super.key, required this.block, required this.currency});

  final Map<String, dynamic>? block;
  final String? currency;

  @override
  Widget build(BuildContext context) {
    final o = block;
    if (o == null) return const SizedBox.shrink();
    final items = ((o['items'] as List?) ?? []).cast<Map<String, dynamic>>();
    // A figure opens its own list only; the rest of the card opens both.
    void open(String? kind) => Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => OverdueScreen(items: items, currency: currency, only: kind)));
    Widget part(String label, num? v, Color c, IconData icon, String kind) => Expanded(
          child: GestureDetector(
          onTap: () => open(kind),
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 3),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: c.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(14)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(icon, size: 16, color: c),
              const SizedBox(height: 4),
              FittedBox(child: Text(fmtMoney(v ?? 0, currency), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15, color: Color(0xFF0F172A)))),
              Text(label, style: const TextStyle(fontSize: 11, color: Color(0xFF334155))),
            ]),
          )),
        );
    return InkWell(
      borderRadius: BorderRadius.circular(22),
      onTap: () => open(null),
      child: _shell(
        'Overdue',
        Icons.receipt_long_rounded,
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(fmtMoney(o['total'] as num?, currency),
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 24, color: AppColors.danger)),
            ),
            const Icon(Icons.chevron_right_rounded, size: 18, color: Color(0xFF334155)),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            part('Outlet overdue', o['outlet'] as num?, AppColors.primary, Icons.storefront_rounded, 'outlet'),
            part('Distributor overdue', o['distributor'] as num?, AppColors.warning, Icons.local_shipping_rounded, 'distributor'),
          ]),
        ]),
      ),
    );
  }
}

/// The tasks the manager has given out: three open ones on Home, and Pending / Done / Overdue each open the full list.
class AssignedTasksCard extends StatefulWidget {
  const AssignedTasksCard({super.key});

  static final _tick = ValueNotifier<int>(0);

  /// Reads the tasks again (Manager Home calls it every two minutes).
  static void reload() => _tick.value++;

  @override
  State<AssignedTasksCard> createState() => _AssignedTasksCardState();
}

class _AssignedTasksCardState extends State<AssignedTasksCard> {
  List<Map<String, dynamic>>? _tasks;

  @override
  void initState() {
    super.initState();
    // Home's refresh (pull, tab change, the two-minute tick) also reads the tasks again.
    Services.refresh.addListener(_load);
    AssignedTasksCard._tick.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    AssignedTasksCard._tick.removeListener(_load);
    Services.refresh.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final d = await Services.api.get('/api/v1/tasks', query: {'scope': 'team'}) as Map<String, dynamic>;
      if (mounted) setState(() => _tasks = ((d['tasks'] as List?) ?? []).cast<Map<String, dynamic>>());
    } catch (_) {
      if (mounted) setState(() => _tasks = const []);
    }
  }


  @override
  Widget build(BuildContext context) {
    final all = _tasks;
    if (all == null || all.isEmpty) return const SizedBox.shrink();
    final pending = all.where(_isPending).length;
    final done = all.where(_isDone).length;
    final overdue = all.where(_isOverdue).length;
    // Only three on Home: overdue first, then pending.
    final shown = [...all.where(_isOverdue), ...all.where((t) => _isPending(t) && !_isOverdue(t))].take(3).toList();
    Future<void> openList(String status) async {
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => AssignedTasksScreen(initial: status)));
      _load();
    }

    Widget chip(String key, String label, int n) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: ActionChip(
            label: Text('$label $n', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            visualDensity: VisualDensity.compact,
            onPressed: () => openList(key),
          ),
        );
    Color colour(Map<String, dynamic> t) => _isOverdue(t) ? AppColors.danger : _isDone(t) ? AppColors.success : AppColors.warning;
    String status(Map<String, dynamic> t) => _isOverdue(t) ? 'Overdue' : _isDone(t) ? 'Done' : 'Pending';
    void openTasks() => openList('all');
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [chip('pending', 'Pending', pending), chip('done', 'Done', done), chip('overdue', 'Overdue', overdue)]),
        for (final t in shown)
          InkWell(
            onTap: () async {
              await Navigator.of(context).push(MaterialPageRoute(builder: (_) => TaskDetailScreen(task: t, canAct: false)));
              _load();
            },
            child: Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border(left: BorderSide(color: colour(t), width: 3), top: const BorderSide(color: AppColors.border), right: const BorderSide(color: AppColors.border), bottom: const BorderSide(color: AppColors.border)),
              ),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${t['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
                    Text(
                        [
                          'To: ${t['employee'] is Map ? (t['employee'] as Map)['name'] : t['employee'] ?? t['to'] ?? ''}',
                          _dueOf(t) != null ? 'due ${_dueOf(t)}' : 'no due date',
                        ].join(' · '),
                        style: const TextStyle(fontSize: 11, color: AppColors.muted)),
                  ]),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: colour(t), borderRadius: BorderRadius.circular(12)),
                  child: Text(status(t), style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: Colors.white)),
                ),
              ]),
            ),
          ),
        if (shown.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('Nothing here.', style: TextStyle(color: AppColors.muted))),
        const SizedBox(height: 4),
        InkWell(
          onTap: openTasks,
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 4, vertical: 10),
            child: Row(children: [
              Expanded(child: Text('View all tasks', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5))),
              Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.muted),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// Work alerts for the team: things that need a manager's hand, each with the people involved.
///
/// Reads `work_alerts` from the team dashboard: a list of `{key, title, people: [name…], count}`.
class WorkAlertsCard extends StatelessWidget {
  const WorkAlertsCard({super.key, required this.alerts, this.members = const []});

  final List<Map<String, dynamic>> alerts;

  /// Today's team, so an alert's people can be called.
  final List<Map<String, dynamic>> members;

  static (IconData, Color, Color) _style(String k) => switch (k) {
        'beat_not_planned' => (
            Icons.calendar_month_rounded,
            const Color(0xFF1D4ED8),
            const Color(0xFFEFF6FF)
          ),
        'not_punched_in' || 'not_checked_in' => (
            Icons.login_rounded,
            const Color(0xFFDC2626),
            const Color(0xFFFEF2F2)
          ),
        'beat_not_selected' => (
            Icons.route_rounded,
            const Color(0xFF1D4ED8),
            const Color(0xFFEFF6FF)
          ),
        'missed_checkout' => (
            Icons.access_time_rounded,
            const Color(0xFFD97706),
            const Color(0xFFFFFBEB)
          ),
        'expenses_not_sent' => (
            Icons.receipt_long_rounded,
            const Color(0xFFEA580C),
            const Color(0xFFFFF7ED)
          ),
        _ => (
            Icons.notifications_active_rounded,
            AppColors.primary,
            AppColors.primary.withValues(alpha: 0.1)
          ),
      };

  @override
  Widget build(BuildContext context) {
    if (alerts.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(left: 4, bottom: 8, top: 4),
          child: Text(
            'Alerts',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 16,
              color: Color(0xFF0F172A),
            ),
          ),
        ),
        for (final a in alerts) ...[
          Builder(builder: (context) {
            final (icon, color, bg) = _style('${a['key']}');
            final people = ((a['people'] as List?) ?? (a['names'] as List?) ?? []).cast<dynamic>();
            final count = (a['count'] as num?)?.toInt() ?? people.length;
            final key = '${a['key']}';
            return Container(
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.border.withValues(alpha: 0.6)),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF1B3A7A).withValues(alpha: 0.04),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () {
                    if (key != 'expenses_not_sent' && people.isNotEmpty) {
                      // Every people alert opens the people concerned, with a call button.
                      Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => AlertPeopleScreen(title: '${a['title']}', people: people, members: [
                                // The numbers sent with the alert come first; the dashboard's team fills the rest.
                                ...((a['contacts'] as List?) ?? const []).whereType<Map>().map((m) => m.cast<String, dynamic>()),
                                ...members,
                              ])));
                    } else if (key == 'beat_not_planned' || key == 'beat_not_selected') {
                      Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const TeamBeatPlanScreen()),
                      );
                    } else if (key == 'expenses_not_sent') {
                      Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const ApprovalsScreen(start: 'expenses')),
                      );
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: bg,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(icon, size: 22, color: color),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${a['title']}',
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                          const SizedBox(height: 2),
                          Text(people.isEmpty ? 'No members' : people.map((p) => p is Map ? '${p['name']}' : '$p').join(', '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12, color: AppColors.muted)),
                        ]),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: Text('$count',
                            style: const TextStyle(
                                fontSize: 11.5, color: Colors.white, fontWeight: FontWeight.w900)),
                      ),
                    ]),
                  ),
                ),
              ),
            );
          }),
        ],
      ],
    );
  }
}

// ------------------------------------------------------------------ tasks assigned by me

/// The due date as "06 Oct", from whichever field the server uses for it.
String? _dueOf(Map<String, dynamic> t) {
  final raw = t['due'] ?? t['due_date'] ?? t['date_deadline'] ?? t['deadline'];
  if (raw == null || '$raw'.isEmpty || raw == false) return null;
  final d = DateTime.tryParse('$raw'.replaceFirst(' ', 'T'));
  if (d == null) return '$raw';
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day.toString().padLeft(2, '0')} ${months[d.month - 1]}';
}

bool _isDone(Map<String, dynamic> t) => t['state'] == 'done';
bool _isOverdue(Map<String, dynamic> t) => !_isDone(t) && t['is_overdue'] == true;
/// Pending is what is still in time: a late task is counted and listed under Overdue only.
bool _isPending(Map<String, dynamic> t) => !_isDone(t) && !_isOverdue(t) && t['state'] != 'cancelled';

String _assignee(Map<String, dynamic> t) => '${t['employee'] is Map ? (t['employee'] as Map)['name'] : t['employee'] ?? t['to'] ?? ''}';

/// The full list behind Pending, Done or Overdue on the Home "Tasks assigned by me" card.
class AssignedTasksScreen extends StatefulWidget {
  const AssignedTasksScreen({super.key, required this.initial});

  /// all | pending | done | overdue
  final String initial;

  @override
  State<AssignedTasksScreen> createState() => _AssignedTasksScreenState();
}

class _AssignedTasksScreenState extends State<AssignedTasksScreen> {
  /// Only what was tapped on Home: the other lists are opened from their own figures there.
  late final String _status = widget.initial;
  List<Map<String, dynamic>>? _tasks;
  String? _error;

  static const _labels = {'all': 'All tasks', 'pending': 'Pending', 'done': 'Done', 'overdue': 'Overdue'};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await Services.api.get('/api/v1/tasks', query: {'scope': 'team'}) as Map<String, dynamic>;
      if (mounted) {
        setState(() {
          _tasks = ((d['tasks'] as List?) ?? []).cast<Map<String, dynamic>>();
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  bool _in(String status, Map<String, dynamic> t) =>
      switch (status) { 'all' => true, 'done' => _isDone(t), 'overdue' => _isOverdue(t), _ => _isPending(t) };

  @override
  Widget build(BuildContext context) {
    final all = _tasks ?? const <Map<String, dynamic>>[];
    final shown = all.where((t) => _in(_status, t)).toList();
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${_labels[_status]} (${shown.length})', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
          const Text('Tasks assigned by me',
              style: TextStyle(fontSize: 11.5, color: AppColors.muted, fontWeight: FontWeight.w500)),
        ]),
      ),
      body: _error != null && _tasks == null
          ? ErrorView(message: _error!, onRetry: _load)
          : _tasks == null
              ? const LoadingView()
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
                    if (shown.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(30),
                        child: Center(child: Text('Nothing here.', style: TextStyle(color: AppColors.muted))),
                      ),
                    for (final t in shown) _AssignedTaskRow(task: t, onChanged: _load),
                  ]),
                ),
    );
  }
}

/// One task the manager gave: what, to whom, due when, and where it stands. Tap for the task.
class _AssignedTaskRow extends StatelessWidget {
  const _AssignedTaskRow({required this.task, this.onChanged});

  final Map<String, dynamic> task;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = task;
    final cancelled = t['state'] == 'cancelled';
    final colour = cancelled
        ? AppColors.muted
        : _isOverdue(t) ? AppColors.danger : _isDone(t) ? AppColors.success : AppColors.warning;
    final status = cancelled ? 'Cancelled' : _isOverdue(t) ? 'Overdue' : _isDone(t) ? 'Done' : 'Pending';
    return InkWell(
      onTap: () async {
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => TaskDetailScreen(task: t, canAct: false)));
        onChanged?.call();
      },
      child: Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border(
              left: BorderSide(color: colour, width: 3),
              top: const BorderSide(color: AppColors.border),
              right: const BorderSide(color: AppColors.border),
              bottom: const BorderSide(color: AppColors.border)),
        ),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${t['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
              Text(['To: ${_assignee(t)}', _dueOf(t) != null ? 'due ${_dueOf(t)}' : 'no due date'].join(' · '),
                  style: const TextStyle(fontSize: 11, color: AppColors.muted)),
            ]),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: colour, borderRadius: BorderRadius.circular(12)),
            child: Text(status, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: Colors.white)),
          ),
        ]),
      ),
    );
  }
}

// ------------------------------------------------------------------ alerts

/// The people behind one alert, each with where they were and a call button.
class AlertPeopleScreen extends StatelessWidget {
  const AlertPeopleScreen({super.key, required this.title, required this.people, required this.members});

  final String title;

  /// As the alert sends them: names, or {name, phone, place…}.
  final List<dynamic> people;

  /// Today's team from the dashboard call, to find a phone number and place when the alert gives only names.
  final List<Map<String, dynamic>> members;

  /// Everything known about [name], from every entry that carries it (the first value of a field wins).
  Map<String, dynamic>? _member(String name) {
    final found = <String, dynamic>{};
    for (final m in members) {
      final employee = m['employee'] is Map ? (m['employee'] as Map).cast<String, dynamic>() : null;
      final who = employee != null ? '${employee['name']}' : '${m['name'] ?? ''}';
      if (who.toLowerCase() != name.toLowerCase()) continue;
      for (final e in [...m.entries, ...?employee?.entries]) {
        if (e.value != null && e.value != false && '${e.value}'.isNotEmpty) found.putIfAbsent(e.key, () => e.value);
      }
    }
    return found.isEmpty ? null : found;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('$title (${people.length})', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
          const Text('Today', style: TextStyle(fontSize: 11.5, color: AppColors.muted, fontWeight: FontWeight.w500)),
        ]),
      ),
      body: people.isEmpty
          ? const Center(child: Text('Nobody here.', style: TextStyle(color: AppColors.muted)))
          : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
              for (final p in people)
                Builder(builder: (context) {
                  final name = p is Map ? '${p['name'] ?? (p['employee'] is Map ? (p['employee'] as Map)['name'] : '')}' : '$p';
                  final m = _member(name);
                  String? pick(List<String> keys) {
                    for (final k in keys) {
                      final v = (p is Map ? p[k] : null) ?? m?[k];
                      if (v != null && v != false && '$v'.isNotEmpty) return v is Map ? '${v['name'] ?? ''}' : '$v';
                    }
                    return null;
                  }
                  final phone = pick(['latest_phone', 'phone', 'mobile', 'mobile_phone', 'work_phone']);
                  final place = pick(['place', 'location', 'last_seen']);
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
                    child: Row(children: [
                      CircleAvatar(child: Text(name.isEmpty ? '?' : name[0].toUpperCase())),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(name, style: const TextStyle(fontWeight: FontWeight.w800)),
                          if (place != null) Text(place, style: const TextStyle(fontSize: 12, color: AppColors.muted)),
                        ]),
                      ),
                      if (phone != null)
                        IconButton.filledTonal(
                          tooltip: 'Call $name',
                          icon: const Icon(Icons.call_rounded),
                          onPressed: () => launchUrl(Uri(scheme: 'tel', path: phone)),
                        ),
                    ]),
                  );
                }),
            ]),
    );
  }
}
