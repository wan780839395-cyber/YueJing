import ReaderDomain

extension StoryPresetLogUploadNotice {
    var explanation: String {
        let state: String
        switch enabled {
        case .some(true): state = "原预设开启了 SPreset 日志上传"
        case .some(false): state = "原预设关闭了 SPreset 日志上传"
        case nil: state = "未识别出原预设的 SPreset 日志上传开关"
        }
        let detail = hasAddress ? "含 HTTP(S) 地址" : "未发现 HTTP(S) 地址"
        return state + "，" + detail + "。阅境不启用此上传配置。已移除识别出的上传设置和条目内的配置副本，原文件不变。"
    }
}

extension StoryPresetDependencyReport.Item {
    func title(in version: StoryPresetVersion) -> String {
        switch kind {
        case .finalRequest: return "SPreset 请求提交前"
        case .output: return "SPreset 回复处理"
        case .formatter: return "SPreset 工具结果格式化"
        case .toolCode: return "工具 \(index + 1) · 代码定义"
        case .toolForm: return "工具 \(index + 1) · 表单定义"
        case .toolReference: return "工具 \(index + 1) · 引用外部定义"
        case .display:
            let label = version.regexRules.indices.contains(index) ? version.regexRules[index].name : ""
            return "显示正则 \(index + 1) · " + label
        default:
            let label = version.scheduledTasks.indices.contains(index) ? version.scheduledTasks[index].name : ""
            let route: String
            switch kind {
            case .helper: route = "助手脚本"
            case .nativeHook: route = "原生字面量钩子"
            case .script: route = "任务脚本"
            case .template: route = "模型模板"
            default: route = "任务声明"
            }
            return route + " \(index + 1) · " + label
        }
    }

    var gateText: String {
        StoryPresetDependencyReport.Gate.allCases.filter(gates.contains).map(\.title).joined(separator: " · ")
    }
    var triggerText: String {
        StoryPresetDependencyReport.Trigger.allCases.filter(triggers.contains).map(\.title).joined(separator: " · ")
    }
}

extension StoryPresetInterval {
    var label: String {
        let unit = countsUser && countsReply ? "双方消息" : countsUser ? "玩家消息" : "角色消息"
        let when = timing == "after_user" ? "玩家发言后" : timing == "any_message" ? "消息提交后" : "角色回复后"
        return "每 \(interval) 条\(unit) · \(when)"
    }
}

extension StoryPresetDependencyReport.Gate {
    var title: String {
        switch self {
        case .disabled: "已停用"
        case .presetRegexNotAllowed: "未授权本预设正则"
        case .manualOnly: "仅手动"
        case .autoOff: "自动触发已关"
        case .masterOff: "循环任务总开关已关"
        case .noModel: "未绑定模型"
        case .noApproval: "未授权自动调用模型"
        case .noTiming: "未匹配自动触发条件"
        case .noHandler: "未找到本项处理入口"
        case .invalidTool: "工具声明无效"
        case .toolModeOff: "工具调用已关"
        case .directTransport: "当前绕过虚拟请求桥"
        case .renderingOff: "块渲染已关"
        case .interactionOff: "交互桥已关"
        case .processorOff: "未开启回复处理或工具结果消费"
        case .missingScript: "缺少脚本正文"
        }
    }
}

extension StoryPresetDependencyReport.Trigger {
    var title: String {
        switch self {
        case .boot: "宿主加载时"
        case .beforePrompt: "构建提示词前"
        case .interval: "按消息间隔"
        case .manual: "手动入口"
        case .toolCall: "模型选择工具后"
        case .request: "最终请求提交前"
        case .reply: "收到完整回复后"
        case .toolResult: "有工具结果时"
        case .rendering: "正则命中后渲染"
        }
    }
}

extension StoryPresetScriptScan.WriteScope {
    var note: String {
        switch self {
        case .selectedPrompts:
            "savePreset 仅接受当前预设的提示词和当前顺序。生成时的暂存回执不代表已写入。"
        case .sessionRegex:
            "修改正则需明确指定本局，核对原规则并经你确认。这里的接口不能替换全局或角色正则。"
        case .chatMetadata:
            "saveMetadata 仅保存本局元数据。关联世界书时只接受本页新建、等待绑定的本局书，不能改绑已有书。"
        }
    }
}

extension StoryPresetScriptScan.Dependency {
    var title: String {
        switch self {
        case .context: "酒馆上下文"
        case .tasks: "XBTasks 任务管理"
        case .variables: "变量读写"
        case .chat: "消息读写"
        case .worldBook: "世界书"
        case .preset: "预设切换或修改"
        case .regex: "正则接口"
        case .prompts: "提示词注入"
        case .events: "事件与按钮"
        case .slash: "斜杠命令"
        case .tools: "工具注册"
        case .model: "模型请求"
        case .hostModule: "宿主内置模块"
        case .unknownModule: "未确认模块"
        case .remoteModule: "远端模块"
        case .network: "网络请求"
        case .pluginService: "插件服务"
        case .browserStorage: "网页存储"
        case .dom: "网页结构"
        case .parentFrame: "父页面"
        case .jquery: "jQuery 接口"
        case .webkit: "页面消息桥"
        case .externalLibrary: "第三方库"
        case .dynamicCode: "动态代码或插值"
        case .scriptData: "助手脚本数据"
        }
    }
}
