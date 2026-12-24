import AppKit
import Combine
import SkydiveClient
import SkydiveCore
import SwiftUI

/// Only macOS can grant access. This view checks the running application's
/// status and gives the user an unambiguous copy to select in system settings.
struct PermissionRows: View {
    @ObservedObject var state: AppState
    @StateObject private var mic = MicrophonePermission()
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var grants: InputReadiness.Permissions { state.permissionSnapshot ?? state.currentPermissions() }
    private var controlName: String { ControlPermission.name() == "Accessibility" ? "辅助功能" : ControlPermission.name() }

    private func refresh(force: Bool = false) {
        mic.refresh()
        state.refreshPermissionState(force: force)
    }

    var body: some View {
        let grants = grants
        VStack(spacing: 0) {
            row("录屏与系统录音", icon: "display", ok: grants.screenRecordingWorks) {
                PermissionsModel.open("Privacy_ScreenCapture")
            }
            Divider()
            row(controlName, icon: "cursorarrow", ok: grants.accessibility) {
                PermissionsModel.open("Privacy_Accessibility")
            }
            Divider()
            row("麦克风", icon: "mic", ok: grants.microphone == .allowed,
                action: grants.microphone == .notAsked ? "允许" : "打开",
                unavailable: grants.microphone == .restricted) {
                Task {
                    await mic.resolve { PermissionsModel.open("Privacy_Microphone") }
                    refresh(force: true)
                }
            }
            .disabled(mic.requesting)
        }
        .onAppear { refresh(force: true) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onReceive(timer) { _ in
            guard NSApp.isActive, let window = NSApp.keyWindow, window.isVisible else { return }
            refresh()
        }
        if !grants.screenRecordingWorks || !grants.accessibility {
            Text("开关已开却未生效时，点「定位本应用」。在系统设置中用 − 移除旧条目，再用 + 添加选中的 Cloudhop.app，按提示重开。")
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
        } else if grants.microphone == .restricted {
            Text("麦克风受系统限制，仍可打字提问。").font(T.callout).foregroundStyle(P.ink2)
        } else if grants.microphone != .allowed {
            Text("桌面权限已就绪。需要语音时再允许麦克风。").font(T.callout).foregroundStyle(P.ink2)
        } else {
            Text("三项权限已就绪。回到云跃后，点「对话 → 开始」即可说话。")
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 18) {
            Button("定位本应用") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                .buttonStyle(LinkButton()).help(Bundle.main.bundlePath)
            Button("重新检查") { refresh(force: true) }.buttonStyle(LinkButton())
        }
    }

    private func row(_ title: String, icon: String, ok: Bool, action: String = "打开",
                     unavailable: Bool = false, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 20).foregroundStyle(P.canopy)
            Text(title).font(T.body).foregroundStyle(P.ink)
            Spacer(minLength: 8)
            if ok {
                Label("已允许", systemImage: "checkmark.circle.fill").foregroundStyle(P.landed).font(T.label)
            } else if unavailable {
                Text("受系统限制").font(T.callout).foregroundStyle(P.ink2)
            } else {
                Button(action, action: perform).controlSize(.small)
                    .accessibilityLabel(action + title + (action == "打开" ? "设置" : ""))
            }
        }
        .frame(minHeight: 42)
    }
}

struct PermissionCheck: View {
    @ObservedObject var state: AppState
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("这台 Mac 上的权限").font(T.title).foregroundStyle(P.ink)
            Text("显示当前这份云跃获得的权限。检查时不会开麦或执行任务。")
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            PermissionRows(state: state)
            HStack {
                Spacer()
                Button("回到云跃", action: close).buttonStyle(PrimaryButton())
            }
        }
        .padding(22)
        .frame(width: 422)
        .fixedSize(horizontal: false, vertical: true)
        .background(P.surface)
        .tint(P.canopy)
    }
}
