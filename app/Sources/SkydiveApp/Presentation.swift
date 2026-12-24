import SkydiveClient
import SkydiveCore
import SwiftUI

/// Presentation text uses the same recipients and consent gates as the session.
extension AppState {
    var sharingSummary: String {
        let names = recipients(includeLive: cloudLive)
        let active = menuBarActivity.isActive
        let localVoice = voiceStaysLocal ? "，语音留在本机" : ""
        if turns != nil, !names.isEmpty {
            let target = captureMode == .app ? "仅 " + (sharedApp ?? "所选应用") : "屏幕和应用文本"
            let send = voiceStaysLocal ? "，语音本机识别" : "和语音"
            return target + send + " · 分句提交给 " + names.joined(separator: "、")
        }
        if captureMode == .app {
            guard let app = sharedApp else { return "单应用模式 · 请在设置中选择应用" }
            if names.isEmpty { return "仅 \(app) · 在本机处理" }
            return "仅 \(app) · " + (active ? "正在发送至 " : "提问时共享给 ") + names.joined(separator: "、") + localVoice
        }
        if names.isEmpty { return "屏幕、语音和应用文本均在本机处理" }
        let data = voiceStaysLocal ? "屏幕和应用文本" : "屏幕、语音和应用文本"
        return data + (active ? "正在发送至 " : "在提问时共享给 ") + names.joined(separator: "、") + localVoice
    }

    var sharingLine: String {
        let names = recipients(includeLive: cloudLive)
        guard captureMode == .screen, turns == nil, !voiceStaysLocal, !names.isEmpty else { return sharingSummary }
        let when = menuBarActivity.isActive ? "发送中" : "提问时"
        return when + " · 屏幕、语音与文字 → " + names.joined(separator: "、")
    }

    var displayDisclosure: String {
        let recipients = shownRecipients
        if recipients.isEmpty {
            return "运行时，Cloudhop 只在这台 Mac 上处理屏幕、语音和当前应用的文本。" +
              (companion.memoryEnabled ? "已开启记忆，最近的任务和偏好保存在本机 ~/.skydive。" : "")
        }
        let data = voiceStaysLocal ? "屏幕和应用文本" : "屏幕、语音和应用文本"
        return "运行时，Cloudhop 会将\(data)发送给 \(recipients.joined(separator: "、"))。" +
          (voiceStaysLocal ? "语音只在本机处理。" : "") +
          (companion.memoryEnabled ? "已开启记忆，请求还会携带最近的任务和偏好摘要。记忆文件保存在本机 ~/.skydive。" : "")
    }
}

extension AgentCLI {
    var actionLabel: String {
        switch self {
        case .codex: return "使用 ChatGPT"
        case .claude: return "添加 Anthropic 密钥"
        case .antigravity: return "添加 Gemini 密钥"
        }
    }

    var accountDetail: String {
        switch self {
        case .codex: return "通过 Codex CLI 使用现有订阅，无需 API 密钥。"
        case .claude: return "Claude 订阅仅限官方应用，此处需要 Anthropic API 密钥。"
        case .antigravity: return "暂不支持直接登录 Antigravity，可使用 Gemini API 密钥。"
        }
    }
}

extension LocalSpeechModel {
    var displayNote: String {
        switch id {
        case "parakeet:v3": return "适合 25 种欧洲语言，不支持中文。"
        case "canary:180m-flash": return "速度优先，支持英语、法语、德语和西班牙语。"
        case "whisper:small": return "支持中文等 99 种语言，体积小，短词识别能力有限。"
        case "whisper:turbo": return "支持中文等 99 种语言，识别更准，最多占用 4 GB 内存。"
        default: return note
        }
    }
}

extension KeyCheck.Verdict {
    var displayMessage: String {
        switch self {
        case .valid: return "验证通过，已保存到钥匙串。"
        case .limited: return "密钥已保存，服务商提示已达用量限制或余额不足。"
        case .refused: return "服务商拒绝了此密钥。请检查后重新粘贴。"
        case .unreachable: return "无法连接到验证服务。可以重试或先保存。"
        case .notVerified: return "密钥已存入钥匙串，自定义服务地址未能验证该密钥。"
        }
    }
}

extension BuddyState {
    var statusName: String {
        switch self {
        case .idle: return "就绪"
        case .listening: return "正在听"
        case .thinking: return "思考中"
        case .working: return "执行中"
        case .waiting: return "等待确认"
        case .paused: return "已暂停"
        case .error: return "遇到问题"
        case .done: return "已完成"
        }
    }
}

extension ModelChoice.Offer {
    var displayTitle: String {
        guard let provider else { return "选择模型" }
        return provider == ChatGPTPlan.providerName ? "使用 ChatGPT 订阅" : "使用 \(provider)"
    }

    func displayNote(current: String) -> String {
        let why = BrainLaunch.provider(named: current).scripted ? OnboardingView.demoLine : "\(current) 需要 API 密钥才能规划任务。"
        guard let provider else { return why + "请在「设置 → 模型」中配置。" }
        return why + (provider == ChatGPTPlan.providerName ? "本机已登录 Codex，可直接使用 ChatGPT 订阅。" : "已保存 \(provider) 密钥。")
    }
}

extension PointerTolerance {
    var displayTitle: String {
        switch self {
        case .sensitive: return "灵敏"
        case .standard: return "标准"
        case .assistive: return "辅助指针"
        }
    }
    var displayNote: String {
        switch self {
        case .sensitive: return "轻微移动指针即停止。"
        case .standard: return "移动一小段距离后停止。"
        case .assistive: return "忽略手柄和辅助设备的细微漂移，明显移动仍会停止。"
        }
    }
}
