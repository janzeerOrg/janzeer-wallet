import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wallet/features/send/qr_scan_page.dart';

/// The scan page's body layout with the camera view replaced by an empty box — what the scanner is before the camera
/// permission is granted. The frame must sit in the centre in both text directions (it was in the top corner).
Widget _page(TextDirection dir, {bool reduceMotion = false}) => MediaQuery(
      data: MediaQueryData(size: const Size(400, 800), disableAnimations: reduceMotion),
      child: MaterialApp(
        home: Directionality(
          textDirection: dir,
          child: const Scaffold(
            body: SizedBox.expand(
              child: Stack(alignment: Alignment.center, children: [Positioned.fill(child: SizedBox.shrink()), ScanFrame()]),
            ),
          ),
        ),
      ),
    );

void main() {
  for (final dir in TextDirection.values) {
    testWidgets('scan frame is centred with an empty camera view ($dir)', (t) async {
      await t.pumpWidget(_page(dir));
      final body = t.getRect(find.byType(Scaffold));
      expect(t.getCenter(find.byType(ScanFrame)), body.center);
      expect(t.getSize(find.byType(ScanFrame)), const Size(ScanFrame.size, ScanFrame.size));
    });
  }

  testWidgets('the scan beam moves, and stands still with reduced motion', (t) async {
    ScanFramePainter painter() => t.widget<CustomPaint>(find.descendant(of: find.byType(ScanFrame), matching: find.byType(CustomPaint))).painter! as ScanFramePainter;
    await t.pumpWidget(_page(TextDirection.ltr));
    final t0 = painter().t;
    await t.pump(const Duration(milliseconds: 600));
    expect(painter().t, greaterThan(t0));
    expect(painter().down, isTrue);
    await t.pump(const Duration(milliseconds: 1500));   // past the bottom: the beam comes back up, trail on the other side
    expect(painter().down, isFalse);

    await t.pumpWidget(_page(TextDirection.ltr, reduceMotion: true));
    await t.pump();
    final still = painter().t;
    await t.pump(const Duration(milliseconds: 600));
    expect(painter().t, still);
  });

  test('the beam stays inside the frame', () {
    expect(ScanFramePainter.beamY(0, ScanFrame.size), ScanFramePainter.inset);
    expect(ScanFramePainter.beamY(1, ScanFrame.size), ScanFrame.size - ScanFramePainter.inset);
    expect(ScanFramePainter.beamY(7, ScanFrame.size), ScanFrame.size - ScanFramePainter.inset);
  });
}
