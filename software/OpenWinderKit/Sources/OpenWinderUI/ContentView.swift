import SwiftUI
import Charts
import OpenWinderKit

public struct ContentView: View {
    @StateObject private var model: WinderViewModel
    @State private var tab = Self.monitor
    @State private var isNamingRecipe = false
    @State private var isConfirmingDelete = false
    @State private var recipeName = ""

    private static let monitor = "monitor"
    private let tabs: [ExtensionTab]

    public init(extensions: [any WinderExtension] = []) {
        _model = StateObject(wrappedValue: WinderViewModel(extensions: extensions))
        tabs = extensions.flatMap(\.tabs)
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 270)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                banner
                if !tabs.isEmpty {
                    Picker("View", selection: $tab) {
                        Text("Monitor").tag(Self.monitor)
                        ForEach(tabs) { Text($0.title).tag($0.id) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                let extra = tabs.first { $0.id == tab }
                // Some screens need the room, but must not hide a fault.
                if extra?.showsStatus != false || model.dashboard.state?.isFault == true { statusHeader }
                if let extra {
                    extra.content(model)
                } else {
                    tiles
                    tensionChart
                    logView
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 860, minHeight: 690)
        .task { model.refreshPorts() }
        .onChange(of: model.isConnected) { connected in
            if connected { Task { await model.refreshRecipes() } }
        }
        .alert("Save recipe", isPresented: $isNamingRecipe) {
            TextField("Name", text: $recipeName)
            Button("Save") { Task { await model.saveRecipe(named: recipeName) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("1 to 15 characters: a-z, 0-9, - and _. An existing saved recipe is replaced.")
        }
        .confirmationDialog("Delete recipe \(model.selectedRecipe ?? "")?", isPresented: $isConfirmingDelete) {
            Button("Delete", role: .destructive) {
                if let name = model.selectedRecipe { Task { await model.deleteRecipe(named: name) } }
            }
        }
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
                if !model.recipes.isEmpty { recipeControls }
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
                    .disabled(!model.isConnected || !model.dashboard.canStart || model.isStarting || model.isUsingRecipes)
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

    @ViewBuilder private var recipeControls: some View {
        let selection = Binding(get: { model.selectedRecipe },
                                set: { name in Task { await model.selectRecipe(name) } })
        let saved = model.recipes.filter { !$0.isBuiltin }
        Picker("Recipe", selection: selection) {
            Text("None").tag(String?.none)
            Section("Built-in") {
                ForEach(model.recipes.filter(\.isBuiltin)) { Text($0.name).tag(String?.some($0.name)) }
            }
            if !saved.isEmpty {
                Section("Saved") {
                    ForEach(saved) { Text($0.name).tag(String?.some($0.name)) }
                }
            }
        }
        .disabled(!model.canChangeRecipe)
        HStack {
            Button("Save as…") {
                recipeName = saved.first { $0.name == model.selectedRecipe }?.name ?? ""
                isNamingRecipe = true
            }
            Button("Delete") { isConfirmingDelete = true }
                .disabled(!saved.contains { $0.name == model.selectedRecipe })
        }
        .disabled(!model.canChangeRecipe)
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
