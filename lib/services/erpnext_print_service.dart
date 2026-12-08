import 'dart:convert';
import 'dart:io';

import '../models/print_job.dart';
import '../models/cashier_bill_job.dart';
import 'server_settings_store.dart';

class ErpNextPrintService {
  ErpNextPrintService({
    required String baseUrl,
  }) : baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), '');

  final String baseUrl;
  String? _sid;

  bool get isLoggedIn => _sid != null && _sid!.isNotEmpty;

  Future<void> login({
    required String username,
    required String password,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.postUrl(
        Uri.parse('$baseUrl/api/method/login'),
      );
      request.headers.contentType =
          ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
      request.write(
        'usr=${Uri.encodeQueryComponent(username)}'
        '&pwd=${Uri.encodeQueryComponent(password)}',
      );

      final response = await request.close().timeout(const Duration(seconds: 20));
      final body = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 30));

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception(
          'ERPNext login failed (${response.statusCode}): ${_extractError(body)}',
        );
      }

      String? sid;
      for (final cookie in response.cookies) {
        if (cookie.name == 'sid') {
          sid = cookie.value;
          break;
        }
      }

      if (sid == null || sid.isEmpty) {
        throw Exception('ERPNext login succeeded but session ID was not returned.');
      }

      _sid = sid;
    } finally {
      client.close(force: true);
    }
  }

  Future<List<PrintJob>> getPendingJobs() async {
    final response = await _requestJson(
      method: 'POST',
      path: '/api/method/bcn_get_pending_print_jobs',
      form: const <String, String>{},
    );

    final message = response['message'];
    if (message is! Map || message['success'] != true || message['api_version'] != 2) {
      throw StateError('Kitchen Print API V2 required. Printing paused.');
    }

    final rawJobs = message['jobs'];
    if (rawJobs is! List) {
      throw StateError('Invalid kitchen job response.');
    }

    final jobs = rawJobs
        .map(
          (job) => PrintJob.fromJson(
            Map<String, dynamic>.from(job as Map),
          ),
        )
        .toList();
    for (final job in jobs) {
      if (job.jobId.isEmpty || job.items.isEmpty ||
          job.items.any((item) => !item.hasValidSnapshot) ||
          job.items.map((item) => item.rowName).toSet().length != job.items.length) {
        throw StateError('Invalid ACK V2 snapshot for ${job.jobId}. Printing paused.');
      }
    }
    return jobs;
  }

  /// Claims at most one Pending BCN Print Job. This call mutates server state.
  Future<CashierBillJob?> claimCashierBill(List<String> printerNames) async {
    if (printerNames.isEmpty) return null;
    final result = await _requestJson(
      method: 'POST',
      path: '/api/method/bcn_print_jobs',
      form: {'printers': jsonEncode(printerNames)},
    );
    final message = result['message'];
    if (message is! Map || message['success'] != true || message['api_version'] != 2) {
      throw StateError('Cashier Print API V2 required.');
    }
    if (message['job'] == null) return null;
    final job = CashierBillJob.fromJson(
      Map<String, dynamic>.from(message['job'] as Map),
    );
    if (job.name.isEmpty || job.attemptCount <= 0) {
      throw StateError('Invalid cashier claim. Review server job before printing.');
    }
    return job;
  }

  Future<void> reportCashierBillResult({
    required String jobName,
    required String status,
    String errorMessage = '',
    int? attemptCount,
  }) async {
    if (status != 'Printed' && status != 'Failed') {
      throw ArgumentError.value(status, 'status', 'Expected Printed or Failed');
    }
    final response = await _requestJson(
      method: 'POST',
      path: '/api/method/bcn_print_job_result',
      form: {
        'job_name': jobName,
        'status': status,
        'error_message': errorMessage,
        if (attemptCount != null) 'attempt_count': attemptCount.toString(),
      },
    );
    final message = response['message'];
    if (message is! Map || message['success'] != true ||
        message['api_version'] != 2 || message['job_name'] != jobName ||
        message['status'] != status ||
        (attemptCount != null && message['attempt_count'] != attemptCount)) {
      throw StateError('Cashier result not confirmed by server.');
    }
  }

  Future<List<Map<String, dynamic>>> getKitchenCounters() async {
    final response = await _requestJson(
      method: 'GET',
      path: '/api/method/bcn_get_kitchen_counter_printers',
    );
    final message = response['message'];
    if (message is! Map || message['success'] != true) {
      throw Exception('Kitchen Counter API failed: ${message.toString()}');
    }
    final rows = message['counters'];
    if (rows is! List) throw Exception('Invalid Kitchen Counter response.');
    return rows.map((row) => Map<String, dynamic>.from(row as Map)).toList();
  }

  Future<void> syncKitchenCounterPrinter(Map<String, String> form) async {
    final response = await _requestJson(
      method: 'POST',
      path: '/api/method/bcn_sync_kitchen_counter_printer',
      form: form,
    );
    final message = response['message'];
    if (message is! Map || message['success'] != true) {
      throw Exception('Printer sync failed: ${message.toString()}');
    }
  }

  Future<void> markPrinted(PrintJob job) {
    return markPrintedValues(
      jobId: job.jobId,
      salesOrder: job.salesOrder,
      printerName: job.printerName,
      items: job.items.map((item) => item.toAckJson()).toList(),
    );
  }

  Future<void> markPrintedValues({
    required String jobId,
    required String salesOrder,
    required String printerName,
    required List<Map<String, dynamic>> items,
  }) async {
    if (jobId.isEmpty || items.isEmpty || items.any((item) =>
        !PrintJobItem.fromJson(item).hasValidSnapshot)) {
      throw StateError('Legacy or invalid pending ACK for $jobId. Review printed paper before migration.');
    }
    final response = await _requestJson(
      method: 'POST',
      path: '/api/method/bcn_update_print_job',
      form: {
        'job_id': jobId,
        'sales_order': salesOrder,
        'printer_name': printerName,
        'success': '1',
        'items': jsonEncode(items),
      },
    );
    final message = response['message'];
    if (message is! Map || message['success'] != true ||
        message['api_version'] != 2 || message['job_id'] != jobId ||
        message['sales_order'] != salesOrder || message['printer_name'] != printerName) {
      throw StateError('Kitchen ACK not confirmed by server.');
    }
    final updated = message['updated_items'];
    final skipped = message['skipped_items'];
    if (updated is! List || skipped is! List) {
      throw StateError('Invalid kitchen ACK response.');
    }
    final confirmed = <String, num>{};
    for (final row in [...updated, ...skipped]) {
      if (row is Map && row['row_name'] is String && row['printed_qty'] is num) {
        confirmed[row['row_name'] as String] = row['printed_qty'] as num;
      }
    }
    for (final item in items) {
      final qty = confirmed[item['row_name']];
      if (qty == null || !qty.isFinite || qty + 0.000001 < (item['target_printed_qty'] as num)) {
        throw StateError('Kitchen ACK incomplete for $jobId.');
      }
    }
  }

  Future<Map<String, dynamic>> _requestJson({
    required String method,
    required String path,
    Map<String, String>? form,
    bool allowRetry = true,
  }) async {
    if (!isLoggedIn) {
      throw Exception('ERPNext is not logged in.');
    }

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = Uri.parse('$baseUrl$path');
      final HttpClientRequest request;

      if (method == 'POST') {
        request = await client.postUrl(uri);
      } else {
        request = await client.getUrl(uri);
      }

      request.cookies.add(Cookie('sid', _sid!));

      if (form != null) {
        request.headers.contentType =
            ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');

        request.write(
          form.entries
              .map(
                (entry) =>
                    '${Uri.encodeQueryComponent(entry.key)}='
                    '${Uri.encodeQueryComponent(entry.value)}',
              )
              .join('&'),
        );
      }

      final response = await request.close().timeout(const Duration(seconds: 20));
      final body = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 30));

      if (response.statusCode == 401 || response.statusCode == 403) {
        _sid = null;
        if (allowRetry) {
          final saved = await ServerSettingsStore().load();
          final normalizedUrl = saved.baseUrl.replaceAll(RegExp(r'/+$'), '');
          if (saved.rememberMe &&
              saved.username.isNotEmpty &&
              saved.password.isNotEmpty &&
              normalizedUrl == baseUrl) {
            await login(username: saved.username, password: saved.password);
            return _requestJson(
              method: method,
              path: path,
              form: form,
              allowRetry: false,
            );
          }
        }
        throw Exception('ERPNext session expired. Please login again.');
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception(
          'ERPNext API error ($method $path, ${response.statusCode}): ${_extractError(body)}',
        );
      }

      if (body.trim().isEmpty) {
        return <String, dynamic>{};
      }

      return Map<String, dynamic>.from(jsonDecode(body) as Map);
    } finally {
      client.close(force: true);
    }
  }

  String _extractError(String body) {
    try {
      final data = jsonDecode(body);
      if (data is Map) {
        final message = data['message'] ??
            data['exception'] ??
            data['_server_messages'];
        if (message != null) {
          return message.toString();
        }
      }
    } catch (_) {
      // Fall back to raw text below.
    }

    final clean = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.isEmpty) {
      return 'Unknown server error';
    }

    return clean.length > 300 ? clean.substring(0, 300) : clean;
  }
}
