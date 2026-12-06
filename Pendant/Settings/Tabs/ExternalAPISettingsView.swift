import SwiftUI

/// 外部 API tab: the switch and port of the local interface, the apps that were let in (to be removed here; their order is set in
/// 小工具), and the web sites whose pages may call it.
struct ExternalAPISettingsView: View {
    @State private var settings = AppSettings.shared
    @State private var store = ExternalContentStore.shared
    @State private var controller = ExternalAPIController.shared
    @State private var newSite = ""
    @State private var siteInvalid = false

    var body: some View {
        Form {
            SettingsTitleHeader()
            Section("服務") {
                Toggle("啟用外部 API", isOn: $settings.externalAPIEnabled)
                TipRow(title: "連接埠") {
                    HStack(spacing: 10) {
                        statusText
                        NumberField(value: $settings.externalAPIPort, range: 1024...65535, width: 64)
                    }
                }
                .dimmed(when: !settings.externalAPIEnabled)
            }
            Section("已配對的 App") {
                if store.apps.isEmpty {
                    Text("尚無 App").foregroundStyle(.secondary)
                }
                ForEach(store.apps) { app in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name)
                            Text((app.scopes ?? ExternalApp.defaultScopes).map(PairingPrompt.label).joined(separator: "、"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("刪除", role: .destructive) { ExternalAuthority.shared.revoke(app.id) }
                    }
                }
            }
            Section("允許的網站") {
                ForEach(settings.externalAllowedOrigins, id: \.self) { origin in
                    HStack {
                        Text(origin)
                        Spacer()
                        Button("移除") { controller.disallow(site: origin) }
                    }
                }
                HStack {
                    TextField("", text: $newSite, prompt: Text(verbatim: "https://example.com"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addSite)
                        .onChange(of: newSite) { _, _ in siteInvalid = false }
                    Button("新增", action: addSite).disabled(newSite.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if siteInvalid { Text("網址無效").font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .onChange(of: settings.externalAPIEnabled) { _, _ in controller.apply() }
        .onChange(of: settings.externalAPIPort) { _, _ in controller.apply() }
    }

    @ViewBuilder private var statusText: some View {
        switch controller.status {
        case .off: EmptyView()
        case let .running(port): Text(verbatim: "127.0.0.1:\(port)").foregroundStyle(.secondary).monospacedDigit()
        case .failed: Text("連接埠被占用").foregroundStyle(.red)
        }
    }

    private func addSite() {
        if controller.allow(site: newSite) { newSite = "" } else { siteInvalid = true }
    }
}
