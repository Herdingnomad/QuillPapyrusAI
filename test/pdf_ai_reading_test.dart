import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/services/pdf_service.dart';
import 'package:quill_papyrus_ai/services/workspace_tool_executor.dart';

void main() {
  group('PdfService text extraction', () {
    test('extracts text from a generated printable PDF document', () async {
      final pdfBytes = await PdfService.instance.generatePrintableDocument(
        title: 'Pasture Rotation Plan',
        content: '# Spring Paddocks\n\nMove the herd to North Meadow after rainfall.',
        author: 'Farm Log',
      );

      final extracted = PdfService.instance.extractTextFromPdf(pdfBytes);
      expect(extracted, contains('Pasture Rotation Plan'));
      expect(extracted, contains('Spring Paddocks'));
      expect(extracted, contains('North Meadow'));
    });

    test('decodes ToUnicode CMap hex-encoded font streams and octal escapes', () {
      const cmapStream = '''
/CIDInit /ProcSet findresource begin
beginbfchar
<0001> <0048>
<0002> <0065>
<0003> <006C>
<0004> <006F>
endbfchar
beginbfrange
<0010> <0014> <0041>
endbfrange
end
''';
      const contentStream = '''
BT
<00010002000300030004> Tj
T*
[<0010> -200 <00110012>] TJ
T*
(Note\\040\\(OK\\)) Tj
ET
''';
      final rawPdf = Uint8List.fromList(latin1.encode(
        '%PDF-1.7\n'
        '1 0 obj\n<< /Length ${cmapStream.length} >>\nstream\n$cmapStream\nendstream\nendobj\n'
        '2 0 obj\n<< /Length ${contentStream.length} >>\nstream\n$contentStream\nendstream\nendobj\n'
        '%%EOF',
      ));

      final extracted = PdfService.instance.extractTextFromPdf(rawPdf);
      expect(extracted, contains('Hello'));
      expect(extracted, contains('A BC'));
      expect(extracted, contains('Note (OK)'));
    });
  });

  group('WorkspaceToolExecutor PDF support', () {
    test('list_files discovers PDFs and read_file extracts their text', () async {
      final tempDir = await Directory.systemTemp.createTemp('quill_pdf_tool_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final pdfBytes = await PdfService.instance.generatePrintableDocument(
        title: 'Soil Report',
        content: 'Nitrogen levels are optimal across Paddock 4.',
      );
      final pdfFile = File(p.join(tempDir.path, 'Soil_Report.pdf'));
      await pdfFile.writeAsBytes(pdfBytes);
      await File(p.join(tempDir.path, 'notes.md')).writeAsString('# Field Notes');

      final executor = WorkspaceToolExecutor();

      final listRes = await executor.execute(
        call: const ParsedToolCall(
          name: 'list_files',
          arguments: {},
          rawMatch: '',
        ),
        workspaceRoot: tempDir.path,
      );
      expect(listRes.result, contains('Soil_Report.pdf'));
      expect(listRes.result, contains('notes.md'));

      final readRes = await executor.execute(
        call: const ParsedToolCall(
          name: 'read_file',
          arguments: {'path': 'Soil_Report.pdf'},
          rawMatch: '',
        ),
        workspaceRoot: tempDir.path,
      );
      expect(readRes.result, contains('PDF text'));
      expect(readRes.result, contains('Soil Report'));
      expect(readRes.result, contains('Paddock 4'));
    });
  });
}
