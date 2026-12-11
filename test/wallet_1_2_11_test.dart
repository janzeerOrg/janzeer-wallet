// Wallet 1.2.11: the percentage picker's arithmetic, the address book, the first-payment check and the
// "wait for the payment" matching on the Receive page.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:wallet/core/contacts/address_book.dart';
import 'package:wallet/core/security/secure_screen.dart';
import 'package:wallet/core/storage/secure_store.dart';
import 'package:wallet/core/ui/amount_percent.dart';
import 'package:wallet/core/utils/format.dart';
import 'package:wallet/features/receive/receive_page.dart';
import 'package:wallet/features/wallet/wallet_controller.dart';

class _FakePathProvider extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationDocumentsPath() async => dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

const _me = '0xd4337de2debd0ffef906ed5256c9b8ed28af26cb';
const _a = '0xed4ed582c025f6d4ce83f100cbf005fc2b5b7220';
const _b = '0x06e1c0fa9955a700876f8cb0acc7f13fba9fb8ba';

/// The real controller with the node replaced by a list of pages.
class _HistoryWallet extends WalletController {
  _HistoryWallet(this.pages, {this.fail = false});
  final List<List<Map<String, dynamic>>> pages;
  final bool fail;
  int asked = 0;
  @override
  // ignore: must_call_super
  void onInit() => address.value = _me;
  @override
  Future<Map<String, dynamic>> myTransfers({int page = 0, int size = 10, bool unconfirmed = false}) async {
    asked++;
    if (fail) throw Exception('node down');
    return {'list': page < pages.length ? pages[page] : [], 'totalPages': pages.length};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final tmp = Directory.systemTemp.createTempSync('jz-1211');

  setUpAll(() async {
    PathProviderPlatform.instance = _FakePathProvider(tmp.path);
    await SecureStore.init();
  });

  setUp(() {
    Get.reset();
    SecureStore.clearWallet();
  });

  group('percentage picker', () {
    test('a share of the spendable amount is rounded down to a base unit', () {
      final spendable = scaled8('9704.81') - scaled8('0.01');   // 9704.80
      expect(fromBaseUnits(percentOf(spendable, 25).toString(), 8), '2426.2');
      expect(fromBaseUnits(percentOf(spendable, 35).toString(), 8), '3396.68');
      expect(percentOf(spendable, 100), spendable);
      expect(percentOf(BigInt.from(3), 50), BigInt.one);         // 1.5 base units → 1, never 2
      expect(percentOf(BigInt.from(1), 5), BigInt.zero);
    });

    test('nothing to spend gives zero, whatever the share', () {
      expect(percentOf(BigInt.zero, 50), BigInt.zero);
      expect(percentOf(BigInt.from(-5), 100), BigInt.zero);
      expect(percentOf(BigInt.from(100), 0), BigInt.zero);
    });

    test('every 5 % step of a large token balance stays within the balance and in order', () {
      final balance = BigInt.parse('123456789012345678901234567890');   // far beyond a 64-bit int
      var last = BigInt.zero;
      for (var p = 0; p <= 100; p += AmountPercentPicker.step) {
        final v = percentOf(balance, p);
        expect(v >= last && v <= balance, isTrue, reason: '$p %');
        last = v;
      }
      expect(last, balance);
    });
  });

  group('address book', () {
    test('save, rename, find regardless of letter case, delete — and it survives a restart', () {
      final book = Get.put(AddressBook());
      expect(book.save(_a, '  Sara   coffee '), isNull);
      expect(book.save(_b, 'Ali'), isNull);
      expect(book.contacts.map((c) => c.name), ['Ali', 'Sara coffee']);          // sorted, spaces tidied
      expect(book.nameOf(_a.toUpperCase().replaceFirst('0X', '0x')), 'Sara coffee');
      expect(book.save(_a, 'Sara'), isNull);                                      // rename: still two entries
      expect(book.contacts.length, 2);

      final again = AddressBook()..load();
      expect(again.nameOf(_a), 'Sara');
      again.remove(_a);
      expect((AddressBook()..load()).nameOf(_a), isNull);
    });

    test('a bad address or a bad name is refused', () {
      final book = Get.put(AddressBook());
      expect(book.save('0x1234', 'x'), 'invalid_recipient');
      expect(book.save('$_a and more', 'x'), 'invalid_recipient');
      expect(book.save(_a, '   '), 'contact_name_invalid');
      expect(book.save(_a, 'n' * 33), 'contact_name_invalid');
      expect(book.contacts, isEmpty);
    });

    test('recent recipients: newest first, no duplicates, at most eight', () {
      final book = Get.put(AddressBook());
      book.recordSent(_a);
      book.recordSent(_b);
      book.recordSent(_a);
      expect(book.recents, [_a, _b]);
      for (var i = 0; i < 12; i++) {
        book.recordSent('0x${i.toRadixString(16).padLeft(40, '0')}');
      }
      expect(book.recents.length, AddressBook.maxRecents);
      expect(book.hasPaid(_a), isTrue);   // dropped from the recent list, still known as paid
    });

    test('forgetting the wallet empties the book', () {
      final book = Get.put(AddressBook());
      book.save(_a, 'Sara');
      book.recordSent(_a);
      SecureStore.clearWallet();
      book.load();
      expect(book.contacts, isEmpty);
      expect(book.recents, isEmpty);
      expect(book.hasPaid(_a), isFalse);
    });
  });

  group('first payment check', () {
    Map<String, dynamic> out(String to) => {'senderAddress': _me, 'recipientAddress': to, 'amount': '1', 'hash': 'h$to'};
    Map<String, dynamic> inc(String from) => {'senderAddress': from, 'recipientAddress': _me, 'amount': '1', 'hash': 'i$from'};

    test('an address this device paid is known without asking the node', () async {
      Get.put(AddressBook()).recordSent(_a);
      final w = _HistoryWallet([]);
      w.onInit();
      expect(await w.hasPaidBefore(_a), isTrue);
      expect(w.asked, 0);
    });

    test('found on a later page of the node history → known, and remembered', () async {
      final book = Get.put(AddressBook());
      final w = _HistoryWallet([[inc(_a)], [out(_b)], [out(_a)]]);
      w.onInit();
      expect(await w.hasPaidBefore(_a), isTrue);
      expect(book.hasPaid(_a), isTrue);
    });

    test('receiving from an address is not paying it', () async {
      Get.put(AddressBook());
      final w = _HistoryWallet([[inc(_a), out(_b)]]);
      w.onInit();
      expect(await w.hasPaidBefore(_a), isFalse);
    });

    test('a silent node gives "could not check", never "known"', () async {
      Get.put(AddressBook());
      final w = _HistoryWallet([], fail: true);
      w.onInit();
      expect(await w.hasPaidBefore(_a), isNull);
    });
  });

  group('wait for the payment', () {
    test('only new transfers that pay this wallet count', () {
      final list = [
        {'hash': 'old', 'senderAddress': _a, 'recipientAddress': _me, 'amount': '5'},
        {'hash': 'new1', 'senderAddress': _a, 'recipientAddress': _me.toUpperCase().replaceFirst('0X', '0x'), 'amount': '7.5'},
        {'hash': 'mine', 'senderAddress': _me, 'recipientAddress': _a, 'amount': '7.5'},
        {'hash': '', 'senderAddress': _a, 'recipientAddress': _me, 'amount': '9'},
      ];
      final got = newIncoming(list, _me, {'old'});
      expect(got.map((t) => t['hash']), ['new1']);
    });
  });

  group('screen protection', () {
    test('the flag is set by the first holder and cleared by the last', () async {
      final calls = <Object?>[];
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('org.janzeer.wallet/secure_screen'), (call) async {
        calls.add(call.arguments);
        return null;
      });
      await SecureScreen.acquire();
      await SecureScreen.acquire();
      await SecureScreen.release();
      expect(calls, [true]);
      await SecureScreen.release();
      await SecureScreen.release();   // one release too many changes nothing
      expect(calls, [true, false]);
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
