import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/config/app_config.dart';
import '../../core/contacts/address_book.dart';
import '../../core/responsive/responsive.dart';
import '../../core/theme/jz_tokens.dart';
import '../../core/ui/jz.dart';
import '../../core/utils/format.dart';
import '../wallet/wallet_controller.dart';

/// The confirmed transfers in [list] that pay [me] and are not in [baseline] (the hashes that existed when the request
/// started). A sender's clock signs the timestamp, so "new" is decided by the hash, never by the time.
List<Map<String, dynamic>> newIncoming(List<dynamic> list, String me, Set<String> baseline) => [
      for (final t in list)
        if (t is Map && '${t['recipientAddress']}'.toLowerCase() == me.toLowerCase() && '${t['hash'] ?? ''}'.isNotEmpty && !baseline.contains('${t['hash']}'))
          Map<String, dynamic>.from(t),
    ];

enum _Phase { idle, waiting, paid }

/// Receive: a large QR on white (scanners need contrast in both themes), the full address, Copy, and an optional
/// requested amount that becomes a `janzeer:pay?to=…&amount=…` URI — the same form the payment layer will use.
/// "Wait for the payment" turns the request into a till (payment-layer-plan §5, the wallet as the till): the page
/// watches this address and shows Paid when new final transfers add up to the amount. No memo is matched yet, so one
/// request is open at a time.
class ReceivePage extends StatefulWidget {
  const ReceivePage({super.key, this.pollEvery = const Duration(seconds: 5)});
  final Duration pollEvery;
  @override
  State<ReceivePage> createState() => _ReceivePageState();
}

class _ReceivePageState extends State<ReceivePage> {
  final _wallet = Get.find<WalletController>();
  final _amount = TextEditingController();
  bool _request = false;

  _Phase _phase = _Phase.idle;
  bool _starting = false;
  BigInt _want = BigInt.zero;                          // the requested amount, in 1e-8 units
  final Set<String> _baseline = {};                    // transfer hashes that existed when the request started
  final Map<String, Map<String, dynamic>> _got = {};   // new incoming final transfers, by hash
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _amount.dispose();
    super.dispose();
  }

  bool get _amountOk => isValidAmount(_amount.text, 8);
  BigInt get _received => _got.values.fold(BigInt.zero, (sum, t) => sum + scaled8('${t['amount'] ?? '0'}'));

  String _payload(String address) {
    final a = _amount.text.trim();
    if (!_request || !_amountOk) return address;
    return 'janzeer:pay?to=$address&amount=$a';
  }

  /// Remember what is already there, then watch for what is new.
  Future<void> _start() async {
    if (!_amountOk) return jzToast('pay_amount_first'.tr, error: true);
    setState(() => _starting = true);
    try {
      final r = await _wallet.myTransfers(page: 0, size: 20);
      _baseline
        ..clear()
        ..addAll([for (final t in (r['list'] as List? ?? const [])) '${(t as Map)['hash'] ?? ''}']);
      _got.clear();
      _want = scaled8(_amount.text);
      if (!mounted) return;
      setState(() => _phase = _Phase.waiting);
      _timer?.cancel();
      _timer = Timer.periodic(widget.pollEvery, (_) => _poll());
    } catch (_) {
      // without the starting list an old transfer could pass for the payment: do not start
      jzToast('node_unreachable'.tr, error: true);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _poll() async {
    if (_phase != _Phase.waiting) return;
    try {
      final r = await _wallet.myTransfers(page: 0, size: 20);
      if (!mounted || _phase != _Phase.waiting) return;
      for (final t in newIncoming(r['list'] as List? ?? const [], _wallet.address.value, _baseline)) {
        _got['${t['hash']}'] = t;
      }
      if (_received >= _want) {
        _timer?.cancel();
        _phase = _Phase.paid;
        HapticFeedback.mediumImpact();
        unawaited(_wallet.reload());
      }
      setState(() {});
    } catch (_) {
      // the next tick asks again
    }
  }

  void _reset({bool clearAmount = false}) {
    _timer?.cancel();
    setState(() {
      _phase = _Phase.idle;
      _got.clear();
      _baseline.clear();
      if (clearAmount) _amount.clear();
    });
  }

  String _jnz(BigInt scaled) => prettyAmount(fromBaseUnits(scaled.toString(), 8));

  @override
  Widget build(BuildContext context) {
    final address = _wallet.address.value;
    final c = JzColors.of(context);
    final data = _payload(address);
    return Scaffold(
      appBar: AppBar(title: Text('receive_jnz'.tr)),
      body: SafeArea(
        child: ContentColumn(
          child: ListView(
            padding: const EdgeInsets.all(JzSpace.s4),
            children: [
              JzCard(
                child: Column(children: [
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(color: Colors.white, borderRadius: JzRadius.rMd),
                    child: QrImageView(data: data, size: 220, backgroundColor: Colors.white, eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Color(0xFF0E1424)), dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Color(0xFF0E1424))),
                  ),
                  gap16,
                  JzStatLabel('your_address'.tr),
                  gap8,
                  SelectableText(address, textAlign: TextAlign.center, style: TextStyle(fontFamily: kMono, fontSize: 13, color: c.text, height: 1.5)),
                  gap12,
                  JzPrimaryButton(
                    label: 'copy_address_btn'.tr,
                    icon: Icons.copy_rounded,
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: address));
                      jzToast('copied'.tr);
                    },
                  ),
                ]),
              ),
              gap12,
              JzCard(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    Expanded(child: Text('request_amount'.tr, style: Theme.of(context).textTheme.titleSmall)),
                    Switch(
                      value: _request,
                      onChanged: (v) {
                        if (!v) _reset();
                        setState(() => _request = v);
                      },
                    ),
                  ]),
                  if (_request) ...[
                    gap8,
                    TextField(
                      controller: _amount,
                      enabled: _phase == _Phase.idle,   // the code on screen must stay the one being waited for
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      style: const TextStyle(fontFamily: kMono, fontSize: 16, fontWeight: FontWeight.w600),
                      decoration: InputDecoration(hintText: '0.00', suffixText: AppConfig.unit),
                      onChanged: (_) => setState(() {}),
                    ),
                    gap8,
                    Directionality(textDirection: TextDirection.ltr, child: Text(data, style: TextStyle(fontSize: 11.5, color: c.faint, fontFamily: kMono))),
                    gap12,
                    switch (_phase) {
                      _Phase.idle => JzPrimaryButton(label: 'pay_wait'.tr, icon: Icons.hourglass_top_rounded, busy: _starting, onPressed: _starting || !_amountOk ? null : _start),
                      _Phase.waiting => _waiting(c),
                      _Phase.paid => _paid(c),
                    },
                  ],
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _waiting(JzColors c) {
    final got = _received;
    final partial = got > BigInt.zero;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: c.pendingWeak, borderRadius: JzRadius.rMd),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.pending))),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(partial ? 'pay_partial'.trParams({'got': _jnz(got), 'want': _jnz(_want), 'unit': AppConfig.unit}) : 'pay_waiting'.tr,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.text)),
              const SizedBox(height: 4),
              Text((partial ? 'pay_partial_sub' : 'pay_waiting_sub').tr, style: TextStyle(fontSize: 12.5, color: c.muted, height: 1.45)),
            ]),
          ),
        ]),
      ),
      gap8,
      JzGhostButton(label: 'pay_cancel'.tr, onPressed: _reset),
    ]);
  }

  Widget _paid(JzColors c) {
    final got = _received;
    final extra = got - _want;
    final payers = {for (final t in _got.values) '${t['senderAddress'] ?? ''}'}..remove('');
    final book = Get.find<AddressBook>();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: c.okWeak, borderRadius: JzRadius.rMd),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 56, height: 56, decoration: BoxDecoration(shape: BoxShape.circle, color: c.ok.withValues(alpha: 0.18)), child: Icon(Icons.check_rounded, color: c.ok, size: 32)),
          gap8,
          Text('pay_paid'.tr, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: c.ok)),
          gap4,
          Directionality(textDirection: TextDirection.ltr, child: JzAmount('+${_jnz(got)}', unit: AppConfig.unit, size: 24, color: c.text)),
          if (extra > BigInt.zero) ...[
            gap4,
            Text('pay_over'.trParams({'extra': _jnz(extra), 'unit': AppConfig.unit}), style: TextStyle(fontSize: 12.5, color: c.muted)),
          ],
          for (final p in payers) ...[
            gap8,
            Row(mainAxisSize: MainAxisSize.min, children: [
              Text('${'pay_from'.tr}  ', style: TextStyle(fontSize: 12.5, color: c.muted)),
              Flexible(
                child: book.nameOf(p) != null
                    ? Text(book.nameOf(p)!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text))
                    : Directionality(textDirection: TextDirection.ltr, child: JzMono(shortHash(p, head: 10, tail: 8), size: 12.5)),
              ),
            ]),
          ],
        ]),
      ),
      gap8,
      JzPrimaryButton(label: 'pay_new'.tr, icon: Icons.refresh_rounded, onPressed: () => _reset(clearAmount: true)),
    ]);
  }
}
