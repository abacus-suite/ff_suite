import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../core/format.dart';
import '../../core/services.dart';
import '../../core/theme.dart';

/// The pictures taken while onboarding (front, sign board), side by side for the manager. Tap one to enlarge it.
class OutletPictures extends StatefulWidget {
  const OutletPictures({super.key, required this.partnerId, required this.pictures});

  final int partnerId;

  /// `[{id, label}]` from the approvals list.
  final List<Map<String, dynamic>> pictures;

  @override
  State<OutletPictures> createState() => _OutletPicturesState();
}

class _OutletPicturesState extends State<OutletPictures> {
  final Map<int, Future<Uint8List?>> _bytes = {};

  Future<Uint8List?> _fetch(int id) => _bytes.putIfAbsent(id, () async {
        try {
          final url = await Services.api.url('/api/v1/clients/${widget.partnerId}/onboard-photos/$id');
          final response = await http.get(Uri.parse(url), headers: await Services.api.authHeaders());
          return response.statusCode == 200 ? response.bodyBytes : null;
        } catch (_) {
          return null;
        }
      });

  void _open(String label, Uint8List bytes) => Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white, title: Text(label)),
          body: InteractiveViewer(maxScale: 6, child: Center(child: Image.memory(bytes))),
        ),
      ));

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Padding(
        padding: EdgeInsets.fromLTRB(2, 0, 0, 8),
        child: Text('Outlet pictures', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
      ),
      if (widget.pictures.isEmpty)
        const Padding(
          padding: EdgeInsets.fromLTRB(2, 0, 0, 12),
          child: Text('No pictures were added.', style: TextStyle(color: AppColors.muted)),
        )
      else
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(children: [
            for (final (i, p) in widget.pictures.indexed) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(
                child: FutureBuilder<Uint8List?>(
                  future: _fetch(p['id'] as int),
                  builder: (context, snap) {
                    final bytes = snap.data;
                    return InkWell(
                      onTap: bytes == null ? null : () => _open('${p['label']}', bytes),
                      child: Column(children: [
                        Container(
                          height: 120,
                          width: double.infinity,
                          clipBehavior: Clip.antiAlias,
                          decoration: BoxDecoration(color: const Color(0xFFDCE6F0), borderRadius: BorderRadius.circular(12)),
                          child: bytes != null
                              ? Image.memory(bytes, fit: BoxFit.cover)
                              : Center(
                                  child: snap.connectionState != ConnectionState.done
                                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                                      : const Icon(Icons.broken_image_rounded, color: AppColors.muted)),
                        ),
                        const SizedBox(height: 4),
                        Text('${p['label']}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                      ]),
                    );
                  },
                ),
              ),
            ],
          ]),
        ),
    ]);
  }
}

const _shortMonths = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// A value as text: the name of a linked record, or null for an empty one.
String? _value(dynamic v) {
  if (v is Map) return _value(v['name']);
  if (v == null || v == false || '$v'.trim().isEmpty) return null;
  return '$v';
}

String? _sender(Map<String, dynamic> c) => _value(c['added_by']);

/// "20 Oct", with ", 4:15 pm" when the time is wanted.
String? _added(Map<String, dynamic> c, {bool time = false}) {
  final at = parseServerTime(c['added_at']);
  if (at == null) return null;
  final day = '${at.day} ${_shortMonths[at.month - 1]}';
  if (!time) return day;
  final hour = at.hour % 12 == 0 ? 12 : at.hour % 12;
  return '$day, $hour:${at.minute.toString().padLeft(2, '0')} ${at.hour < 12 ? 'am' : 'pm'}';
}

/// One onboarded outlet waiting: who sent it and when. Nothing is decided here; tapping opens the review.
class OnboardRow extends StatelessWidget {
  const OnboardRow({super.key, required this.contact, required this.onTap});

  final Map<String, dynamic> contact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final by = [if (_sender(contact) != null) 'By ${_sender(contact)}', _added(contact, time: true)].whereType<String>().join(' · ');
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: AppColors.border)),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              const CircleAvatar(
                  backgroundColor: Color(0xFFDDE8FD), child: Icon(Icons.storefront_rounded, color: AppColors.primary, size: 20)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${contact['name']}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                  Text(by, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: AppColors.muted)),
                ]),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(color: const Color(0xFFFEF3C7), borderRadius: BorderRadius.circular(12)),
                child: const Text('To review',
                    style: TextStyle(color: Color(0xFFB45309), fontSize: 11, fontWeight: FontWeight.w800)),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The outlet as it was onboarded, its pictures, and Accept or Reject; the decision leads to the Reviewed page.
class OnboardDetailScreen extends StatefulWidget {
  const OnboardDetailScreen({super.key, required this.contact, required this.onDecide});

  final Map<String, dynamic> contact;
  final Future<bool> Function(bool approve) onDecide;

  @override
  State<OnboardDetailScreen> createState() => _OnboardDetailScreenState();
}

class _OnboardDetailScreenState extends State<OnboardDetailScreen> {
  bool _busy = false;

  Future<void> _go(bool approve) async {
    setState(() => _busy = true);
    final done = await widget.onDecide(approve);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!done) return;
    final c = widget.contact;
    Navigator.of(context).pushReplacement(MaterialPageRoute(
        builder: (_) => OnboardReviewedScreen(
            name: '${c['name']}', accepted: approve, distributor: '${c['category_type']}' == 'distributor', at: DateTime.now())));
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.contact;
    String or(String? v) => v ?? '-';
    String join(List<String?> parts) => parts.whereType<String>().isEmpty ? '-' : parts.whereType<String>().join(' · ');
    String yes(dynamic v) => v == true ? 'Yes' : 'No';
    final onboarded = DateTime.tryParse(_value(c['onboarded_date']) ?? '');
    final margin = c['margin'] is num ? '${fmtQty(c['margin'] as num)}%' : _value(c['margin']);
    final rows = <(String, String)>[
      ('Status', 'Waiting for review'),
      // The line of business (Café, Restaurant…); a distributor has none, so it shows what it is.
      ('Category', or(_value(c['business_category']) ?? _value(c['category']) ?? _value(c['category_type']))),
      ('GSTIN', or(_value(c['gstin'] ?? c['vat']))),
      ('Region', or(_value(c['region']))),
      ('District / Territory', join([_value(c['district']), _value(c['territory'])])),
      ('Distributor', or(_value(c['distributor']))),
      ('MRP category', or(_value(c['mrp_category']))),
      ('Scheme · Margin', join([_value(c['scheme']), margin])),
      ('Swiggy · Zomato', '${yes(c['swiggy'])} · ${yes(c['zomato'])}'),
      ('Onboarded date',
          onboarded == null ? '-' : '${onboarded.day}-${_shortMonths[onboarded.month - 1]}-${onboarded.year}'),
      ('Address', or(_value(c['address']))),
      ('Phone', or(_value(c['phone']))),
    ];
    final submitted = [if (_sender(c) != null) 'Submitted by ${_sender(c)}', _added(c)].whereType<String>().join(' · ');
    final pictures = ((c['pictures'] as List?) ?? const []).whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
    const shape = StadiumBorder();
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${c['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
          Text(submitted, style: const TextStyle(fontSize: 11.5, color: AppColors.muted, fontWeight: FontWeight.w500)),
        ]),
      ),
      body: ListView(padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.of(context).padding.bottom), children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Outlet details', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
            const SizedBox(height: 6),
            for (final (label, text) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label, style: const TextStyle(color: AppColors.muted, fontSize: 13)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(text,
                        textAlign: TextAlign.right,
                        style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 13.5,
                            color: label == 'Status' ? const Color(0xFFEA580C) : const Color(0xFF0F172A))),
                  ),
                ]),
              ),
          ]),
        ),
        const SizedBox(height: 14),
        OutletPictures(partnerId: c['id'] as int, pictures: pictures),
        Row(children: [
          Expanded(
            child: SizedBox(
              height: 50,
              child: OutlinedButton(
                onPressed: _busy ? null : () => _go(false),
                style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.primary, side: const BorderSide(color: AppColors.primary), shape: shape),
                child: const Text('Reject', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: SizedBox(
              height: 50,
              child: FilledButton(
                onPressed: _busy ? null : () => _go(true),
                style: FilledButton.styleFrom(backgroundColor: AppColors.success, shape: shape),
                child: _busy
                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))
                    : const Text('Accept', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ),
          ),
        ]),
      ]),
    );
  }
}

/// What the manager sees right after Accept or Reject: who decided and when, and the status before and after.
class OnboardReviewedScreen extends StatelessWidget {
  const OnboardReviewedScreen(
      {super.key, required this.name, required this.accepted, required this.distributor, required this.at});

  final String name;
  final bool accepted;
  final bool distributor;
  final DateTime at;

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  @override
  Widget build(BuildContext context) {
    final who = Services.auth.profile?.name ?? 'you';
    final hour = at.hour % 12 == 0 ? 12 : at.hour % 12;
    final when = '${at.day} ${_months[at.month - 1]}, $hour:${at.minute.toString().padLeft(2, '0')} ${at.hour < 12 ? 'am' : 'pm'}';
    final kind = distributor ? 'distributor' : 'outlet';
    final colour = accepted ? AppColors.success : AppColors.danger;
    Widget line(String label, String value, [Color? tint]) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(children: [
            Text(label, style: const TextStyle(color: AppColors.muted, fontSize: 13.5)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(value,
                  textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14, color: tint)),
            ),
          ]),
        );
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
          const Text('Reviewed', style: TextStyle(fontSize: 11.5, color: AppColors.muted, fontWeight: FontWeight.w500)),
        ]),
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colour.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colour.withValues(alpha: 0.35)),
          ),
          child: Text(
            accepted
                ? 'Accepted by $who on $when. The $kind is now Onboarded.'
                : 'Rejected by $who on $when. The $kind stays a New Lead.',
            style: TextStyle(color: colour, fontWeight: FontWeight.w700, height: 1.35),
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Status', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
            const SizedBox(height: 6),
            line('Before review', 'New Lead – waiting'),
            line(accepted ? 'After you accept' : 'After you reject', accepted ? 'Onboarded' : 'New Lead', colour),
          ]),
        ),
      ]),
    );
  }
}
