import AppKit
import SwiftUI

/// The pairing question as a wide window of its own: the title, what the app asks for as checkboxes (all ticked), and
/// 全部允許 on the left, 拒絕 and 允許 on the right. 允許 only works while something is ticked. Closes by itself after a minute.
@MainActor
final class PairingPanel {
    private let name: String
    private let choices: [PairingPrompt.Choice]
    private var result: [String]?
    static var timeout: TimeInterval = 60

    init(name: String, choices: [PairingPrompt.Choice]) {
        self.name = name
        self.choices = choices
    }

    func run() -> [String]? {
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.level = .modalPanel
        let finish: ([String]?) -> Void = { [weak self] granted in
            self?.result = granted
            NSApp.stopModal()
        }
        let host = NSHostingController(rootView: PairingPanelView(name: name, choices: choices, finish: finish))
        // The (invisible) title bar must not push the content down or add to the height.
        host.safeAreaRegions = []
        panel.contentViewController = host
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        // A timer in the modal run loop mode: tasks on the main actor do not run while the panel is modal.
        let timeout = Timer(timeInterval: Self.timeout, repeats: false) { _ in NSApp.stopModal() }
        RunLoop.main.add(timeout, forMode: .modalPanel)
        NSApp.runModal(for: panel)
        timeout.invalidate()
        panel.orderOut(nil)
        return result
    }
}

private struct PairingPanelView: View {
    let name: String
    let choices: [PairingPrompt.Choice]
    let finish: ([String]?) -> Void
    @State private var ticked: [Bool]

    init(name: String, choices: [PairingPrompt.Choice], finish: @escaping ([String]?) -> Void) {
        self.name = name
        self.choices = choices
        self.finish = finish
        _ticked = State(initialValue: choices.map { _ in true })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: tr("允許「\(name)」連接 Pendant？")).font(.system(size: 20, weight: .bold))
            Text("這個 App 將可以控制：").font(.callout).foregroundStyle(.secondary).padding(.top, 4)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(choices.indices, id: \.self) { index in
                    Toggle(isOn: $ticked[index]) { Text(verbatim: choices[index].label) }.toggleStyle(.checkbox)
                }
            }
            .padding(.vertical, 18)
            HStack(spacing: 10) {
                Button("全部允許") { finish(choices.flatMap(\.scopes)) }
                Spacer(minLength: 24)
                Button(role: .destructive) { finish(nil) } label: { Text("拒絕").foregroundStyle(.red) }
                    .keyboardShortcut(.cancelAction)
                Button("允許") { finish(PairingPrompt.granted(choices, ticked: ticked)) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ticked.contains(true))
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 26).padding(.top, 22).padding(.bottom, 22)
        .frame(width: 460, alignment: .leading)
    }
}
