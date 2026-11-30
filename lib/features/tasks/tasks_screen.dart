import 'dart:convert';
import '../../widgets/report_download.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'assign_screens.dart';
import 'assign_beat_screen.dart';
import 'package:uuid/uuid.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/photos.dart';
import '../../core/format.dart';
import '../../core/geo.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../widgets/common.dart';
import '../clients/clients_screen.dart';

const _stateWords = {'todo': 'To do', 'in_progress': 'In progress', 'done': 'Done', 'cancelled': 'Cancelled'};
const _priorityWords = {'0': 'Low', '1': 'Medium', '2': 'High'};

Color taskStateColour(Map<String, dynamic> task) {
  if (task['is_overdue'] == true) return AppColors.danger;
  return switch (task['state']) {
    'done' => AppColors.success,
    'in_progress' => AppColors.primary,
    'cancelled' => AppColors.muted,
    _ => AppColors.warning,
  };
}

String taskStateWord(Map<String, dynamic> task) =>
    task['is_overdue'] == true ? 'Overdue' : (_stateWords[task['state']] ?? '${task['state']}');

/// My tasks, and my team's when I have one.
class TasksScreen extends StatefulWidget {
  const TasksScreen({super.key, this.assignHome = false});

  /// The manager's Assign tab: only the choice of what to assign, with no task list.
  final bool assignHome;

  @override
  State<TasksScreen> createState() => _TasksScreenState();
}

class _TasksScreenState extends State<TasksScreen> with WidgetsBindingObserver {
  /// Assigned tasks change when the other person acts: read again every two minutes while open.
  Timer? _ticker;

  bool _openOnly = true;
  Map<String, dynamic>? _data;
  String? _error;
  bool _loading = true;

  /// Team view and assigning are for manager mode; working as an employee shows only the person's own tasks.
  bool get _isManager => Services.auth.profile!.isManager && Services.managerMode.value;

  /// Manager Mode is the team's tasks only; Employee Mode is the person's own only.
  String get _scope => _isManager ? 'team' : 'mine';

  @override
  void initState() {
    super.initState();
    // The Assign tab shows no list, so it reads none.
    if (_choosingOnly) return;
    Services.refresh.addListener(_quiet);
    WidgetsBinding.instance.addObserver(this);
    _ticker = Timer.periodic(const Duration(minutes: 2), (_) => _quiet());
    _load();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    Services.refresh.removeListener(_quiet);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _quiet();
  }

  /// A reload without the spinner, when something may have changed (a task started or finished anywhere).
  void _quiet() {
    if (mounted && !_loading) _load(silent: true);
  }

  Future<void> _load({bool silent = false}) async {
    setState(() {
      _loading = !silent;
      _error = null;
    });
    try {
      final data = await Services.api.get('/api/v1/tasks', query: {
        'scope': _scope,
        if (_openOnly) 'state': 'todo,in_progress',
      }) as Map<String, dynamic>;
      if (mounted) setState(() => _data = data);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _open(Map<String, dynamic> task) async {
    final changed = await Navigator.of(context).push<bool>(
        MaterialPageRoute(builder: (_) => TaskDetailScreen(task: task, canAct: _scope == 'mine')));
    if (changed == true) _load();
  }

  bool get _choosingOnly => widget.assignHome && _isManager;

  /// "Choose what to assign": a task, or a target for bottles and outlets onboarded.
  Future<void> _assign() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(Icons.add_task_rounded, color: AppColors.primary, size: 24),
                  ),
                  const SizedBox(width: 12),
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Assign', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
                      SizedBox(height: 2),
                      Text('Choose what to assign to your team', style: TextStyle(color: AppColors.muted, fontSize: 13)),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 18),
              ..._assignCards((choice) => Navigator.pop(sheet, choice)),
            ],
          ),
        ),
      ),
    );
    if (choice != null) await _go(choice);
  }

  /// What can be assigned: a card for each.
  List<Widget> _assignCards(ValueChanged<String> onChoose) => [
        _assignOptionCard(
          icon: Icons.assignment_turned_in_rounded,
          iconColor: AppColors.success,
          iconBg: const Color(0xFFDCFCE7),
          title: 'Assign Task',
          subtitle: 'A task to one employee',
          onTap: () => onChoose('task'),
        ),
        const SizedBox(height: 12),
        _assignOptionCard(
          icon: Icons.track_changes_rounded,
          iconColor: AppColors.purple,
          iconBg: const Color(0xFFEDE8FF),
          title: 'Assign Target',
          subtitle: 'Quarterly, monthly or weekly',
          onTap: () => onChoose('target'),
        ),
        const SizedBox(height: 12),
        _assignOptionCard(
          icon: Icons.storefront_rounded,
          iconColor: AppColors.warning,
          iconBg: const Color(0xFFFFEDD5),
          title: 'Assign Outlet',
          subtitle: 'Give outlets to an employee',
          onTap: () => onChoose('outlet'),
        ),
        const SizedBox(height: 12),
        _assignOptionCard(
          icon: Icons.route_rounded,
          iconColor: AppColors.primary,
          iconBg: const Color(0xFFDBEAFE),
          title: 'Assign Beat',
          subtitle: 'Give a beat for a date',
          onTap: () => onChoose('beat'),
        ),
      ];

  /// Goes on to the form of the chosen kind.
  Future<void> _go(String choice) async {
    if (choice == 'task') {
      await _newTask();
    } else if (choice == 'target' && mounted) {
      // First: For Sales or For Merchandisers.
      final forWhom = await askAssignFor(context, 'Assign Target');
      if (forWhom == null || !mounted) return;
      final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
          builder: (_) => forWhom == 'sales' ? const SalesTargetScreen() : const MerchTargetScreen()));
      // The Team Target card on Home reads the new target.
      if (saved == true) Services.refresh.value++;
    } else if (choice == 'beat' && mounted) {
      await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const AssignBeatScreen()));
    } else if (choice == 'outlet' && mounted) {
      final forWhom = await askAssignFor(context, 'Assign Outlet');
      if (forWhom == null || !mounted) return;
      await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => AssignOutletScreen(forWhom: forWhom)));
    }
  }

  Widget _assignOptionCard({
    required IconData icon,
    required Color iconColor,
    required Color iconBg,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(color: iconBg, borderRadius: BorderRadius.circular(14)),
                child: Icon(icon, color: iconColor, size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                    const SizedBox(height: 3),
                    Text(subtitle, style: const TextStyle(fontSize: 12.5, color: AppColors.muted, height: 1.25)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Icon(Icons.chevron_right_rounded, color: AppColors.muted, size: 20),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _newTask() async {
    final created = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const NewTaskScreen()));
    if (created == true && !_choosingOnly) {
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_choosingOnly) {
      return Scaffold(
        appBar: AppBar(title: const Text('Assign')),
        body: ListView(padding: EdgeInsets.fromLTRB(16, 8, 16, MediaQuery.paddingOf(context).bottom + 96), children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(2, 0, 2, 14),
            child: Text('Choose what to assign to your team', style: TextStyle(color: AppColors.muted, fontSize: 13.5)),
          ),
          ..._assignCards(_go),
        ]),
      );
    }
    final tasks = ((_data?['tasks'] as List?) ?? []).cast<Map<String, dynamic>>();
    final summary = (_data?['summary'] as Map?)?.cast<String, dynamic>() ?? const {};
    return Scaffold(
      appBar: AppBar(title: Text(_isManager ? 'Assign' : 'Tasks'), actions: [const ReportDownloadButton(reportKey: 'tasks', title: 'Tasks')]),
      // Lifted above the bottom bar (the app's bar sits over the page) and centred, clear of the chat bar on the right.
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: _isManager
          ? Padding(
              padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
              child: FloatingActionButton.extended(
                onPressed: _assign,
                icon: const Icon(Icons.add_rounded),
                label: const Text('Assign'),
              ),
            )
          : null,
      body: Column(
        children: [
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    FilterChip(
                      label: const Text('Open only'),
                      selected: _openOnly,
                      onSelected: (value) {
                        setState(() => _openOnly = value);
                        _load();
                      },
                    ),
                    const Spacer(),
                    if (summary.isNotEmpty)
                      Text('${summary['open']} open · ${summary['overdue']} overdue',
                          style: const TextStyle(color: AppColors.muted, fontSize: 12.5)),
                  ],
                ),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: _error != null
                ? ErrorView(message: _error!, onRetry: _load)
                : RefreshIndicator(
                    onRefresh: _load,
                    child: tasks.isEmpty && !_loading
                        ? ListView(children: const [
                            SizedBox(height: 120),
                            Icon(Icons.task_alt_rounded, size: 56, color: AppColors.muted),
                            SizedBox(height: 10),
                            Center(child: Text('No tasks here', style: TextStyle(color: AppColors.muted))),
                          ])
                        : ListView.builder(
                            padding: EdgeInsets.fromLTRB(0, 0, 0, MediaQuery.paddingOf(context).bottom + 96),
                            itemCount: tasks.length,
                            itemBuilder: (context, i) => _TaskTile(
                              task: tasks[i],
                              showEmployee: _scope == 'team',
                              onTap: () => _open(tasks[i]),
                            ),
                          ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _TaskTile extends StatelessWidget {
  const _TaskTile({required this.task, required this.showEmployee, required this.onTap});

  final Map<String, dynamic> task;
  final bool showEmployee;
  final VoidCallback onTap;

  static Widget _tag(String text, Color colour, {IconData? icon}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: colour.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(10)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 11, color: colour), const SizedBox(width: 3)],
          Text(text, style: TextStyle(color: colour, fontSize: 11, fontWeight: FontWeight.w800)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final colour = taskStateColour(task);
    final customer = (task['customer'] as Map?)?['name'];
    final employee = (task['employee'] as Map?)?['name'];
    final type = asText(task['category_label']) ?? '${task['name']}';
    final priority = '${task['priority'] ?? '0'}';
    final priorityColour = priority == '2' ? AppColors.danger : (priority == '1' ? AppColors.warning : AppColors.success);
    final territory = task['territory'];
    final overdue = task['is_overdue'] == true;
    final state = '${task['state']}';
    final meta = <Widget>[
      if (task['due'] != null)
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.event_rounded, size: 13, color: overdue ? AppColors.danger : AppColors.muted),
          const SizedBox(width: 3),
          Text('${overdue ? 'Overdue · ' : ''}${task['due']}',
              style: TextStyle(fontSize: 12, fontWeight: overdue ? FontWeight.w800 : FontWeight.w500, color: overdue ? AppColors.danger : AppColors.muted)),
        ]),
      if (showEmployee && employee != null)
        Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.person_rounded, size: 13, color: AppColors.muted),
          const SizedBox(width: 3),
          Flexible(child: Text('$employee', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: AppColors.muted))),
        ]),
    ];
    return InkWell(
      onTap: onTap,
      child: Container(
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.border))),
        padding: const EdgeInsets.fromLTRB(0, 10, 14, 10),
        child: IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(width: 4, margin: const EdgeInsets.only(right: 12), color: colour),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                // 1: the task type and its priority
                Row(children: [
                  Expanded(
                    child: Text(type, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
                  ),
                  const SizedBox(width: 8),
                  _tag(_priorityWords[priority] ?? 'Low', priorityColour),
                ]),
                // 2: the contact and whether it is in the person's own territory
                if (customer != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Row(children: [
                      const Icon(Icons.storefront_rounded, size: 14, color: AppColors.primary),
                      const SizedBox(width: 4),
                      Flexible(child: Text('$customer', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                      if (territory != null) ...[
                        const SizedBox(width: 6),
                        _tag(territory == 'own' ? 'Own territory' : 'Other territory', territory == 'own' ? AppColors.success : AppColors.warning),
                      ],
                    ]),
                  ),
                // 3: the due date and the employee
                if (meta.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Row(children: [
                      for (final (i, w) in meta.indexed) ...[if (i > 0) const SizedBox(width: 12), Flexible(child: w)],
                      if (state == 'in_progress' || state == 'done') ...[
                        const SizedBox(width: 8),
                        _tag(state == 'done' ? 'Done' : 'In progress', state == 'done' ? AppColors.success : AppColors.primary),
                      ],
                    ]),
                  ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// One task: what it is, and Start / Finish for its assignee.
class TaskDetailScreen extends StatefulWidget {
  const TaskDetailScreen({super.key, required this.task, required this.canAct});

  final Map<String, dynamic> task;
  final bool canAct;

  @override
  State<TaskDetailScreen> createState() => _TaskDetailScreenState();
}

class _TaskDetailScreenState extends State<TaskDetailScreen> {
  late Map<String, dynamic> _task = widget.task;
  final _note = TextEditingController();
  List<int>? _photo;
  bool _busy = false;
  bool _changed = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _takePhoto() async {
    final bytes = await takePhoto(ImageSource.camera);
    if (bytes == null) return;
    if (mounted) setState(() => _photo = bytes);
  }

  Future<void> _act(String action) async {
    if (action == 'done' && _task['requires_photo'] == true && _photo == null) {
      showProblem(context, 'Take a photo to finish this task.');
      return;
    }
    setState(() => _busy = true);
    try {
      final body = <String, dynamic>{};
      if (_task['onsite_only'] == true) {
        try {
          final pos = await currentPosition();
          body['lat'] = pos.latitude;
          body['lng'] = pos.longitude;
        } catch (_) {
          if (mounted) showProblem(context, 'Switch on your location: this task can only be done at the customer.');
          return;
        }
      }
      if (action == 'done') {
        body['note'] = _note.text.trim();
        if (_photo != null) body['photo'] = base64Encode(_photo!);
        try {
          final pos = await currentPosition(recentOk: true);
          body['lat'] = pos.latitude;
          body['lng'] = pos.longitude;
        } catch (_) {
          // Location is a nice-to-have on a finished task, not a blocker.
        }
      }
      final result = await Services.outbox.submit('/api/v1/tasks/${_task['id']}/$action', body,
          label: '${action == 'done' ? 'Finish' : 'Start'} task · ${_task['name']}');
      final task = result.queued
          ? {..._task, 'state': action == 'done' ? 'done' : 'in_progress', 'is_overdue': false}
          : result.map;
      if (!mounted) return;
      setState(() {
        _task = task;
        _changed = true;
      });
      final word = action == 'done' ? 'Task finished' : 'Task started';
      showSnack(context, result.queued ? '$word · Saved on the phone · it will sync when you are back online' : word);
      settleAndRefresh();
    } catch (e) {
      if (mounted) showProblem(context, e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final task = _task;
    final colour = taskStateColour(task);
    final open = task['state'] == 'todo' || task['state'] == 'in_progress';
    final visitTypeStr = task['visit_type'] != null
        ? ('${task['visit_type']}'.toLowerCase() == 'onsite' ? 'Onsite' : 'Offsite')
        : null;
    final customer = (task['customer'] as Map?)?['name'] as String?;
    final territory = task['territory'];
    final priority = '${task['priority'] ?? '0'}';
    final priorityColour = priority == '2' ? AppColors.danger : (priority == '1' ? AppColors.warning : AppColors.success);
    final title = (task['category_label'] as String?) ?? '${task['name']}';
    final state = '${task['state']}';
    final details = <(IconData, String, String?)>[
      (Icons.person_rounded, 'Assigned to', (task['employee'] as Map?)?['name'] as String?),
      (Icons.event_rounded, 'Due', task['due'] as String?),
      (Icons.supervisor_account_rounded, 'Given by', task['assigned_by'] as String?),
      (Icons.check_circle_rounded, 'Finished', task['done_at'] == null ? null : fmtTime(task['done_at'])),
      if (state == 'done' && visitTypeStr != null) (Icons.place_rounded, 'Visit type', visitTypeStr),
      (Icons.notes_rounded, 'Completion note', task['done_note'] as String?),
    ];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Task')),
        body: ListView(
          padding: EdgeInsets.fromLTRB(16, 8, 16, MediaQuery.paddingOf(context).bottom + 96),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 1: the task type and its priority
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(child: Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900))),
                      const SizedBox(width: 8),
                      _TaskTile._tag(_priorityWords[priority] ?? 'Low', priorityColour),
                    ]),
                    // 2: the contact and whether it is in the person's own territory
                    if (customer != null) ...[
                      const SizedBox(height: 10),
                      Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                        const Icon(Icons.storefront_rounded, size: 18, color: AppColors.primary),
                        Text(customer, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                        if (territory != null)
                          _TaskTile._tag(territory == 'own' ? 'Own territory' : 'Other territory',
                              territory == 'own' ? AppColors.success : AppColors.warning),
                      ]),
                    ],
                    // 3: how it is done and where it stands (a plain To do is not repeated)
                    Builder(builder: (_) {
                      final chips = <Widget>[
                        if (task['onsite_only'] == true)
                          _TaskTile._tag('Onsite only · within ${task['onsite_m']} m', AppColors.primary, icon: Icons.my_location_rounded),
                        if (task['requires_photo'] == true)
                          _TaskTile._tag('Photo required', AppColors.purple, icon: Icons.photo_camera_rounded),
                        if (task['is_overdue'] == true || state != 'todo') _TaskTile._tag(taskStateWord(task), colour),
                      ];
                      return chips.isEmpty
                          ? const SizedBox.shrink()
                          : Padding(padding: const EdgeInsets.only(top: 12), child: Wrap(spacing: 8, runSpacing: 6, children: chips));
                    }),
                    if (task['description'] != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: const Color(0xFFF8FAFC), borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AppColors.border)),
                        child: Text('${task['description']}', style: const TextStyle(height: 1.4)),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Column(children: [
                  for (final d in details)
                    if ((d.$3 ?? '').isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Row(children: [
                          Icon(d.$1, size: 18, color: AppColors.primary),
                          const SizedBox(width: 10),
                          Text(d.$2, style: const TextStyle(color: AppColors.muted, fontSize: 13)),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(d.$3!, textAlign: TextAlign.end,
                                style: const TextStyle(color: AppColors.text, fontSize: 14.5, fontWeight: FontWeight.w700)),
                          ),
                        ]),
                      ),
                ]),
              ),
            ),
            if (widget.canAct && open) ...[
              const SizedBox(height: 8),
              if (task['state'] == 'todo')
                GradientButton(label: 'Start task', icon: Icons.play_arrow_rounded, busy: _busy, onPressed: () => _act('start'))
              else ...[
                TextField(
                  controller: _note,
                  maxLines: 3,
                  decoration: const InputDecoration(labelText: 'What was done? (optional)'),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _takePhoto,
                  icon: Icon(_photo == null ? Icons.photo_camera_rounded : Icons.check_rounded),
                  label: Text(_photo == null
                      ? (task['requires_photo'] == true ? 'Take photo (required)' : 'Add a photo')
                      : 'Photo added · retake'),
                ),
                const SizedBox(height: 10),
                GradientButton(
                  label: 'Finish task',
                  icon: Icons.task_alt_rounded,
                  gradient: AppColors.successGradient,
                  busy: _busy,
                  onPressed: () => _act('done'),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// A manager gives a task to someone in their team.

/// Assign Task: Assign to, Date, Task category and, for an outlet task, the client. Description is
/// compulsory for an Adhoc Task and optional for the others.
class NewTaskScreen extends StatefulWidget {
  const NewTaskScreen({super.key});

  @override
  State<NewTaskScreen> createState() => _NewTaskScreenState();
}

/// The task categories, as code and label. Codes match the field-task flows where one exists.
const taskCategories = <(String, String)>[
  ('client_visit', 'Client Visit'),
  ('new_lead', 'New Lead'),
  ('lead_follow_up', 'New Lead Follow Up'),
  ('new_po', 'New PO'),
  ('collect_payment', 'Collect Payment'),
  ('adhoc', 'Adhoc Task'),
  ('sample_collection', 'Sample Collection'),
  ('marketing_supply', 'Marketing Material Supply'),
  ('events', 'Events'),
];

/// Categories done at one outlet: the client is picked from the list and is compulsory.
const outletTaskCategories = {'client_visit', 'lead_follow_up', 'new_po', 'collect_payment', 'sample_collection', 'marketing_supply'};

class _NewTaskScreenState extends State<NewTaskScreen> {
  final _form = GlobalKey<FormState>();
  final _description = TextEditingController();
  List<Map<String, dynamic>> _members = [];
  int? _employeeId;
  DateTime _date = DateUtils.dateOnly(DateTime.now());
  String? _category;
  int? _partnerId;
  String? _partnerName;
  /// Category code -> metres, for the categories the task type says must be done at the customer.
  Map<String, int> _onsiteRules = {};
  bool get _onsiteOnly => _partnerId != null && _category != null && _onsiteRules.containsKey(_category);

  /// Whether the chosen client is in the territory of the person the task is for (null until known).
  bool? _inTerritory;
  String? _clientTerritory;
  bool _photo = false;
  String _priority = '0';
  bool _busy = false;

  bool get _needsClient => outletTaskCategories.contains(_category);
  bool get _needsDescription => _category == 'adhoc';

  @override
  void initState() {
    super.initState();
    Services.api.get('/api/v1/tasks/categories').then((rows) {
      final rules = <String, int>{
        for (final row in (rows as List).whereType<Map>())
          if (row['onsite_only'] == true) '${row['code']}': (row['onsite_m'] as num?)?.toInt() ?? 150,
      };
      if (mounted) setState(() => _onsiteRules = rules);
    }).catchError((Object _) {});
    Services.api.get('/api/v1/reports').then((data) {
      final members = (((data as Map)['members'] as List?) ?? []).cast<Map<String, dynamic>>().toList()
        ..sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
      if (mounted) setState(() => _members = members);
    }).catchError((Object e) {
      if (mounted) showProblem(context, e.toString());
    });
  }

  @override
  void dispose() {
    _description.dispose();
    super.dispose();
  }

  Future<void> _checkTerritory() async {
    if (_partnerId == null || _employeeId == null) {
      setState(() => _inTerritory = null);
      return;
    }
    final partner = _partnerId, person = _employeeId;
    try {
      final d = await Services.api.get('/api/v1/tasks/territory-check',
          query: {'employee_id': '$person', 'partner_id': '$partner'}) as Map;
      if (!mounted || partner != _partnerId || person != _employeeId) return;
      setState(() {
        _inTerritory = d['in_territory'] == true;
        _clientTerritory = d['client_territory'] as String?;
      });
    } catch (_) {
      if (mounted) setState(() => _inTerritory = null);
    }
  }

  Future<void> _pickClient() async {
    final client = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(builder: (_) => const ClientsScreen(pickMode: true, title: 'Choose client')),
    );
    if (client != null && mounted) {
      setState(() {
        _partnerId = client['id'] as int;
        _partnerName = '${client['name']}';
        _inTerritory = null;
      });
      _checkTerritory();
    }
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    if (_needsClient && _partnerId == null) {
      showProblem(context, 'Choose the client for this task.');
      return;
    }
    final label = taskCategories.firstWhere((c) => c.$1 == _category).$2;
    setState(() => _busy = true);
    try {
      await Services.outbox.submit('/api/v1/tasks', {
        'uuid': const Uuid().v4(),
        'name': _partnerName != null ? '$label · $_partnerName' : label,
        'category': _category,
        'description': _description.text.trim(),
        'employee_id': _employeeId,
        if (_partnerId != null) 'partner_id': _partnerId,
        'requires_photo': _photo,
        'priority': _priority,
        'date': fmtDate(_date),
        'date_deadline': fmtDate(_date),
      });
      if (!mounted) return;
      showSnack(context, 'Task assigned');
      settleAndRefresh();
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showProblem(context, e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  InputDecoration _deco(String label, IconData icon, {String? hint}) => InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon, color: AppColors.primary),
        filled: true,
        fillColor: const Color(0xFFF8FAFC),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: AppColors.border)),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Assign Task', style: TextStyle(fontWeight: FontWeight.w900))),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: GradientButton(label: 'Assign task', icon: Icons.send_rounded, busy: _busy, onPressed: _save),
        ),
      ),
      body: Form(
        key: _form,
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
          DropdownButtonFormField<int>(
            initialValue: _employeeId,
            isExpanded: true,
            decoration: _deco('Assign to *', Icons.person_rounded),
            items: [for (final m in _members) DropdownMenuItem(value: m['id'] as int, child: Text('${m['name']}'))],
            onChanged: (v) {
              setState(() => _employeeId = v);
              _checkTerritory();
            },
            validator: (v) => v == null ? 'Choose the employee' : null,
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
          DropdownButtonFormField<String>(
            initialValue: _category,
            isExpanded: true,
            decoration: _deco('Task category *', Icons.category_rounded),
            items: [for (final (code, label) in taskCategories) DropdownMenuItem(value: code, child: Text(label))],
            onChanged: (v) => setState(() {
              _category = v;
            }),
            validator: (v) => v == null ? 'Choose the task category' : null,
          ),
          const SizedBox(height: 12),
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: _pickClient,
            child: InputDecorator(
              decoration: _deco(_needsClient ? 'Client *' : 'Client (optional)', Icons.storefront_rounded),
              child: Row(children: [
                Expanded(
                  child: Text(_partnerName ?? 'Choose the client',
                      style: TextStyle(fontWeight: FontWeight.w700, color: _partnerName == null ? AppColors.muted : null)),
                ),
                if (_partnerName != null && !_needsClient)
                  GestureDetector(
                      onTap: () => setState(() {
                            _partnerId = null;
                            _partnerName = null;
                            _inTerritory = null;
                          }),
                      child: const Icon(Icons.close_rounded, size: 18)),
                const Icon(Icons.arrow_drop_down_rounded),
              ]),
            ),
          ),
          if (_partnerId != null && _inTerritory != null)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: (_inTerritory! ? AppColors.success : AppColors.warning).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(_inTerritory! ? Icons.check_circle_rounded : Icons.swap_horiz_rounded,
                        size: 15, color: _inTerritory! ? AppColors.success : AppColors.warning),
                    const SizedBox(width: 5),
                    Text(
                      _inTerritory! ? 'Own territory' : 'Other territory${_clientTerritory != null ? ' · $_clientTerritory' : ''}',
                      style: TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w800, color: _inTerritory! ? AppColors.success : AppColors.warning),
                    ),
                  ]),
                ),
              ),
            ),
          if (_partnerId != null)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _onsiteOnly,
              // Set by the task type: it cannot be changed here.
              onChanged: null,
              title: const Text('Onsite only', style: TextStyle(fontWeight: FontWeight.w800)),
              subtitle: Text(_onsiteOnly
                  ? 'Set by the task type: started and finished only within ${_onsiteRules[_category]} m of the customer'
                  : 'Set by the task type: this task can be done from anywhere'),
            ),
          const SizedBox(height: 4),
          DropdownButtonFormField<String>(
            initialValue: _priority,
            decoration: _deco('Priority', Icons.flag_rounded),
            items: const [
              DropdownMenuItem(value: '0', child: Text('Low')),
              DropdownMenuItem(value: '1', child: Text('Medium')),
              DropdownMenuItem(value: '2', child: Text('High')),
            ],
            onChanged: (v) => setState(() => _priority = v ?? '0'),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _photo,
            onChanged: (v) => setState(() => _photo = v),
            title: const Text('Photo required to finish', style: TextStyle(fontWeight: FontWeight.w800)),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _description,
            minLines: 3,
            maxLines: 6,
            decoration: _deco(_needsDescription ? 'Description *' : 'Description (optional)', Icons.notes_rounded,
                hint: 'Add a note – compulsory only for Adhoc Task'),
            validator: (v) => _needsDescription && (v ?? '').trim().isEmpty ? 'A description is compulsory for an Adhoc Task' : null,
          ),
        ]),
      ),
    );
  }
}
