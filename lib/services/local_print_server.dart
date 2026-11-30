import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/print_job.dart';
import '../models/cashier_bill_job.dart';
import '../models/printer_config.dart';

class LocalPrintSettings {
  static const storage = FlutterSecureStorage();
  static Future<String> token() async {
    final old = await storage.read(key: 'local_print_token_v1');
    if (old != null && old.length >= 32) return old;
    final random = Random.secure();
    final token = base64UrlEncode(List.generate(32, (_) => random.nextInt(256)));
    await storage.write(key: 'local_print_token_v1', value: token);
    return token;
  }
  static Future<bool> enabled() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    return p.getBool('local_print_enabled_v1') ?? false;
  }
  static Future<void> setEnabled(bool value) async {
    final p = await SharedPreferences.getInstance();
    if (!await p.setBool('local_print_enabled_v1', value)) {
      throw StateError('Setting not saved');
    }
  }
  static Future<List<String>> addresses() async =>
      (await NetworkInterface.list(type: InternetAddressType.IPv4))
          .expand((i) => i.addresses)
          .where((a) => !a.isLoopback && !a.isLinkLocal)
          .map((a) => 'http://${a.address}:8080').toList();
}

class LocalPrintServer {
  LocalPrintServer({required this.loadPrinters, required this.printKitchen,
    required this.printCashier});
  final Future<List<PrinterConfig>> Function() loadPrinters;
  final Future<void> Function(PrintJob, PrinterConfig) printKitchen;
  final Future<void> Function(CashierBillJob, PrinterConfig) printCashier;
  static const key = 'local_print_jobs_v1';
  final Map<String, Map<String, dynamic>> jobs = {};
  Future<void> _tail = Future<void>.value();
  HttpServer? _server;
  String _token = '';
  bool _loaded = false;
  Future<T> _serial<T>(Future<T> Function() fn) {
    final next = _tail.then((_) => fn());
    _tail = next.then<void>((_) {}, onError: (Object e, StackTrace s) {});
    return next;
  }
  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    if (!await p.setString(key, jsonEncode(jobs))) {
      throw StateError('Queue persistence failed');
    }
  }
  Future<void> start() async {
    if (_server != null) return;
    _token = await LocalPrintSettings.token();
    if (!_loaded) {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final raw = jsonDecode(p.getString(key) ?? '{}') as Map;
      jobs.clear();
      for (final e in raw.entries) {
        final j = Map<String, dynamic>.from(e.value as Map);
        if (j['status'] == 'Processing') j['status'] = 'Unknown';
        jobs[e.key.toString()] = j;
      }
      await _save();
      _loaded = true;
    }
    _server = await HttpServer.bind(InternetAddress.anyIPv4, 8080);
    _server!.listen((r) { unawaited(_handle(r)); });
  }
  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }
  Map<String,dynamic> status(String id, Map<String,dynamic> j) =>
      {'request_id':id,'status':j['status'],'error':j['error']};
  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    res.headers.contentType = ContentType.json;
    void respond(int code, Object body) {
      res.statusCode = code;
      res.write(jsonEncode(body));
    }
    try {
      if (req.headers.value('authorization') != 'Bearer $_token') {
        respond(401, {'error':'Unauthorized'}); return;
      }
      final path = req.uri.path;
      if (req.method == 'GET' && path == '/health') {
        respond(200, {'ready':true,'version':1}); return;
      }
      if (req.method == 'GET' && path == '/printers') {
        respond(200, {'printers':(await loadPrinters()).map((p)=>p.name).toList()}); return;
      }
      if (req.method == 'GET' && path == '/queue') {
        respond(200, {'jobs':jobs.entries.map((e)=>status(e.key,e.value)).toList()}); return;
      }
      if (req.method == 'GET' && path == '/print/status') {
        final id = req.uri.queryParameters['request_id'] ?? '';
        final j = jobs[id];
        respond(j == null ? 404 : 200, j == null ? {'error':'Not found'} : status(id,j)); return;
      }
      if (req.method != 'POST' || path != '/print') {
        respond(404, {'error':'Not found'}); return;
      }
      final bytes = <int>[];
      await for (final chunk in req.timeout(const Duration(seconds:10))) {
        bytes.addAll(chunk);
        if (bytes.length > 262144) { respond(413, {'error':'Payload too large'}); return; }
      }
      final data = Map<String,dynamic>.from(jsonDecode(utf8.decode(bytes)) as Map);
      final id = data['request_id'];
      final type = data['print_type'];
      final printer = data['printer_name'];
      if (id is! String || !RegExp(r'^[a-zA-Z0-9:_.-]{1,140}$').hasMatch(id) ||
          printer is! String || printer.trim().isEmpty ||
          (type != 'kitchen_order' && type != 'cashier_bill')) {
        throw const FormatException('Invalid job ID, printer or type');
      }
      if (type == 'kitchen_order') {
        final items = data['items'];
        if (items is! List || items.isEmpty || items.length > 200 ||
            items.any((i)=>i is! Map || i['item_name'] is! String ||
                i['qty'] is! num || !(i['qty'] as num).isFinite || (i['qty'] as num)<=0) ||
            data['table_number'] is! String || (data['table_number'] as String).trim().isEmpty) {
          throw const FormatException('Invalid kitchen items or table');
        }
      } else if (data['html_content'] is! String || (data['html_content'] as String).trim().isEmpty) {
        throw const FormatException('Receipt HTML required');
      }
      await _serial(() async {
        final old = jobs[id];
        if (old != null) {
          if (jsonEncode(old['payload']) != jsonEncode(data)) {
            respond(409, {'error':'Request ID payload mismatch'});
          } else { respond(200,status(id,old)); }
          return;
        }
        if (jobs.length >= 10000) { respond(503, {'error':'Queue full'}); return; }
        if (!(await loadPrinters()).any((p)=>p.name.toLowerCase()==printer.toLowerCase())) {
          respond(422, {'error':'Printer not configured'}); return;
        }
        final j = <String,dynamic>{'payload':data,'status':'Pending'};
        jobs[id]=j;
        try { await _save(); } catch (_) { jobs.remove(id); rethrow; }
        respond(202,status(id,j));
      });
    } on FormatException catch (e) {
      respond(400, {'error':e.message});
    } on TypeError {
      respond(400, {'error':'Invalid JSON'});
    } catch (_) {
      respond(500, {'error':'Local print server error'});
    } finally { await res.close(); }
  }
  Future<void> drainOne() => _serial(() async {
    if (!_loaded || _server == null) return;
    for (final e in jobs.entries) {
      final j=e.value;
      if (j['status']!='Pending') continue;
      final data=Map<String,dynamic>.from(j['payload'] as Map);
      final matches=(await loadPrinters()).where((p)=>p.name.toLowerCase()==
          data['printer_name'].toString().toLowerCase());
      if (matches.isEmpty) continue;
      j['status']='Processing';
      try { await _save(); } catch (_) { j['status']='Pending'; rethrow; }
      try {
        if (data['print_type']=='kitchen_order') {
          await printKitchen(PrintJob.fromJson({...data,'job_id':e.key,
            'sales_order':'OFFLINE ${data['sales_order'] ?? e.key}'}),matches.first);
        } else {
          await printCashier(CashierBillJob.fromJson({...data,'name':e.key,
            'render_mode':'HTML'}),matches.first);
        }
        j['status']='Printed';
      } catch (error) {
        j['status']='Unknown'; j['error']=error.toString();
      }
      await _save();
      return;
    }
  });
}
