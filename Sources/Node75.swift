import AppKit
import CoreBluetooth
import IOKit
import ServiceManagement

let target = "Node 75 HP-1"
let listSEL = NSSelectorFromString("retrieveConnectedPeripheralsWithServices:allowAll:")
let lowSEL = NSSelectorFromString("setDesiredConnectionLatency:forPeripheral:")

// Mac arm64. Refuse to call either method if a system update changes its ABI.
func supported() -> Bool {
  for (sel, expected) in [(listSEL, "@28@0:8@16B24"), (lowSEL, "v32@0:8q16@24")] {
    guard let m = class_getInstanceMethod(CBCentralManager.self, sel),
      let t = method_getTypeEncoding(m), String(cString: t) == expected
    else { return false }
  }
  return true
}
@objc protocol LinkCalls {
  @objc(retrieveConnectedPeripheralsWithServices:allowAll:)
  func connected(_ services: [CBUUID], allowAll: Bool) -> [CBPeripheral]
  @objc(setDesiredConnectionLatency:forPeripheral:)
  func prefer(_ level: Int, peripheral: CBPeripheral)
}
func matches(_ name: String?, _ vendor: Int?, _ transport: String?, _ page: Int?, _ usage: Int?)
  -> Bool
{
  name == target && vendor == 2007 && transport == "Bluetooth Low Energy" && page == 1 && usage == 6
}
// Registry properties only. No capture of key events, no key remapping.
func targetPresent() -> Bool {
  var iterator: io_iterator_t = 0
  guard
    IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &iterator)
      == 0
  else { return false }
  defer { IOObjectRelease(iterator) }
  while true {
    let device = IOIteratorNext(iterator)
    guard device != 0 else { return false }
    defer { IOObjectRelease(device) }
    func read(_ key: String) -> Any? {
      IORegistryEntryCreateCFProperty(device, key as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue()
    }
    if matches(
      read("Product") as? String, read("VendorID") as? Int, read("Transport") as? String,
      read("PrimaryUsagePage") as? Int, read("PrimaryUsage") as? Int)
    {
      return true
    }
  }
}

enum LinkSample: Equatable {
  case lost
  case timing(String, Int)
  static func parse(_ line: String) -> LinkSample? {
    if line.contains("Device disconnected -"), line.contains("devicename: " + target + ",") {
      return .lost
    }
    let pattern = #"LE HID "Node 75 HP-1" current ([0-9.]+) ms latency\(([0-9]+)\)"#
    guard let rx = try? NSRegularExpression(pattern: pattern),
      let m = rx.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
      let a = Range(m.range(at: 1), in: line), let b = Range(m.range(at: 2), in: line),
      let n = Int(line[b])
    else { return nil }
    return .timing(String(line[a]), n)
  }
}

func report(_ message: String) {
  print(Date().formatted(date: .omitted, time: .standard), message)
  fflush(stdout)
}
func wallClockMS(_ text: Substring) -> Int? {
  let clock = text.split(separator: ":")
  guard clock.count == 3, let h = Int(clock[0]), let m = Int(clock[1]),
    let s = Double(clock[2])
  else { return nil }
  return (h * 60 + m) * 60000 + Int((s * 1000).rounded())
}
if CommandLine.arguments.contains("--check") {
  precondition(wallClockMS("12:00:00.002")! - wallClockMS("12:00:00.001")! == 1)
  precondition(matches(target, 2007, "Bluetooth Low Energy", 1, 6))
  precondition(!matches(target, 2007, "USB", 1, 6))
  precondition(!matches("Node 75 HP-2", 2007, "Bluetooth Low Energy", 1, 6))
  precondition(!matches(target, 2007, "Bluetooth Low Energy", 1, 2))
  precondition(!matches(target, 6645, "Bluetooth Low Energy", 1, 6))
  precondition(
    LinkSample.parse(#"LE HID "Node 75 HP-1" current 15.00 ms latency(22)"#) == .timing("15.00", 22)
  )
  precondition(
    LinkSample.parse("Device disconnected - {devicename: Node 75 HP-1, result: 307}") == .lost)
  precondition(
    LinkSample.parse("Device disconnected - {devicename: Node 75 HP-2, result: 307}") == nil)
  print("filters OK, log parser OK, runtime:", supported(), "BLE HID present:", targetPresent())
  exit(supported() ? 0 : 2)
}

func loginState() -> String {
  switch SMAppService.mainApp.status {
  case .enabled: return "enabled"
  case .requiresApproval: return "approval needed"
  case .notRegistered: return "not registered"
  case .notFound: return "not found"
  @unknown default: return "unknown"
  }
}
if CommandLine.arguments.contains("--login-status") {
  print(loginState())
  exit(0)
}

final class Agent: NSObject, NSApplicationDelegate, CBCentralManagerDelegate {
  var panel: NSWindow?
  let state = NSTextField(labelWithString: "准备就绪")
  let timing = NSTextField(labelWithString: "最近参数   —")
  let drops = NSTextField(labelWithString: "本次运行断连   —")
  let toggle = NSButton(title: "暂停优化", target: nil, action: nil)
  let login = NSButton(checkboxWithTitle: "登录时自动启动", target: nil, action: nil)
  let retry = NSButton(title: "重新请求低延迟", target: nil, action: nil)
  let permission = NSButton(title: "打开蓝牙权限设置…", target: nil, action: nil)
  var central: CBCentralManager?
  var peer: CBPeripheral?
  var clock: Timer?
  var pending = Date.distantPast
  var requestTime = Date.distantPast
  var lastRetry = Date.distantPast
  var lastActive = Date.distantPast
  var lastWatch = Date.distantPast
  var sent = false, running = false, sleeping = false
  var count = 0, generation = 0
  var stream: Process?
  var pipe: Pipe?
  var buffer = ""
  var confirmedNonzero = false
  var calls: LinkCalls? {
    guard let c = central, supported(), c.responds(to: lowSEL), c.responds(to: listSEL) else {
      return nil
    }
    return unsafeBitCast(c, to: LinkCalls.self)
  }
  func applicationDidFinishLaunching(_ note: Notification) {
    permission.isHidden = true
    if CommandLine.arguments.contains("--check-panel") {
      preparePanel()
      precondition(
        panel != nil && panel?.isVisible == false && NSApp.activationPolicy() == .accessory)
      precondition(toggle.action == #selector(toggleRun) && login.action == #selector(toggleLogin))
      report("Panel ready, hidden, accessory mode")
      NSApp.terminate(nil)
      return
    }
    let nc = NSWorkspace.shared.notificationCenter
    nc.addObserver(
      self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
    nc.addObserver(
      self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
    if CommandLine.arguments.contains("--renew-login") && SMAppService.mainApp.status == .enabled {
      changeLogin(false)
      changeLogin(true)
    } else if CommandLine.arguments.contains("--enable-login")
      && [.notFound, .notRegistered].contains(SMAppService.mainApp.status)
    {
      changeLogin(true)
    }
    report("登录启动 " + loginState())
    start()
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    preparePanel()
    updateControls()
    NSApp.activate(ignoringOtherApps: true)
    panel?.makeKeyAndOrderFront(nil)
    return false
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func preparePanel() {
    guard panel == nil else { return }
    let w = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 454, height: 310),
      styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    w.title = "Node75 Link"
    w.isRestorable = false
    w.isReleasedWhenClosed = false
    let root = w.contentView!
    func label(
      _ f: NSTextField, _ y: CGFloat, _ size: CGFloat, _ color: NSColor,
      _ weight: NSFont.Weight = .regular
    ) {
      f.frame = NSRect(x: 24, y: y, width: 410, height: size + 9)
      f.textColor = color
      f.font = .systemFont(ofSize: size, weight: weight)
      root.addSubview(f)
    }
    label(NSTextField(labelWithString: target), 255, 22, .labelColor, .semibold)
    label(state, 222, 14, .systemBlue, .medium)
    label(timing, 188, 14, .labelColor)
    label(drops, 162, 13, .secondaryLabelColor)
    func button(_ b: NSButton, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ action: Selector) {
      b.frame = NSRect(x: x, y: y, width: width, height: 32)
      b.target = self
      b.action = action
      root.addSubview(b)
    }
    button(toggle, 18, 117, 110, #selector(toggleRun))
    button(retry, 129, 117, 144, #selector(refresh))
    button(permission, 274, 117, 166, #selector(openPrivacy))
    button(login, 24, 77, 197, #selector(toggleLogin))
    button(NSButton(title: "管理登录项…", target: nil, action: nil), 302, 77, 133, #selector(openLogin))
    let line = NSBox(frame: NSRect(x: 24, y: 66, width: 406, height: 1))
    line.boxType = .separator
    root.addSubview(line)
    let note = NSTextField(labelWithString: "关闭此窗口后，应用会继续在后台运行。")
    label(note, 23, 12, .secondaryLabelColor)
    note.frame.size.width = 268
    button(
      NSButton(title: "退出 Node75 Link", target: nil, action: nil), 282, 19, 153, #selector(quit))
    w.center()
    panel = w
    updateControls()
  }
  func updateControls() {
    let s = SMAppService.mainApp.status
    login.state = s == .enabled ? .on : .off
    login.title = s == .requiresApproval ? "登录启动待系统批准…" : "登录时自动启动"
    retry.isEnabled = running && central?.state == .poweredOn
  }
  @objc func openPrivacy() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")
    {
      NSWorkspace.shared.open(url)
    }
  }
  @objc func openLogin() { SMAppService.openSystemSettingsLoginItems() }
  @objc func toggleLogin() {
    if SMAppService.mainApp.status == .requiresApproval {
      updateControls()
      openLogin()
      return
    }
    changeLogin(SMAppService.mainApp.status != .enabled)
    updateControls()
  }
  func changeLogin(_ enable: Bool) {
    do {
      if enable {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch {
      report("登录项操作出错 \((error as NSError).code)")
      let alert = NSAlert()
      alert.messageText = "无法更改登录项"
      alert.informativeText = error.localizedDescription
      alert.runModal()
    }
  }
  @objc func quit() { NSApp.terminate(nil) }
  func applicationWillTerminate(_ n: Notification) {
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    stop("已退出")
  }
  func status(_ text: String) {
    guard state.stringValue != text else { return }
    state.stringValue = text
    if panel != nil { updateControls() }
    report(text)
  }
  @objc func toggleRun() {
    if running { stop("已暂停，已释放应用连接") } else { start() }
  }
  @objc func refresh() {
    guard running else { return }
    releasePeer()
    status("正在重新检查键盘")
    schedule(1)
  }
  @objc func willSleep() {
    sleeping = true
    if running {
      clock?.invalidate()
      releasePeer()
      endWatch()
      status("Mac 休眠中")
    }
  }
  @objc func didWake() {
    sleeping = false
    if running { refresh() }
  }
  func start() {
    guard supported() else {
      status("系统接口不兼容，未更改连接")
      toggle.isEnabled = false
      return
    }
    running = true
    permission.isHidden = true
    toggle.title = "暂停优化"
    status("正在检查蓝牙授权")
    central = CBCentralManager(
      delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    schedule(3)
  }
  func releasePeer() {
    let old = peer
    peer = nil
    sent = false
    confirmedNonzero = false
    timing.stringValue = "最近参数   —"
    if let p = old, central?.state == .poweredOn, p.state != .disconnected {
      central?.cancelPeripheralConnection(p)
    }
  }
  func stop(_ message: String) {
    running = false
    clock?.invalidate()
    clock = nil
    releasePeer()
    endWatch()
    central?.delegate = nil
    central = nil
    toggle.title = "恢复优化"
    status(message)
  }
  func schedule(_ delay: TimeInterval) {
    clock?.invalidate()
    guard running && !sleeping else { return }
    let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.tick() }
    t.tolerance = min(delay / 8, 2)
    clock = t
    RunLoop.main.add(t, forMode: .common)
  }
  func centralManagerDidUpdateState(_ c: CBCentralManager) {
    guard c === central, running else { return }
    if c.state != .poweredOn {
      releasePeer()
      endWatch()
    }
    switch c.state {
    case .poweredOn: schedule(0.1)
    case .unauthorized:
      permission.isHidden = false
      stop("请允许蓝牙访问，再点恢复优化")
    case .unsupported: stop("当前设备不支持低功耗蓝牙")
    default: status("等待 Mac 蓝牙开启")
    }
  }
  func tick() {
    guard running, !sleeping, let c = central, c.state == .poweredOn else { return }
    if let p = peer {
      if (!sent && Date().timeIntervalSince(pending) > 9)
        || (sent && (p.state == .disconnected || !targetPresent()))
      {
        releasePeer()
        status("等待系统重新连接键盘")
        schedule(2)
        return
      }
      if sent && confirmedNonzero && Date().timeIntervalSince(lastRetry) >= 60
        && Date().timeIntervalSince(requestTime) > 4
      {
        lastRetry = Date()
        request(p)
      }
      if stream == nil && Date().timeIntervalSince(lastWatch) > 60 { watch() }
      schedule(sent ? 20 : 3)
      return
    }
    if Date().timeIntervalSince(lastActive) > 30, stream != nil { endWatch() }
    guard targetPresent() else {
      status("等待蓝牙通道 1 · Fn + 1")
      schedule(6)
      return
    }
    guard let api = calls else {
      stop("系统低延迟接口不可用")
      return
    }
    let items = api.connected([], allowAll: true).filter { $0.name == target }
    guard items.count == 1, let p = items.first else {
      status(items.isEmpty ? "等待蓝牙服务就绪" : "出现多个同名设备，已暂停请求")
      schedule(4)
      return
    }
    if stream == nil { watch() }
    peer = p
    pending = Date()
    lastActive = Date()
    status("正在连接 Node75")
    c.connect(p, options: nil)
    schedule(10)
  }
  func request(_ p: CBPeripheral) {
    guard running, !sleeping, peer === p, p.state == .connected, p.name == target, targetPresent(),
      let api = calls
    else {
      releasePeer()
      schedule(3)
      return
    }
    confirmedNonzero = false
    requestTime = Date()
    sent = true
    let at = requestTime
    api.prefer(0, peripheral: p)
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
      guard let s = self, s.sent, s.requestTime == at, s.state.stringValue == "已请求低延迟，等待系统确认" else {
        return
      }
      s.checkExisting(at)
    }
    status("已请求低延迟，等待系统确认")
    schedule(20)
  }
  func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
    guard running, c === central, peer === p else { return }
    request(p)
  }
  // bluetoothd can skip the HID "current" event when the parameters already match.
  // Only accept a same-thread, near-simultaneous "already configured" record tied to our process.
  func checkExisting(_ at: Date) {
    let pid = ProcessInfo.processInfo.processIdentifier
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let task = Process()
      let channel = Pipe()
      task.executableURL = URL(fileURLWithPath: "/usr/bin/log")
      task.arguments = [
        "show", "--last", "12s", "--info", "--style", "compact", "--predicate",
        #"process == "bluetoothd" AND (eventMessage CONTAINS "Requesting" OR eventMessage CONTAINS "current connection params interval" OR eventMessage CONTAINS "already configured for the same values")"#,
      ]
      task.standardOutput = channel
      task.standardError = FileHandle.nullDevice
      var sample: LinkSample?
      if (try? task.run()) != nil {
        let lines = String(
          decoding: channel.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        var thread: Substring?
        var moment: Int?
        var result: LinkSample?
        for row in lines.components(separatedBy: "\n") {
          let parts = row.split(separator: " ", maxSplits: 4)
          guard parts.count >= 5, let ms = wallClockMS(parts[1]) else { continue }
          if row.contains("Requesting") && row.contains("connection latency") {
            thread = row.contains("local.node75.link-central-\(pid)-") ? parts[3] : nil
            if thread != nil { sample = nil }
            moment = ms
            result = nil
            continue
          }
          guard parts[3] == thread, let origin = moment, (0...20).contains(ms - origin) else {
            continue
          }
          if row.contains("current connection params interval"), row.contains(" latency=0 "),
            let v = row.components(separatedBy: "connectionInterval:").last?.components(
              separatedBy: "ms"
            ).first,
            let value = Double(v), value > 0 && value <= 30
          {
            result = .timing(String(format: "%.2f", value), 0)
          }
          if row.contains("already configured for the same values") { sample = result }
        }
      }
      let existing = sample
      DispatchQueue.main.async { [weak self] in
        guard let s = self, s.sent, s.requestTime == at, s.state.stringValue == "已请求低延迟，等待系统确认"
        else { return }
        if let timing = existing { s.observe(timing) } else { s.status("已请求低延迟，暂无新参数记录") }
      }
    }
  }
  func dropped(_ c: CBCentralManager, _ p: CBPeripheral, delay: Double) {
    guard running, c === central, peer === p else { return }
    lastActive = Date()
    releasePeer()
    status("等待系统重新连接键盘")
    schedule(delay)
  }
  func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
    dropped(c, p, delay: 5)
  }
  func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?)
  {
    dropped(c, p, delay: 1)
  }
  func endWatch() {
    generation += 1
    pipe?.fileHandleForReading.readabilityHandler = nil
    if stream?.isRunning == true { stream?.terminate() }
    pipe = nil
    stream = nil
    buffer = ""
  }
  func watch() {
    lastWatch = Date()
    let proc = Process()
    let channel = Pipe()
    let current = generation
    stream = proc
    pipe = channel
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
    proc.arguments = [
      "stream", "--style", "compact", "--level", "info", "--predicate",
      #"process == "bluetoothd" AND eventMessage CONTAINS "Node 75 HP-1" AND (eventMessage BEGINSWITH "Device disconnected" OR eventMessage CONTAINS "current ")"#,
    ]
    proc.standardOutput = channel
    proc.standardError = FileHandle.nullDevice
    channel.fileHandleForReading.readabilityHandler = { [weak self] h in
      let data = h.availableData
      if data.isEmpty {
        h.readabilityHandler = nil
        return
      }
      DispatchQueue.main.async {
        guard let s = self, s.generation == current else { return }
        s.buffer += String(decoding: data, as: UTF8.self)
        while let end = s.buffer.firstIndex(of: "\n") {
          let line = String(s.buffer[..<end])
          s.buffer.removeSubrange(...end)
          if let sample = LinkSample.parse(line) { s.observe(sample) }
        }
      }
    }
    proc.terminationHandler = { [weak self] _ in
      DispatchQueue.main.async { if self?.generation == current { self?.logUnavailable() } }
    }
    do { try proc.run() } catch { logUnavailable() }
  }
  func logUnavailable() {
    endWatch()
    drops.stringValue = "日志不可用，等待恢复"
    timing.stringValue = "最近参数   —"
    if sent { status("已请求低延迟，暂时无法确认") }
  }
  func observe(_ sample: LinkSample) {
    guard running && !sleeping else { return }
    switch sample {
    case .lost:
      count += 1
      lastActive = Date()
      report("断连事件 \(count)")
      // The system can reconnect before CoreBluetooth delivers a callback.
      // Re-establish our own subscription only; never unpair the keyboard.
      refresh()
    case let .timing(ms, n):
      guard sent else { return }
      timing.stringValue = "最近间隔 \(ms) ms    延迟参数 \(n)"
      confirmedNonzero = n != 0
      status(n == 0 ? "系统已确认低延迟" : "系统已调整参数，稍后重试")
      report(timing.stringValue)
      if n != 0 { schedule(5) }
    }
    drops.stringValue = "本次运行记录到 \(count) 次断连"
  }
}
let app = NSApplication.shared
let delegate = Agent()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
