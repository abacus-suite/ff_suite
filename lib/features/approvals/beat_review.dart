import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// One beat waiting for the manager. Nothing is decided here: tapping opens every detail of it.
class BeatRow extends StatelessWidget {
  const BeatRow({super.key, required this.title, required this.lines, required this.onTap});

  final String title;

  /// "Drawn by … · 6 outlets", "Asked on …".
  final List<String> lines;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Container(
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
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title,
                        maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                    for (final line in lines)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(line, style: const TextStyle(fontSize: 12, color: AppColors.muted)),
                      ),
                  ]),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: const Color(0xFFFEF3C7), borderRadius: BorderRadius.circular(12)),
                  child:
                      const Text('Waiting', style: TextStyle(color: Color(0xFFB45309), fontSize: 11, fontWeight: FontWeight.w800)),
                ),
              ]),
            ),
          ),
        ),
      );
}

/// Every detail of a beat before it is approved: its facts, each outlet with its area, then Reject or Approve.
class BeatDetailScreen extends StatefulWidget {
  const BeatDetailScreen(
      {super.key,
      required this.title,
      required this.subtitle,
      required this.facts,
      required this.outlets,
      required this.onDecide,
      this.onEdit});

  /// Opens the beat's form to correct it; true when it was saved.
  final Future<bool> Function()? onEdit;

  final String title;
  final String subtitle;
  final List<(String, String)> facts;

  /// (outlet name, area)
  final List<(String, String)> outlets;
  final Future<bool> Function(bool approve) onDecide;

  @override
  State<BeatDetailScreen> createState() => _BeatDetailScreenState();
}

class _BeatDetailScreenState extends State<BeatDetailScreen> {
  bool _busy = false;

  Future<void> _go(bool approve) async {
    setState(() => _busy = true);
    final done = await widget.onDecide(approve);
    if (!mounted) return;
    setState(() => _busy = false);
    if (done) Navigator.of(context).pop();
  }

  BoxDecoration _box(double radius) => BoxDecoration(
      color: Colors.white, borderRadius: BorderRadius.circular(radius), border: Border.all(color: AppColors.border));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.title,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
          Text(widget.subtitle, style: const TextStyle(fontSize: 11.5, color: AppColors.muted, fontWeight: FontWeight.w500)),
        ]),
        actions: [
          if (widget.onEdit != null)
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      // Saved changes are read again from the list this page was opened from.
                      if (await widget.onEdit!() && context.mounted) Navigator.of(context).pop();
                    },
              icon: const Icon(Icons.edit_rounded, size: 18),
              label: const Text('Edit', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: _box(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Beat details', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
            const SizedBox(height: 4),
            for (final (label, value) in widget.facts)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label, style: const TextStyle(color: AppColors.muted, fontSize: 13)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(value,
                        textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                  ),
                ]),
              ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 16, 2, 8),
          child: Text('Outlets (${widget.outlets.length})', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
        ),
        for (final (name, area) in widget.outlets)
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: _box(12),
            child: Row(children: [
              Expanded(child: Text(name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5))),
              const SizedBox(width: 10),
              // Not a flex child: it takes only its own width (wrapping past 130), so every area ends at the right edge.
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 130),
                child: Text(area,
                    textAlign: TextAlign.right,
                    style: const TextStyle(color: AppColors.muted, fontWeight: FontWeight.w700, fontSize: 12.5)),
              ),
            ]),
          ),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _busy ? null : () => _go(false),
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                    foregroundColor: AppColors.primary,
                    side: const BorderSide(color: AppColors.primary),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26))),
                child: const Text('Reject', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton(
                onPressed: _busy ? null : () => _go(true),
                style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                    backgroundColor: AppColors.success,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26))),
                child: _busy
                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))
                    : const Text('Approve', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
