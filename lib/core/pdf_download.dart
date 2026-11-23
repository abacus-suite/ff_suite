import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'format.dart';
import 'services.dart';
import 'theme.dart';

export 'pdf_preview_screen.dart';

/// Saves [bytes] as [name] in the phone's Downloads folder (MediaStore on Android 10+, a plain file on older
/// phones). True when the file is there.
Future<bool> saveFileToDownloads(String name, List<int> bytes, {String mime = 'application/pdf'}) async {
  if (!Platform.isAndroid) return false;
  try {
    final ok = await const MethodChannel('ff/whatsapp').invokeMethod<bool>('saveToDownloads', {
      'name': name,
      'bytes': Uint8List.fromList(bytes),
      'mime': mime,
    });
    if (ok == true) return true;
  } catch (_) {
    // Older build without the native call: try the folder directly.
  }
  try {
    final dir = Directory('/storage/emulated/0/Download');
    if (!await dir.exists()) return false;
    await File('${dir.path}/$name').writeAsBytes(bytes, flush: true);
    return true;
  } catch (_) {
    return false;
  }
}

/// Downloads a PDF from an authenticated backend API endpoint and registers it
/// directly into the device's public Downloads directory via Android MediaStore,
/// so it immediately appears in the phone's native Downloads & Files apps.
Future<File?> downloadAndSavePdf(
  BuildContext context, {
  required String endpoint,
  required String filename,
}) async {
  final safeName = filename
      .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
      .replaceAll(RegExp(r'\s+'), '_');
  final normalizedName = safeName.endsWith('.pdf') ? safeName : '$safeName.pdf';

  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      duration: const Duration(seconds: 40),
      content: Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text('Downloading $normalizedName…')),
        ],
      ),
    ),
  );

  try {
    final url = await Services.api.url(endpoint);
    final headers = await Services.api.authHeaders();
    final response = await http.get(Uri.parse(url), headers: headers);

    if (response.statusCode != 200) {
      throw Exception('Server returned ${response.statusCode}');
    }

    final bytes = response.bodyBytes;

    final saved = await saveFileToDownloads(normalizedName, bytes);
    if (!saved && Platform.isAndroid) throw Exception('Could not save $normalizedName to Downloads');

    // 3. Cache in temp directory for SharePlus
    final tempDir = await getTemporaryDirectory();
    final tempFile = File('${tempDir.path}/$normalizedName');
    await tempFile.writeAsBytes(bytes);

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 6),
        behavior: SnackBarBehavior.floating,
        content: Row(
          children: [
            const Icon(Icons.check_circle_rounded, color: Colors.greenAccent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Saved $normalizedName to Downloads',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        action: SnackBarAction(
          label: 'Share',
          textColor: AppColors.primary,
          onPressed: () {
            SharePlus.instance.share(
              ShareParams(
                files: [XFile(tempFile.path, mimeType: 'application/pdf')],
                subject: normalizedName,
                text: normalizedName,
              ),
            );
          },
        ),
      ),
    );
    return tempFile;
  } catch (e) {
    messenger.hideCurrentSnackBar();
    if (context.mounted) {
      showProblem(context, 'PDF download failed: $e');
    }
    return null;
  }
}


/// Downloads an Excel spreadsheet from an authenticated backend API endpoint
/// and registers it directly into the device's public Downloads directory.
Future<File?> downloadAndSaveExcel(
  BuildContext context, {
  required String endpoint,
  required String filename,
}) async {
  final safeName = filename
      .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
      .replaceAll(RegExp(r'\s+'), '_');
  final normalizedName = safeName.endsWith('.xlsx') ? safeName : '$safeName.xlsx';

  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      duration: const Duration(seconds: 40),
      content: Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text('Downloading $normalizedName…')),
        ],
      ),
    ),
  );

  try {
    final url = await Services.api.url(endpoint);
    final headers = await Services.api.authHeaders();
    final response = await http.get(Uri.parse(url), headers: headers);

    if (response.statusCode != 200) {
      throw Exception('Server returned ${response.statusCode}');
    }

    final bytes = response.bodyBytes;

    // 1. Android MediaStore insertion
    if (Platform.isAndroid) {
      try {
        await const MethodChannel('ff/whatsapp').invokeMethod<bool>('saveToDownloads', {
          'name': normalizedName,
          'bytes': bytes,
          'mimeType': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        });
      } catch (_) {}
    }

    // 2. Direct write to public Download directory
    if (Platform.isAndroid) {
      try {
        final publicDownload = Directory('/storage/emulated/0/Download');
        if (await publicDownload.exists()) {
          final file = File('${publicDownload.path}/$normalizedName');
          await file.writeAsBytes(bytes);
        }
      } catch (_) {}
    }

    // 3. Cache in temp directory for SharePlus
    final tempDir = await getTemporaryDirectory();
    final tempFile = File('${tempDir.path}/$normalizedName');
    await tempFile.writeAsBytes(bytes);

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 6),
        behavior: SnackBarBehavior.floating,
        content: Row(
          children: [
            const Icon(Icons.check_circle_rounded, color: Colors.greenAccent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Saved $normalizedName to Downloads',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        action: SnackBarAction(
          label: 'Share',
          textColor: AppColors.primary,
          onPressed: () {
            SharePlus.instance.share(
              ShareParams(
                files: [XFile(tempFile.path, mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')],
                subject: normalizedName,
                text: normalizedName,
              ),
            );
          },
        ),
      ),
    );
    return tempFile;
  } catch (e) {
    messenger.hideCurrentSnackBar();
    if (context.mounted) {
      showProblem(context, 'Excel download failed: $e');
    }
    return null;
  }
}
