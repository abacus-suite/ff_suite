import 'package:flutter/material.dart';

import '../../core/format.dart';
import '../../core/theme.dart';

/// What is behind one box of the Employee report: Bottles sold (flavour-wise), Onboarded outlets,
/// POs to distributor, New leads or Expenses. The rows come in the report call's `details` block.
class EmployeeBoxScreen extends StatelessWidget {
  const EmployeeBoxScreen({
    super.key,
    required this.kind,
    required this.title,
    required this.name,
    required this.rangeText,
    required this.rows,
    this.currency,
    this.onDownload,
  });

  /// Shown as a download button on the page (Excel / PDF of this list).
  final VoidCallback? onDownload;

  /// bottles | outlets | pos | leads | expenses
  final String kind;
  final String title;
  final String name;
  final String rangeText;
  final List<Map<String, dynamic>> rows;
  final String? currency;

  static String? _t(dynamic v) => v is Map ? asText(v['name']) : asText(v);

  static String _day(dynamic raw) {
    final d = DateTime.tryParse((asText(raw) ?? '').replaceFirst(' ', 'T'));
    if (d == null) return asText(raw) ?? '';
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day.toString().padLeft(2, '0')} ${months[d.month - 1]}';
  }

  static num _n(dynamic v) => v is num ? v : num.tryParse('${v ?? ''}') ?? 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('$title · $name', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
          Text(rangeText, style: const TextStyle(fontSize: 11.5, color: AppColors.muted, fontWeight: FontWeight.w500)),
        ]),
        actions: [
          if (onDownload != null && rows.isNotEmpty)
            IconButton(tooltip: 'Download', icon: const Icon(Icons.download_rounded), onPressed: onDownload),
        ],
      ),
      body: rows.isEmpty
          ? const Center(child: Text('No details for these dates.', style: TextStyle(color: AppColors.muted)))
          : ListView(padding: EdgeInsets.fromLTRB(16, 4, 16, MediaQuery.paddingOf(context).bottom + 96), children: [
              if (kind == 'outlets') _count(),
              if (kind == 'bottles') _bottles() else for (final r in rows) _row(context, r),
            ]),
    );
  }

  Widget _count() => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: AppColors.success.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          const Icon(Icons.storefront_rounded, color: AppColors.success),
          const SizedBox(width: 10),
          const Expanded(child: Text('Outlet count', style: TextStyle(fontWeight: FontWeight.w800))),
          Text('${rows.length}', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 20, color: AppColors.success)),
        ]),
      );

  Widget _bottles() {
    final total = rows.fold<num>(0, (a, r) => a + _n(r['qty'] ?? r['bottles']));
    Widget line(String a, String b, {bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(children: [
            Expanded(child: Text(a, style: TextStyle(fontWeight: bold ? FontWeight.w900 : FontWeight.w600))),
            Text(b, style: TextStyle(fontWeight: bold ? FontWeight.w900 : FontWeight.w800)),
          ]),
        );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Flavour-wise', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
        const SizedBox(height: 4),
        line('Flavour', 'Bottles', bold: true),
        for (final r in rows)
          line(flavourLabel({'name': r['product'] ?? r['flavour'] ?? r['name'], 'code': r['code']}), fmtQty(_n(r['qty'] ?? r['bottles']))),
        const Divider(),
        line('Total', fmtQty(total), bold: true),
      ]),
    );
  }

  Widget _row(BuildContext context, Map<String, dynamic> r) {
    final (String title, String sub, String? right, String? chip) = switch (kind) {
      'outlets' => (
          _t(r['name']) ?? '-',
          [
            ['Onboarded ${_day(r['onboarded_date'] ?? r['date'])}', _t(r['category']), _t(r['mrp_category'])].whereType<String>().join(' · '),
            'Business category: ${_t(r['business_category']) ?? '-'}',
          ].join('\n'),
          null,
          null,
        ),
      'pos' => (
          _t(r['name']) ?? '-',
          [_day(r['date']), _t(r['outlet']), _t(r['distributor']), if (r['qty'] != null) '${fmtQty(_n(r['qty']))} bottles']
              .whereType<String>()
              .where((s) => s.isNotEmpty)
              .join(' · '),
          r['amount'] == null ? null : fmtMoney(_n(r['amount']), currency),
          _t(r['status']),
        ),
      'leads' => (
          _t(r['name']) ?? '-',
          [_t(r['category']), _t(r['area'] ?? r['city']), _day(r['date'])].whereType<String>().where((s) => s.isNotEmpty).join(' · '),
          null,
          asText(r['follow_up']) != null ? 'Follow up ${_day(r['follow_up'])}' : _t(r['status']),
        ),
      _ => (
          [_t(r['category']), _t(r['sub_category'])].whereType<String>().join(' · '),
          [_day(r['date']), _t(r['description'])].whereType<String>().where((s) => s.isNotEmpty).join(' · '),
          r['amount'] == null ? null : fmtMoney(_n(r['amount']), currency),
          _t(r['status'] ?? r['state']),
        ),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _details(context, title, r),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title.isEmpty ? '-' : title, style: const TextStyle(fontWeight: FontWeight.w800)),
                if (sub.isNotEmpty) Text(sub, style: const TextStyle(fontSize: 12, color: AppColors.muted)),
              ]),
            ),
            if (right != null) Text(right, style: const TextStyle(fontWeight: FontWeight.w900)),
            if (chip != null) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(color: AppColors.primary.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
                child: Text(chip, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.primary)),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  /// Every field the server sent for the row, for "tap a lead for its full details".
  void _details(BuildContext context, String title, Map<String, dynamic> r) {
    String label(String k) => k.replaceAll('_', ' ').replaceFirstMapped(RegExp(r'^.'), (m) => m[0]!.toUpperCase());
    final facts = [
      for (final e in r.entries)
        if (e.key != 'id' && e.value is! List && _t(e.value) != null) (label(e.key), _t(e.value)!),
    ];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 17)),
            const SizedBox(height: 8),
            for (final (k, v) in facts)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 120, child: Text(k, style: const TextStyle(color: AppColors.muted, fontSize: 13))),
                  Expanded(child: Text(v, style: const TextStyle(fontWeight: FontWeight.w700))),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}
