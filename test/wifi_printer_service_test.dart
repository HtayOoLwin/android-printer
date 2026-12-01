import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:android_printer/services/wifi_printer_service.dart';

void main() {
  test('TCP metrics preserve exact print bytes', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final received = Completer<List<int>>();
    final subscription = server.listen((socket) {
      final data = <int>[];
      socket.listen(data.addAll, onDone: () {
        received.complete(data);
        socket.destroy();
      }, onError: (Object error) {
        if (!received.isCompleted) received.completeError(error);
        socket.destroy();
      });
    });
    try {
      final payload = [0x1b, 0x40, 0x41, 0x0a];
      final metrics = await WifiPrinterService().printBytes(
        ip: '127.0.0.1', port: server.port, bytes: payload, optimizeTcp: true,
      );
      expect(await received.future.timeout(const Duration(seconds: 5)), payload);
      expect(metrics.byteCount, payload.length);
      expect(metrics.connectMs, greaterThanOrEqualTo(0));
      expect(metrics.flushMs, greaterThanOrEqualTo(0));
    } finally {
      await subscription.cancel();
      await server.close();
    }
  });
}
