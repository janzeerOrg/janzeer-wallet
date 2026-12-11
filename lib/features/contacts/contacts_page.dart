import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../core/contacts/address_book.dart';
import '../../core/responsive/responsive.dart';
import '../../core/theme/jz_tokens.dart';
import '../../core/ui/jz.dart';
import '../../core/utils/format.dart';
import '../send/qr_scan_page.dart';
import '../send/send_page.dart';

/// The address book: names for the addresses this wallet pays. Add · rename · delete · send.
class ContactsPage extends StatelessWidget {
  const ContactsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final book = Get.find<AddressBook>();
    final c = JzColors.of(context);
    return Scaffold(
      appBar: AppBar(title: Text('address_book'.tr)),
      body: SafeArea(
        child: ContentColumn(
          child: ListView(
            padding: const EdgeInsets.all(JzSpace.s4),
            children: [
              Text('address_book_sub'.tr, style: TextStyle(fontSize: 12.5, color: c.muted, height: 1.45)),
              gap12,
              JzPrimaryButton(label: 'add_contact'.tr, icon: Icons.person_add_alt_1_outlined, onPressed: () => editContact(context)),
              gap16,
              JzCard(
                padding: EdgeInsets.zero,
                child: Obx(() {
                  final list = book.contacts;
                  if (list.isEmpty) return JzEmpty(icon: Icons.contacts_outlined, text: 'no_contacts'.tr);
                  return Column(children: [
                    for (var i = 0; i < list.length; i++) ...[
                      if (i > 0) Divider(height: 1, color: c.border),
                      ContactRow(address: list[i].address, name: list[i].name, onTap: () => _open(context, list[i])),
                    ],
                  ]);
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _open(BuildContext context, Contact contact) {
    showJzSheet<void>(
      context,
      title: contact.name,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Center(child: JzAddressPill(contact.address, full: true)),
        gap16,
        JzPrimaryButton(
          label: 'send'.tr,
          icon: Icons.north_east_rounded,
          onPressed: () {
            Get.back<void>();
            Get.to<void>(() => SendPage(initialRecipient: contact.address));
          },
        ),
        gap8,
        JzGhostButton(
          label: 'rename'.tr,
          icon: Icons.edit_outlined,
          onPressed: () {
            Get.back<void>();
            editContact(context, address: contact.address, name: contact.name);
          },
        ),
        gap8,
        JzGhostButton(
          label: 'delete'.tr,
          icon: Icons.delete_outline,
          danger: true,
          onPressed: () {
            Get.find<AddressBook>().remove(contact.address);
            Get.back<void>();
            jzToast('contact_deleted'.tr);
          },
        ),
      ]),
    );
  }
}

/// One line of the address book or of the recipient picker: an initial, the name (or nothing), the short address.
class ContactRow extends StatelessWidget {
  const ContactRow({super.key, required this.address, this.name, required this.onTap, this.icon});
  final String address;
  final String? name;
  final VoidCallback onTap;
  final IconData? icon;
  @override
  Widget build(BuildContext context) {
    final c = JzColors.of(context);
    final n = name;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(shape: BoxShape.circle, color: c.accentWeak),
            child: n == null || n.isEmpty
                ? Icon(icon ?? Icons.history_rounded, size: 18, color: c.accent)
                : Text(n.characters.first.toUpperCase(), style: TextStyle(fontWeight: FontWeight.w800, color: c.accent)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (n != null && n.isNotEmpty) Text(n, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.text)),
              Directionality(textDirection: TextDirection.ltr, child: JzMono(shortHash(address, head: 10, tail: 8), size: 12)),
            ]),
          ),
          Icon(Icons.chevron_right_rounded, size: 18, color: c.faint),
        ]),
      ),
    );
  }
}

/// Add a contact, or name / rename [address]. With [lockAddress] the address cannot be edited (it came from a
/// transaction). True when something was saved.
Future<bool> editContact(BuildContext context, {String? address, String? name, bool lockAddress = false}) async {
  final saved = await showJzSheet<bool>(
    context,
    title: (name == null ? 'add_contact' : 'rename').tr,
    child: _ContactForm(address: address, name: name, lockAddress: lockAddress || name != null),
  );
  return saved == true;
}

class _ContactForm extends StatefulWidget {
  const _ContactForm({this.address, this.name, required this.lockAddress});
  final String? address;
  final String? name;
  final bool lockAddress;
  @override
  State<_ContactForm> createState() => _ContactFormState();
}

class _ContactFormState extends State<_ContactForm> {
  late final _name = TextEditingController(text: widget.name ?? '');
  late final _address = TextEditingController(text: widget.address ?? '');

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData('text/plain');
    final a = extractAddress(d?.text ?? '');
    if (a == null) return jzToast('invalid_recipient'.tr, error: true);
    setState(() => _address.text = a);
  }

  Future<void> _scan() async {
    final code = await Get.to<String>(() => const QrScanPage());
    if (code == null) return;
    final a = extractAddress(code);
    if (a == null) return jzToast('invalid_recipient'.tr, error: true);
    setState(() => _address.text = a);
  }

  void _save() {
    final err = Get.find<AddressBook>().save(_address.text, _name.text);
    if (err != null) return jzToast(err.tr, error: true);
    Get.back<bool>(result: true);
    jzToast('contact_saved'.tr);
  }

  @override
  Widget build(BuildContext context) {
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      JzField(
        label: 'contact_name'.tr,
        child: TextField(
          controller: _name,
          autofocus: true,
          maxLength: AddressBook.maxName,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(hintText: 'contact_name_hint'.tr, counterText: ''),
          onSubmitted: (_) => _save(),
        ),
      ),
      gap12,
      JzField(
        label: 'address'.tr,
        trailing: widget.lockAddress
            ? null
            : Row(mainAxisSize: MainAxisSize.min, children: [
                JzMiniAction(icon: Icons.content_paste_rounded, label: 'paste'.tr, onTap: _paste),
                const SizedBox(width: 6),
                JzMiniAction(icon: Icons.qr_code_scanner_rounded, label: 'scan'.tr, onTap: _scan),
              ]),
        child: TextField(
          controller: _address,
          readOnly: widget.lockAddress,
          autocorrect: false,
          minLines: 1,
          maxLines: 2,
          style: const TextStyle(fontFamily: kMono, fontSize: 13),
          decoration: InputDecoration(hintText: 'recipient_hint'.tr),
        ),
      ),
      gap16,
      JzPrimaryButton(label: 'save'.tr, icon: Icons.check, onPressed: _save),
      gap8,
      JzGhostButton(label: 'cancel'.tr, onPressed: () => Get.back<bool>(result: false)),
    ]);
  }
}

/// Choose a recipient: the last recipients first, then the address book. Returns the address, or null.
Future<String?> pickRecipient(BuildContext context) {
  final book = Get.find<AddressBook>();
  final c = JzColors.of(context);
  Widget head(String key) => Padding(padding: const EdgeInsets.fromLTRB(2, 4, 2, 6), child: JzStatLabel(key.tr));
  return showJzSheet<String>(
    context,
    title: 'choose_recipient'.tr,
    child: Obx(() {
      final recents = book.recents;
      final contacts = book.contacts;
      Widget group(List<Widget> rows) => Container(
            decoration: BoxDecoration(color: c.surface2, borderRadius: JzRadius.rMd, border: Border.all(color: c.border)),
            clipBehavior: Clip.antiAlias,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (var i = 0; i < rows.length; i++) ...[if (i > 0) Divider(height: 1, color: c.border), rows[i]],
            ]),
          );
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (recents.isEmpty && contacts.isEmpty) JzEmpty(icon: Icons.contacts_outlined, text: 'no_contacts'.tr),
        if (recents.isNotEmpty) ...[
          head('recent_recipients'),
          group([for (final a in recents) ContactRow(address: a, name: book.nameOf(a), onTap: () => Get.back<String>(result: a))]),
          gap12,
        ],
        if (contacts.isNotEmpty) ...[
          head('address_book'),
          group([for (final k in contacts) ContactRow(address: k.address, name: k.name, onTap: () => Get.back<String>(result: k.address))]),
          gap12,
        ],
        JzGhostButton(
          label: 'manage_address_book'.tr,
          icon: Icons.tune,
          onPressed: () {
            Get.back<String>();
            Get.to<void>(() => const ContactsPage());
          },
        ),
      ]);
    }),
  );
}

/// The line under a recipient field: the saved name of a valid address, or the way to save it.
class RecipientNote extends StatelessWidget {
  const RecipientNote(this.address, {super.key});
  final String address;
  @override
  Widget build(BuildContext context) {
    final a = address.trim();
    if (extractAddress(a) != a) return const SizedBox.shrink();
    final c = JzColors.of(context);
    final book = Get.find<AddressBook>();
    return Obx(() {
      final name = book.nameOf(a);
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: name != null
            ? Row(children: [
                Icon(Icons.person_outline_rounded, size: 15, color: c.ok),
                const SizedBox(width: 6),
                Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text))),
              ])
            : Align(
                alignment: AlignmentDirectional.centerStart,
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => editContact(context, address: a, lockAddress: true),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.person_add_alt_1_outlined, size: 15, color: c.accent),
                      const SizedBox(width: 6),
                      Text('save_to_address_book'.tr, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.accent)),
                    ]),
                  ),
                ),
              ),
      );
    });
  }
}

/// On a review sheet: says so when no earlier payment from this wallet to [address] is known, and shows the two ends
/// of the address large enough to compare with the source. Nothing is shown while the check runs or when the address
/// is known. [known] is `WalletController.hasPaidBefore`: true = paid before, false = not found, null = could not check.
class FirstPaymentWarning extends StatelessWidget {
  const FirstPaymentWarning({super.key, required this.address, required this.known});
  final String address;
  final Future<bool?> known;
  @override
  Widget build(BuildContext context) {
    final c = JzColors.of(context);
    final a = address.trim();
    return FutureBuilder<bool?>(
      future: known,
      builder: (_, snap) {
        if (snap.connectionState != ConnectionState.done || snap.data == true) return const SizedBox.shrink();
        return Container(
          margin: const EdgeInsets.only(top: 4, bottom: 8),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: c.pendingWeak, borderRadius: JzRadius.rMd, border: Border.all(color: c.pending.withValues(alpha: 0.35))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.info_outline_rounded, size: 20, color: c.pending),
              const SizedBox(width: 10),
              Expanded(child: Text((snap.data == false ? 'first_payment' : 'first_payment_unknown').tr, style: TextStyle(fontSize: 13.5, color: c.text, height: 1.4, fontWeight: FontWeight.w600))),
            ]),
            if (a.length >= 14) ...[
              gap8,
              Directionality(
                textDirection: TextDirection.ltr,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('${a.substring(0, 8)} … ${a.substring(a.length - 6)}',
                      style: TextStyle(fontFamily: kMono, fontSize: 22, fontWeight: FontWeight.w700, color: c.text, letterSpacing: 0.5)),
                ),
              ),
              gap4,
              Text('first_payment_check'.tr, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: c.muted, height: 1.4)),
            ],
          ]),
        );
      },
    );
  }
}
