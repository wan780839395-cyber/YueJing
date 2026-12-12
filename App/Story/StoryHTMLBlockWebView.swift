import Combine
import Foundation
import ReaderDomain
import SwiftUI
import UIKit
import WebKit

// MARK: - STscript Bridge Request

struct StorySTscriptBridgeRequest: Equatable, Sendable {
    let command: StorySTscriptCommand
    let rawCommand: String
    let userTriggered: Bool
}

// MARK: - Branch Variable Dot-Path & Template Pattern Helpers

enum StoryBranchVariableAccessor {
    static func read(_ path: String, in variables: [String: String]) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let direct = variables[trimmed] {
            return direct
        }
        let keys = trimmed.components(separatedBy: ".")
        guard keys.count > 1,
              let rootKey = keys.first,
              let rootRaw = variables[rootKey],
              var node = parseJSONFragment(rootRaw) else {
            return nil
        }
        for key in keys.dropFirst() {
            if let array = node as? [Any], let index = Int(key), array.indices.contains(index) {
                node = array[index]
            } else if let dict = node as? [String: Any], let next = dict[key] {
                node = next
            } else {
                return nil
            }
        }
        return stringifyJSONValue(node)
    }

    static func write(_ value: String, at path: String, in variables: inout [String: String]) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let keys = trimmed.components(separatedBy: ".")
        guard keys.count > 1,
              let rootKey = keys.first,
              !keys.contains(where: { $0.isEmpty }) else {
            variables[trimmed] = value
            return
        }

        let rootExisting = variables[rootKey].flatMap(parseJSONFragment)
        var trail: [(Any?, String)] = []
        var cursor: Any? = rootExisting
        for key in keys.dropFirst() {
            trail.append((cursor, key))
            if let array = cursor as? [Any], let index = Int(key), array.indices.contains(index) {
                cursor = array[index]
            } else {
                cursor = (cursor as? [String: Any])?[key]
            }
        }

        var updated: Any = parseJSONFragment(value) ?? value
        for (parent, key) in trail.reversed() {
            if var array = parent as? [Any], let index = Int(key), array.indices.contains(index) {
                array[index] = updated
                updated = array
            } else {
                var object = parent as? [String: Any] ?? [:]
                object[key] = updated
                updated = object
            }
        }

        if let encoded = stringifyJSONValue(updated) {
            variables[rootKey] = encoded
        } else {
            variables[trimmed] = value
        }
    }

    static func parseTemplatePatterns(_ raw: String) -> [String: String] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var patterns: [String: String] = [:]
        for line in normalized.components(separatedBy: "\n") {
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty,
                  let separator = trimmedLine.firstIndex(of: "=") else {
                continue
            }
            let key = trimmedLine[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
            let pattern = trimmedLine[trimmedLine.index(after: separator)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !pattern.isEmpty else { continue }
            patterns[key] = pattern
        }
        return patterns
    }

    private static func parseJSONFragment(_ text: String) -> Any? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }

    private static func stringifyJSONValue(_ value: Any) -> String? {
        if let string = value as? String {
            return string
        }
        guard JSONSerialization.isValidJSONObject(value) || value is NSNumber || value is NSNull else {
            return String(describing: value)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]) else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - CSS Theme Tokens & Sandboxed Document Builder

struct StoryHTMLStyleTokens: Equatable {
    let isDark: Bool
    let pageHex: String
    let surfaceHex: String
    let subtleSurfaceHex: String
    let foregroundHex: String
    let secondaryHex: String
    let accentHex: String
    let accentSoftRGBA: String
    let sealHex: String
    let edgeRGBA: String
    let fontStack: String
    let baseFontSizePx: Int

    private struct CacheKey: Hashable {
        let palette: StoryResolvedStyle.PaletteKind
        let typography: StoryResolvedStyle.TypographyKind
        let isDark: Bool
        let followPresetHTMLFont: Bool
        let fontSizeRounded: Int
        let fontFamily: StoryFontFamilyOption
        let customFontName: String
    }

    @MainActor
    private static var cache: [CacheKey: StoryHTMLStyleTokens] = [:]

    @MainActor
    static func cached(for style: StoryResolvedStyle) -> StoryHTMLStyleTokens {
        let reading = style.readingTypography.validated
        let key = CacheKey(
            palette: style.palette,
            typography: style.typography,
            isDark: style.isDark,
            followPresetHTMLFont: reading.followPresetHTMLFont,
            fontSizeRounded: Int(reading.fontSize.rounded()),
            fontFamily: reading.fontFamily,
            customFontName: style.customFontName ?? ""
        )
        if let existing = cache[key] {
            return existing
        }
        let tokens = StoryHTMLStyleTokens(style: style)
        if cache.count >= 32 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = tokens
        return tokens
    }

    @MainActor
    init(style: StoryResolvedStyle) {
        self.isDark = style.isDark
        let traits = UITraitCollection(userInterfaceStyle: style.isDark ? .dark : .light)
        self.pageHex = Self.cssColor(style.pageBackground, traits: traits, fallback: style.isDark ? "#0b121a" : "#f7f5f0")
        self.surfaceHex = Self.cssColor(style.surface, traits: traits, fallback: style.isDark ? "#15212d" : "#ffffff")
        self.subtleSurfaceHex = Self.cssColor(style.subtleSurface, traits: traits, fallback: style.isDark ? "#1e2d3b" : "#ede9e0")
        self.foregroundHex = Self.cssColor(style.foreground, traits: traits, fallback: style.isDark ? "#f1efe9" : "#1b2226")
        self.secondaryHex = Self.cssColor(style.secondary, traits: traits, fallback: style.isDark ? "#b9bec0" : "#546065")
        self.accentHex = Self.cssColor(style.accent, traits: traits, fallback: style.isDark ? "#e5b75e" : "#be3b2b")
        self.accentSoftRGBA = Self.cssColor(style.accentSoft, traits: traits, fallback: style.isDark ? "rgba(229,183,94,0.18)" : "rgba(190,59,43,0.13)")
        self.sealHex = Self.cssColor(style.sealAccent, traits: traits, fallback: style.isDark ? "#7baab7" : "#2c646e")
        self.edgeRGBA = Self.cssColor(style.edge, traits: traits, fallback: style.isDark ? "rgba(229,183,94,0.32)" : "rgba(44,100,110,0.28)")
        let reading = style.readingTypography.validated
        if reading.followPresetHTMLFont {
            self.baseFontSizePx = 15
            switch style.typography {
            case .classicSerif, .calligraphicHeader:
                self.fontStack = "\"Songti SC\", \"Noto Serif SC\", Georgia, ui-serif, serif"
            case .editorialSans:
                self.fontStack = "-apple-system, BlinkMacSystemFont, \"PingFang SC\", \"Hiragino Sans GB\", sans-serif"
            }
        } else {
            self.baseFontSizePx = max(13, min(26, Int(reading.fontSize.rounded()) - 1))
            switch reading.fontFamily {
            case .followStyle:
                switch style.typography {
                case .classicSerif, .calligraphicHeader:
                    self.fontStack = "\"Songti SC\", \"Noto Serif SC\", Georgia, ui-serif, serif"
                case .editorialSans:
                    self.fontStack = "-apple-system, BlinkMacSystemFont, \"PingFang SC\", \"Hiragino Sans GB\", sans-serif"
                }
            case .systemSerif:
                self.fontStack = "\"Songti SC\", \"Noto Serif SC\", Georgia, ui-serif, serif"
            case .systemSans:
                self.fontStack = "-apple-system, BlinkMacSystemFont, \"PingFang SC\", \"Hiragino Sans GB\", sans-serif"
            case .systemRounded:
                self.fontStack = "ui-rounded, \"PingFang SC\", -apple-system, sans-serif"
            case .kaiti:
                self.fontStack = "\"Kaiti SC\", \"STKaiti\", \"Songti SC\", serif"
            case .customImported:
                if let custom = style.customFontName, !custom.isEmpty {
                    let escaped = custom.replacingOccurrences(of: "\"", with: "")
                    self.fontStack = "\"\(escaped)\", \"Songti SC\", -apple-system, sans-serif"
                } else {
                    self.fontStack = "\"Songti SC\", \"Noto Serif SC\", Georgia, ui-serif, serif"
                }
            }
        }
    }
    @MainActor
    private static func cssColor(_ color: Color, traits: UITraitCollection, fallback: String) -> String {
        let resolved = UIColor(color).resolvedColor(with: traits)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return formatCSS(r: r, g: g, b: b, a: a)
        }
        var white: CGFloat = 0
        if resolved.getWhite(&white, alpha: &a) {
            return formatCSS(r: white, g: white, b: white, a: a)
        }
        if let srgb = CGColorSpace(name: CGColorSpace.sRGB),
           let converted = resolved.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
           let components = converted.components,
           components.count >= 3 {
            let alpha = components.count >= 4 ? components[3] : 1.0
            return formatCSS(r: components[0], g: components[1], b: components[2], a: alpha)
        }
        return fallback
    }

    private static func formatCSS(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) -> String {
        let ri = Int((min(max(r, 0), 1) * 255).rounded())
        let gi = Int((min(max(g, 0), 1) * 255).rounded())
        let bi = Int((min(max(b, 0), 1) * 255).rounded())
        let clampedA = min(max(a, 0), 1)
        if clampedA >= 0.995 {
            return String(format: "#%02x%02x%02x", ri, gi, bi)
        }
        return String(format: "rgba(%d,%d,%d,%.3f)", ri, gi, bi, clampedA)
    }
}

enum StoryHTMLDocumentBuilder {
    private static let headOpenRegex = try! NSRegularExpression(pattern: "(?i)<head\\b[^>]*>")
    private static let headCloseRegex = try! NSRegularExpression(pattern: "(?i)</head\\s*>")
    private static let bodyCloseRegex = try! NSRegularExpression(pattern: "(?i)</body\\s*>")
    private static let htmlOpenRegex = try! NSRegularExpression(pattern: "(?i)<html\\b[^>]*>")

    /// Non-layered, high-specificity height protection inserted after author styles
    /// so full-page templates using `body { min-height: 100vh; display: flex; align-items: center; }`
    /// cannot trigger a viewport-height positive feedback loop inside an auto-sizing WKWebView.
    private static let heightGuardStyle: String = """
    <style id="__yj_height_guard">
    :root, html, html body {
      height: auto !important;
      min-height: 0 !important;
      max-height: none !important;
    }
    html body {
      align-content: flex-start !important;
    }
    </style>
    """

    private static let backdropFilterRegex = try! NSRegularExpression(
        pattern: #"(?i)(-webkit-)?backdrop-filter\s*:\s*[^;}\n]+"#
    )
    private static let infiniteAnimationRegex = try! NSRegularExpression(
        pattern: #"(?i)(\banimation(?:-iteration-count)?\s*:[^;}\n]*?)\binfinite\b"#
    )

    /// Softens heavy offscreen GPU blur (`backdrop-filter`) and infinite CSS animations
    /// in the rendered WKWebView copy only (never mutates stored turn prose).
    private static func optimizeHeavyRenderCSS(in rawHTML: String) -> String {
        let lower = rawHTML.lowercased()
        let hasBackdrop = lower.contains("backdrop-filter")
        let hasInfinite = lower.contains("infinite")
        guard hasBackdrop || hasInfinite else { return rawHTML }
        var output = rawHTML
        if hasBackdrop {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = backdropFilterRegex.stringByReplacingMatches(
                in: output,
                options: [],
                range: range,
                withTemplate: "$1backdrop-filter: none"
            )
        }
        if hasInfinite {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = infiniteAnimationRegex.stringByReplacingMatches(
                in: output,
                options: [],
                range: range,
                withTemplate: "$1 1"
            )
        }
        return output
    }

    static func wrap(html: String, tokens: StoryHTMLStyleTokens) -> String {
        let optimizedHTML = optimizeHeavyRenderCSS(in: html)
        let injectionHead = headPreamble(tokens: tokens)
        let nsHTML = optimizedHTML as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)

        if let headMatch = headOpenRegex.firstMatch(in: optimizedHTML, range: fullRange) {
            let insertAt = NSMaxRange(headMatch.range)
            let prefix = nsHTML.substring(to: insertAt)
            let suffix = nsHTML.substring(from: insertAt)
            let withHead = prefix + "\n" + injectionHead + "\n" + suffix
            return injectHeightGuard(into: withHead)
        }

        if let htmlMatch = htmlOpenRegex.firstMatch(in: optimizedHTML, range: fullRange) {
            let insertAt = NSMaxRange(htmlMatch.range)
            let prefix = nsHTML.substring(to: insertAt)
            let suffix = nsHTML.substring(from: insertAt)
            let withHead = prefix + "\n<head>\n" + injectionHead + "\n</head>\n" + suffix
            return injectHeightGuard(into: withHead)
        }

        let scheme = tokens.isDark ? "dark" : "light"
        return """
        <!DOCTYPE html>
        <html lang="zh-Hans" data-yj-theme="\(scheme)" data-theme="\(scheme)" class="\(scheme)">
        <head>
        <meta charset="utf-8">
        \(injectionHead)
        \(heightGuardStyle)
        </head>
        <body>
        <div id="__yj_root">
        \(optimizedHTML)
        </div>
        </body>
        </html>
        """
    }

    private static func injectHeightGuard(into document: String) -> String {
        let nsDoc = document as NSString
        let range = NSRange(location: 0, length: nsDoc.length)
        if let bodyClose = bodyCloseRegex.firstMatch(in: document, range: range) {
            let pos = bodyClose.range.location
            return nsDoc.substring(to: pos) + "\n" + heightGuardStyle + "\n" + nsDoc.substring(from: pos)
        }
        if let headClose = headCloseRegex.firstMatch(in: document, range: range) {
            let pos = headClose.range.location
            return nsDoc.substring(to: pos) + "\n" + heightGuardStyle + "\n" + nsDoc.substring(from: pos)
        }
        return document + "\n" + heightGuardStyle
    }

    private static func headPreamble(tokens: StoryHTMLStyleTokens) -> String {
        let scheme = tokens.isDark ? "dark" : "light"
        return """
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none';">
        <style id="__yj_base_css">
        @layer yj-base {
          :root {
            color-scheme: \(scheme);
            --yj-bg: \(tokens.pageHex);
            --yj-surface: \(tokens.surfaceHex);
            --yj-subtle: \(tokens.subtleSurfaceHex);
            --yj-fg: \(tokens.foregroundHex);
            --yj-secondary: \(tokens.secondaryHex);
            --yj-accent: \(tokens.accentHex);
            --yj-accent-soft: \(tokens.accentSoftRGBA);
            --yj-seal: \(tokens.sealHex);
            --yj-edge: \(tokens.edgeRGBA);
          }
          *, *::before, *::after {
            box-sizing: border-box;
          }
          html, body {
            margin: 0;
            padding: 0;
            width: 100%;
            height: auto;
            min-height: 0;
            background: transparent;
            color: var(--yj-fg);
            font-family: \(tokens.fontStack);
            font-size: \(tokens.baseFontSizePx)px;
            -webkit-text-size-adjust: 100%;
            overflow-wrap: break-word;
            word-break: break-word;
            touch-action: pan-y;
            overscroll-behavior-y: auto;
            -webkit-overflow-scrolling: auto;
          }
          #__yj_root {
            width: 100%;
            padding: 12px 14px;
          }
          h1, h2, h3, h4, h5, h6 {
            color: var(--yj-fg);
            margin: 0.4em 0 0.5em;
            line-height: 1.35;
          }
          p {
            margin: 0 0 0.7em;
          }
          p:last-child {
            margin-bottom: 0;
          }
          img, svg, canvas {
            max-width: 100%;
            height: auto;
          }
          table {
            width: 100%;
            border-collapse: collapse;
            font-size: 0.92em;
            margin: 0.5em 0;
          }
          th, td {
            padding: 6px 8px;
            border: 1px solid var(--yj-edge);
            text-align: left;
            vertical-align: top;
          }
          th {
            background: var(--yj-subtle);
            color: var(--yj-fg);
            font-weight: 600;
          }
          pre, code {
            font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
            font-size: 0.88em;
          }
          pre {
            overflow-x: auto;
            padding: 10px 12px;
            border-radius: 10px;
            background: var(--yj-subtle);
            border: 1px solid var(--yj-edge);
          }
          hr {
            border: 0;
            border-top: 1px solid var(--yj-edge);
            margin: 10px 0;
          }
          a {
            color: var(--yj-accent);
            text-decoration: none;
          }
          button, input[type="button"], input[type="submit"], [role="button"] {
            font: inherit;
            font-size: 0.92em;
            font-weight: 600;
            color: var(--yj-accent);
            background: var(--yj-accent-soft);
            border: 1px solid var(--yj-edge);
            border-radius: 10px;
            padding: 6px 12px;
            min-height: 34px;
            cursor: pointer;
            -webkit-tap-highlight-color: transparent;
          }
          button:active, [role="button"]:active {
            opacity: 0.78;
          }
          details {
            border: 1px solid var(--yj-edge);
            border-radius: 10px;
            padding: 8px 10px;
            background: var(--yj-subtle);
          }
          summary {
            cursor: pointer;
            font-weight: 600;
            color: var(--yj-fg);
          }
        }
        </style>
        """
    }

    static let heightObserverUserScript: String = """
    (function() {
      if (window.__yjHeightInstalled) return;
      window.__yjHeightInstalled = true;
      var scheduled = false;
      var debounceTimer = null;
      var lastSent = -1;
      var ignoredTags = {
        SCRIPT: true, STYLE: true, LINK: true, META: true,
        NOSCRIPT: true, TEMPLATE: true, TITLE: true, BASE: true
      };
      function isVisibleElement(el) {
        if (!el || el.nodeType !== 1) return false;
        if (ignoredTags[el.tagName]) return false;
        try {
          var cs = window.getComputedStyle(el);
          if (!cs || cs.display === 'none') return false;
        } catch (_) {}
        return true;
      }
      function measureEnvelope(container) {
        if (!container) return 0;
        var cs = null;
        try { cs = window.getComputedStyle(container); } catch (_) {}
        var padTop = cs ? (parseFloat(cs.paddingTop) || 0) : 0;
        var padBottom = cs ? (parseFloat(cs.paddingBottom) || 0) : 0;
        var borderTop = cs ? (parseFloat(cs.borderTopWidth) || 0) : 0;
        var borderBottom = cs ? (parseFloat(cs.borderBottomWidth) || 0) : 0;

        var minTop = Infinity;
        var maxBottom = -Infinity;
        var nodes = container.childNodes;
        for (var i = 0; i < nodes.length; i++) {
          var node = nodes[i];
          if (node.nodeType === 1) {
            if (!isVisibleElement(node)) continue;
            var rect = node.getBoundingClientRect();
            if (rect.width === 0 && rect.height === 0 && node.children.length === 0) continue;
            var ncs = null;
            try { ncs = window.getComputedStyle(node); } catch (_) {}
            var mt = ncs ? Math.max(0, parseFloat(ncs.marginTop) || 0) : 0;
            var mb = ncs ? Math.max(0, parseFloat(ncs.marginBottom) || 0) : 0;
            var elHeight = rect.height || 0;
            if (ncs && (ncs.overflowY === 'visible' || ncs.overflowY === '') && node.scrollHeight > elHeight + 1) {
              elHeight = node.scrollHeight;
            }
            var top = rect.top - mt;
            var bottom = rect.top + elHeight + mb;
            if (top < minTop) minTop = top;
            if (bottom > maxBottom) maxBottom = bottom;
          } else if (node.nodeType === 3 && node.nodeValue && node.nodeValue.trim().length > 0) {
            try {
              var range = document.createRange();
              range.selectNodeContents(node);
              var tr = range.getBoundingClientRect();
              if (tr.height > 0) {
                if (tr.top < minTop) minTop = tr.top;
                if (tr.bottom > maxBottom) maxBottom = tr.bottom;
              }
            } catch (_) {}
          }
        }
        if (isFinite(minTop) && isFinite(maxBottom) && maxBottom > minTop) {
          return Math.ceil((maxBottom - minTop) + padTop + padBottom + borderTop + borderBottom);
        }
        var fallbackRect = container.getBoundingClientRect();
        return Math.ceil(fallbackRect.height || 0);
      }
      function measure() {
        scheduled = false;
        var root = document.getElementById('__yj_root');
        var h = 0;
        if (root) {
          var rootRect = root.getBoundingClientRect();
          var envelope = measureEnvelope(root);
          h = Math.max(Math.ceil(rootRect.height || 0), envelope);
        } else if (document.body) {
          h = measureEnvelope(document.body);
        }
        if (isFinite(h) && h > 0) {
          var rounded = Math.ceil(h);
          if (lastSent < 0 || Math.abs(rounded - lastSent) >= 2) {
            lastSent = rounded;
            try { window.webkit.messageHandlers.yjHeight.postMessage(rounded); } catch (_) {}
          }
        }
      }
      function scheduleImmediate() {
        if (!scheduled) {
          scheduled = true;
          requestAnimationFrame(measure);
        }
      }
      function schedule() {
        if (lastSent < 0) {
          scheduleImmediate();
          return;
        }
        if (debounceTimer) return;
        debounceTimer = setTimeout(function() {
          debounceTimer = null;
          scheduleImmediate();
        }, 48);
      }
      window.__yjMeasureHeight = schedule;
      var ro = null;
      var observedSet = (typeof WeakSet !== 'undefined') ? new WeakSet() : null;
      function attachResizeObservers() {
        if (!ro) return;
        try {
          var rootEl = document.getElementById('__yj_root');
          if (rootEl) {
            if (!observedSet || !observedSet.has(rootEl)) {
              if (observedSet) observedSet.add(rootEl);
              ro.observe(rootEl);
            }
            return;
          }
          if (document.body) {
            var children = document.body.children;
            for (var i = 0; i < children.length; i++) {
              var child = children[i];
              if (!isVisibleElement(child)) continue;
              if (!observedSet || !observedSet.has(child)) {
                if (observedSet) observedSet.add(child);
                ro.observe(child);
              }
            }
          }
        } catch (_) {}
      }
      if (typeof ResizeObserver !== 'undefined') {
        try {
          ro = new ResizeObserver(schedule);
          attachResizeObservers();
        } catch (_) {}
      }
      if (typeof MutationObserver !== 'undefined' && document.body) {
        try {
          var mo = new MutationObserver(function(mutations) {
            for (var i = 0; i < mutations.length; i++) {
              if (mutations[i].type === 'childList') {
                attachResizeObservers();
                break;
              }
            }
            schedule();
          });
          mo.observe(document.body, { childList: true, subtree: true, characterData: true });
        } catch (_) {}
      }
      window.addEventListener('message', function(ev) {
        try {
          var data = ev && ev.data;
          if (!data || typeof data !== 'object') return;
          if (data.type === 'resizeIframe' || data.type === 'resize' || data.type === 'yjResize') {
            var requested = Number(data.height);
            if (isFinite(requested) && requested > 0 && requested <= 20000) {
              var rounded = Math.ceil(requested);
              if (Math.abs(rounded - lastSent) >= 1) {
                lastSent = rounded;
                try { window.webkit.messageHandlers.yjHeight.postMessage(rounded); } catch (_) {}
              }
            } else {
              schedule();
            }
          }
        } catch (_) {}
      });
      window.addEventListener('load', function() {
        attachResizeObservers();
        schedule();
      });
      if (document.fonts && document.fonts.ready) {
        document.fonts.ready.then(schedule).catch(function() {});
      }
      schedule();
      setTimeout(schedule, 120);
      setTimeout(schedule, 360);
    })();
    """

    static func safeJSONObjectLiteral(_ dict: [String: String]) -> String {
        guard !dict.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let raw = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return raw
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
            .replacingOccurrences(of: "</", with: "<\\/")
    }

    static func stscriptBridgeUserScript(
        enabled: Bool,
        isDark: Bool,
        initialChatVars: [String: String] = [:],
        initialGlobalVars: [String: String] = [:],
        latestFloor: Int = 0
    ) -> String {
        let initialTheme = isDark ? "dark" : "light"
        let initialChatJSON = enabled ? safeJSONObjectLiteral(initialChatVars) : "{}"
        let initialGlobalJSON = enabled ? safeJSONObjectLiteral(initialGlobalVars) : "{}"
        let initialFloorValue = enabled ? max(0, latestFloor) : 0
        let invokeBody: String
        if enabled {
            invokeBody = """
              var nextId = 1;
              var pending = Object.create(null);
              var lastUserActionTs = 0;
              function markUserAction() { lastUserActionTs = Date.now(); }
              ['pointerdown', 'pointerup', 'touchstart', 'touchend', 'click', 'keydown'].forEach(function(evt) {
                document.addEventListener(evt, markUserAction, true);
              });
              window.__yjResolveSTscript = function(id, value, error) {
                var entry = pending[id];
                if (!entry) return;
                delete pending[id];
                if (error) {
                  entry.reject(new Error(String(error)));
                } else {
                  entry.resolve(value == null ? '' : String(value));
                }
              };
              function invokeSTscript(command) {
                var text = (command == null) ? '' : String(command).trim();
                if (!text) return Promise.resolve('');
                var id = nextId++;
                var activated = false;
                try {
                  if (navigator.userActivation && navigator.userActivation.isActive) {
                    activated = true;
                  }
                } catch (_) {}
                if (!activated && (Date.now() - lastUserActionTs) < 1500) {
                  activated = true;
                }
                return new Promise(function(resolve, reject) {
                  pending[id] = { resolve: resolve, reject: reject };
                  try {
                    window.webkit.messageHandlers.yjSTscript.postMessage({
                      id: id,
                      command: text,
                      userTriggered: activated
                    });
                  } catch (_) {
                    delete pending[id];
                    resolve('');
                  }
                });
              }
            """
        } else {
            invokeBody = """
              function invokeSTscript() { return Promise.resolve(''); }
            """
        }

        return """
        (function() {
          if (window.__yjSTscriptInstalled) return;
          window.__yjSTscriptInstalled = true;
          var bridgeEnabled = \(enabled ? "true" : "false");
        \(invokeBody)
          window.STscript = invokeSTscript;
          window.stscript = invokeSTscript;
          window.triggerSlash = invokeSTscript;

          var localVars = Object.assign(Object.create(null), \(initialChatJSON));
          var globalVars = Object.assign(Object.create(null), \(initialGlobalJSON));
          var currentLatestFloor = \(initialFloorValue);
          var eventListeners = Object.create(null);
          function stringifyValue(value) {
            if (value == null) return '';
            if (typeof value === 'string') return value;
            try { return JSON.stringify(value); } catch (_) { return String(value); }
          }
          function parseJSONSafe(raw, fallback) {
            if (!raw || typeof raw !== 'string') return fallback;
            try { return JSON.parse(raw); } catch (_) { return fallback; }
          }
          function hydrateValue(raw) {
            if (typeof raw !== 'string') return raw;
            var t = raw.trim();
            if ((t.charAt(0) === '{' && t.charAt(t.length - 1) === '}') || (t.charAt(0) === '[' && t.charAt(t.length - 1) === ']')) {
              try { return JSON.parse(t); } catch (_) { return raw; }
            }
            return raw;
          }
          function quoteKey(key) {
            var clean = String(key == null ? '' : key).trim();
            if (!clean) return '';
            return /\\s/.test(clean) ? '"' + clean.replace(/"/g, '\\\\"') + '"' : clean;
          }
          function emitEvent(eventName) {
            var args = Array.prototype.slice.call(arguments, 1);
            var list = eventListeners[eventName] || [];
            for (var i = 0; i < list.length; i++) {
              try { list[i].apply(null, args); } catch (_) {}
            }
            if (bridgeEnabled && eventName && eventName !== 'variables_updated') {
              try {
                window.webkit.messageHandlers.\(StorySandboxedWKWebView.stscriptMessageName).postMessage({
                  id: 0,
                  relayEvent: String(eventName),
                  payload: args.length > 0 ? args[0] : null
                });
              } catch (_) {}
            }
          }
          function onEvent(eventName, fn) {
            if (typeof fn !== 'function') return;
            if (!eventListeners[eventName]) eventListeners[eventName] = [];
            eventListeners[eventName].push(fn);
          }
          function offEvent(eventName, fn) {
            var list = eventListeners[eventName];
            if (!list || !list.length) return;
            if (typeof fn !== 'function') {
              delete eventListeners[eventName];
              return;
            }
            eventListeners[eventName] = list.filter(function(item) { return item !== fn; });
          }
          function copyMap(map) {
            var out = {};
            var keys = Object.keys(map || {});
            for (var i = 0; i < keys.length; i++) {
              out[keys[i]] = hydrateValue(map[keys[i]]);
            }
            return out;
          }
          function isGlobalOpts(opts) {
            return !!(opts && typeof opts === 'object' && String(opts.type || '').toLowerCase() === 'global');
          }
          function substituteLocalMacros(text) {
            if (text == null) return '';
            var str = String(text);
            if (!bridgeEnabled) return str;
            return str.replace(/\\{\\{\\s*(getglobalvar|getvar|var|lastMessageId)(?:::([^}]+))?\\s*\\}\\}/gi, function(match, fn, arg) {
              var lower = String(fn || '').toLowerCase();
              if (lower === 'lastmessageid') return String(currentLatestFloor);
              var key = String(arg == null ? '' : arg).trim();
              if (!key) return '';
              if (lower === 'getglobalvar') {
                return Object.prototype.hasOwnProperty.call(globalVars, key) ? String(globalVars[key]) : '';
              }
              return Object.prototype.hasOwnProperty.call(localVars, key) ? String(localVars[key]) : '';
            });
          }

          window.__yjSyncVariables = function(nextChat, nextGlobal, nextFloor) {
            if (!bridgeEnabled) return;
            try {
              var c = Object.create(null);
              if (nextChat && typeof nextChat === 'object') {
                Object.keys(nextChat).forEach(function(k) { c[k] = stringifyValue(nextChat[k]); });
              }
              localVars = c;
              var g = Object.create(null);
              if (nextGlobal && typeof nextGlobal === 'object') {
                Object.keys(nextGlobal).forEach(function(k) { g[k] = stringifyValue(nextGlobal[k]); });
              }
              globalVars = g;
              if (typeof nextFloor === 'number' && isFinite(nextFloor)) {
                currentLatestFloor = Math.max(0, Math.floor(nextFloor));
              }
              emitEvent('variables_updated', { chat: copyMap(localVars), global: copyMap(globalVars) });
            } catch (_) {}
          };

          var tavernHelper = {
            triggerSlash: invokeSTscript,
            getVar: function(key) {
              if (!bridgeEnabled) return Promise.resolve('');
              var k = quoteKey(key);
              if (!k) return Promise.resolve('');
              return invokeSTscript('/getvar ' + k).then(function(val) {
                localVars[String(key)] = val;
                return val;
              });
            },
            getVariable: function(key) { return tavernHelper.getVar(key); },
            setVar: function(key, value) {
              if (!bridgeEnabled) return Promise.resolve('');
              var k = quoteKey(key);
              if (!k) return Promise.resolve('');
              var s = stringifyValue(value);
              localVars[String(key)] = s;
              return invokeSTscript('/setvar ' + k + ' ' + s);
            },
            setVariable: function(key, value) { return tavernHelper.setVar(key, value); },
            getGlobalVar: function(key) {
              if (!bridgeEnabled) return Promise.resolve('');
              var k = quoteKey(key);
              if (!k) return Promise.resolve('');
              return invokeSTscript('/getglobalvar ' + k).then(function(val) {
                globalVars[String(key)] = val;
                return val;
              });
            },
            setGlobalVar: function(key, value) {
              if (!bridgeEnabled) return Promise.resolve('');
              var k = quoteKey(key);
              if (!k) return Promise.resolve('');
              var s = stringifyValue(value);
              globalVars[String(key)] = s;
              return invokeSTscript('/setglobalvar ' + k + ' ' + s);
            },
            getVariables: function(opts) {
              if (!bridgeEnabled) return {};
              return isGlobalOpts(opts) ? copyMap(globalVars) : copyMap(localVars);
            },
            replaceVariables: function(vars, opts) {
              if (!bridgeEnabled) return Promise.resolve({});
              var useGlobal = isGlobalOpts(opts);
              if (!vars || typeof vars !== 'object') {
                return Promise.resolve(useGlobal ? copyMap(globalVars) : copyMap(localVars));
              }
              var keys = Object.keys(vars);
              var tasks = keys.map(function(k) {
                return useGlobal ? tavernHelper.setGlobalVar(k, vars[k]) : tavernHelper.setVar(k, vars[k]);
              });
              return Promise.all(tasks).then(function() {
                return useGlobal ? copyMap(globalVars) : copyMap(localVars);
              });
            },
            insertOrAssignVariables: function(vars, opts) { return tavernHelper.replaceVariables(vars, opts); },
            updateVariablesWith: function(updater, opts) {
              if (!bridgeEnabled) return Promise.resolve({});
              var snapshot = tavernHelper.getVariables(opts);
              if (typeof updater !== 'function') return Promise.resolve(snapshot);
              var draft = copyMap(snapshot);
              var returned;
              try { returned = updater(draft); } catch (_) { return Promise.resolve(snapshot); }
              var next = (returned && typeof returned === 'object') ? returned : draft;
              var changed = {};
              var keys = Object.keys(next);
              for (var i = 0; i < keys.length; i++) {
                var key = keys[i];
                var nextVal = stringifyValue(next[key]);
                if (snapshot[key] !== nextVal) {
                  changed[key] = nextVal;
                }
              }
              return tavernHelper.replaceVariables(changed, opts);
            },
            getLastMessageId: function() {
              return bridgeEnabled ? currentLatestFloor : 0;
            },
            getCurrentMessageId: function() {
              return bridgeEnabled ? currentLatestFloor : 0;
            },
            get this_message() {
              return { message_id: bridgeEnabled ? currentLatestFloor : 0 };
            },
            getChatMessages: function(range) {
              if (!bridgeEnabled) return Promise.resolve([]);
              var arg = (range == null || String(range).trim() === '') ? '' : ' ' + stringifyValue(range);
              return invokeSTscript('/getchatmessages' + arg).then(function(raw) {
                var parsed = parseJSONSafe(raw, []);
                return Array.isArray(parsed) ? parsed : [];
              });
            },
            getLorebookEntries: function(name) {
              if (!bridgeEnabled) return Promise.resolve([]);
              var arg = (name == null || String(name).trim() === '') ? '' : ' ' + stringifyValue(name);
              return invokeSTscript('/getlorebook' + arg).then(function(raw) {
                var parsed = parseJSONSafe(raw, []);
                return Array.isArray(parsed) ? parsed : [];
              });
            },
            getWorldbook: function(name) { return tavernHelper.getLorebookEntries(name); },
            upsertWorldbookEntry: function(name, content) {
              if (!bridgeEnabled) return Promise.resolve('');
              var k = quoteKey(name);
              if (!k) return Promise.resolve('');
              return invokeSTscript('/setlore ' + k + ' ' + stringifyValue(content));
            },
            getPreset: function(name) {
              if (!bridgeEnabled) return Promise.resolve(null);
              var arg = (name == null || String(name).trim() === '') ? '' : ' ' + stringifyValue(name);
              return invokeSTscript('/getpreset' + arg).then(function(raw) {
                return parseJSONSafe(raw, null);
              });
            },
            setPresetEntryEnabled: function(id, enabledFlag) {
              if (!bridgeEnabled) return Promise.resolve('');
              var k = quoteKey(id);
              if (!k) return Promise.resolve('');
              return invokeSTscript('/setpreset ' + k + ' ' + (enabledFlag ? 'on' : 'off'));
            },
            substitudeMacros: substituteLocalMacros,
            substituteParams: substituteLocalMacros,
            setInput: function(text) { return invokeSTscript('/setinput ' + stringifyValue(text)); },
            appendInput: function(text) { return invokeSTscript('/appendinput ' + stringifyValue(text)); },
            eventOn: onEvent,
            eventOff: offEvent,
            eventRemoveListener: offEvent,
            eventEmit: emitEvent
          };
          window.TavernHelper = Object.assign(window.TavernHelper || {}, tavernHelper);
          if (typeof window.getVar !== 'function') window.getVar = tavernHelper.getVar;
          if (typeof window.setVar !== 'function') window.setVar = tavernHelper.setVar;
          if (typeof window.getGlobalVar !== 'function') window.getGlobalVar = tavernHelper.getGlobalVar;
          if (typeof window.setGlobalVar !== 'function') window.setGlobalVar = tavernHelper.setGlobalVar;
          if (typeof window.getVariables !== 'function') window.getVariables = tavernHelper.getVariables;
          if (typeof window.substitudeMacros !== 'function') window.substitudeMacros = tavernHelper.substitudeMacros;
          if (typeof window.substituteParams !== 'function') window.substituteParams = tavernHelper.substituteParams;

          var stEventTypes = {
            MESSAGE_RECEIVED: 'message_received',
            MESSAGE_SENT: 'message_sent',
            CHAT_CHANGED: 'chat_changed',
            VARIABLES_UPDATED: 'variables_updated'
          };

          var virtualTextarea = null;
          var virtualSendButton = null;
          var lastSyncedInput = '';
          function ensureVirtualTavernDOM() {
            if (virtualTextarea && virtualSendButton) return;
            try {
              var protoDesc = Object.getOwnPropertyDescriptor(window.HTMLTextAreaElement && window.HTMLTextAreaElement.prototype, 'value');
              var ta = document.createElement('textarea');
              ta.id = 'send_textarea';
              ta.style.display = 'none';
              ta.setAttribute('aria-hidden', 'true');
              var syncInput = function(nextVal) {
                var text = nextVal == null ? '' : String(nextVal);
                if (text !== lastSyncedInput) {
                  lastSyncedInput = text;
                  invokeSTscript('/setinput ' + text);
                }
              };
              if (protoDesc && protoDesc.get && protoDesc.set) {
                Object.defineProperty(ta, 'value', {
                  configurable: true,
                  get: function() { return protoDesc.get.call(this); },
                  set: function(v) {
                    protoDesc.set.call(this, v == null ? '' : String(v));
                    syncInput(v);
                  }
                });
              }
              ta.addEventListener('input', function() { syncInput(ta.value); });
              ta.addEventListener('change', function() { syncInput(ta.value); });
              virtualTextarea = ta;

              var btn = document.createElement('button');
              btn.id = 'send_but';
              btn.type = 'button';
              btn.style.display = 'none';
              btn.setAttribute('aria-hidden', 'true');
              btn.addEventListener('click', function() {
                var val = (virtualTextarea && virtualTextarea.value ? String(virtualTextarea.value) : lastSyncedInput).trim();
                if (val) {
                  invokeSTscript('/send ' + val);
                } else {
                  invokeSTscript('/trigger');
                }
              });
              virtualSendButton = btn;
            } catch (_) {}
          }
          var origGetById = document.getElementById ? document.getElementById.bind(document) : null;
          if (origGetById) {
            document.getElementById = function(id) {
              var found = origGetById(id);
              if (found) return found;
              if (id === 'send_textarea') { ensureVirtualTavernDOM(); return virtualTextarea; }
              if (id === 'send_but') { ensureVirtualTavernDOM(); return virtualSendButton; }
              return null;
            };
          }
          if (typeof window.removeOwnIframe !== 'function') {
            window.removeOwnIframe = function() {};
          }

          var stExtensionSettings = Object.create(null);
          var saveSettingsNoop = function() {};
          window.saveSettingsDebounced = window.saveSettingsDebounced || saveSettingsNoop;
          window.SillyTavern = window.SillyTavern || {
            saveSettingsDebounced: saveSettingsNoop,
            getContext: function() {
              var chatSnap = bridgeEnabled ? copyMap(localVars) : {};
              var globalSnap = bridgeEnabled ? copyMap(globalVars) : {};
              return {
                extensionSettings: stExtensionSettings,
                saveSettingsDebounced: saveSettingsNoop,
                chat: [],
                chatMetadata: { variables: chatSnap },
                variables: { local: chatSnap, global: globalSnap },
                lastMessageId: bridgeEnabled ? currentLatestFloor : 0,
                eventSource: { on: onEvent, off: offEvent, removeListener: offEvent, emit: emitEvent },
                event_types: stEventTypes,
                substituteParams: substituteLocalMacros,
                executeSlashCommandsWithOptions: function(cmd) { return invokeSTscript(cmd); },
                generate: function() {
                  var val = (virtualTextarea && virtualTextarea.value ? String(virtualTextarea.value) : lastSyncedInput).trim();
                  return val ? invokeSTscript('/send ' + val) : invokeSTscript('/trigger');
                }
              };
            }
          };

          window.__yjApplyTheme = function(theme) {
            var resolved = (theme === 'dark') ? 'dark' : 'light';
            var isDarkTheme = (resolved === 'dark');
            try {
              var root = document.documentElement;
              if (root) {
                root.setAttribute('data-yj-theme', resolved);
                root.setAttribute('data-theme', resolved);
                root.classList.toggle('dark', isDarkTheme);
                root.classList.toggle('light', !isDarkTheme);
              }
              if (document.body) {
                document.body.setAttribute('data-yj-theme', resolved);
                document.body.setAttribute('data-theme', resolved);
                document.body.classList.toggle('dark', isDarkTheme);
                document.body.classList.toggle('light', !isDarkTheme);
              }
              var detail = { theme: resolved, isDark: isDarkTheme };
              window.dispatchEvent(new CustomEvent('catgod-oracle:theme', { detail: detail }));
              document.dispatchEvent(new CustomEvent('catgod-oracle:theme', { detail: detail }));
              window.dispatchEvent(new CustomEvent('yj:theme', { detail: detail }));
              document.dispatchEvent(new CustomEvent('yj:theme', { detail: detail }));
              window.postMessage({ type: 'catgod-oracle:theme', theme: resolved, isDark: isDarkTheme }, '*');
            } catch (_) {}
          };
          if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', function() {
              window.__yjApplyTheme('\(initialTheme)');
            }, { once: true });
          } else {
            window.__yjApplyTheme('\(initialTheme)');
          }
        })();
        """
    }
}

// MARK: - Live LRU WKWebView Reuse Pool & Host Container

@MainActor
final class StoryWKHostContainerView: UIView {
    weak var attachedWebView: WKWebView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(_ webView: WKWebView) {
        if attachedWebView === webView, webView.superview === self {
            if webView.frame != bounds {
                webView.frame = bounds
            }
            return
        }
        attachedWebView?.removeFromSuperview()
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.frame = bounds
        addSubview(webView)
        attachedWebView = webView
    }

    func detachCurrentWebView() {
        attachedWebView?.removeFromSuperview()
        attachedWebView = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let webView = attachedWebView, webView.frame != bounds {
            webView.frame = bounds
        }
    }
}

@MainActor
final class StoryLiveWKWebViewPool {
    static let shared = StoryLiveWKWebViewPool()

    struct Key: Hashable {
        let sessionID: UUID?
        let blockID: String
        let html: String
        let isDark: Bool
        let interactiveBridgeEnabled: Bool
    }

    final class Entry {
        let id = UUID()
        var key: Key
        let webView: WKWebView
        let proxy: StoryWeakScriptMessageProxy
        var loadedTokens: StoryHTMLStyleTokens?
        var hasLoadedContent: Bool = false
        var hasInstalledScripts: Bool = false
        var installedBridgeEnabled: Bool?
        var installedIsDark: Bool?
        var latestMeasuredHeight: CGFloat = 0
        var lastSyncedVarPayload: String = ""
        var lastUsedSeq: UInt64 = 0
        var isMounted: Bool = false

        init(key: Key, webView: WKWebView, proxy: StoryWeakScriptMessageProxy) {
            self.key = key
            self.webView = webView
            self.proxy = proxy
        }
    }

    private static let maxPooledEntries = 8
    private static let sharedProcessPool = WKProcessPool()

    private var entries: [Entry] = []
    private var prewarmed: (webView: WKWebView, proxy: StoryWeakScriptMessageProxy)?
    private var accessCounter: UInt64 = 0

    private init() {}

    /// Asynchronously prewarms one idle WKWebView sharing `sharedProcessPool`
    /// so the first frontend HTML card skips WebKit XPC cold-start latency.
    func prewarmIfNeeded() {
        guard prewarmed == nil, entries.isEmpty else { return }
        prewarmed = makeRawWebView()
    }

    func checkout(
        sessionID: UUID?,
        blockID: String,
        html: String,
        tokens: StoryHTMLStyleTokens,
        interactiveBridgeEnabled: Bool
    ) -> Entry {
        let key = Key(
            sessionID: sessionID,
            blockID: blockID,
            html: html,
            isDark: tokens.isDark,
            interactiveBridgeEnabled: interactiveBridgeEnabled
        )
        accessCounter &+= 1

        // 1. Reuse an unmounted live entry with exact same content/theme/bridge key (O(1) DOM hit)
        if let existing = entries.first(where: { !$0.isMounted && $0.key == key }) {
            existing.isMounted = true
            existing.lastUsedSeq = accessCounter
            return existing
        }

        // 2. Otherwise consume prewarmed idle WKWebView if available
        let pair: (webView: WKWebView, proxy: StoryWeakScriptMessageProxy)
        if let warm = prewarmed {
            prewarmed = nil
            pair = warm
        } else {
            pair = makeRawWebView()
        }

        let entry = Entry(key: key, webView: pair.webView, proxy: pair.proxy)
        entry.isMounted = true
        entry.lastUsedSeq = accessCounter
        entries.append(entry)
        evictIfNeeded()
        return entry
    }

    func release(_ entry: Entry) {
        entry.isMounted = false
        entry.proxy.coordinator = nil
        entry.webView.navigationDelegate = nil
        entry.webView.uiDelegate = nil
        entry.webView.removeFromSuperview()
        accessCounter &+= 1
        entry.lastUsedSeq = accessCounter
        evictIfNeeded()
    }

    func clear() {
        for entry in entries {
            teardownRaw(webView: entry.webView, proxy: entry.proxy)
        }
        entries.removeAll(keepingCapacity: false)
        if let warm = prewarmed {
            teardownRaw(webView: warm.webView, proxy: warm.proxy)
            prewarmed = nil
        }
    }

    private func evictIfNeeded() {
        while entries.count > Self.maxPooledEntries {
            guard let victimIndex = entries.indices
                .filter({ !entries[$0].isMounted })
                .min(by: { entries[$0].lastUsedSeq < entries[$1].lastUsedSeq }) else {
                break
            }
            let victim = entries.remove(at: victimIndex)
            teardownRaw(webView: victim.webView, proxy: victim.proxy)
        }
    }

    private func makeRawWebView() -> (webView: WKWebView, proxy: StoryWeakScriptMessageProxy) {
        let config = WKWebViewConfiguration()
        config.processPool = Self.sharedProcessPool
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.allowsInlineMediaPlayback = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let proxy = StoryWeakScriptMessageProxy(coordinator: nil)
        config.userContentController.add(proxy, name: StorySandboxedWKWebView.heightMessageName)
        config.userContentController.add(proxy, name: StorySandboxedWKWebView.stscriptMessageName)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.bounces = false
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.panGestureRecognizer.isEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.showsHorizontalScrollIndicator = false
        return (webView, proxy)
    }

    private func teardownRaw(webView: WKWebView, proxy: StoryWeakScriptMessageProxy) {
        proxy.coordinator = nil
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: StorySandboxedWKWebView.heightMessageName)
        controller.removeScriptMessageHandler(forName: StorySandboxedWKWebView.stscriptMessageName)
        controller.removeAllUserScripts()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
    }
}

// MARK: - Sandboxed WKWebView Representable

@MainActor
final class StoryWeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var coordinator: StorySandboxedWKWebView.Coordinator?

    init(coordinator: StorySandboxedWKWebView.Coordinator?) {
        self.coordinator = coordinator
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        coordinator?.handleScriptMessage(message)
    }
}

@MainActor
struct StorySandboxedWKWebView: UIViewRepresentable {
    let sessionID: UUID?
    let blockID: String
    let html: String
    let tokens: StoryHTMLStyleTokens
    let interactiveBridgeEnabled: Bool
    let branchVariables: [String: String]
    let globalVariables: [String: String]
    let latestFloor: Int
    let minHeight: CGFloat
    let maxHeight: CGFloat
    let onHeightChange: @MainActor (CGFloat) -> Void
    let onBridgeCommand: @MainActor (StorySTscriptBridgeRequest) async -> String

    nonisolated static let heightMessageName = "yjHeight"
    nonisolated static let stscriptMessageName = "yjSTscript"

    func makeCoordinator() -> Coordinator {
        Coordinator(
            interactiveBridgeEnabled: interactiveBridgeEnabled,
            minHeight: minHeight,
            maxHeight: maxHeight,
            onHeightChange: onHeightChange,
            onBridgeCommand: onBridgeCommand
        )
    }

    func makeUIView(context: Context) -> StoryWKHostContainerView {
        let host = StoryWKHostContainerView(frame: .zero)
        context.coordinator.attachOrReload(
            in: host,
            sessionID: sessionID,
            blockID: blockID,
            html: html,
            tokens: tokens,
            interactiveBridgeEnabled: interactiveBridgeEnabled,
            branchVariables: branchVariables,
            globalVariables: globalVariables,
            latestFloor: latestFloor
        )
        return host
    }

    func updateUIView(_ uiView: StoryWKHostContainerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.interactiveBridgeEnabled = interactiveBridgeEnabled
        coordinator.minHeight = minHeight
        coordinator.maxHeight = maxHeight
        coordinator.onHeightChange = onHeightChange
        coordinator.onBridgeCommand = onBridgeCommand
        coordinator.attachOrReload(
            in: uiView,
            sessionID: sessionID,
            blockID: blockID,
            html: html,
            tokens: tokens,
            interactiveBridgeEnabled: interactiveBridgeEnabled,
            branchVariables: branchVariables,
            globalVariables: globalVariables,
            latestFloor: latestFloor
        )
    }

    static func dismantleUIView(_ uiView: StoryWKHostContainerView, coordinator: Coordinator) {
        coordinator.detachToPool(from: uiView)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var webView: WKWebView?
        private var currentEntry: StoryLiveWKWebViewPool.Entry?
        var interactiveBridgeEnabled: Bool
        var minHeight: CGFloat
        var maxHeight: CGFloat
        var onHeightChange: @MainActor (CGFloat) -> Void
        var onBridgeCommand: @MainActor (StorySTscriptBridgeRequest) async -> String

        private var activeTasks: [UUID: Task<Void, Never>] = [:]
        private var isDetached = false
        private var latestChatVariables: [String: String] = [:]
        private var latestGlobalVariables: [String: String] = [:]
        private var latestFloorCount: Int = 0

        init(
            interactiveBridgeEnabled: Bool,
            minHeight: CGFloat,
            maxHeight: CGFloat,
            onHeightChange: @escaping @MainActor (CGFloat) -> Void,
            onBridgeCommand: @escaping @MainActor (StorySTscriptBridgeRequest) async -> String
        ) {
            self.interactiveBridgeEnabled = interactiveBridgeEnabled
            self.minHeight = minHeight
            self.maxHeight = maxHeight
            self.onHeightChange = onHeightChange
            self.onBridgeCommand = onBridgeCommand
        }

        func attachOrReload(
            in host: StoryWKHostContainerView,
            sessionID: UUID?,
            blockID: String,
            html: String,
            tokens: StoryHTMLStyleTokens,
            interactiveBridgeEnabled: Bool,
            branchVariables: [String: String],
            globalVariables: [String: String],
            latestFloor: Int
        ) {
            isDetached = false
            latestChatVariables = interactiveBridgeEnabled ? branchVariables : [:]
            latestGlobalVariables = interactiveBridgeEnabled ? globalVariables : [:]
            latestFloorCount = interactiveBridgeEnabled ? max(0, latestFloor) : 0

            let desiredKey = StoryLiveWKWebViewPool.Key(
                sessionID: sessionID,
                blockID: blockID,
                html: html,
                isDark: tokens.isDark,
                interactiveBridgeEnabled: interactiveBridgeEnabled
            )

            let entry: StoryLiveWKWebViewPool.Entry
            if let existing = currentEntry, existing.key == desiredKey {
                entry = existing
            } else {
                if let previous = currentEntry {
                    StoryLiveWKWebViewPool.shared.release(previous)
                    currentEntry = nil
                }
                entry = StoryLiveWKWebViewPool.shared.checkout(
                    sessionID: sessionID,
                    blockID: blockID,
                    html: html,
                    tokens: tokens,
                    interactiveBridgeEnabled: interactiveBridgeEnabled
                )
                currentEntry = entry
            }

            let targetWebView = entry.webView
            self.webView = targetWebView
            entry.proxy.coordinator = self
            targetWebView.navigationDelegate = self
            targetWebView.uiDelegate = self
            host.attach(targetWebView)

            if entry.hasLoadedContent && entry.loadedTokens == tokens {
                syncScrollCapability(in: targetWebView, measuredHeight: entry.latestMeasuredHeight)
                if interactiveBridgeEnabled {
                    syncVariablesIfNeeded(in: targetWebView, entry: entry)
                }
                if entry.latestMeasuredHeight > 0 {
                    onHeightChange(entry.latestMeasuredHeight)
                }
                return
            }

            let needsScriptReload = !entry.hasInstalledScripts
                || entry.installedBridgeEnabled != interactiveBridgeEnabled
                || entry.installedIsDark != tokens.isDark
            entry.loadedTokens = tokens
            entry.hasLoadedContent = true
            entry.latestMeasuredHeight = 0
            entry.lastSyncedVarPayload = ""

            if needsScriptReload {
                let controller = targetWebView.configuration.userContentController
                controller.removeAllUserScripts()
                controller.addUserScript(
                    WKUserScript(
                        source: StoryHTMLDocumentBuilder.stscriptBridgeUserScript(
                            enabled: interactiveBridgeEnabled,
                            isDark: tokens.isDark,
                            initialChatVars: latestChatVariables,
                            initialGlobalVars: latestGlobalVariables,
                            latestFloor: latestFloorCount
                        ),
                        injectionTime: .atDocumentStart,
                        forMainFrameOnly: true
                    )
                )
                controller.addUserScript(
                    WKUserScript(
                        source: StoryHTMLDocumentBuilder.heightObserverUserScript,
                        injectionTime: .atDocumentEnd,
                        forMainFrameOnly: true
                    )
                )
                entry.hasInstalledScripts = true
                entry.installedBridgeEnabled = interactiveBridgeEnabled
                entry.installedIsDark = tokens.isDark
            }

            let wrapped = StoryHTMLDocumentBuilder.wrap(html: html, tokens: tokens)
            targetWebView.loadHTMLString(wrapped, baseURL: nil)
            syncScrollCapability(in: targetWebView, measuredHeight: 0)
        }

        private func syncVariablesIfNeeded(in webView: WKWebView, entry: StoryLiveWKWebViewPool.Entry) {
            guard interactiveBridgeEnabled, !isDetached else { return }
            let chatJSON = StoryHTMLDocumentBuilder.safeJSONObjectLiteral(latestChatVariables)
            let globalJSON = StoryHTMLDocumentBuilder.safeJSONObjectLiteral(latestGlobalVariables)
            let payload = "\(chatJSON)|\(globalJSON)|\(latestFloorCount)"
            guard entry.lastSyncedVarPayload != payload else { return }
            entry.lastSyncedVarPayload = payload
            let script = "window.__yjSyncVariables && window.__yjSyncVariables(\(chatJSON), \(globalJSON), \(latestFloorCount));"
            webView.evaluateJavaScript(script, completionHandler: nil)
        }

        func syncScrollCapability(in webView: WKWebView, measuredHeight: CGFloat) {
            let needsInternalScroll = measuredHeight > maxHeight + 1
            if webView.scrollView.isScrollEnabled != needsInternalScroll {
                webView.scrollView.isScrollEnabled = needsInternalScroll
            }
            if webView.scrollView.bounces != needsInternalScroll {
                webView.scrollView.bounces = needsInternalScroll
            }
            if webView.scrollView.panGestureRecognizer.isEnabled != needsInternalScroll {
                webView.scrollView.panGestureRecognizer.isEnabled = needsInternalScroll
            }
        }

        func detachToPool(from host: StoryWKHostContainerView) {
            isDetached = true
            for task in activeTasks.values {
                task.cancel()
            }
            activeTasks.removeAll()
            host.detachCurrentWebView()
            if let entry = currentEntry {
                StoryLiveWKWebViewPool.shared.release(entry)
                currentEntry = nil
            }
            self.webView = nil
        }

        func handleScriptMessage(_ message: WKScriptMessage) {
            guard !isDetached else { return }

            if message.name == StorySandboxedWKWebView.heightMessageName {
                let measured: CGFloat?
                if let number = message.body as? NSNumber {
                    measured = CGFloat(number.doubleValue)
                } else if let doubleVal = message.body as? Double {
                    measured = CGFloat(doubleVal)
                } else {
                    measured = nil
                }
                guard let height = measured, height.isFinite, height > 0 else { return }
                let clamped = max(minHeight, height)
                let previousHeight = currentEntry?.latestMeasuredHeight ?? 0
                guard abs(clamped - previousHeight) >= 1.0 else { return }
                currentEntry?.latestMeasuredHeight = clamped
                if let webView {
                    syncScrollCapability(in: webView, measuredHeight: clamped)
                }
                onHeightChange(clamped)
                return
            }

            if message.name == StorySandboxedWKWebView.stscriptMessageName {
                guard let dict = message.body as? [String: Any] else { return }
                if let relayEvent = dict["relayEvent"] as? String, !relayEvent.isEmpty,
                   let sessionID = currentEntry?.key.sessionID {
                    var payloadJSON: String?
                    if let payload = dict["payload"],
                       !(payload is NSNull),
                       JSONSerialization.isValidJSONObject(payload),
                       let data = try? JSONSerialization.data(withJSONObject: payload),
                       let str = String(data: data, encoding: .utf8) {
                        payloadJSON = str
                    } else if let strPayload = dict["payload"] as? String,
                              let data = try? JSONSerialization.data(withJSONObject: [strPayload]),
                              let arr = String(data: data, encoding: .utf8) {
                        payloadJSON = "(\(arr))[0]"
                    }
                    StoryPersistentWebHostPool.shared.broadcastHostEvent(
                        sessionID: sessionID,
                        eventName: relayEvent,
                        payloadJSON: payloadJSON
                    )
                    return
                }
                guard let reqIDNumber = dict["id"] as? NSNumber,
                      let rawCommand = dict["command"] as? String else {
                    return
                }
                let reqID = reqIDNumber.intValue
                let userTriggered = (dict["userTriggered"] as? Bool) ?? false

                let commands = interactiveBridgeEnabled ? StorySTscriptCommandParser.splitCommands(rawCommand) : []
                guard interactiveBridgeEnabled, !commands.isEmpty else {
                    resolveSTscript(id: reqID, value: "")
                    return
                }

                let taskID = UUID()
                let handler = onBridgeCommand
                let task = Task { @MainActor [weak self] in
                    defer { self?.activeTasks.removeValue(forKey: taskID) }
                    var finalResponse = ""
                    for parsed in commands {
                        let request = StorySTscriptBridgeRequest(
                            command: parsed,
                            rawCommand: rawCommand,
                            userTriggered: userTriggered
                        )
                        finalResponse = await handler(request)
                        guard !Task.isCancelled else { return }
                    }
                    guard let self, !self.isDetached, !Task.isCancelled else { return }
                    self.resolveSTscript(id: reqID, value: finalResponse)
                }
                activeTasks[taskID] = task
            }
        }

        private func resolveSTscript(id: Int, value: String) {
            guard !isDetached, let webView else { return }
            let encoded = Self.jsStringLiteral(value)
            let script = "window.__yjResolveSTscript && window.__yjResolveSTscript(\(id), \(encoded), null);"
            webView.evaluateJavaScript(script, completionHandler: nil)
        }

        private static func jsStringLiteral(_ value: String) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: [value]),
                  let arrayString = String(data: data, encoding: .utf8) else {
                return "\"\""
            }
            let safe = arrayString
                .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
                .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
            return "(\(safe))[0]"
        }

        // MARK: - WKNavigationDelegate (Local Sandbox Only)

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard navigationAction.targetFrame?.isMainFrame == true,
                  navigationAction.navigationType == .other,
                  let url = navigationAction.request.url,
                  url.scheme?.lowercased() == "about" else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !isDetached else { return }
            let theme = (currentEntry?.loadedTokens?.isDark == true) ? "dark" : "light"
            webView.evaluateJavaScript(
                "window.__yjApplyTheme && window.__yjApplyTheme('\(theme)'); window.__yjMeasureHeight && window.__yjMeasureHeight();",
                completionHandler: nil
            )
            if interactiveBridgeEnabled, let entry = currentEntry {
                entry.lastSyncedVarPayload = ""
                syncVariablesIfNeeded(in: webView, entry: entry)
            }
        }

        // MARK: - WKUIDelegate (Block Popups & Hanging Dialogs)

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            nil
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable () -> Void
        ) {
            completionHandler()
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
        ) {
            completionHandler(false)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable (String?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}

// MARK: - Public Inline Frontend Block Card

/// Sandboxed inline HTML renderer card for XiaoBaiX frontend blocks & immersive templates.
@MainActor
private enum StoryHTMLHeightCache {
    private struct Key: Hashable {
        let html: String
        let widthBucket: Int
    }

    private static let maxEntries = 256
    private static var heights: [Key: CGFloat] = [:]
    private static var order: [Key] = []

    static var currentWidthBucket: Int {
        Int((UIScreen.main.bounds.width / 16).rounded())
    }

    static func height(for html: String, widthBucket: Int = currentWidthBucket) -> CGFloat? {
        heights[Key(html: html, widthBucket: widthBucket)]
    }

    static func store(_ height: CGFloat, for html: String, widthBucket: Int = currentWidthBucket) {
        let key = Key(html: html, widthBucket: widthBucket)
        if heights[key] == nil {
            if order.count >= maxEntries, let oldest = order.first {
                order.removeFirst()
                heights.removeValue(forKey: oldest)
            }
            order.append(key)
        }
        heights[key] = height
    }
}

/// Styled in the restrained 「浑仪书阁」 visual system with a one-tap 「渲染 / 源码」 toggle.
@MainActor
struct StoryHTMLBlockWebView: View {
    let html: String
    let style: StoryResolvedStyle
    let interactiveBridgeEnabled: Bool
    let branchVariables: [String: String]
    let globalVariables: [String: String]
    let latestFloor: Int
    let badgeTitle: String
    let badgeIcon: String
    let minHeight: CGFloat
    let maxHeight: CGFloat
    let accessibilityID: String?
    let onBridgeCommand: @MainActor (StorySTscriptBridgeRequest) async -> String

    @State private var showSource = false
    @State private var measuredHeight: CGFloat
    @State private var hasMeasured: Bool
    @State private var didCopySource = false
    @State private var copyResetTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.storyCurrentSessionID) private var storySessionID

    init(
        html: String,
        style: StoryResolvedStyle,
        interactiveBridgeEnabled: Bool,
        branchVariables: [String: String] = [:],
        globalVariables: [String: String] = [:],
        latestFloor: Int = 0,
        badgeTitle: String = "前端视图",
        badgeIcon: String = "rectangle.3.group",
        minHeight: CGFloat = 80,
        maxHeight: CGFloat = 2400,
        accessibilityID: String? = nil,
        onBridgeCommand: @escaping @MainActor (StorySTscriptBridgeRequest) async -> String
    ) {
        self.html = html
        self.style = style
        self.interactiveBridgeEnabled = interactiveBridgeEnabled
        self.branchVariables = branchVariables
        self.globalVariables = globalVariables
        self.latestFloor = latestFloor
        self.badgeTitle = badgeTitle
        self.badgeIcon = badgeIcon
        self.minHeight = minHeight
        self.maxHeight = maxHeight
        self.accessibilityID = accessibilityID
        self.onBridgeCommand = onBridgeCommand
        let cached = StoryHTMLHeightCache.height(for: html)
        _measuredHeight = State(initialValue: cached ?? 112)
        _hasMeasured = State(initialValue: cached != nil)
    }

    private var cardCornerRadius: CGFloat { 16 }

    private var effectiveWebHeight: CGFloat {
        max(minHeight, min(measuredHeight, maxHeight))
    }

    private var requiresInternalScroll: Bool {
        measuredHeight > maxHeight + 1
    }

    var body: some View {
        let tokens = StoryHTMLStyleTokens.cached(for: style)
        VStack(alignment: .leading, spacing: 0) {
            headerBar

            Rectangle()
                .fill(style.edge.opacity(0.45))
                .frame(height: 0.5)
                .accessibilityHidden(true)

            if showSource {
                sourceView
            } else {
                renderedWebSection(tokens: tokens)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.surface, in: RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
        .onChange(of: html) { newHTML in
            if let cached = StoryHTMLHeightCache.height(for: newHTML) {
                measuredHeight = cached
                hasMeasured = true
            } else {
                measuredHeight = 112
                hasMeasured = false
            }
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
        .accessibilityIdentifier(accessibilityID ?? "story.htmlBlock.card")
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: badgeIcon)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(style.secondary)
                    .accessibilityHidden(true)
                Text(badgeTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(style.secondary)
                    .lineLimit(1)
                if interactiveBridgeEnabled {
                    Circle()
                        .fill(style.accent.opacity(0.75))
                        .frame(width: 4, height: 4)
                        .accessibilityHidden(true)
                    Text("可交互")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(style.secondary.opacity(0.84))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if showSource {
                Button {
                    copySourceToPasteboard()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: didCopySource ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .semibold))
                        Text(didCopySource ? "已复制" : "复制")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(didCopySource ? style.accent : style.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("复制 HTML 源码")
                .accessibilityIdentifier("story.htmlBlock.copySource")
            }

            modeToggleControl
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
    }

    private var modeToggleControl: some View {
        HStack(spacing: 2) {
            modeOptionButton(title: "渲染", selected: !showSource) {
                setShowSource(false)
            }
            .accessibilityIdentifier("story.htmlBlock.mode.render")

            modeOptionButton(title: "源码", selected: showSource) {
                setShowSource(true)
            }
            .accessibilityIdentifier("story.htmlBlock.mode.source")
        }
        .padding(2)
    }

    private func modeOptionButton(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? style.accent : style.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .frame(minWidth: 44, minHeight: 44)
                .background(selected ? style.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func renderedWebSection(tokens: StoryHTMLStyleTokens) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                StorySandboxedWKWebView(
                    sessionID: storySessionID,
                    blockID: accessibilityID ?? "story.htmlBlock.card",
                    html: html,
                    tokens: tokens,
                    interactiveBridgeEnabled: interactiveBridgeEnabled,
                    branchVariables: interactiveBridgeEnabled ? branchVariables : [:],
                    globalVariables: interactiveBridgeEnabled ? globalVariables : [:],
                    latestFloor: interactiveBridgeEnabled ? latestFloor : 0,
                    minHeight: minHeight,
                    maxHeight: maxHeight,
                    onHeightChange: { newHeight in
                        if hasMeasured && abs(measuredHeight - newHeight) < 2 {
                            return
                        }
                        measuredHeight = newHeight
                        hasMeasured = true
                        StoryHTMLHeightCache.store(newHeight, for: html)
                    },
                    onBridgeCommand: onBridgeCommand
                )
                .frame(maxWidth: .infinity)
                .frame(height: effectiveWebHeight)

                if !hasMeasured {
                    HStack(spacing: 6) {
                        ProgressView()
                            .tint(style.accent)
                            .scaleEffect(0.75)
                        Text("正在排版前端视图…")
                            .font(.caption2)
                            .foregroundStyle(style.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .allowsHitTesting(false)
                }
            }

            if requiresInternalScroll {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.and.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .accessibilityHidden(true)
                    Text("内容较长，可在卡片内上下滑动")
                        .font(.caption2)
                }
                .foregroundStyle(style.secondary.opacity(0.78))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 5)
                .background(style.subtleSurface.opacity(style.isDark ? 0.45 : 0.55))
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(style.edge.opacity(0.4))
                        .frame(height: 0.5)
                }
            }
        }
    }

    private var sourceView: some View {
        ScrollView {
            Text(html)
                .font(.system(.caption2, design: .monospaced))
                .lineSpacing(3.5)
                .foregroundStyle(style.foreground.opacity(0.92))
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .frame(minHeight: minHeight, maxHeight: min(maxHeight, 360))
        .background(style.subtleSurface.opacity(style.isDark ? 0.36 : 0.48))
        .accessibilityIdentifier("story.htmlBlock.sourceText")
    }

    private func setShowSource(_ value: Bool) {
        guard showSource != value else { return }
        StoryHaptics.selection()
        if reduceMotion {
            showSource = value
        } else {
            withAnimation(.easeOut(duration: 0.16)) {
                showSource = value
            }
        }
    }

    private func copySourceToPasteboard() {
        UIPasteboard.general.string = html
        StoryHaptics.selection()
        didCopySource = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            didCopySource = false
        }
    }
}

// MARK: - Turn Narration Subview (Keeps Type Checking Fast)

@MainActor
struct StoryTurnNarrationContentView: View {
    let renderedNarration: String
    let turnSequence: Int
    let latestFloor: Int
    let style: StoryResolvedStyle
    let blockRenderEnabled: Bool
    let floorLimit: Int
    let interactiveBridgeEnabled: Bool
    let immersiveTemplateEnabled: Bool
    let immersiveTemplateHTML: String
    let immersiveTemplatePattern: String
    let branchVariables: [String: String]
    var precomputedSegments: [StoryProseSegment]? = nil
    var precomputedHasStructuredSegment: Bool? = nil
    let onBridgeCommand: @MainActor (StorySTscriptBridgeRequest) async -> String

    var body: some View {
        let canRenderFloor = StoryFrontendBlockParser.shouldRender(
            floor: turnSequence,
            latestFloor: latestFloor,
            recentFloors: floorLimit
        )
        let trimmedTemplate = immersiveTemplateHTML.trimmingCharacters(in: .whitespacesAndNewlines)

        if immersiveTemplateEnabled && !trimmedTemplate.isEmpty && canRenderFloor {
            immersiveTemplateBlock(template: trimmedTemplate)
        } else {
            segmentedContentBlock(renderHTMLPanels: blockRenderEnabled && canRenderFloor)
        }
    }

    private func immersiveTemplateBlock(template: String) -> some View {
        let patterns = StoryBranchVariableAccessor.parseTemplatePatterns(immersiveTemplatePattern)
        let extracted = StoryImmersiveTemplateRenderer.extract(renderedNarration, patterns: patterns)
        var variables = branchVariables
        variables.merge(extracted) { _, extractedValue in extractedValue }
        let html = StoryImmersiveTemplateRenderer.render(template, variables: variables)
        return StoryHTMLBlockWebView(
            html: html,
            style: style,
            interactiveBridgeEnabled: interactiveBridgeEnabled,
            branchVariables: interactiveBridgeEnabled ? branchVariables : [:],
            globalVariables: interactiveBridgeEnabled ? StoryGlobalVariablesStore.load() : [:],
            latestFloor: interactiveBridgeEnabled ? latestFloor : 0,
            badgeTitle: "沉浸模板",
            badgeIcon: "sparkles.rectangle.stack",
            accessibilityID: "story.turn.template.\(turnSequence)",
            onBridgeCommand: onBridgeCommand
        )
    }

    private static let blankStripRegexes: [NSRegularExpression] = [
        #"<!--.*?-->"#,
        #"<script\b[^>]*>.*?</script>"#,
        #"<style\b[^>]*>.*?</style>"#,
        #"<template\b[^>]*>.*?</template>"#
    ].compactMap { try? NSRegularExpression(pattern: "(?is)\($0)") }

    private static let blankTagStripRegex: NSRegularExpression? = try? NSRegularExpression(pattern: #"(?is)<[^>]+>"#)

    static func isBlankHTMLFragment(_ html: String) -> Bool {
        var stripped = html
        for regex in blankStripRegexes {
            let range = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
            stripped = regex.stringByReplacingMatches(in: stripped, options: [], range: range, withTemplate: "")
        }
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        // If every remaining element is explicitly hidden and no visible text exists outside tags, treat as blank.
        let lowered = trimmed.lowercased()
        let hasMediaOrInteractive = lowered.contains("<img") || lowered.contains("<svg")
            || lowered.contains("<canvas") || lowered.contains("<button")
            || lowered.contains("<input") || lowered.contains("<table")
        if hasMediaOrInteractive {
            return false
        }
        if let tagRegex = blankTagStripRegex {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            let visibleText = tagRegex.stringByReplacingMatches(in: trimmed, options: [], range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if visibleText.isEmpty {
                return true
            }
        }
        if lowered.contains("display:none") || lowered.contains("display: none") || lowered.contains(" hidden") {
            let withoutHiddenTags = trimmed.replacingOccurrences(
                of: #"(?is)<([a-z0-9-]+)\b[^>]*(?:\bhidden\b|display\s*:\s*none)[^>]*>.*?</\1>"#,
                with: "",
                options: .regularExpression
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if withoutHiddenTags.isEmpty {
                return true
            }
        }
        return false
    }

    @ViewBuilder
    private func segmentedContentBlock(renderHTMLPanels: Bool) -> some View {
        let segments = precomputedSegments ?? StoryFrontendBlockParser.split(renderedNarration)
        // Never fall back to the whole source: the cached list may have removed a script-only panel.
        if segments.count == 1, case .prose(let text) = segments[0] {
            StoryFormattedProseView(text: text, style: style)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(segments.enumerated()), id: \.offset) { idx, segment in
                    segmentView(segment, index: idx, renderHTMLPanels: renderHTMLPanels)
                }
            }
        }
    }

    private static func extractInlineImagePrompts(fromHTML html: String) -> (cleanedHTML: String, prompts: [String]) {
        let lower = html.lowercased()
        guard lower.contains("[img:") || lower.contains("【img:") || lower.contains("[img：") || lower.contains("【img：") else {
            return (html, [])
        }
        let parts = StoryImageTagParser.split(html)
        var textChunks: [String] = []
        var prompts: [String] = []
        for part in parts {
            switch part {
            case .text(let chunk):
                textChunks.append(chunk)
            case .imagePrompt(let prompt):
                let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    prompts.append(trimmed)
                }
            }
        }
        guard !prompts.isEmpty else {
            return (html, [])
        }
        return (textChunks.joined(), prompts)
    }

    private func htmlPanel(_ html: String, index: Int) -> some View {
        StoryHTMLBlockWebView(html: html, style: style, interactiveBridgeEnabled: interactiveBridgeEnabled,
                              branchVariables: interactiveBridgeEnabled ? branchVariables : [:],
                              globalVariables: interactiveBridgeEnabled ? StoryGlobalVariablesStore.load() : [:],
                              latestFloor: interactiveBridgeEnabled ? turnSequence : 0, badgeTitle: "前端视图",
                              badgeIcon: "rectangle.3.group", accessibilityID: "story.turn.html.\(turnSequence).\(index)",
                              onBridgeCommand: onBridgeCommand)
    }

    @ViewBuilder
    private func segmentView(_ segment: StoryProseSegment, index: Int, renderHTMLPanels: Bool) -> some View {
        switch segment {
        case .prose(let proseText):
            let trimmed = proseText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                StoryFormattedProseView(text: trimmed, style: style)
            }
        case .html(let htmlFragment):
            let extracted = Self.extractInlineImagePrompts(fromHTML: htmlFragment)
            if !Self.isBlankHTMLFragment(extracted.cleanedHTML) {
                if renderHTMLPanels {
                    htmlPanel(extracted.cleanedHTML, index: index)
                } else {
                    StoryCollapsedHistoricalHTMLCard(source: htmlFragment, style: style, floorLimit: floorLimit,
                                                     renderingEnabled: blockRenderEnabled) {
                        htmlPanel(extracted.cleanedHTML, index: index)
                    }
                    .id("\(turnSequence):\(index)")
                }
            }
            ForEach(Array(extracted.prompts.enumerated()), id: \.offset) { _, prompt in
                StoryInlineImageCard(prompt: prompt, style: style)
            }
        case .details(let summary, let body):
            StoryDetailsDisclosureCard(
                summary: summary,
                bodyText: body,
                style: style,
                accessibilityID: "story.turn.details.\(turnSequence).\(index)"
            )
        case .comment(let commentText):
            let trimmed = commentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                StoryCommentCalloutCard(
                    text: trimmed,
                    style: style,
                    accessibilityID: "story.turn.comment.\(turnSequence).\(index)"
                )
            }
        }
    }
}

@MainActor private struct StoryCollapsedHistoricalHTMLCard<Panel: View>: View {
    let source: String, style: StoryResolvedStyle, floorLimit: Int, renderingEnabled: Bool
    @ViewBuilder let panel: () -> Panel
    private enum Mode { case folded, panel, source }
    @State private var mode: Mode = .folded

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(renderingEnabled ? "历史前端面板已收起（保留最近 \(floorLimit) 幕自动渲染）" : "前端渲染已关闭")
                .font(.footnote).foregroundStyle(style.secondary)
            HStack {
                if renderingEnabled {
                    Button(mode == .panel ? "收起交互视图" : "展开交互视图") { mode = mode == .panel ? .folded : .panel }
                }
                Button(mode == .source ? "收起源码" : "查看源码") { mode = mode == .source ? .folded : .source }
            }
            .buttonStyle(.bordered).font(.caption)
            if mode == .panel && renderingEnabled { panel() }
            if mode == .source {
                ScrollView { Text(verbatim: source).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                    .frame(maxHeight: 260)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(style.subtleSurface, in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Native <details>/<summary> Disclosure Card & <comment> Callout Card

@MainActor
struct StoryDetailsDisclosureCard: View {
    let summary: String
    let bodyText: String
    let style: StoryResolvedStyle
    var accessibilityID: String = "story.details"

    @State private var isExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var titleText: String {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "展开详情" : trimmed
    }

    private var trimmedBody: String {
        bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                StoryHaptics.selection()
                let next = !isExpanded
                if reduceMotion {
                    isExpanded = next
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        isExpanded = next
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(style.accent)
                        .frame(width: 14)
                        .accessibilityHidden(true)

                    Text(titleText)
                        .font(.system(size: max(13, CGFloat(style.readingTypography.validated.fontSize) - 2), weight: .semibold))
                        .foregroundStyle(style.foreground)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 6)

                    Text(isExpanded ? "收起" : "展开")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(style.accent.opacity(0.9))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "收起\(titleText)" : "展开\(titleText)")
            .accessibilityIdentifier("\(accessibilityID).toggle")

            if isExpanded && !trimmedBody.isEmpty {
                Rectangle()
                    .fill(style.edge.opacity(0.45))
                    .frame(height: 0.5)
                    .accessibilityHidden(true)

                StoryFormattedProseView(text: trimmedBody, style: style)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .transition(.opacity)
            }
        }
        .background(
            style.subtleSurface.opacity(style.isDark ? 0.52 : 0.68),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(style.edge.opacity(0.6), lineWidth: 0.7)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier(accessibilityID)
    }
}

@MainActor
struct StoryCommentCalloutCard: View {
    let text: String
    let style: StoryResolvedStyle
    var accessibilityID: String = "story.comment"

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(style.sealAccent.opacity(0.82))
                .frame(width: 2.5)
                .padding(.vertical, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(style.sealAccent)
                        .accessibilityHidden(true)
                    Text("旁注")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(style.sealAccent)
                }

                StoryFormattedProseView(text: text, style: style)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            style.subtleSurface.opacity(style.isDark ? 0.44 : 0.58),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(style.edge.opacity(0.5), lineWidth: 0.65)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier(accessibilityID)
    }
}

// MARK: - Chain-of-Thought (CoT) Collapsible Disclosure Card

@MainActor
struct StoryThinkingChainCard: View {
    let thinking: String
    var isStreaming: Bool = false
    let defaultExpanded: Bool
    let style: StoryResolvedStyle
    var toggleAccessibilityID: String = "story.thinking.toggle"

    @State private var localExpandedOverride: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isExpanded: Bool {
        localExpandedOverride ?? defaultExpanded
    }

    private var trimmedThinking: String {
        thinking.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var headerTitle: String {
        if isStreaming {
            return trimmedThinking.isEmpty ? "深度思考中…" : "深度思考中 · \(trimmedThinking.count) 字"
        }
        return "思考过程 · \(trimmedThinking.count) 字"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                StoryHaptics.selection()
                let next = !isExpanded
                if reduceMotion {
                    localExpandedOverride = next
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        localExpandedOverride = next
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    if isStreaming {
                        ProgressView()
                            .tint(style.secondary)
                            .scaleEffect(0.68)
                            .frame(width: 14, height: 14)
                    } else {
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(style.secondary)
                            .accessibilityHidden(true)
                    }

                    Text(headerTitle)
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(style.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    HStack(spacing: 3) {
                        Text(isExpanded ? "收起" : "查看")
                            .font(.caption2.weight(.medium))
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(style.accent.opacity(0.9))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "收起模型思考过程" : "展开查看模型思考过程")
            .accessibilityIdentifier(toggleAccessibilityID)

            if isExpanded {
                Rectangle()
                    .fill(style.edge.opacity(0.42))
                    .frame(height: 0.5)
                    .accessibilityHidden(true)

                thinkingBodyView
                    .transition(.opacity)
            }
        }
        .background(
            style.subtleSurface.opacity(style.isDark ? 0.48 : 0.62),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(style.edge.opacity(0.55), lineWidth: 0.65)
                .allowsHitTesting(false)
        }
        .onChange(of: defaultExpanded) { _ in
            localExpandedOverride = nil
        }
        .accessibilityIdentifier("\(toggleAccessibilityID).card")
    }

    @ViewBuilder
    private var thinkingBodyView: some View {
        let displayText = trimmedThinking.isEmpty
            ? (isStreaming ? "正在整理推理思路…" : "")
            : trimmedThinking

        let content = HStack(alignment: .top, spacing: 9) {
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(style.secondary.opacity(0.38))
                .frame(width: 2)
                .accessibilityHidden(true)

            Text(isStreaming && !trimmedThinking.isEmpty ? "\(displayText) ▍" : displayText)
                .font(.footnote)
                .lineSpacing(5)
                .foregroundStyle(style.secondary.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)

        if displayText.count > 480 || isStreaming {
            ScrollView {
                content
            }
            .frame(maxHeight: isStreaming ? 210 : 280)
        } else {
            content
        }
    }
}

// MARK: - Rich Inline Prose Helpers & Shared Editorial Renderer

@MainActor
enum StoryProseRichText {
    static func isPureInnerThought(_ spans: [StoryProseInlineSpan]) -> Bool {
        var hasThought = false
        for span in spans {
            switch span {
            case .innerThought(let text):
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    hasThought = true
                }
            case .plain(let text):
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return false
                }
            case .italic, .bold, .boldItalic:
                return false
            }
        }
        return hasThought
    }

    static func inlineText(
        from spans: [StoryProseInlineSpan],
        style: StoryResolvedStyle,
        trailingCursor: Bool = false,
        applyDialogueLayering: Bool = true
    ) -> Text {
        let shouldLayer = applyDialogueLayering && style.dialogueLayeringEnabled
        var combined = Text("")
        for span in spans {
            switch span {
            case .plain(let value):
                if shouldLayer {
                    let runs = StoryProseLayers.dialogueRuns(value)
                    let hasDialogue = runs.contains(where: \.isDialogue)
                    if hasDialogue {
                        for run in runs {
                            if run.isDialogue {
                                combined = combined + Text(run.text)
                                    .fontWeight(.medium)
                                    .foregroundColor(style.dialogueHighlightColor)
                            } else {
                                combined = combined + Text(run.text)
                                    .foregroundColor(style.narrationSoftColor)
                            }
                        }
                    } else {
                        combined = combined + Text(value).foregroundColor(style.narrationSoftColor)
                    }
                } else {
                    combined = combined + Text(value).foregroundColor(style.foreground)
                }
            case .innerThought(let value):
                combined = combined + Text(value)
                    .font(style.innerThoughtFont)
                    .italic()
                    .foregroundColor(style.innerThoughtColor)
            case .italic(let value):
                combined = combined + Text(value)
                    .italic()
                    .foregroundColor(style.foreground.opacity(0.92))
            case .bold(let value):
                combined = combined + Text(value)
                    .bold()
                    .foregroundColor(style.foreground)
            case .boldItalic(let value):
                combined = combined + Text(value)
                    .bold()
                    .italic()
                    .foregroundColor(style.foreground)
            }
        }
        if trailingCursor {
            combined = combined + Text(" •").foregroundColor(style.accent)
        }
        return combined
    }

    static func listItemBodyText(
        _ body: String,
        style: StoryResolvedStyle,
        trailingCursor: Bool = false
    ) -> Text {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("【"),
           let closeIdx = trimmed.firstIndex(of: "】"),
           closeIdx > trimmed.startIndex {
            let afterClose = trimmed.index(after: closeIdx)
            let badge = String(trimmed[...closeIdx])
            let remainder = String(trimmed[afterClose...])
            let remainderSpans = StoryProseInlineParser.parse(remainder)
            let remainderText = inlineText(
                from: remainderSpans,
                style: style,
                trailingCursor: trailingCursor
            )
            return Text(badge)
                .fontWeight(.semibold)
                .foregroundColor(style.accent) + remainderText
        }
        let spans = StoryProseInlineParser.parse(body)
        return inlineText(from: spans, style: style, trailingCursor: trailingCursor)
    }
}

@MainActor
struct StoryProseParagraphView: View, Equatable {
    let paragraph: String
    let style: StoryResolvedStyle
    let trailingCursor: Bool
    let selectable: Bool

    init(paragraph: String, style: StoryResolvedStyle, trailingCursor: Bool = false, selectable: Bool = true) {
        self.paragraph = paragraph
        self.style = style
        self.trailingCursor = trailingCursor
        self.selectable = selectable
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.paragraph == rhs.paragraph && lhs.style == rhs.style
            && lhs.trailingCursor == rhs.trailingCursor && lhs.selectable == rhs.selectable
    }

    private struct DialogueSegment {
        let speaker: String?
        let dialogueText: String
    }

    var body: some View {
        if StoryProseInlineParser.isSceneBreak(paragraph) {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(style.edge.opacity(0.45))
                    .frame(height: 0.6)
                Text("✦")
                    .font(.system(size: 9))
                    .foregroundStyle(style.accent.opacity(0.65))
                Rectangle()
                    .fill(style.edge.opacity(0.45))
                    .frame(height: 0.6)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 24)
            .accessibilityHidden(true)
        } else if let listItem = StoryProseLayers.listItem(paragraph) {
            let isBullet = listItem.marker == "-" || listItem.marker == "*" || listItem.marker == "•" || listItem.marker == "·"
            let bodyText = StoryProseRichText.listItemBodyText(
                listItem.body,
                style: style,
                trailingCursor: trailingCursor && selectable
            )
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if isBullet {
                    Circle()
                        .fill(style.accent.opacity(0.85))
                        .frame(width: 5.5, height: 5.5)
                        .offset(y: -2)
                        .accessibilityHidden(true)
                } else {
                    Text(listItem.marker)
                        .font(.system(size: max(12, CGFloat(style.readingTypography.validated.fontSize) - 2), weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(style.accent)
                }
                renderedText(bodyText)
            }
            .padding(.leading, 8)
            .padding(.vertical, 1)
        } else {
            let spans = StoryProseInlineParser.parse(paragraph)
            let richText = StoryProseRichText.inlineText(
                from: spans,
                style: style,
                trailingCursor: trailingCursor && selectable
            )
            if StoryProseRichText.isPureInnerThought(spans) {
                HStack(alignment: .top, spacing: 9) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(style.innerThoughtColor.opacity(0.52))
                        .frame(width: 2)
                        .padding(.vertical, 3)
                        .accessibilityHidden(true)

                    renderedText(richText)
                }
                .padding(.leading, 4)
            } else if let sceneHeader = Self.parseSceneTransitionHeader(paragraph) {
                HStack(spacing: 10) {
                    Rectangle()
                        .fill(style.edge.opacity(0.45))
                        .frame(height: 0.6)
                    Text(trailingCursor ? "\(sceneHeader) •" : sceneHeader)
                        .font(.system(size: max(11, CGFloat(style.readingTypography.validated.fontSize) - 3.5), weight: .medium))
                        .foregroundStyle(style.accent)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(style.accentSoft)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(style.edge.opacity(0.55), lineWidth: 0.6)
                        )
                    Rectangle()
                        .fill(style.edge.opacity(0.45))
                        .frame(height: 0.6)
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 12)
            } else if let dialogue = Self.parseDialogue(paragraph) {
                let dialogueSpans = StoryProseInlineParser.parse(dialogue.dialogueText)
                let dialogueRichText = StoryProseRichText.inlineText(
                    from: dialogueSpans,
                    style: style,
                    trailingCursor: trailingCursor && selectable
                )
                HStack(alignment: .top, spacing: 9) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(style.accent.opacity(0.45))
                        .frame(width: 2)
                        .padding(.vertical, 3)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        if let speaker = dialogue.speaker {
                            Text(speaker)
                                .font(.system(size: max(11, CGFloat(style.readingTypography.validated.fontSize) - 4), weight: .semibold))
                                .foregroundStyle(style.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(style.accentSoft)
                                )
                        }
                        renderedText(dialogueRichText)
                    }
                }
                .padding(.leading, 4)
            } else {
                renderedText(richText)
            }
        }
    }

    private static func parseSceneTransitionHeader(_ paragraph: String) -> String? {
        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 42, !trimmed.contains("。") else {
            return nil
        }
        let bracketPairs: [(Character, Character)] = [
            ("【", "】"),
            ("〖", "〗"),
            ("〔", "〕")
        ]
        for (open, close) in bracketPairs {
            if trimmed.first == open && trimmed.last == close {
                let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !inner.isEmpty, !inner.contains(close) else {
                    return nil
                }
                return inner
            }
        }
        return nil
    }

    private static func parseDialogue(_ paragraph: String) -> DialogueSegment? {
        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("“") || trimmed.hasPrefix("「") {
            return DialogueSegment(speaker: nil, dialogueText: trimmed)
        }
        let separators = ["：“", "：「", ":“", ":「"]
        for separator in separators {
            if let range = trimmed.range(of: separator) {
                let speakerCandidate = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                guard (1...10).contains(speakerCandidate.count),
                      isValidSpeakerPrefix(speakerCandidate) else {
                    continue
                }
                let quoteStart = trimmed.index(before: range.upperBound)
                let dialogueBody = String(trimmed[quoteStart...])
                return DialogueSegment(speaker: speakerCandidate, dialogueText: dialogueBody)
            }
        }
        return nil
    }

    private static func isValidSpeakerPrefix(_ text: String) -> Bool {
        let forbidden = CharacterSet(charactersIn: "，。！？；：、“”‘’「」『』（）()【】[]《》<>—…,.!?;:\"' \t\r\n")
        return text.unicodeScalars.allSatisfy { !forbidden.contains($0) }
    }

    @ViewBuilder
    private func renderedText(_ text: Text) -> some View {
        if trailingCursor && !selectable {
            StoryInkTailText(text: text, style: style)
        } else if selectable {
            text
                .font(style.proseFont)
                .lineSpacing(style.proseLineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        } else {
            text
                .font(style.proseFont)
                .lineSpacing(style.proseLineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct StoryInkTailText: View {
    let text: Text
    let style: StoryResolvedStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var soft = false
    var body: some View {
        (text + Text(" •").foregroundColor(style.accent.opacity(soft && !reduceMotion ? 0.35 : 1)))
            .font(style.proseFont)
            .lineSpacing(style.proseLineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .task(id: reduceMotion) {
                guard !reduceMotion else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(660))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.55)) { soft.toggle() }
                }
            }
    }
}

@MainActor
struct StoryFormattedProseView: View {
    let text: String
    let style: StoryResolvedStyle

    private struct FormattedBlock {
        let chapterHeading: String?
        let paragraphs: [String]
    }

    private static let maxCacheEntries = 120
    private static var parseCache: [String: FormattedBlock] = [:]
    private static var parseCacheOrder: [String] = []
    private static var imageSplitCache: [String: [StoryImageSegment]] = [:]
    private static var imageSplitCacheOrder: [String] = []

    private static func cachedImageSplit(_ raw: String) -> [StoryImageSegment] {
        if let cached = imageSplitCache[raw] {
            return cached
        }
        let parsed = StoryImageTagParser.split(raw)
        if imageSplitCache.count >= maxCacheEntries, let oldest = imageSplitCacheOrder.first {
            imageSplitCacheOrder.removeFirst()
            imageSplitCache.removeValue(forKey: oldest)
        }
        imageSplitCache[raw] = parsed
        imageSplitCacheOrder.append(raw)
        return parsed
    }

    var body: some View {
        let imageSegments = Self.cachedImageSplit(text)
        let hasImagePrompt = imageSegments.contains {
            if case .imagePrompt = $0 { return true }
            return false
        }
        if hasImagePrompt {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(imageSegments.enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .text(let proseChunk):
                        let trimmed = proseChunk.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            proseBlock(trimmed)
                        }
                    case .imagePrompt(let prompt):
                        StoryInlineImageCard(prompt: prompt, style: style)
                    }
                }
            }
        } else {
            proseBlock(text)
        }
    }

    private func proseBlock(_ rawText: String) -> some View {
        let formatted = Self.parse(rawText)
        return VStack(alignment: .leading, spacing: style.proseParagraphSpacing) {
            if let heading = formatted.chapterHeading {
                Text(heading)
                    .font(style.chapterHeadingFont)
                    .foregroundStyle(style.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(formatted.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                StoryProseParagraphView(paragraph: paragraph, style: style)
            }
        }
    }

    private static func parse(_ raw: String) -> FormattedBlock {
        if let cached = parseCache[raw] {
            return cached
        }
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let lines = normalized
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let result: FormattedBlock
        if lines.isEmpty {
            result = FormattedBlock(chapterHeading: nil, paragraphs: [raw])
        } else if lines.count >= 2, looksLikeChapterHeading(lines[0]) {
            result = FormattedBlock(
                chapterHeading: lines[0],
                paragraphs: Array(lines.dropFirst())
            )
        } else {
            result = FormattedBlock(chapterHeading: nil, paragraphs: lines)
        }

        if parseCache.count >= maxCacheEntries, let oldest = parseCacheOrder.first {
            parseCacheOrder.removeFirst()
            parseCache.removeValue(forKey: oldest)
        }
        parseCache[raw] = result
        parseCacheOrder.append(raw)
        return result
    }

    private static func looksLikeChapterHeading(_ line: String) -> Bool {
        guard !StoryProseInlineParser.isSceneBreak(line) else { return false }
        if line.hasPrefix("`") || line.hasPrefix("*") {
            return false
        }
        let lower = line.lowercased()
        if lower.hasPrefix("<thought>") || lower.hasPrefix("<inner>") {
            return false
        }
        let count = line.count
        guard count >= 2, count <= 36 else { return false }
        if line.hasSuffix("。") || line.hasSuffix("！") || line.hasSuffix("？")
            || line.hasSuffix("”") || line.hasSuffix("」") || line.hasSuffix("\"") {
            return false
        }
        if line.hasPrefix("第") && (line.contains("章") || line.contains("回") || line.contains("节") || line.contains("卷")) {
            return true
        }
        if line.hasPrefix("序章") || line.hasPrefix("楔子") || line.hasPrefix("尾声") || line.hasPrefix("引子") {
            return true
        }
        if lower.hasPrefix("chapter ") || lower.hasPrefix("prologue") {
            return true
        }
        return count <= 18 && !line.contains("，") && !line.contains("。")
    }
}

// MARK: - Inline Image Generation Card ([img: ...])

private struct StoryCurrentSessionIDKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

private struct StoryWorldGenreKey: EnvironmentKey {
    static let defaultValue: StoryWorldGenre = .general
}

extension EnvironmentValues {
    var storyCurrentSessionID: UUID? {
        get { self[StoryCurrentSessionIDKey.self] }
        set { self[StoryCurrentSessionIDKey.self] = newValue }
    }

    var storyWorldGenre: StoryWorldGenre {
        get { self[StoryWorldGenreKey.self] }
        set { self[StoryWorldGenreKey.self] = newValue }
    }
}

@MainActor
final class StoryGeneratedImageGalleryStore: ObservableObject {
    struct Item: Identifiable {
        let id: UUID
        let sessionID: UUID?
        var prompt: String
        var image: UIImage
        var updatedAt: Date
    }

    private struct PersistedRecord: Codable, Sendable {
        let id: UUID
        let sessionID: UUID?
        var prompt: String
        var fileName: String
        var updatedAt: Date
    }

    struct GenerationKey: Hashable, Sendable {
        let sessionID: UUID?
        let normalizedPrompt: String
    }

    enum GenerationStatus: Equatable {
        case queued, generating
        case failed(String)
    }

    static let shared = StoryGeneratedImageGalleryStore()

    @Published private(set) var items: [Item] = []
    @Published private(set) var generationStatuses: [GenerationKey: GenerationStatus] = [:]

    private let ioQueue = DispatchQueue(label: "com.yuejing.story.imageGallery.io", qos: .utility)
    @Published private(set) var loadedSessionIDs: Set<UUID> = []
    private var loadingSessionIDs: Set<UUID> = []
    private var fileNamesByID: [UUID: String] = [:]
    private var activeGenerationTasks: [GenerationKey: (id: UUID, task: Task<Void, Never>)] = [:]

    func generationKey(sessionID: UUID?, prompt: String) -> GenerationKey {
        GenerationKey(sessionID: sessionID, normalizedPrompt: Self.normalizedPrompt(prompt))
    }

    func generationStatus(for sessionID: UUID?, prompt: String) -> GenerationStatus? {
        let key = generationKey(sessionID: sessionID, prompt: prompt)
        guard !key.normalizedPrompt.isEmpty else { return nil }
        return generationStatuses[key]
    }

    func enqueueManagedGeneration(
        sessionID: UUID?,
        promptToUse: String,
        effectivePrompt: String,
        visualSheets: [StoryCharacterVisualSheet],
        existingGalleryItemID: UUID?,
        configuration: StoryImageModelConfiguration,
        forceRestart: Bool = false
    ) {
        let key = generationKey(sessionID: sessionID, prompt: promptToUse)
        guard !key.normalizedPrompt.isEmpty else { return }
        if !forceRestart, activeGenerationTasks[key] != nil || cachedItem(for: sessionID, prompt: promptToUse) != nil {
            return
        }
        if forceRestart {
            activeGenerationTasks.removeValue(forKey: key)?.task.cancel()
        }
        let runID = UUID()
        generationStatuses[key] = .generating
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: "story.inlineImage")
            let startedAt = ProcessInfo.processInfo.systemUptime
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                if self.activeGenerationTasks[key]?.id == runID {
                    self.activeGenerationTasks.removeValue(forKey: key)
                }
            }
            do {
                // At most two on-screen character references. Never blend the previous scene's composition
                // with character portraits: that fuses silhouettes into multi-headed images.
                let refPaths = Array(
                    StoryIllustrationDirector.referencePaths(
                        forPrompt: effectivePrompt,
                        sheets: visualSheets
                    ).prefix(2)
                )
                var refData: [Data] = []
                if refPaths.isEmpty,
                   StoryInlineImageGuidance.batchMode() == .sequential,
                   StoryInlineImageGuidance.reuseSceneReference(),
                   let sid = sessionID,
                   let prevItem = self.items(for: sid).first,
                   prevItem.id != existingGalleryItemID,
                   let jpeg = prevItem.image.jpegData(compressionQuality: 0.78) {
                    refData.append(jpeg)
                }
                let updateQueue: @MainActor @Sendable (Bool) -> Void = { [weak self] queued in
                    guard let self, self.activeGenerationTasks[key]?.id == runID else { return }
                    self.generationStatuses[key] = queued ? .queued : .generating
                }
                let data = try await StoryImageGenerator.generate(
                    prompt: promptToUse,
                    referenceImagePaths: refPaths,
                    referenceImageData: refData,
                    configuration: configuration,
                    onQueueStateChange: { queued in await updateQueue(queued) }
                )
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                guard !Task.isCancelled, self.activeGenerationTasks[key]?.id == runID else {
                    StoryRequestLogCenter.shared.recordCancelled(sessionID: sessionID, role: .illustration, durationMs: durationMs)
                    return
                }
                guard let image = UIImage(data: data) else {
                    StoryRequestLogCenter.shared.recordFailure(
                        sessionID: sessionID,
                        role: .illustration,
                        error: StoryGenerationError.incomplete,
                        durationMs: durationMs
                    )
                    self.generationStatuses[key] = .failed("返回的图片数据无法解码。")
                    return
                }
                StoryRequestLogCenter.shared.recordSuccess(sessionID: sessionID, role: .illustration, durationMs: durationMs)
                if let existingID = existingGalleryItemID,
                   self.items.contains(where: { $0.id == existingID }) {
                    self.update(id: existingID, prompt: promptToUse, image: image)
                } else {
                    _ = self.record(
                        sessionID: sessionID,
                        prompt: promptToUse,
                        image: image
                    )
                }
                self.generationStatuses.removeValue(forKey: key)
            } catch is CancellationError {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordCancelled(sessionID: sessionID, role: .illustration, durationMs: durationMs)
                if self.activeGenerationTasks[key]?.id == runID {
                    self.generationStatuses.removeValue(forKey: key)
                }
            } catch {
                guard !Task.isCancelled, self.activeGenerationTasks[key]?.id == runID else { return }
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordFailure(sessionID: sessionID, role: .illustration, error: error, durationMs: durationMs)
                if let sid = sessionID {
                    StoryAuxiliaryModelNoticeCenter.shared.report(
                        StoryAuxiliaryModelFailure(
                            kind: .illustration,
                            sessionID: sid,
                            taskName: "正文配图",
                            modelName: nil,
                            error: error
                        )
                    )
                }
                guard !Task.isCancelled, self.activeGenerationTasks[key]?.id == runID else {
                    return
                }
                self.generationStatuses[key] = .failed("画面生成失败：\(StoryAuxiliaryModelFailure.safeMessage(for: error))")
            }
        }
        activeGenerationTasks[key] = (id: runID, task: task)
    }

    func cancelManagedGeneration(sessionID: UUID?, prompt: String) {
        let key = generationKey(sessionID: sessionID, prompt: prompt)
        activeGenerationTasks.removeValue(forKey: key)?.task.cancel()
        generationStatuses.removeValue(forKey: key)
    }

    func items(for sessionID: UUID) -> [Item] {
        items.filter { $0.sessionID == sessionID }
    }

    func cachedItem(for sessionID: UUID?, prompt: String) -> Item? {
        if let sessionID {
            ensureLoaded(for: sessionID)
        }
        let normalizedTarget = Self.normalizedPrompt(prompt)
        guard !normalizedTarget.isEmpty else { return nil }
        return items.first { item in
            item.sessionID == sessionID && Self.normalizedPrompt(item.prompt) == normalizedTarget
        }
    }

    private static func normalizedPrompt(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }
    func ensureLoaded(for sessionID: UUID) {
        guard !loadedSessionIDs.contains(sessionID), !loadingSessionIDs.contains(sessionID) else { return }
        loadingSessionIDs.insert(sessionID)
        let directory = Self.sessionDirectoryURL(for: sessionID)
        ioQueue.async { [weak self] in
            let loaded = Self.loadRecordsFromDisk(in: directory)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.loadingSessionIDs.remove(sessionID)
                var existingIDs = Set(self.items.map(\.id))
                var merged = self.items
                for entry in loaded {
                    guard existingIDs.insert(entry.record.id).inserted else { continue }
                    self.fileNamesByID[entry.record.id] = entry.record.fileName
                    merged.append(Item(id: entry.record.id, sessionID: entry.record.sessionID ?? sessionID,
                                       prompt: entry.record.prompt, image: entry.image, updatedAt: entry.record.updatedAt))
                }
                if merged.count != self.items.count {
                    self.items = merged.sorted { $0.updatedAt > $1.updatedAt }
                }
                self.loadedSessionIDs.insert(sessionID)
            }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    func seedPreviewFixture(sessionID: UUID, prompt: String, image: UIImage) {
        loadedSessionIDs.insert(sessionID)
        items.append(Item(id: UUID(), sessionID: sessionID, prompt: prompt, image: image, updatedAt: Date()))
    }
    #endif

    @discardableResult
    func record(sessionID: UUID?, prompt: String, image: UIImage) -> Item {
        let item = Item(
            id: UUID(),
            sessionID: sessionID,
            prompt: prompt,
            image: image,
            updatedAt: Date()
        )
        items.insert(item, at: 0)
        let fileName = "\(item.id.uuidString).jpg"
        fileNamesByID[item.id] = fileName
        persistSnapshot(for: sessionID, changedItem: item, fileName: fileName)
        return item
    }

    func update(id: UUID, prompt: String, image: UIImage) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].prompt = prompt
        items[index].image = image
        items[index].updatedAt = Date()
        let updated = items[index]
        let fileName = fileNamesByID[id] ?? "\(id.uuidString).jpg"
        fileNamesByID[id] = fileName
        persistSnapshot(for: updated.sessionID, changedItem: updated, fileName: fileName)
    }

    private func persistSnapshot(for sessionID: UUID?, changedItem: Item, fileName: String) {
        let directory = Self.sessionDirectoryURL(for: sessionID)
        let records: [PersistedRecord] = items
            .filter { $0.sessionID == sessionID }
            .map { item in
                PersistedRecord(
                    id: item.id,
                    sessionID: item.sessionID,
                    prompt: item.prompt,
                    fileName: fileNamesByID[item.id] ?? "\(item.id.uuidString).jpg",
                    updatedAt: item.updatedAt
                )
            }
        let imageToWrite = changedItem.image
        ioQueue.async {
            Self.writeToDisk(
                directory: directory,
                image: imageToWrite,
                fileName: fileName,
                records: records
            )
        }
    }

    nonisolated private static func sessionDirectoryURL(for sessionID: UUID?) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folderName = sessionID?.uuidString ?? "unassigned"
        return base
            .appendingPathComponent("YueJing", isDirectory: true)
            .appendingPathComponent("StoryImageGallery", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    nonisolated private static func writeToDisk(
        directory: URL,
        image: UIImage,
        fileName: String,
        records: [PersistedRecord]
    ) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let imageURL = directory.appendingPathComponent(fileName)
            if let data = image.jpegData(compressionQuality: 0.9) ?? image.pngData() {
                try data.write(to: imageURL, options: .atomic)
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let indexData = try encoder.encode(records)
            let indexURL = directory.appendingPathComponent("index.json")
            try indexData.write(to: indexURL, options: .atomic)
        } catch {
            // Best-effort persistence; never crash or block main thread.
        }
    }

    nonisolated private static func loadRecordsFromDisk(in directory: URL) -> [(record: PersistedRecord, image: UIImage)] {
        let indexURL = directory.appendingPathComponent("index.json")
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let records = try? decoder.decode([PersistedRecord].self, from: data) else { return [] }
        return records
            .sorted { $0.updatedAt > $1.updatedAt }
            .compactMap { record in
                let imageURL = directory.appendingPathComponent(record.fileName)
                guard let image = UIImage(contentsOfFile: imageURL.path) else { return nil }
                return (record: record, image: image)
            }
    }
}

@MainActor
struct StoryInlineImageCard: View {
    let prompt: String
    let style: StoryResolvedStyle

    @Environment(\.storyCurrentSessionID) private var sessionID
    @Environment(\.storyWorldGenre) private var sessionWorldGenre
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var styleStore = StoryImageStyleObservableStore.shared
    @State private var customPrompt: String?
    @State private var draftPrompt: String = ""
    @State private var isEditingPrompt = false
    @State private var overrideStyleID: String?
    @State private var isStyleStripExpanded = false
    @State private var isPresentingStyleManager = false
    @State private var isPresentingVisualManager = false
    @State private var visualSheets: [StoryCharacterVisualSheet] = []
    @State private var worldVisualProfile = StoryWorldVisualProfile()
    @State private var generatedImage: UIImage?
    @State private var galleryItemID: UUID?
    @State private var lastGeneratedComposedPrompt: String?
    @State private var isGenerating = false
    @State private var isQueued = false
    @State private var errorMessage: String?
    @State private var activeGenerateID: UUID?
    @State private var generateTask: Task<Void, Never>?
    @State private var hasAutoTriggered = false
    @State private var cardVisible = false
    @State private var requestedAspect: CGFloat?

    private func imageAspect(_ size: String) -> CGFloat {
        let parts = size.lowercased().replacingOccurrences(of: "×", with: "x").split(separator: "x")
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 else { return 1 }
        return min(3, max(CGFloat(1) / 3, CGFloat(w) / CGFloat(h)))
    }

    private var illustrationFrame: some View {
        let previousAspect = generatedImage.map { $0.size.width / max(1, $0.size.height) }
        return RoundedRectangle(cornerRadius: 12).fill(style.subtleSurface)
            .aspectRatio(requestedAspect ?? previousAspect ?? 1, contentMode: .fit)
            .overlay {
                if let generatedImage {
                    StoryViewableIllustration(image: generatedImage, cornerRadius: 12)
                        .id(ObjectIdentifier(generatedImage))
                        .transition(.opacity)
                        .opacity(isGenerating ? 0.66 : 1)
                } else {
                    Image(systemName: style.worldMotif.symbol).font(.title).foregroundStyle(style.accent.opacity(0.4))
                }
            }
            .overlay(alignment: .topTrailing) {
                if errorMessage != nil && !isGenerating {
                    Button("重试") { triggerGenerate(forceRestart: true) }
                        .font(.caption.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 44)
                        .background(style.surface, in: Capsule()).padding(8)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: generatedImage.map { ObjectIdentifier($0) })
    }
    @State private var momentVariantIndex = 0

    private static let momentFramingVariants: [String] = [
        "cinematic close-up focusing on character expression and subtle emotion, shallow depth of field",
        "dramatic wide establishing shot highlighting environment and atmospheric lighting",
        "dynamic over-the-shoulder perspective capturing tension and movement",
        "poetic backlit silhouette with rich rim lighting and painterly detail"
    ]
    private var effectivePrompt: String {
        let candidate = customPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return candidate.isEmpty ? prompt : candidate
    }

    private var activeStyle: StoryImageStylePreset {
        styleStore.preset(for: overrideStyleID)
    }

    private var sceneVisualContext: (consistency: StoryVisualConsistencyResult, referenceImagePaths: [String], matchedSheets: [StoryCharacterVisualSheet]) {
        StoryCharacterVisualStore.resolveSceneVisualContext(for: effectivePrompt, sheets: visualSheets)
    }

    private var consistencyResult: StoryVisualConsistencyResult {
        sceneVisualContext.consistency
    }

    private var worldAnchoredResult: (prompt: String, appliedLabel: String?) {
        StoryWorldVisualStore.applyWorldAnchor(
            to: consistencyResult.prompt,
            genre: sessionWorldGenre,
            profile: worldVisualProfile
        )
    }

    private var composedPrompt: String {
        StoryImageStylePreset.composePrompt(base: worldAnchoredResult.prompt, style: activeStyle)
    }
    private var hasPendingStyleChange: Bool {
        generatedImage != nil
            && lastGeneratedComposedPrompt != nil
            && lastGeneratedComposedPrompt != composedPrompt
    }

    private var modalAppearance: LibraryAppearance {
        let appAppearance = AppAppearance.restored(
            from: UserDefaults.standard.string(forKey: AppAppearance.storageKey) ?? ""
        )
        return LibraryAppearance(
            colorScheme: style.isDark ? .dark : .light,
            appAppearance: appAppearance
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "photo.artframe")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.accent)
                    .accessibilityHidden(true)
                Text("画面生成")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.accent)

                Button {
                    StoryHaptics.selection()
                    let toggle = { isStyleStripExpanded.toggle() }
                    if reduceMotion {
                        toggle()
                    } else {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88), toggle)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "paintpalette")
                            .font(.system(size: 9.5, weight: .semibold))
                            .accessibilityHidden(true)
                        Text(activeStyle.name)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: isStyleStripExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(activeStyle.id == "default" ? style.secondary : style.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        activeStyle.id == "default"
                            ? style.surface.opacity(0.85)
                            : style.accentSoft,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(isGenerating)
                .accessibilityLabel("当前生图画风：\(activeStyle.name)，点按切换")
                .accessibilityIdentifier("story.inlineImage.styleToggle")

                Spacer(minLength: 4)
                if isGenerating {
                    HStack(spacing: 5) {
                        if isQueued {
                            Image(systemName: "clock")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(style.secondary)
                                .accessibilityHidden(true)
                            Text("排队中")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(style.secondary)
                        } else {
                            ProgressView()
                                .tint(style.accent)
                                .scaleEffect(0.75)
                            Text("绘制中")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(style.accent)
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        isQueued ? style.surface.opacity(0.85) : style.accentSoft,
                        in: Capsule()
                    )
                    .accessibilityIdentifier("story.inlineImage.statusBadge")
                }
            }

            if isStyleStripExpanded || isEditingPrompt {
                StoryImageStyleStrip(
                    selectedStyleID: activeStyle.id,
                    foreground: style.foreground,
                    secondary: style.secondary,
                    accent: style.accent,
                    accentSoft: style.accentSoft,
                    surface: style.surface,
                    edge: style.edge,
                    isDark: style.isDark,
                    disabled: isGenerating,
                    onSelect: { picked in
                        applySelectedStyle(picked)
                    },
                    onManage: {
                        isPresentingStyleManager = true
                    }
                )
                .transition(.opacity)
            }

            if generatedImage != nil || isGenerating || requestedAspect != nil {
                illustrationFrame
            }

            if isEditingPrompt {
                promptEditorSection
            } else {
                Text(effectivePrompt)
                    .font(.caption)
                    .foregroundStyle(style.secondary)
                    .lineLimit(generatedImage == nil ? 4 : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if worldAnchoredResult.appliedLabel != nil || !consistencyResult.appliedNames.isEmpty {
                HStack(spacing: 6) {
                    if let worldLabel = worldAnchoredResult.appliedLabel {
                        HStack(spacing: 4) {
                            Image(systemName: "globe.asia.australia")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(style.accent)
                                .accessibilityHidden(true)
                            Text("世界观：\(worldLabel)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(style.accent)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(style.accentSoft, in: Capsule())
                        .accessibilityIdentifier("story.inlineImage.worldBadge")
                    }

                    if !consistencyResult.appliedNames.isEmpty {
                        let adaptedSuffix = consistencyResult.sceneAdaptedNames.isEmpty ? "" : " · 装束随剧情"
                        HStack(spacing: 4) {
                            Image(systemName: "person.2.crop.square.stack")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(style.accent)
                                .accessibilityHidden(true)
                            Text("形象：\(consistencyResult.appliedNames.joined(separator: " / "))\(adaptedSuffix)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(style.accent)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(style.accentSoft, in: Capsule())
                        .accessibilityIdentifier("story.inlineImage.consistencyBadge")
                    }
                }
            }

            if hasPendingStyleChange {
                Text("画风或角色形象已更新（当前「\(activeStyle.name)」），点击下方按钮按最新设定重绘。")
                    .font(.caption2)
                    .foregroundStyle(style.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(style.sealAccent)
                    .fixedSize(horizontal: false, vertical: true)
            }

            actionBarSection
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.subtleSurface.opacity(style.isDark ? 0.65 : 0.8), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(style.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .sheet(isPresented: $isPresentingStyleManager) {
            StoryImageStylePickerSheet(
                appearance: modalAppearance,
                mode: .localOverride(selectedID: activeStyle.id) { picked in
                    applySelectedStyle(picked)
                }
            )
        }
        .sheet(isPresented: $isPresentingVisualManager) {
            if let sid = sessionID {
                StoryCharacterVisualManagerSheet(
                    sessionID: sid,
                    protagonistName: nil,
                    appearance: modalAppearance,
                    seedPrompt: effectivePrompt,
                    defaultWorldGenre: sessionWorldGenre
                )
            }
        }
        .onChange(of: isPresentingVisualManager) { presented in
            if !presented, let sid = sessionID {
                visualSheets = StoryCharacterVisualStore.load(sessionID: sid)
                worldVisualProfile = StoryWorldVisualStore.load(sessionID: sid)
            }
        }
        .onAppear {
            cardVisible = true
            if let sid = sessionID {
                visualSheets = StoryCharacterVisualStore.load(sessionID: sid)
                worldVisualProfile = StoryWorldVisualStore.load(sessionID: sid)
                StoryGeneratedImageGalleryStore.shared.ensureLoaded(for: sid)
            }
            syncFromGalleryStore(for: composedPrompt)
            attemptAutoGenerateIfReady()
        }
        // @Published emits in willSet. Read a coherent snapshot only after the store mutation.
        .onReceive(StoryGeneratedImageGalleryStore.shared.$items.dropFirst()) { _ in
            Task { @MainActor in syncFromGalleryStore(for: composedPrompt) }
        }
        .onReceive(StoryGeneratedImageGalleryStore.shared.$generationStatuses.dropFirst()) { _ in
            Task { @MainActor in syncFromGalleryStore(for: composedPrompt) }
        }
        .onReceive(StoryGeneratedImageGalleryStore.shared.$loadedSessionIDs.dropFirst()) { loaded in
            guard let sid = sessionID, loaded.contains(sid) else { return }
            Task { @MainActor in
                guard sessionID == sid, cardVisible else { return }
                syncFromGalleryStore(for: composedPrompt)
                attemptAutoGenerateIfReady()
            }
        }
        .onDisappear {
            cardVisible = false
            // Keep auto-queued generation tasks alive in StoryGeneratedImageGalleryStore
            // so scrolling a long chapter never aborts or drops pending illustrations.
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.inlineImage.card")
    }

    private var promptEditorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("画面提示词（将自动拼接「\(activeStyle.name)」画风）")
                .font(.caption2.weight(.medium))
                .foregroundStyle(style.secondary)

            TextField("", text: $draftPrompt, axis: .vertical)
                .font(.caption)
                .foregroundStyle(style.foreground)
                .lineLimit(2...5)
                .padding(10)
                .background(style.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(style.accent.opacity(0.55), lineWidth: 0.8)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.inlineImage.promptField")

            HStack(spacing: 8) {
                Button {
                    let trimmed = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        customPrompt = trimmed
                    }
                    isEditingPrompt = false
                    triggerGenerate(forceRestart: true)
                } label: {
                    Label("应用并重绘", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(style.primaryButtonForeground)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(style.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isGenerating || draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("story.inlineImage.applyPrompt")

                Button("取消") {
                    isEditingPrompt = false
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(style.secondary)
                .buttonStyle(.plain)
            }
        }
    }

    private var actionBarSection: some View {
        let primaryTitle: String = {
            if isGenerating {
                return isQueued ? "排队等待绘制…" : "正在绘制…"
            }
            if hasPendingStyleChange { return "按「\(activeStyle.name)」重绘" }
            return generatedImage == nil ? "生成画面" : "重新生成"
        }()
        let primaryIcon: String = {
            if isGenerating {
                return isQueued ? "clock" : "sparkles"
            }
            return generatedImage == nil || hasPendingStyleChange ? "sparkles" : "arrow.clockwise"
        }()
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    triggerGenerate(forceRestart: true)
                } label: {
                    Label(primaryTitle, systemImage: primaryIcon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(
                            isGenerating && isQueued
                                ? style.secondary
                                : (hasPendingStyleChange ? style.primaryButtonForeground : style.accent)
                        )
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            isGenerating && isQueued
                                ? style.surface.opacity(0.9)
                                : (hasPendingStyleChange ? style.accent : style.accentSoft),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(isGenerating)
                .accessibilityIdentifier("story.inlineImage.generate")

                if !isEditingPrompt && !isGenerating {
                    Button {
                        StoryHaptics.selection()
                        triggerNextMomentVariant()
                    } label: {
                        Label("换个瞬间", systemImage: "camera.viewfinder")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(style.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(style.accentSoft.opacity(0.75), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.inlineImage.switchMoment")

                    Button {
                        StoryHaptics.selection()
                        triggerCycleStyleAndRegenerate()
                    } label: {
                        Label("切画风重绘", systemImage: "paintpalette.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(style.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(style.surface.opacity(0.85), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.inlineImage.cycleStyleRegenerate")

                    Button {
                        draftPrompt = effectivePrompt
                        isEditingPrompt = true
                    } label: {
                        Label("微调提示词", systemImage: "slider.horizontal.3")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(style.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(style.surface.opacity(0.85), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.inlineImage.tweakPrompt")
                }

                if !isGenerating, sessionID != nil {
                    Button {
                        StoryHaptics.selection()
                        isPresentingVisualManager = true
                    } label: {
                        Label(
                            consistencyResult.appliedNames.isEmpty ? "角色形象" : "形象(\(consistencyResult.appliedNames.count))",
                            systemImage: "person.2.crop.square.stack"
                        )
                        .font(.caption.weight(.medium))
                        .foregroundStyle(consistencyResult.appliedNames.isEmpty ? style.secondary : style.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            consistencyResult.appliedNames.isEmpty ? style.surface.opacity(0.85) : style.accentSoft,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.inlineImage.visualSheets")
                }

                if isGenerating {
                    Button {
                        StoryHaptics.selection()
                        hasAutoTriggered = true
                        cancelGeneration()
                    } label: {
                        Text("取消")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(style.sealAccent)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(style.sealSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isQueued ? "退出绘制队列" : "取消正在进行的画面绘制")
                    .accessibilityIdentifier("story.inlineImage.cancel")
                }
            }
        }
    }

    private func triggerNextMomentVariant() {
        let base = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return }
        let variant = Self.momentFramingVariants[momentVariantIndex % Self.momentFramingVariants.count]
        momentVariantIndex += 1
        customPrompt = "\(base), \(variant)"
        triggerGenerate(forceRestart: true)
    }

    private func triggerCycleStyleAndRegenerate() {
        let presets = styleStore.presets
        guard presets.count > 1 else {
            triggerGenerate(forceRestart: true)
            return
        }
        let currentIndex = presets.firstIndex(where: { $0.id == activeStyle.id }) ?? 0
        let nextPreset = presets[(currentIndex + 1) % presets.count]
        applySelectedStyle(nextPreset)
        triggerGenerate(forceRestart: true)
    }

    private func applySelectedStyle(_ picked: StoryImageStylePreset) {
        overrideStyleID = picked.id
        errorMessage = nil
        let nextPrompt = StoryImageStylePreset.composePrompt(base: worldAnchoredResult.prompt, style: picked)
        syncFromGalleryStore(for: nextPrompt)
    }

    private func syncFromGalleryStore(for targetPrompt: String) {
        let store = StoryGeneratedImageGalleryStore.shared
        let status = store.generationStatus(for: sessionID, prompt: targetPrompt)
        if let cached = store.cachedItem(for: sessionID, prompt: targetPrompt) {
            if galleryItemID != cached.id || lastGeneratedComposedPrompt != targetPrompt || generatedImage !== cached.image {
                generatedImage = cached.image
                galleryItemID = cached.id
                lastGeneratedComposedPrompt = targetPrompt
            }
            hasAutoTriggered = true
        }
        switch status {
        case .queued, .generating:
            if requestedAspect == nil, let config = try? StoryImageModelVault.load() {
                requestedAspect = imageAspect(config.size)
            }
            isGenerating = true
            isQueued = status == .queued
            errorMessage = nil
            hasAutoTriggered = true
        case .failed(let message):
            isGenerating = false
            isQueued = false
            errorMessage = message
        case nil:
            isGenerating = false
            isQueued = false
            if lastGeneratedComposedPrompt == targetPrompt { errorMessage = nil }
        }
    }

    private func attemptAutoGenerateIfReady() {
        if let sid = sessionID, !StoryGeneratedImageGalleryStore.shared.loadedSessionIDs.contains(sid) {
            return
        }
        guard StoryImageRuntimeSettings.autoGenerateEnabled(),
              generatedImage == nil,
              !isGenerating,
              !hasAutoTriggered,
              errorMessage == nil,
              (try? StoryImageModelVault.load()) != nil else {
            return
        }
        hasAutoTriggered = true
        triggerGenerate(forceRestart: false)
    }

    private func cancelGeneration() {
        activeGenerateID = nil
        generateTask?.cancel()
        generateTask = nil
        StoryGeneratedImageGalleryStore.shared.cancelManagedGeneration(
            sessionID: sessionID,
            prompt: composedPrompt
        )
        isGenerating = false
        isQueued = false
    }

    private func triggerGenerate(forceRestart: Bool = false) {
        if !forceRestart, isGenerating { return }
        errorMessage = nil
        guard let config = try? StoryImageModelVault.load() else {
            errorMessage = "尚未配置生图模型，请先在右上角「设置 → 模型配置」中填写生图模型。"
            return
        }
        let promptToUse = composedPrompt
        if requestedAspect == nil { requestedAspect = imageAspect(config.size) }
        let existingIDForUpdate = (lastGeneratedComposedPrompt == promptToUse) ? galleryItemID : nil
        isGenerating = true
        isQueued = false
        StoryGeneratedImageGalleryStore.shared.enqueueManagedGeneration(
            sessionID: sessionID,
            promptToUse: promptToUse,
            effectivePrompt: effectivePrompt,
            visualSheets: visualSheets,
            existingGalleryItemID: existingIDForUpdate,
            configuration: config,
            forceRestart: forceRestart
        )
    }
}


@MainActor
struct StoryImageGallerySheet: View {
    let sessionID: UUID
    let appearance: LibraryAppearance
    var defaultWorldGenre: StoryWorldGenre = .general
    @ObservedObject private var gallery = StoryGeneratedImageGalleryStore.shared
    @State private var selectedItemID: UUID?
    @State private var isPresentingVisualManager = false
    @Environment(\.dismiss) private var dismiss

    private var sessionItems: [StoryGeneratedImageGalleryStore.Item] {
        gallery.items(for: sessionID)
    }

    private var selectedItem: StoryGeneratedImageGalleryStore.Item? {
        guard let selectedItemID else { return nil }
        return sessionItems.first(where: { $0.id == selectedItemID })
    }

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                if sessionItems.isEmpty && !gallery.loadedSessionIDs.contains(sessionID) {
                    ProgressView("正在读取本局插画…")
                        .frame(maxWidth: .infinity).padding(.vertical, 56)
                } else if sessionItems.isEmpty {
                    StoryWorldEmptyState(motif: .plain, tint: appearance.accent,
                                         title: "第一幅画，还在故事里",
                                         subtitle: "在正文的插图卡中生成画面，成图会自动收录到这里。")
                    .padding(.horizontal, 28)
                    .padding(.vertical, 56)
                    .frame(maxWidth: .infinity)
                } else {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(sessionItems) { item in
                            StoryGalleryGridCard(item: item, appearance: appearance) {
                                selectedItemID = item.id
                            }
                        }
                    }
                    .padding(.horizontal, LibraryAppearance.horizontalInset)
                    .padding(.top, 14)
                    .padding(.bottom, 28)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("生图画廊")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        isPresentingVisualManager = true
                    } label: {
                        Label("形象库", systemImage: "person.2.crop.square.stack")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(appearance.accent)
                    .accessibilityIdentifier("story.imageGallery.visualSheets")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                        .accessibilityIdentifier("story.imageGallery.close")
                }
            }
        }
        .sheet(isPresented: $isPresentingVisualManager) {
            StoryCharacterVisualManagerSheet(
                sessionID: sessionID,
                protagonistName: nil,
                appearance: appearance,
                defaultWorldGenre: defaultWorldGenre
            )
        }
        .sheet(isPresented: Binding(
            get: { selectedItem != nil },
            set: { if !$0 { selectedItemID = nil } }
        )) {
            if let item = selectedItem {
                StoryGalleryDetailSheet(
                    item: item,
                    appearance: appearance,
                    defaultWorldGenre: defaultWorldGenre
                )
            }
        }
        .accessibilityIdentifier("story.imageGallery.sheet")
        .onAppear {
            gallery.ensureLoaded(for: sessionID)
        }
    }
}

private struct StoryGalleryGridCard: View {
    let item: StoryGeneratedImageGalleryStore.Item
    let appearance: LibraryAppearance
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                Rectangle().fill(appearance.subtleSurface)
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .overlay { Image(uiImage: item.image).resizable().scaledToFill() }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                Text(item.prompt)
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("story.imageGallery.item.\(item.id.uuidString)")
    }
}

@MainActor
private struct StoryGalleryDetailSheet: View {
    let item: StoryGeneratedImageGalleryStore.Item
    let appearance: LibraryAppearance
    let defaultWorldGenre: StoryWorldGenre

    @ObservedObject private var styleStore = StoryImageStyleObservableStore.shared
    @State private var selectedStyleID: String
    @State private var draftPrompt: String
    @State private var isPresentingStyleManager = false
    @State private var isPresentingVisualManager = false
    @State private var visualSheets: [StoryCharacterVisualSheet] = []
    @State private var worldVisualProfile = StoryWorldVisualProfile()
    @State private var isRegenerating = false
    @State private var errorMessage: String?
    @State private var generateTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    init(
        item: StoryGeneratedImageGalleryStore.Item,
        appearance: LibraryAppearance,
        defaultWorldGenre: StoryWorldGenre = .general
    ) {
        self.item = item
        self.appearance = appearance
        self.defaultWorldGenre = defaultWorldGenre
        let parsed = StoryImageStyleObservableStore.splitExistingPrompt(
            item.prompt,
            presets: StoryImageStyleStore.allPresets()
        )
        _selectedStyleID = State(initialValue: parsed.styleID)
        _draftPrompt = State(initialValue: parsed.basePrompt)
    }

    private var activeStyle: StoryImageStylePreset {
        styleStore.preset(for: selectedStyleID)
    }

    private var consistencyResult: StoryVisualConsistencyResult {
        guard !visualSheets.isEmpty else {
            return StoryVisualConsistencyResult(prompt: draftPrompt, appliedNames: [], sceneAdaptedNames: [])
        }
        return StoryCharacterVisualStore.applyConsistencyDetailed(to: draftPrompt, sheets: visualSheets)
    }

    private var worldAnchoredResult: (prompt: String, appliedLabel: String?) {
        StoryWorldVisualStore.applyWorldAnchor(
            to: consistencyResult.prompt,
            genre: defaultWorldGenre,
            profile: worldVisualProfile
        )
    }

    private var composedPromptPreview: String {
        StoryImageStylePreset.composePrompt(base: worldAnchoredResult.prompt, style: activeStyle)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    StoryViewableIllustration(image: item.image, cornerRadius: 14,
                                              openAccessibilityID: "story.imageGallery.detail.open")

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: "paintpalette")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .accessibilityHidden(true)
                            Text("画风预设")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.foreground)
                            Spacer(minLength: 4)
                            Text(activeStyle.name)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                        }

                        StoryImageStyleStrip(
                            selectedStyleID: activeStyle.id,
                            foreground: appearance.foreground,
                            secondary: appearance.secondary,
                            accent: appearance.accent,
                            accentSoft: appearance.accentSoft,
                            surface: appearance.surface,
                            edge: appearance.edge,
                            isDark: appearance.isDarkSurface,
                            disabled: isRegenerating,
                            onSelect: { picked in
                                selectedStyleID = picked.id
                            },
                            onManage: {
                                isPresentingStyleManager = true
                            }
                        )

                        Text("提示词微调")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.foreground)

                        TextField("", text: $draftPrompt, axis: .vertical)
                            .font(.caption)
                            .foregroundStyle(appearance.foreground)
                            .lineLimit(3...6)
                            .padding(10)
                            .background(appearance.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                                    .allowsHitTesting(false)
                            }
                            .accessibilityIdentifier("story.imageGallery.detail.promptField")

                        if let sid = item.sessionID {
                            HStack(spacing: 8) {
                                if let worldLabel = worldAnchoredResult.appliedLabel {
                                    Label("世界观：\(worldLabel)", systemImage: "globe.asia.australia")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(appearance.accent)
                                        .lineLimit(1)
                                }
                                if !consistencyResult.appliedNames.isEmpty {
                                    Label(
                                        "形象：\(consistencyResult.appliedNames.joined(separator: " / "))",
                                        systemImage: "person.2.crop.square.stack"
                                    )
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(appearance.accent)
                                    .lineLimit(1)
                                } else if worldAnchoredResult.appliedLabel == nil {
                                    Text("配置世界观与角色形象，保持辨识度并贴合原著")
                                        .font(.caption2)
                                        .foregroundStyle(appearance.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Button("世界观与形象") {
                                    _ = sid
                                    isPresentingVisualManager = true
                                }
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(appearance.accentSoft, in: Capsule())
                                .buttonStyle(.plain)
                            }
                        }

                        if !activeStyle.promptTokens.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || !consistencyResult.appliedNames.isEmpty
                            || worldAnchoredResult.appliedLabel != nil {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("最终发送提示词（含世界观、角色形象与画风）")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(appearance.secondary)
                                Text(composedPromptPreview)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(appearance.secondary.opacity(0.9))
                                    .lineLimit(4)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(appearance.subtleSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.caption2)
                                .foregroundStyle(appearance.sealAccent)
                        }

                        Button {
                            regenerate()
                        } label: {
                            HStack(spacing: 6) {
                                if isRegenerating {
                                    ProgressView()
                                        .tint(appearance.accent)
                                        .scaleEffect(0.8)
                                } else {
                                    Image(systemName: "sparkles")
                                }
                                Text(isRegenerating ? "正在重绘…" : "按「\(activeStyle.name)」微调重绘")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(appearance.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(isRegenerating || draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("story.imageGallery.detail.regenerate")
                    }
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .background(appearance.page.ignoresSafeArea())
            .navigationTitle("插画详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                }
            }
        }
        .sheet(isPresented: $isPresentingStyleManager) {
            StoryImageStylePickerSheet(
                appearance: appearance,
                mode: .localOverride(selectedID: activeStyle.id) { picked in
                    selectedStyleID = picked.id
                }
            )
        }
        .sheet(isPresented: $isPresentingVisualManager) {
            if let sid = item.sessionID {
                StoryCharacterVisualManagerSheet(
                    sessionID: sid,
                    protagonistName: nil,
                    appearance: appearance,
                    seedPrompt: draftPrompt,
                    defaultWorldGenre: defaultWorldGenre
                )
            }
        }
        .onAppear {
            if let sid = item.sessionID {
                visualSheets = StoryCharacterVisualStore.load(sessionID: sid)
                worldVisualProfile = StoryWorldVisualStore.load(sessionID: sid)
            }
        }
        .onChange(of: isPresentingVisualManager) { presented in
            if !presented, let sid = item.sessionID {
                visualSheets = StoryCharacterVisualStore.load(sessionID: sid)
                worldVisualProfile = StoryWorldVisualStore.load(sessionID: sid)
            }
        }
        .onDisappear {
            generateTask?.cancel()
            generateTask = nil
        }
    }

    private func regenerate() {
        let trimmed = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isRegenerating else { return }
        let sceneContext = StoryCharacterVisualStore.resolveSceneVisualContext(for: trimmed, sheets: visualSheets)
        let consistency = sceneContext.consistency
        let worldAnchored = StoryWorldVisualStore.applyWorldAnchor(
            to: consistency.prompt,
            genre: defaultWorldGenre,
            profile: worldVisualProfile
        )
        let finalPrompt = StoryImageStylePreset.composePrompt(base: worldAnchored.prompt, style: activeStyle)
        errorMessage = nil
        guard let config = try? StoryImageModelVault.load() else {
            errorMessage = "尚未配置生图模型，请先在「模型配置」中填写生图模型。"
            return
        }
        isRegenerating = true
        generateTask?.cancel()
        generateTask = Task { @MainActor in
            defer {
                isRegenerating = false
                generateTask = nil
            }
            do {
                let data = try await StoryImageGenerator.generate(
                    prompt: finalPrompt,
                    referenceImagePaths: sceneContext.referenceImagePaths,
                    referenceImageData: [],
                    configuration: config
                )
                guard !Task.isCancelled else { return }
                guard let image = UIImage(data: data) else {
                    errorMessage = "返回的图片数据无法解码。"
                    return
                }
                StoryGeneratedImageGalleryStore.shared.update(id: item.id, prompt: finalPrompt, image: image)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = "重绘失败：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Inline Image Guidance & Illustration Director Settings Card

@MainActor
struct StoryInlineImageGuidanceSettingsCard: View {
    let appearance: LibraryAppearance
    var accessibilityPrefix: String = "story.settings.inlineImageGuidance"
    var showsDirectorToggle = true

    @State private var selectedMode: StoryInlineImageGuidance.Mode = StoryInlineImageGuidance.mode()
    @State private var selectedBatchMode: StoryIllustrationBatchMode = StoryInlineImageGuidance.batchMode()
    @State private var maxImagesPerTurn: Int = StoryInlineImageGuidance.count()
    @State private var customPromptText: String = StoryInlineImageGuidance.prompt()
    @State private var autoIllustrate: Bool = StoryInlineImageGuidance.autoIllustrate()
    @AppStorage(StoryInlineImageGuidance.reuseSceneReferenceKey) private var reuseSceneReference = false
    @State private var sendReferenceImages: Bool = StoryInlineImageGuidance.sendReferenceImages()
    @State private var includeSceneFacts: Bool = StoryInlineImageGuidance.includeSceneFacts()
    @State private var isPromptEditorExpanded = false
    @State private var isPresentingStylePicker = false
    @ObservedObject private var imageStyleStore = StoryImageStyleObservableStore.shared
    @AppStorage(StoryInlineImageGuidance.directorFollowChatKey) private var directorFollowChat = false

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.92) : Color.white
    }

    private var modeChoices: [(mode: StoryInlineImageGuidance.Mode, label: String)] {
        [
            (.off, "关闭"),
            (.inline, "主模型直出 · 推荐"),
            (.directorAPI, "独立画面提炼 API")
        ]
    }

    private var isUsingCustomPrompt: Bool {
        customPromptText.trimmingCharacters(in: .whitespacesAndNewlines)
            != StoryInlineImageGuidance.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("文中自动插图引导 · 预设优先")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    Text("预设/角色卡/工具自带生图时自动让位给预设，不冲突、不重复出图。")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 6) {
                ForEach(modeChoices, id: \.mode.rawValue) { item in
                    let isSelected = selectedMode == item.mode
                    Button {
                        StoryHaptics.selection()
                        selectedMode = item.mode
                        UserDefaults.standard.set(item.mode.rawValue, forKey: StoryInlineImageGuidance.modeKey)
                    } label: {
                        Text(item.label)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isSelected ? primaryButtonForeground : appearance.foreground)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .padding(.horizontal, 6)
                            .background(
                                isSelected ? appearance.accent : appearance.subtleSurface,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? appearance.accent : appearance.edge.opacity(0.65),
                                        lineWidth: 0.7
                                    )
                                    .allowsHitTesting(false)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("\(accessibilityPrefix).mode.\(item.mode.rawValue)")
                }
            }

            if selectedMode != .off {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("每回合生图数量")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        Spacer(minLength: 4)
                        Text("最多 \(maxImagesPerTurn) 张")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(appearance.secondary)
                    }
                    HStack(spacing: 6) {
                        ForEach(1...4, id: \.self) { count in
                            let isSelected = maxImagesPerTurn == count
                            Button {
                                StoryHaptics.selection()
                                maxImagesPerTurn = count
                                UserDefaults.standard.set(count, forKey: StoryInlineImageGuidance.countKey)
                            } label: {
                                Text("\(count) 张")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(isSelected ? primaryButtonForeground : appearance.foreground)
                                    .frame(maxWidth: .infinity, minHeight: 30)
                                    .background(
                                        isSelected ? appearance.accent : appearance.subtleSurface,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("\(accessibilityPrefix).count.\(count)")
                        }
                    }

                    HStack(spacing: 6) {
                        Text("出图方式")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        Spacer(minLength: 4)
                        Text(selectedBatchMode == .sequential ? (reuseSceneReference ? "可沿用上一场景" : "不发送上一场景") : "独立并发更快")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                    }
                    HStack(spacing: 6) {
                        ForEach(StoryIllustrationBatchMode.allCases, id: \.rawValue) { batch in
                            let isSelected = selectedBatchMode == batch
                            Button {
                                StoryHaptics.selection()
                                selectedBatchMode = batch
                                StoryInlineImageGuidance.setBatchMode(batch)
                            } label: {
                                Text(batch == .concurrent ? "独立并发" : "顺序绘制")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(isSelected ? primaryButtonForeground : appearance.foreground)
                                    .frame(maxWidth: .infinity, minHeight: 30)
                                    .background(
                                        isSelected ? appearance.accent : appearance.subtleSurface,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("\(accessibilityPrefix).batch.\(batch.rawValue)")
                        }
                    }

                    if selectedBatchMode == .sequential {
                        Toggle(isOn: $reuseSceneReference) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("无角色参考时沿用上一场景构图")
                                Text("开启后会把本局上一张场景图发送给绘图服务。")
                                    .foregroundStyle(appearance.secondary)
                            }
                            .font(.caption)
                        }
                        .tint(appearance.accent)
                        .accessibilityIdentifier("\(accessibilityPrefix).reuseSceneReference")
                    }
                    if showsDirectorToggle {
                        Toggle(isOn: $autoIllustrate) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("回合后自动正文配图").font(.caption.weight(.medium))
                                Text("关闭后可随时在每幕底部手动配图。")
                                    .font(.caption2).foregroundStyle(appearance.secondary)
                            }
                        }
                        .tint(appearance.accent)
                        .onChange(of: autoIllustrate) { StoryInlineImageGuidance.setAutoIllustrate($0) }
                        .accessibilityIdentifier("\(accessibilityPrefix).autoIllustrate")
                    }

                    Toggle(isOn: $sendReferenceImages) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("发送角色定妆照参考图")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(appearance.foreground)
                            Text("生图时自动附带画面中出现角色的定妆照，保持人物长相一致")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                        }
                    }
                    .tint(appearance.accent)
                    .onChange(of: sendReferenceImages) { newValue in
                        StoryInlineImageGuidance.setSendReferenceImages(newValue)
                    }
                    .accessibilityIdentifier("\(accessibilityPrefix).sendRefImages")

                    Toggle(isOn: $includeSceneFacts) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("附带最近剧情画面事实")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(appearance.foreground)
                            Text("提炼锚点提示词时结合当前场景与状态，画面更贴合剧情")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                        }
                    }
                    .tint(appearance.accent)
                    .onChange(of: includeSceneFacts) { newValue in
                        StoryInlineImageGuidance.setIncludeSceneFacts(newValue)
                    }
                    .accessibilityIdentifier("\(accessibilityPrefix).includeFacts")

                    if selectedMode == .directorAPI {
                        Toggle(isOn: $directorFollowChat) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("无摘要模型时允许跟随主对话模型")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(appearance.foreground)
                                Text("默认仅使用「摘要 / 任务模型」；开启后未配摘要模型时将复用主对话模型提炼插图。")
                                    .font(.caption2)
                                    .foregroundStyle(appearance.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .tint(appearance.accent)
                        .accessibilityIdentifier("\(accessibilityPrefix).directorFollowChat")
                    }

                    Button {
                        StoryHaptics.selection()
                        isPresentingStylePicker = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "paintpalette")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .accessibilityHidden(true)
                            Text("生图主画风：\(imageStyleStore.selectedPreset.name)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(appearance.foreground)
                            Spacer(minLength: 4)
                            Text("切换")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(appearance.subtleSurface.opacity(0.72), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("\(accessibilityPrefix).stylePicker")
                }
            }

            if selectedMode != .off {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        StoryHaptics.selection()
                        isPromptEditorExpanded.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "text.alignleft")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .accessibilityHidden(true)
                            Text(isUsingCustomPrompt ? "插图引导提示词（已自定义）" : "插图引导提示词（默认）")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(appearance.foreground)
                            Spacer(minLength: 4)
                            Image(systemName: isPromptEditorExpanded ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("\(accessibilityPrefix).promptToggle")

                    if isPromptEditorExpanded {
                        TextEditor(text: $customPromptText)
                            .font(.caption)
                            .foregroundStyle(appearance.foreground)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 88, maxHeight: 140)
                            .padding(8)
                            .background(appearance.subtleSurface.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.7)
                                    .allowsHitTesting(false)
                            }
                            .onChange(of: customPromptText) { newValue in
                                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                if trimmed.isEmpty || trimmed == StoryInlineImageGuidance.instruction.trimmingCharacters(in: .whitespacesAndNewlines) {
                                    UserDefaults.standard.removeObject(forKey: StoryInlineImageGuidance.promptKey)
                                } else {
                                    UserDefaults.standard.set(newValue, forKey: StoryInlineImageGuidance.promptKey)
                                }
                            }
                            .accessibilityIdentifier("\(accessibilityPrefix).promptEditor")

                        HStack {
                            Text("支持自定义画面偏好与风格要求")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                            Spacer(minLength: 8)
                            Button("恢复默认") {
                                StoryHaptics.selection()
                                UserDefaults.standard.removeObject(forKey: StoryInlineImageGuidance.promptKey)
                                customPromptText = StoryInlineImageGuidance.instruction
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .disabled(!isUsingCustomPrompt)
                            .opacity(isUsingCustomPrompt ? 1 : 0.45)
                            .accessibilityIdentifier("\(accessibilityPrefix).resetPrompt")
                        }
                    }
                }
            }
        }
        .onAppear {
            selectedMode = StoryInlineImageGuidance.mode()
            selectedBatchMode = StoryInlineImageGuidance.batchMode()
            maxImagesPerTurn = StoryInlineImageGuidance.count()
            customPromptText = StoryInlineImageGuidance.prompt()
            autoIllustrate = StoryInlineImageGuidance.autoIllustrate()
            sendReferenceImages = StoryInlineImageGuidance.sendReferenceImages()
            includeSceneFacts = StoryInlineImageGuidance.includeSceneFacts()
            imageStyleStore.reload()
        }
        .sheet(isPresented: $isPresentingStylePicker) {
            StoryImageStylePickerSheet(appearance: appearance)
        }
        .accessibilityIdentifier(accessibilityPrefix)
    }
}
