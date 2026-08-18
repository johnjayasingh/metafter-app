import 'package:flutter/material.dart';

import '../../../../core/domain/models.dart';
import '../../../../core/services/app_services.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/widgets/peer_avatar.dart';

/// Privacy & Security → Block List (DESIGN_SPEC §11.2).
///
/// Local-first: blocking silently drops the peer's requests, messages and
/// radar sightings on THIS device; the blocked person is never notified and
/// sees no change on theirs.
class BlockListScreen extends StatelessWidget {
  const BlockListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        leading: BackButton(color: AppColors.brandRed),
        title: const Text(
          'Block List',
          style: TextStyle(
            color: Colors.black,
            fontSize: 18,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      body: StreamBuilder<List<BlockedPeer>>(
        stream: AppServices.I.blocks.watchAll(),
        builder: (context, snapshot) {
          final rows = snapshot.data;
          if (rows == null) return const SizedBox.shrink();
          if (rows.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'Nobody is blocked.\n\nBlock someone from their profile — '
                  'they disappear from your radar and their requests and '
                  'messages are silently ignored.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary, height: 1.5),
                ),
              ),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: rows.length,
            separatorBuilder: (_, _) => const Divider(height: 1, indent: 76),
            itemBuilder: (context, i) {
              final b = rows[i];
              return ListTile(
                leading: PeerAvatar(card: b.card, size: 44),
                title: Text(b.card.name.isEmpty ? 'Unknown' : b.card.name),
                subtitle: b.card.titleLine.isEmpty
                    ? null
                    : Text(b.card.titleLine,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: TextButton(
                  onPressed: () async {
                    await AppServices.I.blocks.unblock(b.card.sub);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: Text('${b.card.name} unblocked'),
                      ));
                    }
                  },
                  child: const Text('Unblock',
                      style: TextStyle(
                          color: AppColors.brandRed,
                          fontWeight: FontWeight.w600)),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// Confirm-and-block flow shared by the profile screens. Returns true when
/// the user confirmed.
Future<bool> confirmAndBlock(BuildContext context, ProfileCard card) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text('Block ${card.name}?'),
      content: const Text(
        'They will disappear from your radar and Discover, and their '
        'requests and messages will be silently ignored. They will not be '
        'notified. You can unblock them any time from Privacy & Security.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child:
              const Text('Cancel', style: TextStyle(color: Color(0xFF6B6B6B))),
        ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Block',
              style: TextStyle(
                  color: AppColors.brandRed, fontWeight: FontWeight.w700)),
        ),
      ],
    ),
  );
  if (confirmed != true) return false;
  await AppServices.I.blocks.block(card);
  // Blocking severs any existing relationship on this device: connection row
  // and pending requests go; the thread stays (history is yours) but no new
  // messages will arrive.
  try {
    await AppServices.I.connections.remove(card.sub);
  } catch (_) {}
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('${card.name} blocked'),
    ));
  }
  return true;
}
