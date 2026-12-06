/// Record keeping: what farmers spend and earn, and what vets make.
/// Rows come from my_money_entries() in
/// supabase/migrations/20261206000000_money_records.sql.
library;

import 'package:flutter/material.dart';

/// Which set of records: a farmer's farm, or a vet's practice.
enum Book { farm, vet }

extension BookName on Book {
  String get db => this == Book.farm ? 'farm' : 'vet';
}

/// Categories people can pick when they add a record. The database checks
/// the same lists. Translation key for each: 'rc_<category>'.
const farmOutCategories = [
  'feed',
  'medicine',
  'antibiotics',
  'vaccines',
  'boosters',
  'chicks',
  'disinfectant',
  'equipment',
  'labour',
  'transport',
  'vet_fees',
  'utilities',
  'other',
];
const farmInCategories = ['bird_sales', 'egg_sales', 'manure_sales', 'other'];
const vetInCategories = ['medicine_sales', 'travel_charges', 'other'];
const vetOutCategories = ['drugs_supplies', 'transport', 'equipment', 'other'];

List<String> categoriesFor(Book book, {required bool moneyIn}) => switch (book) {
      Book.farm => moneyIn ? farmInCategories : farmOutCategories,
      Book.vet => moneyIn ? vetInCategories : vetOutCategories,
    };

IconData categoryIcon(String category) => switch (category) {
      'feed' => Icons.grass,
      'medicine' => Icons.medication_outlined,
      'antibiotics' => Icons.vaccines_outlined,
      'vaccines' => Icons.vaccines,
      'boosters' => Icons.bolt,
      'chicks' => Icons.egg_outlined,
      'disinfectant' => Icons.sanitizer_outlined,
      'equipment' => Icons.build_outlined,
      'labour' => Icons.people_outline,
      'transport' => Icons.local_shipping_outlined,
      'vet_fees' => Icons.medical_services_outlined,
      'utilities' => Icons.water_drop_outlined,
      'bird_sales' => Icons.sell_outlined,
      'egg_sales' => Icons.egg_alt_outlined,
      'manure_sales' => Icons.compost,
      'medicine_sales' => Icons.medication_liquid_outlined,
      'travel_charges' => Icons.directions_car_outlined,
      'drugs_supplies' => Icons.inventory_2_outlined,
      'job_fees' => Icons.assignment_turned_in_outlined,
      'coopiq_fee' => Icons.percent,
      _ => Icons.more_horiz,
    };

double _d(dynamic v) => v == null ? 0 : (v is num ? v.toDouble() : double.tryParse(v.toString()) ?? 0);
double? _dn(dynamic v) => v == null ? null : _d(v);
String? _s(dynamic v) => (v == null || v.toString().isEmpty) ? null : v.toString();

/// One line in someone's records. source is 'manual' for things they typed
/// in, 'job' for a completed CoopIQ request and 'commission' for CoopIQ's
/// share of a vet's fee. Only manual entries can be edited.
class MoneyEntry {
  final String source, id, direction, category;
  final double amount;
  final String? item, unit, supplier, flockId, note;
  final double? quantity;
  final DateTime date;

  const MoneyEntry({
    required this.source,
    required this.id,
    required this.direction,
    required this.category,
    required this.amount,
    this.item,
    this.unit,
    this.supplier,
    this.flockId,
    this.note,
    this.quantity,
    required this.date,
  });

  bool get manual => source == 'manual';
  bool get moneyIn => direction == 'in';
  double get signed => moneyIn ? amount : -amount;

  factory MoneyEntry.fromRow(Map<String, dynamic> r) {
    final raw = (r['occurred_on'] ?? '').toString();
    final parsed = raw.length >= 10 ? DateTime.tryParse(raw.substring(0, 10)) : null;
    return MoneyEntry(
      source: (r['source'] ?? 'manual').toString(),
      id: (r['id'] ?? '').toString(),
      direction: (r['direction'] ?? 'out').toString(),
      category: (r['category'] ?? 'other').toString(),
      amount: _d(r['amount']),
      item: _s(r['item']),
      unit: _s(r['unit']),
      supplier: _s(r['supplier']),
      flockId: _s(r['flock_id']),
      note: _s(r['note']),
      quantity: _dn(r['quantity']),
      date: parsed ?? DateTime.now(),
    );
  }
}

/// Totals for a list of entries.
class MoneySummary {
  final double moneyIn, moneyOut;
  final Map<String, double> inByCategory, outByCategory;
  final int jobs;

  const MoneySummary({
    required this.moneyIn,
    required this.moneyOut,
    required this.inByCategory,
    required this.outByCategory,
    required this.jobs,
  });

  double get net => moneyIn - moneyOut;

  factory MoneySummary.of(Iterable<MoneyEntry> entries) {
    var inSum = 0.0, outSum = 0.0, jobs = 0;
    final inBy = <String, double>{}, outBy = <String, double>{};
    for (final e in entries) {
      if (e.moneyIn) {
        inSum += e.amount;
        inBy[e.category] = (inBy[e.category] ?? 0) + e.amount;
      } else {
        outSum += e.amount;
        outBy[e.category] = (outBy[e.category] ?? 0) + e.amount;
      }
      if (e.source == 'job') jobs++;
    }
    return MoneySummary(moneyIn: inSum, moneyOut: outSum, inByCategory: inBy, outByCategory: outBy, jobs: jobs);
  }

  /// Largest first, for the "where the money went" bars.
  static List<MapEntry<String, double>> sorted(Map<String, double> m) =>
      m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
}

enum RecordPeriod { thisMonth, lastMonth, thisYear, all }

extension RecordPeriodRange on RecordPeriod {
  String get labelKey => switch (this) {
        RecordPeriod.thisMonth => 'rec_period_month',
        RecordPeriod.lastMonth => 'rec_period_last',
        RecordPeriod.thisYear => 'rec_period_year',
        RecordPeriod.all => 'rec_period_all',
      };

  /// First and last day (inclusive). Null means no limit.
  (DateTime?, DateTime?) range([DateTime? now]) {
    final n = now ?? DateTime.now();
    return switch (this) {
      RecordPeriod.thisMonth => (DateTime(n.year, n.month, 1), DateTime(n.year, n.month + 1, 0)),
      RecordPeriod.lastMonth => (DateTime(n.year, n.month - 1, 1), DateTime(n.year, n.month, 0)),
      RecordPeriod.thisYear => (DateTime(n.year, 1, 1), DateTime(n.year, 12, 31)),
      RecordPeriod.all => (null, null),
    };
  }
}

/// A farmer's batch, for linking records to it.
class BatchOption {
  final String id, name, status;
  final int birds;
  final DateTime start;

  const BatchOption({required this.id, required this.name, required this.status, required this.birds, required this.start});

  bool get active => status == 'active';

  factory BatchOption.fromRow(Map<String, dynamic> r) {
    final raw = (r['start_date'] ?? '').toString();
    final start = raw.length >= 10 ? DateTime.tryParse(raw.substring(0, 10)) : null;
    return BatchOption(
      id: r['id'].toString(),
      name: (r['name'] ?? 'Batch').toString(),
      status: (r['status'] ?? 'active').toString(),
      birds: (r['bird_count'] is num) ? (r['bird_count'] as num).toInt() : int.tryParse('${r['bird_count']}') ?? 0,
      start: start ?? DateTime.now(),
    );
  }
}

/// yyyy-mm-dd for date columns.
String dateParam(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
