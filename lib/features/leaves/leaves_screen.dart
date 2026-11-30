import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../core/format.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../widgets/common.dart';
import '../../widgets/skeleton.dart';
import '../tasks/task_widgets.dart';
import 'team_leaves.dart';

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _short(DateTime d) => '${d.day} ${_months[d.month - 1]}';

DateTime? _day(dynamic iso) => iso is String && iso.length >= 10 ? DateTime.tryParse(iso.substring(0, 10)) : null;

/// "12 Oct", or "12 Oct to 14 Oct" for a stretch.
String _range(dynamic from, dynamic to) {
  final a = _day(from), b = _day(to);
  if (a == null) return '';
  if (b == null || (a.year == b.year && a.month == b.month && a.day == b.day)) return _short(a);
  return '${_short(a)} to ${_short(b)}';
}

Color _stateColour(String state) => switch (state) {
      'validate' => AppColors.success,
      'refuse' => AppColors.danger,
      'cancel' => AppColors.muted,
      _ => AppColors.warning,
    };

/// My time off: what is left of each type, what is coming up, what I asked for and where it stands.
/// How long a leave balance can be used, short enough for one line: "1 Nov – 30 Nov 2026", or "From 30 Nov 2026" when it
/// has no end. Empty when the type has no allocation.
String _validity(Map<dynamic, dynamic> t) {
  String d(Object? iso, {bool year = true}) {
    final x = DateTime.tryParse('${iso ?? ''}');
    if (x == null) return '';
    return '${x.day} ${monthNames[x.month - 1].substring(0, 3)}${year ? ' ${x.year}' : ''}';
  }

  final from = DateTime.tryParse('${t['valid_from'] ?? ''}');
  if (from == null) return '';
  final to = DateTime.tryParse('${t['valid_to'] ?? ''}');
  if (to == null) return 'From ${d(t['valid_from'])}';
  return '${d(t['valid_from'], year: from.year != to.year)} – ${d(t['valid_to'])}';
}

class LeavesScreen extends StatefulWidget {
  const LeavesScreen({super.key});

  @override
  State<LeavesScreen> createState() => _LeavesScreenState();
}

class _LeavesScreenState extends State<LeavesScreen> {
  Map<String, dynamic>? _data;
  bool _loading = true;
  String? _error;
  String _filter = 'all';
  String _tab = 'requests';

  @override
  void initState() {
    super.initState();
    Services.refresh.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    Services.refresh.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _error = null);
    try {
      final data = await Services.api.get('/api/v1/leaves') as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  /// Only these four kinds of leave are offered.
  static bool allowedType(Map<String, dynamic> type) {
    final name = '${type['name']}'.toLowerCase();
    return name.contains('sick') ||
        name.contains('earned') ||
        name.contains('compensat') ||
        name == 'lop' ||
        name.contains('loss of pay') ||
        name.contains('lop');
  }

  List<Map<String, dynamic>> _list(String key) {
    final rows = ((_data?[key] as List?) ?? []).cast<Map<String, dynamic>>();
    return key == 'types' ? rows.where(allowedType).toList() : rows;
  }

  Future<void> _request({Map<String, dynamic>? type, Map<String, dynamic>? again}) async {
    final types = _list('types');
    if (types.isEmpty) {
      showSnack(context, 'No leave types are set up yet.');
      return;
    }
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => LeaveRequestScreen(types: types, initial: type, copyOf: again)),
    );
    if (saved == true) await _load();
  }

  Future<void> _withdraw(Map<String, dynamic> leave) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Withdraw this request?'),
        content: Text('${(leave['type'] as Map)['name']} · ${_range(leave['from'], leave['to'])}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Withdraw')),
        ],
      ),
    );
    if (sure != true) return;
    try {
      await Services.outbox.submit('/api/v1/leaves/${leave['id']}', {'uuid': const Uuid().v4()});
      if (mounted) showSnack(context, 'Request withdrawn');
      await _load();
    } catch (e) {
      if (mounted) showProblem(context, e.toString());
    }
  }

  /// The soonest approved (or waiting) leave that has not started, for the banner.
  Map<String, dynamic>? get _next {
    final today = DateTime.now();
    final start = DateTime(today.year, today.month, today.day);
    Map<String, dynamic>? best;
    DateTime? bestDate;
    for (final l in _list('leaves')) {
      if (l['state'] == 'refuse' || l['state'] == 'cancel') continue;
      final to = _day(l['to']);
      final from = _day(l['from']);
      if (from == null || to == null || to.isBefore(start)) continue;
      if (bestDate == null || from.isBefore(bestDate)) {
        best = l;
        bestDate = from;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final summary = (data?['summary'] as Map?)?.cast<String, dynamic>() ?? {};
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('My Leaves'),
        actions: [
          IconButton(
            tooltip: 'Calendar',
            icon: const Icon(Icons.calendar_month_rounded),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const LeaveCalendarScreen())),
          ),
          // The team's time off is manager mode; as an employee only the person's own leaves.
          if ((Services.auth.profile?.isManager ?? false) && Services.managerMode.value)
            IconButton(
              tooltip: 'Team time off',
              icon: const Icon(Icons.groups_rounded),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TeamLeavesScreen())),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _request(),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Request'),
      ),
      body: _loading
          ? const LoadingView()
          : _error != null && data == null
              ? ErrorView(message: _error!, onRetry: _load)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(16, 4, 16, MediaQuery.paddingOf(context).bottom + 96),
                    children: [
                      _hero(summary),
                      if (_next != null) ...[const SizedBox(height: 12), _nextBanner(_next!)],
                      if (_list('types').isNotEmpty) ...[
                        const SizedBox(height: 18),
                        _heading('Your balance', 'Tap a row to ask for it'),
                        const SizedBox(height: 8),
                        _balanceTable(),
                      ],
                      if (_list('holidays').isNotEmpty) ...[
                        const SizedBox(height: 18),
                        _heading('Coming holidays', 'Days the company is off'),
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 74,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            clipBehavior: Clip.none,
                            children: [for (final h in _list('holidays')) _holiday(h)],
                          ),
                        ),
                      ],
                      const SizedBox(height: 18),
                      SegmentedButton<String>(
                        showSelectedIcon: false,
                        segments: [
                          ButtonSegment(value: 'requests', label: Text('Requests (${_list('leaves').length})')),
                          ButtonSegment(value: 'allocations', label: Text('Allocations (${_list('allocations').length})')),
                        ],
                        selected: {_tab},
                        onSelectionChanged: (v) => setState(() => _tab = v.first),
                      ),
                      const SizedBox(height: 12),
                      if (_tab == 'requests') ..._requests() else ..._allocations(),
                    ],
                  ),
                ),
    );
  }

  Widget _heading(String title, String sub) => Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 17)),
        const SizedBox(width: 8),
        Expanded(child: Text(sub, style: const TextStyle(fontSize: 12, color: AppColors.muted))),
      ]);

  // ------------------------------------------------------------------ hero
  Widget _hero(Map<String, dynamic> s) {
    final allocated = ((s['allocated'] as num?) ?? 0).toDouble();
    final used = ((s['used'] as num?) ?? 0).toDouble();
    final pending = ((s['pending'] as num?) ?? 0).toDouble();
    final remaining = ((s['remaining'] as num?) ?? 0).toDouble();
    Widget stat(String label, double v) => Expanded(
          child: Column(children: [
            Text(fmtQty(v), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 19)),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11.5, fontWeight: FontWeight.w600)),
          ]),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
            colors: [Color(0xFF1B3A7A), Color(0xFF2563EB), Color(0xFF06B6D4)], begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(26),
        boxShadow: [BoxShadow(color: const Color(0xFF2563EB).withValues(alpha: 0.3), blurRadius: 22, offset: const Offset(0, 10))],
      ),
      child: Column(children: [
        Row(children: [
          SizedBox(
            width: 112,
            height: 112,
            child: CustomPaint(
              painter: _RingPainter(
                parts: [(used, Colors.white), (pending, const Color(0xFFFFD166))],
                total: allocated <= 0 ? 1 : allocated,
                track: Colors.white.withValues(alpha: 0.22),
                width: 13,
              ),
              child: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(fmtQty(remaining),
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 28, height: 1)),
                  const Text('days left', style: TextStyle(color: Colors.white70, fontSize: 11)),
                ]),
              ),
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('This year', style: TextStyle(color: Colors.white70, fontWeight: FontWeight.w700, fontSize: 12.5)),
              const SizedBox(height: 4),
              Text(allocated > 0 ? '${fmtQty(used)} of ${fmtQty(allocated)} days used' : 'No allocated days',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16)),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 6, children: [
                _legendDot(Colors.white, 'Used'),
                _legendDot(const Color(0xFFFFD166), 'Waiting'),
              ]),
            ]),
          ),
        ]),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(16)),
          child: Row(children: [
            stat('Allocated', allocated),
            stat('Used', used),
            stat('Waiting', pending),
            stat('Available', remaining),
          ]),
        ),
        // Compensatory off and the like are asked for by the hour: their balance is in hours, apart from the days.
        if (((s['hours'] as Map?)?['allocated'] as num? ?? 0) > 0)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(children: [
              const Icon(Icons.schedule_rounded, color: Colors.white70, size: 16),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                    'By the hour: ${fmtQty(((s['hours'] as Map)['remaining'] as num?) ?? 0)} h available · '
                    '${fmtQty(((s['hours'] as Map)['used'] as num?) ?? 0)} of ${fmtQty((s['hours'] as Map)['allocated'] as num)} h used',
                    style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700)),
              ),
            ]),
          ),
      ]),
    );
  }

  Widget _legendDot(Color c, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 9, height: 9, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
      ]);

  Widget _nextBanner(Map<String, dynamic> l) {
    final from = _day(l['from']);
    final now = DateTime.now();
    final days = from == null ? 0 : from.difference(DateTime(now.year, now.month, now.day)).inDays;
    final on = days <= 0;
    final approved = l['state'] == 'validate';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: (approved ? AppColors.success : AppColors.warning).withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: (approved ? AppColors.success : AppColors.warning).withValues(alpha: 0.3)),
      ),
      child: Row(children: [
        Icon(Icons.beach_access_rounded, color: approved ? AppColors.success : AppColors.warning),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(on ? 'You are on leave now' : 'Next leave in $days day${days == 1 ? '' : 's'}',
                style: const TextStyle(fontWeight: FontWeight.w900)),
            Text(
                '${(l['type'] as Map)['name']} · ${_range(l['from'], l['to'])}'
                '${approved ? '' : ' · waiting for approval'}',
                style: const TextStyle(fontSize: 12.5, color: AppColors.muted)),
          ]),
        ),
      ]),
    );
  }

  // ------------------------------------------------------------------ balance table
  /// Every type on one small table: allocated, used, waiting and left. A row is tapped to ask for that type.
  Widget _balanceTable() {
    const head = TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.muted, letterSpacing: 0.3);
    Widget cell(Widget child, int flex, [Alignment align = Alignment.center]) =>
        Expanded(flex: flex, child: Align(alignment: align, child: child));
    String n(num? v) => fmtQty(v ?? 0);
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        Container(
          color: AppColors.background,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(children: [
            cell(const Text('TYPE', style: head), 5, Alignment.centerLeft),
            cell(const Text('ALLOT', style: head), 2),
            cell(const Text('USED', style: head), 2),
            cell(const Text('WAIT', style: head), 2),
            cell(const Text('LEFT', style: head), 2),
          ]),
        ),
        for (final t in _list('types'))
          InkWell(
            onTap: t['can_request'] != false
                ? () => _request(type: t)
                : () => showSnack(context, 'Nothing left to request for ${t['name']}.'),
            child: Container(
              decoration: const BoxDecoration(border: Border(top: BorderSide(color: AppColors.border))),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(children: [
                cell(
                    Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text('${t['name']}${t['unit'] == 'hour' ? ' (h)' : ''}',
                          maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                      if (_validity(t).isNotEmpty)
                        Text(_validity(t),
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10.5, color: AppColors.muted)),
                    ]),
                    5,
                    Alignment.centerLeft),
                cell(Text(t['requires_allocation'] == true ? n(t['allocated'] as num?) : '-', style: const TextStyle(fontSize: 13)), 2),
                cell(Text(n(t['used'] as num?), style: const TextStyle(fontSize: 13)), 2),
                cell(
                    Text(n(t['pending'] as num?),
                        style: TextStyle(fontSize: 13, color: ((t['pending'] as num?) ?? 0) > 0 ? AppColors.warning : AppColors.muted)),
                    2),
                cell(
                    Text(
                        t['requires_allocation'] == true ? n(t['remaining'] as num?) : 'No limit',
                        style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: t['requires_allocation'] == true ? 14 : 11,
                            color: t['requires_allocation'] == true && ((t['remaining'] as num?) ?? 0) <= 0
                                ? AppColors.danger
                                : AppColors.success)),
                    2),
              ]),
            ),
          ),
      ]),
    );
  }

  Widget _holiday(Map<String, dynamic> h) {
    final d = _day(h['date']);
    return Container(
      width: 170,
      margin: const EdgeInsets.only(right: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18)),
      child: Row(children: [
        Container(
          width: 46,
          decoration: BoxDecoration(color: AppColors.danger.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(d == null ? '' : '${d.day}', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18, color: AppColors.danger)),
            Text(d == null ? '' : _months[d.month - 1], style: const TextStyle(fontSize: 10.5, color: AppColors.danger)),
          ]),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text('${h['name']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
        ),
      ]),
    );
  }

  // ------------------------------------------------------------------ requests
  List<Widget> _requests() {
    final leaves = _list('leaves');
    final shown = _filter == 'all'
        ? leaves
        : leaves
            .where((l) => _filter == 'waiting' ? const ['confirm', 'validate1', 'draft'].contains(l['state']) : l['state'] == _filter)
            .toList();
    int count(String f) => f == 'all'
        ? leaves.length
        : leaves.where((l) => f == 'waiting' ? const ['confirm', 'validate1', 'draft'].contains(l['state']) : l['state'] == f).length;
    return [
      SizedBox(
        height: 40,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final (key, label) in const [('all', 'All'), ('waiting', 'Waiting'), ('validate', 'Approved'), ('refuse', 'Refused')])
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text('$label ${count(key)}'),
                selected: _filter == key,
                onSelected: (_) => setState(() => _filter = key),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 8),
      for (final l in shown) _leaveCard(l),
      if (shown.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 28),
          child: Center(child: Text('No requests here.', style: TextStyle(color: AppColors.muted))),
        ),
    ];
  }

  Widget _leaveCard(Map<String, dynamic> leave) {
    final state = '${leave['state']}';
    final colour = _stateColour(state);
    final approval = (leave['approval'] as Map?)?.cast<String, dynamic>();
    final steps = ((approval?['steps'] as List?) ?? []).cast<Map<String, dynamic>>();
    final half = leave['half_day'] == true;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: const Color(0xFF1B3A7A).withValues(alpha: 0.06), blurRadius: 12, offset: const Offset(0, 4))],
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(width: 6, color: colour),
          Expanded(
            child: Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: const EdgeInsets.fromLTRB(14, 6, 12, 6),
                childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                shape: const RoundedRectangleBorder(),
                collapsedShape: const RoundedRectangleBorder(),
                title: Text('${(leave['type'] as Map)['name']}', style: const TextStyle(fontWeight: FontWeight.w900)),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Row(children: [
                    const Icon(Icons.event_rounded, size: 14, color: AppColors.muted),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                          '${_range(leave['from'], leave['to'])}'
                          '${half ? ' · half day${leave['half_day_period'] != null ? ' (${leave['half_day_period'] == 'pm' ? 'afternoon' : 'morning'})' : ''}' : ''}',
                          style: const TextStyle(fontSize: 12.5)),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(color: AppColors.primary.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
                      child: Text('${fmtQty(leave['days'] as num? ?? 0)} d',
                          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.primary)),
                    ),
                  ]),
                ),
                trailing: StatusBadge(state, label: '${leave['state_label']}'),
                children: [
                  if (asText(leave['reason']) != null)
                    Align(alignment: Alignment.centerLeft, child: Text('Reason: ${leave['reason']}', style: const TextStyle(fontSize: 13))),
                  if (leave['requested_on'] != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text('Asked on ${fmtTime(leave['requested_on'])}, ${_range(leave['requested_on'], null)}',
                              style: const TextStyle(fontSize: 12, color: AppColors.muted))),
                    ),
                  if (steps.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    for (final (i, step) in steps.indexed) _step(step, i == steps.length - 1),
                  ],
                  const SizedBox(height: 6),
                  Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                    TextButton.icon(
                      onPressed: () => _request(again: leave),
                      icon: const Icon(Icons.copy_rounded, size: 17),
                      label: const Text('Ask again'),
                    ),
                    if (leave['can_cancel'] == true)
                      TextButton.icon(
                        onPressed: () => _withdraw(leave),
                        icon: const Icon(Icons.undo_rounded, size: 17),
                        label: const Text('Withdraw'),
                      ),
                  ]),
                ],
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _step(Map<String, dynamic> step, bool last) {
    final s = '${step['state']}';
    final colour = s == 'done' ? AppColors.success : (s == 'rejected' ? AppColors.danger : AppColors.muted);
    return IntrinsicHeight(
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Column(children: [
          Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(shape: BoxShape.circle, color: s == 'done' || s == 'rejected' ? colour : Colors.white, border: Border.all(color: colour, width: 2)),
            child: Icon(s == 'rejected' ? Icons.close_rounded : Icons.check_rounded, size: 13, color: s == 'done' || s == 'rejected' ? Colors.white : Colors.transparent),
          ),
          if (!last) Expanded(child: Container(width: 2, color: AppColors.border)),
        ]),
        const SizedBox(width: 10),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${step['name']}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
              Text(
                  '${asText(step['approver']) ?? ''} · ${s == 'done' ? 'approved' : s == 'rejected' ? 'refused' : 'waiting'}',
                  style: TextStyle(fontSize: 12, color: colour)),
            ]),
          ),
        ),
      ]),
    );
  }

  // ------------------------------------------------------------------ allocations
  List<Widget> _allocations() {
    final rows = _list('allocations');
    if (rows.isEmpty) {
      return const [Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Center(child: Text('No allocations yet.', style: TextStyle(color: AppColors.muted))))];
    }
    return [
      for (final a in rows)
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
          child: Row(children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(color: AppColors.primary.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(14)),
              child: const Icon(Icons.card_giftcard_rounded, color: AppColors.primary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${(a['type'] as Map)['name']}', style: const TextStyle(fontWeight: FontWeight.w900)),
                Text(
                    [
                      if (a['from'] != null) 'From ${_range(a['from'], null)}',
                      a['to'] != null ? 'to ${_range(a['to'], null)}' : 'no end date',
                      if (asText(a['name']) != null) '${a['name']}',
                    ].join(' · '),
                    style: const TextStyle(fontSize: 12, color: AppColors.muted)),
              ]),
            ),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text('${fmtQty(a['days'] as num? ?? 0)} ${a['unit'] == 'hour' ? 'hours' : 'days'}', style: const TextStyle(fontWeight: FontWeight.w900)),
              if (a['used'] != null) Text('${fmtQty(a['used'] as num)} used', style: const TextStyle(fontSize: 11.5, color: AppColors.muted)),
            ]),
          ]),
        ),
    ];
  }
}

/// A ring split into coloured parts of a whole.
class _RingPainter extends CustomPainter {
  _RingPainter({required this.parts, required this.total, required this.track, required this.width});

  final List<(double, Color)> parts;
  final double total;
  final Color track;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(width / 2, width / 2, size.width - width, size.height - width);
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..color = track;
    canvas.drawArc(rect, 0, math.pi * 2, false, base);
    var start = -math.pi / 2;
    for (final (value, colour) in parts) {
      if (value <= 0) continue;
      final sweep = (value / total).clamp(0.0, 1.0) * math.pi * 2;
      canvas.drawArc(rect, start, sweep, false, base..color = colour);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) => old.parts != parts || old.total != total;
}

/// Ask for time off: a type, a stretch of days, and why.
class LeaveRequestScreen extends StatefulWidget {
  const LeaveRequestScreen({super.key, required this.types, this.initial, this.copyOf});

  final List<Map<String, dynamic>> types;

  /// A type to start on, from tapping its balance card.
  final Map<String, dynamic>? initial;

  /// An earlier request to ask for again: same type, same length, same reason.
  final Map<String, dynamic>? copyOf;

  @override
  State<LeaveRequestScreen> createState() => _LeaveRequestScreenState();
}

class _LeaveRequestScreenState extends State<LeaveRequestScreen> {
  final _reason = TextEditingController();
  Map<String, dynamic>? _type;
  late DateTime _from;
  late DateTime _to;
  bool _halfDay = false;
  String _halfPeriod = 'am';
  bool _busy = false;
  List<Map<String, dynamic>> _warnings = [];

  /// Sick Leave: the photo of the medical certificate, compulsory.
  final List<Uint8List> _certificate = [];

  /// Sick Leave needs the certificate: by the server's flag, else by the type's code or name.
  bool get _needsCertificate {
    final t = _type;
    if (t == null) return false;
    if (t['needs_certificate'] is bool) return t['needs_certificate'] as bool;
    return '${t['code'] ?? ''}'.toLowerCase() == 'sick' || '${t['name'] ?? ''}'.toLowerCase().contains('sick');
  }

  static const _quick = ['Sick', 'Family function', 'Personal work', 'Travel', 'Festival', 'Others'];

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day).add(const Duration(days: 1));
    _from = tomorrow;
    _to = tomorrow;
    _type = widget.initial ?? widget.types.first;
    final copy = widget.copyOf;
    if (copy != null) {
      final id = (copy['type'] as Map)['id'];
      _type = widget.types.where((t) => t['id'] == id).firstOrNull ?? _type;
      final days = ((copy['days'] as num?) ?? 1).ceil();
      _halfDay = copy['half_day'] == true;
      _halfPeriod = '${copy['half_day_period'] ?? 'am'}';
      _to = tomorrow.add(Duration(days: (days - 1).clamp(0, 60)));
      _reason.text = asText(copy['reason']) ?? '';
    }
    _checkBusy();
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  double get _days => _halfDay ? 0.5 : (_to.difference(_from).inDays + 1).toDouble();

  /// A type asked for by the hour (Compensatory Off from overtime): one day, from a time to a time.
  bool get _isHour => _type?['unit'] == 'hour';
  double _hourFrom = 9.0;
  double _hourTo = 10.0;
  double get _hours => _hourTo - _hourFrom;

  /// What is being asked for, in the unit of the type: hours, or days.
  double get _amount => _isHour ? _hours : _days;
  String get _unit => _isHour ? 'h' : 'days';

  static String _clock(double h) {
    final hh = h.floor();
    final mm = ((h - hh) * 60).round();
    final suffix = hh >= 12 ? 'PM' : 'AM';
    final shown = hh % 12 == 0 ? 12 : hh % 12;
    return '$shown:${mm.toString().padLeft(2, '0')} $suffix';
  }

  /// Is the chosen day (or days) inside the period the balance can be used?
  bool get _inValidity {
    final validFrom = DateTime.tryParse('${_type?['valid_from'] ?? ''}');
    final validTo = DateTime.tryParse('${_type?['valid_to'] ?? ''}');
    final first = DateTime(_from.year, _from.month, _from.day);
    final last = DateTime(_to.year, _to.month, _to.day);
    return !((validFrom != null && first.isBefore(validFrom)) || (validTo != null && last.isAfter(validTo)));
  }

  /// What can be taken on the chosen day: the balance, or nothing when the day is outside its validity.
  double? get _remaining => _type?['requires_allocation'] == true
      ? (_inValidity ? ((_type!['remaining'] as num?) ?? 0).toDouble() : 0.0)
      : null;

  bool get _overBalance => _remaining != null && _amount > _remaining!;

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: now.subtract(const Duration(days: 30)),
      lastDate: now.add(const Duration(days: 365)),
      initialDateRange: DateTimeRange(start: _from, end: _to),
    );
    if (picked == null) return;
    setState(() {
      _from = picked.start;
      _to = picked.end;
    });
    _checkBusy();
  }

  void _preset(int fromOffset, int length) {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day).add(Duration(days: fromOffset));
    setState(() {
      _halfDay = false;
      _from = start;
      _to = start.add(Duration(days: length - 1));
    });
    _checkBusy();
  }

  /// What is already planned on these days, shown beside the dates before the request is sent.
  Future<void> _checkBusy() async {
    try {
      final check = await Services.api.get('/api/v1/leaves/check',
          query: {'start': fmtDate(_from), 'end': fmtDate(_halfDay ? _from : _to)}) as Map<String, dynamic>;
      if (mounted) setState(() => _warnings = ((check['warnings'] as List?) ?? []).cast<Map<String, dynamic>>());
    } catch (_) {
      // Offline or an older server: nothing to show.
    }
  }

  String? _reasonKind;

  bool get _othersReason => _reasonKind == 'Others';

  Future<void> _submit() async {
    if (_needsCertificate && _certificate.isEmpty) {
      showProblem(context, 'Sick Leave needs a photo of the medical certificate.');
      return;
    }
    if (_othersReason && _reason.text.trim().isEmpty) {
      showProblem(context, 'Describe the reason: it is mandatory for Others.');
      return;
    }
    if (_isHour && _hours <= 0) {
      showProblem(context, 'The end time must be after the start time.');
      return;
    }
    // The balance may be there but start later: nothing can be taken before its first day.
    final validFrom = DateTime.tryParse('${_type?['valid_from'] ?? ''}');
    final validTo = DateTime.tryParse('${_type?['valid_to'] ?? ''}');
    final first = DateTime(_from.year, _from.month, _from.day);
    final last = DateTime(_to.year, _to.month, _to.day);
    if ((validFrom != null && first.isBefore(validFrom)) || (validTo != null && last.isAfter(validTo))) {
      showProblem(context, '${_type!['name']} can be taken only within its validity (${_validity(_type!)}).');
      return;
    }
    if (_overBalance) {
      showProblem(context, 'You are asking for ${fmtQty(_amount)} $_unit and have ${fmtQty(_remaining!)} left of ${_type!['name']}.');
      return;
    }
    setState(() => _busy = true);
    if (_warnings.isNotEmpty && mounted) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('These days are busy'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final w in _warnings.take(8))
              Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Text('• ${w['message']}')),
            const SizedBox(height: 8),
            const Text('Send the request anyway?', style: TextStyle(fontWeight: FontWeight.w700)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Change dates')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Send anyway')),
          ],
        ),
      );
      if (go != true) {
        if (mounted) setState(() => _busy = false);
        return;
      }
    }
    try {
      await Services.outbox.submit('/api/v1/leaves', {
        'uuid': const Uuid().v4(),
        'type_id': _type!['id'],
        'from': fmtDate(_from),
        'to': fmtDate(_halfDay ? _from : _to),
        'half_day': _halfDay && !_isHour,
        'half_day_period': _halfPeriod,
        if (_isHour) ...{'hour_from': _hourFrom, 'hour_to': _hourTo},
        'reason': _reason.text.trim(),
        if (_needsCertificate && _certificate.isNotEmpty) 'medical_certificate': base64Encode(_certificate.first),
      });
      settleAndRefresh();
      if (!mounted) return;
      showSnack(context, 'Request sent for approval');
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showProblem(context, e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _card({required Widget child, EdgeInsets padding = const EdgeInsets.all(14)}) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: padding,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          boxShadow: [BoxShadow(color: const Color(0xFF1B3A7A).withValues(alpha: 0.06), blurRadius: 12, offset: const Offset(0, 4))],
        ),
        // A see-through Material, so the Half day switch's tap ripple shows on the white card.
        child: Material(type: MaterialType.transparency, child: child),
      );

  @override
  Widget build(BuildContext context) {
    final remaining = _remaining;
    final after = remaining == null ? null : remaining - _amount;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: const Text('Leave Request')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, MediaQuery.paddingOf(context).bottom + 96),
        children: [
          _card(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Type of leave', style: TextStyle(fontWeight: FontWeight.w900)),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final type in widget.types)
                  ChoiceChip(
                    label: Text('${type['name']}'),
                    selected: _type?['id'] == type['id'],
                    onSelected: (_) => setState(() => _type = type),
                  ),
              ]),
              if (_type != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: AppColors.primary.withValues(alpha: 0.07), borderRadius: BorderRadius.circular(14)),
                  child: Row(children: [
                    const Icon(Icons.account_balance_wallet_rounded, color: AppColors.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        remaining == null
                            ? 'No limit for this type'
                            : '${fmtQty(remaining)} ${_isHour ? 'hours' : 'days'} available · used ${fmtQty((_type!['used'] as num?) ?? 0)} of ${fmtQty((_type!['allocated'] as num?) ?? 0)}'
                                '${((_type!['pending'] as num?) ?? 0) > 0 ? ' · ${fmtQty(_type!['pending'] as num)} waiting' : ''}'
                                '${_validity(_type!).isNotEmpty ? '\nValid ${_validity(_type!)}' : ''}',
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                      ),
                    ),
                  ]),
                ),
                if (asText(_type!['approval']) != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('Approval: ${_type!['approval']}', style: const TextStyle(color: AppColors.muted, fontSize: 12)),
                  ),
              ],
            ]),
          ),
          _card(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_isHour ? 'Which day and time' : 'Which days', style: const TextStyle(fontWeight: FontWeight.w900)),
              const SizedBox(height: 10),
              if (_isHour) ...[
                InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () async {
                    final now = DateTime.now();
                    final d = await showDatePicker(
                        context: context,
                        initialDate: _from,
                        firstDate: now.subtract(const Duration(days: 30)),
                        lastDate: now.add(const Duration(days: 365)));
                    if (d == null) return;
                    setState(() => (_from = d, _to = d));
                    _checkBusy();
                  },
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(16)),
                    child: Row(children: [
                      const Icon(Icons.event_rounded, color: AppColors.primary),
                      const SizedBox(width: 12),
                      Expanded(child: Text(_short(_from), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                        decoration: BoxDecoration(
                            color: (_overBalance ? AppColors.danger : AppColors.primary).withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(14)),
                        child: Text('${fmtQty(_hours)} h',
                            style: TextStyle(fontWeight: FontWeight.w900, color: _overBalance ? AppColors.danger : AppColors.primary)),
                      ),
                    ]),
                  ),
                ),
                const SizedBox(height: 10),
                Row(children: [
                  for (final (label, value, isFrom) in [('From', _hourFrom, true), ('To', _hourTo, false)])
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(right: isFrom ? 8 : 0),
                        child: DropdownButtonFormField<double>(
                          initialValue: value,
                          isExpanded: true,
                          decoration: InputDecoration(labelText: label),
                          items: [
                            for (var i = 0; i < 48; i++)
                              DropdownMenuItem(value: i / 2, child: Text(_clock(i / 2))),
                          ],
                          onChanged: (v) => setState(() {
                            if (v == null) return;
                            if (isFrom) {
                              _hourFrom = v;
                              if (_hourTo <= v) _hourTo = (v + 1).clamp(0.5, 23.5);
                            } else {
                              _hourTo = v;
                            }
                          }),
                        ),
                      ),
                    ),
                ]),
              ] else
              InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: _halfDay ? null : _pickRange,
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(16)),
                  child: Row(children: [
                    const Icon(Icons.date_range_rounded, color: AppColors.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _halfDay || _from == _to ? _short(_from) : '${_short(_from)}  to  ${_short(_to)}',
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                      decoration: BoxDecoration(
                          color: (_overBalance ? AppColors.danger : AppColors.primary).withValues(alpha: 0.1), borderRadius: BorderRadius.circular(14)),
                      child: Text('${fmtQty(_days)} day${_days == 1 ? '' : 's'}',
                          style: TextStyle(fontWeight: FontWeight.w900, color: _overBalance ? AppColors.danger : AppColors.primary)),
                    ),
                  ]),
                ),
              ),
              if (!_isHour)
              SwitchListTile(
                value: _halfDay,
                onChanged: (value) {
                  setState(() {
                    _halfDay = value;
                    if (value) _to = _from;
                  });
                  _checkBusy();
                },
                title: const Text('Half day'),
                contentPadding: EdgeInsets.zero,
              ),
              if (_halfDay && !_isHour)
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'am', label: Text('Morning'), icon: Icon(Icons.wb_sunny_outlined)),
                    ButtonSegment(value: 'pm', label: Text('Afternoon'), icon: Icon(Icons.wb_twilight_rounded)),
                  ],
                  selected: {_halfPeriod},
                  onSelectionChanged: (v) => setState(() => _halfPeriod = v.first),
                ),
              // How many can be taken on the day chosen.
              if (remaining != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    'Available on ${_short(_from)}: ${fmtQty(remaining)} $_unit'
                    '${!_inValidity && _validity(_type!).isNotEmpty ? ' · valid ${_validity(_type!)}' : ''}',
                    style: TextStyle(fontWeight: FontWeight.w800, color: remaining > 0 ? AppColors.primary : AppColors.danger),
                  ),
                ),
              if (after != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    after < 0 ? 'This is ${fmtQty(-after)} more than you have.' : 'You will have ${fmtQty(after)} $_unit left after this.',
                    style: TextStyle(fontWeight: FontWeight.w700, color: after < 0 ? AppColors.danger : AppColors.success),
                  ),
                ),
            ]),
          ),
          if (_warnings.isNotEmpty)
            _card(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Row(children: [
                  Icon(Icons.warning_amber_rounded, color: AppColors.warning),
                  SizedBox(width: 8),
                  Text('Already planned on these days', style: TextStyle(fontWeight: FontWeight.w900)),
                ]),
                const SizedBox(height: 8),
                for (final w in _warnings.take(5))
                  Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Text('• ${w['message']}', style: const TextStyle(fontSize: 13))),
              ]),
            ),
          // Sick Leave: the medical certificate photo comes first, then the reason.
          if (_needsCertificate)
            _card(
              child: PhotoSlot(
                key: ValueKey('certificate-${_type?['id']}'),
                label: 'Medical certificate (Sick Leave)',
                photos: _certificate,
                onChanged: () => setState(() {}),
                max: 1,
              ),
            ),
          _card(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Reason', style: TextStyle(fontWeight: FontWeight.w900)),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final q in _quick)
                  ChoiceChip(
                    label: Text(q),
                    selected: _reasonKind == q,
                    onSelected: (_) => setState(() {
                      _reasonKind = q;
                      if (q != 'Others') _reason.text = q;
                      if (q == 'Others') _reason.clear();
                    }),
                  ),
              ]),
              const SizedBox(height: 10),
              TextField(
                controller: _reason,
                maxLines: 3,
                decoration: InputDecoration(
                    hintText: _othersReason ? 'Description (mandatory for Others)' : 'Tell your manager why'),
              ),
            ]),
          ),
          GradientButton(
            label: 'Send for approval',
            icon: Icons.send_rounded,
            busy: _busy,
            onPressed: _busy || _type == null || _type!['can_request'] == false ? null : _submit,
          ),
          if (_type?['can_request'] == false)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Nothing left to request for this type.',
                  textAlign: TextAlign.center, style: TextStyle(color: AppColors.danger, fontWeight: FontWeight.w700)),
            ),
        ],
      ),
    );
  }
}
