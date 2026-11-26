import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../core/format.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../widgets/common.dart';
import '../attendance/overtime_screen.dart' show decideOvertime, overtimeCard;
import '../attendance/regularisation_screen.dart' show reasons;
import '../../widgets/documents.dart';
import '../../widgets/skeleton.dart';
import 'note_flow_screen.dart';
import 'onboard_review.dart';

/// One quick-access place for everything a manager has to decide, sorted into categories with the
/// number waiting on each. Tap a category to see only its requests.
class ApprovalsScreen extends StatefulWidget {
  const ApprovalsScreen({super.key, this.start});

  /// A category to open on, e.g. from a shortcut.
  final String? start;

  @override
  State<ApprovalsScreen> createState() => _ApprovalsScreenState();
}

class _ApprovalsScreenState extends State<ApprovalsScreen> {
  final Map<String, List<Map<String, dynamic>>> _items = {};
  bool _loading = true;
  String? _error;
  final Set<String> _busy = {};

  /// The two review flows behind the "Outlet to Distributor" and "Distributor to Kumbayah" tiles; null while the
  /// server has no such call (then the tiles still open the old notes and returns approvals).
  final Map<String, Map<String, dynamic>?> _flows = {};
  static const _flowOf = {'notes': 'outlet_distributor', 'returns': 'distributor_kumbayah'};

  /// Distributor payments are approved by the distributor; here the manager only reviews them.
  static const _reviewOnly = {'handovers', 'deposits'};

  /// "Distributor approved" or "Waiting for distributor", from the server's state.
  static String _distributorStatus(Map<String, dynamic> r) {
    final label = asText(r['status_label'] ?? r['distributor_status']);
    if (label != null) return label;
    final s = '${r['distributor_state'] ?? r['state'] ?? ''}'.toLowerCase();
    if (s == 'rejected') return 'Rejected by distributor';
    return const {'confirmed', 'approved', 'received', 'done'}.contains(s) ? 'Distributor approved' : 'Waiting for distributor';
  }

  /// Marks a payment as seen by this manager (the circle turns green). The decision stays with the distributor.
  Future<bool> _review(String kind, Map<String, dynamic> row) async {
    if (row['reviewed'] == true) return true;
    setState(() => row['reviewed'] = true);
    try {
      await Services.outbox.submit('/api/v1/${kind == 'handover' ? 'handovers' : 'deposits'}/${row['id']}/review',
          {'uuid': const Uuid().v4(), 'reviewed': true});
      return true;
    } catch (e) {
      if (mounted) {
        setState(() => row['reviewed'] = false);
        showProblem(context, e.toString());
      }
      return false;
    }
  }

  /// key, title, one line about it, icon, colour
  static const _kinds = <(String, String, String, IconData, Color)>[
    ('beats', 'New Beat', 'Beats drawn in the app', Icons.route_rounded, Color(0xFF9333EA)),
    ('contacts', 'New Onboarded Outlets', 'Waiting for your review', Icons.storefront_rounded, Color(0xFF0D9488)),
    ('notes', 'Outlet to Distributor', 'DN · CN · PO / Invoice', Icons.request_quote_rounded, Color(0xFFD97706)),
    ('returns', 'Distributor to Kumbayah', 'DN · CN · PO / Invoice', Icons.local_shipping_rounded, Color(0xFFDC2626)),
    ('leaves', 'Leave', 'Leave requests', Icons.beach_access_rounded, Color(0xFF0284C7)),
    ('overtime', 'Overtime', 'Hours beyond the shift: approve or change them', Icons.more_time_rounded, Color(0xFFEA580C)),
    ('requests', 'Payment Requests', 'Approve before accounts pay', Icons.request_quote_rounded, Color(0xFF7C3AED)),
    ('regularisation', 'Attendance Fixes', 'Corrections to check-in and out', Icons.edit_calendar_rounded, Color(0xFF4F46E5)),
    ('expenses', 'Expenses', 'Claims and card expenses', Icons.receipt_long_rounded, Color(0xFFEA580C)),
    ('allowances', 'TA', 'Travel allowance claims', Icons.local_gas_station_rounded, Color(0xFF7C3AED)),
    ('da', 'DA', 'Daily allowance claims', Icons.restaurant_rounded, Color(0xFF0F766E)),
    ('handovers', 'Payment Handovered', 'Review only', Icons.handshake_rounded, Color(0xFF0E9F6E)),
    ('deposits', 'Payment in Hand', 'Review only', Icons.account_balance_rounded, Color(0xFF0891B2)),
    ('access', 'Contact Access', 'Territory, beat or city requests', Icons.lock_open_rounded, Color(0xFF2563EB)),
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<dynamic> _optional(Future<dynamic> future) => future.catchError((_) => null);

  List<Map<String, dynamic>> _list(dynamic v) => ((v as List?) ?? []).cast<Map<String, dynamic>>();

  Future<void> _load() async {
    setState(() => _loading = _items.isEmpty);
    try {
      final results = await Future.wait<dynamic>([
        Services.api.get('/api/v1/approvals'),
        _optional(Services.api.get('/api/v1/allowances/to-approve')),
        _optional(Services.api.get('/api/v1/expenses/to-approve')),
        _optional(Services.api.get('/api/v1/leaves/to-approve')),
        _optional(Services.api.get('/api/v1/returns/to-approve')),
        _optional(Services.api.get('/api/v1/contact-access')),
        _optional(Services.api.get('/api/v1/handovers/to-confirm')),
        _optional(Services.api.get('/api/v1/deposits/to-receive')),
        _optional(Services.api.get('/api/v1/notes/to-approve')),
        _optional(Services.api.get('/api/v1/beats/to-approve')),
        _optional(Services.api.get('/api/v1/da/to-approve')),
        _optional(Services.api.get('/api/v1/overtime/to-approve')),
        _optional(Services.api.get('/api/v1/expense-requests/to-approve')),
        _optional(Services.api.get(NoteFlowScreen.endpoint('outlet_distributor'))),
        _optional(Services.api.get(NoteFlowScreen.endpoint('distributor_kumbayah'))),
      ]);
      final base = results[0] as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _items['regularisation'] = _list(base['regularisation']);
        _items['contacts'] = _list(base['clients']);
        _items['allowances'] = _list(results[1]);
        _items['expenses'] = _list(results[2]);
        _items['leaves'] = _list(results[3]);
        _items['returns'] = _list(results[4]);
        _items['access'] = _list((results[5] as Map?)?['to_decide']);
        _items['handovers'] = _list(results[6]);
        _items['deposits'] = _list(results[7]);
        _items['notes'] = _list(results[8]);
        _items['beats'] = _list(results[9]);
        _items['da'] = _list(results[10]);
        _items['overtime'] = _list((results[11] as Map?)?['rows']);
        _items['requests'] = _list(results[12]);
        _flows['outlet_distributor'] = (results[13] as Map?)?.cast<String, dynamic>();
        _flows['distributor_kumbayah'] = (results[14] as Map?)?.cast<String, dynamic>();
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  int _count(String key) {
    final flow = _flows[_flowOf[key]];
    if (flow != null) return NoteFlowScreen.unreviewed(flow);
    if (_reviewOnly.contains(key)) return (_items[key] ?? const []).where((r) => r['reviewed'] != true).length;
    return _items[key]?.length ?? 0;
  }
  int get _total => _kinds.fold(0, (s, k) => s + _count(k.$1));

  Future<bool> _decide(String kind, int id, bool approve,
      {Map<String, dynamic> extra = const {}, String? path, Map<String, dynamic>? payload}) async {
    // Turning a request down always says why; the reason is kept for the Approval Report.
    String? why;
    if (!approve && '${extra['reason'] ?? ''}'.trim().isEmpty) {
      why = await _askRejectReason();
      if (why == null) return false;
    }
    final key = '$kind-$id';
    setState(() => _busy.add(key));
    try {
      final decision = approve ? 'approve' : 'reject';
      final target = path ??
          switch (kind) {
            'return' => '/api/v1/returns/$id/$decision',
            _ => '/api/v1/approvals/$kind/$id/$decision',
          };
      final data = <String, dynamic>{
        ...(payload ?? {'uuid': const Uuid().v4(), ...extra}),
        if (why != null) ...{'reason': why, 'note': why},
      };
      await Services.outbox.submit(target, data);
      if (mounted) showSnack(context, approve ? 'Approved' : 'Rejected');
      settleAndRefresh();
      await _load();
      return true;
    } catch (e) {
      if (mounted) showProblem(context, e.toString());
      return false;
    } finally {
      if (mounted) setState(() => _busy.remove(key));
    }
  }

  /// The reason for turning a request down; null when the manager backs out.
  Future<String?> _askRejectReason() async {
    final reason = TextEditingController();
    final go = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          title: const Text('Reject request'),
          content: TextField(
            controller: reason,
            autofocus: true,
            minLines: 2,
            maxLines: 4,
            onChanged: (_) => set(() {}),
            decoration: const InputDecoration(labelText: 'Reason for rejecting *', border: OutlineInputBorder()),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: reason.text.trim().isEmpty ? null : () => Navigator.pop(dialog, true),
              child: const Text('Reject'),
            ),
          ],
        ),
      ),
    );
    final why = reason.text.trim();
    reason.dispose();
    return go == true && why.isNotEmpty ? why : null;
  }

  /// An expense is approved for what was claimed or for less, and a reason is needed
  /// whenever it is reduced or rejected.
  Future<bool> _decideExpense(Map<String, dynamic> e, bool approve) async {
    final claimed = (e['amount'] as num?)?.toDouble() ?? 0;
    final amount = TextEditingController(text: claimed == claimed.roundToDouble() ? '${claimed.toInt()}' : '$claimed');
    final reason = TextEditingController();
    final go = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, set) {
          final reduced = approve && (double.tryParse(amount.text.trim()) ?? claimed) < claimed;
          return AlertDialog(
            title: Text(approve ? 'Approve expense' : 'Reject expense'),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              if (approve)
                TextField(
                  controller: amount,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => set(() {}),
                  decoration: InputDecoration(labelText: 'Approved amount (claimed ${fmtMoney(claimed, e['currency'] as String?)})'),
                ),
              TextField(
                controller: reason,
                maxLines: 2,
                decoration: InputDecoration(
                    labelText: approve ? (reduced ? 'Reason for reducing *' : 'Note (optional)') : 'Reason for rejecting *'),
              ),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(approve ? 'Approve' : 'Reject')),
            ],
          );
        },
      ),
    );
    final value = double.tryParse(amount.text.trim());
    final why = reason.text.trim();
    amount.dispose();
    reason.dispose();
    if (go != true || !mounted) return false;
    if (approve && (value == null || value <= 0 || value > claimed)) {
      await showProblem(context, 'The approved amount must be more than zero and not more than the claim.');
      return false;
    }
    if ((!approve || (value ?? claimed) < claimed) && why.isEmpty) {
      await showProblem(context, approve ? 'Give the reason for reducing the amount.' : 'Give the reason for rejecting.');
      return false;
    }
    return _decide('expense', e['id'] as int, approve,
        extra: {if (approve) 'amount': value, if (why.isNotEmpty) 'reason': why});
  }


  /// The kinds of request that can carry uploaded pictures, and the Odoo model each one is kept in.
  static const _documentModels = {
    'expense': 'ff.expense.claim',
    'request': 'ff.expense.request',
    'return': 'ff.return',
    'allowance': 'ff.allowance.claim',
    'da': 'ff.da.claim',
    'regularisation': 'ff.regularisation',
    'leave': 'hr.leave',
    'note': 'ff.distributor.note',
    'client': 'res.partner',
  };

  Widget _card({
    required String kind,
    required int id,
    required IconData icon,
    required Color color,
    required String title,
    required List<String> lines,
    String? amount,
    String approveLabel = 'Approve',
    String rejectLabel = 'Reject',
    Future<bool> Function(bool approve)? onDecide,
    _Detail? detail,
    bool reviewFirst = false,
      bool reviewOnly = false,
    bool reviewed = false,
    String? reviewStatus,
  }) {
    final busy = _busy.contains('$kind-$id');
    Future<bool> go(bool a) => (onDecide ?? (x) => _decide(kind, id, x))(a);
    Future<void> view() async {
      if (detail == null) return;
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => _ApprovalDetailScreen(
            detail: detail, color: color, icon: icon, approveLabel: approveLabel, rejectLabel: rejectLabel, onDecide: go,
            documentModel: _documentModels[kind], documentId: id, reviewOnly: reviewOnly, reviewed: reviewed),
      ));
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: const Color(0xFF1B3A7A).withValues(alpha: 0.07), blurRadius: 12, offset: const Offset(0, 4))],
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(width: 6, color: color),
          Expanded(
            child: InkWell(
              onTap: detail == null ? null : view,
              child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(12)),
                    child: Icon(icon, size: 20, color: color),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15, color: Color(0xFF0F172A))),
                  ),
                  if (amount != null) Text(amount, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15, color: Color(0xFF0F172A))),
                ]),
                const SizedBox(height: 8),
                for (final line in lines)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(line, style: const TextStyle(fontSize: 13, color: Color(0xFF334155), height: 1.25)),
                  ),
                const SizedBox(height: 8),
                if (reviewOnly)
                  Row(children: [
                    Expanded(
                      child: Text(reviewStatus ?? '',
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: (reviewStatus ?? '').startsWith('Distributor approved') ? AppColors.success : AppColors.warning)),
                    ),
                    IconButton(
                      tooltip: reviewed ? 'Reviewed' : 'Mark as reviewed',
                      onPressed: reviewed || busy ? null : () => go(true),
                      icon: Icon(reviewed ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                          color: reviewed ? AppColors.success : AppColors.muted),
                    ),
                  ])
                else if (reviewFirst && detail != null)
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: busy ? null : view,
                      icon: const Icon(Icons.touch_app_rounded, size: 18),
                      label: const Text('Tap to Review'),
                    ),
                  )
                else
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  OutlinedButton(
                    onPressed: busy ? null : () => go(false),
                    style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger, side: const BorderSide(color: AppColors.danger)),
                    child: Text(rejectLabel),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: busy ? null : () => go(true), child: Text(approveLabel)),
                ]),
                if (detail != null && !reviewFirst)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(children: [
                      Icon(Icons.visibility_rounded, size: 15, color: color),
                      const SizedBox(width: 5),
                      Text('View full details', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: color)),
                    ]),
                  ),
              ]),
            ),
            ),
          ),
        ]),
      ),
    );
  }

  /// Text of an Odoo value: a name for a many2one ({id, name} or [id, name]), null for false / empty.
  static String? _txt(dynamic v) {
    if (v is Map) return asText(v['name']);
    if (v is List && v.length == 2 && v[0] is int) return asText(v[1]);
    return asText(v);
  }

  /// The outlets on a beat, each {name, area}: `outlets` (or `customers`) from the server.
  static List<Map<String, dynamic>> _beatOutlets(Map<String, dynamic> b) =>
      (((b['outlets'] ?? b['customers']) as List?) ?? const []).whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();

  /// The beat's areas: `area` / `areas` from the server, else the areas of its outlets.
  static String? _beatAreas(Map<String, dynamic> b) {
    final sent = b['areas'] is List ? (b['areas'] as List).map(_txt).whereType<String>().join(', ') : _txt(b['area']);
    if (sent != null && sent.isNotEmpty) return sent;
    final fromOutlets = {for (final o in _beatOutlets(b)) if (_txt(o['area']) != null) _txt(o['area'])!};
    return fromOutlets.isEmpty ? null : fromOutlets.join(', ');
  }

  /// "26 Nov 2026, 5:09 pm", in the phone's time.
  static String _askedOn(dynamic iso) {
    final at = parseServerTime(iso);
    if (at == null) return '-';
    final hour = at.hour % 12 == 0 ? 12 : at.hour % 12;
    return '${at.day} ${monthNames[at.month - 1].substring(0, 3)} ${at.year}, '
        '$hour:${at.minute.toString().padLeft(2, '0')} ${at.hour < 12 ? 'am' : 'pm'}';
  }

  /// "1 outlet", "2 outlets".
  static String _outletCount(Map<String, dynamic> b) {
    final n = ((b['outlet_count'] ?? b['customer_count']) as num?)?.toInt() ?? _beatOutlets(b).length;
    return '$n ${n == 1 ? 'outlet' : 'outlets'}';
  }

  static String _beatRecurrence(Map<String, dynamic> b) {
    final r = '${b['recurrence'] ?? b['route_type'] ?? ''}'.toLowerCase();
    if (r.contains('one') || r == 'once') return 'One-time';
    if (r.contains('recur') || r.contains('repeat') || r.contains('weekly')) return 'Recurring';
    return _txt(b['recurrence'] ?? b['route_type']) ?? '-';
  }

  static String _beatRepeat(Map<String, dynamic> b) {
    final days = (b['repeat_days'] is List ? b['repeat_days'] as List : const []).map(_txt).whereType<String>().toList();
    final repeat = b['repeat'] == true || days.isNotEmpty;
    if (b['repeat'] == null && days.isEmpty) return '-';
    return repeat ? 'Yes${days.isEmpty ? '' : ' – ${days.join(', ')}'}' : 'No';
  }

  /// The leave's approval order. The server's steps when it sends them; otherwise the rule: manager, then HR.
  static List<String> _leaveSteps(Map<String, dynamic> l) {
    final steps = (((l['approval'] as Map?)?['steps'] as List?) ?? []).whereType<Map>().toList();
    if (steps.isEmpty) return const ['1. You (manager)', '2. HR – sees it only after you approve'];
    return [
      for (final (i, st) in steps.indexed) '${i + 1}. ${st['name']} · ${st['approver'] ?? ''} · ${st['state']}',
    ];
  }

  /// The cards of one category.
  List<Widget> _cards(String key) {
    final rows = _items[key] ?? const [];
    final color = _kinds.firstWhere((k) => k.$1 == key).$5;
    switch (key) {
      case 'requests':
        return [
          for (final r in rows)
            _card(
              kind: 'request',
              detail: _Detail(
                  title: '${(r['employee'] as Map?)?['name'] ?? ''}',
                  status: 'Waiting for you',
                  amount: fmtMoney(r['amount'] as num?),
                  facts: [
                    ('Category', '${(r['category'] as Map?)?['name'] ?? '-'}${(r['sub_category'] as Map?) != null ? ' / ${(r['sub_category'] as Map)['name']}' : ''}'),
                    ('Date', '${r['date']}'),
                    ('Document', r['document'] == 'quotation' ? 'Quotation (tax invoice follows)' : 'Tax invoice'),
                    ('Amount', fmtMoney(r['amount'] as num?)),
                  ],
                  note: asText(r['note'])),
              id: r['id'] as int,
              icon: Icons.request_quote_rounded,
              color: color,
              title: '${(r['employee'] as Map?)?['name'] ?? ''}',
              amount: fmtMoney(r['amount'] as num?),
              approveLabel: 'Approve',
              lines: [
                '${(r['category'] as Map?)?['name'] ?? ''}${(r['sub_category'] as Map?) != null ? ' · ${(r['sub_category'] as Map)['name']}' : ''}',
                '${r['document'] == 'quotation' ? 'Quotation' : 'Tax invoice'} · ${r['date']}',
                if ((r['documents'] as num? ?? 0) > 0) '${r['documents']} document(s)',
              ],
              onDecide: (a) => _decide('request', r['id'] as int, a,
                  path: '/api/v1/expense-requests/${r['id']}/decide', payload: {'approve': a, 'uuid': const Uuid().v4()}),
            ),
        ];
      case 'overtime':
        return [
          for (final r in rows)
            overtimeCard(context, r, () async {
              if (await decideOvertime(context, r)) {
                settleAndRefresh();
                await _load();
              }
            }),
        ];
      case 'handovers':
        return [
          for (final h in rows)
            _card(
              kind: 'handover',
              detail: _Detail(title: '${(h['distributor'] as Map?)?['name'] ?? ''}', status: 'Waiting for you', amount: fmtMoney(h['amount'] as num?, h['currency'] as String?), facts: [('Handed to', '${(h['distributor'] as Map?)?['name'] ?? '-'}'), ('Handed over by', '${(h['employee'] as Map?)?['name'] ?? '-'}'), ('Date', fmtTime(h['date'])), ('Reference', '${h['reference'] ?? '-'}'), ('Mode', '${h['mode'] ?? '-'}'), ('Collections', '${h['count']}')], lineHead: const ['Outlet', 'Mode', 'Amount'], lines: [for (final p in ((h['payments'] as List?) ?? []).cast<Map<String, dynamic>>()) ['${(p['outlet'] as Map?)?['name']}', '${p['mode'] ?? '-'}${(p['invoices'] as List?)?.isNotEmpty == true ? ' · ${(p['invoices'] as List).join(', ')}' : ''}', fmtMoney(p['amount'] as num?, p['currency'] as String?)]], note: asText(h['note']), steps: const []),
              id: h['id'] as int,
              icon: Icons.handshake_rounded,
              color: color,
              title: '${(h['distributor'] as Map?)?['name'] ?? ''}',
              amount: fmtMoney(h['amount'] as num?, h['currency'] as String?),
              reviewOnly: true,
              reviewed: h['reviewed'] == true,
              reviewStatus: _distributorStatus(h),
              lines: [
                'From ${(h['employee'] as Map?)?['name'] ?? ''} · ${h['count']} collection(s) · ${fmtTime(h['date'])}',
                for (final p in ((h['payments'] as List?) ?? []).cast<Map<String, dynamic>>().take(5))
                  '• ${(p['outlet'] as Map?)?['name']} ${fmtMoney(p['amount'] as num?, p['currency'] as String?)}',
                if (asText(h['reference']) != null) 'Reference ${h['reference']}',
              ],
              onDecide: (_) => _review('handover', h),
            ),
        ];
      case 'deposits':
        return [
          for (final d in rows)
            _card(
              kind: 'deposit',
              detail: _Detail(title: '${(d['employee'] as Map?)?['name'] ?? d['name']}', status: 'Waiting for you', amount: fmtMoney(d['amount'] as num?, d['currency'] as String?), facts: [('Deposit', '${d['name']}'), ('Submitted by', '${(d['employee'] as Map?)?['name'] ?? '-'}'), ('Submitted', fmtTime(d['submitted_at'])), ('Slip / reference', '${d['reference'] ?? '-'}'), ('Collections', '${d['count']}')], lineHead: const ['From', 'Mode', 'Amount'], lines: [for (final c in ((d['collections'] as List?) ?? []).cast<Map<String, dynamic>>()) ['${(c['contact'] as Map?)?['name'] ?? '-'}', '${(c['mode'] as Map?)?['name'] ?? ''} · ${fmtTime(c['date'])}', fmtMoney(c['amount'] as num?, c['currency'] as String?)]], note: null, steps: const []),
              id: d['id'] as int,
              icon: Icons.account_balance_rounded,
              color: color,
              title: '${(d['employee'] as Map?)?['name'] ?? d['name']}',
              amount: fmtMoney(d['amount'] as num?, d['currency'] as String?),
              reviewOnly: true,
              reviewed: d['reviewed'] == true,
              reviewStatus: _distributorStatus(d),
              lines: ['${d['name']} · ${d['count']} collection(s) · ${fmtTime(d['submitted_at'])}', if (asText(d['reference']) != null) 'Slip ${d['reference']}'],
              onDecide: (_) => _review('deposit', d),
            ),
        ];
      case 'access':
        return [
          for (final r in rows)
            _card(
              kind: 'access',
              detail: _Detail(title: '${r['target']} (${r['scope_type']})', status: 'Waiting for you', amount: null, facts: [('For', '${(r['employee'] as Map?)?['name'] ?? '-'}'), ('Type', '${r['scope_type']}'), ('Which', '${r['target']}'), ('From', '${r['date_from']}'), ('To', '${r['date_to']}'), ('Given by', r['source'] == 'assigned' ? 'Assigned by a manager' : 'Asked by the employee')], lineHead: const [], lines: const [], note: asText(r['reason']), steps: const []),
              id: r['id'] as int,
              icon: Icons.lock_open_rounded,
              color: color,
              title: '${r['target']} (${r['scope_type']})',
              lines: [
                'For ${(r['employee'] as Map?)?['name'] ?? ''}',
                '${r['date_from']} to ${r['date_to']}',
                if (asText(r['reason']) != null) 'Reason: ${r['reason']}',
              ],
              onDecide: (a) => _decide('access', r['id'] as int, a,
                  path: '/api/v1/contact-access/${r['id']}/decide', payload: {'approve': a}),
            ),
        ];
      case 'notes':
        return [
          for (final n in rows)
            _card(
              kind: 'note',
              detail: _Detail(title: '${n['name']} · ${n['kind'] == 'debit' ? 'Debit' : 'Credit'} note', status: 'Waiting for you', amount: fmtMoney(n['amount'] as num?, n['currency'] as String?), facts: [('Raised for', '${n['source_label']}'), ('Raised by', '${(n['employee'] as Map?)?['name'] ?? '-'}'), ('Distributor', '${(n['distributor'] as Map?)?['name'] ?? '-'}'), ('Outlet', '${(n['outlet'] as Map?)?['name'] ?? '-'}'), ('Demand', '${n['demand'] ?? '-'}'), ('Date', fmtTime(n['date'])), ('Units', fmtQty((n['quantity'] as num?) ?? 0))], lineHead: const ['Product', 'Qty', 'Value'], lines: [for (final l in ((n['lines'] as List?) ?? []).cast<Map<String, dynamic>>()) ['${l['product']}', fmtQty((l['qty'] as num?) ?? 0), fmtMoney(l['subtotal'] as num?, n['currency'] as String?)]], note: asText(n['reason']), steps: const []),
              id: n['id'] as int,
              icon: Icons.request_quote_rounded,
              color: color,
              title: '${n['name']} · ${n['kind'] == 'debit' ? 'Debit' : 'Credit'} note',
              amount: fmtMoney(n['amount'] as num?, n['currency'] as String?),
              lines: [
                '${n['source_label']} · raised by ${(n['employee'] as Map?)?['name'] ?? ''}',
                if (n['distributor'] != null) 'Distributor: ${(n['distributor'] as Map)['name']}',
                if (n['outlet'] != null) 'Outlet: ${(n['outlet'] as Map)['name']}',
                if (asText(n['demand']) != null) 'Demand ${n['demand']}',
                if (asText(n['reason']) != null) '${n['reason']}',
                for (final l in ((n['lines'] as List?) ?? []).cast<Map<String, dynamic>>().take(4))
                  '• ${l['product']} × ${fmtQty((l['qty'] as num?) ?? 0)}',
              ],
              onDecide: (a) => _decide('note', n['id'] as int, a,
                  path: '/api/v1/notes/${n['id']}/${a ? 'approve' : 'reject'}', payload: {'uuid': const Uuid().v4()}),
            ),
        ];
      case 'beats':
        return [
          for (final b in rows)
            _card(
              kind: 'beat',
              detail: _Detail(
                  title: b['delete_requested'] == true ? 'Delete ${b['name']}' : '${b['name']}',
                  status: 'Waiting for you',
                  amount: null,
                  facts: [
                    if (b['delete_requested'] == true) ('Request', 'Delete this beat'),
                    if (b['delete_requested'] == true) ('Planned days that go with it', '${b['delete_note'] ?? 'None'}'),
                    ('Drawn by', '${(b['added_by'] as Map?)?['name'] ?? '-'}'),
                    if (_txt(b['requested_on'] ?? b['create_date']) != null) ('Asked on', _askedOn(b['requested_on'] ?? b['create_date'])),
                    ('Beat code', _txt(b['code']) ?? '-'),
                    ('District', _txt(b['district']) ?? _txt(b['city']) ?? '-'),
                    ('Area', _beatAreas(b) ?? '-'),
                    ('Outlets', '${b['outlet_count'] ?? b['customer_count'] ?? _beatOutlets(b).length}'),
                    ('One-time / Recurring', _beatRecurrence(b)),
                    ('Repeat', _beatRepeat(b)),
                  ],
                  linesTitle: 'Outlets',
                  lineHead: const ['Outlet', 'Area'],
                  lines: [for (final o in _beatOutlets(b)) [_txt(o['name']) ?? '-', _txt(o['area']) ?? _txt(o['city']) ?? '']],
                  note: null,
                  steps: const []),
              id: b['id'] as int,
              icon: b['delete_requested'] == true ? Icons.delete_outline_rounded : Icons.route_rounded,
              color: color,
              title: b['delete_requested'] == true ? 'Delete: ${b['name']}' : '${b['name']}',
              lines: [
                'Drawn by ${(b['added_by'] as Map?)?['name'] ?? ''} · ${_outletCount(b)}',
                if (_txt(b['requested_on'] ?? b['create_date']) != null) 'Asked on ${_askedOn(b['requested_on'] ?? b['create_date'])}',
                if (b['delete_requested'] == true) 'Upcoming planned days: ${b['delete_note'] ?? 'none'}',
                if (_txt(b['city']) != null) _txt(b['city'])!,
              ],
              onDecide: (a) => _decide('beat', b['id'] as int, a, path: '/api/v1/beats/${b['id']}/decide', payload: {'approve': a}),
            ),
        ];
      case 'contacts':
        return [
          for (final c in rows)
            _card(
              kind: 'client',
              approveLabel: 'Accept',
              // An onboarded outlet is opened and read first: Accept and Reject are on its details.
              reviewFirst: true,
              detail: _Detail(title: '${c['name']}', status: 'Waiting for review', amount: null, facts: [
                ('Submitted by', '${(c['added_by'] as Map?)?['name'] ?? '-'}'),
                ('Added on', fmtTime(c['added_at'])),
                ('Status', _txt(c['status_label']) ?? 'New Lead – waiting'),
                ('Category', _txt(c['category']) ?? _txt(c['category_type']) ?? '-'),
                if (_txt(c['gstin'] ?? c['vat']) != null) ('GSTIN', _txt(c['gstin'] ?? c['vat'])!),
                if (_txt(c['region']) != null) ('Region', _txt(c['region'])!),
                if (_txt(c['district']) != null || _txt(c['territory']) != null)
                  ('District / Territory', [_txt(c['district']), _txt(c['territory'])].whereType<String>().join(' · ')),
                if (_txt(c['distributor']) != null) ('Distributor', _txt(c['distributor'])!),
                if (_txt(c['mrp_category']) != null) ('MRP category', _txt(c['mrp_category'])!),
                if (_txt(c['scheme']) != null || _txt(c['margin']) != null)
                  ('Scheme · Margin', '${_txt(c['scheme']) ?? '-'} · ${_txt(c['margin']) ?? '-'}'),
                if (c['swiggy'] != null || c['zomato'] != null)
                  ('Swiggy · Zomato', '${c['swiggy'] == true ? 'Yes' : 'No'} · ${c['zomato'] == true ? 'Yes' : 'No'}'),
                if (_txt(c['onboarded_date']) != null) ('Onboarded date', _txt(c['onboarded_date'])!),
                ('Address', '${c['address'] ?? '-'}'),
                ('Phone', '${c['phone'] ?? '-'}'),
                ('GPS', c['lat'] != null ? 'Location captured' : 'No location'),
              ], lineHead: const [], lines: const [], note: 'The outlet becomes Onboarded only after you accept it.', steps: const [],
                  distributor: '${c['category_type']}' == 'distributor',
                  pictures: ((c['pictures'] as List?) ?? const []).whereType<Map>().map((m) => m.cast<String, dynamic>()).toList()),
              id: c['id'] as int,
              icon: Icons.storefront_rounded,
              color: color,
              title: '${c['name']}',
              lines: [
                'Added by ${(c['added_by'] as Map?)?['name'] ?? '-'} · ${fmtTime(c['added_at'])}',
                if (c['address'] != null) '${c['address']}',
                if (c['phone'] != null) 'Phone ${c['phone']}',
                c['lat'] != null ? 'GPS location captured' : 'No GPS location',
              ],
            ),
        ];
      case 'expenses':
        return [
          for (final e in rows)
            _card(
              kind: 'expense',
              detail: _Detail(title: '${(e['employee'] as Map?)?['name'] ?? ''}', status: 'Waiting for you', amount: fmtMoney(e['amount'] as num?, e['currency'] as String?), facts: [
                ('Category', _txt(e['category']) ?? '-'),
                ('Sub category', _txt(e['sub_category']) ?? '-'),
                ('Date', '${e['date']}'),
                ('Amount', fmtMoney(e['amount'] as num?, e['currency'] as String?)),
                ('Description', _txt(e['description']) ?? _txt(e['note']) ?? '-'),
                if (_txt(e['submitted_at'] ?? e['create_date']) != null) ('Sent', fmtTime(e['submitted_at'] ?? e['create_date'])),
                if (_txt(e['contact']) != null) ('Contact', _txt(e['contact'])!),
                ('Attachments', '${e['receipt_count'] ?? 0}'),
              ], lineHead: const [], lines: const [], note: null, steps: const []),
              onDecide: (approve) => _decideExpense(e, approve),
              id: e['id'] as int,
              icon: Icons.receipt_long_rounded,
              color: color,
              title: '${(e['employee'] as Map?)?['name'] ?? ''}',
              amount: fmtMoney(e['amount'] as num?, e['currency'] as String?),
              lines: [
                [_txt(e['category']), _txt(e['sub_category']), '${e['date']}'].whereType<String>().join(' · '),
                if (_txt(e['description']) != null) _txt(e['description'])!,
                if ((e['contact'] as Map?)?['name'] != null) 'Contact: ${(e['contact'] as Map)['name']}',
                '${e['receipt_count']} receipt(s)${e['note'] != null ? ' · ${e['note']}' : ''}',
              ],
            ),
        ];
      case 'returns':
        return [
          for (final r in rows)
            _card(
              kind: 'return',
              detail: _Detail(title: '${(r['employee'] as Map?)?['name'] ?? ''} · ${r['reason_label']}', status: 'Waiting for you', amount: fmtMoney(r['amount'] as num?, r['currency'] as String?), facts: [('Return', '${r['name']}'), ('Customer', '${(r['customer'] as Map?)?['name'] ?? '-'}'), ('Reason', '${r['reason_label']}'), if (r['visit_type'] != null) ('Visit Type', '${r['visit_type']}'.toLowerCase() == 'onsite' ? 'Onsite' : 'Offsite'), ('Photos', '${r['photos'] ?? 0}')], lineHead: const ['Product', 'Qty'], lines: [for (final l in ((r['lines'] as List?) ?? []).cast<Map<String, dynamic>>()) ['${l['product']}', fmtQty((l['quantity'] as num?) ?? 0)]], note: asText(r['note']), steps: const []),
              id: r['id'] as int,
              icon: Icons.assignment_return_rounded,
              color: color,
              title: '${(r['employee'] as Map?)?['name'] ?? ''} · ${r['reason_label']}',
              amount: fmtMoney(r['amount'] as num?, r['currency'] as String?),
              lines: [
                '${r['name']} · ${(r['customer'] as Map?)?['name'] ?? ''}${r['visit_type'] != null ? ' · ${'${r['visit_type']}'.toLowerCase() == 'onsite' ? 'Onsite' : 'Offsite'}' : ''}',
                for (final line in ((r['lines'] as List?) ?? []).cast<Map<String, dynamic>>().take(4))
                  '• ${line['product']} × ${fmtQty((line['quantity'] as num?) ?? 0)}',
                if ((r['photos'] as num? ?? 0) > 0) '${r['photos']} photo(s)',
                if (asText(r['note']) != null) '${r['note']}',
              ],
            ),
        ];
      case 'leaves':
        return [
          for (final l in rows)
            _card(
              kind: 'leave',
              detail: _Detail(title: '${(l['employee'] as Map?)?['name'] ?? ''}', status: 'Waiting for you', amount: null, facts: [('Type', '${(l['type'] as Map?)?['name'] ?? '-'}'), ('Days', fmtQty(l['days'] as num? ?? 0)), ('From', '${l['from']}'), ('To', '${l['to']}'), ('Half day', l['half_day'] == true ? 'Yes (${l['half_day_period'] ?? ''})' : 'No'), ('Asked on', fmtTime(l['requested_on']))], lineHead: const [], lines: const [], note: asText(l['reason']), steps: _leaveSteps(l)),
              id: l['id'] as int,
              icon: Icons.beach_access_rounded,
              color: color,
              title: '${(l['employee'] as Map?)?['name'] ?? ''}',
              lines: [
                '${(l['type'] as Map?)?['name'] ?? ''} · ${fmtQty(l['days'] as num? ?? 0)} days',
                '${l['from']}${l['to'] != l['from'] ? ' to ${l['to']}' : ''}',
                if (asText(l['reason']) != null) '${l['reason']}',
                if (asText(l['requested_on']) != null) 'Asked on ${fmtTime(l['requested_on'])}',
                'Approval order: you first, then HR',
              ],
            ),
        ];
      case 'da':
        return [
          for (final w in rows)
            _card(
              kind: 'da',
              detail: _Detail(
                  title: '${(w['employee'] as Map?)?['name'] ?? ''}',
                  status: 'Waiting for you',
                  amount: fmtMoney(w['total'] as num?, w['currency'] as String?),
                  facts: [
                    ('Week', '${w['week_start']} to ${w['week_end']}'),
                    ('Days', '${(w['days'] as List).length}'),
                    ('Outside territory', '${w['outside_days']} day(s)'),
                  ],
                  lineHead: const ['Day', 'Amount'],
                  lines: [
                    for (final d in ((w['days'] as List?) ?? []).cast<Map<String, dynamic>>())
                      ['${d['date']}  ${d['kind'] == 'outside' ? 'Outside' : 'Primary'}',
                       fmtMoney(d['amount'] as num?, w['currency'] as String?)]
                  ],
                  note: null,
                  steps: const []),
              id: w['id'] as int,
              icon: Icons.restaurant_rounded,
              color: color,
              title: '${(w['employee'] as Map?)?['name'] ?? ''}',
              amount: fmtMoney(w['total'] as num?, w['currency'] as String?),
              lines: [
                'Week ${w['week_start']} to ${w['week_end']}',
                '${(w['days'] as List).length} day(s) \u00B7 ${w['outside_days']} outside territory',
              ],
            ),
        ];
      case 'allowances':
        return [
          for (final a in rows)
            _card(
              kind: 'allowance',
              detail: _Detail(title: '${(a['employee'] as Map?)?['name'] ?? ''}', status: 'Waiting for you', amount: fmtMoney(a['amount'] as num?, a['currency'] as String?), facts: [('Date', '${a['date']}'), ('Distance', '${a['distance_km']} km'), ('Visits', '${a['visit_count']}'), ('Estimated legs', a['estimated'] == true ? 'Yes' : 'No')], lineHead: const ['Leg', 'Distance'], lines: [for (final leg in ((a['legs'] as List?) ?? []).cast<Map<String, dynamic>>()) ['${leg['name']}', '${(leg['km'] as num?)?.toStringAsFixed(1) ?? '0'} km']], note: null, steps: const []),
              id: a['id'] as int,
              icon: Icons.local_gas_station_rounded,
              color: color,
              title: '${(a['employee'] as Map?)?['name'] ?? ''}',
              amount: fmtMoney(a['amount'] as num?, a['currency'] as String?),
              lines: [
                '${a['date']} · ${a['distance_km']} km · ${a['visit_count']} visits',
                if (a['estimated'] == true) 'Some legs are estimated',
                for (final leg in ((a['legs'] as List?) ?? []).cast<Map<String, dynamic>>().take(3))
                  '• ${leg['name']} (${(leg['km'] as num?)?.toStringAsFixed(1) ?? '0'} km)',
              ],
            ),
        ];
      default:
        return [
          for (final r in rows)
            _card(
              kind: 'regularisation',
              detail: _Detail(title: '${(r['employee'] as Map)['name']}', status: 'Waiting for you', amount: null, facts: [('Date', '${r['date']}'), ('Check-in', fmtTime(r['check_in'])), ('Check-out', fmtTime(r['check_out'])), ('Reason', '${reasons[r['reason']] ?? r['reason']}')], lineHead: const [], lines: const [], note: asText(r['note']), steps: const []),
              id: r['id'] as int,
              icon: Icons.edit_calendar_rounded,
              color: color,
              title: '${(r['employee'] as Map)['name']}',
              lines: [
                'Date ${r['date']} · In ${fmtTime(r['check_in'])} · Out ${fmtTime(r['check_out'])}',
                'Reason: ${reasons[r['reason']] ?? r['reason']}',
                if (r['note'] != null) 'Note: ${r['note']}',
              ],
            ),
        ];
    }
  }

  // ------------------------------------------------------------------ the hub
  Widget _hero() => Container(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: [Color(0xFF1E3A8A), Color(0xFF2563EB), Color(0xFF0891B2)], begin: Alignment.topLeft, end: Alignment.bottomRight),
          borderRadius: BorderRadius.circular(26),
          boxShadow: [BoxShadow(color: const Color(0xFF2563EB).withValues(alpha: 0.28), blurRadius: 20, offset: const Offset(0, 9))],
        ),
        child: Row(children: [
          Container(
            width: 62,
            height: 62,
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.2), shape: BoxShape.circle),
            alignment: Alignment.center,
            child: Text('$_total', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 26)),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_total == 0 ? 'All caught up' : 'Waiting for you',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 19)),
              const SizedBox(height: 3),
              Text(_total == 0 ? 'Nothing to approve right now.' : 'Pick a category to see its requests.',
                  style: const TextStyle(color: Colors.white, fontSize: 13)),
            ]),
          ),
        ]),
      );

  Widget _tile((String, String, String, IconData, Color) k) {
    final n = _count(k.$1);
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: () async {
        final flow = _flowOf[k.$1];
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => flow != null && _flows[flow] != null
                ? NoteFlowScreen(flow: flow, title: k.$2, data: _flows[flow])
                : ApprovalsScreen(start: k.$1)));
        _load();
      },
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          
          boxShadow: [BoxShadow(color: const Color(0xFF1B3A7A).withValues(alpha: 0.07), blurRadius: 10, offset: const Offset(0, 4))],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(color: k.$5.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(12)),
              child: Icon(k.$4, color: k.$5, size: 21),
            ),
            const Spacer(),
            Container(
              constraints: const BoxConstraints(minWidth: 28),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(color: n > 0 ? AppColors.danger : const Color(0xFFE2E8F0), borderRadius: BorderRadius.circular(14)),
              child: Text('$n',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13.5, color: n > 0 ? Colors.white : const Color(0xFF475569))),
            ),
          ]),
          const SizedBox(height: 10),
          Text(k.$2, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14.5, color: Color(0xFF0F172A))),
          const SizedBox(height: 2),
          Text(k.$3, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5, color: Color(0xFF475569), height: 1.2)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!Services.managerMode.value) {
      return Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(title: const Text('Approvals')),
        body: const EmptyView(
            icon: Icons.admin_panel_settings_rounded,
            text: 'Approvals are in Manager Mode.\nSwitch to Manager Mode on Home to decide on requests.'),
      );
    }
    final kind = widget.start == null ? null : _kinds.firstWhere((k) => k.$1 == widget.start);
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text(kind?.$2 ?? 'Approvals')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: _loading
            ? const LoadingView()
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                children: [
                  if (_error != null) ErrorView(message: _error!, onRetry: _load),
                  if (kind == null) ...[
                    // The main screen is only the categories; each one opens its own list.
                    _hero(),
                    const SizedBox(height: 14),
                    GridView.count(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      crossAxisCount: 2,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                      childAspectRatio: 1.32,
                      // Categories with something waiting come first; those at zero go to the end (each keeps its order).
                      children: [
                        for (final k in _kinds.where((k) => _count(k.$1) > 0)) _tile(k),
                        for (final k in _kinds.where((k) => _count(k.$1) == 0)) _tile(k),
                      ],
                    ),
                  ] else ...[
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(color: kind.$5.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(18)),
                      child: Row(children: [
                        Icon(kind.$4, color: kind.$5),
                        const SizedBox(width: 10),
                        Expanded(child: Text(kind.$3, style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF0F172A)))),
                        Text('${_count(kind.$1)} waiting', style: TextStyle(fontWeight: FontWeight.w900, color: kind.$5)),
                      ]),
                    ),
                    const SizedBox(height: 12),
                    if (_count(kind.$1) == 0 && _error == null)
                      const Padding(padding: EdgeInsets.all(28), child: EmptyView(icon: Icons.check_circle_rounded, text: 'Nothing waiting here')),
                    ..._cards(kind.$1),
                  ],
                ],
              ),
      ),
    );
  }
}


/// Everything about one request, laid out for reading before a decision.
class _Detail {
  const _Detail({
    required this.title,
    this.status = 'Waiting for you',
    this.amount,
    this.facts = const [],
    this.lineHead = const [],
    this.lines = const [],
    this.note,
    this.steps = const [],
    this.pictures,
    this.distributor = false,
    this.linesTitle = 'Items',
  });

  /// What the lines below the details are: items of a request, or the outlets of a beat.
  final String linesTitle;

  /// An onboarded outlet or distributor: its pictures (`[{id, label}]`), shown on the page; the decision then
  /// leads to the Reviewed page.
  final List<Map<String, dynamic>>? pictures;
  final bool distributor;

  final String title;
  final String status;
  final String? amount;
  final List<(String, String)> facts;
  final List<String> lineHead;
  final List<List<String>> lines;
  final String? note;
  final List<String> steps;
}

class _ApprovalDetailScreen extends StatefulWidget {
  const _ApprovalDetailScreen({
    required this.detail,
    required this.color,
    required this.icon,
    required this.approveLabel,
    required this.rejectLabel,
    required this.onDecide,
    this.documentModel,
    this.documentId,
    this.reviewOnly = false,
    this.reviewed = false,
  });

  /// Review only (distributor payments): one "Mark as reviewed" button instead of Approve / Reject.
  final bool reviewOnly;
  final bool reviewed;

  /// The request's own uploaded pictures are shown on the page, so the documents can be read before deciding.
  final String? documentModel;
  final int? documentId;
  final _Detail detail;
  final Color color;
  final IconData icon;
  final String approveLabel;
  final String rejectLabel;
  final Future<bool> Function(bool approve) onDecide;

  @override
  State<_ApprovalDetailScreen> createState() => _ApprovalDetailScreenState();
}

class _ApprovalDetailScreenState extends State<_ApprovalDetailScreen> {
  bool _busy = false;
  static const _ink = Color(0xFF0F172A);
  static const _sub = Color(0xFF475569);

  Future<void> _go(bool approve) async {
    setState(() => _busy = true);
    final done = await widget.onDecide(approve);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!done) return;
    if (widget.detail.pictures != null) {
      Navigator.of(context).pushReplacement(MaterialPageRoute(
          builder: (_) => OnboardReviewedScreen(
              name: widget.detail.title, accepted: approve, distributor: widget.detail.distributor, at: DateTime.now())));
    } else {
      Navigator.of(context).pop();
    }
  }

  Widget _card(String title, Widget child) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [BoxShadow(color: const Color(0xFF1B3A7A).withValues(alpha: 0.07), blurRadius: 12, offset: const Offset(0, 4))],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15, color: _ink)),
          const SizedBox(height: 10),
          child,
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final d = widget.detail;
    final c = widget.color;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: const Text('Request details')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: [c, c.withValues(alpha: 0.78)], begin: Alignment.topLeft, end: Alignment.bottomRight),
            borderRadius: BorderRadius.circular(24),
            boxShadow: [BoxShadow(color: c.withValues(alpha: 0.3), blurRadius: 18, offset: const Offset(0, 8))],
          ),
          child: Row(children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.22), borderRadius: BorderRadius.circular(16)),
              child: Icon(widget.icon, color: Colors.white, size: 27),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(d.title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 18)),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.25), borderRadius: BorderRadius.circular(12)),
                  child: Text(d.status, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12)),
                ),
              ]),
            ),
            if (d.amount != null) Text(d.amount!, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 20)),
          ]),
        ),
        const SizedBox(height: 14),
        if (d.facts.isNotEmpty)
          _card(
            'Details',
            Column(children: [
              for (final (k, v) in d.facts)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 118, child: Text(k, style: const TextStyle(color: _sub, fontSize: 13.5, fontWeight: FontWeight.w600))),
                    Expanded(child: Text(v, style: const TextStyle(color: _ink, fontSize: 14, fontWeight: FontWeight.w800))),
                  ]),
                ),
            ]),
          ),
        if (d.pictures != null && widget.documentId != null)
          OutletPictures(partnerId: widget.documentId!, pictures: d.pictures!),
        if (widget.documentModel != null && widget.documentId != null)
          DocumentGallery(model: widget.documentModel!, id: widget.documentId!),
        if (d.lines.isNotEmpty)
          _card(
            '${d.linesTitle} (${d.lines.length})',
            Column(children: [
              if (d.lineHead.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(children: [
                    for (final (i, h) in d.lineHead.indexed)
                      Expanded(
                        flex: i == 0 ? 5 : 3,
                        child: Text(h.toUpperCase(),
                            textAlign: i == 0 ? TextAlign.left : TextAlign.right,
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _sub, letterSpacing: 0.4)),
                      ),
                  ]),
                ),
              for (final row in d.lines)
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFFE2E8F0)))),
                  child: Row(children: [
                    for (final (i, cell) in row.indexed)
                      Expanded(
                        flex: i == 0 ? 5 : 3,
                        child: Text(cell,
                            textAlign: i == 0 ? TextAlign.left : TextAlign.right,
                            style: TextStyle(fontSize: 13.5, fontWeight: i == row.length - 1 ? FontWeight.w900 : FontWeight.w700, color: _ink)),
                      ),
                  ]),
                ),
            ]),
          ),
        if (d.steps.isNotEmpty)
          _card('Approval steps', Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final st in d.steps) Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(st, style: const TextStyle(color: _ink, fontSize: 13.5))),
          ])),
        if (d.note != null) _card('Note', Text(d.note!, style: const TextStyle(color: _ink, fontSize: 14, height: 1.35))),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: widget.reviewOnly
              ? SizedBox(
                  height: 52,
                  child: FilledButton.icon(
                    onPressed: _busy || widget.reviewed ? null : () => _go(true),
                    style: FilledButton.styleFrom(
                        backgroundColor: c,
                        disabledBackgroundColor: AppColors.success,
                        disabledForegroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26))),
                    icon: Icon(widget.reviewed ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded),
                    label: Text(widget.reviewed ? 'Reviewed by you' : 'Mark as reviewed', style: const TextStyle(fontWeight: FontWeight.w800)),
                  ),
                )
              : Row(children: [
            Expanded(
              child: SizedBox(
                height: 52,
                child: OutlinedButton(
                  onPressed: _busy ? null : () => _go(false),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.danger,
                      side: const BorderSide(color: AppColors.danger),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26))),
                  child: Text(widget.rejectLabel, style: const TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: SizedBox(
                height: 52,
                child: FilledButton(
                  onPressed: _busy ? null : () => _go(true),
                  style: FilledButton.styleFrom(
                      backgroundColor: d.pictures != null ? AppColors.success : c,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26))),
                  child: _busy
                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))
                      : Text(widget.approveLabel, style: const TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
