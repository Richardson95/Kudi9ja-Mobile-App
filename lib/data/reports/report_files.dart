import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../legal/agreement_pdf.dart' show pdfText;
import '../models/lending_admin.dart';

/// Turns a report from the server into an Excel workbook or a PDF, the same
/// files the website gives.

String reportFileStem(ExportReport r) =>
    'kudi9ja-${r.title.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-')}-${DateFormat('yyyy-MM-dd').format(DateTime.now())}';

double? _asNumber(Object? v) {
  if (v == null || v == '') return null;
  if (v is num) return v.toDouble();
  return double.tryParse('$v');
}

DateTime? _asDate(Object? v) => v == null || v == '' ? null : DateTime.tryParse('$v')?.toLocal();

final _dateFormat = DateFormat('dd MMM yyyy, hh:mm a');
final _moneyFormat = NumberFormat('#,##0.00', 'en_US');

String _dateText(Object? v) {
  if (v == null || v == '') return '';
  final d = _asDate(v);
  return d == null ? '$v' : _dateFormat.format(d);
}

String _moneyText(Object? v) {
  final n = _asNumber(v);
  return n == null ? '' : _moneyFormat.format(n);
}

/// Sums of the money columns, for the last row.
List<double?> _totals(ExportReport r) => [
      for (var i = 0; i < r.columns.length; i++)
        r.columns[i].type == ExportColumnType.money
            ? r.rows.fold<double>(0, (sum, row) => sum + (_asNumber(i < row.length ? row[i] : null) ?? 0))
            : null,
    ];

String _generatedLine(ExportReport r) =>
    '${r.period} · Generated ${_dateFormat.format(r.generatedAt.toLocal())} by ${r.generatedBy} · ${r.rows.length} row${r.rows.length == 1 ? '' : 's'}';

Object? _cell(List<Object?> row, int i) => i < row.length ? row[i] : null;

// ── Excel ───────────────────────────────────────────────────────────────

Uint8List reportExcel(ExportReport r) {
  final book = Excel.createExcel();
  final sheetName = r.title.replaceAll(RegExp(r'[\\/?*\[\]:]'), ' ');
  final name = sheetName.length > 31 ? sheetName.substring(0, 31) : sheetName;
  book.rename(book.getDefaultSheet()!, name);
  final sheet = book[name];

  final money = CellStyle(numberFormat: NumFormat.standard_4);
  final moneyBold = CellStyle(numberFormat: NumFormat.standard_4, bold: true);
  final dateStyle = CellStyle(numberFormat: NumFormat.custom(formatCode: 'dd mmm yyyy hh:mm'));
  final head = CellStyle(bold: true, backgroundColorHex: ExcelColor.fromHexString('FFF2C46D'));

  void put(int col, int row, CellValue? v, [CellStyle? style]) =>
      sheet.updateCell(CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row), v, cellStyle: style);

  put(0, 0, TextCellValue('Kudi9ja, ${r.title}'), CellStyle(bold: true, fontSize: 14));
  put(0, 1, TextCellValue(_generatedLine(r)));
  put(0, 2, TextCellValue(r.company));
  for (var i = 0; i < r.columns.length; i++) {
    put(i, 4, TextCellValue(r.columns[i].label), head);
  }

  var rowIndex = 5;
  for (final row in r.rows) {
    for (var i = 0; i < r.columns.length; i++) {
      final v = _cell(row, i);
      if (v == null || v == '') continue;
      switch (r.columns[i].type) {
        case ExportColumnType.money:
          final n = _asNumber(v);
          put(i, rowIndex, n == null ? TextCellValue('$v') : DoubleCellValue(n), money);
        case ExportColumnType.number:
          final n = _asNumber(v);
          put(i, rowIndex, n == null ? TextCellValue('$v') : DoubleCellValue(n));
        case ExportColumnType.date:
          final d = _asDate(v);
          put(
            i,
            rowIndex,
            d == null
                ? TextCellValue('$v')
                : DateTimeCellValue(year: d.year, month: d.month, day: d.day, hour: d.hour, minute: d.minute),
            d == null ? null : dateStyle,
          );
        case ExportColumnType.text:
          put(i, rowIndex, TextCellValue('$v'));
      }
    }
    rowIndex++;
  }

  final sums = _totals(r);
  if (sums.any((s) => s != null)) {
    put(0, rowIndex, TextCellValue('Total'), CellStyle(bold: true));
    for (var i = 1; i < sums.length; i++) {
      if (sums[i] != null) put(i, rowIndex, DoubleCellValue(sums[i]!), moneyBold);
    }
  }

  // Wide enough for the heading or the longest value, within reason.
  for (var i = 0; i < r.columns.length; i++) {
    final c = r.columns[i];
    var longest = c.label.length;
    for (final row in r.rows) {
      final v = _cell(row, i);
      final text = switch (c.type) {
        ExportColumnType.date => _dateText(v),
        ExportColumnType.money => _moneyText(v),
        _ => '${v ?? ''}',
      };
      if (text.length > longest) longest = text.length;
    }
    sheet.setColumnWidth(i, (longest + 2).clamp(10, 48).toDouble());
  }

  return Uint8List.fromList(book.encode()!);
}

// ── PDF ─────────────────────────────────────────────────────────────────

Future<Uint8List> reportPdf(ExportReport r) {
  final wide = r.columns.length > 12;
  final size = wide ? 7.0 : 8.0;
  final gold = PdfColor.fromInt(0xFFE8A33D);
  final foot = PdfColor.fromInt(0xFFF5ECDC);
  final stripe = PdfColor.fromInt(0xFFF8F6F2);

  String format(ExportColumn c, Object? v) => switch (c.type) {
        ExportColumnType.money => _moneyText(v),
        ExportColumnType.date => _dateText(v),
        ExportColumnType.number => '${v ?? ''}',
        ExportColumnType.text => pdfText('${v ?? ''}'),
      };

  bool rightAligned(int i) =>
      r.columns[i].type == ExportColumnType.money || r.columns[i].type == ExportColumnType.number;

  pw.Widget cell(String text, int i, {bool bold = false}) => pw.Padding(
        padding: const pw.EdgeInsets.all(3),
        child: pw.Text(
          text,
          textAlign: rightAligned(i) ? pw.TextAlign.right : pw.TextAlign.left,
          style: pw.TextStyle(fontSize: size, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal),
        ),
      );

  final sums = _totals(r);
  final hasTotals = sums.any((s) => s != null);

  final table = pw.Table(
    defaultVerticalAlignment: pw.TableCellVerticalAlignment.top,
    border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.4),
    children: [
      pw.TableRow(
        repeat: true,
        decoration: pw.BoxDecoration(color: gold),
        children: [
          for (var i = 0; i < r.columns.length; i++)
            cell(
              pdfText(r.columns[i].type == ExportColumnType.money ? '${r.columns[i].label} (NGN)' : r.columns[i].label),
              i,
              bold: true,
            ),
        ],
      ),
      for (var n = 0; n < r.rows.length; n++)
        pw.TableRow(
          decoration: n.isOdd ? pw.BoxDecoration(color: stripe) : null,
          children: [for (var i = 0; i < r.columns.length; i++) cell(format(r.columns[i], _cell(r.rows[n], i)), i)],
        ),
      if (hasTotals)
        pw.TableRow(
          decoration: pw.BoxDecoration(color: foot),
          children: [
            for (var i = 0; i < r.columns.length; i++)
              cell(i == 0 ? 'Total' : (sums[i] == null ? '' : _moneyText(sums[i])), i, bold: true),
          ],
        ),
    ],
  );

  final doc = pw.Document();
  doc.addPage(pw.MultiPage(
    pageFormat: (wide ? PdfPageFormat.a3 : PdfPageFormat.a4).landscape,
    margin: const pw.EdgeInsets.fromLTRB(32, 28, 32, 36),
    header: (c) => c.pageNumber == 1
        ? pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(pdfText('Kudi9ja - ${r.title}'),
                  style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
              pw.SizedBox(height: 4),
              pw.Text(pdfText(_generatedLine(r)), style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
              pw.SizedBox(height: 10),
            ],
          )
        : pw.SizedBox(),
    footer: (c) => pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Text(pdfText("${r.company} · Confidential: contains customers' personal data"),
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
        pw.Text('Page ${c.pageNumber}', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
      ],
    ),
    build: (_) => [table],
  ));
  return doc.save();
}
