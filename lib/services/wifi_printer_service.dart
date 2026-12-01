import 'dart:io';
import 'dart:developer' as developer;

class WifiPrintMetrics {
  const WifiPrintMetrics({
    required this.byteCount,
    required this.connectMs,
    required this.flushMs,
    required this.closeMs,
    required this.noDelay,
  });

  final int byteCount;
  final int connectMs;
  final int flushMs;
  final int closeMs;
  final bool noDelay;

  String describe({int? renderMs}) =>
      'Data: $byteCount bytes | TCP connect: $connectMs ms | '
      'Socket flush: $flushMs ms | Close: $closeMs ms | '
      'TCP_NODELAY: ${noDelay ? "ON" : "Unavailable"}'
      '${renderMs == null ? "" : " | Render: $renderMs ms"}';
}

class WifiPrinterService {
  Future<int> testConnection({
    required String ip,
    required int port,
  }) async {
    final timer = Stopwatch()..start();
    final socket = await Socket.connect(
      ip,
      port,
      timeout: const Duration(seconds: 5),
    );
    final connectMs = timer.elapsedMilliseconds;
    await socket.close();
    return connectMs;
  }

  Future<WifiPrintMetrics> printBytes({
    required String ip,
    required int port,
    required List<int> bytes,
    bool optimizeTcp = false,
  }) async {
    final timer = Stopwatch()..start();
    final socket = await Socket.connect(
      ip,
      port,
      timeout: const Duration(seconds: 5),
    );
    final connectMs = timer.elapsedMilliseconds;
    var noDelay = false;
    var flushMs = 0;
    var closeMs = 0;
    try {
      // Opt in for cashier only; do not change kitchen transport.
      if (optimizeTcp) {
        try {
          noDelay = socket.setOption(SocketOption.tcpNoDelay, true);
        } catch (_) {
          // Unsupported option: keep the existing transport.
        }
      }
      timer.reset();
      socket.add(bytes);
      await socket.flush();
      flushMs = timer.elapsedMilliseconds;
    } finally {
      timer.reset();
      await socket.close();
      closeMs = timer.elapsedMilliseconds;
    }
    final metrics = WifiPrintMetrics(
      byteCount: bytes.length,
      connectMs: connectMs,
      flushMs: flushMs,
      closeMs: closeMs,
      noDelay: noDelay,
    );
    if (optimizeTcp) {
      developer.log('$ip:$port | ${metrics.describe()}',
          name: 'PrinterPerformance');
    }
    return metrics;
  }
}
