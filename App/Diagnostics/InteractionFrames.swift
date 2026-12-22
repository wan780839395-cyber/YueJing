import QuartzCore
import SwiftUI

enum InteractionPage: String, CaseIterable {
    case shelf = "书架"
    case explore = "探索"
    case settings = "设置"
    case lobby = "故事大厅"
    case wizard = "小说开局"
    case theater = "故事剧场"
    case txt = "TXT 阅读"
    case epub = "EPUB 阅读"
    case transition = "切换页面"
}

/// Constant space per page. Display-link callbacks measure main run loop
/// cadence, not GPU presentation. Never retain a book, session or raw timeline.
struct InteractionFrames {
    struct Stats {
        private(set) var count = 0
        private(set) var elapsed: TimeInterval = 0
        private(set) var slowIntervals = 0
        private(set) var maximum: TimeInterval = 0

        var rate: Double { elapsed > 0 ? Double(count) / elapsed : 0 }

        mutating func add(_ duration: TimeInterval) {
            count += 1
            elapsed += duration
            maximum = max(maximum, duration)
            if duration > 1.5 / 60 { slowIntervals += 1 }
        }
    }

    private var previous: (timestamp: TimeInterval, page: InteractionPage)?
    private(set) var pages: [InteractionPage: Stats] = [:]

    mutating func pause() { previous = nil }

    mutating func tick(_ timestamp: TimeInterval, on page: InteractionPage) {
        guard timestamp.isFinite else { pause(); return }
        defer { previous = (timestamp, page) }
        guard let previous, timestamp > previous.timestamp else { return }
        let bucket = previous.page == page ? page : .transition
        pages[bucket, default: Stats()].add(timestamp - previous.timestamp)
    }
}

/// Opt-in and in memory only. Sampling never publishes a per-frame SwiftUI
/// update. Dismissing the diagnostics page resumes the selected screen.
@MainActor
final class InteractionFrameRecorder: NSObject {
    static let shared = InteractionFrameRecorder()
    private(set) var recording = false
    private(set) var frames = InteractionFrames()
    private var displayLink: CADisplayLink?
    private var page: InteractionPage?
    private var storyPage: InteractionPage = .lobby

    func start() {
        frames = InteractionFrames()
        recording = true
        updateLink()
    }

    func stop(clear: Bool = false) {
        recording = false
        updateLink()
        if clear { frames = InteractionFrames() }
    }

    func show(_ page: InteractionPage?) {
        self.page = page
        updateLink()
    }

    func showStory(_ section: InteractionPage) { storyPage = section }

    private func updateLink() {
        guard recording, page != nil else {
            displayLink?.invalidate()
            displayLink = nil
            frames.pause()
            return
        }
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func frame(_ link: CADisplayLink) {
        guard link === displayLink, let page else { return }
        frames.tick(link.timestamp, on: page == .lobby ? storyPage : page)
    }
}

struct InteractionFrameLifecycle: ViewModifier {
    let page: InteractionPage?
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let activePage = phase == .active ? page : nil
        content
            .onAppear { InteractionFrameRecorder.shared.show(activePage) }
            .onChange(of: activePage) { InteractionFrameRecorder.shared.show($0) }
            .onDisappear { InteractionFrameRecorder.shared.show(nil) }
    }
}

struct InteractionFrameReport: View {
    @State private var recording = false
    @State private var samples: [InteractionPage: InteractionFrames.Stats] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(recording ? "记录中，返回想检查的页面滑动，再回这里查看。" : "开始后返回书架、阅读器或剧场滑动，再回这里停止并查看。")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Button(recording ? "停止记录" : (samples.isEmpty ? "开始记录" : "重新记录")) {
                if recording { InteractionFrameRecorder.shared.stop() }
                else { InteractionFrameRecorder.shared.start() }
                refresh()
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("diagnostics.frames.toggle")

            ForEach(InteractionPage.allCases, id: \.self) { page in
                if let stats = samples[page] {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(page.rawValue).font(.subheadline.weight(.semibold))
                        Text("平均 \(stats.rate, specifier: "%.1f") 次/秒 · 最长 \(stats.maximum * 1000, specifier: "%.1f") ms")
                        Text("\(stats.count) 次间隔中，有 \(stats.slowIntervals) 次超过 25 ms")
                    }
                    .font(.footnote.monospacedDigit())
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("diagnostics.frames.\(page.rawValue)")
                }
            }
            Text("60 帧时每帧约 16.7 ms。这里只统计前台显示回调，包含静止时间，无法证明每帧都已画出。长间隔也可能受低电量模式或发热影响。记录只留在本次运行内，关闭开发者模式即清除。")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { refresh() }
    }

    private func refresh() {
        let recorder = InteractionFrameRecorder.shared
        recording = recorder.recording
        samples = recorder.frames.pages
    }
}
