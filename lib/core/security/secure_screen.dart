import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Keeps a screen that shows secret words out of screenshots, screen recordings and the recent-apps preview.
/// Android: `FLAG_SECURE` on the window (MainActivity answers the channel). Other platforms have no such switch for an
/// app window, so the calls do nothing there.
class SecureScreen {
  static const _channel = MethodChannel('org.janzeer.wallet/secure_screen');
  static int _holders = 0;

  /// For tests: the last value sent to the platform.
  @visibleForTesting
  static bool get active => _holders > 0;

  static Future<void> acquire() async {
    _holders++;
    if (_holders == 1) await _set(true);
  }

  static Future<void> release() async {
    if (_holders == 0) return;
    _holders--;
    if (_holders == 0) await _set(false);
  }

  static Future<void> _set(bool on) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('set', on);
    } on MissingPluginException {
      // an embedding without the handler (a test, an old build): nothing to protect with
    } on PlatformException {
      // the window is gone
    }
  }
}

/// Protects the screen for as long as this widget is in the tree. Wrap whatever shows or takes the recovery phrase.
class SecureScreenScope extends StatefulWidget {
  const SecureScreenScope({super.key, required this.child});
  final Widget child;
  @override
  State<SecureScreenScope> createState() => _SecureScreenScopeState();
}

class _SecureScreenScopeState extends State<SecureScreenScope> {
  @override
  void initState() {
    super.initState();
    SecureScreen.acquire();
  }

  @override
  void dispose() {
    SecureScreen.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
