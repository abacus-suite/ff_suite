import 'package:flutter/material.dart';

import '../../core/format.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../widgets/common.dart';
import '../beat/plan_beat_screen.dart';
import '../reports/summary_drill.dart';
import '../../widgets/skeleton.dart';

/// The team by level: the people under a head, their figures, and a way down.
///
/// The filter says whose figures are counted and listed: the head's direct team (the default), that team with
/// everybody under it, the head alone, or all of them. A row carries that person's own figures, and where the teams
/// are counted in, a person with a team shows theirs and the team's together. Tap a person to see who is under them.
class TeamTreeScreen extends StatefulWidget {
  const TeamTreeScreen({super.key, this.rootId, this.rootName});

  final int? rootId;
  final String? rootName;

  @override
  State<TeamTreeScreen> createState() => _TeamTreeScreenState();
}

class _TeamTreeScreenState extends State<TeamTreeScreen> {
  Map<String, dynamic>? _data;
  bool _loading = true;
  /// 'team' (direct, the default), 'sub' (direct and everybody under them), 'me', 'all'.
  String _scope = 'team';
  String? _error;
  String _period = 'month';
  DateTimeRange? _custom;
  String _find = '';

  DateTimeRange get _range {
    final today = DateUtils.dateOnly(DateTime.now());
    if (_period == 'custom' && _custom != null) return _custom!;
    return switch (_period) {
      'today' => DateTimeRange(start: today, end: today),
      'week' => DateTimeRange(start: today.subtract(Duration(days: today.weekday - 1)), end: today),
      _ => DateTimeRange(start: DateTime(today.year, today.month, 1), end: today),
    };
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await Services.api.get('/api/v1/team/tree', query: {
        if (widget.rootId != null) 'root': widget.rootId,
        'start': fmtDate(_range.start),
        'end': fmtDate(_range.end),
        // Every level at once, so changing the filter needs no new request.
        'expand': 1,
      }) as Map<String, dynamic>;
      if (mounted) setState(() => _data = data);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String get _currency => '${_data?['currency'] ?? 'INR'}';

  Future<void> _pickDates() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final picked = await showDateRangePicker(
      context: context,
      firstDate: today.subtract(const Duration(days: 730)),
      lastDate: today,
      initialDateRange: _range,
    );
    if (picked == null) return;
    setState(() {
      _period = 'custom';
      _custom = picked;
    });
    _load();
  }

  void _drill(Map<String, dynamic> person) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => TeamTreeScreen(rootId: person['id'] as int, rootName: '${person['name']}'),
    ));
  }

  void _reports(Map<String, dynamic> person) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => EmployeeReportScreen(
        memberId: '${person['id']}',
        name: '${person['name']}',
        start: _range.start,
        end: _range.end,
      ),
    ));
  }

  /// Everyone in the tree as (person, depth), for the expanded list and the search.
  List<(Map<String, dynamic>, int)> _flatten(Map<String, dynamic> node, int depth) {
    final out = <(Map<String, dynamic>, int)>[];
    for (final child in ((node['children'] as List?) ?? []).cast<Map<String, dynamic>>()) {
      out.add((child, depth));
      out.addAll(_flatten(child, depth + 1));
    }
    return out;
  }

  /// The people the filter counts and lists, as (person, depth).
  List<(Map<String, dynamic>, int)> _people(Map<String, dynamic> root) => switch (_scope) {
        'me' => [(root, 0)],
        'sub' => _flatten(root, 0),
        'all' => [(root, 0), ..._flatten(root, 1)],
        _ => [for (final child in ((root['children'] as List?) ?? []).cast<Map<String, dynamic>>()) (child, 0)],
      };

  static const _scopes = [
    ('team', 'My team', 'The people directly under', Icons.group_rounded),
    ('sub', 'My team + their teams', 'The direct team and everybody under them', Icons.account_tree_rounded),
    ('me', 'Only me', 'One person\'s own figures', Icons.person_rounded),
    ('all', 'All', 'Everybody, the head included', Icons.groups_rounded),
  ];

  /// The filter's name; on somebody else's team it is not "mine".
  String _scopeLabel(String key) {
    final label = _scopes.firstWhere((s) => s.$1 == key).$2;
    return widget.rootId == null ? label : label.replaceFirst('My team', 'Team').replaceFirst('Only me', 'Only this person');
  }

  /// The chip's few words; the list it opens names each choice in full.
  String get _shortLabel => switch (_scope) {
        'sub' => 'All levels',
        'me' => widget.rootId == null ? 'Only me' : 'Only them',
        'all' => 'All',
        _ => widget.rootId == null ? 'My team' : 'Team',
      };

  Future<void> _chooseScope() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final (key, _, hint, icon) in _scopes)
            ListTile(
              leading: Icon(icon, color: AppColors.primary),
              title: Text(_scopeLabel(key), style: const TextStyle(fontWeight: FontWeight.w800)),
              subtitle: Text(key == 'team' ? '$hint ${widget.rootName ?? 'you'}' : hint, style: const TextStyle(fontSize: 12)),
              trailing: _scope == key ? const Icon(Icons.check_rounded, color: AppColors.primary) : null,
              onTap: () => Navigator.pop(sheet, key),
            ),
        ]),
      ),
    );
    if (choice != null && mounted) setState(() => _scope = choice);
  }

  String _heading(String name) => switch (_scope) {
        'me' => name,
        'sub' => 'Team of $name and their teams',
        'all' => '$name and everyone under',
        _ => 'Directly under $name',
      };

  @override
  Widget build(BuildContext context) {
    final root = (_data?['root'] as Map?)?.cast<String, dynamic>();
    final path = ((_data?['path'] as List?) ?? []).cast<Map<String, dynamic>>();
    final needle = _find.trim().toLowerCase();
    final people = root == null ? <(Map<String, dynamic>, int)>[] : _people(root);
    final searchable = _scope == 'sub' || _scope == 'all';
    var rows = people;
    if (searchable && needle.isNotEmpty) {
      rows = rows
          .where((r) => '${r.$1['name']} ${r.$1['code'] ?? ''} ${r.$1['job'] ?? ''}'.toLowerCase().contains(needle))
          .toList();
    }
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text(widget.rootName ?? 'My Team', style: const TextStyle(fontWeight: FontWeight.w900))),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          // Room for the bottom bar that sits over the page, and the chat button above it.
          padding: EdgeInsets.fromLTRB(16, 4, 16, MediaQuery.paddingOf(context).bottom + 80),
          children: [
            if (path.length > 1)
              SizedBox(
                height: 32,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final (i, p) in path.indexed) ...[
                      if (i > 0) const Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.muted),
                      Center(
                        child: Text('${p['name']}',
                            style: TextStyle(
                                fontSize: 12.5,
                                color: i == path.length - 1 ? AppColors.text : AppColors.muted,
                                fontWeight: i == path.length - 1 ? FontWeight.w800 : FontWeight.w500)),
                      ),
                    ],
                  ],
                ),
              ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  IconButton.outlined(
                    onPressed: _pickDates,
                    isSelected: _period == 'custom',
                    icon: const Icon(Icons.calendar_month_rounded, size: 20),
                  ),
                  const SizedBox(width: 6),
                  for (final (key, label) in [('today', 'Today'), ('week', 'This week'), ('month', 'This month')])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(label),
                        selected: _period == key,
                        onSelected: (_) {
                          setState(() => _period = key);
                          _load();
                        },
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (_loading && root == null)
              const Padding(padding: EdgeInsets.all(40), child: const LoadingView()),
            if (_error != null && root == null) ErrorView(message: _error!, onRetry: _load),
            if (root != null) ...[
              Align(
                alignment: Alignment.centerRight,
                // A small chip, as wide as its words, like the other filters.
                child: ActionChip(
                  visualDensity: VisualDensity.compact,
                  avatar: const Icon(Icons.people_alt_rounded, size: 16, color: AppColors.primary),
                  label: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(_shortLabel, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                    const Icon(Icons.arrow_drop_down_rounded, size: 18),
                  ]),
                  onPressed: _chooseScope,
                ),
              ),
              const SizedBox(height: 8),
              _headCard(root, [for (final row in people) row.$1]),
              const SizedBox(height: 12),
              Text(_heading('${root['name']}'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              if (searchable)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextFormField(
                    initialValue: _find,
                    onChanged: (v) => setState(() => _find = v),
                    decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search_rounded), hintText: 'Search name, code or role', isDense: true),
                  ),
                ),
              if (rows.isEmpty)
                const EmptyView(icon: Icons.groups_rounded, text: 'Nobody reports here yet'),
              for (final (person, depth) in rows) _personCard(person, depth, isRoot: person['id'] == root['id']),
            ],
          ],
        ),
      ),
    );
  }

  /// The head's name, with the figures of the people the filter counts.
  Widget _headCard(Map<String, dynamic> p, List<Map<String, dynamic>> counted) {
    num total(String key) => counted.fold<num>(0, (sum, person) => sum + ((person[key] as num?) ?? 0));
    Widget tile(String value, String label, IconData icon) => Expanded(
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 3),
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(16)),
            child: Column(children: [
              Icon(icon, color: Colors.white, size: 16),
              const SizedBox(height: 4),
              FittedBox(child: Text(value, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 15.5))),
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 10.5)),
            ]),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: [Color(0xFF1B3A7A), Color(0xFF2563EB), Color(0xFF06B6D4)], begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(26),
        boxShadow: [BoxShadow(color: const Color(0xFF2563EB).withValues(alpha: 0.28), blurRadius: 20, offset: const Offset(0, 9))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            CircleAvatar(
              radius: 27,
              backgroundColor: Colors.white,
              child: Text('${p['name']}'.isEmpty ? '?' : '${p['name']}'[0].toUpperCase(),
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 24, color: AppColors.primary)),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${p['name']}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 19)),
                Text('${p['job'] ?? ''}'.toUpperCase(), style: const TextStyle(color: Colors.white, fontSize: 11.5)),
              ]),
            ),
          ]),
          const SizedBox(height: 14),
          Row(children: [
            tile('${counted.length}', _scope == 'me' || _scope == 'all' ? 'People' : 'Team', Icons.groups_rounded),
            tile('${counted.where((x) => x['punched_in'] == true).length}', 'Working', Icons.directions_walk_rounded),
            tile('${total('visits')}', 'Visits', Icons.storefront_rounded),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            tile(fmtQty(total('bottles')), 'No. of bottles sold', Icons.local_drink_rounded),
            tile(fmtMoney((p['team_overdue'] as num?) ?? 0, _currency), 'Overdue', Icons.receipt_long_rounded),
          ]),
          if (widget.rootId != null) ...[
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => PlannedDaysScreen(member: '${p['id']}', memberName: '${p['name']}', start: DateUtils.dateOnly(DateTime.now())),
              )),
              style: FilledButton.styleFrom(backgroundColor: Colors.white.withValues(alpha: 0.2), foregroundColor: Colors.white),
              icon: const Icon(Icons.event_note_rounded),
              label: const Text('Beat plan'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _personCard(Map<String, dynamic> p, int depth, {bool isRoot = false}) {
    // The head's own row has nowhere further down to go.
    final hasTeam = !isRoot && (p['direct_count'] as num? ?? 0) > 0;
    // With the teams under them counted in, somebody who has a team shows their own and their whole team's figures
    // together; otherwise the row is the person's own.
    final withTeam = hasTeam && (_scope == 'sub' || _scope == 'all');
    final bottles = ((withTeam ? p['team_bottles'] : p['bottles']) as num?) ?? 0;
    final visits = (withTeam ? p['team_visits'] : p['visits']) ?? 0;
    Widget pill(IconData icon, String text, Color c) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(color: c.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 13, color: c),
            const SizedBox(width: 4),
            Text(text, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: c)),
          ]),
        );
    return Padding(
      padding: EdgeInsets.only(left: depth * 16.0, top: 10),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [BoxShadow(color: const Color(0xFF1B3A7A).withValues(alpha: 0.06), blurRadius: 12, offset: const Offset(0, 4))],
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => hasTeam ? _drill(p) : _reports(p),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 6, 12),
            child: Row(children: [
              _avatar(p, 23),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${p['name']}', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
                  Text([if (p['job'] != null) p['job'], if (hasTeam) '${p['team_count']} under'].join(' · '),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.muted, fontSize: 12.5)),
                  const SizedBox(height: 7),
                  Wrap(spacing: 6, runSpacing: 4, children: [
                    pill(Icons.storefront_rounded, '$visits visits', AppColors.purple),
                    pill(Icons.local_drink_rounded, '${fmtQty(bottles)} bottles', AppColors.primary),
                    if (hasTeam) pill(Icons.groups_rounded, '${p['direct_count']} direct', AppColors.success),
                    if (withTeam) pill(Icons.functions_rounded, 'with team', AppColors.warning),
                  ]),
                ]),
              ),
              IconButton(
                tooltip: 'Reports',
                icon: const Icon(Icons.bar_chart_rounded, color: AppColors.primary),
                onPressed: () => _reports(p),
              ),
              if (hasTeam) const Icon(Icons.chevron_right_rounded, color: AppColors.muted),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _avatar(Map<String, dynamic> p, double radius) {
    final name = '${p['name']}';
    return Stack(
      children: [
        CircleAvatar(
          radius: radius,
          backgroundColor: AppColors.primary.withValues(alpha: 0.1),
          child: Text(name.isNotEmpty ? name[0].toUpperCase() : '?',
              style: TextStyle(color: AppColors.primary, fontWeight: FontWeight.w800, fontSize: radius * 0.8)),
        ),
        Positioned(
          right: 0,
          bottom: 0,
          child: Container(
            width: radius * 0.5,
            height: radius * 0.5,
            decoration: BoxDecoration(
              color: p['punched_in'] == true ? AppColors.success : const Color(0xFFCBD5E1),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
            ),
          ),
        ),
      ],
    );
  }
}
