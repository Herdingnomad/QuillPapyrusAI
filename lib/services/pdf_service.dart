import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img_lib;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

/// Service providing on-device PDF utilities:
/// 1. Digital text extraction from PDF streams
/// 2. High-resolution rasterization of PDF pages to JPG images
/// 3. Native print spooler integration and document formatting
class PdfService {
  PdfService._();
  static final PdfService instance = PdfService._();

  /// Extracts readable text strings from a PDF document's uncompressed or FlateDecode streams,
  /// including ToUnicode CMap hex-encoded fonts, UTF-16BE strings, and parenthesized text operators.
  String extractTextFromPdf(Uint8List pdfBytes) {
    try {
      final decodedStreams = _extractAllStreams(pdfBytes);
      if (decodedStreams.isEmpty) return '';

      // Pass 1: Collect ToUnicode CMap glyph-to-Unicode mappings across all font streams.
      final cmap = <String, String>{};
      for (final streamBytes in decodedStreams) {
        final str = latin1.decode(streamBytes, allowInvalid: true);
        if (str.contains('beginbfchar') || str.contains('beginbfrange')) {
          _parseToUnicodeCMap(str, cmap);
        }
      }

      // Pass 2: Extract text operators from content streams.
      final buffer = StringBuffer();
      for (final streamBytes in decodedStreams) {
        final streamStr = latin1.decode(streamBytes, allowInvalid: true);
        if (streamStr.contains('beginbfchar') || streamStr.contains('beginbfrange')) {
          continue; // Skip CMap definition streams
        }
        final streamText = _extractTextTokensFromStream(streamStr, cmap);
        if (streamText.isNotEmpty) {
          buffer.writeln(streamText);
        }
      }

      final extracted = buffer.toString().trim();
      return _cleanExtractedText(extracted);
    } catch (e) {
      debugPrint('PdfService.extractTextFromPdf error: $e');
      return '';
    }
  }

  /// Extracts text from a PDF file on disk, optionally truncating to [maxChars].
  Future<String> extractTextFromPdfFile(String filePath, {int maxChars = 16000}) async {
    try {
      final file = File(filePath);
      if (!await file.exists()) return '';
      final bytes = await file.readAsBytes();
      final text = extractTextFromPdf(bytes);
      if (maxChars > 0 && text.length > maxChars) {
        return '${text.substring(0, maxChars)}\n...[truncated to fit context window]';
      }
      return text;
    } catch (e) {
      debugPrint('PdfService.extractTextFromPdfFile error: $e');
      return '';
    }
  }

  /// Prepares a PDF file for AI analysis:
  /// 1. Extracts selectable digital text.
  /// 2. If the PDF has no meaningful selectable text (e.g. scanned/image PDF),
  ///    rasterizes up to [maxVisionPages] pages into temporary JPG files for vision analysis.
  Future<({String text, List<String> fallbackImagePaths, bool usedVisionFallback})> preparePdfForAi(
    String filePath, {
    int maxChars = 14000,
    int maxVisionPages = 3,
  }) async {
    try {
      final file = File(filePath);
      if (!await file.exists()) {
        return (text: '', fallbackImagePaths: const <String>[], usedVisionFallback: false);
      }

      final pdfBytes = await file.readAsBytes();
      var text = extractTextFromPdf(pdfBytes);

      if (_isReadableDigitalText(text)) {
        if (maxChars > 0 && text.length > maxChars) {
          text = '${text.substring(0, maxChars)}\n...[truncated to fit context window]';
        }
        return (text: text, fallbackImagePaths: const <String>[], usedVisionFallback: false);
      }
      // Discard unreadable binary/garbage fragments before vision fallback
      text = '';

      // Fallback for scanned or image-based PDFs: rasterize pages to temp JPGs for vision model
      final jpgPages = await rasterizePdfPages(
        pdfBytes: pdfBytes,
        maxPages: maxVisionPages,
        dpi: 150.0,
      );
      if (jpgPages.isEmpty) {
        return (text: text, fallbackImagePaths: const <String>[], usedVisionFallback: false);
      }

      final tempDir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}quill_pdf_vision');
      if (!await tempDir.exists()) {
        await tempDir.create(recursive: true);
      } else {
        // Prune stale rasterized temp images older than 2 hours to prevent unbounded disk growth
        try {
          final cutoff = DateTime.now().subtract(const Duration(hours: 2));
          await for (final entity in tempDir.list(followLinks: false)) {
            if (entity is File) {
              final stat = await entity.stat();
              if (stat.modified.isBefore(cutoff)) {
                await entity.delete();
              }
            }
          }
        } catch (_) {}
      }
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final savedPaths = <String>[];
      for (int i = 0; i < jpgPages.length; i++) {
        final outFile = File('${tempDir.path}${Platform.pathSeparator}pdf_${stamp}_p${i + 1}.jpg');
        await outFile.writeAsBytes(jpgPages[i]);
        savedPaths.add(outFile.path);
      }

      return (text: text, fallbackImagePaths: savedPaths, usedVisionFallback: true);
    } catch (e) {
      debugPrint('PdfService.preparePdfForAi error: $e');
      return (text: '', fallbackImagePaths: const <String>[], usedVisionFallback: false);
    }
  }

  List<List<int>> _extractAllStreams(Uint8List pdfBytes) {
    final streams = <List<int>>[];
    final length = pdfBytes.length;
    int offset = 0;

    while (offset < length) {
      final streamIdx = _indexOfBytes(pdfBytes, [115, 116, 114, 101, 97, 109], offset);
      if (streamIdx == -1) break;

      // Ensure 'stream' is not part of 'endstream'
      if (streamIdx >= 3 &&
          pdfBytes[streamIdx - 3] == 101 &&
          pdfBytes[streamIdx - 2] == 110 &&
          pdfBytes[streamIdx - 1] == 100) {
        offset = streamIdx + 6;
        continue;
      }

      int streamStart = streamIdx + 6;
      if (streamStart < length && pdfBytes[streamStart] == 13) streamStart++; // \r
      if (streamStart < length && pdfBytes[streamStart] == 10) streamStart++; // \n

      final endIdx = _indexOfBytes(pdfBytes, [101, 110, 100, 115, 116, 114, 101, 97, 109], streamStart);
      if (endIdx == -1) break;

      int trimmedEnd = endIdx;
      while (trimmedEnd > streamStart &&
          (pdfBytes[trimmedEnd - 1] == 10 || pdfBytes[trimmedEnd - 1] == 13)) {
        trimmedEnd--;
      }

      final rawStreamBytes = pdfBytes.sublist(streamStart, trimmedEnd);
      if (rawStreamBytes.isNotEmpty) {
        // Skip embedded image streams (JPEG/PNG/DCTDecode/JPXDecode/JBIG2Decode)
        // so scanned camera PDFs never produce random binary gibberish.
        final dictStart = (streamIdx - 320).clamp(0, streamIdx);
        final dictHeader = latin1.decode(pdfBytes.sublist(dictStart, streamIdx), allowInvalid: true);
        final isImageStream = dictHeader.contains('/Subtype /Image') ||
            dictHeader.contains('/Subtype/Image') ||
            dictHeader.contains('/DCTDecode') ||
            dictHeader.contains('/JPXDecode') ||
            dictHeader.contains('/JBIG2Decode') ||
            (rawStreamBytes.length >= 3 &&
                rawStreamBytes[0] == 0xFF &&
                rawStreamBytes[1] == 0xD8 &&
                rawStreamBytes[2] == 0xFF) ||
            (rawStreamBytes.length >= 4 &&
                rawStreamBytes[0] == 0x89 &&
                rawStreamBytes[1] == 0x50 &&
                rawStreamBytes[2] == 0x4E &&
                rawStreamBytes[3] == 0x47);
        if (isImageStream) {
          offset = endIdx + 9;
          continue;
        }

        List<int>? decompressed;
        try {
          decompressed = zlib.decode(rawStreamBytes);
        } catch (_) {
          try {
            decompressed = ZLibDecoder(raw: true).convert(rawStreamBytes);
          } catch (_) {
            decompressed = rawStreamBytes;
          }
        }
        if (decompressed.isNotEmpty) {
          streams.add(decompressed);
        }
      }

      offset = endIdx + 9;
    }

    return streams;
  }

  /// Returns true only when [text] looks like real selectable digital text
  /// rather than accidental binary/JPEG noise from a scanned PDF.
  static bool _isReadableDigitalText(String text) {
    final compact = text.replaceAll(RegExp(r'\s+'), '');
    if (compact.length < 40) return false;
    int cleanChars = 0;
    for (final unit in compact.codeUnits) {
      if ((unit >= 0x20 && unit <= 0x7E) || unit >= 0xA0) {
        cleanChars++;
      }
    }
    if (cleanChars / compact.length < 0.80) return false;
    final words = RegExp(r'[\p{L}\p{N}]{2,}', unicode: true).allMatches(text).length;
    return words >= 5;
  }

  /// Parses PDF `ToUnicode` CMap `beginbfchar` and `beginbfrange` sections into [cmap].
  void _parseToUnicodeCMap(String cmapStr, Map<String, String> cmap) {
    // 1. beginbfchar: <srcCode> <dstUnicode>
    final bfCharBlocks = RegExp(r'beginbfchar([\s\S]*?)endbfchar').allMatches(cmapStr);
    for (final block in bfCharBlocks) {
      final body = block.group(1) ?? '';
      final pairs = RegExp(r'<([0-9a-fA-F]+)>\s*<([0-9a-fA-F]+)>').allMatches(body);
      for (final pair in pairs) {
        final src = pair.group(1)!.toUpperCase();
        final dst = _decodeHexToUnicode(pair.group(2)!);
        if (dst.isNotEmpty) {
          cmap[src] = dst;
        }
      }
    }

    // 2. beginbfrange: <startCode> <endCode> <dstStart> OR <startCode> <endCode> [<dst1> <dst2> ...]
    final bfRangeBlocks = RegExp(r'beginbfrange([\s\S]*?)endbfrange').allMatches(cmapStr);
    for (final block in bfRangeBlocks) {
      final body = block.group(1) ?? '';
      // Simple range: <start> <end> <dstStart>
      final simpleRanges = RegExp(r'<([0-9a-fA-F]+)>\s*<([0-9a-fA-F]+)>\s*<([0-9a-fA-F]+)>').allMatches(body);
      for (final match in simpleRanges) {
        final startHex = match.group(1)!;
        final endHex = match.group(2)!;
        final dstHex = match.group(3)!;
        final startCode = int.tryParse(startHex, radix: 16);
        final endCode = int.tryParse(endHex, radix: 16);
        final dstBase = int.tryParse(dstHex, radix: 16);
        if (startCode == null || endCode == null || dstBase == null) continue;
        final count = (endCode - startCode).clamp(0, 512);
        final padLen = startHex.length;
        for (int i = 0; i <= count; i++) {
          final key = (startCode + i).toRadixString(16).toUpperCase().padLeft(padLen, '0');
          final codePoint = dstBase + i;
          if (codePoint >= 0x20 && codePoint <= 0x10FFFF) {
            cmap[key] = String.fromCharCode(codePoint);
          }
        }
      }

      // Array range: <start> <end> [<dst1> <dst2> ...]
      final arrayRanges = RegExp(r'<([0-9a-fA-F]+)>\s*<([0-9a-fA-F]+)>\s*\[([\s\S]*?)\]').allMatches(body);
      for (final match in arrayRanges) {
        final startHex = match.group(1)!;
        final startCode = int.tryParse(startHex, radix: 16);
        if (startCode == null) continue;
        final padLen = startHex.length;
        final items = RegExp(r'<([0-9a-fA-F]+)>').allMatches(match.group(3) ?? '').toList();
        for (int i = 0; i < items.length && i < 512; i++) {
          final key = (startCode + i).toRadixString(16).toUpperCase().padLeft(padLen, '0');
          final dst = _decodeHexToUnicode(items[i].group(1)!);
          if (dst.isNotEmpty) {
            cmap[key] = dst;
          }
        }
      }
    }
  }

  String _decodeHexToUnicode(String hex) {
    final clean = hex.replaceAll(RegExp(r'\s+'), '');
    if (clean.length < 2) return '';
    if (clean.length % 4 == 0) {
      final units = <int>[];
      for (int i = 0; i < clean.length; i += 4) {
        final val = int.tryParse(clean.substring(i, i + 4), radix: 16);
        if (val != null && val != 0) units.add(val);
      }
      return String.fromCharCodes(units);
    }
    final bytes = <int>[];
    for (int i = 0; i + 1 < clean.length; i += 2) {
      final val = int.tryParse(clean.substring(i, i + 2), radix: 16);
      if (val != null && val != 0) bytes.add(val);
    }
    return latin1.decode(bytes, allowInvalid: true);
  }

  /// Parses text from PDF graphics stream operators (Tj, TJ, ', ") for both literal and hex strings.
  String _extractTextTokensFromStream(String streamStr, Map<String, String> cmap) {
    try {
      final textBuffer = StringBuffer();
      double curY = 0.0;
      double? lastEmittedY;

      // Match BT, literal (...) Tj/', hex <...> Tj/', array [...] TJ, T*, Tm, or tx ty Td/TD in document order
      final tokenRegex = RegExp(
        r'\b(BT)\b|(\((?:\\.|[^\\()])*\))\s*(?:Tj|\x27|\x22)|(<[0-9a-fA-F\s]+>)\s*(?:Tj|\x27|\x22)|\[([\s\S]*?)\]\s*TJ|\b(T\*)\b|(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)\s+(?:TD|Td)\b|-?\d+(?:\.\d+)?\s+-?\d+(?:\.\d+)?\s+-?\d+(?:\.\d+)?\s+-?\d+(?:\.\d+)?\s+-?\d+(?:\.\d+)?\s+(-?\d+(?:\.\d+)?)\s+Tm\b',
      );

      void emitText(String text) {
        if (text.isEmpty) return;
        if (lastEmittedY != null && (curY - lastEmittedY!).abs() > 2.0) {
          if (textBuffer.isNotEmpty) textBuffer.writeln();
        }
        textBuffer.write('$text ');
        lastEmittedY = curY;
      }

      for (final match in tokenRegex.allMatches(streamStr)) {
        final btOp = match.group(1);
        final literalToken = match.group(2);
        final hexToken = match.group(3);
        final arrayInner = match.group(4);
        final tStarOp = match.group(5);
        final tdY = match.group(7);
        final tmY = match.group(8);

        if (btOp != null) {
          curY = 0.0;
        } else if (literalToken != null) {
          final inner = literalToken.substring(1, literalToken.length - 1);
          emitText(_unescapePdfString(inner));
        } else if (hexToken != null) {
          final hex = hexToken.substring(1, hexToken.length - 1);
          emitText(_decodePdfHexString(hex, cmap));
        } else if (arrayInner != null) {
          final itemRegex = RegExp(r'\(((?:\\.|[^\\()])*)\)|<([0-9a-fA-F\s]+)>|(-?\d+(?:\.\d+)?)');
          final pieceBuf = StringBuffer();
          for (final item in itemRegex.allMatches(arrayInner)) {
            final lit = item.group(1);
            final hex = item.group(2);
            final numStr = item.group(3);
            if (lit != null) {
              pieceBuf.write(_unescapePdfString(lit));
            } else if (hex != null) {
              pieceBuf.write(_decodePdfHexString(hex, cmap));
            } else if (numStr != null) {
              // Negative kerning adjustments <= -150 typically represent word spaces
              final kern = double.tryParse(numStr);
              if (kern != null && kern <= -150) {
                pieceBuf.write(' ');
              }
            }
          }
          final piece = pieceBuf.toString();
          if (piece.trim().isNotEmpty) {
            emitText(piece);
          }
        } else if (tStarOp != null) {
          if (textBuffer.isNotEmpty) {
            textBuffer.writeln();
          }
          lastEmittedY = null;
        } else if (tdY != null) {
          curY += double.tryParse(tdY) ?? 0.0;
        } else if (tmY != null) {
          curY = double.tryParse(tmY) ?? curY;
        }
      }

      return textBuffer.toString().trim();
    } catch (_) {
      return '';
    }
  }

  String _decodePdfHexString(String rawHex, Map<String, String> cmap) {
    final hex = rawHex.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    if (hex.length < 2) return '';

    // UTF-16BE BOM
    if (hex.startsWith('FEFF') && hex.length >= 8) {
      return _decodeHexToUnicode(hex.substring(4));
    }

    // Try ToUnicode CMap lookup (4-hex-digit 2-byte codes first, then 2-hex-digit codes)
    if (cmap.isNotEmpty) {
      if (hex.length % 4 == 0) {
        final buf = StringBuffer();
        int hits = 0;
        for (int i = 0; i < hex.length; i += 4) {
          final code = hex.substring(i, i + 4);
          final mapped = cmap[code];
          if (mapped != null) {
            buf.write(mapped);
            hits++;
          }
        }
        if (hits > 0) return buf.toString();
      }
      if (hex.length % 2 == 0) {
        final buf = StringBuffer();
        int hits = 0;
        for (int i = 0; i < hex.length; i += 2) {
          final code = hex.substring(i, i + 2);
          final mapped = cmap[code];
          if (mapped != null) {
            buf.write(mapped);
            hits++;
          }
        }
        if (hits > 0) return buf.toString();
      }
    }

    // Fallback: printable ASCII / Latin-1 bytes
    final bytes = <int>[];
    for (int i = 0; i + 1 < hex.length; i += 2) {
      final val = int.tryParse(hex.substring(i, i + 2), radix: 16);
      if (val != null && (val >= 0x20 && val <= 0x7E || val == 0x0A || val == 0x09)) {
        bytes.add(val);
      }
    }
    return bytes.isEmpty ? '' : latin1.decode(bytes, allowInvalid: true);
  }

  String _unescapePdfString(String str) {
    // Single-pass escape decoder so \\n becomes literal \n instead of \<newline>
    return str.replaceAllMapped(RegExp(r'\\(\r\n|\n|[0-7]{1,3}|.)'), (m) {
      final token = m.group(1)!;
      if (token == '\r\n' || token == '\n') return '';
      switch (token) {
        case 'n':
          return '\n';
        case 'r':
          return '\r';
        case 't':
          return '\t';
        case 'b':
          return '\b';
        case 'f':
          return '\f';
        case '(':
          return '(';
        case ')':
          return ')';
        case r'\':
          return r'\';
        default:
          final code = int.tryParse(token, radix: 8);
          if (code != null && code >= 0x09 && code <= 0xFF) {
            return String.fromCharCode(code);
          }
          return token;
      }
    });
  }

  String _cleanExtractedText(String text) {
    if (text.isEmpty) return '';
    // Normalize excessive multiple spaces and empty lines
    var cleaned = text.replaceAll(RegExp(r'[ \t]+'), ' ');
    cleaned = cleaned.replaceAll(RegExp(r' *\n *'), '\n');
    cleaned = cleaned.replaceAll(RegExp(r'\n{3,}'), '\n\n');
    return cleaned.trim();
  }

  int _indexOfBytes(Uint8List data, List<int> pattern, int start) {
    if (pattern.isEmpty || start + pattern.length > data.length) return -1;
    for (int i = start; i <= data.length - pattern.length; i++) {
      bool found = true;
      for (int j = 0; j < pattern.length; j++) {
        if (data[i + j] != pattern[j]) {
          found = false;
          break;
        }
      }
      if (found) return i;
    }
    return -1;
  }

  /// Rasterizes PDF document pages into high-resolution JPG images.
  /// Returns a list of JPG byte buffers, one for each rendered page.
  Future<List<Uint8List>> rasterizePdfPages({
    required Uint8List pdfBytes,
    int maxPages = 4,
    double dpi = 150.0,
  }) async {
    final jpgList = <Uint8List>[];

    try {
      int pageCount = 0;
      await for (final rasterPage in Printing.raster(pdfBytes, dpi: dpi)) {
        if (pageCount >= maxPages) break;

        final pngBytes = await rasterPage.toPng();
        final decodedImage = img_lib.decodeImage(pngBytes);
        if (decodedImage != null) {
          final jpgBytes = Uint8List.fromList(
            img_lib.encodeJpg(decodedImage, quality: 90),
          );
          jpgList.add(jpgBytes);
        }
        pageCount++;
      }
    } catch (e) {
      debugPrint('PdfService.rasterizePdfPages error: $e');
    }

    return jpgList;
  }

  /// Builds a publication-standard PDF document from clean markdown or plain text
  Future<Uint8List> generatePrintableDocument({
    required String title,
    required String content,
    String? author,
    String? subtitle,
    PdfPageFormat pageFormat = PdfPageFormat.letter,
  }) async {
    final doc = pw.Document();

    // Standard manuscript styles (Courier/Serif, 1-inch margins, running headers)
    final titleStyle = pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold);
    final subtitleStyle = pw.TextStyle(fontSize: 14, fontStyle: pw.FontStyle.italic);
    final heading1Style = pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold);
    final heading2Style = pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold);
    final bodyStyle = const pw.TextStyle(fontSize: 11, lineSpacing: 4);

    final lines = content.split('\n');
    final contentWidgets = <pw.Widget>[];

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trim();

      if (trimmed.isEmpty) {
        contentWidgets.add(pw.SizedBox(height: 8));
      } else if (trimmed.startsWith('# ')) {
        contentWidgets.add(pw.SizedBox(height: 14));
        contentWidgets.add(pw.Text(trimmed.substring(2).trim(), style: heading1Style));
        contentWidgets.add(pw.SizedBox(height: 6));
      } else if (trimmed.startsWith('## ')) {
        contentWidgets.add(pw.SizedBox(height: 10));
        contentWidgets.add(pw.Text(trimmed.substring(3).trim(), style: heading2Style));
        contentWidgets.add(pw.SizedBox(height: 4));
      } else if (trimmed.startsWith('### ')) {
        contentWidgets.add(pw.SizedBox(height: 8));
        contentWidgets.add(pw.Text(trimmed.substring(4).trim(), style: heading2Style));
        contentWidgets.add(pw.SizedBox(height: 4));
      } else if (trimmed == '* * *' || trimmed == '***' || trimmed == '---' || trimmed == '#') {
        contentWidgets.add(pw.SizedBox(height: 10));
        contentWidgets.add(
          pw.Center(
            child: pw.Text('*  *  *', style: pw.TextStyle(letterSpacing: 4, fontStyle: pw.FontStyle.italic)),
          ),
        );
        contentWidgets.add(pw.SizedBox(height: 10));
      } else {
        // Standard paragraph
        contentWidgets.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 6.0),
            child: pw.Text(trimmed, style: bodyStyle),
          ),
        );
      }
    }

    doc.addPage(
      pw.MultiPage(
        maxPages: 1000,
        pageFormat: pageFormat,
        margin: const pw.EdgeInsets.all(72), // 1-inch standard print margin
        header: (pw.Context context) {
          if (context.pageNumber == 1) return pw.Container();
          return pw.Container(
            alignment: pw.Alignment.centerRight,
            margin: const pw.EdgeInsets.only(bottom: 16.0),
            child: pw.Text(
              '$title / ${author ?? 'Author'} / ${context.pageNumber}',
              style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
            ),
          );
        },
        footer: (pw.Context context) {
          return pw.Container(
            alignment: pw.Alignment.center,
            margin: const pw.EdgeInsets.only(top: 16.0),
            child: pw.Text(
              '${context.pageNumber} of ${context.pagesCount}',
              style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600),
            ),
          );
        },
        build: (pw.Context context) => [
          // Title banner on page 1
          pw.Center(
            child: pw.Column(
              children: [
                pw.SizedBox(height: 20),
                pw.Text(title, style: titleStyle, textAlign: pw.TextAlign.center),
                if (subtitle != null && subtitle.isNotEmpty) ...[
                  pw.SizedBox(height: 6),
                  pw.Text(subtitle, style: subtitleStyle, textAlign: pw.TextAlign.center),
                ],
                if (author != null && author.isNotEmpty) ...[
                  pw.SizedBox(height: 10),
                  pw.Text('By $author', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
                ],
                pw.SizedBox(height: 24),
                pw.Divider(thickness: 1, color: PdfColors.grey400),
                pw.SizedBox(height: 20),
              ],
            ),
          ),
          ...contentWidgets,
        ],
      ),
    );

    return doc.save();
  }

  /// Spools a printable document directly to the native system print dialog
  Future<bool> printDocument({
    required String title,
    required String content,
    String? author,
    String? subtitle,
  }) async {
    try {
      return await Printing.layoutPdf(
        name: '$title.pdf',
        onLayout: (PdfPageFormat format) async {
          return await generatePrintableDocument(
            title: title,
            content: content,
            author: author,
            subtitle: subtitle,
            pageFormat: format,
          );
        },
      );
    } catch (e) {
      debugPrint('PdfService.printDocument error: $e');
      return false;
    }
  }

  /// Spools raw PDF bytes directly to the system printer
  Future<bool> printPdfBytes({
    required Uint8List pdfBytes,
    required String documentName,
  }) async {
    try {
      return await Printing.layoutPdf(
        name: documentName,
        onLayout: (PdfPageFormat format) async => pdfBytes,
      );
    } catch (e) {
      debugPrint('PdfService.printPdfBytes error: $e');
      return false;
    }
  }

  /// Compiles a list of image byte buffers (e.g. from camera document scanning)
  /// into a multi-page PDF document preserving resolution and aspect ratio.
  Future<Uint8List> generatePdfFromScannedImages(List<Uint8List> imageBytesList) async {
    final doc = pw.Document();

    for (final bytes in imageBytesList) {
      final img = img_lib.decodeImage(bytes);
      PdfPageFormat pageFormat = PdfPageFormat.letter;
      if (img != null && img.width > 0 && img.height > 0) {
        // Fit to Letter-width (612pt) preserving aspect ratio rather than using raw pixels as points
        const double maxWidthPt = 612.0;
        final double scale = img.width > maxWidthPt ? (maxWidthPt / img.width) : 1.0;
        pageFormat = PdfPageFormat(img.width * scale, img.height * scale);
      }

      final pdfImage = pw.MemoryImage(bytes);
      doc.addPage(
        pw.Page(
          pageFormat: pageFormat,
          margin: pw.EdgeInsets.zero,
          build: (pw.Context context) {
            return pw.FullPage(
              ignoreMargins: true,
              child: pw.Center(
                child: pw.Image(pdfImage, fit: pw.BoxFit.contain),
              ),
            );
          },
        ),
      );
    }

    return doc.save();
  }
}
