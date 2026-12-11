import 'dart:async';

import 'package:flutter/foundation.dart' show compute;
import 'package:get/get.dart';

import 'package:janzeer_sdk/crypto.dart' as jc;
import 'package:janzeer_sdk/janzeer_sdk.dart' show JanzeerClient, JanzeerException, JsonNumber, NonceMismatchException;
import 'package:janzeer_sdk/vault.dart';

import '../../core/config/app_config.dart';
import '../../core/contacts/address_book.dart';
import '../../core/storage/secure_store.dart';

/// `compute()` entry point: private key (hex) → `{priv, pub, address}`.
Map<String, String> accountFromPrivateKeyIsolate(String privHex) {
  final a = jc.accountFromPrivateKey(privHex);
  return {'priv': a.privHex, 'pub': a.pubHex, 'address': a.address};
}

/// What a vault holds when the recovery phrase is NOT kept on the device: the private key behind this prefix.
const String kPrivVaultPrefix = 'priv:';

/// A parsed SDK payload as plain Dart, WITHOUT losing digits: an integer that does not fit a Dart int (a token balance,
/// supply or cap in base units — 18 decimals pass 2^63 at 9.22 tokens) stays a decimal STRING. The SDK's `toPlainNumbers`
/// turned it into a double, which printed as "1e+21" and broke every balance check (review 2026-11-11). Fractions stay
/// doubles and ordinary integers stay ints, as the views expect.
Object? plainJson(Object? v) {
  if (v is JsonNumber) {
    final s = v.toDecimalString();
    if (!s.contains('.')) {
      final b = BigInt.parse(s);
      return b.isValidInt ? b.toInt() : s;
    }
    return double.parse(s);
  }
  if (v is List<Object?>) return v.map(plainJson).toList();
  if (v is Map<String, Object?>) return v.map((k, x) => MapEntry(k, plainJson(x)));
  return v;
}

/// The wallet's core state + actions. Non-custodial: the mnemonic/private key live only in memory while
/// unlocked; only the password-encrypted vault is persisted. Mirrors j_frontend/src/store/WalletStore.js.
///
/// The recovery phrase stays on the device only when the user asks for it at create/import (owner, 2026-10-05):
/// by default the vault seals the private key alone, so the app can sign but can never show the phrase again.
///
/// Crypto and node transport come from `janzeer_sdk` (the official SDK; the app used to carry its own copies).
/// Screens still consume the raw JSON shapes (`Map`s with numbers), so the reads go through [_map], which turns
/// the SDK's lossless tree back into `jsonDecode` values; the typed client methods are the way forward.
class WalletController extends GetxController {
  late JanzeerClient _api;

  final RxBool hasVault = false.obs;
  final RxBool unlocked = false.obs;
  final RxString address = ''.obs;
  String _pub = '';
  String _priv = '';

  final RxString balance = '0'.obs;
  final RxInt nonce = 0.obs;
  final RxBool loading = false.obs;

  // Multi-asset: token balances joined with their definitions ({ tokenId, symbol, name, decimals, balance }),
  // and the token registry (definitions) for the mint/burn/transfer token picker.
  final RxList<Map<String, dynamic>> tokenBalances = <Map<String, dynamic>>[].obs;
  final RxList<Map<String, dynamic>> tokens = <Map<String, dynamic>>[].obs;

  /// Validators registered BY this wallet address: { nodeKey, active } — `active` = in the current epoch's producer
  /// set. `null` until the first successful read, so the Validator tab can tell "none" from "not loaded yet".
  final Rxn<List<Map<String, dynamic>>> myValidators = Rxn<List<Map<String, dynamic>>>();

  /// True when the vault holds the recovery phrase (Settings → Backup can show it after the password).
  final RxBool phraseStored = false.obs;

  /// Shown once after creation so the user can write it down; cleared on confirm.
  String? backupMnemonic;

  /// The node's `consensus.network-id` (GET info) — signed into every transaction, so the same app works on the
  /// mainnet ("janzeer") and on a testnet ("janzeer-testnet"). Falls back to [AppConfig.networkId] on an older node.
  final networkId = AppConfig.networkId.obs;

  /// null = not asked yet, true = the node answered `/info`, false = it did not. The network id above is only trusted
  /// while this is true: Settings shows "unreachable" otherwise, and nothing is signed.
  final Rx<bool?> nodeReachable = Rx<bool?>(null);

  /// True when the node runs a testnet faucet (`POST /api/v1/faucet`).
  final hasFaucet = false.obs;

  /// Bumped by every reload (pull-to-refresh, after a send/speed-up) — the activity list re-fetches on it. The
  /// list used to load once and only refresh on a screen change (owner, 2026-09-24).
  final activityTick = 0.obs;

  /// Privacy eye: balance and amounts rendered as •••• everywhere.
  final hideBalance = SecureStore.hideBalance.obs;
  void toggleHideBalance() {
    hideBalance.value = !hideBalance.value;
    SecureStore.hideBalance = hideBalance.value;
  }

  @override
  void onInit() {
    super.onInit();
    _api = _client();
    hasVault.value = SecureStore.vault != null;
    address.value = SecureStore.address;
    phraseStored.value = hasVault.value && SecureStore.phraseStored;
    _loadNodeInfo();
  }

  /// Rebuild the API client after the node URL changes (Settings).
  void rebuildApi() {
    _api.close();
    _api = _client();
    _loadNodeInfo();
  }

  Future<void> _loadNodeInfo() async {
    try {
      final info = await _api.info();
      networkId.value = info.networkId;
      hasFaucet.value = info.faucet;
      nodeReachable.value = true;
    } catch (_) {
      nodeReachable.value = false;
      hasFaucet.value = false;
    }
  }

  /// Before signing: the network id must come from the node this wallet talks to. After a failed `/info` the id used to
  /// fall back to mainnet for the rest of the session, so a wallet pointed at a testnet node signed mainnet-valid
  /// transactions and handed them to that node (review 2026-11-11). Ask again; refuse when the node stays silent.
  Future<void> _ensureNetwork() async {
    if (nodeReachable.value == true) return;
    await _loadNodeInfo();
    if (nodeReachable.value != true) throw 'node_unreachable'.tr;
  }

  /// Testnet faucet drip to this wallet's address; returns the transfer hash.
  Future<String> requestFaucet() async {
    final res = await _guard(() => _api.post('faucet', {'address': address.value}).then(plainJson));
    return (res as Map)['hash'] as String;
  }

  // Bounded timeout: a wrong/unreachable node URL must surface in seconds, not hang the spinner. (wallet freeze fix)
  static JanzeerClient _client() => JanzeerClient(SecureStore.nodeUrl, timeout: const Duration(seconds: 15));

  /// Run a node call; SDK exceptions become plain `Exception(message)` so the screens' `replaceFirst('Exception: ', '')`
  /// keeps showing the node's text (typed handling can move into the screens later).
  Future<T> _guard<T>(Future<T> Function() f) async {
    try {
      return await f();
    } on JanzeerException catch (e) {
      throw Exception(e.message);
    }
  }

  /// A paged/object payload in the legacy `jsonDecode` shape (`total`, `list`, …); `empty` for a 404.
  Future<Map<String, dynamic>> _map(String path, {Map<String, Object?>? query, Map<String, dynamic> empty = const {'total': 0, 'list': []}}) =>
      _guard(() async {
        final v = await _api.get(path, query: query, notFound: null);
        return v == null ? Map<String, dynamic>.from(empty) : Map<String, dynamic>.from(plainJson(v) as Map);
      });

  /// Apply a derived account. Keys come back from the derivation isolate as a plain {priv,pub,address} map.
  void _setAccount(Map<String, String> a) {
    address.value = a['address']!;
    _pub = a['pub']!;
    _priv = a['priv']!;
    unlocked.value = true;
  }

  /// The unlocked account for the app-lock cache (see SecureStore.cachedKeys); null while locked.
  Map<String, String>? sessionKeys() =>
      unlocked.value ? {'priv': _priv, 'pub': _pub, 'address': address.value} : null;

  /// Instant unlock from the app-lock cache: no vault decryption, no derivation.
  void restoreSession(Map<String, String> keys) {
    _setAccount(keys);
    unawaited(reload());
  }

  /// Seal the wallet under [password]. Derivation (PBKDF2-SHA512 + EC) and the vault's 250k-round PBKDF2 run on
  /// background isolates so the UI thread and its button spinner stay responsive. When the phrase is kept, the two
  /// run side by side; when it is not, the vault needs the derived key first. The node is never waited for.
  Future<void> _adopt(String mnemonic, String password, bool keepPhrase) async {
    final derive = compute(jc.deriveAccountIsolate, mnemonic);
    final Map<String, dynamic> vault;
    final Map<String, String> account;
    if (keepPhrase) {
      final sealed = compute(vaultEncryptIsolate, [mnemonic, password]);
      account = await derive;
      vault = await sealed;
    } else {
      account = await derive;
      vault = await compute(vaultEncryptIsolate, ['$kPrivVaultPrefix${account['priv']}', password]);
    }
    _setAccount(account);
    SecureStore.vault = vault;
    SecureStore.address = address.value;
    SecureStore.phraseStored = keepPhrase;
    phraseStored.value = keepPhrase;
    hasVault.value = true;
    unawaited(reload());
  }

  Future<String> createWallet(String password, {int strength = 128, bool keepPhrase = false}) async {
    final mnemonic = jc.generateMnemonic(strength: strength);
    await _adopt(mnemonic, password, keepPhrase);
    backupMnemonic = mnemonic;
    return mnemonic;
  }

  Future<void> importWallet(String mnemonic, String password, {bool keepPhrase = false}) async {
    final phrase = mnemonic.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (!jc.validateMnemonic(phrase)) throw 'invalid_phrase';
    await _adopt(phrase, password, keepPhrase);
  }

  Future<void> unlock(String password) async {
    final v = SecureStore.vault;
    if (v == null) throw 'No wallet';
    final String secret;
    try {
      // 250k-round PBKDF2 decrypt on a background isolate; a wrong password throws (GCM auth failure).
      secret = await compute(vaultDecryptIsolate, [v, password]);
    } catch (_) {
      throw 'incorrect_password';
    }
    _setAccount(secret.startsWith(kPrivVaultPrefix)
        ? await compute(accountFromPrivateKeyIsolate, secret.substring(kPrivVaultPrefix.length))
        : await compute(jc.deriveAccountIsolate, secret));
    // Don't block the unlock on a network round-trip — the account is ready, navigate now and let the
    // balance/nonce/token lists populate reactively in the background (reload is resilient). Fixes the
    // "unlock button freezes" wait, especially against a slow node. (reload is now parallel + best-effort.)
    unawaited(reload());
  }

  void lock() {
    _priv = '';
    _pub = '';
    unlocked.value = false;
    backupMnemonic = null;
  }

  void forget() {
    lock();
    SecureStore.clearWallet();
    hasVault.value = false;
    phraseStored.value = false;
    address.value = '';
    balance.value = '0';
    nonce.value = 0;
    tokenBalances.clear();
    tokens.clear();
    myValidators.value = null;
    if (Get.isRegistered<AddressBook>()) Get.find<AddressBook>().load();   // the store was wiped with the wallet
  }

  void confirmBackup() => backupMnemonic = null;

  Future<void> reload() async {
    activityTick.value++;
    if (address.value.isEmpty) return;
    loading.value = true;
    try {
      // Fetch balance + nonce in PARALLEL (not sequentially) so a refresh — and the unlock that awaits it —
      // isn't gated on two round-trips back to back. Best-effort: a slow/unreachable node must never crash
      // the app or wedge the UI (the token calls are further isolated in _reloadTokens).
      final core = await Future.wait<Object>([
        _api.balance(address.value),
        _api.nonce(address.value),
      ]);
      balance.value = core[0] as String;
      nonce.value = core[1] as int;
      await Future.wait([if (AppConfig.tokensEnabled) _reloadTokens(), _reloadValidators()]);
    } catch (_) {
      /* balances stay as-is; the next manual refresh retries */
    } finally {
      loading.value = false;
    }
  }

  /// Fetch token balances + the registry (in parallel), then join so each balance carries its symbol/decimals.
  /// Resilient on its own: the token endpoints must not break/block the core balance+nonce refresh or unlock.
  Future<void> _reloadTokens() async {
    try {
      final res = await Future.wait([
        _map('tokens/balances/${address.value}', query: {'size': 100}),
        _map('tokens', query: {'size': 100}),
      ]);
      final tb = res[0];
      final reg = res[1];
      final regList = ((reg['list'] as List?) ?? [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    tokens.assignAll(regList);
    final defs = {for (final t in regList) t['tokenId'] as String: t};
    final held = ((tb['list'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    // A held token outside the first registry page: ask for its definition. Defaulting the decimals to 0 scaled every
    // amount of that token wrongly; with no definition the token is listed but cannot be sent (decimals stay null).
    for (final b in held) {
      final id = b['tokenId'] as String;
      if (defs.containsKey(id)) continue;
      try {
        final v = await _api.get('tokens/$id', notFound: null);
        if (v != null) defs[id] = Map<String, dynamic>.from(plainJson(v) as Map);
      } catch (_) {/* stays unknown */}
    }
    tokenBalances.assignAll(held.map((b) {
      final d = defs[b['tokenId']] ?? const {};
      return <String, dynamic>{
        'tokenId': b['tokenId'],
        'balance': '${b['balance']}',
        'symbol': d['symbol'] ?? '',
        'name': d['name'] ?? '',
        'decimals': d['decimals'],
      };
    }).toList());
    } catch (_) {
      /* token view is best-effort — leave the last-known lists in place */
    }
  }

  /// Which validators did this address register, and are they producing? Best-effort like the token view.
  Future<void> _reloadValidators() async {
    try {
      final me = address.value.toLowerCase();
      final res = await Future.wait([
        _map('validators', query: {'size': 200}),
        _map('validators/active', query: {'size': 100}),
      ]);
      final active = {for (final e in (res[1]['list'] as List? ?? [])) '${(e as Map)['nodeKey']}'.toLowerCase()};
      myValidators.value = [
        for (final e in (res[0]['list'] as List? ?? []))
          if ('${(e as Map)['address']}'.toLowerCase() == me)
            {'nodeKey': '${e['nodeKey']}', 'active': active.contains('${e['nodeKey']}'.toLowerCase())},
      ];
    } catch (_) {
      /* keep the last-known status */
    }
  }

  /// Refresh balance/nonce WITHOUT letting a failure surface. Used after a transaction is already broadcast:
  /// the send has succeeded, so a follow-up reload timeout must not be reported as a failed send (which used
  /// to leave the form filled and show a false error). (send-field fix)
  Future<void> _reloadQuietly() async {
    activityTick.value++;
    try {
      await reload();
    } catch (_) {
      /* balance/nonce will catch up on the next manual refresh */
    }
  }

  void _ensureUnlocked() {
    if (!unlocked.value) throw 'Wallet is locked';
  }

  int get _now => DateTime.now().millisecondsSinceEpoch;

  /// The next nonce, fetched while the user reads the review sheet so that Confirm costs one round trip, not two.
  /// Never throws: -1 means "ask again when sending".
  Future<int> prefetchNonce() => _api.nonce(address.value).then((n) => n, onError: (_) => -1);

  /// Signs and submits a transfer; returns the tx hash the node accepted (for the Sent screen / explorer link).
  /// The wallet waits only for the node to ACCEPT the transaction (it can refuse it, and the user must see why), never
  /// for the block: the Sent sheet says it becomes final in about 15 s and the activity list shows it as Pending.
  Future<String?> sendTransfer({required String recipientAddress, required String amount, String? fee, String? data, Future<int>? nonceAhead}) async {
    _ensureUnlocked();
    await _ensureNetwork();
    var nonce = nonceAhead == null ? -1 : await nonceAhead;
    if (nonce < 0) nonce = await _guard(() => _api.nonce(address.value));
    // ECDSA signing runs on a background isolate so Send doesn't block the UI thread. (wallet freeze fix)
    Future<Map<String, Object?>> sign(int n) => compute(jc.buildSignedTransferIsolate, <String, Object?>{
          'networkId': networkId.value,
          'timestamp': _now,
          'fee': (fee == null || fee.trim().isEmpty) ? AppConfig.minimumFee : fee,
          'nonce': n,
          'senderAddress': address.value,
          'publicKey': _pub,
          'recipientAddress': recipientAddress.trim(),
          'amount': amount,
          'data': (data != null && data.isNotEmpty) ? data : null,
          'privHex': _priv,
        });
    var body = await sign(nonce);
    Object? r;
    try {
      r = await _api.post('transactions/transfers', body);
    } on NonceMismatchException catch (e) {
      // The nonce read before the review went stale (another transaction from this address in between): the node refused
      // the transaction, so nothing was sent. Sign once more with the nonce the node expects.
      final int fresh = e.expected ?? await _guard<int>(() => _api.nonce(address.value));
      body = await sign(fresh);
      r = await _guard(() => _api.post('transactions/transfers', body));
    } on JanzeerException catch (e) {
      throw Exception(e.message);
    }
    _recordRecipient(recipientAddress);
    unawaited(_reloadQuietly());   // the send is done: refresh in the background, do not hold the Sent screen for it
    return r is Map ? (r['hash'] ?? body['hash'])?.toString() : body['hash']?.toString();
  }

  /// Speed up a PENDING transfer: the SAME transfer (recipient, amount, memo, NONCE) signed again with a strictly higher
  /// fee. The node keeps the higher payer and drops the other, so only the new fee is charged. `tx` is a row of the
  /// pending list; `tx['nonce']` is reported by node 0.1.0+.
  Future<void> speedUpTransfer(Map<String, dynamic> tx, String newFee) async {
    _ensureUnlocked();
    await _ensureNetwork();
    final nonce = tx['nonce'];
    if (nonce == null) throw 'speed_up_unsupported'.tr;
    if (!((double.tryParse(newFee) ?? 0) > (double.tryParse('${tx['fee']}') ?? 0))) throw 'speed_up_fee_low'.tr;
    final memo = tx['data'];
    final body = await compute(jc.buildSignedTransferIsolate, <String, Object?>{
      'networkId': networkId.value,
      'timestamp': _now,
      'fee': newFee.trim(),
      'nonce': (nonce as num).toInt(),
      'senderAddress': address.value,
      'publicKey': _pub,
      'recipientAddress': '${tx['recipientAddress']}',
      'amount': '${tx['amount']}',
      'data': (memo is String && memo.isNotEmpty) ? memo : null,
      'privHex': _priv,
    });
    await _guard(() => _api.post('transactions/transfers', body));
    unawaited(_reloadQuietly());   // the send is done: refresh in the background, do not hold the Sent screen for it
  }

  /// Register `promoterKey` as a validator, paying the non-refundable deposit. No voting — registration admits.
  Future<void> registerPromoter(String promoterKey) async {
    _ensureUnlocked();
    await _ensureNetwork();
    final nonce = await _guard(() => _api.nonce(address.value));
    final body = await compute(jc.buildSignedPromoterIsolate, <String, Object?>{
      'networkId': networkId.value,
      'timestamp': _now, 'fee': AppConfig.promoterFee, 'nonce': nonce,
      'senderAddress': address.value, 'publicKey': _pub, 'amount': AppConfig.promoterDeposit,
      'promoterKey': promoterKey.trim(), 'privHex': _priv,
    });
    await _guard(() => _api.post('transactions/validators', body)); // the SDK body already carries `validatorKey`
    unawaited(_reloadQuietly());   // the send is done: refresh in the background, do not hold the Sent screen for it
  }

  /// Gracefully retire the validator `promoterKey` (removed next epoch; deposit stays non-refundable).
  Future<void> exitPromoter(String promoterKey) async {
    _ensureUnlocked();
    await _ensureNetwork();
    final nonce = await _guard(() => _api.nonce(address.value));
    final body = await compute(jc.buildSignedExitPromoterIsolate, <String, Object?>{
      'networkId': networkId.value,
      'timestamp': _now, 'fee': AppConfig.minimumFee, 'nonce': nonce,
      'senderAddress': address.value, 'publicKey': _pub,
      'promoterKey': promoterKey.trim(), 'privHex': _priv,
    });
    await _guard(() => _api.post('transactions/exit-validators', body));
    unawaited(_reloadQuietly());   // the send is done: refresh in the background, do not hold the Sent screen for it
  }

  /// Build, sign (background isolate) and submit a TokenTx. `cap`/`amount` are INTEGER BASE-UNIT decimal
  /// strings (already scaled by the token's decimals — the UI converts human input). CREATE pays the exact
  /// tokenCreateFee; other ops pay minimumFee (native coin). Returns the created tx payload.
  Future<dynamic> submitToken({
    required int op,
    String tokenId = '',
    String symbol = '',
    String name = '',
    int decimals = 0,
    String? cap,
    String? amount,
    String? recipient,
    String? fee,
  }) async {
    _ensureUnlocked();
    await _ensureNetwork();
    final n = await _guard(() => _api.nonce(address.value));
    final feeStr = (fee == null || fee.trim().isEmpty)
        ? (op == jc.TokenOp.create ? AppConfig.tokenCreateFee : AppConfig.minimumFee)
        : fee;
    final body = await compute(jc.buildSignedTokenTxIsolate, <String, Object?>{
      'networkId': networkId.value,
      'timestamp': _now, 'fee': feeStr, 'nonce': n,
      'senderAddress': address.value, 'publicKey': _pub,
      'op': op, 'tokenId': tokenId, 'symbol': symbol, 'name': name, 'decimals': decimals,
      'cap': cap, 'amount': amount, 'recipient': recipient, 'privHex': _priv,
    });
    final res = await _guard(() => _api.post('transactions/tokens', body).then(plainJson));
    if (op == jc.TokenOp.transfer && recipient != null) _recordRecipient(recipient);
    unawaited(_reloadQuietly());   // the send is done: refresh in the background, do not hold the Sent screen for it
    return res;
  }

  Future<dynamic> createToken({required String symbol, required String name, required int decimals, required String cap, String initialSupply = '0'}) =>
      submitToken(op: jc.TokenOp.create, symbol: symbol, name: name, decimals: decimals, cap: cap, amount: initialSupply);
  Future<dynamic> mintToken({required String tokenId, required String amount}) =>
      submitToken(op: jc.TokenOp.mint, tokenId: tokenId, amount: amount);
  Future<dynamic> burnToken({required String tokenId, required String amount}) =>
      submitToken(op: jc.TokenOp.burn, tokenId: tokenId, amount: amount);
  Future<dynamic> setTokenCap({required String tokenId, required String cap}) =>
      submitToken(op: jc.TokenOp.setcap, tokenId: tokenId, cap: cap);
  Future<dynamic> transferToken({required String tokenId, required String amount, required String recipient}) =>
      submitToken(op: jc.TokenOp.transfer, tokenId: tokenId, amount: amount, recipient: recipient);

  void _recordRecipient(String address) {
    if (Get.isRegistered<AddressBook>()) Get.find<AddressBook>().recordSent(address);
  }

  /// Has this wallet paid [recipient] before? true = yes (this device remembers it, or the node's history of this
  /// address shows it); false = no earlier payment found in the last [pages] pages of history; null = the node could
  /// not be asked. The review sheet warns on anything but true.
  Future<bool?> hasPaidBefore(String recipient, {int pages = 3, int size = 50}) async {
    final book = Get.isRegistered<AddressBook>() ? Get.find<AddressBook>() : null;
    if (book != null && book.hasPaid(recipient)) return true;
    final me = address.value.toLowerCase();
    final to = recipient.trim().toLowerCase();
    try {
      for (var p = 0; p < pages; p++) {
        final r = await myTransfers(page: p, size: size);
        for (final t in (r['list'] as List? ?? const [])) {
          if ('${(t as Map)['senderAddress']}'.toLowerCase() == me && '${t['recipientAddress']}'.toLowerCase() == to) {
            book?.markPaid(recipient);
            return true;
          }
        }
        if (p + 1 >= ((r['totalPages'] as num?)?.toInt() ?? 0)) break;
      }
      return false;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> recentTransfers() => _map('transactions/transfers', query: {'address': address.value, 'size': 15});

  /// Registered validators (the old client asked a non-existent `promoters` path and always showed an empty list).
  Future<Map<String, dynamic>> promoters() => _map('validators', query: {'size': 20});

  /// Block rewards this wallet received (a validator's wallet), paginated — merged into the home activity list
  /// (wallet 1.2.5: rewards were missing from the history, owner 2026-10-16).
  Future<Map<String, dynamic>> myRewards({int page = 0, int size = 10}) =>
      _map('transactions/rewards', query: {'address': address.value, 'page': page, 'size': size}, empty: const {'total': 0, 'list': [], 'page': 0, 'totalPages': 0});

  /// This wallet's transfers (confirmed or pending), paginated — for the home activity list.
  Future<Map<String, dynamic>> myTransfers({int page = 0, int size = 10, bool unconfirmed = false}) =>
      _map('transactions/transfers', query: {'address': address.value, 'page': page, 'size': size, 'unconfirmed': unconfirmed ? true : null}, empty: const {'total': 0, 'list': [], 'page': 0, 'totalPages': 0});

  /// The main block a confirmed transaction sits in (`blocks/main/{hash}`), null when unknown. The transfer/reward
  /// responses carry only `blockHash`, so the detail sheet asks for the block to show its height (wallet 1.2.7).
  Future<Map<String, dynamic>?> blockByHash(String hash) => _guard(() async {
        final v = await _api.get('blocks/main/$hash', notFound: null);
        return v == null ? null : Map<String, dynamic>.from(plainJson(v) as Map);
      });

  // Network-wide explorer reads (used by the Explorer tab).
  Future<Map<String, dynamic>> networkInfo() => _map('explorer/info', empty: const {});
  Future<Map<String, dynamic>> latestBlocks({int size = 12}) => _map('blocks/main', query: {'size': size});
  Future<Map<String, dynamic>> latestTransfers({int size = 15}) => _map('transactions/transfers', query: {'size': size});
  Future<Map<String, dynamic>> pendingTransfers({int size = 30}) => _map('transactions/transfers', query: {'unconfirmed': true, 'size': size});

  /// Verify a password against the stored vault (used to enable an app-lock, which caches the password).
  /// Runs the 250k-iter PBKDF2 on a background isolate so it never blocks the UI. (wallet freeze fix)
  /// The seed phrase for Settings → Backup, after the password (one 250k-round PBKDF2 on an isolate).
  /// The recovery phrase after the password; null on a wrong password or when the phrase is not kept on the device.
  Future<String?> revealMnemonic(String password) async {
    final v = SecureStore.vault;
    if (v == null) return null;
    try {
      final secret = await compute(vaultDecryptIsolate, [v, password]);
      return secret.startsWith(kPrivVaultPrefix) ? null : secret;
    } catch (_) {
      return null;
    }
  }

  /// Stop keeping the recovery phrase on this device: the vault is re-sealed with the private key alone (same
  /// password). The wallet keeps working; the app can no longer show the phrase. False on a wrong password.
  Future<bool> removeStoredPhrase(String password) async {
    final v = SecureStore.vault;
    if (v == null) return false;
    final String secret;
    try {
      secret = await compute(vaultDecryptIsolate, [v, password]);
    } catch (_) {
      return false;
    }
    if (!secret.startsWith(kPrivVaultPrefix)) {
      final account = await compute(jc.deriveAccountIsolate, secret);
      if (SecureStore.address.isNotEmpty && account['address'] != SecureStore.address) return false; // never seal a key that is not this wallet's
      SecureStore.vault = await compute(vaultEncryptIsolate, ['$kPrivVaultPrefix${account['priv']}', password]);
    }
    SecureStore.phraseStored = false;
    phraseStored.value = false;
    return true;
  }

  Future<bool> checkPassword(String password) async {
    final v = SecureStore.vault;
    if (v == null) return false;
    try {
      await compute(vaultDecryptIsolate, [v, password]);
      return true;
    } catch (_) {
      return false;
    }
  }

  String get publicKey => _pub;
}
