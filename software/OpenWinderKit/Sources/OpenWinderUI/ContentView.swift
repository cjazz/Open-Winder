import SwiftUI
import Charts
import OpenWinderKit

public struct ContentView: View {
    @StateObject private var model = WinderViewModel()

    @State private var tab = Tab.monitor
    @StateObject private var capture = CaptureModel()

    private enum Tab { case monitor, shape, capture }

    public init() {}

    public var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 270)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                banner
                Picker("View", selection: $tab) {
                    Text("Monitor").tag(Tab.monitor)
                    Text("Coil shape").tag(Tab.shape)
                    Text("Capture").tag(Tab.capture)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                // The other tabs need the room, but must not hide a fault.
                if tab != .capture || model.dashboard.state?.isFault == true { statusHeader }
                switch tab {
                case .monitor:
                    tiles
                    tensionChart
                    logView
                case .shape:
                    CoilShapeView(model: model)
                case .capture:
                    CaptureView(model: model, capture: capture)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 860, minHeight: 690)
        .task { model.refreshPorts() }
    }

    private var sidebar: some View {
        Form {
            Section("Connection") {
                Picker("Port", selection: $model.selectedPort) {
                    ForEach(model.ports, id: \.self) { Text(($0 as NSString).lastPathComponent).tag($0) }
                }
                .disabled(model.isConnected)
                HStack {
                    Button(model.isConnected ? "Disconnect" : "Connect") {
                        Task { model.isConnected ? await model.disconnect() : await model.connect() }
                    }
                    Button("Rescan") { model.refreshPorts() }.disabled(model.isConnected)
                }
                if model.selectedPort == WinderViewModel.simulatorPort {
                    Picker("Sim speed", selection: $model.simulatorSpeed) {
                        Text("1×").tag(1.0)
                        Text("10×").tag(10.0)
                    }
                    .pickerStyle(.segmented)
                }
            }
            Section("Job") {
                Picker("Direction", selection: $model.clockwise) {
                    Text("CW").tag(true)
                    Text("CCW").tag(false)
                }
                .pickerStyle(.segmented)
                TextField("RPM", value: $model.rpm, format: .number.grouping(.never))
                TextField("Turns", value: $model.turns, format: .number.grouping(.never))
                TextField("Space (mm)", value: $model.spaceMM, format: .number.precision(.fractionLength(3)))
            }
            Section("Controls") {
                Button("Calibrate (defcal)") { Task { await model.calibrate() } }
                    .disabled(!model.isConnected || !model.dashboard.canCalibrate)
                Button("Start") { Task { await model.start() } }
                    .disabled(!model.isConnected || !model.dashboard.canStart || model.isStarting)
                HStack {
                    Button("Pause") { Task { await model.pause() } }
                        .disabled(!model.isConnected || !model.dashboard.canPause)
                    Button("Resume") { Task { await model.resume() } }
                        .disabled(!model.isConnected || !model.dashboard.canResume)
                }
                if model.dashboard.state?.isFault == true {
                    Button("Clear fault (ack)") { Task { await model.clearFault() } }
                }
                Button(role: .destructive) { Task { await model.stop() } } label: {
                    Text("Stop").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!model.isConnected)
                Text("Calibrate and Start move the machine. Stop here is not an emergency stop: use the power switch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var banner: some View {
        if case .lost(let port) = model.link {
            Label("Connection to \(port) lost. The winder may still be running.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
        if let error = model.errorMessage {
            HStack {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                Spacer()
                Button("Dismiss") { model.errorMessage = nil }
            }
        }
    }

    private var statusHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.isConnected ? (model.dashboard.state?.name ?? "STATE UNKNOWN") : "NOT CONNECTED")
                .font(.title2.bold())
                .foregroundStyle(model.dashboard.state?.isFault == true ? .red : .primary)
            ProgressView(value: model.dashboard.progress)
            Text("\(model.dashboard.turns) of \(model.dashboard.total) turns")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    private var tiles: some View {
        let s = model.dashboard.status
        return HStack(spacing: 12) {
            tile("RPM", s.map { "\($0.rpmNow)" })
            tile("Traverse", s.map { String(format: "%.2f mm", $0.travMm) })
            tile(s?.tensionIsCalibrated == true ? "Tension (g)" : "Tension (raw)", s.map { "\($0.tension)" })
            tile("Limits", s.map { $0.topLimit ? "TOP" : $0.bottomLimit ? "BOTTOM" : "clear" })
        }
    }

    private func tile(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "–").font(.title3).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private var tensionChart: some View {
        let calibrated = model.dashboard.tension.last?.isCalibrated == true
        return VStack(alignment: .leading) {
            Text("Tension, last 2 minutes (\(calibrated ? "grams" : "raw counts"))").font(.headline)
            Chart(model.dashboard.tension) { point in
                LineMark(x: .value("Sample", point.id), y: .value("Tension", point.value))
            }
            .chartXAxis(.hidden)
            .frame(height: 160)
        }
    }

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.log) { entry in
                        Text(entry.text).font(.system(.caption, design: .monospaced)).id(entry.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(8)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .onAppear {
                if let id = model.log.last?.id { proxy.scrollTo(id, anchor: .bottom) }
            }
            .onChange(of: model.log.last?.id) { id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }
}
