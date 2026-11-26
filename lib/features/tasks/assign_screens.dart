import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../core/format.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../widgets/common.dart';

// Assign Target and Assign Outlet, For Sales and For Merchandisers (Manager Mode › Assign).

const _monthNames = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/// "Who is it for?" – asked first by Assign Target and Assign Outlet. 'sales', 'merchandiser' or null.
Future<String?> askAssignFor(BuildContext context, String title) => showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
            const Text('Who is it for?', style: TextStyle(color: AppColors.muted)),
            const SizedBox(height: 10),
            ListTile(
              leading: const CircleAvatar(child: Icon(Icons.badge_rounded)),
              title: const Text('For Sales', style: TextStyle(fontWeight: FontWeight.w800)),
              subtitle: const Text('Sales Officers and Team Leaders'),
              onTap: () => Navigator.pop(sheet, 'sales'),
            ),
            ListTile(
              leading: const CircleAvatar(child: Icon(Icons.shelves)),
              title: const Text('For Merchandisers', style: TextStyle(fontWeight: FontWeight.w800)),
              subtitle: const Text('Merchandisers at the outlets'),
              onTap: () => Navigator.pop(sheet, 'merchandiser'),
            ),
          ]),
        ),
      ),
    );

/// A team member is a merchandiser when the server says so, or when the job title says so.
bool isMerchandiser(Map<String, dynamic> m) =>
    m['is_merchandiser'] == true ||
    '${m['role'] ?? ''}'.toLowerCase() == 'merchandiser' ||
    '${m['job'] ?? m['job_title'] ?? ''}'.toLowerCase().contains('merchandiser');

Future<List<Map<String, dynamic>>> _loadTeam() async {
  final d = await Services.api.get('/api/v1/team/members') as Map<String, dynamic>;
  return ((d['members'] as List?) ?? []).whereType<Map>().map((m) => m.cast<String, dynamic>()).toList()
    ..sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
}

InputDecoration _deco(String label, IconData icon) => InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon, color: AppColors.primary),
      filled: true,
      fillColor: const Color(0xFFF8FAFC),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    );

Widget _section(String title, List<Widget> children) => Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14.5)),
        const SizedBox(height: 10),
        ...children,
      ]),
    );

// =============================================================================================== target, sales

/// Assign Target, For Sales: Quarterly (split by month), Monthly (split by week) or Weekly.
/// Bottles and outlets onboarded are each split, and every box can be changed.
///
/// Saved with the call the server already takes, one request per period:
/// `POST /api/v1/targets/assign {employee_ids, period: month|week, month, week?, bottles, outlets}`
/// – a quarter as its three months, a month as the month plus its four weeks.
class SalesTargetScreen extends StatefulWidget {
  const SalesTargetScreen({super.key});

  @override
  State<SalesTargetScreen> createState() => _SalesTargetScreenState();
}

class _SalesTargetScreenState extends State<SalesTargetScreen> {
  List<Map<String, dynamic>> _team = [];
  final Set<int> _picked = {};
  String _period = 'quarter';
  late DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  int _week = 1;
  final _bottles = TextEditingController();
  final _outlets = TextEditingController();
  List<TextEditingController> _bottleSplit = [];
  List<TextEditingController> _outletSplit = [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadTeam().then((t) {
      if (mounted) setState(() => _team = t.where((m) => !isMerchandiser(m)).toList());
    }).catchError((_) {});
    _resetSplit();
  }

  @override
  void dispose() {
    for (final c in [_bottles, _outlets, ..._bottleSplit, ..._outletSplit]) {
      c.dispose();
    }
    super.dispose();
  }

  /// The first month of the quarter [_month] is in.
  DateTime get _quarterStart => DateTime(_month.year, ((_month.month - 1) ~/ 3) * 3 + 1);

  List<String> get _splitLabels => switch (_period) {
        'quarter' => [for (var i = 0; i < 3; i++) _monthNames[(_quarterStart.month - 1 + i) % 12].substring(0, 3)],
        'month' => const ['W1', 'W2', 'W3', 'W4'],
        _ => const [],
      };

  void _resetSplit() {
    for (final c in [..._bottleSplit, ..._outletSplit]) {
      c.dispose();
    }
    final n = _splitLabels.length;
    _bottleSplit = List.generate(n, (_) => TextEditingController());
    _outletSplit = List.generate(n, (_) => TextEditingController());
    _spread(_bottles, _bottleSplit);
    _spread(_outlets, _outletSplit);
  }

  /// A new total is shared out over the boxes (the remainder goes to the last ones); each box can then be changed.
  void _spread(TextEditingController total, List<TextEditingController> boxes) {
    final t = int.tryParse(total.text.trim());
    if (t == null || boxes.isEmpty) return;
    final base = t ~/ boxes.length;
    final extra = t % boxes.length;
    for (var i = 0; i < boxes.length; i++) {
      boxes[i].text = '${base + (i >= boxes.length - extra ? 1 : 0)}';
    }
  }

  /// A changed box changes the total, so the two always agree.
  void _sumInto(TextEditingController total, List<TextEditingController> boxes) {
    final sum = boxes.fold<int>(0, (a, c) => a + (int.tryParse(c.text.trim()) ?? 0));
    total.text = '$sum';
  }

  String get _periodLabel => switch (_period) {
        'quarter' => 'Q${(_quarterStart.month - 1) ~/ 3 + 1} · ${_monthNames[_quarterStart.month - 1].substring(0, 3)} – '
            '${_monthNames[(_quarterStart.month + 1) % 12].substring(0, 3)} ${_quarterStart.year}',
        'month' => '${_monthNames[_month.month - 1]} ${_month.year}',
        _ => '${_monthNames[_month.month - 1]} ${_month.year} · Week $_week',
      };

  String get _unit => switch (_period) { 'quarter' => 'quarter', 'month' => 'month', _ => 'week' };

  Future<void> _pickMonth() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _month,
      firstDate: DateTime(now.year, now.month),
      lastDate: DateTime(now.year + 1, 12, 31),
      helpText: _period == 'quarter' ? 'Pick any day in the quarter' : 'Pick any day in the month',
    );
    if (picked != null) {
      setState(() {
        _month = DateTime(picked.year, picked.month);
        _resetSplit();
      });
    }
  }

  Future<void> _save() async {
    if (_picked.isEmpty) return showSnack(context, 'Choose who the target is for.');
    final b = int.tryParse(_bottles.text.trim());
    final o = int.tryParse(_outlets.text.trim());
    if (b == null || b <= 0 || o == null || o <= 0) return showSnack(context, 'Enter the number of bottles and of outlets.');
    int box(TextEditingController c) => int.tryParse(c.text.trim()) ?? 0;
    final requests = <Map<String, dynamic>>[];
    final ids = _picked.toList();
    if (_period == 'quarter') {
      for (var i = 0; i < 3; i++) {
        final m = DateTime(_quarterStart.year, _quarterStart.month + i);
        requests.add({'employee_ids': ids, 'period': 'month', 'month': fmtDate(m), 'bottles': box(_bottleSplit[i]), 'outlets': box(_outletSplit[i]), 'quarter': fmtDate(_quarterStart)});
      }
    } else if (_period == 'month') {
      requests.add({'employee_ids': ids, 'period': 'month', 'month': fmtDate(_month), 'bottles': b, 'outlets': o});
      for (var w = 0; w < 4; w++) {
        requests.add({'employee_ids': ids, 'period': 'week', 'week': w + 1, 'month': fmtDate(_month), 'bottles': box(_bottleSplit[w]), 'outlets': box(_outletSplit[w])});
      }
    } else {
      requests.add({'employee_ids': ids, 'period': 'week', 'week': _week, 'month': fmtDate(_month), 'bottles': b, 'outlets': o});
    }
    setState(() => _busy = true);
    var sent = 0;
    try {
      for (final r in requests) {
        await Services.api.post('/api/v1/targets/assign', r);
        sent++;
      }
      if (!mounted) return;
      showSnack(context, 'Target assigned');
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showProblem(context, sent == 0 ? e.toString() : '$sent of ${requests.length} parts were saved before this failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _totalAndSplit(String label, TextEditingController total, List<TextEditingController> boxes) {
    final labels = _splitLabels;
    return _section('$label ($_unit) *', [
      TextField(
        controller: total,
        keyboardType: TextInputType.number,
        decoration: _deco('Total for the $_unit', Icons.functions_rounded),
        onChanged: (_) => setState(() => _spread(total, boxes)),
      ),
      if (labels.isNotEmpty) ...[
        const SizedBox(height: 10),
        Text('By ${_period == 'quarter' ? 'month' : 'week'} · tap a box to edit',
            style: const TextStyle(fontSize: 12, color: AppColors.muted)),
        const SizedBox(height: 6),
        Row(children: [
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: i == labels.length - 1 ? 0 : 6),
                child: TextField(
                  controller: boxes[i],
                  keyboardType: TextInputType.number,
                  textAlign: TextAlign.center,
                  decoration: InputDecoration(
                    labelText: labels[i],
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onChanged: (_) => setState(() => _sumInto(total, boxes)),
                ),
              ),
            ),
        ]),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final names = [for (final m in _team) if (_picked.contains(m['id'])) '${m['name']}'];
    return Scaffold(
      appBar: AppBar(
        title: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Assign Target', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
          Text('For Sales', style: TextStyle(fontSize: 11.5, color: AppColors.muted, fontWeight: FontWeight.w500)),
        ]),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: GradientButton(label: 'Assign target', icon: Icons.track_changes_rounded, busy: _busy, onPressed: _save),
        ),
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () async {
            final chosen = await _pickPeople(context, _team, _picked);
            if (chosen != null) setState(() => _picked..clear()..addAll(chosen));
          },
          child: InputDecorator(
            decoration: _deco('Assign to *', Icons.group_rounded),
            child: Text(names.isEmpty ? 'Choose employees' : names.join(', '),
                style: TextStyle(fontWeight: FontWeight.w700, color: names.isEmpty ? AppColors.muted : null)),
          ),
        ),
        const SizedBox(height: 12),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'quarter', label: Text('Quarterly')),
            ButtonSegment(value: 'month', label: Text('Monthly')),
            ButtonSegment(value: 'week', label: Text('Weekly')),
          ],
          selected: {_period},
          onSelectionChanged: (v) => setState(() {
            _period = v.first;
            _resetSplit();
          }),
        ),
        const SizedBox(height: 12),
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _pickMonth,
          child: InputDecorator(
            decoration: _deco(_period == 'quarter' ? 'Quarter *' : 'Month *', Icons.calendar_month_rounded),
            child: Text(_periodLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ),
        if (_period == 'week') ...[
          const SizedBox(height: 10),
          Row(children: [
            for (var w = 1; w <= 4; w++)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: w == 4 ? 0 : 8),
                  child: ChoiceChip(
                    label: Center(child: Text('W$w')),
                    selected: _week == w,
                    onSelected: (_) => setState(() => _week = w),
                  ),
                ),
              ),
          ]),
        ],
        const SizedBox(height: 12),
        _totalAndSplit('No. of bottles', _bottles, _bottleSplit),
        _totalAndSplit('No. of outlets onboarded', _outlets, _outletSplit),
      ]),
    );
  }
}

/// Several people from [team]; null when the sheet is closed without Done.
Future<Set<int>?> _pickPeople(BuildContext context, List<Map<String, dynamic>> team, Set<int> picked) {
  final chosen = {...picked};
  return showModalBottomSheet<Set<int>>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final m in team)
                  CheckboxListTile(
                    value: chosen.contains(m['id']),
                    title: Text('${m['name']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                    onChanged: (v) => set(() => v == true ? chosen.add(m['id'] as int) : chosen.remove(m['id'])),
                  ),
                if (team.isEmpty)
                  const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No team members found.'))),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: GradientButton(label: 'Done (${chosen.length} selected)', icon: Icons.check_rounded, onPressed: () => Navigator.pop(ctx, chosen)),
            ),
          ]),
        ),
      ),
    ),
  );
}

// =============================================================================================== target, merchandisers

/// Assign Target, For Merchandisers: bottles per outlet for one month, each editable.
///
/// Outlets: `GET /api/v1/merchandisers/<id>/outlets` → `{outlets: [{id, name, area, bottles?}]}` (bottles = this
/// month's target if one exists). Saved with `POST /api/v1/targets/assign-outlets
/// {uuid, employee_id, month, outlets: [{partner_id, bottles}]}`.
class MerchTargetScreen extends StatefulWidget {
  const MerchTargetScreen({super.key});

  @override
  State<MerchTargetScreen> createState() => _MerchTargetScreenState();
}

class _MerchTargetScreenState extends State<MerchTargetScreen> {
  List<Map<String, dynamic>> _merch = [];
  int? _who;
  late DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  List<Map<String, dynamic>>? _outlets;
  String? _error;
  final Map<int, TextEditingController> _bottles = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadTeam().then((t) {
      if (mounted) setState(() => _merch = t.where(isMerchandiser).toList());
    }).catchError((_) {});
  }

  @override
  void dispose() {
    for (final c in _bottles.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final who = _who;
    if (who == null) return;
    setState(() {
      _outlets = null;
      _error = null;
    });
    try {
      final d = await Services.api.get('/api/v1/merchandisers/$who/outlets', query: {'month': fmtDate(_month)});
      final rows = ((d is Map ? d['outlets'] : d) as List? ?? []).whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
      if (!mounted || _who != who) return;
      setState(() {
        _outlets = rows;
        for (final r in rows) {
          final c = _bottles[r['id'] as int] ??= TextEditingController();
          if (r['bottles'] != null) c.text = '${r['bottles']}';
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  int get _total => (_outlets ?? const []).fold(0, (a, r) => a + (int.tryParse(_bottles[r['id']]?.text.trim() ?? '') ?? 0));

  Future<void> _save() async {
    if (_who == null) return showSnack(context, 'Choose the merchandiser.');
    final rows = [
      for (final r in _outlets ?? const <Map<String, dynamic>>[])
        if ((int.tryParse(_bottles[r['id']]?.text.trim() ?? '') ?? 0) > 0)
          {'partner_id': r['id'], 'bottles': int.parse(_bottles[r['id']]!.text.trim())},
    ];
    if (rows.isEmpty) return showSnack(context, 'Enter the bottles for at least one outlet.');
    setState(() => _busy = true);
    try {
      await Services.outbox.submit('/api/v1/targets/assign-outlets', {
        'uuid': const Uuid().v4(),
        'employee_id': _who,
        'month': fmtDate(_month),
        'outlets': rows,
      });
      settleAndRefresh();
      if (!mounted) return;
      showSnack(context, 'Target assigned');
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showProblem(context, e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Assign Target', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
          Text('For Merchandisers · bottles per outlet', style: TextStyle(fontSize: 11.5, color: AppColors.muted, fontWeight: FontWeight.w500)),
        ]),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: GradientButton(label: 'Assign target', icon: Icons.track_changes_rounded, busy: _busy, onPressed: _save),
        ),
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        DropdownButtonFormField<int>(
          initialValue: _who,
          isExpanded: true,
          decoration: _deco('Assign to (merchandiser) *', Icons.person_rounded),
          items: [for (final m in _merch) DropdownMenuItem(value: m['id'] as int, child: Text('${m['name']}'))],
          onChanged: (v) {
            setState(() => _who = v);
            _load();
          },
        ),
        if (_merch.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('No merchandisers in your team.', style: TextStyle(color: AppColors.muted, fontSize: 12)),
          ),
        const SizedBox(height: 12),
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () async {
            final now = DateTime.now();
            final picked = await showDatePicker(
              context: context,
              initialDate: _month,
              firstDate: DateTime(now.year, now.month),
              lastDate: DateTime(now.year + 1, 12, 31),
              helpText: 'Pick any day in the month',
            );
            if (picked != null) {
              setState(() => _month = DateTime(picked.year, picked.month));
              _load();
            }
          },
          child: InputDecorator(
            decoration: _deco('Month *', Icons.calendar_month_rounded),
            child: Text('${_monthNames[_month.month - 1]} ${_month.year}', style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ),
        const SizedBox(height: 12),
        if (_who != null)
          _section('Bottles per outlet · editable', [
            if (_error != null) Text(_error!, style: const TextStyle(color: AppColors.danger)),
            if (_outlets == null && _error == null) const Center(child: CircularProgressIndicator()),
            if (_outlets != null && _outlets!.isEmpty)
              const Text('No outlets for this merchandiser yet – assign them with Assign Outlet.', style: TextStyle(color: AppColors.muted)),
            for (final r in _outlets ?? const <Map<String, dynamic>>[])
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${r['name']}', style: const TextStyle(fontWeight: FontWeight.w800)),
                      if (asText(r['area']) != null) Text('${r['area']}', style: const TextStyle(fontSize: 12, color: AppColors.muted)),
                    ]),
                  ),
                  SizedBox(
                    width: 96,
                    child: TextField(
                      controller: _bottles[r['id'] as int],
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.right,
                      decoration: InputDecoration(isDense: true, suffixText: 'btl', border: OutlineInputBorder(borderRadius: BorderRadius.circular(10))),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ]),
              ),
            if ((_outlets ?? const []).isNotEmpty) ...[
              const Divider(),
              Row(children: [
                const Expanded(child: Text('Total for the month', style: TextStyle(fontWeight: FontWeight.w900))),
                Text('$_total bottles', style: const TextStyle(fontWeight: FontWeight.w900)),
              ]),
            ],
          ]),
      ]),
    );
  }
}

// =============================================================================================== assign outlet

/// Assign Outlet, For Sales (employee, from date, District / Territory, outlets) or For Merchandisers
/// (merchandiser, from date, outlets). Outlets can be searched and filtered by area, and show who has them now.
/// The fields are still to be confirmed by the client.
///
/// `GET /api/v1/outlets/assignable?for=sales|merchandiser[&territory_id=]` →
/// `{territories: [{id, name, district}], outlets: [{id, name, area, category, assigned_to: {id, name}}]}`;
/// saved with `POST /api/v1/outlets/assign {uuid, for, employee_id, from_date, territory_id?, partner_ids}`.
class AssignOutletScreen extends StatefulWidget {
  const AssignOutletScreen({super.key, required this.forWhom});

  /// 'sales' or 'merchandiser'
  final String forWhom;

  @override
  State<AssignOutletScreen> createState() => _AssignOutletScreenState();
}

class _AssignOutletScreenState extends State<AssignOutletScreen> {
  bool get _sales => widget.forWhom == 'sales';
  List<Map<String, dynamic>> _people = [];
  int? _who;
  DateTime _from = DateUtils.dateOnly(DateTime.now());
  List<Map<String, dynamic>> _territories = [];
  int? _territory;
  List<Map<String, dynamic>>? _outlets;
  String? _error;
  String _search = '';
  /// The areas ticked in the Area filter; none means all areas.
  final Set<String> _areas = {};
  final Set<int> _picked = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadTeam().then((t) {
      if (mounted) setState(() => _people = t.where((m) => _sales ? !isMerchandiser(m) : isMerchandiser(m)).toList());
    }).catchError((_) {});
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _outlets = null;
      _error = null;
    });
    try {
      final d = await Services.api.get('/api/v1/outlets/assignable', query: {
        'for': widget.forWhom,
        if (_territory != null) 'territory_id': _territory,
        // Tags each territory Own / Other for the person the outlets are for.
        if (_who != null) 'employee_id': _who,
      }) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _territories = ((d['territories'] as List?) ?? []).whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
        _outlets = ((d['outlets'] as List?) ?? []).whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  /// The District / Territory list grouped by state: tap a state to open it, then pick a territory.
  Future<void> _pickTerritory() async {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final t in _territories) {
      groups.putIfAbsent(asText(t['district']) ?? 'Other', () => []).add(t);
    }
    final states = groups.keys.toList()..sort();
    // The person's own territories first in each state.
    for (final list in groups.values) {
      list.sort((a, b) {
        final ao = a['own'] == true ? 0 : 1, bo = b['own'] == true ? 0 : 1;
        return ao != bo ? ao.compareTo(bo) : '${a['name']}'.compareTo('${b['name']}');
      });
    }
    final hasOwn = _territories.any((t) => t['own'] != null);
    Widget ownTag(Map<String, dynamic> t) {
      if (t['own'] == null) return const SizedBox.shrink();
      final own = t['own'] == true;
      final colour = own ? AppColors.success : AppColors.warning;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: colour.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(10)),
        child: Text(own ? 'Own territory' : 'Other territory',
            style: TextStyle(color: colour, fontSize: 11, fontWeight: FontWeight.w800)),
      );
    }
    final picked = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) {
        var query = '';
        return StatefulBuilder(builder: (context, setSheet) {
          final q = query.trim().toLowerCase();
          bool matches(Map<String, dynamic> t) => q.isEmpty || '${t['name']}'.toLowerCase().contains(q);
          return SizedBox(
            height: MediaQuery.of(sheet).size.height * 0.8,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  onChanged: (v) => setSheet(() => query = v),
                  decoration: InputDecoration(
                    hintText: 'Search territory…',
                    prefixIcon: const Icon(Icons.search_rounded),
                    isDense: true,
                    filled: true,
                    fillColor: const Color(0xFFF8FAFC),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
              Expanded(
                child: ListView(children: [
                  for (final state in states)
                    if (groups[state]!.any(matches))
                      ExpansionTile(
                        key: PageStorageKey('$state$q'),
                        initiallyExpanded: q.isNotEmpty || groups[state]!.any((t) => t['id'] == _territory),
                        leading: const Icon(Icons.map_rounded, color: AppColors.primary),
                        title: Text(state, style: const TextStyle(fontWeight: FontWeight.w800)),
                        subtitle: Text(
                            '${groups[state]!.where(matches).length} territories'
                            '${hasOwn ? ' · ${groups[state]!.where(matches).where((t) => t['own'] == true).length} own' : ''}',
                            style: const TextStyle(fontSize: 12)),
                        children: [
                          for (final t in groups[state]!.where(matches))
                            ListTile(
                              dense: true,
                              contentPadding: const EdgeInsets.only(left: 56, right: 16),
                              leading: Icon(t['id'] == _territory ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                                  color: t['id'] == _territory ? AppColors.primary : AppColors.muted),
                              title: Text('${t['name']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                              trailing: ownTag(t),
                              onTap: () => Navigator.pop(sheet, t['id'] as int),
                            ),
                        ],
                      ),
                ]),
              ),
            ]),
          );
        });
      },
    );
    if (picked != null && picked != _territory && mounted) {
      setState(() {
        _territory = picked;
        _picked.clear();
        _areas.clear();
      });
      _load();
    }
  }

  /// The Area filter: the same sheet as District / Territory, with a search, ticks for several areas, Select all /
  /// Clear all, and Done.
  Future<void> _pickAreas(List<String> areas) async {
    final ticked = Set<String>.of(_areas);
    var query = '';
    final picked = await showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => StatefulBuilder(builder: (context, setSheet) {
        final q = query.trim().toLowerCase();
        final shown = areas.where((a) => q.isEmpty || a.toLowerCase().contains(q)).toList();
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(sheet).viewInsets.bottom),
          child: SizedBox(
            height: MediaQuery.of(sheet).size.height * 0.75,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
                child: Row(children: [
                  const Expanded(child: Text('Areas', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17))),
                  if (shown.any((a) => !ticked.contains(a)))
                    TextButton(onPressed: () => setSheet(() => ticked.addAll(shown)), child: const Text('Select all')),
                  if (ticked.isNotEmpty)
                    TextButton(onPressed: () => setSheet(ticked.clear), child: const Text('Clear all')),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  onChanged: (v) => setSheet(() => query = v),
                  decoration: InputDecoration(
                    hintText: 'Search area…',
                    prefixIcon: const Icon(Icons.search_rounded),
                    isDense: true,
                    filled: true,
                    fillColor: const Color(0xFFF8FAFC),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
              Expanded(
                child: shown.isEmpty
                    ? const Center(child: Text('No area found.', style: TextStyle(color: AppColors.muted)))
                    : ListView.builder(
                        itemCount: shown.length,
                        itemBuilder: (_, i) => CheckboxListTile(
                          dense: true,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: ticked.contains(shown[i]),
                          title: Text(shown[i], style: const TextStyle(fontWeight: FontWeight.w700)),
                          onChanged: (on) =>
                              setSheet(() => on == true ? ticked.add(shown[i]) : ticked.remove(shown[i])),
                        ),
                      ),
              ),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: FilledButton(
                    onPressed: () => Navigator.pop(sheet, ticked),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    child: Text(ticked.isEmpty ? 'Show all areas' : 'Done (${ticked.length} selected)'),
                  ),
                ),
              ),
            ]),
          ),
        );
      }),
    );
    if (picked != null && mounted) {
      setState(() {
        _areas
          ..clear()
          ..addAll(picked);
      });
    }
  }

  Future<void> _save() async {
    if (_who == null) return showSnack(context, _sales ? 'Choose the employee.' : 'Choose the merchandiser.');
    if (_sales && _territory == null) return showSnack(context, 'Choose the District / Territory.');
    if (_picked.isEmpty) return showSnack(context, 'Choose at least one outlet.');
    setState(() => _busy = true);
    try {
      await Services.outbox.submit('/api/v1/outlets/assign', {
        'uuid': const Uuid().v4(),
        'for': widget.forWhom,
        'employee_id': _who,
        'from_date': fmtDate(_from),
        if (_territory != null) 'territory_id': _territory,
        'partner_ids': _picked.toList(),
      });
      settleAndRefresh();
      if (!mounted) return;
      showSnack(context, '${_picked.length} outlet${_picked.length == 1 ? '' : 's'} assigned');
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showProblem(context, e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = _outlets ?? const <Map<String, dynamic>>[];
    final areas = {for (final o in all) if (asText(o['area']) != null) asText(o['area'])!}.toList()..sort();
    final q = _search.trim().toLowerCase();
    final shown = all.where((o) {
      if (_areas.isNotEmpty && !_areas.contains(asText(o['area']))) return false;
      return q.isEmpty || '${o['name']}'.toLowerCase().contains(q);
    }).toList();
    String territoryLabel(Map<String, dynamic> t) => [asText(t['district']), asText(t['name'])].whereType<String>().join(' · ');
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Assign Outlet', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
          Text(_sales ? 'For Sales' : 'For Merchandisers',
              style: const TextStyle(fontSize: 11.5, color: AppColors.muted, fontWeight: FontWeight.w500)),
        ]),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: GradientButton(
              label: _picked.isEmpty ? 'Assign outlets' : 'Assign ${_picked.length} outlet${_picked.length == 1 ? '' : 's'}',
              icon: Icons.storefront_rounded,
              busy: _busy,
              onPressed: _save),
        ),
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        DropdownButtonFormField<int>(
          initialValue: _who,
          isExpanded: true,
          decoration: _deco(_sales ? 'Assign to *' : 'Assign to (merchandiser) *', Icons.person_rounded),
          items: [for (final m in _people) DropdownMenuItem(value: m['id'] as int, child: Text('${m['name']}'))],
          onChanged: (v) {
            setState(() => _who = v);
            _load();
          },
        ),
        const SizedBox(height: 12),
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () async {
            final picked = await showDatePicker(
              context: context,
              initialDate: _from,
              firstDate: DateUtils.dateOnly(DateTime.now()),
              lastDate: DateTime.now().add(const Duration(days: 365)),
            );
            if (picked != null) setState(() => _from = picked);
          },
          child: InputDecorator(
            decoration: _deco('From date *', Icons.event_rounded),
            child: Text(fmtDate(_from), style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ),
        if (_sales) ...[
          const SizedBox(height: 12),
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: _territories.isEmpty ? null : _pickTerritory,
            child: InputDecorator(
              decoration: _deco('District / Territory *', Icons.map_rounded),
              child: Row(children: [
                Expanded(
                  child: Text(
                    _territory == null
                        ? (_territories.isEmpty ? 'Loading…' : 'Choose state, then territory')
                        : territoryLabel(_territories.firstWhere((t) => t['id'] == _territory, orElse: () => {'name': '—'})),
                    style: TextStyle(fontWeight: FontWeight.w700, color: _territory == null ? AppColors.muted : null),
                  ),
                ),
                const Icon(Icons.arrow_drop_down_rounded),
              ]),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: TextField(
              onChanged: (v) => setState(() => _search = v),
              decoration: InputDecoration(
                hintText: 'Search outlet…',
                prefixIcon: const Icon(Icons.search_rounded),
                isDense: true,
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
          const SizedBox(width: 8),
          ActionChip(
            tooltip: 'Area',
            avatar: const Icon(Icons.filter_list_rounded, size: 18),
            label: Text(_areas.isEmpty ? 'Area' : (_areas.length == 1 ? _areas.first : '${_areas.length} areas'),
                overflow: TextOverflow.ellipsis),
            backgroundColor: _areas.isEmpty ? null : AppColors.primary.withValues(alpha: 0.12),
            onPressed: areas.isEmpty ? null : () => _pickAreas(areas),
          ),
        ]),
        const SizedBox(height: 8),
        if (_error != null) ErrorView(message: _error!, onRetry: _load),
        if (_outlets == null && _error == null) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
        if (_outlets != null && shown.isEmpty)
          const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No outlets here.', style: TextStyle(color: AppColors.muted)))),
        for (final o in shown)
          Card(
            margin: const EdgeInsets.only(bottom: 6),
            child: CheckboxListTile(
              value: _picked.contains(o['id']),
              onChanged: (v) => setState(() => v == true ? _picked.add(o['id'] as int) : _picked.remove(o['id'])),
              title: Text('${o['name']}', style: const TextStyle(fontWeight: FontWeight.w800)),
              subtitle: Text(
                  [
                    asText(o['area']),
                    if (!_sales) asText(o['category']),
                    if (_sales)
                      (o['assigned_to'] is Map && asText((o['assigned_to'] as Map)['name']) != null)
                          ? 'now with ${(o['assigned_to'] as Map)['name']}'
                          : 'not assigned',
                  ].whereType<String>().join(' · '),
                  style: const TextStyle(fontSize: 12)),
            ),
          ),
      ]),
    );
  }
}
