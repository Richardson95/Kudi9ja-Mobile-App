import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart' show BuildContext;
import 'package:intl/intl.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/constants/app_config.dart';
import '../../widgets/primitives.dart';
import 'legal_models.dart';

/// The built-in PDF font has no naira sign or curly quotes, so those are
/// spelled out rather than printed as boxes.
String pdfText(String s) => s
    .replaceAll('**', '')
    .replaceAll('\u20a6', 'NGN ')
    .replaceAll(' \u2014 ', ', ')
    .replaceAll(RegExp('[\u2014\u2013]'), '-')
    .replaceAll('\u2022', '*')
    .replaceAll(RegExp('[\u2018\u2019]'), "'")
    .replaceAll(RegExp('[\u201c\u201d]'), '"')
    .replaceAll('\u2026', '...')
    .replaceAll(RegExp(r'[^\x00-\xFF]'), '?');

String _day(DateTime d) => DateFormat('d MMM yyyy, h:mm a').format(d.toLocal());

List<pw.Widget> _document(LegalDocument doc) {
  pw.Widget text(String t, {double size = 10, bool bold = false, double indent = 0}) => pw.Padding(
        padding: pw.EdgeInsets.only(left: indent, bottom: 4),
        child: pw.Text(pdfText(t),
            style: pw.TextStyle(fontSize: size, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal, lineSpacing: 2)),
      );
  final out = <pw.Widget>[
    text(doc.title, size: 16, bold: true),
    text('Version ${doc.version} · in force from ${DateFormat('d MMM yyyy').format(doc.effective)}', size: 9),
    pw.SizedBox(height: 8),
  ];
  for (final section in doc.sections) {
    out.add(pw.SizedBox(height: 4));
    out.add(text(section.title, size: 12, bold: true));
    for (final b in section.blocks) {
      switch (b) {
        case LegalText():
          out.add(text(b.text));
        case LegalNote():
          if (b.title != null) out.add(text(b.title!, bold: true, indent: 12));
          out.add(text(b.text, indent: 12));
        case LegalList():
          for (var i = 0; i < b.items.length; i++) {
            out.add(text('${b.ordered ? '${i + 1}.' : '*'} ${b.items[i]}', indent: 12));
          }
        case LegalDefs():
          for (final (term, meaning) in b.entries) {
            out.add(text('$term: $meaning', indent: 12));
          }
        case LegalExample():
          out.add(text(b.title, bold: true, indent: 12));
          for (final (label, value) in b.rows) {
            out.add(text('$label: $value', indent: 12));
          }
      }
    }
  }
  return out;
}

pw.Widget _footer(pw.Context c, String left) => pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Text(pdfText(left), style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
        pw.Text('Page ${c.pageNumber} of ${c.pagesCount}',
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
      ],
    );

/// One legal document as a PDF.
Future<Uint8List> legalDocumentPdf(LegalDocument doc) {
  final pdf = pw.Document();
  pdf.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(48),
    footer: (c) => _footer(c, '${AppConfig.legalEntity} · ${doc.title} · version ${doc.version}'),
    build: (_) => [
      pw.Text(pdfText('${AppConfig.legalEntity} (${AppConfig.rcNumber})'), style: const pw.TextStyle(fontSize: 9)),
      pw.SizedBox(height: 8),
      ..._document(doc),
    ],
  ));
  return pdf.save();
}

/// What the customer signed: the full text of each document at the version
/// signed, then the signature page. The same file for customer and team.
Future<Uint8List> signedAgreementsPdf({
  required List<LegalDocument> documents,
  required String customerName,
  String customerRef = '',
  required String typedName,
  required DateTime signedAt,
  String device = '',
  Uint8List? signaturePng,
}) {
  final pdf = pw.Document();
  final footer = '${AppConfig.legalEntity} · $customerName';
  pw.Widget line(String t, {double size = 10, bool bold = false}) => pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 4),
        child: pw.Text(pdfText(t),
            style: pw.TextStyle(fontSize: size, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
      );

  pdf.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(48),
    footer: (c) => _footer(c, footer),
    build: (_) => [
      line('${AppConfig.legalEntity} (${AppConfig.rcNumber})', size: 9),
      line('Signed agreements', size: 18, bold: true),
      line('Customer: $customerName${customerRef.isNotEmpty ? ' ($customerRef)' : ''}'),
      line('Signed: ${_day(signedAt)}'),
      line('Documents: ${documents.map((d) => '${d.title}, version ${d.version}').join('; ')}'),
    ],
  ));
  for (final doc in documents) {
    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(48),
      footer: (c) => _footer(c, footer),
      build: (_) => _document(doc),
    ));
  }
  pdf.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(48),
    footer: (c) => _footer(c, footer),
    build: (_) => [
      line('Signature', size: 16, bold: true),
      line('I, $typedName, have read and accept the documents above.', size: 11),
      pw.SizedBox(height: 8),
      if (signaturePng != null)
        pw.Container(
          width: 260,
          padding: const pw.EdgeInsets.all(6),
          decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey400)),
          child: pw.Image(pw.MemoryImage(signaturePng)),
        ),
      pw.SizedBox(height: 12),
      line('Typed name: $typedName'),
      line('Signed: ${_day(signedAt)}'),
      if (device.isNotEmpty) line('Device: $device'),
      pw.SizedBox(height: 10),
      line('An electronic signature under section 93 of the Evidence Act 2011.', size: 8),
    ],
  ));
  return pdf.save();
}

/// Saves a PDF to the phone and opens it with whatever reads PDFs there.
Future<void> savePdfAndOpen(BuildContext context, Uint8List bytes, String filename) =>
    saveFileAndOpen(context, bytes, filename, mime: 'application/pdf', kind: 'PDF');

/// Saves a file to the phone and opens it with whatever reads that type there.
Future<void> saveFileAndOpen(
  BuildContext context,
  Uint8List bytes,
  String filename, {
  required String mime,
  required String kind,
}) async {
  final dir = await getApplicationDocumentsDirectory();
  final file = File('${dir.path}/$filename');
  await file.writeAsBytes(bytes, flush: true);
  final result = await OpenFilex.open(file.path, type: mime);
  if (result.type != ResultType.done && context.mounted) {
    showToast(
      context,
      result.type == ResultType.noAppToOpen
          ? 'Saved to ${file.path}. No app on this phone opens $kind files.'
          : 'The $kind was saved but could not be opened.',
      error: true,
    );
  }
}
