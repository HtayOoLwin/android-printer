import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/print_job.dart';

class PendingPrintAck {
  const PendingPrintAck({
    required this.jobId,
    required this.salesOrder,
    required this.printerName,
    required this.items,
  });

  final String jobId;
  final String salesOrder;
  final String printerName;
  final List<Map<String, dynamic>> items;

  factory PendingPrintAck.fromJob(PrintJob job) {
    return PendingPrintAck(
      jobId: job.jobId,
      salesOrder: job.salesOrder,
      printerName: job.printerName,
      items: job.items.map((item) => item.toAckJson()).toList(),
    );
  }

  Map<String, dynamic> toJson() => {
        'job_id': jobId,
        'sales_order': salesOrder,
        'printer_name': printerName,
        'items': items,
      };

  factory PendingPrintAck.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>?) ?? const [];

    return PendingPrintAck(
      jobId: (json['job_id'] ?? '').toString(),
      salesOrder: (json['sales_order'] ?? '').toString(),
      printerName: (json['printer_name'] ?? '').toString(),
      items: rawItems
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList(),
    );
  }
}

class PendingAckStore {
  static const _key = 'pending_print_acks_v1';
  Future<void> _tail = Future<void>.value();
  Future<void> _serial(Future<void> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object e, StackTrace st) {});
    return next;
  }

  Future<List<PendingPrintAck>> load() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString(_key);

    if (raw == null || raw.trim().isEmpty) {
      return const [];
    }

    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .map(
            (item) => PendingPrintAck.fromJson(
              Map<String, dynamic>.from(item as Map),
            ),
          )
          .where((ack) => ack.jobId.isNotEmpty)
          .toList();
    } catch (_) {
      throw StateError('Pending ACK storage is unreadable. Review before printing.');
    }
  }

  Future<void> add(PendingPrintAck ack) => _serial(() async {
    final current = await load();

    if (current.any((item) => item.jobId == ack.jobId)) {
      return;
    }

    await _save([...current, ack]);
  });

  Future<void> remove(String jobId) => _serial(() async {
    final current = await load();
    await _save(
      current.where((item) => item.jobId != jobId).toList(),
    );
  });

  Future<Set<String>> jobIds() async {
    final current = await load();
    return current.map((item) => item.jobId).toSet();
  }

  Future<void> _save(List<PendingPrintAck> items) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(
      _key,
      jsonEncode(items.map((item) => item.toJson()).toList()),
    );
    if (!saved) throw StateError('Could not persist pending print acknowledgement');
  }
}

 
/// Record an attempted write before handing bytes to a physical printer.
/// A surviving marker means the delivery outcome requires human review.
class PrintDeliveryStore {
  PrintDeliveryStore(String baseUrl)
      : _prefix = 'print_delivery_v1_${Uri.encodeComponent(baseUrl)}_';
  final String _prefix;

  Future<bool> isUncertain(String jobId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return prefs.getBool('${_prefix}kitchen_$jobId') ?? false;
  }

  Future<void> beginKitchen(String jobId) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool('${_prefix}kitchen_$jobId', true)) {
      throw StateError('Could not persist print delivery marker');
    }
  }

  Future<void> clearKitchen(String jobId) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove('${_prefix}kitchen_$jobId')) {
      throw StateError('Could not clear print delivery marker');
    }
  }

  Future<Map<String, dynamic>?> loadCashier() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString('${_prefix}cashier');
    if (raw == null) return null;
    return Map<String, dynamic>.from(jsonDecode(raw) as Map);
  }

  Future<void> saveCashier(String name, String status, [String error = '', int? attemptCount]) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString('${_prefix}cashier', jsonEncode({
      'name': name, 'status': status, 'error': error,
      'attempt_count': attemptCount,
    }))) {
      throw StateError('Could not persist cashier delivery state');
    }
  }

  Future<void> clearCashier() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove('${_prefix}cashier')) {
      throw StateError('Could not clear cashier delivery state');
    }
  }
}
