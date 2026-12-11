import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:get/get.dart';

import '../../app/routes/app_routes.dart';
import '../../core/config/app_config.dart';
import '../../core/contacts/address_book.dart';
import '../../core/theme/jz_tokens.dart';
import '../../core/ui/jz.dart';
import '../../core/update/update_widgets.dart';
import '../../core/utils/format.dart';
import '../contacts/contacts_page.dart';
import '../send/qr_scan_page.dart';
import '../send/send_page.dart';
import '../tokens/token_send_page.dart';
import '../wallet/wallet_controller.dart';

/// Wallet tab — the explorer's wallet home, on a phone: the hero (balance, address, nonce, live), three actions
/// (Send · Receive · Scan) and the tabs Activity · Tokens · Validator (`.wtabs`).
class WalletHome extends StatefulWidget {
  const WalletHome({super.key});
  @override
  State<WalletHome> createState() => _WalletHomeState();
}

class _WalletHomeState extends State<WalletHome> {
  int _tab = 0;

  Future<void> _scan() async {
    final code = await Get.to<String>(() => const QrScanPage());
    if (code == null) return;
    final a = extractAddress(code);
    if (a == null) return jzToast('invalid_recipient'.tr, error: true);
    Get.to<void>(() => SendPage(initialRecipient: a, initialAmount: _amountFrom(code)));
  }

  /// `janzeer:pay?…&amount=…` / `…?amount=…` — the request-amount form the receive screen and the payment layer use.
  String? _amountFrom(String code) => RegExp(r'[?&]amount=([0-9.]+)').firstMatch(code)?.group(1);

  @override
  Widget build(BuildContext context) {
    final w = Get.find<WalletController>();
    return RefreshIndicator(
      onRefresh: w.reload,
      child: ListView(
        padding: const EdgeInsets.all(JzSpace.s4),
        children: [
          const UpdateBanner(),
          _Hero(w: w),
          gap12,
          Row(children: [
            Expanded(child: JzActionTile(icon: Icons.north_east_rounded, label: 'send'.tr, primary: true, onTap: () => Get.toNamed(Routes.send))),
            const SizedBox(width: JzSpace.s3),
            Expanded(child: JzActionTile(icon: Icons.south_west_rounded, label: 'receive'.tr, onTap: () => Get.toNamed(Routes.receive))),
            const SizedBox(width: JzSpace.s3),
            Expanded(child: JzActionTile(icon: Icons.qr_code_scanner_rounded, label: 'scan'.tr, onTap: _scan)),
          ]),
          Obx(() => w.hasFaucet.value ? Padding(padding: const EdgeInsets.only(top: JzSpace.s3), child: _FaucetButton(w: w)) : const SizedBox.shrink()),
          gap16,
          JzCard(
            padding: EdgeInsets.zero,
            child: Column(children: [
              JzTabs(
                tabs: [
                  (Icons.receipt_long_outlined, 'activity'.tr),
                  if (AppConfig.tokensEnabled) (Icons.toll_outlined, 'tokens'.tr),
                  (Icons.bolt_outlined, 'validator'.tr),
                ],
                index: _tab,
                onChanged: (i) => setState(() => _tab = i),
              ),
              switch (_tab) {
                0 => const _ActivityPanel(),
                1 when AppConfig.tokensEnabled => _TokensPanel(w: w),
                _ => _ValidatorPanel(w: w),
              },
            ]),
          ),
        ],
      ),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.w});
  final WalletController w;

  @override
  Widget build(BuildContext context) {
    final c = JzColors.of(context);
    return JzCard(
      hero: true,
      padding: const EdgeInsets.all(JzSpace.s5),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          JzStatLabel('balance'.tr),
          const SizedBox(width: 6),
          Obx(() => InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: w.toggleHideBalance,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(w.hideBalance.value ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18, color: c.muted),
                ),
              )),
          const Spacer(),
          Obx(() => w.loading.value
              ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.muted))
              : InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: w.reload,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.circle, size: 7, color: c.ok),
                      const SizedBox(width: 6),
                      Text('refresh'.tr, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.muted)),
                    ]),
                  ),
                )),
        ]),
        gap8,
        Obx(() => JzAmount(w.hideBalance.value ? '••••••' : prettyAmount(w.balance.value), unit: AppConfig.unit, size: 34)),
        gap4,
        Text('balance_hint'.tr, style: TextStyle(fontSize: 12, color: c.faint)),
        gap16,
        Row(children: [
          Expanded(child: Align(alignment: AlignmentDirectional.centerStart, child: Obx(() => JzAddressPill(w.address.value)))),
          const SizedBox(width: 12),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            JzStatLabel('next_nonce'.tr),
            Obx(() => Text('${w.nonce.value}', style: TextStyle(fontFamily: kMono, fontFeatures: kTabular, fontSize: 16, fontWeight: FontWeight.w700, color: c.text))),
          ]),
        ]),
      ]),
    );
  }
}

class _FaucetButton extends StatelessWidget {
  const _FaucetButton({required this.w});
  final WalletController w;
  @override
  Widget build(BuildContext context) => JzGhostButton(
        label: 'faucet'.tr,
        icon: Icons.water_drop_outlined,
        onPressed: () async {
          try {
            final hash = await w.requestFaucet();
            jzToast('faucet_sent'.trParams({'hash': '${hash.substring(0, 12)}…'}));
            await w.reload();
          } catch (e) {
            jzToast(e.toString().replaceFirst('Exception: ', ''), error: true);
          }
        },
      );
}

/// This wallet's activity: pending (mempool) transfers first, then confirmed, 10 at a time with "load more".
class _ActivityPanel extends StatefulWidget {
  const _ActivityPanel();
  @override
  State<_ActivityPanel> createState() => _ActivityPanelState();
}

class _ActivityPanelState extends State<_ActivityPanel> {
  final _w = Get.find<WalletController>();
  final List<Map<String, dynamic>> _pending = [];
  final List<Map<String, dynamic>> _confirmed = [];   // transfers + block rewards, newest first
  int _page = 0;          // transfers page
  int _rewardPage = 0;    // rewards page
  bool _hasMoreRewards = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = false;
  String _error = '';
  int _filter = 0; // 0 all · 1 transfers · 2 rewards (a validator's rewards would otherwise bury its transfers)

  Worker? _tick;

  @override
  void initState() {
    super.initState();
    _initialLoad();
    _tick = ever(_w.activityTick, (_) => _initialLoad(quiet: true));
  }

  @override
  void dispose() {
    _tick?.dispose();
    super.dispose();
  }

  Future<void> _initialLoad({bool quiet = false}) async {
    if (!mounted) return;
    setState(() {
      _loading = !quiet && (_pending.isEmpty && _confirmed.isEmpty);   // skeleton only on the first load
      _error = '';
    });
    try {
      final results = await Future.wait([
        _w.myTransfers(unconfirmed: true, size: 20),
        _w.myTransfers(page: 0, size: 10),
        _w.myRewards(page: 0, size: 10),
      ]);
      _pending
        ..clear()
        ..addAll(((results[0]['list'] as List?) ?? const []).cast<Map<String, dynamic>>());
      _confirmed
        ..clear()
        ..addAll(((results[1]['list'] as List?) ?? const []).cast<Map<String, dynamic>>())
        ..addAll(((results[2]['list'] as List?) ?? const []).cast<Map<String, dynamic>>());
      _sortConfirmed();
      _page = 0;
      _rewardPage = 0;
      _hasMore = ((results[1]['totalPages'] as num?)?.toInt() ?? 0) > 1;
      _hasMoreRewards = ((results[2]['totalPages'] as num?)?.toInt() ?? 0) > 1;
    } catch (e) {
      _error = e.toString().replaceFirst('Exception: ', '');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Newest first across both kinds (the node pages each kind separately).
  void _sortConfirmed() {
    num ts(Map<String, dynamic> t) => num.tryParse('${t['timestamp'] ?? 0}') ?? 0;
    _confirmed.sort((a, b) => ts(b).compareTo(ts(a)));
  }

  static bool _isReward(Map<String, dynamic> tx) => tx.containsKey('reward');

  Future<void> _loadMore() async {
    if (_loadingMore || !(_hasMore || _hasMoreRewards)) return;
    setState(() => _loadingMore = true);
    try {
      final futures = <Future<Map<String, dynamic>>>[
        if (_hasMore) _w.myTransfers(page: _page + 1, size: 10),
        if (_hasMoreRewards) _w.myRewards(page: _rewardPage + 1, size: 10),
      ];
      final results = await Future.wait(futures);
      var i = 0;
      if (_hasMore) {
        final r = results[i++];
        _confirmed.addAll(((r['list'] as List?) ?? const []).cast<Map<String, dynamic>>());
        _page += 1;
        _hasMore = _page + 1 < ((r['totalPages'] as num?)?.toInt() ?? 0);
      }
      if (_hasMoreRewards) {
        final r = results[i];
        _confirmed.addAll(((r['list'] as List?) ?? const []).cast<Map<String, dynamic>>());
        _rewardPage += 1;
        _hasMoreRewards = _rewardPage + 1 < ((r['totalPages'] as num?)?.toInt() ?? 0);
      }
      _sortConfirmed();
    } catch (_) {
      // keep what we have
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  /// Pending + outgoing + the node reports the nonce (0.1.0+) → "Speed up": the same transfer, a higher fee.
  Future<void> _speedUp(Map<String, dynamic> tx) async {
    final oldFee = double.tryParse('${tx['fee']}') ?? 0.01;
    final suggested = (oldFee * 2 > oldFee + 0.01 ? oldFee * 2 : oldFee + 0.01);
    final feeCtl = TextEditingController(text: suggested.toStringAsFixed(2));
    final c = JzColors.of(context);
    final fee = await showJzSheet<String>(
      context,
      title: 'speed_up'.tr,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Text('speed_up_note'.tr, style: TextStyle(fontSize: 13.5, color: c.muted, height: 1.45)),
        gap16,
        JzField(
          label: '${'new_fee'.tr} (${AppConfig.unit})',
          child: TextField(
            controller: feeCtl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            style: const TextStyle(fontFamily: kMono),
            decoration: InputDecoration(helperText: '${'current_fee'.tr}: ${tx['fee']}'),
          ),
        ),
        gap16,
        JzPrimaryButton(label: 'speed_up_confirm'.tr, icon: Icons.speed, onPressed: () => Get.back<String>(result: feeCtl.text.trim())),
      ]),
    );
    if (fee == null || fee.isEmpty) return;
    try {
      await _w.speedUpTransfer(tx, fee);
      jzToast('speed_up_sent'.tr);
      await _initialLoad();
    } catch (e) {
      jzToast('$e', error: true);
    }
  }

  /// Block height for a confirmed tx: from the payload when a node sends it, otherwise one `blocks/main/{hash}` read.
  /// The node's transfer/reward responses carry only `blockHash`, so 1.2.6 showed "Height —" on every transaction.
  Widget _heightRow(Map<String, dynamic> tx) {
    if (tx['blockHeight'] != null) return JzKv('height'.tr, '${tx['blockHeight']}', mono: true);
    final hash = '${tx['blockHash'] ?? ''}';
    if (hash.isEmpty) return JzKv('height'.tr, '—', mono: true);
    return FutureBuilder<Map<String, dynamic>?>(
      future: _w.blockByHash(hash).catchError((_) => null),
      builder: (_, snap) {
        if (snap.connectionState != ConnectionState.done) return JzKv('height'.tr, '…', mono: true);
        final h = snap.data?['height'];
        return JzKv('height'.tr, h == null ? '—' : '$h', mono: true);
      },
    );
  }

  /// The top of a detail sheet: a round direction icon, the amount with the date under it, the status tag.
  Widget _detailHead({required IconData icon, required Color tone, required Color toneWeak, required String amount, required Color amountColor, required String tag, required JzTagKind kind, dynamic timestamp}) {
    final c = JzColors.of(context);
    final date = timestamp == null ? '' : formatDateTime(timestamp);
    return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
      Container(width: 44, height: 44, decoration: BoxDecoration(color: toneWeak, shape: BoxShape.circle), child: Icon(icon, size: 22, color: tone)),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          // sign, digits and unit stay in reading order in Arabic too ("+2,000 JNZ", not "JNZ 2,000+")
          FittedBox(fit: BoxFit.scaleDown, alignment: AlignmentDirectional.centerStart, child: Directionality(textDirection: TextDirection.ltr, child: JzAmount(amount, unit: AppConfig.unit, size: 26, color: amountColor))),
          if (date.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: Text(date, style: TextStyle(fontSize: 12.5, color: c.muted, fontFamily: kMono))),
        ]),
      ),
      const SizedBox(width: 10),
      JzTag(tag, kind: kind),
    ]);
  }

  void _openExplorer(String path) => launchUrl(Uri.parse('${AppConfig.explorerUrl}$path'), mode: LaunchMode.externalApplication);

  void _rewardDetail(Map<String, dynamic> tx) {
    final c = JzColors.of(context);
    final hash = '${tx['hash'] ?? ''}';
    final block = '${tx['blockHash'] ?? ''}';
    showJzSheet<void>(
      context,
      title: 'block_reward'.tr,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _detailHead(
            icon: Icons.workspace_premium_rounded, tone: c.ok, toneWeak: c.okWeak,
            amount: '+${prettyAmount('${tx['reward'] ?? '0'}')}', amountColor: c.ok,
            tag: 'confirmed'.tr, kind: JzTagKind.ok, timestamp: tx['timestamp']),
        gap12,
        Text('block_reward_note'.tr, style: TextStyle(fontSize: 13, color: c.muted, height: 1.45)),
        gap12,
        JzKvGroup(children: [
          if (block.isNotEmpty) JzKvCopy('block'.tr, block, onOpen: () => _openExplorer('/block/$block')),
          _heightRow(tx),
          if (hash.isNotEmpty) JzKvCopy('tx_hash'.tr, hash, onOpen: () => _openExplorer('/tx/$hash')),
        ]),
        gap16,
        JzGhostButton(label: 'done'.tr, onPressed: () => Get.back<void>()),
      ]),
    );
  }

  void _detail(Map<String, dynamic> tx, bool pending) {
    if (_isReward(tx)) return _rewardDetail(tx);
    final me = _w.address.value;
    final outgoing = tx['senderAddress'] == me;
    final c = JzColors.of(context);
    final other = '${outgoing ? tx['recipientAddress'] : tx['senderAddress']}';
    final hash = '${tx['hash'] ?? ''}';
    final block = '${tx['blockHash'] ?? ''}';
    final memo = '${tx['data'] ?? ''}';
    final book = Get.find<AddressBook>();
    showJzSheet<void>(
      context,
      title: outgoing ? 'send'.tr : 'receive'.tr,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _detailHead(
            icon: pending ? Icons.hourglass_top_rounded : (outgoing ? Icons.north_east_rounded : Icons.south_west_rounded),
            tone: pending ? c.pending : (outgoing ? c.accent : c.ok),
            toneWeak: pending ? c.pendingWeak : (outgoing ? c.accentWeak : c.okWeak),
            amount: '${outgoing ? '−' : '+'}${prettyAmount('${tx['amount'] ?? '0'}')}', amountColor: outgoing ? c.text : c.ok,
            tag: pending ? 'pending'.tr : 'confirmed'.tr, kind: pending ? JzTagKind.pending : JzTagKind.ok, timestamp: tx['timestamp']),
        gap16,
        JzKvGroup(children: [
          if (book.nameOf(other) != null) JzKv('contact_name'.tr, book.nameOf(other)!),
          JzKvCopy(outgoing ? 'recipient'.tr : 'sender'.tr, other, onOpen: () => _openExplorer('/address/$other')),
          JzKv('fee'.tr, '\u2066${tx['fee'] ?? ''} ${AppConfig.unit}\u2069', mono: true),
          if (tx['nonce'] != null) JzKv('nonce'.tr, '${tx['nonce']}', mono: true),
          if (!pending && block.isNotEmpty) JzKvCopy('block'.tr, block, onOpen: () => _openExplorer('/block/$block')),
          if (!pending) _heightRow(tx),
          if (hash.isNotEmpty) JzKvCopy('tx_hash'.tr, hash, onOpen: () => _openExplorer('/tx/$hash')),
        ]),
        if (memo.isNotEmpty) ...[
          gap12,
          Container(
            decoration: BoxDecoration(color: c.surface2, borderRadius: JzRadius.rMd, border: Border.all(color: c.border)),
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text('memo_label'.tr, style: TextStyle(color: c.muted, fontSize: 12.5)),
              const SizedBox(height: 4),
              SelectableText(memo, style: TextStyle(color: c.text, fontSize: 14, height: 1.4)),
            ]),
          ),
        ],
        gap16,
        if (pending && outgoing && tx['nonce'] != null)
          JzPrimaryButton(
              label: 'speed_up'.tr,
              icon: Icons.speed,
              onPressed: () {
                Get.back<void>();
                _speedUp(tx);
              })
        else
          JzGhostButton(label: 'done'.tr, onPressed: () => Get.back<void>()),
        if (book.nameOf(other) == null && extractAddress(other) == other) ...[
          gap8,
          JzGhostButton(
              label: 'save_to_address_book'.tr,
              icon: Icons.person_add_alt_1_outlined,
              onPressed: () {
                Get.back<void>();
                editContact(context, address: other, lockAddress: true);
              }),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = JzColors.of(context);
    if (_loading) {
      return const Padding(padding: EdgeInsets.all(12), child: JzSkeletonList());
    }
    final me = _w.address.value;
    final all = [..._pending, ..._confirmed];
    final items = switch (_filter) { 1 => all.where((t) => !_isReward(t)).toList(), 2 => all.where(_isReward).toList(), _ => all };
    final chips = Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      child: Row(children: [
        for (final (i, key) in ['filter_all', 'filter_transfers', 'filter_rewards'].indexed) ...[
          if (i > 0) const SizedBox(width: 6),
          _FilterChip(label: key.tr, on: _filter == i, onTap: () => setState(() => _filter = i)),
        ],
      ]),
    );
    if (_error.isNotEmpty) {
      return JzEmpty(
        icon: Icons.cloud_off_outlined,
        text: _error,
        action: JzGhostButton(label: 'refresh'.tr, icon: Icons.refresh, expand: false, onPressed: _initialLoad),
      );
    }
    if (all.isEmpty) return JzEmpty(icon: Icons.receipt_long_outlined, text: 'no_transfers'.tr);
    return Column(children: [
      chips,
      if (items.isEmpty) JzEmpty(icon: Icons.filter_list_off_rounded, text: 'no_transfers'.tr),
      for (var i = 0; i < items.length; i++) ...[
        if (i > 0) Divider(height: 1, color: c.border),
        _TxRow(items[i], me: me, pending: _pending.contains(items[i]), onTap: () => _detail(items[i], _pending.contains(items[i]))),
      ],
      if (_hasMore || _hasMoreRewards)
        Padding(
          padding: const EdgeInsets.all(10),
          child: TextButton.icon(
            onPressed: _loadingMore ? null : _loadMore,
            icon: _loadingMore ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.expand_more, size: 18),
            label: Text('load_more'.tr),
          ),
        ),
    ]);
  }
}

class _TxRow extends StatelessWidget {
  const _TxRow(this.tx, {required this.me, required this.pending, required this.onTap});
  final Map<String, dynamic> tx;
  final String me;
  final bool pending;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = JzColors.of(context);
    final reward = tx.containsKey('reward');
    final outgoing = !reward && tx['senderAddress'] == me;
    final counterparty = reward ? tx['blockHash'] : (outgoing ? tx['recipientAddress'] : tx['senderAddress']);
    final amount = reward ? tx['reward'] : tx['amount'];
    // rewards are not payments: accent tone + a tag, so a validator's 800 rewards a day never look like receipts
    // a sent transfer is red — amount, sign and arrow — as a received one is green (owner, 2026-11-11; it was neutral grey)
    final tone = pending ? c.pending : (reward ? c.accent : (outgoing ? c.danger : c.ok));
    final disc = pending ? c.pendingWeak : (reward ? c.accentWeak : (outgoing ? c.dangerWeak : c.okWeak));
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(shape: BoxShape.circle, color: disc),
            child: Icon(pending ? Icons.hourglass_top_rounded : (reward ? Icons.workspace_premium_rounded : (outgoing ? Icons.north_east_rounded : Icons.south_west_rounded)), size: 18, color: pending ? c.pending : (outgoing ? c.danger : c.ok)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Text(reward ? 'block_reward'.tr : (outgoing ? 'send'.tr : 'receive'.tr), style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.text)),
                if (reward) ...[const SizedBox(width: 6), JzTag('reward'.tr, kind: JzTagKind.accent)],
              ]),
              const SizedBox(height: 2),
              Row(children: [
                if (reward) Text('${'block'.tr} ', style: TextStyle(fontSize: 12, color: c.faint)),
                // a saved name reads better than a hash; the address stays one tap away in the detail sheet
                if (reward)
                  JzMono(shortHash('${counterparty ?? ''}', head: 8, tail: 6), size: 12)
                else
                  Flexible(
                    child: Obx(() {
                      final name = Get.find<AddressBook>().nameOf('${counterparty ?? ''}');
                      return name != null
                          ? Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: c.muted, fontWeight: FontWeight.w600))
                          : JzMono(shortHash('${counterparty ?? ''}', head: 8, tail: 6), size: 12);
                    }),
                  ),
              ]),
            ]),
          ),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Obx(() => Text(Get.find<WalletController>().hideBalance.value ? '••••' : '${outgoing ? '−' : '+'}${prettyAmount('${amount ?? '0'}')}',
                style: TextStyle(fontFamily: kMono, fontFeatures: kTabular, fontSize: 14, fontWeight: FontWeight.w700, color: tone))),
            const SizedBox(height: 3),
            Row(mainAxisSize: MainAxisSize.min, children: [
              if (pending) ...[JzTag('pending'.tr, kind: JzTagKind.pending), const SizedBox(width: 6)],
              Text(timeAgo(tx['timestamp']), style: TextStyle(fontSize: 11.5, color: c.faint)),
            ]),
          ]),
        ]),
      ),
    );
  }
}

/// Tokens tab: the JZT-1 balances this address holds + "Manage" → the token operations page.
class _TokensPanel extends StatelessWidget {
  const _TokensPanel({required this.w});
  final WalletController w;
  @override
  Widget build(BuildContext context) {
    final c = JzColors.of(context);
    return Obx(() {
      final list = w.tokenBalances;
      return Column(children: [
        if (list.isEmpty)
          JzEmpty(icon: Icons.toll_outlined, text: 'no_tokens'.tr)
        else
          for (var i = 0; i < list.length; i++) ...[
            if (i > 0) Divider(height: 1, color: c.border),
            InkWell(
              onTap: () => _tokenSheet(context, list[i]),
              child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(children: [
                Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: c.accentWeak),
                  child: Text('${list[i]['symbol'] ?? '?'}'.substring(0, 1), style: TextStyle(fontWeight: FontWeight.w800, color: c.accent)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${list[i]['name'] ?? list[i]['symbol'] ?? ''}', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.text)),
                    JzMono(shortHash('${list[i]['tokenId'] ?? ''}', head: 8, tail: 6), size: 11.5),
                  ]),
                ),
                JzAmount(w.hideBalance.value ? '••••' : formatToken('${list[i]['balance'] ?? '0'}', (list[i]['decimals'] as num?)?.toInt() ?? 0), unit: '${list[i]['symbol'] ?? ''}', size: 15),
                const SizedBox(width: 6),
                Icon(Icons.chevron_right_rounded, size: 18, color: c.faint),
              ]),
              ),
            ),
          ],
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Row(children: [
            Expanded(child: JzGhostButton(label: 'tk_send'.tr, icon: Icons.north_east_rounded, onPressed: list.isEmpty ? null : () => Get.toNamed(Routes.tokenSend))),
            const SizedBox(width: 10),
            Expanded(child: JzGhostButton(label: 'receive'.tr, icon: Icons.south_west_rounded, onPressed: () => Get.toNamed(Routes.receive))),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('tokens_sub'.tr, style: TextStyle(fontSize: 12.5, color: c.faint)),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                onPressed: () => Get.toNamed(Routes.tokens),
                icon: Icon(Icons.tune, size: 15, color: c.muted),
                label: Text('tk_issuer_tools'.tr, style: TextStyle(fontSize: 12, color: c.muted)),
              ),
            ),
          ]),
        ),
      ]);
    });
  }

  /// One token: balance, the full id (copy · explorer), Send this token, Receive.
  void _tokenSheet(BuildContext context, Map<String, dynamic> t) {
    final c = JzColors.of(context);
    final id = '${t['tokenId'] ?? ''}';
    final decimals = (t['decimals'] as num?)?.toInt() ?? 0;
    showJzSheet<void>(
      context,
      title: '${t['name'] ?? t['symbol'] ?? ''}',
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Obx(() => JzAmount(w.hideBalance.value ? '••••' : formatToken('${t['balance'] ?? '0'}', decimals), unit: '${t['symbol'] ?? ''}', size: 26)),
          const Spacer(),
          JzTag('${t['symbol'] ?? ''}', kind: JzTagKind.accent),
        ]),
        gap12,
        Divider(color: c.border),
        JzKvCopy('tk_token_id'.tr, id, onOpen: () => launchUrl(Uri.parse('${AppConfig.explorerUrl}/tokens/$id'), mode: LaunchMode.externalApplication)),
        JzKv('tk_decimals'.tr, '$decimals', mono: true),
        gap8,
        Text('tk_receive_note'.tr, style: TextStyle(fontSize: 12.5, color: c.faint, height: 1.4)),
        gap16,
        JzPrimaryButton(
            label: 'tk_send'.tr,
            icon: Icons.north_east_rounded,
            onPressed: () {
              Get.back<void>();
              Get.to<void>(() => TokenSendPage(initialTokenId: id));
            }),
        gap8,
        JzGhostButton(
            label: 'receive'.tr,
            icon: Icons.south_west_rounded,
            onPressed: () {
              Get.back<void>();
              Get.toNamed(Routes.receive);
            }),
      ]),
    );
  }
}

/// Activity filter chip (All · Transfers · Rewards).
class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.on, required this.onTap});
  final String label;
  final bool on;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = JzColors.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: on ? c.accentWeak : c.surface2,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: on ? c.accent.withValues(alpha: 0.35) : c.border),
        ),
        child: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: on ? c.accent : c.muted)),
      ),
    );
  }
}

/// Validator tab: the validators THIS address registered and whether they are producing (read from the node on
/// every refresh — the tab used to be a static text, so a registration left no trace; owner, 2026-10-01), plus
/// the way to the register/exit page.
class _ValidatorPanel extends StatelessWidget {
  const _ValidatorPanel({required this.w});
  final WalletController w;
  @override
  Widget build(BuildContext context) {
    final c = JzColors.of(context);
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Obx(() {
        final mine = w.myValidators.value;
        final has = mine != null && mine.isNotEmpty;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(width: 36, height: 36, decoration: BoxDecoration(shape: BoxShape.circle, color: has ? c.okWeak : c.accentWeak), child: Icon(Icons.bolt, color: has ? c.ok : c.accent, size: 20)),
            const SizedBox(width: 12),
            Expanded(
                child: Text(mine == null ? 'validator_status'.tr : (has ? 'validator_yes'.tr : 'validator_none'.tr),
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text))),
          ]),
          gap8,
          if (has)
            for (final v in mine) ...[
              Row(children: [
                Expanded(child: JzMono(shortHash('${v['nodeKey']}', head: 10, tail: 8), size: 12.5)),
                JzTag(v['active'] == true ? 'validator_active'.tr : 'validator_waiting'.tr,
                    kind: v['active'] == true ? JzTagKind.ok : JzTagKind.pending, icon: Icons.circle),
              ]),
              gap4,
              Text(v['active'] == true ? 'validator_active_sub'.tr : 'validator_waiting_sub'.tr, style: TextStyle(fontSize: 12, color: c.faint, height: 1.4)),
              gap8,
            ]
          else ...[
            Text('validator_sub'.tr, style: TextStyle(fontSize: 13, color: c.muted, height: 1.45)),
            gap4,
            Text('${'deposit'.tr}: ${AppConfig.promoterDeposit} ${AppConfig.unit} · ${'non_refundable'.tr}', style: TextStyle(fontSize: 12, color: c.faint)),
            gap12,
          ],
          JzGhostButton(label: 'manage'.tr, icon: Icons.tune, onPressed: () => Get.toNamed(Routes.validator)),
        ]);
      }),
    );
  }
}
