// SPDX-License-Identifier: GPL-3.0-or-later
import 'dart:typed_data';

import 'package:blissid_companion/core/metadata/cover_normalizer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Uint8List _jpeg(int width, int height, {img.Color? background}) {
  final image = img.Image(width: width, height: height);
  img.fill(
    image,
    color: background ?? img.ColorRgb8(30, 90, 200),
  );
  return Uint8List.fromList(img.encodeJpg(image, quality: 95));
}

img.Image _decode(NormalizedCover cover) {
  final decoded = img.decodeImage(cover.bytes);
  expect(decoded, isNotNull, reason: 'normalized cover must decode');
  return decoded!;
}

void main() {
  const normalizer = CoverNormalizer();

  test('16:9 landscape thumbnail becomes a square centre crop', () {
    final cover = normalizer.normalize(_jpeg(1600, 900));
    final image = _decode(cover);
    expect(image.width, 900);
    expect(image.height, 900);
    expect(image.width, image.height);
    expect(image.width, lessThanOrEqualTo(normalizer.maxDimension));
    expect(cover.extension, 'jpg');
    expect(cover.bytes.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
  });

  test('square cover keeps its shape', () {
    final cover = normalizer.normalize(_jpeg(600, 600));
    final image = _decode(cover);
    expect(image.width, 600);
    expect(image.height, 600);
    expect(image.width, image.height);
  });

  test('awkward aspect ratios crop to the short side', () {
    for (final (width, height, side) in [
      (333, 1000, 333),
      (1000, 333, 333),
      (501, 300, 300),
      (300, 501, 300),
    ]) {
      final cover = normalizer.normalize(_jpeg(width, height));
      final image = _decode(cover);
      expect(
        (image.width, image.height),
        (side, side),
        reason: '${width}x$height should crop to ${side}x$side',
      );
    }
  });

  test('large covers are scaled down to the limit and never upscaled', () {
    final largeSquare = _decode(normalizer.normalize(_jpeg(2048, 2048)));
    expect((largeSquare.width, largeSquare.height), (1024, 1024));

    final largeWide = _decode(normalizer.normalize(_jpeg(1800, 1200)));
    expect((largeWide.width, largeWide.height), (1024, 1024));

    final smallWide = _decode(normalizer.normalize(_jpeg(320, 180)));
    expect((smallWide.width, smallWide.height), (180, 180));

    const smaller = CoverNormalizer(maxDimension: 512);
    final capped = _decode(smaller.normalize(_jpeg(1024, 1024)));
    expect((capped.width, capped.height), (512, 512));
  });

  test('centre crop keeps the middle and drops the sides', () {
    final source = img.Image(width: 900, height: 300);
    img.fillRect(source, x1: 0, y1: 0, x2: 300, y2: 300, color: img.ColorRgb8(255, 0, 0));
    img.fillRect(source, x1: 300, y1: 0, x2: 600, y2: 300, color: img.ColorRgb8(0, 255, 0));
    img.fillRect(source, x1: 600, y1: 0, x2: 900, y2: 300, color: img.ColorRgb8(0, 0, 255));
    final bytes = Uint8List.fromList(img.encodeJpg(source, quality: 95));
    final image = _decode(normalizer.normalize(bytes));
    expect((image.width, image.height), (300, 300));
    for (final (x, y) in [(2, 2), (150, 150), (297, 297)]) {
      final pixel = image.getPixel(x, y);
      expect(
        (pixel.g > 180 && pixel.r < 80 && pixel.b < 80),
        isTrue,
        reason: 'pixel ($x,$y) should come from the green centre: $pixel',
      );
    }
  });

  test('PNG input is re-encoded as JPEG', () {
    final png = Uint8List.fromList(img.encodePng(img.Image(width: 640, height: 360)));
    final cover = normalizer.normalize(png);
    expect(cover.extension, 'jpg');
    expect(cover.bytes.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
    final image = _decode(cover);
    expect((image.width, image.height), (360, 360));
  });

  test('undecodable bytes fall back to the original payload', () {
    final garbage = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4, 5]);
    final cover = normalizer.normalize(garbage);
    expect(cover.extension, 'png');
    expect(cover.bytes, garbage);
  });
}
