import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../core/format.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../widgets/common.dart';
import '../../widgets/member_picker.dart';
import '../beat/create_beat_screen.dart';

/// Assign Beat: give one of an employee's beats to an employee for a date, once or every week.
///
/// Beats come from `GET /api/v1/route-plan/routes?member=<beat from>`; the assignment is
/// `POST /api/v1/beats/assign {uuid, beat_id, member, date, recurring, repeat_weeks}`.
class AssignBeatScreen extends StatefulWidget {
  const AssignBeatScreen({super.key});

  @override
  State<AssignBeatScreen> createState() => _AssignBeatScreenState();
}

class _AssignBeatScreenState extends State<AssignBeatScreen> {
  List<Map<String, dynamic>> _members = [];
  int? _to;
  int? _from;
  DateTime _date = DateUtils.dateOnly(DateTime.now()).add(const Duration(days: 1));
  List<Map<String, dynamic>>? _beats;
  bool _loadingBeats = false;
  String? _beatsError;
  int? _beat;
  bool _recurring = false;
  int _weeks = 4;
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
      _beat = null;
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
      if (mounted) setState(() => _beatsError = e.toString());
    } finally {
      if (mounted) setState(() => _loadingBeats = false);
    }
  }

  Future<void> _newBeat() async {
    final owner = _from ?? _to;
    if (owner == null) {
      showProblem(context, 'Choose whose beat it is first.');
      return;
    }
    final made = await Navigator.of(context).push<Object>(
        MaterialPageRoute(builder: (_) => CreateBeatScreen(member: '$owner', memberName: _nameOf(owner))));
    if (made == null || !mounted) return;
    await _loadBeats(owner);
    if (made is Map && made['id'] is int && mounted) setState(() => _beat = made['id'] as int);
  }

  Future<void> _save() async {
    if (_to == null || _from == null || _beat == null) {
      showProblem(context, 'Choose who it is for, whose beat, and the beat.');
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await Services.outbox.submit('/api/v1/beats/assign', {
        'uuid': const Uuid().v4(),
        'beat_id': _beat,
        'member': _to,
        'date': fmtDate(_date),
        'recurring': _recurring,
        if (_recurring) 'repeat_weeks': _weeks,
      });
      settleAndRefresh();
      if (!mounted) return;
      showSnack(context, result.queued ? 'Saved on the phone; the beat is assigned when you are online.' : 'Beat assigned');
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showProblem(context, e.toString());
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

  String _nameOf(int? id) => '${_members.where((m) => m['id'] == id).firstOrNull?['name'] ?? ''}';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Assign Beat', style: TextStyle(fontWeight: FontWeight.w900))),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: GradientButton(label: 'Assign beat', icon: Icons.route_rounded, busy: _busy, onPressed: _save),
        ),
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        DropdownButtonFormField<int>(
          initialValue: _to,
          isExpanded: true,
          decoration: _deco('Assign to *', Icons.person_rounded),
          items: [for (final m in _members) DropdownMenuItem(value: m['id'] as int, child: Text('${m['name']}'))],
          onChanged: (v) => setState(() => _to = v),
        ),
        const SizedBox(height: 12),
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () async {
            final picked = await showDatePicker(
              context: context,
              initialDate: _date,
              firstDate: DateUtils.dateOnly(DateTime.now()),
              lastDate: DateTime.now().add(const Duration(days: 365)),
            );
            if (picked != null) setState(() => _date = picked);
          },
          child: InputDecorator(
            decoration: _deco('Date *', Icons.event_rounded),
            child: Text(fmtDate(_date), style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
          initialValue: _from,
          isExpanded: true,
          decoration: _deco('Beat from *', Icons.groups_rounded),
          items: [for (final m in _members) DropdownMenuItem(value: m['id'] as int, child: Text('${m['name']}'))],
          onChanged: (v) {
            if (v != null) _loadBeats(v);
          },
        ),
        const SizedBox(height: 14),
        if (_from != null) ...[
          Text('Beats of ${_nameOf(_from)}', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
          const SizedBox(height: 6),
          OutlinedButton.icon(
              onPressed: _newBeat, icon: const Icon(Icons.add_road_rounded), label: const Text('Create a new beat')),
          const SizedBox(height: 6),
          if (_loadingBeats) const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
          if (_beatsError != null) Text(_beatsError!, style: const TextStyle(color: AppColors.danger)),
          if (_beats != null && _beats!.isEmpty)
            const Padding(padding: EdgeInsets.all(12), child: Text('No beats for this employee.', style: TextStyle(color: AppColors.muted))),
          for (final b in _beats ?? const <Map<String, dynamic>>[])
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                onTap: () => setState(() => _beat = b['id'] as int),
                leading: Icon(_beat == b['id'] ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                    color: _beat == b['id'] ? AppColors.primary : AppColors.muted),
                title: Text([asText(b['code']), asText(b['name'])].whereType<String>().join(' · '),
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                subtitle: Text(
                    [
                      if (b['customer_count'] != null || b['outlet_count'] != null) '${b['outlet_count'] ?? b['customer_count']} outlets',
                      (b['state_label'] ?? (b['state'] is Map ? null : b['state'])) == null
                          ? null
                          : asText(b['state_label'] ?? b['state']),
                    ].whereType<String>().join(' · '),
                    style: const TextStyle(fontSize: 12)),
              ),
            ),
        ],
        const SizedBox(height: 8),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('One time'), icon: Icon(Icons.looks_one_rounded)),
            ButtonSegment(value: true, label: Text('Recurrent'), icon: Icon(Icons.repeat_rounded)),
          ],
          selected: {_recurring},
          onSelectionChanged: (v) => setState(() => _recurring = v.first),
        ),
        if (_recurring)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(children: [
              IconButton.filledTonal(
                onPressed: _weeks > 1 ? () => setState(() => _weeks--) : null,
                icon: const Icon(Icons.remove_rounded),
              ),
              Expanded(
                child: Center(
                  child: Text('Every week, for $_weeks ${_weeks == 1 ? 'week' : 'weeks'}',
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
              IconButton.filledTonal(
                onPressed: _weeks < 52 ? () => setState(() => _weeks++) : null,
                icon: const Icon(Icons.add_rounded),
              ),
            ]),
          ),
      ]),
    );
  }
}
