import SkydiveClient
import SkydiveCore
import SwiftUI

/// The one plain screen shown once before any frame is sent: what Cloudhop
/// sends, and to whom, with a way to switch to Private mode.
struct ShareConsent: View {
    @ObservedObject var state: AppState
    var accepted: () -> Void
    @ViewState var apps: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(state.displayDisclosure)
                .font(T.body).foregroundStyle(P.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.bottom, state.disclosureNewLine == nil ? 10 : 4)
            if let new = state.disclosureNewLine {
                Text(new).font(T.callout.weight(.semibold)).foregroundStyle(P.ink).padding(.bottom, 10)
            }
            if state.captureMode == .app {
                HStack(spacing: 8) {
                    Text("共享应用").font(T.callout).foregroundStyle(P.ink2)
                    Picker("", selection: $state.privateApp) {
                        Text("选择应用").tag("")
                        ForEach(apps, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().frame(width: 200)
                    .accessibilityLabel("单应用模式共享范围")
                }
                .padding(.bottom, 6)
                Text(state.sharingSummary).font(T.callout).foregroundStyle(P.ink2).padding(.bottom, 12)
            } else {
                Text("也可选择单应用模式，遮挡所选应用之外的画面。").font(T.callout).foregroundStyle(P.ink2).padding(.bottom, 12)
            }
            HStack(spacing: 10) {
                Button("我已了解并同意") {
                    state.acceptDisclosure()
                    accepted()
                }
                .buttonStyle(PrimaryButton())
                .disabled(state.captureMode == .app && state.sharedApp == nil)
                Button(state.captureMode == .screen ? "仅共享一个应用" : "共享整个屏幕") {
                    state.captureMode = state.captureMode == .screen ? .app : .screen
                }
                .buttonStyle(LinkButton())
            }
        }
        .onAppear { apps = SettingsView.appChoices(state.privateApp) }
    }
}

/// Standalone window for installs that finished onboarding before the
/// disclosure existed, or skipped it: shown before the first connection.
struct DisclosureView: View {
    @ObservedObject var state: AppState
    var done: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                DropMark(size: 28)
                Text("共享范围与接收方").font(T.title).foregroundStyle(P.ink)
            }
            .padding(.bottom, 14)
            ShareConsent(state: state, accepted: done)
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(width: 500, alignment: .topLeading).fixedSize(horizontal: false, vertical: true)
        .background(P.surface)
    }
}
