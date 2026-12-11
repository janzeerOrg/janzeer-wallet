import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../theme/jz_tokens.dart';

/// [percent] % of [spendable] base units, rounded DOWN to a whole base unit (never more than the wallet can send).
/// Exact integer arithmetic; a negative or zero [spendable] gives zero.
BigInt percentOf(BigInt spendable, int percent) {
  if (spendable <= BigInt.zero || percent <= 0) return BigInt.zero;
  if (percent >= 100) return spendable;
  return spendable * BigInt.from(percent) ~/ BigInt.from(100);
}

/// A share of the spendable balance in one tap (owner, 2026-12-11): quick chips 25 / 50 / 75 / Max and a slider that
/// snaps every 5 %. [percent] is null when the amount was typed by hand. The parent turns the percentage into an amount
/// (the spendable balance is the balance minus the fee for JNZ, the whole balance for a token).
class AmountPercentPicker extends StatelessWidget {
  const AmountPercentPicker({super.key, required this.percent, required this.onChanged, this.enabled = true});
  final int? percent;
  final ValueChanged<int> onChanged;
  final bool enabled;

  static const quick = [25, 50, 75, 100];
  static const step = 5;

  @override
  Widget build(BuildContext context) {
    final c = JzColors.of(context);
    final p = percent;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Row(children: [
        for (final (i, q) in quick.indexed) ...[
          if (i > 0) const SizedBox(width: 6),
          Expanded(
            child: _PercentChip(
              label: q == 100 ? 'pct_max'.tr : '\u2066$q%\u2069',
              on: p == q,
              onTap: enabled ? () => onChanged(q) : null,
            ),
          ),
        ],
      ]),
      Row(children: [
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
              showValueIndicator: ShowValueIndicator.never,
            ),
            child: Slider(
              value: (p ?? 0).toDouble(),
              min: 0,
              max: 100,
              divisions: 100 ~/ step,
              onChanged: enabled ? (v) => onChanged(v.round()) : null,
            ),
          ),
        ),
        SizedBox(
          width: 46,
          child: Text(
            p == null ? '—' : '\u2066$p%\u2069',
            textAlign: TextAlign.end,
            style: TextStyle(fontFamily: kMono, fontFeatures: kTabular, fontSize: 13, fontWeight: FontWeight.w700, color: p == null ? c.faint : c.accent),
          ),
        ),
      ]),
    ]);
  }
}

class _PercentChip extends StatelessWidget {
  const _PercentChip({required this.label, required this.on, required this.onTap});
  final String label;
  final bool on;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final c = JzColors.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(vertical: 7),
        decoration: BoxDecoration(
          color: on ? c.accentWeak : c.surface2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: on ? c.accent.withValues(alpha: 0.45) : c.border),
        ),
        child: Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: on ? c.accent : c.muted)),
      ),
    );
  }
}
