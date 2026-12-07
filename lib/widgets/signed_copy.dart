import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/legal/agreement_pdf.dart';
import '../data/models/lending_admin.dart';
import '../state/app_state.dart';
import 'primitives.dart';

/// Builds the signed copy as a PDF (the documents at the versions signed and
/// the signature page) and opens it. Used by the customer and the panel.
Future<void> downloadSignedCopy(
  BuildContext context, {
  required SignatureRecord record,
  required String customerName,
  String customerRef = '',
  Uint8List? signaturePng,
}) async {
  final app = context.read<AppState>();
  showToast(context, 'Preparing the PDF...', icon: Icons.download_rounded);
  try {
    var png = signaturePng;
    if (png == null && record.url.isNotEmpty) {
      png = Uint8List.fromList((await app.download(record.url)).bytes);
    }
    final docs = await app.loadSignedDocuments(record.documents);
    if (docs.isEmpty) {
      if (context.mounted) showToast(context, 'The signed documents could not be fetched.', error: true);
      return;
    }
    final bytes = await signedAgreementsPdf(
      documents: docs,
      customerName: customerName,
      customerRef: customerRef,
      typedName: record.typedName,
      signedAt: record.signedAt,
      device: record.device,
      signaturePng: png,
    );
    if (!context.mounted) return;
    final stem = customerRef.isNotEmpty ? customerRef : 'copy';
    final day = record.signedAt.toIso8601String().substring(0, 10);
    await savePdfAndOpen(context, bytes, 'kudi9ja-signed-agreements-$stem-$day.pdf');
  } catch (_) {
    if (context.mounted) showToast(context, 'The PDF could not be made. Try again.', error: true);
  }
}
