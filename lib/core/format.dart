import 'dart:async';

import 'package:flutter/material.dart';

import 'services.dart';

String _two(int n) => n.toString().padLeft(2, '0');

DateTime? parseServerTime(dynamic iso) => iso is String ? DateTime.parse(iso).toLocal() : null;

String fmtTime(dynamic iso) {
  final dt = parseServerTime(iso);
  return dt == null ? '--:--' : '${_two(dt.hour)}:${_two(dt.minute)}';
}

String fmtDate(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';

/// How late, as people say it: "45 mins late", "1 hr late", "1 hr 29 mins late".
String fmtLate(num minutes) {
  final total = minutes.round();
  final h = total ~/ 60, m = total % 60;
  return [
    if (h > 0) '$h ${h == 1 ? 'hr' : 'hrs'}',
    if (m > 0 || h == 0) '$m ${m == 1 ? 'min' : 'mins'}',
    'late',
  ].join(' ');
}

/// The heading of a manager's alert, in the client's wording (an older server still sends the earlier words).
String alertTitle(Map alert) =>
    const {'not_punched_in': 'Not punched in yet', 'beat_not_selected': 'Beat plan not selected'}['${alert['key']}'] ??
    '${alert['title']}';

String fmtHours(num? hours) {
  final minutes = ((hours ?? 0) * 60).round();
  return '${minutes ~/ 60}h ${_two(minutes % 60)}m';
}

const monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

const _currencySymbols = {'INR': '₹', 'USD': '\$', 'EUR': '€'};

String fmtMoney(num? amount, [String? currency = 'INR']) {
  final value = (amount ?? 0).abs().toStringAsFixed(2).split('.');
  final grouped = value[0].replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  final symbol = _currencySymbols[currency] ?? '${currency ?? ''} ';
  return '${(amount ?? 0) < 0 ? '-' : ''}$symbol$grouped.${value[1]}';
}

/// Odoo sends `false` for an empty text field, so never cast such a value to
/// String: read it through here.
String? asText(dynamic value) {
  if (value == null || value == false) return null;
  final text = value.toString().trim();
  return text.isEmpty ? null : text;
}

/// The number to call an employee on. The server's latest number comes first (`latest_phone`), then the
/// numbers on the row and on its `employee`, in one fixed order, so every list calls the same number.
String? latestPhone(Map? row) {
  if (row == null) return null;
  final e = row['employee'] is Map ? row['employee'] as Map : const {};
  for (final v in [
    row['latest_phone'], e['latest_phone'],
    row['mobile_phone'], e['mobile_phone'],
    row['mobile'], e['mobile'],
    row['phone'], e['phone'],
  ]) {
    final t = asText(v);
    if (t != null) return t;
  }
  return null;
}

/// A phone number as WhatsApp wants it: digits with the country code. A 10-digit Indian mobile
/// ("98470 12345", or "098470 12345") gets 91 in front; one that already has a code is kept.
String? whatsAppNumber(String? phone) {
  var digits = (phone ?? '').replaceAll(RegExp(r'\D'), '');
  if (digits.length == 11 && digits.startsWith('0')) digits = digits.substring(1);
  if (digits.length == 10) digits = '91$digits';
  return digits.length >= 11 ? digits : null;
}

/// A flavour's full name, without the "[MS] " that Odoo's display name puts in front.
String flavourName(Map p) =>
    (asText(p['name']) ?? '').replaceFirst(RegExp(r'^\[[^\]]*\]\s*'), '');

/// The Product Code of a product: the one short code the office keeps on the product master.
String? productCode(Map p) => asText(p['code']) ?? asText(p['sku']) ?? asText(p['default_code']);

/// A flavour as every list shows it: the full name with its code, "Mango Saffron (MS)".
String flavourLabel(Map p) {
  final code = productCode(p);
  final name = flavourName(p);
  if (code == null) return name;
  if (name.isEmpty) return code;
  if (name.toUpperCase().endsWith('(${code.toUpperCase()})')) return name;
  return '$name ($code)';
}

String fmtQty(num qty) => qty == qty.roundToDouble() ? qty.toInt().toString() : qty.toStringAsFixed(2);

/// Tell every screen something changed, and hold the Home screen behind a loader until it has the new state.
void settleAndRefresh() {
  Services.settling.value = true;
  // Never stuck: if Home is not on screen to clear it, it clears itself.
  Timer(const Duration(seconds: 10), () => Services.settling.value = false);
  Services.refresh.value++;
}

void showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// The one way the app tells somebody something is wrong or missing: a dialog
/// that has to be dismissed, so it is read. [message] is a text or a list of
/// things to put right.
/// Back to the Home screen, closing whatever is open on top of it.
void goToHome() {
  Services.navigatorKey.currentState?.popUntil((route) => route.isFirst);
  Services.goHome.value++;
}

Future<void> showProblem(BuildContext context, Object message, {String title = 'Please check'}) async {
  await _problemDialog(context, message, title);
  // "Check in for the day" is always answered on Home, where the button is.
  final text = message is List ? message.join(' ') : '$message';
  if (text.contains('Check in for the day') || text.contains('Start your day')) goToHome();
}

Future<void> _problemDialog(BuildContext context, Object message, String title) {
  final items = message is List
      ? message.map((e) => '$e').toList()
      : [('$message').replaceFirst(RegExp(r'^(Exception|ApiException|Bad state): '), '')];
  const red = Color(0xFFE5484D);
  return showDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
      contentPadding: const EdgeInsets.fromLTRB(24, 22, 24, 6),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(color: red.withValues(alpha: 0.12), shape: BoxShape.circle),
              child: const Icon(Icons.priority_high_rounded, color: red),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18))),
          ]),
          const SizedBox(height: 14),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final item in items)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 7),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        if (items.length > 1)
                          const Padding(
                            padding: EdgeInsets.only(top: 6, right: 9),
                            child: Icon(Icons.circle, size: 6, color: red),
                          ),
                        Expanded(child: Text(item, style: const TextStyle(fontSize: 14.5, height: 1.35))),
                      ]),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(dialog).pop(),
          style: FilledButton.styleFrom(
              minimumSize: const Size(96, 44), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
