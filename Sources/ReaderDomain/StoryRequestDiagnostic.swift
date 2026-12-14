import Foundation

/// Only these fixed values can make it into request history. No arbitrary
/// strings, model identifiers, transport errors, tool names or payloads.
public struct StoryRequestDiagnostic: Equatable, Codable, Sendable {
    public enum Stage: String, Codable, Sendable {
        case portraitPrepare, portraitDecode, portraitDownload, portraitOwner, portraitFile, portraitLink
        case preview, hostBoot, beforeGeneration, worldInfo, handoff, adapt, network, response, tools, output, commit
        public var title: String {
            switch self {
            case .portraitPrepare: "准备定妆"
            case .portraitDecode: "解析定妆回复"
            case .portraitDownload: "下载定妆图片"
            case .portraitOwner: "核对定妆人物"
            case .portraitFile: "写入定妆文件"
            case .portraitLink: "关联人物定妆"
            case .preview: "准备预览"
            case .hostBoot: "网页初始化"
            case .beforeGeneration: "发送前脚本"
            case .worldInfo: "世界书激活"
            case .handoff: "预览交接"
            case .adapt: "协议转换"
            case .network: "调用模型"
            case .response: "读取回复"
            case .tools: "核对工具"
            case .output: "正文处理"
            case .commit: "保存回合"
            }
        }
    }
    public enum Code: String, Codable, Sendable {
        case hostMissing, pageChanged, scriptChanged, settingsChanged, workspaceChanged
        case navigationFailed, initializationTimeout, eventTimeout, hookMissing, outputChanged, scriptFailure, ticketExpired, busy
        case unrepresentable, malformed, incomplete, blocked, http, network, missingProfile, cancelled, other
        case unsupportedPreset, sizeLimit, invalidAction, localStorage, hearing, directApproval, providerError
        case portraitStorage, portraitChanged, portraitInvalid
        case undeclared, unregistered, ambiguous, selection, invalidArguments, conflictingBatch, toolsOff
        case outputFailed, toolLimit, toolUnsupported, savedTextOnly, requestRejected, historyChanged, finished

        public var message: String {
            switch self {
            case .hostMissing: "本轮网页处理器未连接。"
            case .pageChanged: "处理这轮消息的网页已离开或重新载入。"
            case .scriptChanged: "页面与这轮使用的脚本版本不同。"
            case .settingsChanged: "预设、插件或授权已变化。"
            case .workspaceChanged: "本轮预览所用的分支状态已过期。"
            case .navigationFailed: "网页载入未能开始，请重新预览。"
            case .initializationTimeout: "网页或扩展初始化没有完成。"
            case .eventTimeout: "等待脚本完成超时。"
            case .hookMissing: "预设需要的处理器没有就绪。"
            case .outputChanged: "回复处理器与预览时不一致。"
            case .scriptFailure: "脚本执行或暂存改动失败。"
            case .ticketExpired: "本轮的网页交接已失效或被使用。"
            case .busy: "上一项网页操作尚未结束。"
            case .unrepresentable: "当前协议无法完整表达这次请求。"
            case .malformed: "回复格式与请求不符。"
            case .incomplete: "没有收到完整正文。"
            case .blocked: "当前服务拒绝了这次请求。"
            case .http: "请求返回了错误状态。"
            case .toolUnsupported: "所选服务拒绝了工具调用功能。"
            case .network: "连接中断或等待超时。"
            case .missingProfile: "当前模型配置或授权不可用。"
            case .undeclared: "回复调用了最终请求未声明的工具。"
            case .unregistered: "调用的工具没有本轮可用的处理器。"
            case .ambiguous: "同名工具有多个来源，无法确认交给谁处理。"
            case .selection: "回复与本轮指定的工具选择不一致。"
            case .invalidArguments: "工具参数、编号或格式不完整。"
            case .conflictingBatch: "同批调用无法一起安全处理。"
            case .toolsOff: "本轮明确关闭了工具调用。"
            case .toolLimit: "本轮工具续调次数已用完。"
            case .outputFailed: "插件没有完成正文还原。"
            case .savedTextOnly: "保留了独立完整的正文，未执行不匹配的工具。"
            case .requestRejected: "插件生成的请求无法通过本轮核对。"
            case .unsupportedPreset: "无法按本局预设组装请求。"
            case .sizeLimit: "请求或回复超过大小限制。"
            case .invalidAction: "行动不能为空。"
            case .portraitStorage: "未能写入定妆图片。"
            case .portraitChanged: "人物或定妆状态已经改变。"
            case .portraitInvalid: "没有读到可用的定妆图片。"
            case .localStorage: "本地回合读取或保存失败。"
            case .hearing: "当前讲者没有听到这段回复。"
            case .directApproval: "未获准直接发送。"
            case .providerError: "回复中包含服务错误。"
            case .historyChanged: "分支或已保存的剧情发生变化。"
            case .cancelled: "已取消。"
            case .finished: "已完成。"
            case .other: "任务未完成。"
            }
        }
    }
    public enum Delivery: String, Codable, Sendable {
        case notSent, unknown, responded
        public var title: String {
            switch self {
            case .notSent: "未向模型发送"
            case .unknown: "是否送达未知"
            case .responded: "已收到服务响应"
            }
        }
    }
    public enum Owner: String, Codable, Sendable {
        case native, script, restored, wrapper, mixed, unknown, conflict, disabled
        public var title: String {
            switch self {
            case .native: "阅境工具"
            case .script: "注册脚本"
            case .restored: "插件还原"
            case .wrapper: "正文包装"
            case .mixed: "多个处理器"
            case .unknown: "未找到处理器"
            case .conflict: "归属冲突"
            case .disabled: "工具已关闭"
            }
        }
    }

    public let stage: Stage
    public let code: Code
    public let delivery: Delivery
    public let kind: StoryModelProtocol?
    public let owner: Owner?
    public let httpStatus: Int?

    public var summary: String {
        [stage.title, kind?.title, owner?.title, delivery.title, httpStatus.map { "HTTP \($0)" }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    public var failureMessage: String {
        let message: String
        if code == .http, let httpStatus, !(200..<300).contains(httpStatus) {
            message = "服务返回 HTTP \(httpStatus)。"
        } else {
            message = code.message
        }
        return message + advice
    }

    public var advice: String {
        switch code {
        case .finished, .cancelled: return ""
        case .http where httpStatus == 401 || httpStatus == 403: return "请检查密钥和模型权限。"
        case .http where httpStatus == 429: return "服务限流或额度不足，请稍后再试。"
        case .savedTextOnly: return "请核对工具声明和处理器。无需重发正文。"
        case .toolUnsupported: return "请核对当前协议和服务支持的工具格式。"
        case .directApproval: return "请在预览中确认发送，或检查模型档案的直发许可。"
        case .invalidAction: return "请补上本轮行动。"
        case .hearing: return "请核对讲者及这段对话的知情范围。"
        case .localStorage, .historyChanged: return "请先刷新并核对已有回合，避免重复发送。"
        case .sizeLimit: return "请检查本轮历史、附件和回复长度。"
        default: break
        }
        let suggestion: String
        switch stage {
        case .portraitPrepare: suggestion = "请核对人物资料和生图配置。"
        case .portraitDecode, .portraitDownload: suggestion = "请核对生图服务的图片格式与下载地址是否可用。"
        case .portraitFile: suggestion = "请检查本机可用空间，核对服务记录后再决定是否重画。"
        case .portraitOwner, .portraitLink: suggestion = "请先查看当前人物的定妆状态，避免重复出图。"
        case .hostBoot, .beforeGeneration, .worldInfo, .handoff:
            suggestion = "请核对当前启用的预设和扩展，重新预览。"
        case .adapt: suggestion = "请核对协议、输出格式和工具需求，调整后重新预览。"
        case .tools, .output: suggestion = "请核对工具权限和回复处理脚本，确认后重新预览。"
        case .preview: suggestion = "请核对本次设置后重新预览。"
        case .network, .response, .commit: suggestion = "请先核对服务记录和本局存档，再决定是否重发。"
        }
        return delivery == .unknown ? "服务方可能已处理，请先核对请求记录。" : suggestion
    }
}

/// The recorder follows one user action, including suspension for preview.
/// A WebKit callback reattaches it explicitly. Nothing is shared by session ID.
public final class StoryRequestTrace: @unchecked Sendable {
    @TaskLocal public static var current: StoryRequestTrace?
    private let lock = NSLock()
    private var kind: StoryModelProtocol?
    private var stage: StoryRequestDiagnostic.Stage = .preview
    private var delivery: StoryRequestDiagnostic.Delivery
    private var issue: StoryRequestDiagnostic.Code?
    private var owner: StoryRequestDiagnostic.Owner?
    private var status: Int?

    public init(kind: StoryModelProtocol? = nil, tracked: Bool = true) {
        self.kind = kind
        delivery = tracked ? .notSent : .unknown
    }
    public func step(_ stage: StoryRequestDiagnostic.Stage, kind: StoryModelProtocol? = nil) {
        lock.withLock {
            if issue == nil { self.stage = stage }
            if let kind { self.kind = kind }
        }
    }
    public func fail(_ stage: StoryRequestDiagnostic.Stage, _ code: StoryRequestDiagnostic.Code) {
        lock.withLock {
            if issue == nil || issue == .savedTextOnly { self.stage = stage; issue = code }
        }
    }
    public func tools(_ value: StoryRequestDiagnostic.Owner) {
        lock.withLock {
            if value == .unknown || value == .disabled || value == .conflict { owner = value }
            else { owner = owner == nil || owner == value ? value : .mixed }
        }
    }
    public func dispatched() {
        lock.withLock {
            delivery = .unknown
            status = nil
            if issue == nil { stage = .network }
        }
    }
    public func received(_ value: Int) {
        guard (100...599).contains(value) else { return }
        lock.withLock {
            delivery = .responded
            status = value
            if issue == nil { stage = .response }
        }
    }
    // Injected image transports can return data without an HTTP status.
    // Preserve a real POST status even if a subsequent download fails.
    func imageResponse() {
        lock.withLock {
            delivery = .responded
            if issue == nil { stage = .portraitDecode }
        }
    }

    public func evidence(for error: Error? = nil) -> StoryRequestDiagnostic {
        lock.withLock {
            var code = issue ?? .finished
            var capturedStage = stage
            if let error, issue == nil || issue == .savedTextOnly {
                switch error {
                case is CancellationError: code = .cancelled
                case is StoryModelWireError: capturedStage = .adapt; code = .unrepresentable
                case let failure as StoryModelVaultError:
                    switch failure {
                    case .configurationChanged: code = .settingsChanged
                    case .directSendNotApproved: code = .directApproval
                    default: code = .missingProfile
                    }
                case let failure as StoryHostGenerationRequest.Failure:
                    switch failure {
                    case .target, .disabled: code = .settingsChanged
                    case .effort, .messages, .parameters: capturedStage = .adapt; code = .unrepresentable
                    }
                case is URLError, is StoryModelConnectionError: code = .network
                case let failure as StoryTurnError:
                    switch failure {
                    case .storage: code = .localStorage
                    case .staleCount, .unavailableSession: code = .historyChanged
                    case .invalidAction: code = .invalidAction
                    }
                case let failure as StoryModelTransportError:
                    switch failure {
                    // Only received(_:) proves the status of an upstream request.
                    // A page can also synthesize an HTTP error locally.
                    case .http: code = .http
                    case .network: code = .network
                    case .responseTooLarge, .lineTooLong: code = .sizeLimit
                    case .providerError: code = .providerError
                    case .truncated, .empty, .length: code = .incomplete
                    case .unsupportedTools: capturedStage = .tools; code = .selection
                    case .toolCallingUnsupported: capturedStage = .tools; code = .toolUnsupported
                    case .refusal: code = .blocked
                    case .toolRoundLimit: capturedStage = .tools; code = .toolLimit
                    default: code = .malformed
                    }
                case let failure as StoryPortraitIssue:
                    switch failure {
                    case .invalidImage: code = .portraitInvalid
                    case .stale, .locked, .differentBody: code = .portraitChanged
                    default: code = .other
                    }
                case let failure as StoryGenerationError:
                    switch failure {
                    case .browserUnavailable: code = .hostMissing
                    case .busy: code = .busy
                    case .incomplete: code = .incomplete
                    case .needsSummaryProfile: code = .missingProfile
                    case .unheardReply: code = .hearing
                    case .unsupported: code = .unsupportedPreset
                    case .budget: code = .sizeLimit
                    }
                default: code = capturedStage == .portraitFile ? .portraitStorage : .other
                }
            }
            return .init(stage: capturedStage, code: code, delivery: delivery, kind: kind, owner: owner, httpStatus: status)
        }
    }
}
