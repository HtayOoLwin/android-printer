import 'dart:async';
import 'dart:io';

class PrinterConnectionException implements Exception {
  PrinterConnectionException(this.message);
  final String message;
  @override
  String toString() => message;
}

class PrinterDeliveryUncertainException implements Exception {
  PrinterDeliveryUncertainException(this.message);
  final String message;
  @override
  String toString() => message;
}

class WifiPrinterService {
  Future<void> testConnection({
    required String ip,
    required int port,
  }) async {
    final socket = await Socket.connect(
      ip, port, timeout: const Duration(seconds: 5),
    );
    socket.destroy();
  }

  Future<void> printBytes({
    required String ip,
    required int port,
    required List<int> bytes,
    int connectionAttempts = 3,
    Future<void> Function()? beforeSend,
  }) async {
    Socket? socket;
    Object? lastError;
    for (var attempt = 0; attempt < connectionAttempts; attempt++) {
      try {
        socket = await Socket.connect(
          ip, port, timeout: const Duration(seconds: 8),
        );
        break;
      } on SocketException catch (error) {
        lastError = error;
      } on TimeoutException catch (error) {
        lastError = error;
      }
      if (attempt + 1 < connectionAttempts) {
        await Future<void>.delayed(Duration(seconds: attempt == 0 ? 2 : 5));
      }
    }
    if (socket == null) {
      throw PrinterConnectionException(
        'Waiting for printer $ip:$port — $lastError',
      );
    }
    final connected = socket;
    try {
      await beforeSend?.call();
      try {
        connected.add(bytes);
        await connected.flush().timeout(const Duration(seconds: 15));
        await connected.close().timeout(const Duration(seconds: 5));
      } catch (error) {
        throw PrinterDeliveryUncertainException(
          'Check paper before retrying $ip:$port — $error',
        );
      }
    } finally {
      connected.destroy();
    }
  }
}
