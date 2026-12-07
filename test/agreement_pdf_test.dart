import 'package:flutter_test/flutter_test.dart';
import 'package:kudi9ja/data/legal/agreement_pdf.dart';
import 'package:kudi9ja/data/legal/legal_documents.dart';
import 'package:kudi9ja/data/models/models.dart';

void main() {
  test('a legal document builds as a PDF', () async {
    final bytes = await legalDocumentPdf(allLegalDocuments().first);
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });

  test('a signed copy builds with every document and the signature page', () async {
    final bytes = await signedAgreementsPdf(
      documents: allLegalDocuments(),
      customerName: 'Ada Customer',
      customerRef: 'K9-TEST01',
      typedName: 'Ada Customer',
      signedAt: DateTime(2026, 12, 7, 10),
      device: 'Kudi9ja mobile',
    );
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    expect(bytes.length, greaterThan(2000));
  });

  test('the whole due day is on time; overdue from midnight Lagos after it', () {
    // Due 7 Dec, 00:00 Lagos (6 Dec 23:00 UTC).
    final due = DateTime.utc(2026, 12, 6, 23);
    expect(isOverdue(due, DateTime.utc(2026, 12, 7, 22, 59)), isFalse);
    expect(isOverdue(due, DateTime.utc(2026, 12, 7, 23)), isTrue);
  });
}
