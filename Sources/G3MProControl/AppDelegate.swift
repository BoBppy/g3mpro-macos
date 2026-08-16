import AppKit
import CHIDBridge
import G3MCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private let service = G3MService()
  private let batteryHistory = BatteryHistory()
  private let bleBattery = BLEBatteryMonitor()

  private var connectionMode: G3MConnectionMode = .disconnected
  private var bluetoothSnapshot: BLEMouseSnapshot?
  private var receiverReadInProgress = false
  private var snapshot: G3MSnapshot?
  private var draftProfile: [UInt8] = []
  private var runtimeStage: Int?
  private var stageMonitorTimer: Timer?
  private var stageSyncActive = false
  private var stageOperationInProgress = false
  private var selectedPage = 0

  private var window: NSWindow!
  private let contentHost = NSView()
  private let navigation = NSSegmentedControl(
    labels: ["概览", "性能", "高级"],
    trackingMode: .selectOne,
    target: nil,
    action: nil
  )
  private let statusDot = ColorDot()
  private let statusText = NSTextField(labelWithString: "正在连接…")

  private let currentDPI = NSTextField(labelWithString: "—")
  private let currentStage = NSTextField(labelWithString: "等待设备")
  private let currentRate = NSTextField(labelWithString: "—")
  private let batteryValue = NSTextField(labelWithString: "—")
  private let batteryDetail = NSTextField(labelWithString: "读取中…")

  private var dpiFields: [NSTextField] = []
  private var enableChecks: [NSButton] = []
  private var stageButtons: [NSButton] = []
  private var colorDots: [ColorDot] = []
  private let rateControl = NSSegmentedControl(
    labels: ["125", "250", "500", "1000", "2000"],
    trackingMode: .selectOne,
    target: nil,
    action: nil
  )
  private let lineCorrection = NSButton(checkboxWithTitle: "直线修正", target: nil, action: nil)
  private let waveCorrection = NSButton(checkboxWithTitle: "波纹修正", target: nil, action: nil)
  private let debouncePopup = NSPopUpButton()
  private let liftPopup = NSPopUpButton()

  func applicationDidFinishLaunching(_ notification: Notification) {
    if let path = Bundle.main.path(forResource: "G3MProControl", ofType: "icns") {
      NSApp.applicationIconImage = NSImage(contentsOfFile: path)
    }
    bleBattery.stateChanged = { [weak self] state in
      self?.handleBluetoothState(state)
    }

    buildWindow()
    updateNavigationAvailability()
    showPage(0)

    DispatchQueue.main.async { [weak self] in self?.refresh() }
  }

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    true
  }

  func applicationWillTerminate(_ notification: Notification) {
    stopStageButtonSync(logContext: "退出时")
  }

  private func buildWindow() {
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 780, height: 620),
      styleMask: [.titled, .closable, .miniaturizable],
      backing: .buffered,
      defer: false
    )
    window.title = "G3M Pro Control"
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    window.center()

    let root = NSVisualEffectView()
    root.material = .underWindowBackground
    root.blendingMode = .behindWindow
    root.state = .active

    let header = makeHeader()
    let divider = separator()
    for view in [header, navigation, divider, contentHost] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    navigation.target = self
    navigation.action = #selector(navigationChanged(_:))
    navigation.selectedSegment = 0
    navigation.segmentStyle = .rounded

    NSLayoutConstraint.activate([
      header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
      header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
      header.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
      header.heightAnchor.constraint(equalToConstant: 48),

      navigation.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
      navigation.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
      navigation.widthAnchor.constraint(equalToConstant: 258),
      navigation.heightAnchor.constraint(equalToConstant: 28),

      divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      divider.topAnchor.constraint(equalTo: navigation.bottomAnchor, constant: 12),

      contentHost.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      contentHost.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      contentHost.topAnchor.constraint(equalTo: divider.bottomAnchor),
      contentHost.bottomAnchor.constraint(equalTo: root.bottomAnchor),
    ])

    window.contentView = root
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  private func makeHeader() -> NSView {
    let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.widthAnchor.constraint(equalToConstant: 36).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 36).isActive = true

    let product = label("G3M Pro", 18, .semibold, .labelColor)
    let descriptor = label("性能控制", 11, .regular, .secondaryLabelColor)
    let titleStack = NSStackView(views: [product, descriptor])
    titleStack.orientation = .vertical
    titleStack.alignment = .leading
    titleStack.spacing = 1

    statusDot.color = .systemOrange
    statusText.font = .systemFont(ofSize: 12, weight: .medium)
    statusText.textColor = .secondaryLabelColor
    statusText.lineBreakMode = .byTruncatingMiddle
    statusText.maximumNumberOfLines = 1
    statusText.toolTip = statusText.stringValue
    statusText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let statusRow = NSStackView(views: [statusDot, statusText])
    statusRow.orientation = .horizontal
    statusRow.alignment = .centerY
    statusRow.spacing = 8
    statusRow.widthAnchor.constraint(lessThanOrEqualToConstant: 330).isActive = true

    let refreshButton = NSButton(title: "刷新", target: self, action: #selector(refreshPressed))
    refreshButton.bezelStyle = .rounded
    refreshButton.controlSize = .regular

    let row = NSStackView(views: [icon, titleStack, flexible(), statusRow, refreshButton])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 12
    return row
  }

  @objc private func navigationChanged(_ sender: NSSegmentedControl) {
    showPage(sender.selectedSegment)
  }

  @objc private func refreshPressed() {
    refresh()
  }

  private func showPage(_ index: Int) {
    let requestedPage = max(0, min(2, index))
    selectedPage = connectionMode.supportsConfiguration ? requestedPage : 0
    navigation.selectedSegment = selectedPage
    for subview in contentHost.subviews {
      subview.removeFromSuperview()
    }

    let page: NSView
    switch selectedPage {
    case 1: page = performancePage()
    case 2: page = advancedPage()
    default: page = overviewPage()
    }
    page.translatesAutoresizingMaskIntoConstraints = false
    contentHost.addSubview(page)
    NSLayoutConstraint.activate([
      page.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
      page.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
      page.topAnchor.constraint(equalTo: contentHost.topAnchor),
      page.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
    ])
  }

  private func pageShell(title: String, subtitle: String, body: NSView) -> NSView {
    let wrapper = NSView()
    let heading = label(title, 24, .bold, .labelColor)
    let detail = label(subtitle, 12, .regular, .secondaryLabelColor)
    let titleStack = NSStackView(views: [heading, detail])
    titleStack.orientation = .vertical
    titleStack.alignment = .leading
    titleStack.spacing = 3

    titleStack.translatesAutoresizingMaskIntoConstraints = false
    body.translatesAutoresizingMaskIntoConstraints = false
    wrapper.addSubview(titleStack)
    wrapper.addSubview(body)
    NSLayoutConstraint.activate([
      titleStack.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 24),
      titleStack.trailingAnchor.constraint(
        lessThanOrEqualTo: wrapper.trailingAnchor, constant: -24),
      titleStack.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 18),

      body.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 24),
      body.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -24),
      body.topAnchor.constraint(equalTo: titleStack.bottomAnchor, constant: 14),
      body.bottomAnchor.constraint(lessThanOrEqualTo: wrapper.bottomAnchor, constant: -18),
    ])
    return wrapper
  }

  private func overviewPage() -> NSView {
    let summary = cardStack(padding: 20, spacing: 15)
    summary.stack.addArrangedSubview(sectionTitle("当前设置", connectionSourceText))

    currentDPI.font = .monospacedDigitSystemFont(ofSize: 34, weight: .semibold)
    currentRate.font = .monospacedDigitSystemFont(ofSize: 27, weight: .semibold)
    batteryValue.font = .monospacedDigitSystemFont(ofSize: 27, weight: .semibold)
    currentStage.textColor = .secondaryLabelColor
    batteryDetail.textColor = .secondaryLabelColor
    batteryDetail.maximumNumberOfLines = 2
    batteryDetail.lineBreakMode = .byWordWrapping

    let rateDetail = snapshot == nil ? "当前连接不可读取" : "Hz"
    let metrics = NSStackView(views: [
      metric("DPI", currentDPI, currentStage),
      metric("回报率", currentRate, label(rateDetail, 11, .regular, .secondaryLabelColor)),
      metric("电量", batteryValue, batteryDetail),
    ])
    metrics.orientation = .horizontal
    metrics.alignment = .top
    metrics.distribution = .fillEqually
    metrics.spacing = 20
    summary.stack.addArrangedSubview(metrics)
    metrics.widthAnchor.constraint(equalTo: summary.stack.widthAnchor).isActive = true

    let quick = cardStack(padding: 20, spacing: 12)
    quick.stack.addArrangedSubview(sectionTitle("DPI 档位", stageSectionDetail))
    let stageControl = NSSegmentedControl(
      labels: (1...7).map(String.init),
      trackingMode: .selectOne,
      target: self,
      action: #selector(overviewStageChanged(_:))
    )
    stageControl.selectedSegment = runtimeStage ?? snapshot?.activeStage ?? -1
    stageControl.isEnabled = connectionMode.supportsConfiguration
    quick.stack.addArrangedSubview(stageControl)
    stageControl.widthAnchor.constraint(equalTo: quick.stack.widthAnchor).isActive = true

    let values = NSStackView()
    values.orientation = .horizontal
    values.alignment = .centerY
    values.distribution = .fillEqually
    values.spacing = 0
    for stage in 0..<7 {
      let text = snapshot.map { "\($0.dpi(stage))" } ?? "—"
      let value = label(
        text, 11, .medium,
        stage == (runtimeStage ?? snapshot?.activeStage)
          ? .controlAccentColor : .secondaryLabelColor)
      value.alignment = .center
      values.addArrangedSubview(value)
    }
    quick.stack.addArrangedSubview(values)
    values.widthAnchor.constraint(equalTo: quick.stack.widthAnchor).isActive = true

    let body = NSStackView(views: [summary.card, quick.card])
    body.orientation = .vertical
    body.alignment = .leading
    body.spacing = 14
    for card in [summary.card, quick.card] {
      card.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
    }
    updateHeadline()
    return pageShell(title: "设备概览", subtitle: "连接状态与常用设置", body: body)
  }

  private func performancePage() -> NSView {
    dpiFields = []
    enableChecks = []
    stageButtons = []
    colorDots = []

    let dpi = cardStack(padding: 14, spacing: 0)
    dpi.stack.addArrangedSubview(sectionTitle("DPI 档位", "50 DPI 步进 · 输入后写入板载配置"))
    dpi.stack.setCustomSpacing(8, after: dpi.stack.arrangedSubviews.last!)

    let formatter = NumberFormatter()
    formatter.numberStyle = .none
    formatter.minimum = 50
    formatter.maximum = 26_000
    formatter.allowsFloats = false

    for stage in 0..<7 {
      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 8

      let dot = ColorDot()
      let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
      check.setContentHuggingPriority(.required, for: .horizontal)
      let name = label("档位 \(stage + 1)", 12, .medium, .labelColor)
      name.widthAnchor.constraint(equalToConstant: 48).isActive = true

      let field = NSTextField()
      field.alignment = .right
      field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
      field.formatter = formatter
      field.tag = stage
      field.widthAnchor.constraint(equalToConstant: 76).isActive = true

      let unit = label("DPI", 10, .medium, .secondaryLabelColor)
      unit.widthAnchor.constraint(equalToConstant: 22).isActive = true

      let use = NSButton(title: "设为当前", target: self, action: #selector(stageButtonPressed(_:)))
      use.tag = stage
      use.bezelStyle = .rounded
      use.controlSize = .small
      use.widthAnchor.constraint(equalToConstant: 76).isActive = true

      for item in [dot, check, name, flexible(), field, unit, use] {
        row.addArrangedSubview(item)
      }
      row.heightAnchor.constraint(equalToConstant: 36).isActive = true
      dpi.stack.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: dpi.stack.widthAnchor).isActive = true

      if stage < 6 {
        let line = separator()
        dpi.stack.addArrangedSubview(line)
        line.widthAnchor.constraint(equalTo: dpi.stack.widthAnchor).isActive = true
      }
      dpiFields.append(field)
      enableChecks.append(check)
      stageButtons.append(use)
      colorDots.append(dot)
    }

    let apply = NSButton(title: "应用 DPI 配置", target: self, action: #selector(applyDPI))
    apply.bezelStyle = .rounded
    apply.controlSize = .large
    let applyRow = NSStackView(views: [flexible(), apply])
    applyRow.orientation = .horizontal
    dpi.stack.setCustomSpacing(10, after: dpi.stack.arrangedSubviews.last!)
    dpi.stack.addArrangedSubview(applyRow)
    applyRow.widthAnchor.constraint(equalTo: dpi.stack.widthAnchor).isActive = true

    let rate = cardStack(padding: 16, spacing: 12)
    rate.stack.addArrangedSubview(sectionTitle("回报率", "选择后立即应用，并同步板载配置"))
    rateControl.target = self
    rateControl.action = #selector(rateChanged)
    rate.stack.addArrangedSubview(rateControl)
    rateControl.widthAnchor.constraint(equalTo: rate.stack.widthAnchor).isActive = true
    let rateNow = label("当前：\(snapshot?.pollingRate ?? 0) Hz", 12, .medium, .secondaryLabelColor)
    rate.stack.addArrangedSubview(rateNow)

    let device = cardStack(padding: 16, spacing: 9)
    device.stack.addArrangedSubview(sectionTitle("设备信息", "当前板载配置"))
    device.stack.addArrangedSubview(
      infoRow("传感器", snapshot.map { String(format: "0x%04X", $0.sensorModel) } ?? "—"))
    device.stack.addArrangedSubview(infoRow("DPI 步进", snapshot.map { "\($0.dpiStep)" } ?? "—"))
    device.stack.addArrangedSubview(
      infoRow("配置编号", snapshot.map { "\(Int($0.profileIndex) + 1)" } ?? "—"))

    let right = NSStackView(views: [rate.card, device.card, flexible()])
    right.orientation = .vertical
    right.alignment = .leading
    right.spacing = 14
    rate.card.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
    device.card.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true

    let body = NSStackView(views: [dpi.card, right])
    body.orientation = .horizontal
    body.alignment = .top
    body.spacing = 14
    dpi.card.widthAnchor.constraint(equalToConstant: 448).isActive = true
    right.setContentHuggingPriority(.defaultLow, for: .horizontal)
    right.widthAnchor.constraint(greaterThanOrEqualToConstant: 246).isActive = true

    populateControls()
    return pageShell(title: "性能", subtitle: "查看当前数值，并精确调整每个档位", body: body)
  }

  private func advancedPage() -> NSView {
    let card = cardStack(padding: 20, spacing: 17)
    card.stack.addArrangedSubview(sectionTitle("传感器与按键响应", "修改后写入当前板载配置"))

    let corrections = NSStackView(views: [lineCorrection, waveCorrection])
    corrections.orientation = .horizontal
    corrections.spacing = 30
    card.stack.addArrangedSubview(corrections)

    debouncePopup.removeAllItems()
    debouncePopup.addItems(withTitles: ["4 ms", "6 ms", "8 ms", "10 ms", "12 ms"])
    liftPopup.removeAllItems()
    liftPopup.addItems(withTitles: ["1 mm", "2 mm", "3 mm"])

    let grid = NSGridView(views: [
      [label("按键防抖", 13, .medium, .labelColor), debouncePopup],
      [label("静默高度", 13, .medium, .labelColor), liftPopup],
    ])
    grid.rowSpacing = 12
    grid.columnSpacing = 36
    grid.column(at: 0).xPlacement = .leading
    grid.column(at: 1).xPlacement = .trailing
    card.stack.addArrangedSubview(grid)
    grid.widthAnchor.constraint(equalTo: card.stack.widthAnchor).isActive = true

    let note = label("写入前会自动保存原始配置；写入后进行完整读回校验。", 11, .regular, .secondaryLabelColor)
    card.stack.addArrangedSubview(note)
    let apply = NSButton(title: "应用高级设置", target: self, action: #selector(applyAdvanced))
    apply.bezelStyle = .rounded
    apply.controlSize = .large
    let footer = NSStackView(views: [flexible(), apply])
    footer.orientation = .horizontal
    card.stack.addArrangedSubview(footer)
    footer.widthAnchor.constraint(equalTo: card.stack.widthAnchor).isActive = true

    populateControls()
    return pageShell(title: "高级", subtitle: "保留原版支持的传感器参数", body: card.card)
  }

  private func populateControls() {
    guard let snapshot, draftProfile.count == 84 else { return }
    let active = runtimeStage ?? snapshot.activeStage
    for stage in 0..<min(7, dpiFields.count) {
      dpiFields[stage].integerValue = snapshot.dpi(stage)
      enableChecks[stage].state = snapshot.isEnabled(stage) ? .on : .off
      colorDots[stage].color = snapshot.color(stage)
      stageButtons[stage].title = stage == active ? "当前" : "设为当前"
      stageButtons[stage].isEnabled = stage != active
    }
    rateControl.selectedSegment = snapshot.pollingIndex
    lineCorrection.state = draftProfile[78] != 0 ? .on : .off
    waveCorrection.state = draftProfile[82] != 0 ? .on : .off
    debouncePopup.selectItem(at: min(4, Int(draftProfile[79])))
    liftPopup.selectItem(at: min(2, Int(draftProfile[80])))
  }

  @objc private func overviewStageChanged(_ sender: NSSegmentedControl) {
    setStage(sender.selectedSegment)
  }

  @objc private func stageButtonPressed(_ sender: NSButton) {
    setStage(sender.tag)
  }

  private func setStage(_ stage: Int) {
    guard connectionMode.supportsConfiguration else {
      showPage(0)
      return
    }
    guard !stageOperationInProgress else {
      showPage(selectedPage)
      return
    }
    guard let snapshot, draftProfile.count == 84, (0..<snapshot.stageCount).contains(stage) else {
      setError("当前板载配置尚未读取完成")
      showPage(selectedPage)
      return
    }

    // The receiver acknowledges command 0x28 even on firmware revisions
    // that do not actually switch the sensor. The original driver follows
    // the runtime command with a full profile write containing StageActive,
    // then reads the profile back. Treat only that verified readback as
    // success so the UI can never get ahead of the mouse.
    var profile = draftProfile
    profile[12] = UInt8(stage)
    stageOperationInProgress = true
    setBusy("正在切换到档位 \(stage + 1)…")
    service.setStage(stage) { [weak self] result in
      guard let self else { return }
      switch result {
      case .success:
        self.service.writeProfile(
          profile,
          index: snapshot.profileIndex,
          backupProfile: snapshot.profile
        ) { [weak self] writeResult in
          guard let self else { return }
          switch writeResult {
          case .success(let readback):
            guard readback.count == 84, Int(readback[12]) == stage else {
              self.stageOperationInProgress = false
              self.setError("档位写入后读回不一致")
              self.showPage(self.selectedPage)
              return
            }
            self.snapshot = .init(
              profile: readback,
              header: snapshot.header,
              profileIndex: snapshot.profileIndex,
              battery: snapshot.battery
            )
            self.draftProfile = readback
            self.runtimeStage = stage
            self.stageOperationInProgress = false
            self.setReady("档位 \(stage + 1) 已写入并读回确认")
            self.showPage(self.selectedPage)
          case .failure(let error):
            self.stageOperationInProgress = false
            self.setError(error.localizedDescription)
            self.showPage(self.selectedPage)
          }
        }
      case .failure(let error):
        self.stageOperationInProgress = false
        self.setError(error.localizedDescription)
        self.showPage(self.selectedPage)
      }
    }
  }

  @objc private func rateChanged() {
    guard connectionMode.supportsConfiguration, draftProfile.count == 84 else {
      showPage(0)
      return
    }
    let selected = rateControl.selectedSegment
    setBusy("正在设置回报率…")
    service.setRate(selected) { [weak self] result in
      guard let self else { return }
      switch result {
      case .success:
        self.draftProfile[11] = UInt8(selected)
        self.persistDraft(message: "回报率已生效")
      case .failure(let error):
        self.setError(error.localizedDescription)
      }
    }
  }

  @objc private func applyDPI() {
    guard connectionMode.supportsConfiguration, let snapshot, draftProfile.count == 84 else {
      return
    }
    var profile = draftProfile
    for stage in 0..<7 {
      let value = max(50, min(26_000, dpiFields[stage].integerValue))
      dpiFields[stage].integerValue = value
      profile[14 + stage * 9] = enableChecks[stage].state == .on ? 1 : 0
      profile.setWordLE(snapshot.encodedDPI(value), at: 16 + stage * 9)
    }
    draftProfile = profile
    persistDraft(message: "DPI 配置已写入并读回确认")
  }

  @objc private func applyAdvanced() {
    guard connectionMode.supportsConfiguration, draftProfile.count == 84 else { return }
    draftProfile[78] = lineCorrection.state == .on ? 1 : 0
    draftProfile[79] = UInt8(debouncePopup.indexOfSelectedItem)
    draftProfile[80] = UInt8(liftPopup.indexOfSelectedItem)
    draftProfile[82] = waveCorrection.state == .on ? 1 : 0
    persistDraft(message: "高级设置已写入并读回确认")
  }

  private func persistDraft(message: String) {
    guard connectionMode.supportsConfiguration, let snapshot else { return }
    setBusy("正在写入板载配置…")
    service.writeProfile(
      draftProfile,
      index: snapshot.profileIndex,
      backupProfile: snapshot.profile
    ) { [weak self] result in
      guard let self else { return }
      switch result {
      case .success(let readback):
        self.snapshot = .init(
          profile: readback,
          header: snapshot.header,
          profileIndex: snapshot.profileIndex,
          battery: snapshot.battery
        )
        self.draftProfile = readback
        self.setReady(message)
        self.showPage(self.selectedPage)
      case .failure(let error):
        self.setError(error.localizedDescription)
      }
    }
  }

  private func refresh() {
    guard !receiverReadInProgress else { return }
    receiverReadInProgress = true
    setBusy("正在检测连接…")
    bleBattery.refresh()
    service.readSnapshot { [weak self] result in
      guard let self else { return }
      self.receiverReadInProgress = false
      switch result {
      case .success(let value):
        self.enterReceiverMode(value)
      case .failure(let error):
        self.enterReceiverFallback(error: error)
      }
    }
  }

  private func enterReceiverMode(_ value: G3MSnapshot) {
    connectionMode = G3MConnectionMode.resolve(
      receiverConnected: true,
      bluetoothDeviceName: bluetoothSnapshot?.name
    )
    snapshot = value
    draftProfile = value.profile
    runtimeStage = value.activeStage
    updateNavigationAvailability()
    setReady("2.4G 已连接")
    if let battery = value.battery {
      showBattery(battery)
    } else if let battery = bluetoothSnapshot?.battery {
      showBattery(battery)
    }
    startStageButtonSync()
    showPage(selectedPage)
  }

  private func enterReceiverFallback(error: G3MProtocolError) {
    switch bleBattery.state {
    case .connected(let device):
      enterBluetoothMode(device)
    case .searching:
      enterSearchingMode()
    case .disconnected, .unavailable:
      enterDisconnectedMode()
      NSLog("G3M Pro Control: receiver read failed: %@", error.localizedDescription)
    }
  }

  private func handleBluetoothState(_ state: BLEBatteryMonitorState) {
    switch state {
    case .connected(let device):
      bluetoothSnapshot = device
      if let battery = device.battery, snapshot?.battery == nil {
        showBattery(battery)
      }
      if snapshot == nil, !receiverReadInProgress {
        enterBluetoothMode(device)
      }
    case .searching:
      if snapshot == nil, !receiverReadInProgress {
        enterSearchingMode()
      }
    case .disconnected, .unavailable:
      let wasBluetooth: Bool
      if case .bluetooth = connectionMode {
        wasBluetooth = true
      } else {
        wasBluetooth = false
      }
      bluetoothSnapshot = nil
      if wasBluetooth, snapshot == nil, !receiverReadInProgress {
        refresh()
      } else if snapshot == nil, !receiverReadInProgress {
        enterDisconnectedMode()
      }
    }
  }

  private func enterBluetoothMode(_ device: BLEMouseSnapshot) {
    clearReceiverState()
    connectionMode = G3MConnectionMode.resolve(
      receiverConnected: false,
      bluetoothDeviceName: device.name
    )
    bluetoothSnapshot = device
    updateNavigationAvailability()
    if let battery = device.battery {
      showBattery(battery)
    } else {
      clearBatteryDisplay(detail: "正在读取 Bluetooth 电量…")
    }
    setReady("Bluetooth 已连接 · 只读")
    showPage(0)
  }

  private func enterSearchingMode() {
    clearReceiverState()
    connectionMode = G3MConnectionMode.resolve(
      receiverConnected: false,
      bluetoothDeviceName: nil
    )
    updateNavigationAvailability()
    setBusy("正在查找 G3M Pro…")
    showPage(0)
  }

  private func enterDisconnectedMode() {
    clearReceiverState()
    connectionMode = G3MConnectionMode.resolve(
      receiverConnected: false,
      bluetoothDeviceName: nil
    )
    bluetoothSnapshot = nil
    updateNavigationAvailability()
    clearBatteryDisplay(detail: "等待设备")
    setError("未检测到 G3M Pro")
    showPage(0)
  }

  private func clearReceiverState() {
    stopStageButtonSync(logContext: "切换连接时")
    snapshot = nil
    draftProfile.removeAll(keepingCapacity: true)
    runtimeStage = nil
    stageOperationInProgress = false
  }

  private func startStageButtonSync() {
    guard connectionMode == .receiver, !stageSyncActive else { return }
    service.startStageButtonMonitor { [weak self] result in
      guard let self else { return }
      switch result {
      case .success:
        self.stageSyncActive = true
        self.stageMonitorTimer?.invalidate()
        let timer = Timer(
          timeInterval: 0.05, target: self,
          selector: #selector(self.pollStageButton),
          userInfo: nil, repeats: true)
        self.stageMonitorTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        self.setReady("2.4G 已连接 · DPI 按键同步")
      case .failure(let error):
        self.stageSyncActive = false
        self.setError("2.4G 已连接；\(error.localizedDescription)")
      }
    }
  }

  @objc private func pollStageButton() {
    switch service.pollStageButton() {
    case .success(let pressed):
      guard pressed, !stageOperationInProgress, let snapshot else { return }
      let current = runtimeStage ?? snapshot.activeStage
      let enabled = (0..<snapshot.stageCount).filter(snapshot.isEnabled)
      guard !enabled.isEmpty else { return }
      let next = enabled.first(where: { $0 > current }) ?? enabled[0]
      setStage(next)
    case .failure(let error):
      stopStageButtonSync(logContext: "监听失败后")
      NSLog("G3M Pro Control: DPI button monitoring failed: %@", error.localizedDescription)
      refresh()
    }
  }

  private func stopStageButtonSync(logContext: String) {
    stageMonitorTimer?.invalidate()
    stageMonitorTimer = nil
    let shouldRestore = stageSyncActive
    stageSyncActive = false
    guard shouldRestore, let error = service.stopStageButtonMonitor() else { return }
    NSLog("G3M Pro Control：%@恢复 DPI 按键映射失败：%@", logContext, error)
  }

  private func updateHeadline() {
    guard let snapshot else {
      currentDPI.stringValue = "—"
      switch connectionMode {
      case .bluetooth:
        currentStage.stringValue = "Bluetooth 只读"
      case .disconnected:
        currentStage.stringValue = "等待设备"
      case .receiver:
        currentStage.stringValue = "正在读取"
      }
      currentRate.stringValue = "—"
      return
    }
    let stage = runtimeStage ?? snapshot.activeStage
    currentDPI.stringValue = "\(snapshot.dpi(stage))"
    currentStage.stringValue =
      stageSyncActive
      ? "档位 \(stage + 1) · 按键同步"
      : "档位 \(stage + 1) · 板载值"
    currentRate.stringValue = "\(snapshot.pollingRate)"
  }

  private func showBattery(_ value: Int) {
    batteryHistory.add(value)
    batteryValue.stringValue = "\(value)%"
    let presentation = batteryHistory.presentation(for: value)
    batteryDetail.stringValue = presentation.detail
    batteryDetail.toolTip = presentation.tooltip
  }

  private func clearBatteryDisplay(detail: String) {
    batteryValue.stringValue = "—"
    batteryDetail.stringValue = detail
    batteryDetail.toolTip = nil
  }

  private func updateNavigationAvailability() {
    let enabled = connectionMode.supportsConfiguration
    navigation.setEnabled(enabled, forSegment: 1)
    navigation.setEnabled(enabled, forSegment: 2)
    navigation.toolTip = enabled ? nil : "性能设置需要 2.4G 接收器"
  }

  private var connectionSourceText: String {
    switch connectionMode {
    case .receiver:
      return "G3M Pro · 2.4G 接收器"
    case .bluetooth(let deviceName):
      return "\(deviceName) · Bluetooth 只读"
    case .disconnected:
      return "尚未连接 G3M Pro"
    }
  }

  private var stageSectionDetail: String {
    switch connectionMode {
    case .receiver:
      return "选择档位后写入板载配置"
    case .bluetooth:
      return "连接 2.4G 接收器后可用"
    case .disconnected:
      return "等待 2.4G 接收器"
    }
  }

  private func setBusy(_ text: String) {
    statusDot.color = .systemOrange
    setStatusText(text)
    window?.contentView?.displayIfNeeded()
  }

  private func setReady(_ text: String) {
    statusDot.color = .systemGreen
    setStatusText(text)
  }

  private func setError(_ text: String) {
    NSLog("G3M Pro Control：%@", text)
    statusDot.color = .systemRed
    setStatusText(text)
  }

  private func setStatusText(_ text: String) {
    statusText.stringValue = text
    statusText.toolTip = text
  }

  private func cardStack(padding: CGFloat, spacing: CGFloat) -> (card: CardView, stack: NSStackView)
  {
    let card = CardView()
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = spacing
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: padding),
      stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -padding),
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: padding),
      stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -padding),
    ])
    return (card, stack)
  }

  private func metric(_ title: String, _ value: NSTextField, _ detail: NSView) -> NSView {
    let heading = label(title, 11, .semibold, .secondaryLabelColor)
    let stack = NSStackView(views: [heading, value, detail])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 4
    detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return stack
  }

  private func sectionTitle(_ title: String, _ detail: String) -> NSView {
    let heading = label(title, 16, .semibold, .labelColor)
    let subtitle = label(detail, 11, .regular, .secondaryLabelColor)
    subtitle.lineBreakMode = .byTruncatingTail
    let stack = NSStackView(views: [heading, subtitle])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 2
    return stack
  }

  private func infoRow(_ title: String, _ value: String) -> NSView {
    let left = label(title, 11, .regular, .secondaryLabelColor)
    let right = label(value, 11, .medium, .labelColor)
    right.alignment = .right
    let row = NSStackView(views: [left, flexible(), right])
    row.orientation = .horizontal
    row.alignment = .centerY
    return row
  }

  private func label(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor)
    -> NSTextField
  {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size, weight: weight)
    field.textColor = color
    return field
  }

  private func flexible() -> NSView {
    let view = NSView()
    view.setContentHuggingPriority(.defaultLow, for: .horizontal)
    view.setContentHuggingPriority(.defaultLow, for: .vertical)
    return view
  }

  private func separator() -> NSView {
    let line = NSView()
    line.wantsLayer = true
    line.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
    line.heightAnchor.constraint(equalToConstant: 1).isActive = true
    return line
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    if !window.isVisible { window.makeKeyAndOrderFront(nil) }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    window.makeKeyAndOrderFront(nil)
    return true
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
