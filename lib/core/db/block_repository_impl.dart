import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../domain/models.dart';
import '../repositories/repositories.dart';
import 'watch_query.dart';

/// sqflite-backed Block List (DESIGN_SPEC §11.2).
class BlockRepositoryImpl implements BlockRepository {
  BlockRepositoryImpl(this._db);

  final Database _db;
  final _changes = StreamController<void>.broadcast();
  final _subs = ValueNotifier<Set<String>>(const {});

  void _notify() => _changes.add(null);

  @override
  ValueListenable<Set<String>> get blockedSubs => _subs;

  @override
  Future<void> load() async {
    final rows = await _db.query('blocked', columns: ['peer_sub']);
    _subs.value = {for (final r in rows) r['peer_sub'] as String};
  }

  @override
  Stream<List<BlockedPeer>> watchAll() =>
      watchQuery(_changes.stream, () async {
        final rows = await _db.query('blocked', orderBy: 'blocked_at DESC');
        return [
          for (final r in rows)
            BlockedPeer(
              card: ProfileCard.decode(r['card_json'] as String),
              blockedAt: DateTime.fromMillisecondsSinceEpoch(
                  r['blocked_at'] as int),
            ),
        ];
      });

  @override
  Future<void> block(ProfileCard card) async {
    if (card.sub.isEmpty) return;
    await _db.insert(
      'blocked',
      {
        'peer_sub': card.sub,
        'card_json': card.encode(),
        'blocked_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _subs.value = {..._subs.value, card.sub};
    _notify();
  }

  @override
  Future<void> unblock(String peerSub) async {
    await _db.delete('blocked', where: 'peer_sub = ?', whereArgs: [peerSub]);
    _subs.value = {..._subs.value}..remove(peerSub);
    _notify();
  }
}
