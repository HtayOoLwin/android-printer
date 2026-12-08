import 'dart:async';
import 'dart:ui';

import 'package:flutter_background_service/flutter_background_service.dart';

import '../models/print_job.dart';
import '../models/cashier_bill_job.dart';
import '../models/printer_config.dart';
import 'bluetooth_printer_service.dart';
import 'cashier_bill_ticket_builder.dart';
import 'erpnext_print_service.dart';
import 'kitchen_ticket_builder.dart';
import 'kitchen_counter_sync_store.dart';
import 'pending_ack_store.dart';
import 'printer_settings_store.dart';
import 'server_settings_store.dart';
import 'wifi_printer_service.dart';

const _notificationId = 9017;

Future<void> initializePrinterBackgroundService() async {
  final service = FlutterBackgroundService();

  await service.configure(
    androidConfiguration: AndroidConfiguration(
      onStart: printerBackgroundOnStart,
      autoStart: false,
      isForegroundMode: true,
      initialNotificationTitle: 'BCN Printer Worker',
      initialNotificationContent: 'Ready for auto printing',
      foregroundServiceNotificationId: _notificationId,
      foregroundServiceTypes: const [
        AndroidForegroundType.connectedDevice,
      ],
    ),
    iosConfiguration: IosConfiguration(
      autoStart: false,
      onForeground: printerBackgroundOnStart,
    ),
  );
}

Future<bool> isPrinterBackgroundRunning() {
  return FlutterBackgroundService().isRunning();
}

Future<void> startPrinterBackgroundService() async {
  final service = FlutterBackgroundService();
  final running = await service.isRunning();

  if (!running) {
    await service.startService();
  }
}

void stopPrinterBackgroundService() {
  FlutterBackgroundService().invoke('stopService');
}

Stream<Map<String, dynamic>?> printerBackgroundStatusStream() {
  return FlutterBackgroundService().on('worker_status');
}

@pragma('vm:entry-point')
void printerBackgroundOnStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();

  final printerSettingsStore = PrinterSettingsStore();
  final counterSyncStore = KitchenCounterSyncStore();
  final serverSettingsStore = ServerSettingsStore();
  final pendingAckStore = PendingAckStore();
  final wifiService = WifiPrinterService();
  final bluetoothService = BluetoothPrinterService();
  final ticketBuilder = KitchenTicketBuilder();
  final billBuilder = CashierBillTicketBuilder();

  ErpNextPrintService? erpNextService;
  bool processing = false;
  Timer? timer;
  CashierBillJob? waitingCashierJob;
  bool stopping = false;
  int failures = 0;
  final retryAfter = <String, DateTime>{};
  final retryCounts = <String, int>{};
  String keyFor(PrinterConfig p) => p.connectionType == PrinterConnectionType.wifi
      ? 'wifi:${p.ip.trim()}:${p.port}' : 'bluetooth';
  bool ready(String key) => !(retryAfter[key]?.isAfter(DateTime.now()) ?? false);
  void recover(String key) { retryAfter.remove(key); retryCounts.remove(key); }
  void defer(String key) {
    final count = (retryCounts[key] ?? 0) + 1;
    retryCounts[key] = count;
    retryAfter[key] = DateTime.now().add(Duration(seconds: count == 1 ? 5 : count == 2 ? 10 : 20));
  }

  Future<void> emitStatus(
    String message, {
    int? pending,
    bool error = false,
  }) async {
    if (service is AndroidServiceInstance) {
      await service.setForegroundNotificationInfo(
        title: error ? 'BCN Printer Worker - Error' : 'BCN Printer Worker',
        content: message,
      );
    }

    service.invoke(
      'worker_status',
      {
        'message': message,
        'pending': pending,
        'error': error,
        'time': DateTime.now().toIso8601String(),
      },
    );
  }

  Future<ErpNextPrintService> getConnectedService() async {
    if (erpNextService != null && erpNextService!.isLoggedIn) {
      return erpNextService!;
    }

    final settings = await serverSettingsStore.load();

    if (settings.baseUrl.trim().isEmpty ||
        settings.username.trim().isEmpty ||
        settings.password.isEmpty) {
      throw Exception('ERPNext login settings are incomplete.');
    }

    final client = ErpNextPrintService(
      baseUrl: settings.baseUrl,
    );

    await client.login(
      username: settings.username,
      password: settings.password,
    );

    erpNextService = client;
    return client;
  }

  PrinterConfig? findPrinter(
    List<PrinterConfig> printers,
    String printerName,
  ) {
    final target = printerName.trim().toLowerCase();

    for (final printer in printers) {
      if (printer.name.trim().toLowerCase() == target) {
        return printer;
      }
    }

    return null;
  }

  Future<void> printJob(
    PrintJob job,
    PrinterConfig printer,
    Future<void> Function() beforeSend,
  ) async {
    final bytes = await ticketBuilder.build(
      paperWidth: printer.paperWidth,
      tableNumber: job.tableNumber,
      salesOrder: job.salesOrder,
      waiterName: job.waiterName,
      orderDateTime: job.orderDateTime,
      items: job.items
          .map(
            (item) => KitchenTicketItem(
              itemName: item.itemName,
              qty: item.qty,
              uom: item.uom,
              kitchenNote: item.kitchenNote,
              isFoc: item.isFoc,
              isParcel: item.isParcel,
            ),
          )
          .toList(),
      orderNote: job.orderNote,
    );

    if (printer.connectionType == PrinterConnectionType.wifi) {
      await wifiService.printBytes(
        ip: printer.ip,
        port: printer.port,
        bytes: bytes,
        connectionAttempts: 1,
        beforeSend: beforeSend,
      );
      return;
    }

    if (printer.bluetoothMac.isEmpty) {
      throw Exception(
        'Bluetooth MAC address is missing for ${printer.name}.',
      );
    }

    await bluetoothService.printBytes(
      macAddress: printer.bluetoothMac,
      bytes: bytes,
      beforeSend: beforeSend,
    );
  }

  Future<void> printCashierBill(
    CashierBillJob job,
    PrinterConfig printer,
    Future<void> Function() beforeSend,
  ) async {
    if (job.renderMode != 'HTML') {
      throw StateError('Unsupported cashier bill mode: ${job.renderMode}');
    }
    final bytes = await billBuilder.build(
      htmlContent: job.htmlContent,
      paperWidth: printer.paperWidth,
    );
    if (printer.connectionType == PrinterConnectionType.wifi) {
      await wifiService.printBytes(
        ip: printer.ip,
        port: printer.port,
        bytes: bytes,
        connectionAttempts: 1,
        beforeSend: beforeSend,
      );
    } else {
      if (printer.bluetoothMac.isEmpty) {
        throw StateError('Missing Bluetooth MAC for cashier printer.');
      }
      await bluetoothService.printBytes(
        macAddress: printer.bluetoothMac,
        bytes: bytes,
        beforeSend: beforeSend,
      );
    }
  }

  Future<void> runCashierCycle(
    ErpNextPrintService client,
    List<PrinterConfig> printers,
  ) async {
    final delivery = PrintDeliveryStore(client.baseUrl);
    final previous = await delivery.loadCashier();
    if (previous != null) {
      final status = previous['status'] == 'Sending' ? 'Failed' : previous['status'].toString();
      await client.reportCashierBillResult(
        jobName: previous['name'].toString(),
        attemptCount: previous['attempt_count'] as int?,
        status: status,
        errorMessage: previous['status'] == 'Sending'
            ? 'Delivery uncertain after restart. Check paper before reprint.'
            : (previous['error'] ?? '').toString(),
      );
      await delivery.clearCashier();
    }
    final cashier = findPrinter(printers, 'Cashier');
    if (stopping) return;
    if (cashier == null) {
      throw StateError('Saved Cashier printer not found.');
    }
    // Avoid claiming a new receipt when the local printer is unreachable.
    if (waitingCashierJob == null && cashier.connectionType == PrinterConnectionType.wifi) {
      try {
        await wifiService.testConnection(ip: cashier.ip, port: cashier.port);
      } catch (error) {
        throw StateError('Cashier connection ${cashier.ip}:${cashier.port}: $error');
      }
    }
    final job = waitingCashierJob ?? await client.claimCashierBill([cashier.name]);
    if (job == null) return;
    waitingCashierJob = job;
    try {
      await emitStatus('Printing cashier bill ${job.name}');
      await printCashierBill(job, cashier, () async {
        if (stopping) throw PrinterConnectionException('Worker stopping');
        await delivery.saveCashier(job.name, 'Sending', '', job.attemptCount);
      });
    } on PrinterConnectionException {
      // No bytes were sent. Retry on the next cycle.
      rethrow;
    } catch (error) {
      waitingCashierJob = null;
      await delivery.saveCashier(job.name, 'Failed', error.toString(), job.attemptCount);
      rethrow;
    }
    waitingCashierJob = null;
    await delivery.saveCashier(job.name, 'Printed', '', job.attemptCount);
    await client.reportCashierBillResult(jobName: job.name, status: 'Printed', attemptCount: job.attemptCount);
    await delivery.clearCashier();
  }

  Future<void> flushPendingAcks(
    ErpNextPrintService client,
  ) async {
    final pendingAcks = await pendingAckStore.load();

    for (final ack in pendingAcks) {
      await client.markPrintedValues(
        jobId: ack.jobId,
        salesOrder: ack.salesOrder,
        printerName: ack.printerName,
        items: ack.items,
      );

      await pendingAckStore.remove(ack.jobId);
    }
  }

  Future<void> runCycle() async {
    if (processing || stopping) {
      return;
    }

    processing = true;

    try {
      final client = await getConnectedService();
      final printers = await printerSettingsStore.loadPrinters();
      final issues = <String>[];
      var printed = 0;
      var failed = 0;
      String? lastError;

      // Settings sync failure must not block either print path.
      try {
        await counterSyncStore.flush(client);
      } catch (error) {
        issues.add('Printer settings sync: $error');
      }

      // Preserve kitchen ACK-before-print safety. If reconciliation fails,
      // skip kitchen printing for this cycle, but still handle cashier jobs.
      var jobs = <PrintJob>[];
      var waitingAckIds = <String>{};
      var kitchenReady = false;
      try {
        await flushPendingAcks(client);
        jobs = await client.getPendingJobs();
        waitingAckIds = (await pendingAckStore.jobIds()).toSet();
        kitchenReady = true;
      } catch (error) {
        issues.add('Kitchen polling/ACK: $error');
        jobs = <PrintJob>[];
      }
      final delivery = PrintDeliveryStore(client.baseUrl);
      final queues = <String, List<PrintJob>>{};
      final assigned = <String, PrinterConfig>{};
      final seen = <String>{};
      final completed = <String>{};

      for (final job in jobs) {
        if (stopping) break;
        if (waitingAckIds.contains(job.jobId)) continue;
        if (await delivery.isUncertain(job.jobId)) {
          failed += 1;
          lastError = '${job.jobId}: delivery uncertain; check paper before retrying';
          continue;
        }
        if (job.jobId.isEmpty || !seen.add(job.jobId)) continue;

        final printer = findPrinter(
          printers,
          job.printerName,
        );

        if (printer == null) {
          failed += 1;
          lastError =
              '${job.jobId}: saved printer "${job.printerName}" not found';
          continue;
        }

        assigned[job.jobId] = printer;
        (queues[keyFor(printer)] ??= []).add(job);
      }

      Future<void> processQueue(String key, List<PrintJob> queue) async {
        if (!ready(key)) return;
        for (final job in queue) {
          if (stopping) break;
          final printer = assigned[job.jobId]!;
          try {
            await printJob(job, printer, () async {
              if (stopping) throw PrinterConnectionException('Worker stopping');
              await delivery.beginKitchen(job.jobId);
            });
            final ack = PendingPrintAck.fromJob(job);
            await pendingAckStore.add(ack);
            await delivery.clearKitchen(job.jobId);
            completed.add(job.jobId);
            printed++;
            recover(key);
          } catch (error) {
            defer(key);
            failed++;
            lastError = '${job.jobId}: $error';
            break;
          }
        }
      }

      final cashier = findPrinter(printers, 'Cashier');
      final cashierKey = cashier == null ? null : keyFor(cashier);
      await Future.wait<void>([
        for (final entry in queues.entries)
          if (entry.key != cashierKey) processQueue(entry.key, entry.value),
        () async {
          if (!stopping && (cashierKey == null || ready(cashierKey))) {
            try {
              await runCashierCycle(client, printers);
              if (cashierKey != null) recover(cashierKey);
            } catch (error) {
              if (cashierKey != null) defer(cashierKey);
              failed++;
              issues.add('Cashier bill: $error');
            }
          }
          if (cashierKey != null && queues.containsKey(cashierKey)) {
            await processQueue(cashierKey, queues[cashierKey]!);
          }
        }(),
      ]);
      if (kitchenReady) {
        try {
          await flushPendingAcks(client);
        } catch (error) {
          issues.add('Kitchen ACK: $error');
        }
      }
      final remainingCount = jobs.where((j) => !completed.contains(j.jobId)).length;
      failures = 0;

      if (lastError != null) issues.add(lastError!);
      if (issues.any((message) =>
          message.contains('session expired') ||
          message.contains('not logged in'))) {
        erpNextService = null;
      }
      if (failed > 0 || issues.isNotEmpty) {
        await emitStatus(
          'Kitchen printed $printed, failed $failed, pending $remainingCount. '
          '${issues.join(' | ')}',
          pending: remainingCount,
          error: true,
        );
      } else {
        await emitStatus(
          'Running • Printed $printed • Pending ${remainingCount}',
          pending: remainingCount,
        );
      }
    } catch (error) {
      failures++;
      final message = error.toString().replaceFirst('Exception: ', '');

      if (message.contains('session expired') ||
          message.contains('not logged in')) {
        erpNextService = null;
      }

      await emitStatus(
        message,
        error: true,
      );
    } finally {
      processing = false;
    }
  }

  service.on('stopService').listen((event) async {
    stopping = true;
    timer?.cancel();
    while (processing) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await bluetoothService.disconnect();
    service.stopSelf();
  });

  if (service is AndroidServiceInstance) {
    await service.setAsForegroundService();
  }

  await emitStatus('Auto Print started.');

  Future<void> tick() async {
    if (stopping) return;
    await runCycle();
    if (stopping) return;
    final seconds = failures <= 1 ? 5 : failures == 2 ? 10 : failures == 3 ? 20 : 30;
    timer = Timer(Duration(seconds: seconds), () { unawaited(tick()); });
  }
  await tick();
}
