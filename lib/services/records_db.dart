import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/records.dart';

/// Supabase calls for record keeping. Who may see and change what is
/// enforced by row level security on public.money_records.
class RecordsDb {
  RecordsDb._();
  static final i = RecordsDb._();

  SupabaseClient get _c => Supabase.instance.client;
  String get uid => _c.auth.currentUser!.id;

  /// Typed-in records plus what CoopIQ already knows (completed jobs and, for
  /// vets, CoopIQ's commission), newest first.
  Future<List<MoneyEntry>> entries(Book book, {DateTime? from, DateTime? to}) async {
    final res = await _c.rpc('my_money_entries', params: {
      'p_book': book.db,
      'p_from': from == null ? null : dateParam(from),
      'p_to': to == null ? null : dateParam(to),
    });
    if (res is! List) return const [];
    return res.map((e) => MoneyEntry.fromRow(Map<String, dynamic>.from(e as Map))).toList();
  }

  Future<List<BatchOption>> batches() async {
    final rows = await _c
        .from('flocks')
        .select('id, name, bird_count, start_date, status')
        .eq('owner_id', uid)
        .order('start_date', ascending: false)
        .limit(50);
    return rows.map(BatchOption.fromRow).toList();
  }

  Future<void> add(Book book, Map<String, dynamic> values) async {
    await _c.from('money_records').insert({...values, 'owner_id': uid, 'book': book.db});
  }

  Future<void> update(String id, Map<String, dynamic> values) async {
    await _c.from('money_records').update(values).eq('id', id);
  }

  Future<void> delete(String id) async {
    await _c.from('money_records').delete().eq('id', id);
  }
}
