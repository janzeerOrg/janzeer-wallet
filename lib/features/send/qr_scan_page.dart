import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'qr_crop_page.dart';

/// Full-screen QR scanner. Pops with the first decoded string via `Get.back(result:)`, or null if cancelled.
/// The caller extracts/validates the address (see SendPage._scan).
class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key});
  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> {
  final MobileScannerController _controller = MobileScannerController();
  bool _done = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Decode a QR from a photo/screenshot (owner's request 2026-09-23: the camera is not the only way). Found at once →
  /// done. Not found → the crop step: the user frames the code and scans only that area.
  Future<void> _fromImage() async {
    final file = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (file == null || _done) return;
    String? raw;
    try {
      raw = await _decodeFile(file.path);
    } catch (e) {
      Get.snackbar('', '$e', snackPosition: SnackPosition.BOTTOM, margin: const EdgeInsets.all(12));
      return;
    }
    if (raw == null) {
      final bytes = await file.readAsBytes();
      raw = await Get.to<String>(() => QrCropPage(image: bytes, decode: _decodeBytes));
      if (raw == null) return; // the user left the crop step
    }
    _done = true;
    Get.back<String>(result: raw);
  }

  Future<String?> _decodeFile(String path) async {
    final capture = await _controller.analyzeImage(path);
    final raw = capture?.barcodes.isNotEmpty == true ? capture!.barcodes.first.rawValue : null;
    return (raw == null || raw.isEmpty) ? null : raw;
  }

  /// The cropped area goes through a temp file (the scanner reads files); removed right after.
  Future<String?> _decodeBytes(Uint8List bytes) async {
    final f = File('${Directory.systemTemp.path}/jz-qr-${DateTime.now().microsecondsSinceEpoch}.png');
    try {
      await f.writeAsBytes(bytes, flush: true);
      return await _decodeFile(f.path);
    } catch (_) {
      return null;
    } finally {
      if (await f.exists()) await f.delete();
    }
  }

  void _onDetect(BarcodeCapture capture) {
    if (_done || capture.barcodes.isEmpty) return;
    final raw = capture.barcodes.first.rawValue;
    if (raw == null || raw.isEmpty) return;
    _done = true;
    Get.back<String>(result: raw);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('scan_qr'.tr),
        actions: [
          IconButton(icon: const Icon(Icons.flash_on), onPressed: () => _controller.toggleTorch()),
          IconButton(icon: const Icon(Icons.photo_library_outlined), tooltip: 'from_image'.tr, onPressed: _fromImage),
        ],
      ),
      // The body is sized by the screen, not by the camera view: before the camera permission is granted the scanner is
      // an empty box, and a Stack that sizes itself to its children put the frame in the top corner (owner, 2026-12-11).
      body: SizedBox.expand(
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: MobileScanner(
                controller: _controller,
                onDetect: _onDetect,
                // The camera failing must never be a dead end: show the reason and keep "from image" reachable.
                errorBuilder: (context, error) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.no_photography_outlined, size: 40, color: Colors.white70),
                        const SizedBox(height: 12),
                        Text(
                          '${error.errorCode.name}${error.errorDetails?.message != null ? '\n${error.errorDetails!.message}' : ''}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70, fontSize: 13),
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: _fromImage,
                          icon: const Icon(Icons.photo_library_outlined, size: 18),
                          label: Text('from_image'.tr),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const Positioned.fill(child: IgnorePointer(child: ScanScrim())),
          const IgnorePointer(child: ScanFrame()),
          ],
        ),
      ),
    );
  }
}

/// Darkens everything outside the aiming frame, so the eye goes to the square.
class ScanScrim extends StatelessWidget {
  const ScanScrim({super.key});
  @override
  Widget build(BuildContext context) => const CustomPaint(painter: _ScrimPainter());
}

class _ScrimPainter extends CustomPainter {
  const _ScrimPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final hole = RRect.fromRectAndRadius(Rect.fromCenter(center: size.center(Offset.zero), width: ScanFrame.size, height: ScanFrame.size), const Radius.circular(ScanFrame.radius));
    final path = Path.combine(PathOperation.difference, Path()..addRect(Offset.zero & size), Path()..addRRect(hole));
    canvas.drawPath(path, Paint()..color = Colors.black.withValues(alpha: 0.5));
  }

  @override
  bool shouldRepaint(_ScrimPainter old) => false;
}

/// The 240 px aiming frame: four corner brackets in the app's colour that breathe slowly, and a scan beam — a bright
/// line with a fading trail behind it — sweeping down and up inside. Under reduced motion everything stands still.
class ScanFrame extends StatefulWidget {
  const ScanFrame({super.key});
  static const double size = 240;
  static const double radius = 18;
  @override
  State<ScanFrame> createState() => _ScanFrameState();
}

class _ScanFrameState extends State<ScanFrame> with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.of(context).disableAnimations) {
      _sweep.stop();
      _sweep.value = 0.5;
    } else if (!_sweep.isAnimating) {
      _sweep.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return SizedBox(
      width: ScanFrame.size,
      height: ScanFrame.size,
      child: AnimatedBuilder(
        animation: _sweep,
        builder: (context, _) => CustomPaint(
          painter: ScanFramePainter(t: _sweep.value, down: _sweep.status != AnimationStatus.reverse, color: color),
        ),
      ),
    );
  }
}

/// [t] 0…1 is the beam's position from the top to the bottom of the frame; [down] its direction (the trail is behind it).
class ScanFramePainter extends CustomPainter {
  const ScanFramePainter({required this.t, required this.down, required this.color});
  final double t;
  final bool down;
  final Color color;

  static const inset = 12.0;
  static const trail = 46.0;

  /// The beam's y inside a frame of [height].
  static double beamY(double t, double height) => inset + Curves.easeInOut.transform(t.clamp(0.0, 1.0)) * (height - 2 * inset);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(ScanFrame.radius));
    // a faint full outline, so the square reads even where the camera picture is dark
    canvas.drawRRect(rr.deflate(1), Paint()..style = PaintingStyle.stroke..strokeWidth = 1..color = Colors.white.withValues(alpha: 0.22));

    // corner brackets: the outline clipped to four squares at the corners; they breathe with the sweep
    final pulse = 0.75 + 0.25 * (1 - (2 * t - 1).abs());
    final arm = 34.0 + 4 * pulse;
    final corners = Path()
      ..addRect(Rect.fromLTWH(0, 0, arm, arm))
      ..addRect(Rect.fromLTWH(size.width - arm, 0, arm, arm))
      ..addRect(Rect.fromLTWH(0, size.height - arm, arm, arm))
      ..addRect(Rect.fromLTWH(size.width - arm, size.height - arm, arm, arm));
    canvas.save();
    canvas.clipPath(corners);
    canvas.drawRRect(rr.deflate(2), Paint()..style = PaintingStyle.stroke..strokeWidth = 4..strokeCap = StrokeCap.round..color = color.withValues(alpha: pulse));
    canvas.restore();

    // the beam: a trail fading away behind the line, the line itself, and a soft glow on it
    final y = beamY(t, size.height);
    canvas.save();
    canvas.clipRRect(rr.deflate(4));
    final trailRect = down ? Rect.fromLTRB(inset, y - trail, size.width - inset, y) : Rect.fromLTRB(inset, y, size.width - inset, y + trail);
    canvas.drawRect(
      trailRect,
      Paint()
        ..shader = LinearGradient(
          begin: down ? Alignment.bottomCenter : Alignment.topCenter,
          end: down ? Alignment.topCenter : Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0.34), color.withValues(alpha: 0)],
        ).createShader(trailRect),
    );
    final line = Rect.fromLTRB(inset, y - 1.25, size.width - inset, y + 1.25);
    canvas.drawRRect(RRect.fromRectAndRadius(line.inflate(3), const Radius.circular(4)), Paint()..color = color.withValues(alpha: 0.45)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
    canvas.drawRRect(
      RRect.fromRectAndRadius(line, const Radius.circular(2)),
      Paint()
        ..shader = LinearGradient(colors: [color.withValues(alpha: 0), Color.lerp(color, Colors.white, 0.35)!, color.withValues(alpha: 0)], stops: const [0, 0.5, 1]).createShader(line),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(ScanFramePainter old) => old.t != t || old.down != down || old.color != color;
}
