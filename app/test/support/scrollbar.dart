import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memolanes/common/component/scroll_views/scrollbar.dart';

Offset scrollbarThumbStart(WidgetTester tester, Finder bar) {
  final scrollbar = tester.widget<RawScrollbar>(bar);
  final padding = scrollbar.padding!.resolve(
    Directionality.of(tester.element(bar)),
  );
  return tester.getTopRight(bar) +
      Offset(-padding.right - scrollbar.thickness! / 2, padding.top + 10);
}

Future<void> expectScrollFades(
  WidgetTester tester, {
  Finder? fade,
  bool top = false,
  bool bottom = false,
}) async {
  // Apply the panel's mask to a solid strip so list padding and text don't
  // affect the alpha samples.
  final mask = tester.renderObject<RenderShaderMask>(
    fade ?? find.byType(MlScrollFade),
  );
  const bounds = Rect.fromLTWH(0, 0, 1, 64);
  ui.Shader? shader;
  ui.Picture? picture;
  ui.Image? image;
  try {
    shader = mask.shaderCallback(bounds);
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..drawRect(bounds, Paint())
      ..drawRect(
        bounds,
        Paint()
          ..shader = shader
          ..blendMode = mask.blendMode,
      );
    picture = recorder.endRecording();
    final renderedImage = picture.toImageSync(1, 64);
    image = renderedImage;
    final bytes = (await tester.runAsync(() => renderedImage.toByteData()))!;
    int alpha(int y) => bytes.getUint8(4 * y + 3);
    expect(alpha(0) < 255, top, reason: 'top fade');
    expect(alpha(32), 255);
    expect(alpha(63) < 255, bottom, reason: 'bottom fade');
  } finally {
    image?.dispose();
    picture?.dispose();
    shader?.dispose();
  }
}
