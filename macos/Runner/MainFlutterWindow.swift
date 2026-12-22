import Cocoa
import CoreBluetooth
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var bluetoothPrinter: MacBluetoothPrinter?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    FlutterMethodChannel(name: "restaurant_pos/storage", binaryMessenger: flutterViewController.engine.binaryMessenger)
      .setMethodCallHandler { call, result in
        guard call.method == "availableBytes", let path = call.arguments as? String else {
          result(FlutterMethodNotImplemented)
          return
        }
        DispatchQueue.global(qos: .utility).async {
          let attributes = try? FileManager.default.attributesOfFileSystem(forPath: path)
          let available = (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
          DispatchQueue.main.async { result(available) }
        }
      }
    bluetoothPrinter = MacBluetoothPrinter(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}

private final class MacBluetoothPrinter: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  private enum Operation {
    case scan, connect, write, disconnect
  }

  private let channel: FlutterMethodChannel
  private lazy var central = CBCentralManager(delegate: self, queue: .main)
  private var operation: Operation?
  private var reply: FlutterResult?
  private var deadline: DispatchWorkItem?
  private var whenPoweredOn: (() -> Void)?
  private var discovered: [UUID: (device: CBPeripheral, name: String)] = [:]
  private var peripheral: CBPeripheral?
  private var characteristic: CBCharacteristic?
  private var remainingServices: Set<ObjectIdentifier> = []
  private var writable: [CBCharacteristic] = []
  private var bytes = Data()
  private var offset = 0

  private let preferredCharacteristics = [
    CBUUID(string: "00001101-0000-1000-8000-00805F9B34FB"),
    CBUUID(string: "49535343-8841-43F4-A8D4-ECBE34729BB3"),
    CBUUID(string: "A76EB9E2-F3AC-4990-84CF-3A94D2426B2B"),
  ]

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "restaurant_pos/macos_printer", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "unavailable", message: "Bluetooth printer service is unavailable.", details: nil))
        return
      }
      self.handle(call, result)
    }
  }

  private var isReady: Bool {
    peripheral?.state == .connected && characteristic != nil
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    if call.method == "connectionstatus" {
      result(isReady)
      return
    }
    guard operation == nil else {
      result(error("busy", "Another Bluetooth printer operation is in progress."))
      return
    }
    switch call.method {
    case "pairedbluetooths":
      begin(.scan, result, seconds: 6) {
        if self.central.isScanning {
          self.central.stopScan()
          self.finish(self.discovered.map { ["id": $0.key.uuidString, "name": $0.value.name] })
        } else {
          self.fail("scan_timeout", "The Mac Bluetooth scan could not start.")
        }
      }
      startWhenPowered {
        self.discovered.removeAll()
        self.central.scanForPeripherals(withServices: nil, options: nil)
      }
    case "connect":
      guard let address = call.arguments as? String, let id = UUID(uuidString: address) else {
        result(error("invalid_id", "The saved Bluetooth printer ID is invalid."))
        return
      }
      if isReady, peripheral?.identifier == id {
        result(true)
        return
      }
      begin(.connect, result, seconds: 7) {
        let linked = self.peripheral?.state == .connected
        self.fail(
          linked ? "services_timeout" : "connection_timeout",
          linked ? "Connected to the printer, but its print service did not become ready."
            : "The printer did not accept a Bluetooth connection from this Mac."
        )
      }
      startWhenPowered {
        let known = self.discovered[id]?.device
          ?? self.central.retrievePeripherals(withIdentifiers: [id]).first
        guard let target = known else {
          self.fail("unknown_id", "This Mac no longer recognizes the saved printer ID.")
          return
        }
        self.peripheral = target
        self.characteristic = nil
        target.delegate = self
        if target.state == .connected {
          target.discoverServices(nil)
        } else {
          self.central.connect(target, options: nil)
        }
      }
    case "disconnect":
      guard let target = peripheral, target.state != .disconnected else {
        peripheral = nil
        characteristic = nil
        result(true)
        return
      }
      begin(.disconnect, result, seconds: 2) {
        self.fail("disconnect_timeout", "The previous Bluetooth connection could not be released.")
      }
      central.cancelPeripheralConnection(target)
    case "writebytes":
      guard isReady, let payload = call.arguments as? FlutterStandardTypedData, !payload.data.isEmpty else {
        result(error("not_ready", "The Bluetooth printer is not ready to accept data."))
        return
      }
      bytes = payload.data
      offset = 0
      begin(.write, result, seconds: 18) {
        self.fail("write_timeout", "Bluetooth transfer timed out. Check whether the receipt came out before retrying.")
      }
      writeNext()
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func begin(
    _ kind: Operation, _ result: @escaping FlutterResult, seconds: Double,
    onTimeout: @escaping () -> Void
  ) {
    operation = kind
    reply = result
    let timer = DispatchWorkItem(block: onTimeout)
    deadline = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timer)
  }

  private func finish(_ value: Any?) {
    let result = reply
    reply = nil
    operation = nil
    deadline?.cancel()
    deadline = nil
    whenPoweredOn = nil
    bytes = Data()
    result?(value)
  }

  private func error(_ code: String, _ message: String, details: String? = nil) -> FlutterError {
    FlutterError(code: code, message: message, details: details)
  }

  private func fail(_ code: String, _ message: String, underlying: Error? = nil) {
    if operation == .scan {
      if central.isScanning { central.stopScan() }
    } else {
      if let target = peripheral, target.state != .disconnected {
        central.cancelPeripheralConnection(target)
      }
      peripheral = nil
      characteristic = nil
    }
    finish(error(code, message, details: underlying?.localizedDescription))
  }

  private func startWhenPowered(_ action: @escaping () -> Void) {
    whenPoweredOn = action
    centralManagerDidUpdateState(central)
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    switch central.state {
    case .poweredOn:
      let action = whenPoweredOn
      whenPoweredOn = nil
      action?()
    case .unknown, .resetting:
      break
    default:
      let denied = central.state == .unauthorized
      if operation != nil {
        fail(denied ? "permission_denied" : "bluetooth_off",
          denied ? "Allow Bluetooth access for Restaurant POS in macOS settings."
            : "Bluetooth is unavailable on this Mac. Check that it is turned on.")
      } else {
        peripheral = nil
        characteristic = nil
      }
    }
  }

  func centralManager(
    _ central: CBCentralManager, didDiscover device: CBPeripheral,
    advertisementData: [String: Any], rssi RSSI: NSNumber
  ) {
    guard operation == .scan else { return }
    let name = device.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
    if let name = name, !name.isEmpty { discovered[device.identifier] = (device, name) }
  }

  func centralManager(_ central: CBCentralManager, didConnect device: CBPeripheral) {
    guard operation == .connect, device === peripheral else { return }
    device.discoverServices(nil)
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect device: CBPeripheral, error: Error?) {
    guard operation == .connect, device === peripheral else { return }
    fail("connection_failed", "The Mac could not connect to the Bluetooth printer.", underlying: error)
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral device: CBPeripheral, error: Error?) {
    guard device === peripheral else { return }
    peripheral = nil
    characteristic = nil
    if operation == .disconnect {
      finish(true)
    } else if operation == .connect || operation == .write {
      fail("link_lost", operation == .write
        ? "The printer disconnected during transfer. Check whether the receipt came out before retrying."
        : "The printer disconnected before its print service was ready.", underlying: error)
    }
  }

  func peripheral(_ device: CBPeripheral, didDiscoverServices error: Error?) {
    guard operation == .connect, device === peripheral else { return }
    guard error == nil, let services = device.services, !services.isEmpty else {
      fail("services_unavailable", "The Bluetooth printer did not expose a print service.", underlying: error)
      return
    }
    writable.removeAll()
    remainingServices = Set(services.map { ObjectIdentifier($0) })
    for service in services { device.discoverCharacteristics(nil, for: service) }
  }

  func peripheral(_ device: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    guard operation == .connect, device === peripheral,
      remainingServices.remove(ObjectIdentifier(service)) != nil else { return }
    if error == nil {
      writable += (service.characteristics ?? []).filter {
        $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
      }
    }
    guard remainingServices.isEmpty else { return }
    let preferred = preferredCharacteristics.lazy.compactMap { uuid in
      self.writable.first { $0.uuid == uuid }
    }.first
    guard let selected = preferred ?? writable.first else {
      fail("no_writable_service", "The device connected but has no writable Bluetooth print characteristic.")
      return
    }
    characteristic = selected
    finish(true)
  }

  private func writeNext() {
    guard operation == .write, let device = peripheral, let target = characteristic else { return }
    let type: CBCharacteristicWriteType = target.properties.contains(.write) ? .withResponse : .withoutResponse
    let chunkSize = min(150, device.maximumWriteValueLength(for: type))
    guard chunkSize > 0 else {
      fail("write_unavailable", "The printer cannot accept Bluetooth data.")
      return
    }
    while offset < bytes.count {
      if type == .withoutResponse && !device.canSendWriteWithoutResponse { return }
      let end = min(offset + chunkSize, bytes.count)
      let chunk = bytes.subdata(in: offset..<end)
      offset = end
      device.writeValue(chunk, for: target, type: type)
      if type == .withResponse { return }
    }
    if type == .withoutResponse && !device.canSendWriteWithoutResponse { return }
    finish(true)
  }

  func peripheral(_ device: CBPeripheral, didWriteValueFor target: CBCharacteristic, error: Error?) {
    guard operation == .write, device === peripheral, target === characteristic else { return }
    if let error = error {
      fail("write_failed", "The printer rejected Bluetooth data. Check the receipt before retrying.", underlying: error)
    } else {
      writeNext()
    }
  }

  func peripheralIsReady(toSendWriteWithoutResponse device: CBPeripheral) {
    if device === peripheral { writeNext() }
  }
}
