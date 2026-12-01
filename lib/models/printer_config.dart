enum PrinterConnectionType { wifi, bluetooth }

enum PrinterRasterMode { standard, fast, compatibility, bitImage, hybrid }

class PrinterConfig {
  const PrinterConfig({
    required this.name,
    required this.connectionType,
    required this.paperWidth,
    this.rasterMode = PrinterRasterMode.standard,
    this.ip = '',
    this.port = 9100,
    this.bluetoothName = '',
    this.bluetoothMac = '',
  });

  final String name;
  final PrinterConnectionType connectionType;
  final int paperWidth;
  final PrinterRasterMode rasterMode;
  final String ip;
  final int port;
  final String bluetoothName;
  final String bluetoothMac;

  PrinterConfig copyWith({
    String? name,
    PrinterConnectionType? connectionType,
    int? paperWidth,
    PrinterRasterMode? rasterMode,
    String? ip,
    int? port,
    String? bluetoothName,
    String? bluetoothMac,
  }) {
    return PrinterConfig(
      name: name ?? this.name,
      connectionType: connectionType ?? this.connectionType,
      paperWidth: paperWidth ?? this.paperWidth,
      rasterMode: rasterMode ?? this.rasterMode,
      ip: ip ?? this.ip,
      port: port ?? this.port,
      bluetoothName: bluetoothName ?? this.bluetoothName,
      bluetoothMac: bluetoothMac ?? this.bluetoothMac,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'connection_type': connectionType.name,
        'paper_width': paperWidth,
        'raster_mode': rasterMode.name,
        'ip': ip,
        'port': port,
        'bluetooth_name': bluetoothName,
        'bluetooth_mac': bluetoothMac,
      };

  factory PrinterConfig.fromJson(Map<String, dynamic> json) {
    return PrinterConfig(
      name: (json['name'] ?? 'Printer').toString(),
      connectionType: json['connection_type'] == 'bluetooth'
          ? PrinterConnectionType.bluetooth
          : PrinterConnectionType.wifi,
      paperWidth: (json['paper_width'] as num?)?.toInt() ?? 80,
      rasterMode: PrinterRasterMode.values.firstWhere(
        (mode) => mode.name == json['raster_mode'],
        orElse: () => PrinterRasterMode.standard,
      ),
      ip: (json['ip'] ?? '').toString(),
      port: (json['port'] as num?)?.toInt() ?? 9100,
      bluetoothName: (json['bluetooth_name'] ?? '').toString(),
      bluetoothMac: (json['bluetooth_mac'] ?? '').toString(),
    );
  }
}
