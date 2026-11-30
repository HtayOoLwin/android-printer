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
    final client = HttpClient();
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

      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();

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
      method: 'GET',
      path: '/api/method/bcn_get_pending_print_jobs',
    );

    final message = response['message'];
    if (message is! Map) {
      return const [];
    }

    if (message['protocol_version'] != 2) {
      throw StateError('Deploy protected kitchen print APIs v2 before printing.');
    }
    final rawJobs = message['jobs'];
    if (rawJobs is! List) {
      return const [];
    }

    return rawJobs
        .map(
          (job) => PrintJob.fromJson(
            Map<String, dynamic>.from(job as Map),
          ),
        )
        .toList();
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
    if (message is! Map || message['job'] == null) return null;
    return CashierBillJob.fromJson(
      Map<String, dynamic>.from(message['job'] as Map),
    );
  }

  Future<void> reportCashierBillResult({
    required String jobName,
    required String status,
    String errorMessage = '',
  }) async {
    if (status != 'Printed' && status != 'Failed') {
      throw ArgumentError.value(status, 'status', 'Expected Printed or Failed');
    }
    await _requestJson(
      method: 'POST',
      path: '/api/method/bcn_print_job_result',
      form: {
        'job_name': jobName,
        'status': status,
        'error_message': errorMessage,
      },
    );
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

  Future<PrintJob?> claimKitchenJob(PrintJob preview) async {
    final response = await _requestJson(
      method: 'POST',
      path: '/api/method/bcn_claim_kitchen_print',
      form: {'sales_order': preview.salesOrder, 'printer_name': preview.printerName},
    );
    final message = response['message'];
    if (message is! Map || message['protocol_version'] != 2) {
      throw StateError('Invalid kitchen claim response.');
    }
    if (message['job'] == null) return null;
    final job = PrintJob.fromJson(Map<String, dynamic>.from(message['job'] as Map));
    if (job.jobId.isEmpty || job.salesOrder != preview.salesOrder ||
        job.printerName != preview.printerName || job.items.isEmpty) {
      throw StateError('Invalid claimed kitchen job; review server claim.');
    }
    return job;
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
    if (jobId.contains('::') || jobId.isEmpty) {
      throw StateError('Legacy ACK requires manual reconciliation before migration.');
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
        message['job_id'] != jobId || message['status'] != 'Printed') {
      throw StateError('Kitchen ACK not confirmed; retained for retry.');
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

    final client = HttpClient();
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

      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();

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
          'ERPNext API error (${response.statusCode}): ${_extractError(body)}',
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
