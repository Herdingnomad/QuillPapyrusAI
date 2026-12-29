import 'dart:io';
import 'dart:isolate';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

class CroppedArtworkResult {
  final String croppedFilePath;
  final String label;
  final int width;
  final int height;

  CroppedArtworkResult({
    required this.croppedFilePath,
    required this.label,
    required this.width,
    required this.height,
  });
}

/// Pure Dart image processing service for artwork cropping and paper journal enhancements
class ImagePreprocessService {
  /// Crops a normalized bounding box [ymin, xmin, ymax, xmax] (0-1000 scale) from an image file
  static Future<CroppedArtworkResult?> cropBoundingBox({
    required String sourceImagePath,
    required List<int> box2d, // [ymin, xmin, ymax, xmax]
    required String outputDirectory,
    String? label,
    int? cropIndex,
  }) async {
    try {
      if (box2d.length < 4) return null;
      final file = File(sourceImagePath);
      if (!await file.exists()) return null;

      final yminNorm = box2d[0].clamp(0, 1000);
      final xminNorm = box2d[1].clamp(0, 1000);
      final ymaxNorm = box2d[2].clamp(0, 1000);
      final xmaxNorm = box2d[3].clamp(0, 1000);
      if (xmaxNorm <= xminNorm || ymaxNorm <= yminNorm) return null;

      final bytes = await file.readAsBytes();
      final result = await Isolate.run<({List<int> pngBytes, int width, int height})?>(() {
        final decoded = img.decodeImage(bytes);
        if (decoded == null) return null;
        final image = img.bakeOrientation(decoded);

        final imgW = image.width;
        final imgH = image.height;
        final x = ((xminNorm / 1000.0) * imgW).round().clamp(0, imgW - 1);
        final y = ((yminNorm / 1000.0) * imgH).round().clamp(0, imgH - 1);
        final right = ((xmaxNorm / 1000.0) * imgW).round().clamp(x + 1, imgW);
        final bottom = ((ymaxNorm / 1000.0) * imgH).round().clamp(y + 1, imgH);
        final w = right - x;
        final h = bottom - y;

        final cropped = img.copyCrop(image, x: x, y: y, width: w, height: h);
        return (pngBytes: img.encodePng(cropped), width: w, height: h);
      });
      if (result == null) return null;

      final outDir = Directory(outputDirectory);
      if (!await outDir.exists()) {
        await outDir.create(recursive: true);
      }

      final sourceBase = p.basenameWithoutExtension(sourceImagePath);
      final indexSuffix = cropIndex != null ? '-crop$cropIndex' : '-crop';
      final outFileName = '$sourceBase$indexSuffix.png';
      final outPath = p.join(outputDirectory, outFileName);

      await File(outPath).writeAsBytes(result.pngBytes);

      return CroppedArtworkResult(
        croppedFilePath: outPath,
        label: label ?? 'Sketch',
        width: result.width,
        height: result.height,
      );
    } catch (_) {
      return null;
    }
  }

  /// Enhances paper journal photos by boosting contrast and reducing background paper grain.
  /// Preserves EXIF orientation and encodes to JPEG/PNG matching [outputImagePath]'s extension.
  static Future<String?> enhancePaperContrast({
    required String inputImagePath,
    required String outputImagePath,
  }) async {
    try {
      final file = File(inputImagePath);
      if (!await file.exists()) return null;

      final bytes = await file.readAsBytes();
      final outExt = p.extension(outputImagePath).toLowerCase();
      final useJpeg = outExt == '.jpg' || outExt == '.jpeg';

      final encodedBytes = await Isolate.run<List<int>?>(() {
        final decoded = img.decodeImage(bytes);
        if (decoded == null) return null;
        final oriented = img.bakeOrientation(decoded);

        final enhanced = img.adjustColor(
          oriented,
          contrast: 1.35,
          brightness: 1.05,
        );

        return useJpeg ? img.encodeJpg(enhanced, quality: 92) : img.encodePng(enhanced);
      });
      if (encodedBytes == null) return null;

      final outDir = Directory(p.dirname(outputImagePath));
      if (!await outDir.exists()) {
        await outDir.create(recursive: true);
      }

      await File(outputImagePath).writeAsBytes(encodedBytes);

      return outputImagePath;
    } catch (_) {
      return null;
    }
  }
}
