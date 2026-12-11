import 'package:get/get.dart';

import '../storage/secure_store.dart';
import '../utils/format.dart';

/// A saved name for an address.
class Contact {
  const Contact(this.address, this.name);
  final String address;
  final String name;
}

/// The address book: saved names, the last recipients, and the addresses this wallet has paid from this device.
/// Everything stays in the device's encrypted store and goes with the wallet when it is forgotten.
class AddressBook extends GetxController {
  static const maxName = 32;
  static const maxRecents = 8;
  static const _maxPaid = 2000;

  /// Sorted by name.
  final contacts = <Contact>[].obs;

  /// Newest first.
  final recents = <String>[].obs;
  final Set<String> _paid = {};

  @override
  void onInit() {
    super.onInit();
    load();
  }

  /// Read the store again (app start, and after the wallet was forgotten).
  void load() {
    final list = [for (final e in SecureStore.contacts) Contact(e['address'] ?? '', e['name'] ?? '')]..removeWhere((c) => c.address.isEmpty);
    _sort(list);
    contacts.assignAll(list);
    recents.assignAll(SecureStore.recentRecipients);
    _paid
      ..clear()
      ..addAll(SecureStore.paidAddresses);
  }

  static void _sort(List<Contact> l) => l.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  static String _key(String address) => address.trim().toLowerCase();

  /// The saved name of [address], or null.
  String? nameOf(String? address) {
    if (address == null || address.isEmpty) return null;
    final k = _key(address);
    for (final c in contacts) {
      if (_key(c.address) == k) return c.name;
    }
    return null;
  }

  /// Save or rename. Returns a translation key when the input is refused, null when stored.
  String? save(String address, String name) {
    final a = address.trim();
    final n = name.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (extractAddress(a) != a) return 'invalid_recipient';
    if (n.isEmpty || n.length > maxName) return 'contact_name_invalid';
    final list = contacts.where((c) => _key(c.address) != _key(a)).toList()..add(Contact(a, n));
    _sort(list);
    contacts.assignAll(list);
    _persistContacts();
    return null;
  }

  void remove(String address) {
    contacts.removeWhere((c) => _key(c.address) == _key(address));
    _persistContacts();
  }

  void _persistContacts() => SecureStore.contacts = [for (final c in contacts) {'address': c.address, 'name': c.name}];

  /// A transaction to [address] was accepted by the node: it leads the recent list and counts as paid.
  void recordSent(String address) {
    final a = address.trim();
    final list = [a, ...recents.where((r) => _key(r) != _key(a))];
    recents.assignAll(list.take(maxRecents));
    SecureStore.recentRecipients = recents.toList();
    markPaid(a);
  }

  /// True when this device knows of an earlier payment to [address].
  bool hasPaid(String address) => _paid.contains(_key(address));

  void markPaid(String address) {
    if (!_paid.add(_key(address))) return;
    if (_paid.length > _maxPaid) _paid.remove(_paid.first);
    SecureStore.paidAddresses = _paid.toList();
  }
}
