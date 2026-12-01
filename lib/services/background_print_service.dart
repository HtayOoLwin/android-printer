import 'dart:async';
import 'dart:io';
import 'dart:developer' as developer;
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
import 'local_print_server.dart';

const _notificationId = 9017;
final _windowsEvents = StreamController<Map<String, dynamic>?>.broadcast();
Future<void> Function()? _windowsStop;
Future<void>? _windowsStopping;
bool _windowsStarting = false;

Future<void> initializePrinterBackgroundService() async {
  if (Platform.isWindows) return;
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
  if (Platform.isWindows) return Future.value(_windowsStop != null || _windowsStarting || _windowsStopping != null);
  return FlutterBackgroundService().isRunning();
}

Future<void> startPrinterBackgroundService() async {
  if (Platform.isWindows) {
    if (_windowsStarting || _windowsStop != null) return;
    _windowsStarting = true;
    try {
      await _windowsStopping;
      _windowsStop = await _startWorker(null);
    } finally {
      _windowsStarting = false;
    }
    return;
  }
  final service = FlutterBackgroundService();
  final running = await service.isRunning();

  if (!running) {
    await service.startService();
  }
}

Future<void> stopPrinterBackgroundService() async {
  if (Platform.isWindows) {
    while (_windowsStarting) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (_windowsStopping != null) {
      await _windowsStopping;
      return;
    }
    final stop = _windowsStop;
    if (stop == null) return;
    _windowsStop = null;
    final pending = stop();
    _windowsStopping = pending;
    try { await pending; } finally { _windowsStopping = null; }
    return;
  }
  FlutterBackgroundService().invoke('stopService');
}

Stream<Map<String, dynamic>?> printerBackgroundStatusStream() {
  if (Platform.isWindows) return _windowsEvents.stream;
  return FlutterBackgroundService().on('worker_status');
}

@pragma('vm:entry-point')
void printerBackgroundOnStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();
  await _startWorker(service);
}

Future<Future<void> Function()> _startWorker(ServiceInstance? service) async {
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
  bool stopping = false;
  Timer? timer;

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

    final event = <String, dynamic>{
        'message': message,
        'pending': pending,
        'error': error,
        'time': DateTime.now().toIso8601String(),
    };
    if (service == null) {
      _windowsEvents.add(event);
    } else {
      service.invoke('worker_status', event);
    }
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
  ) async {
    final bytes = await ticketBuilder.build(
      paperWidth: printer.paperWidth,
      rasterMode: printer.rasterMode,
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
    );
  }

  Future<void> printCashierBill(
    CashierBillJob job,
    PrinterConfig printer,
  ) async {
    if (job.renderMode != 'HTML') {
      throw StateError('Unsupported cashier bill mode: ${job.renderMode}');
    }
    final renderTimer = Stopwatch()..start();
    final bytes = await billBuilder.build(
      htmlContent: job.htmlContent,
      paperWidth: printer.paperWidth,
      rasterMode: printer.rasterMode,
    );
    final renderMs = renderTimer.elapsedMilliseconds;
    if (printer.connectionType == PrinterConnectionType.wifi) {
      final metrics = await wifiService.printBytes(
        ip: printer.ip,
        port: printer.port,
        bytes: bytes,
        optimizeTcp: true,
      );
      final diagnostic = '${printer.name} | ${metrics.describe(renderMs: renderMs)}';
      developer.log(diagnostic, name: 'PrinterPerformance');
      // Diagnostics must never change the outcome of an already sent job.
      try {
        final event = <String, dynamic>{'performance': diagnostic};
        if (service == null) {
          _windowsEvents.add(event);
        } else {
          service.invoke('worker_status', event);
        }
      } catch (_) {}
    } else {
      if (printer.bluetoothMac.isEmpty) {
        throw StateError('Missing Bluetooth MAC for cashier printer.');
      }
      await bluetoothService.printBytes(
        macAddress: printer.bluetoothMac,
        bytes: bytes,
      );
    }
  }

  Future<void> runCashierCycle(
    ErpNextPrintService client,
    List<PrinterConfig> printers,
  ) async {
    // Only claim bills when an explicitly saved Cashier printer exists.
    final cashier = findPrinter(printers, 'Cashier');
    if (cashier == null) return;
    final job = await client.claimCashierBill([cashier.name]);
    if (job == null) return;
    try {
      await emitStatus('Printing cashier bill ${job.name}');
      await printCashierBill(job, cashier);
    } catch (error) {
      await client.reportCashierBillResult(
        jobName: job.name,
        status: 'Failed',
        errorMessage: error.toString(),
      );
      rethrow;
    }
    // Never send a failure report if printing succeeded but ACK failed:
    // the physical paper may have printed. Server timeout needs manual review.
    await client.reportCashierBillResult(
      jobName: job.name,
      status: 'Printed',
    );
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

  final localServer = LocalPrintServer(
    loadPrinters: printerSettingsStore.loadPrinters,
    printKitchen: printJob,
    printCashier: printCashierBill,
  );
  Future<void> runCycle() async {
    if (processing || stopping) {
      return;
    }

    processing = true;

    try {
      try {
        if (await LocalPrintSettings.enabled()) {
          await localServer.start();
          await localServer.drainOne();
        } else {
          await localServer.stop();
        }
      } catch (error) {
        await emitStatus('Local print error: $error', error: true);
      }
      final client = await getConnectedService();
      // Retry queued printer settings independently of print jobs.
      await counterSyncStore.flush(client);

      // Important: ACK first. If a ticket already reached the printer but the
      // previous server acknowledgement failed, retry the ACK instead of
      // printing the same ticket again.
      await flushPendingAcks(client);

      final printers = await printerSettingsStore.loadPrinters();
      final jobs = await client.getPendingJobs();
      final waitingAckIds = await pendingAckStore.jobIds();

      var printed = 0;
      var failed = 0;
      String? lastError;

      for (final job in jobs) {
        if (waitingAckIds.contains(job.jobId)) {
          continue;
        }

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

        try {
          await emitStatus(
            'Printing ${job.tableNumber} → ${printer.name}',
            pending: jobs.length,
          );

          final claimed = await client.claimKitchenJob(job);
          if (claimed == null) continue;
          await printJob(claimed, printer);

          // Persist the successful printer write before calling ERPNext.
          // If the network drops during ACK, the next cycle retries only ACK.
          final ack = PendingPrintAck.fromJob(claimed);
          await pendingAckStore.add(ack);

          await client.markPrintedValues(
            jobId: ack.jobId,
        salesOrder: ack.salesOrder,
            printerName: ack.printerName,
            items: ack.items,
          );

          await pendingAckStore.remove(ack.jobId);
          printed += 1;
        } catch (error) {
          failed += 1;
          lastError =
              '${job.jobId}: ${error.toString().replaceFirst('Exception: ', '')}';
        }
      }

      try {
        await runCashierCycle(client, printers);
      } catch (error) {
        failed += 1;
        lastError = 'Cashier bill: $error';
      }

      final remaining = await client.getPendingJobs();

      if (failed > 0) {
        await emitStatus(
          'Printed $printed, failed $failed, pending ${remaining.length}. '
          '${lastError ?? ''}',
          pending: remaining.length,
          error: true,
        );
      } else {
        await emitStatus(
          'Running • Printed $printed • Pending ${remaining.length}',
          pending: remaining.length,
        );
      }
    } catch (error) {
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

  Future<void> stop() async {
    if (stopping) return;
    stopping = true;
    timer?.cancel();
    await localServer.stop();
    while (processing) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await localServer.stop();
    await bluetoothService.disconnect();
    service?.stopSelf();
  }
  service?.on('stopService').listen((event) async { await stop(); });

  if (service is AndroidServiceInstance) {
    await service.setAsForegroundService();
  }

  await emitStatus('Auto Print started.');

  timer = Timer.periodic(
    const Duration(seconds: 5),
    (_) => runCycle(),
  );

  unawaited(runCycle());
  return stop;
}
