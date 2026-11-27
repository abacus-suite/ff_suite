import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../core/format.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../widgets/common.dart';
import '../../widgets/member_picker.dart';
import '../beat/create_beat_screen.dart';

const _weekdayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "27 Nov 2026".
String _day(DateTime d) => '${d.day.toString().padLeft(2, '0')} ${_monthNames[d.month - 1]} ${d.year}';

/// Assign Beat, for a manager.
///
/// A new beat only asks who it is for: the beat form saves it as theirs. An existing beat (anybody's in the team) is
/// given for chosen days - one day, a stretch on chosen weekdays, or days picked one by one - through
/// `POST /api/v1/beats/assign {uuid, beat_id, member, dates}`. The person gets those days only.
class AssignBeatScreen extends StatefulWidget {
  const AssignBeatScreen({super.key});

  @override
  State<AssignBeatScreen> createState() => _AssignBeatScreenState();
}

class _AssignBeatScreenState extends State<AssignBeatScreen> {
  List<Map<String, dynamic>> _members = [];
  bool _isNew = false;
  int? _to;
  int? _from;
  List<Map<String, dynamic>>? _beats;
  bool _loadingBeats = false;
  String? _beatsError;

  /// The beats ticked: one or several.
  final Set<int> _picked = {};

  bool _multiple = false;
  final DateTime _today = DateUtils.dateOnly(DateTime.now());
  late DateTime _single = _today.add(const Duration(days: 1));

  /// The stretch, and the weekdays of it that are taken (0 = Monday).
  DateTime? _rangeFrom;
  DateTime? _rangeTo;
  final Set<int> _weekdays = {};

  /// Days added one by one, and days of the stretch taken out again.
  final Set<DateTime> _added = {};
  final Set<DateTime> _removed = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    TeamScope.load().then((d) {
      final members = ((d['members'] as List?) ?? []).whereType<Map>().map((m) => m.cast<String, dynamic>()).toList()
        ..sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
      if (mounted) setState(() => _members = members);
    });
  }

  Future<void> _loadBeats(int from) async {
    setState(() {
      _from = from;
      _picked.clear();
      _beats = null;
      _beatsError = null;
      _loadingBeats = true;
    });
    try {
      final list = (await Services.api.get('/api/v1/route-plan/routes', query: {'member': '$from'}) as List)
          .whereType<Map>()
          .map((m) => m.cast<String, dynamic>())
          .toList();
      if (mounted && _from == from) setState(() => _beats = list);
    } catch (e) {
      if (mounted && _from == from) setState(() => _beatsError = e.toString());
    } finally {
      if (mounted && _from == from) setState(() => _loadingBeats = false);
    }
  }

  String _nameOf(int? id) => '${_members.where((m) => m['id'] == id).firstOrNull?['name'] ?? ''}';

  Map<String, dynamic>? _beat(int id) => (_beats ?? const []).where((b) => b['id'] == id).firstOrNull;

  /// The last day a one-time beat can be given for; null for a recurring beat.
  DateTime? _expiryOf(Map<String, dynamic>? beat) => DateTime.tryParse('${beat?['expires'] ?? ''}');

  /// The latest day any ticked beat can still take: null when one of them goes on without an end.
  DateTime? get _lastAllowed {
    DateTime? last;
    for (final id in _picked) {
      final expiry = _expiryOf(_beat(id));
      if (expiry == null) return null;
      if (last == null || expiry.isAfter(last)) last = expiry;
    }
    return last;
  }

  /// Every day that will be assigned, in order.
  List<DateTime> get _dates {
    if (!_multiple) return [_single];
    final all = <DateTime>{..._added};
    final from = _rangeFrom, to = _rangeTo;
    if (from != null && to != null) {
      // Stepped by calendar day, so a clock change never shifts a date.
      for (var d = from; !d.isAfter(to); d = DateTime(d.year, d.month, d.day + 1)) {
        if (_weekdays.contains(d.weekday - 1) && !_removed.contains(d)) all.add(d);
      }
    }
    return all.toList()..sort();
  }

  Future<DateTime?> _askDate(DateTime initial, {DateTime? first}) {
    final start = first ?? _today;
    var last = _lastAllowed ?? _today.add(const Duration(days: 365));
    if (last.isBefore(start)) last = start;
    var shown = initial.isBefore(start) ? start : initial;
    if (shown.isAfter(last)) shown = last;
    return showDatePicker(context: context, initialDate: shown, firstDate: start, lastDate: last);
  }

  Future<void> _newBeat() async {
    final to = _to;
    if (to == null) {
      showProblem(context, 'Choose who the beat is for.');
      return;
    }
    final made = await Navigator.of(context)
        .push<Object>(MaterialPageRoute(builder: (_) => CreateBeatScreen(member: '$to', memberName: _nameOf(to))));
    if (made == null || !mounted) return;
    settleAndRefresh();
    showSnack(context, 'Beat created and assigned to ${_nameOf(to)}');
    Navigator.of(context).pop(true);
  }

  Future<void> _save() async {
    if (_to == null || _from == null || _picked.isEmpty) {
      showProblem(context, 'Choose who it is for, whose beats, and at least one beat.');
      return;
    }
    final dates = _dates;
    if (dates.isEmpty) {
      showProblem(context, 'Choose at least one date.');
      return;
    }
    if (dates.length > 100) {
      showProblem(context, 'Choose at most 100 days at a time.');
      return;
    }
    // A one-time beat takes only the days up to its expiry.
    final work = <int, List<DateTime>>{};
    for (final id in _picked) {
      final expiry = _expiryOf(_beat(id));
      final usable = [for (final d in dates) if (expiry == null || !d.isAfter(expiry)) d];
      if (usable.isEmpty) {
        showProblem(context, '${_beat(id)?['name']} is a one-time beat: choose a date up to ${_day(expiry!)}.');
        return;
      }
      work[id] = usable;
    }
    setState(() => _busy = true);
    var done = 0, queued = false;
    final skipped = <String>[];
    try {
      // One assignment for each beat; a beat that went through is unticked, so a retry sends only the rest.
      for (final entry in work.entries) {
        final name = '${_beat(entry.key)?['name'] ?? 'Beat'}';
        final result = await Services.outbox.submit('/api/v1/beats/assign', {
          'uuid': const Uuid().v4(),
          'beat_id': entry.key,
          'member': _to,
          'dates': [for (final d in entry.value) fmtDate(d)],
        });
        queued = queued || result.queued;
        for (final row in (result.map['skipped'] as List?) ?? const []) {
          final date = DateTime.tryParse('${(row as Map)['date']}');
          skipped.add('$name · ${date == null ? row['date'] : _day(date)}: ${row['reason']}');
        }
        final late = dates.length - entry.value.length;
        if (late > 0) skipped.add('$name: $late day${late == 1 ? '' : 's'} after its expiry left out');
        done++;
        _picked.remove(entry.key);
      }
      settleAndRefresh();
      if (!mounted) return;
      if (skipped.isNotEmpty) {
        await showDialog<void>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('Assigned, except these'),
            content: SingleChildScrollView(child: Text(skipped.join('\n\n'))),
            actions: [TextButton(onPressed: () => Navigator.of(dialog).pop(), child: const Text('OK'))],
          ),
        );
        if (!mounted) return;
      }
      final what = done == 1 ? 'Beat' : '$done beats';
      showSnack(
          context, queued ? 'Saved on the phone; $what will be assigned when you are online.' : '$what assigned');
      Navigator.of(context).pop(true);
    } catch (e) {
      if (done > 0) settleAndRefresh();
      if (mounted) {
        final name = '${_beat(_picked.firstOrNull ?? 0)?['name'] ?? 'the beat'}';
        showProblem(context, done == 0 ? e.toString() : '$done assigned. Could not assign $name: $e');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  InputDecoration _deco(String label, IconData icon) => InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, color: AppColors.primary),
        filled: true,
        fillColor: const Color(0xFFF8FAFC),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      );

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 14, 2, 8),
        child: Text(text, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
      );

  Widget _member(String label, IconData icon, int? value, ValueChanged<int> onChanged) => DropdownButtonFormField<int>(
        initialValue: value,
        isExpanded: true,
        decoration: _deco(label, icon),
        items: [for (final m in _members) DropdownMenuItem(value: m['id'] as int, child: Text('${m['name']}'))],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      );

  Widget _dateField(String label, DateTime? value, VoidCallback onTap) => InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: InputDecorator(
          decoration: _deco(label, Icons.event_rounded),
          isEmpty: value == null,
          child: value == null ? null : Text(_day(value), style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
      );

  /// One beat in full: code and name, outlets, territory and areas, and how it is scheduled.
  Widget _beatCard(Map<String, dynamic> b) {
    final id = b['id'] as int;
    final on = _picked.contains(id);
    final waiting = b['approval_state'] == 'pending';
    final oneTime = b['schedule'] == 'one_time';
    final expiry = _expiryOf(b);
    final territory = asText((b['territory'] as Map?)?['name']) ?? asText(b['city']);
    final areas = [for (final a in (b['areas'] as List?) ?? const []) '${(a as Map)['name']}'].join(', ');
    final weekdays = [
      for (final d in (b['weekdays'] as List?) ?? const [])
        if (d is num && d >= 0 && d < 7) _weekdayNames[d.toInt()]
    ].join(', ');
    final todayText = fmtDate(_today);
    final planned = [
      for (final d in (b['plan_dates'] as List?) ?? const [])
        if ('$d'.compareTo(todayText) >= 0) DateTime.tryParse('$d')
    ].whereType<DateTime>().toList()
      ..sort();

    Widget line(IconData icon, String text) => Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 14, color: AppColors.muted),
            const SizedBox(width: 6),
            Expanded(child: Text(text, style: const TextStyle(fontSize: 12.5, color: AppColors.muted))),
          ]),
        );

    return Opacity(
      opacity: waiting ? 0.55 : 1,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: Colors.white,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: on ? AppColors.primary : AppColors.border, width: on ? 1.6 : 1)),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: waiting
                ? null
                : () => setState(() {
                      if (!_picked.remove(id)) _picked.add(id);
                    }),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(on ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                    color: on ? AppColors.primary : AppColors.muted),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(
                        child: Text([asText(b['code']), asText(b['name'])].whereType<String>().join(' · '),
                            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(
                            color: oneTime ? const Color(0xFFFEF3C7) : const Color(0xFFDBEAFE),
                            borderRadius: BorderRadius.circular(12)),
                        child: Text(oneTime ? 'One-time' : 'Recurring',
                            style: TextStyle(
                                color: oneTime ? const Color(0xFFB45309) : const Color(0xFF1D4ED8),
                                fontSize: 11,
                                fontWeight: FontWeight.w800)),
                      ),
                    ]),
                    line(Icons.storefront_rounded, '${b['customer_count'] ?? 0} outlets'),
                    if (territory != null) line(Icons.map_rounded, 'Territory: $territory'),
                    if (areas.isNotEmpty) line(Icons.place_rounded, 'Areas: $areas'),
                    if (oneTime)
                      line(Icons.event_busy_rounded,
                          expiry == null ? 'No expiry date' : 'Expires on ${_day(expiry)}')
                    else ...[
                      line(Icons.repeat_rounded, weekdays.isEmpty ? 'No fixed weekdays' : 'Repeats every $weekdays'),
                      if (planned.isNotEmpty)
                        line(
                            Icons.calendar_month_rounded,
                            'Planned: ${planned.take(6).map(_day).join(', ')}'
                            '${planned.length > 6 ? ' +${planned.length - 6} more' : ''}'),
                    ],
                    if (waiting) line(Icons.hourglass_top_rounded, 'Waiting for approval'),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _dayChoice() {
    final dates = _dates;
    final lastAllowed = _lastAllowed;
    return [
      _heading('When'),
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: false, label: Text('Single day'), icon: Icon(Icons.today_rounded)),
          ButtonSegment(value: true, label: Text('Multiple days'), icon: Icon(Icons.date_range_rounded)),
        ],
        selected: {_multiple},
        onSelectionChanged: (v) => setState(() => _multiple = v.first),
      ),
      if (lastAllowed != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('One-time: can be assigned up to ${_day(lastAllowed)}.',
              style: const TextStyle(color: Color(0xFFB45309), fontSize: 12.5, fontWeight: FontWeight.w700)),
        ),
      const SizedBox(height: 12),
      if (!_multiple)
        _dateField('Date *', _single, () async {
          final picked = await _askDate(_single);
          if (picked != null) setState(() => _single = picked);
        })
      else ...[
        Row(children: [
          Expanded(
            child: _dateField('From', _rangeFrom, () async {
              final picked = await _askDate(_rangeFrom ?? _today);
              if (picked == null) return;
              setState(() {
                _rangeFrom = picked;
                if (_rangeTo != null && _rangeTo!.isBefore(picked)) _rangeTo = picked;
                _removed.clear();
              });
            }),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _dateField('To', _rangeTo, () async {
              final picked = await _askDate(_rangeTo ?? _rangeFrom ?? _today, first: _rangeFrom);
              if (picked == null) return;
              setState(() {
                _rangeTo = picked;
                _removed.clear();
              });
            }),
          ),
        ]),
        const SizedBox(height: 10),
        const Text('Repeat on these days in that period',
            style: TextStyle(color: AppColors.muted, fontSize: 12.5, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Wrap(spacing: 6, children: [
          for (var i = 0; i < 7; i++)
            FilterChip(
              label: Text(_weekdayNames[i]),
              selected: _weekdays.contains(i),
              onSelected: (v) => setState(() {
                v ? _weekdays.add(i) : _weekdays.remove(i);
                _removed.clear();
              }),
            ),
        ]),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          onPressed: () async {
            final picked = await _askDate(_today.add(const Duration(days: 1)));
            if (picked != null) {
              setState(() {
                _added.add(picked);
                _removed.remove(picked);
              });
            }
          },
          icon: const Icon(Icons.add_rounded),
          label: const Text('Add a date'),
        ),
        _heading('Selected dates (${dates.length})'),
        if (dates.isEmpty)
          const Text('Set From, To and the weekdays, or add dates one by one.',
              style: TextStyle(color: AppColors.muted, fontSize: 12.5)),
        Wrap(spacing: 6, runSpacing: 2, children: [
          for (final d in dates)
            InputChip(
              label: Text('${_weekdayNames[d.weekday - 1]}, ${_day(d)}', style: const TextStyle(fontSize: 12)),
              onDeleted: () => setState(() {
                _added.remove(d);
                _removed.add(d);
              }),
            ),
        ]),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final days = _isNew || _picked.isEmpty ? 0 : _dates.length;
    final what = _picked.length > 1 ? '${_picked.length} beats' : 'beat';
    return Scaffold(
      appBar: AppBar(title: const Text('Assign Beat', style: TextStyle(fontWeight: FontWeight.w900))),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: _isNew
              ? GradientButton(label: 'Create the beat', icon: Icons.add_road_rounded, onPressed: _newBeat)
              : GradientButton(
                  label: days > 1 ? 'Assign $what for $days days' : 'Assign $what',
                  icon: Icons.route_rounded,
                  busy: _busy,
                  onPressed: _save),
        ),
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('Existing beat'), icon: Icon(Icons.route_rounded)),
            ButtonSegment(value: true, label: Text('New beat'), icon: Icon(Icons.add_road_rounded)),
          ],
          selected: {_isNew},
          onSelectionChanged: _busy ? null : (v) => setState(() => _isNew = v.first),
        ),
        const SizedBox(height: 16),
        _member('Assign to *', Icons.person_rounded, _to, (v) => setState(() => _to = v)),
        if (_isNew)
          const Padding(
            padding: EdgeInsets.fromLTRB(2, 10, 2, 0),
            child: Text('The new beat is saved as theirs and assigned to them.',
                style: TextStyle(color: AppColors.muted, fontSize: 12.5)),
          )
        else ...[
          const SizedBox(height: 12),
          _member('Beat from *', Icons.groups_rounded, _from, _loadBeats),
          if (_from != null) ...[
            _heading('Beats of ${_nameOf(_from)} · choose one or more'),
            if (_loadingBeats) const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
            if (_beatsError != null) Text(_beatsError!, style: const TextStyle(color: AppColors.danger)),
            if (_beats != null && _beats!.isEmpty)
              const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('No beats for this employee.', style: TextStyle(color: AppColors.muted))),
            for (final b in _beats ?? const <Map<String, dynamic>>[]) _beatCard(b),
          ],
          if (_picked.isNotEmpty) ..._dayChoice(),
        ],
      ]),
    );
  }
}
