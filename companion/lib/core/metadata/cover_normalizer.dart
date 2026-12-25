// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Cover bytes ready to be written to disk or embedded into a tag.
class NormalizedCover {
  const NormalizedCover({required this.bytes, required this.extension});

  final Uint8List bytes;
  final String extension;
}

/// Turns arbitrary downloaded cover art (YouTube 16:9 thumbnails, Cover Art
/// Archive front images, PNG/WebP covers) into a reasonably sized square JPEG.
///
/// The image is centre-cropped to a square (black letterbox bars on YouTube
/// thumbnails fall away), downscaled so neither side exceeds [maxDimension]
/// (never upscaled) and re-encoded as JPEG at [jpegQuality]. When the bytes
/// cannot be decoded the original payload is returned untouched so a weird
/// format never breaks an import.
class CoverNormalizer {
  const CoverNormalizer({this.maxDimension = 1024, this.jpegQuality = 90});

  final int maxDimension;
  final int jpegQuality;

  NormalizedCover normalize(List<int> bytes) {
    final source = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final decoded = img.decodeImage(source);
    if (decoded == null) {
      return NormalizedCover(
        bytes: source,
        extension: sniffExtension(source) ?? 'jpg',
      );
    }

    final oriented = img.bakeOrientation(decoded);
    final side = oriented.width < oriented.height
        ? oriented.width
        : oriented.height;
    final x = (oriented.width - side) ~/ 2;
    final y = (oriented.height - side) ~/ 2;
    var square = img.copyCrop(oriented, x: x, y: y, width: side, height: side);
    if (side > maxDimension) {
      square = img.copyResize(
        square,
        width: maxDimension,
        height: maxDimension,
        interpolation: img.Interpolation.linear,
      );
    }
    final encoded = img.encodeJpg(square, quality: jpegQuality);
    return NormalizedCover(bytes: encoded, extension: 'jpg');
  }

  /// Container sniffing for the fallback path when decoding fails.
  static String? sniffExtension(List<int> bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'jpg';
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'png';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'webp';
    }
    return null;
  }
}
