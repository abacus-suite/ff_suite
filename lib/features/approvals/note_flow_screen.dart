import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import '../../core/format.dart';
import '../../core/pdf_download.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../widgets/common.dart';
import '../../widgets/skeleton.dart';

/// The two review flows on Approvals: "Outlet to Distributor" (`outlet_distributor`) and
/// "Distributor to Kumbayah" (`distributor_kumbayah`). Each has three sections (Debit note, Credit note,
/// PO / Invoice); the manager reads a document, opens its PDF and marks it reviewed.
///
/// Server: `GET /api/v1/notes/flow?flow=<flow>` →
/// `{currency, debit: [row], credit: [row], po: [row]}`, and `POST /api/v1/notes/flow/review`
/// `{uuid, flow, section, id, reviewed: true}`. A row is
/// `{id, name, date, party, from: {name, type}, to: {name, type}, amount, reviewed, raised_by, raised_for,
///   scheme, margin, description, lines: [{product, code, qty, rate, amount}], pdf,
///   linked: {id, name, from, to, pdf} | null}`.
class NoteFlowScreen extends StatefulWidget {
  const NoteFlowScreen({super.key, required this.flow, required this.title, this.data});

  final String flow;
  final String title;

  /// What Approvals already read, so the page opens at once; it is read again in the background.
  final Map<String, dynamic>? data;

  static String endpoint(String flow) => '/api/v1/notes/flow?flow=$flow';

  /// How many documents in [data] the manager has not reviewed yet (the number on the tile).
  static int unreviewed(Map<String, dynamic>? data) {
    if (data == null) return 0;
    var n = 0;
    for (final s in _sections) {
      for (final r in ((data[s.$1] as List?) ?? const []).whereType<Map>()) {
        if (r['reviewed'] != true) n++;
      }
    }
    return n;
  }

  static const _sections = [('debit', 'Debit note'), ('credit', 'Credit note'), ('po', 'PO / INV')];

  @override
  State<NoteFlowScreen> createState() => _NoteFlowScreenState();
}

class _NoteFlowScreenState extends State<NoteFlowScreen> {
  String _section = 'debit';
  late Map<String, dynamic>? _data = widget.data;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await Services.api.get(NoteFlowScreen.endpoint(widget.flow)) as Map<String, dynamic>;
      if (mounted) {
        setState(() {
          _data = d;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  List<Map<String, dynamic>> _rows(String section) =>
      ((_data?[section] as List?) ?? const []).whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();

  Future<void> _markReviewed(Map<String, dynamic> row) async {
    if (row['reviewed'] == true) return;
    setState(() => row['reviewed'] = true);
    try {
      await Services.outbox.submit('/api/v1/notes/flow/review', {
        'uuid': const Uuid().v4(),
        'flow': widget.flow,
        'section': _section,
        'id': row['id'],
        'reviewed': true,
      });
    } catch (e) {
      if (mounted) {
        setState(() => row['reviewed'] = false);
        showProblem(context, e.toString());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final currency = _data?['currency'] as String?;
    final rows = _rows(_section);
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
          const Text('Your team', style: TextStyle(fontSize: 11.5, color: AppColors.muted, fontWeight: FontWeight.w500)),
        ]),
      ),
      body: _data == null && _error != null
          ? ErrorView(message: _error!, onRetry: _load)
          : _data == null
              ? const LoadingView()
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<String>(
                        segments: [
                          for (final (k, label) in NoteFlowScreen._sections) ButtonSegment(value: k, label: Text(label)),
                        ],
                        selected: {_section},
                        onSelectionChanged: (v) => setState(() => _section = v.first),
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (rows.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(30),
                        child: Center(child: Text('Nothing here.', style: TextStyle(color: AppColors.muted))),
                      ),
                    for (final r in rows) _row(r, currency),
                    if (rows.isNotEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Text('Tap the small circle once you have reviewed a document – it turns green.',
                            style: TextStyle(fontSize: 12, color: AppColors.muted)),
                      ),
                  ]),
                ),
    );
  }

  Widget _row(Map<String, dynamic> r, String? currency) {
    final po = _section == 'po';
    final linked = r['linked'] is Map ? (r['linked'] as Map).cast<String, dynamic>() : null;
    final number = po ? '${r['name']}  ↔  ${linked != null ? linked['name'] : 'Invoice pending'}' : '${r['name']}';
    final reviewed = r['reviewed'] == true;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () async {
          await Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => NoteFlowDetailScreen(
                    row: r,
                    section: _section,
                    flowTitle: widget.title,
                    currency: currency,
                    onReviewed: () => _markReviewed(r),
                  )));
          if (mounted) setState(() {});
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(number, style: const TextStyle(fontWeight: FontWeight.w800)),
                Text(
                    [
                      fmtDayMonth(r['date']),
                      '${_party(r['from']) ?? asText(r['party']) ?? ''} → ${_party(r['to']) ?? ''}',
                    ].where((s) => s.trim().isNotEmpty).join(' · '),
                    style: const TextStyle(fontSize: 12, color: AppColors.muted)),
              ]),
            ),
            Text(fmtMoney(r['amount'] as num?, currency), style: const TextStyle(fontWeight: FontWeight.w900)),
            IconButton(
              tooltip: reviewed ? 'Reviewed' : 'Mark as reviewed',
              onPressed: reviewed ? null : () => _markReviewed(r),
              icon: Icon(reviewed ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                  color: reviewed ? AppColors.success : AppColors.muted),
            ),
          ]),
        ),
      ),
    );
  }
}

String? _party(dynamic v) => v is Map ? asText(v['name']) : asText(v);

/// "21 Oct" from an Odoo date or datetime; empty when there is none.
String fmtDayMonth(dynamic raw) {
  final d = DateTime.tryParse((asText(raw) ?? '').replaceFirst(' ', 'T'));
  if (d == null) return asText(raw) ?? '';
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day.toString().padLeft(2, '0')} ${months[d.month - 1]}';
}

/// One debit note, credit note or PO: every detail, its items, the linked document and its PDF.
class NoteFlowDetailScreen extends StatefulWidget {
  const NoteFlowDetailScreen({
    super.key,
    required this.row,
    required this.section,
    required this.flowTitle,
    required this.currency,
    required this.onReviewed,
  });

  final Map<String, dynamic> row;
  final String section;
  final String flowTitle;
  final String? currency;
  final Future<void> Function() onReviewed;

  @override
  State<NoteFlowDetailScreen> createState() => _NoteFlowDetailScreenState();
}

class _NoteFlowDetailScreenState extends State<NoteFlowDetailScreen> {
  static const _kinds = {'debit': 'Debit note', 'credit': 'Credit note', 'po': 'Purchase order'};

  Map<String, dynamic> get r => widget.row;

  String _withType(dynamic v) {
    if (v is! Map) return asText(v) ?? '-';
    final type = asText(v['type']);
    return type == null ? '${v['name']}' : '${v['name']} ($type)';
  }

  String? _pdfOf(Map<String, dynamic> doc) =>
      asText(doc['pdf']) ?? (widget.section == 'po' ? null : '/api/v1/notes/${doc['id']}/pdf');

  Future<void> _share(String endpoint, String name) async {
    try {
      final url = await Services.api.url(endpoint);
      final res = await http.get(Uri.parse(url), headers: await Services.api.authHeaders());
      if (res.statusCode != 200) throw Exception('Server returned status ${res.statusCode}');
      final file = File('${(await getTemporaryDirectory()).path}/${name.replaceAll(RegExp(r'[\\/:*?"<>|\s]'), '_')}.pdf');
      await file.writeAsBytes(res.bodyBytes, flush: true);
      await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: 'application/pdf')], subject: name));
    } catch (e) {
      if (mounted) showProblem(context, e.toString());
    }
  }

  Widget _pdfButtons(String? endpoint, String name) {
    if (endpoint == null) return const SizedBox.shrink();
    // The three actions side by side, sharing the width.
    Widget action(IconData icon, String label, VoidCallback onTap) => Expanded(
          child: OutlinedButton(
            onPressed: onTap,
            style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10)),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(icon, size: 18), const SizedBox(width: 5), Text(label)]),
            ),
          ),
        );
    return Row(children: [
      action(Icons.picture_as_pdf_rounded, 'View PDF',
          () => openPdfPreview(context, title: name, endpoint: endpoint, filename: '$name.pdf')),
      const SizedBox(width: 6),
      action(Icons.download_rounded, 'Download', () => downloadAndSavePdf(context, endpoint: endpoint, filename: '$name.pdf')),
      const SizedBox(width: 6),
      action(Icons.share_rounded, 'Share', () => _share(endpoint, name)),
    ]);
  }

  Widget _card(String title, Widget child) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
          const SizedBox(height: 8),
          child,
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final cur = widget.currency;
    final po = widget.section == 'po';
    final name = '${r['name']}';
    final linked = r['linked'] is Map ? (r['linked'] as Map).cast<String, dynamic>() : null;
    final lines = ((r['lines'] as List?) ?? const []).whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
    final scheme = asText(r['scheme']);
    final margin = asText(r['margin']);
    final facts = <(String, String)>[
      (po ? 'PO No.' : (widget.section == 'debit' ? 'DN No.' : 'CN No.'), name),
      ('Date', fmtDate0(r['date'])),
      ('Party name', asText(r['party']) ?? _party(r['to']) ?? '-'),
      ('Amount', fmtMoney(r['amount'] as num?, cur)),
      ('Raised by', _party(r['raised_by']) ?? '-'),
      ('Raised from', _withType(r['from'])),
      ('Raised to', _withType(r['to'])),
      ('Raised for', asText(r['raised_for']) ?? '-'),
      if (scheme != null || margin != null) ('Scheme · Margin', [scheme ?? '-', margin ?? '-'].join(' · ')),
    ];
    final totalQty = lines.fold<num>(0, (a, l) => a + ((l['qty'] as num?) ?? 0));
    final totalAmount = lines.fold<num>(0, (a, l) => a + ((l['amount'] as num?) ?? 0));
    final reviewed = r['reviewed'] == true;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
          Text('${_kinds[widget.section]} · ${widget.flowTitle}',
              style: const TextStyle(fontSize: 11.5, color: AppColors.muted, fontWeight: FontWeight.w500)),
        ]),
      ),
      body: ListView(padding: EdgeInsets.fromLTRB(16, 4, 16, 32 + MediaQuery.of(context).padding.bottom), children: [
        _card(
          'Details',
          Column(children: [
            for (final (k, v) in facts)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 120, child: Text(k, style: const TextStyle(color: AppColors.muted, fontSize: 13))),
                  Expanded(child: Text(v, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5))),
                ]),
              ),
          ]),
        ),
        if (asText(r['description']) != null) _card('Description', Text('${r['description']}')),
        if (lines.isNotEmpty)
          _card(
            'Item details',
            Table(
              columnWidths: const {0: FlexColumnWidth(3), 1: FlexColumnWidth(1), 2: FlexColumnWidth(1.6), 3: FlexColumnWidth(1.8)},
              children: [
                const TableRow(children: [
                  Text('Flavour', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                  Text('Qty', textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                  Text('Rate', textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                  Text('Amount', textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                ]),
                for (final l in lines)
                  TableRow(children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(flavourLabel({'name': l['product'], 'code': l['code']}), style: const TextStyle(fontSize: 12.5)),
                    ),
                    Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(fmtQty((l['qty'] as num?) ?? 0), textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5))),
                    Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(l['rate'] == null ? '' : fmtMoney(l['rate'] as num?, cur),
                            textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5))),
                    Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(fmtMoney(l['amount'] as num?, cur), textAlign: TextAlign.right, style: const TextStyle(fontSize: 12.5))),
                  ]),
                TableRow(children: [
                  const Text('Total', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5)),
                  Text(fmtQty(totalQty), textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5)),
                  const SizedBox.shrink(),
                  Text(fmtMoney(totalAmount, cur), textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5)),
                ]),
              ],
            ),
          ),
        _card(
          po ? 'Linked invoice' : (widget.section == 'debit' ? 'Linked credit note' : 'Linked debit note'),
          linked == null
              ? Text(po ? 'Invoice pending' : 'Not linked yet', style: const TextStyle(color: AppColors.muted))
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                      [
                        '${linked['name']}',
                        if (_party(linked['from']) != null) '${_party(linked['from'])} → ${_party(linked['to']) ?? ''}',
                      ].join(' · '),
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  _pdfButtons(asText(linked['pdf']) ?? (po ? null : '/api/v1/notes/${linked['id']}/pdf'), '${linked['name']}'),
                ]),
        ),
        // One set of PDF buttons on the page: the linked document's when there is one, else this document's.
        if (linked == null) _card('PDF', _pdfButtons(_pdfOf(r), name)),
        FilledButton.icon(
          onPressed: reviewed
              ? null
              : () async {
                  await widget.onReviewed();
                  if (mounted) setState(() {});
                },
          // Green once reviewed (it stays green although it can no longer be tapped).
          style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
              disabledBackgroundColor: AppColors.success,
              disabledForegroundColor: Colors.white),
          icon: Icon(reviewed ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded),
          label: Text(reviewed ? 'Reviewed by you' : 'Mark as reviewed'),
        ),
      ]),
    );
  }
}

/// "21-Oct-2026" from an Odoo date or datetime.
String fmtDate0(dynamic raw) {
  final d = DateTime.tryParse((asText(raw) ?? '').replaceFirst(' ', 'T'));
  if (d == null) return asText(raw) ?? '-';
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day.toString().padLeft(2, '0')}-${months[d.month - 1]}-${d.year}';
}
