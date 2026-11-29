import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/market.dart';
import '../core/settings.dart';
import '../core/theme.dart';

/// Small pieces shared by the farmer, vet and admin marketplace screens.

class VetAvatar extends StatelessWidget {
  final String name;
  final double size;
  final bool online;
  const VetAvatar({super.key, required this.name, this.size = 44, this.online = false});

  @override
  Widget build(BuildContext context) {
    final ring = Theme.of(context).scaffoldBackgroundColor;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(clipBehavior: Clip.none, children: [
        Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: context.brand.withAlpha(24),
            border: Border.all(color: CoopColors.leaf, width: 1.5),
          ),
          child: Text(
            initialsOf(name),
            style: TextStyle(color: context.brand, fontWeight: FontWeight.w700, fontSize: size * 0.34),
          ),
        ),
        if (online)
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: size * 0.28,
              height: size * 0.28,
              decoration: BoxDecoration(
                color: CoopColors.leaf,
                shape: BoxShape.circle,
                border: Border.all(color: ring, width: 2),
              ),
            ),
          ),
      ]),
    );
  }
}

/// Coloured pill for a request or account status.
class StatusChip extends StatelessWidget {
  final String status;
  const StatusChip(this.status, {super.key});

  @override
  Widget build(BuildContext context) {
    final Color c;
    switch (status) {
      case 'pending':
        c = CoopColors.amber;
        break;
      case 'accepted':
      case 'scheduled':
      case 'contacted':
      case 'approved':
      case 'confirmed':
      case 'online':
        c = CoopColors.leaf;
        break;
      case 'completed':
        c = context.brand;
        break;
      case 'cancelled':
      case 'rejected':
      case 'suspended':
        c = context.danger;
        break;
      default:
        c = context.muted;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: c.withAlpha(36), borderRadius: BorderRadius.circular(20)),
      child: Text(
        context.tr('st_$status'),
        style: TextStyle(color: c, fontWeight: FontWeight.w700, fontSize: 12),
      ),
    );
  }
}

/// "★ 4.8 (12)" or "New".
class RatingLabel extends StatelessWidget {
  final double? rating;
  final int count;
  const RatingLabel({super.key, required this.rating, required this.count});

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: context.muted);
    if (rating == null || count == 0) return Text(context.tr('vet_new'), style: style);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.star_rounded, size: 16, color: CoopColors.amber),
      const SizedBox(width: 2),
      Text('${rating!.toStringAsFixed(1)} ($count)', style: style),
    ]);
  }
}

class StarRow extends StatelessWidget {
  final int stars;
  final double size;
  const StarRow(this.stars, {super.key, this.size = 18});

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 1; i <= 5; i++)
          Icon(i <= stars ? Icons.star_rounded : Icons.star_outline_rounded, size: size, color: CoopColors.amber),
      ]);
}

Future<bool> openPhone(BuildContext context, String phone) => _launch(context, Uri(scheme: 'tel', path: phone));

Future<bool> openWhatsApp(BuildContext context, String phone, [String? text]) => _launch(
      context,
      Uri.parse('https://wa.me/${phoneDigits(phone)}${text == null ? '' : '?text=${Uri.encodeComponent(text)}'}'),
    );

Future<bool> _launch(BuildContext context, Uri uri) async {
  var ok = false;
  try {
    ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {}
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('couldnt_open'))));
  }
  return ok;
}

/// Call and WhatsApp buttons side by side.
class ContactButtons extends StatelessWidget {
  final String phone;
  final String? whatsappText;
  const ContactButtons({super.key, required this.phone, this.whatsappText});

  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(
          child: FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(44)),
            onPressed: () => openPhone(context, phone),
            icon: const Icon(Icons.call, size: 18),
            label: Text(context.tr('mk_call')),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
            onPressed: () => openWhatsApp(context, phone, whatsappText),
            icon: const Icon(Icons.chat_outlined, size: 18),
            label: Text(context.tr('mk_whatsapp')),
          ),
        ),
      ]);
}

/// Yes/no question. Returns true when confirmed.
Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool danger = false,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('mk_back'))),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: ctx.danger, minimumSize: const Size(0, 44)) : FilledButton.styleFrom(minimumSize: const Size(0, 44)),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return ok ?? false;
}

// The dialogs below do not dispose their text controllers: the dialog is
// still drawn during its closing animation, after the future completes.

/// Asks for a short piece of text. Returns null when cancelled.
Future<String?> askText(
  BuildContext context, {
  required String title,
  required String label,
  required String confirmLabel,
  String initial = '',
  bool mustFill = false,
  TextInputType keyboard = TextInputType.text,
  String? message,
}) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text(title),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (message != null) ...[Text(message), const SizedBox(height: 12)],
          TextField(
            controller: ctl,
            autofocus: true,
            keyboardType: keyboard,
            maxLines: keyboard == TextInputType.multiline ? 3 : 1,
            decoration: InputDecoration(labelText: label),
            onChanged: (_) => setLocal(() {}),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('mk_back'))),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
            onPressed: (mustFill && ctl.text.trim().isEmpty) ? null : () => Navigator.pop(ctx, ctl.text.trim()),
            child: Text(confirmLabel),
          ),
        ],
      ),
    ),
  );
}

/// Stars and an optional comment. Returns null when cancelled.
Future<(int, String)?> askRating(BuildContext context, String vetName) {
  var stars = 0;
  final ctl = TextEditingController();
  return showDialog<(int, String)>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text(ctx.tr('mk_rate_title', {'name': vetName})),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 1; i <= 5; i++)
              IconButton(
                iconSize: 36,
                onPressed: () => setLocal(() => stars = i),
                icon: Icon(i <= stars ? Icons.star_rounded : Icons.star_outline_rounded, color: CoopColors.amber),
              ),
          ]),
          const SizedBox(height: 8),
          TextField(
            controller: ctl,
            maxLines: 3,
            decoration: InputDecoration(labelText: ctx.tr('mk_rate_comment')),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('mk_back'))),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
            onPressed: stars == 0 ? null : () => Navigator.pop(ctx, (stars, ctl.text.trim())),
            child: Text(ctx.tr('mk_rate_send')),
          ),
        ],
      ),
    ),
  );
}

/// Grey line of text under a heading, used for "nothing here yet" states.
class EmptyNote extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? body;
  const EmptyNote({super.key, required this.icon, required this.title, this.body});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 24),
      child: Column(children: [
        Icon(icon, size: 48, color: context.muted),
        const SizedBox(height: 10),
        Text(title, textAlign: TextAlign.center, style: t.titleMedium),
        if (body != null) ...[
          const SizedBox(height: 6),
          Text(body!, textAlign: TextAlign.center, style: t.bodyMedium?.copyWith(color: context.muted)),
        ],
      ]),
    );
  }
}

/// Icon and text on one line, for request details.
class InfoLine extends StatelessWidget {
  final IconData icon;
  final String text;
  const InfoLine(this.icon, this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 17, color: context.muted),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyMedium)),
        ]),
      );
}

void showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
