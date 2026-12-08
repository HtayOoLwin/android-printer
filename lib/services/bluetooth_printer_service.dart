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
    return PrintBluetoothThermal.bluetoothEnabled;
  }

  Future<bool> hasPermission() {
    return PrintBluetoothThermal.isPermissionBluetoothGranted;
  }

  Future<List<BluetoothPrinterDevice>> pairedDevices() async {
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
    Future<void> Function()? beforeSend,
  }) async {
    final alreadyConnected = await PrintBluetoothThermal.connectionStatus;

    if (alreadyConnected && _connectedMac != macAddress) {
      await PrintBluetoothThermal.disconnect;
      _connectedMac = null;
    }

    final connectedNow = await PrintBluetoothThermal.connectionStatus;
    if (!connectedNow || _connectedMac != macAddress) {
      await connect(macAddress);
    }

    await beforeSend?.call();
    final success = await PrintBluetoothThermal.writeBytes(bytes);
    if (!success) {
      throw Exception('Bluetooth print failed.');
    }
  }

  Future<void> disconnect() async {
    final connected = await PrintBluetoothThermal.connectionStatus;
    if (connected) {
      await PrintBluetoothThermal.disconnect;
    }
    _connectedMac = null;
  }
}
