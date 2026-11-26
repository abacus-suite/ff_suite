import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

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
