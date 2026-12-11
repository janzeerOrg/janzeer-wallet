import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config/app_config.dart';
import '../../core/contacts/address_book.dart';
import '../../core/responsive/responsive.dart';
import '../../core/theme/jz_tokens.dart';
import '../../core/ui/amount_percent.dart';
import '../../core/ui/jz.dart';
import '../../core/utils/format.dart';
import '../contacts/contacts_page.dart';
import '../wallet/wallet_controller.dart';
import 'qr_scan_page.dart';

/// Send: recipient (paste · scan · address book), amount with a percentage picker, fee, memo with the byte counter → a review sheet → sign →
/// a "Sent" sheet with the hash. The form never submits without the review step.
class SendPage extends StatefulWidget {
  const SendPage({super.key, this.initialRecipient, this.initialAmount});
  final String? initialRecipient;
  final String? initialAmount;
  @override
  State<SendPage> createState() => _SendPageState();
}

class _SendPageState extends State<SendPage> {
  final _wallet = Get.find<WalletController>();
  late final _recipient = TextEditingController(text: widget.initialRecipient ?? '');
  late final _amount = TextEditingController(text: widget.initialAmount ?? '');
  final _fee = TextEditingController(text: AppConfig.minimumFee);
  final _memo = TextEditingController();
  bool _busy = false;
  int? _pct;                  // the share of the spendable balance chosen on the picker; null = typed by hand
  Future<int>? _nonceAhead;   // fetched while the review sheet is open

  @override
  void dispose() {
    _recipient.dispose();
    _amount.dispose();
    _fee.dispose();
    _memo.dispose();
    super.dispose();
  }

  int get _memoBytes => utf8.encode(_memo.text.trim()).length;

  String? _validate() {
    final r = _recipient.text.trim();
    if (!RegExp(r'^0x[0-9a-fA-F]{40}$').hasMatch(r) || !isChecksumValid(r)) return 'invalid_recipient'.tr;
    if (r.toLowerCase() == _wallet.address.value.toLowerCase()) return 'invalid_recipient'.tr;
    // plain decimals with at most 8 places; a zero amount only with a memo. Exact integer arithmetic throughout.
    final amount = _amount.text.trim().isEmpty ? '0' : _amount.text.trim();
    if (!isValidAmount(amount, 8, allowZero: _memo.text.trim().isNotEmpty)) return 'invalid_amount'.tr;
    if (!isValidAmount(_fee.text, 8)) return 'invalid_amount'.tr;
    if (scaled8(amount) + scaled8(_fee.text) > scaled8(_wallet.balance.value)) return 'insufficient_funds'.tr;
    // the node's limit is 256 BYTES of UTF-8 — an Arabic letter is 2, an emoji 4 (online test F-005)
    if (_memoBytes > AppConfig.maxMemo) return 'memo_too_long'.tr;
    return null;
  }

  /// What can leave the wallet in one transfer: the balance minus the fee (never negative).
  BigInt get _spendable {
    final fee = isValidAmount(_fee.text, 8) ? _fee.text : AppConfig.minimumFee;
    final m = scaled8(_wallet.balance.value) - scaled8(fee);
    return m > BigInt.zero ? m : BigInt.zero;
  }

  /// The picker: [percent] % of the spendable balance, rounded down to a base unit. 100 is the old "Max".
  void _applyPercent(int percent) {
    setState(() {
      _pct = percent;
      _amount.text = fromBaseUnits(percentOf(_spendable, percent).toString(), 8);
    });
  }

  Future<void> _pick() async {
    final a = await pickRecipient(context);
    if (a != null && mounted) setState(() => _recipient.text = a);
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData('text/plain');
    final a = extractAddress(d?.text ?? '');
    if (a == null) return jzToast('invalid_recipient'.tr, error: true);
    setState(() => _recipient.text = a);
  }

  Future<void> _scan() async {
    final code = await Get.to<String>(() => const QrScanPage());
    if (code == null) return;
    final a = extractAddress(code);
    if (a == null) return jzToast('invalid_recipient'.tr, error: true);
    final amount = RegExp(r'[?&]amount=([0-9.]+)').firstMatch(code)?.group(1);
    setState(() {
      _recipient.text = a;
      if (amount != null && _amount.text.isEmpty) {
        _amount.text = amount;
        _pct = null;
      }
    });
  }

  Future<void> _review() async {
    final err = _validate();
    if (err != null) return jzToast(err, error: true);
    final c = JzColors.of(context);
    _nonceAhead = _wallet.prefetchNonce();
    final amount = _amount.text.trim().isEmpty ? '0' : _amount.text.trim();
    // A transfer of 0 is valid when it carries a memo (a note on the chain), but it is also what a slip looks like:
    // the amount typed into the memo field. Ask once before the review.
    if (scaled8(amount) == BigInt.zero) {
      final go = await showJzSheet<bool>(
        context,
        title: 'zero_amount_title'.trParams({'unit': AppConfig.unit}),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            decoration: BoxDecoration(color: c.pendingWeak, borderRadius: JzRadius.rMd),
            padding: const EdgeInsets.all(14),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.info_outline_rounded, size: 20, color: c.pending),
              const SizedBox(width: 10),
              Expanded(child: Text('zero_amount_note'.trParams({'unit': AppConfig.unit}), style: TextStyle(fontSize: 13.5, color: c.text, height: 1.45))),
            ]),
          ),
          gap16,
          JzPrimaryButton(label: 'zero_amount_continue'.tr, icon: Icons.arrow_forward_rounded, onPressed: () => Get.back<bool>(result: true)),
          gap8,
          JzGhostButton(label: 'zero_amount_back'.tr, onPressed: () => Get.back<bool>(result: false)),
        ]),
      );
      if (go != true || !mounted) return;
    }
    final total = fromBaseUnits((scaled8(amount) + scaled8(_fee.text)).toString(), 8);
    final to = _recipient.text.trim();
    final name = Get.find<AddressBook>().nameOf(to);
    final known = _wallet.hasPaidBefore(to);
    if (!mounted) return;
    final ok = await showJzSheet<bool>(
      context,
      title: 'review'.tr,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Center(child: JzAmount(prettyAmount(amount), unit: AppConfig.unit, size: 30)),
        gap12,
        Divider(color: c.border),
        if (name != null) JzKv('contact_name'.tr, name),
        JzKv('sending_to'.tr, to, mono: true),
        FirstPaymentWarning(address: to, known: known),
        JzKv('fee'.tr, '${_fee.text} ${AppConfig.unit}', mono: true),
        JzKv('total'.tr, '$total ${AppConfig.unit}', mono: true),
        if (_memo.text.trim().isNotEmpty) JzKv('memo'.tr, _memo.text.trim()),
        gap4,
        Text('fee_note'.tr, style: TextStyle(fontSize: 12, color: c.faint)),
        gap16,
        JzPrimaryButton(label: 'confirm_send'.tr, icon: Icons.check, onPressed: () => Get.back<bool>(result: true)),
        gap8,
        JzGhostButton(label: 'cancel'.tr, onPressed: () => Get.back<bool>(result: false)),
      ]),
    );
    if (ok != true) return;
    await _send();
  }

  Future<void> _send() async {
    setState(() => _busy = true);
    try {
      final hash = await _wallet.sendTransfer(
        recipientAddress: _recipient.text.trim(),
        amount: _amount.text.isEmpty ? '0' : _amount.text,
        fee: _fee.text,
        data: _memo.text,
        nonceAhead: _nonceAhead,
      );
      _recipient.clear();
      _amount.clear();
      _memo.clear();
      _pct = null;
      _fee.text = AppConfig.minimumFee;
      if (!mounted) return;
      await _sent(hash);
      Get.back<void>();
    } catch (e) {
      jzToast(e.toString().replaceFirst('Exception: ', ''), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sent(String? hash) async {
    final c = JzColors.of(context);
    await showJzSheet<void>(
      context,
      dismissible: false,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        gap8,
        Center(child: Container(width: 64, height: 64, decoration: BoxDecoration(shape: BoxShape.circle, color: c.okWeak), child: Icon(Icons.check_rounded, color: c.ok, size: 34))),
        gap16,
        Text('sent_title'.tr, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
        gap8,
        Text('sent_body'.tr, textAlign: TextAlign.center, style: TextStyle(fontSize: 13.5, color: c.muted, height: 1.45)),
        if (hash != null && hash.isNotEmpty) ...[
          gap12,
          Center(child: JzAddressPill(hash, head: 12, tail: 10)),
          gap12,
          JzGhostButton(
            label: 'open_explorer'.tr,
            icon: Icons.open_in_new,
            onPressed: () => launchUrl(Uri.parse('${AppConfig.explorerUrl}/tx/$hash'), mode: LaunchMode.externalApplication),
          ),
        ],
        gap8,
        JzPrimaryButton(label: 'done'.tr, onPressed: () => Get.back<void>()),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = JzColors.of(context);
    final bytes = _memoBytes;
    return Scaffold(
      appBar: AppBar(title: Text('send_jnz'.tr)),
      body: SafeArea(
        child: ContentColumn(
          child: ListView(
            padding: const EdgeInsets.all(JzSpace.s4),
            children: [
              JzCard(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  JzField(
                    label: 'recipient'.tr,
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      _MiniAction(icon: Icons.content_paste_rounded, label: 'paste'.tr, onTap: _paste),
                      const SizedBox(width: 6),
                      _MiniAction(icon: Icons.qr_code_scanner_rounded, label: 'scan'.tr, onTap: _scan),
                      const SizedBox(width: 6),
                      Tooltip(message: 'address_book'.tr, child: _MiniAction(icon: Icons.contacts_outlined, label: '', onTap: _pick)),
                    ]),
                    child: TextField(
                      controller: _recipient,
                      autocorrect: false,
                      style: const TextStyle(fontFamily: kMono, fontSize: 13.5),
                      decoration: InputDecoration(hintText: 'recipient_hint'.tr),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  RecipientNote(_recipient.text),
                  gap16,
                  JzField(
                    label: 'amount'.tr,
                    trailing: Obx(() => Text('${'balance'.tr}: ${prettyAmount(_wallet.balance.value)} ${AppConfig.unit}', style: TextStyle(fontSize: 12, color: c.faint, fontFamily: kMono, fontFeatures: kTabular))),
                    child: TextField(
                      controller: _amount,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      style: const TextStyle(fontFamily: kMono, fontSize: 18, fontWeight: FontWeight.w600),
                      decoration: InputDecoration(
                        hintText: '0.00',
                        suffixIcon: Padding(
                          padding: const EdgeInsetsDirectional.only(end: 12),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Text(AppConfig.unit, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.muted)),
                          ]),
                        ),
                      ),
                      onChanged: (_) => setState(() => _pct = null),   // typed by hand: no share is selected any more
                    ),
                  ),
                  gap8,
                  AmountPercentPicker(percent: _pct, onChanged: _applyPercent),
                  gap16,
                  Row(children: [
                    Expanded(
                      child: JzField(
                        label: 'fee'.tr,
                        child: TextField(
                          controller: _fee,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          style: const TextStyle(fontFamily: kMono, fontSize: 14),
                          decoration: InputDecoration(suffixText: AppConfig.unit),
                          // a chosen share is of the balance minus the fee: follow the fee
                          onChanged: (_) {
                            if (_pct != null) _applyPercent(_pct!);
                          },
                        ),
                      ),
                    ),
                  ]),
                  gap16,
                  JzField(
                    label: 'memo'.tr,
                    trailing: Text('$bytes / ${AppConfig.maxMemo} B', style: TextStyle(fontSize: 11.5, color: bytes > AppConfig.maxMemo ? c.danger : c.faint, fontFamily: kMono, fontFeatures: kTabular)),
                    child: TextField(
                      controller: _memo,
                      maxLines: 2,
                      minLines: 1,
                      decoration: const InputDecoration(hintText: '—'),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ]),
              ),
              gap16,
              JzPrimaryButton(label: _busy ? 'signing'.tr : 'review'.tr, icon: Icons.arrow_forward_rounded, busy: _busy, onPressed: _busy ? null : _review),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniAction extends StatelessWidget {
  const _MiniAction({required this.label, required this.onTap, this.icon});
  final String label;
  final IconData? icon;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = JzColors.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(color: c.accentWeak, borderRadius: BorderRadius.circular(6)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 13, color: c.accent), if (label.isNotEmpty) const SizedBox(width: 4)],
          if (label.isNotEmpty) Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: c.accent)),
        ]),
      ),
    );
  }
}
