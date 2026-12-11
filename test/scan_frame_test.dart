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

  testWidgets('the scan line moves, and stands still with reduced motion', (t) async {
    Finder line() => find.descendant(of: find.byType(ScanFrame), matching: find.byType(Positioned));
    await t.pumpWidget(_page(TextDirection.ltr));
    final y0 = t.getTopLeft(line()).dy;
    await t.pump(const Duration(milliseconds: 600));
    expect(t.getTopLeft(line()).dy, greaterThan(y0));

    await t.pumpWidget(_page(TextDirection.ltr, reduceMotion: true));
    await t.pump();
    final still = t.getTopLeft(line()).dy;
    await t.pump(const Duration(milliseconds: 600));
    expect(t.getTopLeft(line()).dy, still);
  });
}
