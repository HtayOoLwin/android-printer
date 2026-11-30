import 'dart:io';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';

class BluetoothPrinterDevice {
  const BluetoothPrinterDevice({
    required this.name,
    required this.mac,
  });

  final String name;
  final String mac;
}

class BluetoothPrinterService {
  String? _connectedMac;

  Future<bool> isBluetoothEnabled() {
    if (Platform.isWindows) return Future.value(false);
    return PrintBluetoothThermal.bluetoothEnabled;
  }

  Future<bool> hasPermission() {
    if (Platform.isWindows) return Future.value(false);
    return PrintBluetoothThermal.isPermissionBluetoothGranted;
  }

  Future<List<BluetoothPrinterDevice>> pairedDevices() async {
    if (Platform.isWindows) return [];
    final devices = await PrintBluetoothThermal.pairedBluetooths;

    return devices
        .map(
          (device) => BluetoothPrinterDevice(
            name: device.name,
            mac: device.macAdress,
          ),
        )
        .toList();
  }

  Future<void> connect(String macAddress) async {
    if (Platform.isWindows) throw UnsupportedError('Use a Wi-Fi printer on Windows.');
    final connected = await PrintBluetoothThermal.connect(
      macPrinterAddress: macAddress,
    );

    if (!connected) {
      throw Exception('Bluetooth printer connection failed.');
    }

    _connectedMac = macAddress;
  }

  Future<void> testConnection(String macAddress) async {
    await connect(macAddress);
  }

  Future<void> printBytes({
    required String macAddress,
    required List<int> bytes,
  }) async {
    if (Platform.isWindows) throw UnsupportedError('Use a Wi-Fi printer on Windows.');
    final alreadyConnected = await PrintBluetoothThermal.connectionStatus;

    if (alreadyConnected && _connectedMac != macAddress) {
      await PrintBluetoothThermal.disconnect;
      _connectedMac = null;
    }

    final connectedNow = await PrintBluetoothThermal.connectionStatus;
    if (!connectedNow || _connectedMac != macAddress) {
      await connect(macAddress);
    }

    final success = await PrintBluetoothThermal.writeBytes(bytes);
    if (!success) {
      throw Exception('Bluetooth print failed.');
    }
  }

  Future<void> disconnect() async {
    if (Platform.isWindows) return;
    final connected = await PrintBluetoothThermal.connectionStatus;
    if (connected) {
      await PrintBluetoothThermal.disconnect;
    }
    _connectedMac = null;
  }
}
