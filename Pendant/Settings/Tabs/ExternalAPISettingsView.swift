import SwiftUI

/// 外部 API tab: the switch and port of the local interface, the apps that were let in (to be removed here; their order is set in
/// 小工具), and the web sites whose pages may call it.
struct ExternalAPISettingsView: View {
    @State private var settings = AppSettings.shared
    @State private var store = ExternalContentStore.shared
    @State private var controller = ExternalAPIController.shared
    @State private var newSite = ""
    @State private var siteInvalid = false
    /// The apps whose token is open, with the token read when it was opened.
    @State private var shownTokens: [String: String] = [:]
    @State private var copied: String?

    var body: some View {
        Form {
            SettingsTitleHeader()
            Section("服務") {
                Toggle("啟用外部 API", isOn: $settings.externalAPIEnabled)
                TipRow(title: "連接埠") {
                    HStack(spacing: 10) {
                        statusText
                        PortField(port: $settings.externalAPIPort)
                    }
                }
                .dimmed(when: !settings.externalAPIEnabled)
            }
            Section("分頁") {
                Toggle("允許 App 自行開啟分頁", isOn: $settings.externalAppsMayOpenPages)
            }
            Section("已配對的 App") {
                if store.apps.isEmpty {
                    Text("尚無 App").foregroundStyle(.secondary)
                }
                ForEach(store.apps) { app in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            ExternalAppIconView(icon: app.icon)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name)
                                Text(PairingPrompt.summary(app.scopes ?? ExternalApp.defaultScopes))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(shownTokens[app.id] == nil ? "顯示 Token" : "隱藏") { toggleToken(app.id) }
                            Button("刪除", role: .destructive) {
                                withAnimation(.snappy(duration: 0.32)) { shownTokens[app.id] = nil }
                                ExternalAuthority.shared.revoke(app.id)
                            }
                        }
                        permissions(app)
                        if let token = shownTokens[app.id] {
                            tokenBlock(token, appID: app.id)
                                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)).combined(with: .move(edge: .top)))
                        }
                    }
                    .clipped()
                    .animation(.snappy(duration: 0.32), value: shownTokens[app.id] != nil)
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

    /// Every permission as a checkbox, ticked for what the app has; changing one needs no new pairing.
    private func permissions(_ app: ExternalApp) -> some View {
        HStack(spacing: 16) {
            ForEach(Self.permissionBoxes, id: \.label) { box in
                Toggle(isOn: Binding(
                    get: { box.scopes.contains { app.allows($0) } },
                    set: { on in
                        var scopes = (app.scopes ?? ExternalApp.defaultScopes).filter { !box.scopes.contains($0) }
                        if on { scopes += box.scopes }
                        store.setScopes(app.id, scopes)
                    }
                )) { Text(loc(box.label)) }
                .toggleStyle(.checkbox)
            }
        }
        .font(.callout)
        .padding(.leading, 36)
    }

    private static let permissionBoxes: [(label: String, scopes: [String])] = [
        ("小膠囊", ["slot.left", "slot.right"]), ("分頁", ["page"]), ("快速預覽", ["preview"]),
    ]

    @ViewBuilder private var statusText: some View {
        switch controller.status {
        case .off: EmptyView()
        case let .running(port): Text(verbatim: "127.0.0.1:\(port)").foregroundStyle(.secondary).monospacedDigit()
        case .failed: Text("連接埠被占用").foregroundStyle(.red)
        }
    }

    /// Opens or closes the token under an app's row. The token is read from the Keychain only now.
    private func toggleToken(_ id: String) {
        withAnimation(.snappy(duration: 0.32)) {
            if shownTokens[id] != nil {
                shownTokens[id] = nil
            } else {
                shownTokens[id] = ExternalAuthority.shared.token(for: id) ?? ""
            }
        }
    }

    /// The id and the token, each in a code block with its own copy button; an app paired before tokens were kept has no token to show.
    @ViewBuilder private func tokenBlock(_ token: String, appID: String) -> some View {
        VStack(spacing: 6) {
            codeBlock(appID, label: "ID", key: "id." + appID)
            if token.isEmpty {
                codeBlock(nil, label: "Token", key: "token." + appID)
            } else {
                codeBlock(token, label: "Token", key: "token." + appID)
            }
        }
    }

    /// One line of code with a copy button (`text` nil: the token cannot be shown).
    private func codeBlock(_ text: String?, label: String, key: String) -> some View {
        HStack(spacing: 8) {
            // A hint only: it is not selectable and the copy button does not take it along.
            Text(verbatim: label + ":")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .leading)
            if let text {
                Text(verbatim: text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1).truncationMode(.middle)
            } else {
                Text("無法顯示，請刪除後重新配對").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let text {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = key
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        if copied == key { copied = nil }
                    }
                } label: {
                    // Both glyphs sit in the same box, so the block keeps its height when the icon changes.
                    Image(systemName: copied == key ? "checkmark" : "doc.on.doc")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("複製")
            }
        }
        .frame(minHeight: 18)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.35)))
    }

    private func addSite() {
        if controller.allow(site: newSite) { newSite = "" } else { siteInvalid = true }
    }
}

/// The port box: a plain text field that takes digits only and applies the number when Return is pressed or the box loses focus
/// (a number out of range goes to the nearest allowed one, anything else goes back to the current port).
private struct PortField: View {
    static let range = 1024...65535
    @Binding var port: Double
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .focused($focused)
            .frame(width: 52)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.35)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
            .onAppear { text = String(Int(port)) }
            .onChange(of: text) { _, new in
                let digits = String(new.filter(\.isNumber).prefix(5))
                if digits != new { text = digits }
            }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            .onChange(of: port) { _, new in if !focused { text = String(Int(new)) } }
            .onSubmit { commit() }
    }

    private func commit() {
        if let value = Int(text) { port = Double(min(max(value, Self.range.lowerBound), Self.range.upperBound)) }
        text = String(Int(port))
    }
}
