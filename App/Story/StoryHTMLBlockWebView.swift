import Combine
import Foundation
import ReaderDomain
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import WebKit

// MARK: - STscript Bridge Request

enum StorySTscriptBridgeRequest: Equatable, Sendable {
    case command(StorySTscriptCommand, inlineChoice: StoryInlineDraftChoice? = nil, acknowledgesVariableWrite: Bool = false)
    case messageVariables(StoryInlineMessageChange)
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

    enum WriteError: Error { case invalidPath, invalidContainer, invalidIndex }

    static func write(_ value: String?, at path: String, in variables: inout [String: String]) throws {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WriteError.invalidPath }
        let keys = trimmed.components(separatedBy: ".")
        // The read path prefers an existing literal name, even if it contains dots.
        guard variables[trimmed] == nil, keys.count > 1,
              let rootKey = keys.first, !keys.contains(where: { $0.isEmpty }) else {
            variables[trimmed] = value
            return
        }

        let rootExisting = variables[rootKey].flatMap(parseJSONFragment)
        if variables[rootKey] != nil && rootExisting == nil {
            if value == nil { return }
            throw WriteError.invalidContainer
        }
        var trail: [(Any?, String)] = []
        var cursor: Any? = rootExisting
        for key in keys.dropFirst() {
            trail.append((cursor, key))
            if let array = cursor as? [Any] {
                guard let index = Int(key), index >= 0, index <= array.count else {
                    if value == nil { return }
                    throw WriteError.invalidIndex
                }
                cursor = index == array.count ? nil : array[index]
            } else if let dict = cursor as? [String: Any] {
                cursor = dict[key]
            } else if cursor == nil || cursor is NSNull {
                cursor = nil
            } else {
                if value == nil { return }
                throw WriteError.invalidContainer
            }
        }

        // Deleting an absent path never creates a parent. Array deletion
        // preserves sibling indices. Only a contiguous append can grow a list.
        guard value != nil || cursor != nil else { return }
        var updated: Any? = value.map { parseJSONFragment($0) ?? $0 }
        for (parent, key) in trail.reversed() {
            if var array = parent as? [Any], let index = Int(key) {
                if index == array.count { array.append(updated ?? NSNull()) }
                else { array[index] = updated ?? NSNull() }
                updated = array
            } else {
                var object = parent as? [String: Any] ?? [:]
                object[key] = updated
                updated = object
            }
        }
        guard let updated, let encoded = stringifyJSONValue(updated) else { throw WriteError.invalidContainer }
        variables[rootKey] = encoded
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

struct StoryHTMLStyleTokens: Hashable, Sendable {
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
          }
          #__yj_root > [data-yj-inline-prose] {
            white-space: pre-wrap;
            line-height: 1.65;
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

    // A paragraph follows the outer reader up to the existing resize safety
    // bound. Independent applications keep their own smaller scroll viewport.
    static let maximumAutomaticHeight = 20_000
    static let heightObserverUserScript: String = """
    (function() {
      if (window.__yjHeightInstalled) return;
      window.__yjHeightInstalled = true;
      // An isolated fragment cannot see a delegated click handler from the
      // original chat. Supply only the local, explicitly marked disclosure.
      // Authored controls and scripts always keep their own event handling.
      var container = document.getElementById('__yj_root');
      var prose = container && container.querySelector && container.querySelector(':scope > [data-yj-inline-prose]');
      if (prose && !prose.querySelector('script,[onclick],[onpointerdown],[onmousedown],[ontouchstart]')) {
        function transparent(color) {
          return color === 'transparent' || (color.startsWith('rgba(') && color.endsWith(', 0)')) || color.endsWith(' / 0)');
        }
        prose.querySelectorAll('span[role="button"][aria-expanded="false"]:not([aria-controls])').forEach(function(button) {
          if (button.childElementCount || button.onclick || button.closest('[hidden],[inert],[aria-hidden=true]')) return;
          var style = getComputedStyle(button);
          if (!transparent(style.color)) return;
          var hint = button.getAttribute('aria-label') || button.title || '展开隐藏文字';
          var original = button.style.cssText;
          var shade = transparent(style.backgroundColor);
          // A transparent text node is still discoverable by screen readers.
          // Keep its width, but expose only the control's name until opened.
          var body = document.createElement('span');
          while (button.firstChild) body.appendChild(button.firstChild);
          button.appendChild(body);
          if (!button.hasAttribute('tabindex')) button.tabIndex = 0;
          function display(open) {
            button.setAttribute('aria-expanded', String(open));
            body.setAttribute('aria-hidden', String(!open));
            body.style.visibility = open ? '' : 'hidden';
            button.style.cssText = original;
            if (open) {
              button.style.setProperty('color', 'inherit', 'important');
              button.removeAttribute('aria-label');
            } else {
              button.setAttribute('aria-label', hint);
              if (shade) button.style.backgroundColor = 'rgba(128,128,128,0.35)';
            }
          }
          function toggle(event) {
            if (!event.isTrusted || event.defaultPrevented || button.onclick) return;
            if (event.type === 'keydown') {
              if (event.repeat || (event.key !== 'Enter' && event.key !== ' ')) return;
              event.preventDefault();
            }
            display(button.getAttribute('aria-expanded') !== 'true');
          }
          display(false);
          button.addEventListener('click', toggle);
          button.addEventListener('keydown', toggle);
        });
      }
      var scheduled = false;
      var debounceTimer = null;
      var lastSent = -1;
      var requestedHeight = null;
      var needsEnvelope = false;
      var ignoredTags = {
        SCRIPT: true, STYLE: true, LINK: true, META: true,
        NOSCRIPT: true, TEMPLATE: true, TITLE: true, BASE: true
      };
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
            if (ignoredTags[node.tagName]) continue;
            var ncs = null;
            try { ncs = window.getComputedStyle(node); } catch (_) {}
            if (ncs && ncs.display === 'none') continue;
            var rect = node.getBoundingClientRect();
            if (rect.width === 0 && rect.height === 0 && node.children.length === 0) continue;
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
      function sendHeight(rounded, threshold) {
        if (lastSent < 0 || Math.abs(rounded - lastSent) >= threshold) {
          lastSent = rounded;
          try { window.webkit.messageHandlers.yjHeight.postMessage(rounded); } catch (_) {}
        }
      }
      function measure() {
        scheduled = false;
        if (requestedHeight !== null) {
          sendHeight(requestedHeight, 1);
          requestedHeight = null;
          if (needsEnvelope) schedule();
          return;
        }
        needsEnvelope = false;
        var root = document.getElementById('__yj_root');
        var h = 0;
        if (root) {
          var rootRect = root.getBoundingClientRect();
          var envelope = measureEnvelope(root);
          h = Math.max(Math.ceil(rootRect.height || 0), envelope);
        } else if (document.body) {
          h = measureEnvelope(document.body);
        }
        if (isFinite(h) && h > 0) sendHeight(Math.ceil(h), 2);
      }
      function scheduleImmediate() {
        if (!scheduled) {
          scheduled = true;
          requestAnimationFrame(measure);
        }
      }
      function schedule() {
        needsEnvelope = true;
        if (scheduled) return;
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
      window.__yjMeasureHeight = function(force) {
        if (force === true) {
          // The native handler can miss posts while this DOM is in the LRU.
          lastSent = -1;
          if (debounceTimer) clearTimeout(debounceTimer);
          debounceTimer = null;
        }
        schedule();
      };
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
              if (ignoredTags[child.tagName]) continue;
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
              if (mutations[i].type === 'childList' && mutations[i].target === document.body) {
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
            if (isFinite(requested) && requested > 0 && requested <= \(maximumAutomaticHeight)) {
              requestedHeight = Math.ceil(requested);
              scheduleImmediate();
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
      try {
        var isInlineCard = function() {
          var docEl = document.documentElement;
          return !docEl || docEl.scrollHeight <= (window.innerHeight || 0) + 4;
        };
        var origScrollIntoView = Element.prototype.scrollIntoView;
        if (origScrollIntoView) {
          Element.prototype.scrollIntoView = function() {
            if (isInlineCard()) return;
            return origScrollIntoView.apply(this, arguments);
          };
        }
        var origScrollTo = window.scrollTo;
        window.scrollTo = function() {
          if (isInlineCard()) return;
          return origScrollTo.apply(window, arguments);
        };
      } catch (_) {}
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
        latestFloor: Int = 0,
        chatContext: String = "{}"
    ) -> String {
        let initialTheme = isDark ? "dark" : "light"
        let initialChatJSON = enabled ? safeJSONObjectLiteral(initialChatVars) : "{}"
        let initialGlobalJSON = enabled ? safeJSONObjectLiteral(initialGlobalVars) : "{}"
        let initialFloorValue = enabled ? latestFloor : 0
        let contextPayload = enabled ? chatContext : "{}"
        let invokeBody: String
        if enabled {
            invokeBody = """
              var nextId = 1;
              var pending = Object.create(null);
              var lastUserActionTs = 0;
              function markUserAction(e) { if (e && e.isTrusted) lastUserActionTs = Date.now(); }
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
              window.__yjReleaseInline = function(mount) {
                if (window.__yjInlineMount !== mount) return;
                window.__yjInlineMount = null;
                lastUserActionTs = 0;
                inputWrite = null;
                for (const id of Object.keys(pending)) {
                  window.__yjResolveSTscript(id, '', '页面已离开，未收到操作回执。请核对保存结果。');
                }
              };
              function invokeSTscript(command, input) {
                var text = (command == null) ? '' : String(command).trim();
                if (!text) return Promise.resolve('');
                if (!window.__yjInlineMount) return Promise.reject(new Error('页面未挂载，未执行操作。'));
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
                      mount: window.__yjInlineMount,
                      id: id,
                      command: text,
                      userTriggered: activated,
                      form: input || null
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
          var context = \(contextPayload);
          // The native projection has already removed unheard messages and
          // inactive swipes. Never ask a second bridge for an unfiltered chat.
          function bindCardRow(row) {
            var restricted = row.is_hearing_projection || row.is_system;
            var swipe = !restricted && Number.isSafeInteger(row.swipe_id) && row.swipe_id >= 0 ? row.swipe_id : 0;
            var data = !restricted && isRecord(row.data) ? row.data : {};
            row.swipe_id = swipe;
            if (restricted) row.extra = {};
            row.variables = [];
            row.variables[swipe] = data;
            Object.defineProperty(row, 'data', {enumerable:true, configurable:true,
              get:function() { return this.variables[swipe]; },
              set:function(value) { this.variables[swipe] = value; }});
            return row;
          }
          function isRecord(value) { return value && typeof value === 'object' && !Array.isArray(value); }
          function clone(value) { return JSON.parse(JSON.stringify(value)); }
          function messageData(row) {
            return row && !row.is_hearing_projection && !row.is_system && isRecord(row.data) ? clone(row.data) : {};
          }
          function messageAt(opts) {
            var token = String(opts?.message_id ?? opts?.id ?? 'latest').trim().toLowerCase();
            var index = token === 'last' || token === 'latest' ? -1 : /^-?\\d+$/.test(token) ? Number(token) : NaN;
            return Number.isSafeInteger(index) ? context.chat?.at(index) : undefined;
          }
          if (Array.isArray(context.chat)) context.chat.forEach(bindCardRow);
          var currentLatestFloor = Array.isArray(context.chat) ? context.chat.length-1 : \(initialFloorValue);
          window.__yjReplaceChat = function(chat) {
            if (!bridgeEnabled || !Array.isArray(chat)) return;
            var current = context.chat?.[context.current];
            if (current?.turn_id) context.current = chat.findIndex(row =>
              row.turn_id === current.turn_id && !!row.is_user === !!current.is_user);
            chat.forEach(bindCardRow);
            context.chat = chat;
            currentLatestFloor = chat.length-1;
          };
          function currentMessageID() {
            return bridgeEnabled ? (typeof context.current === 'number' ? context.current : currentLatestFloor) : 0;
          }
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
            return JSON.stringify(clean);
          }
          function quoteValue(value) { return JSON.stringify(stringifyValue(value)); }
          var startupArgs = new Map();
          var startupNames = new Set(['app_initialized', 'app_ready']);
          function eventKey(name) {
            if (name === 'chat_id_changed') return 'chat_changed';
            if (name === 'GENERATION_AFTER_COMMANDS') return 'generation_after_commands';
            return name == null ? '' : String(name);
          }
          function dispatchNow(fn,args) {
            try { Promise.resolve(fn.apply(eventSource,args)).catch(function() {}); }
            catch (_) {}
          }
          async function deliverEvent(name, args) {
            const mount = window.__yjInlineMount;
            var handlers = (eventListeners[eventKey(name)] || []).slice();
            for (var i = 0; i < handlers.length; i++) {
              if (bridgeEnabled && (!mount || window.__yjInlineMount !== mount)) return;
              try { await handlers[i].apply(eventSource, args); } catch (_) {}
            }
          }
          window.__yjReceiveHostEvent = function(name, args) {
            if (bridgeEnabled && !startupNames.has(name)) return deliverEvent(name, Array.isArray(args) ? args : []);
          };
          function relayCardEvent(eventName,args) {
            if (!bridgeEnabled || !window.__yjInlineMount || !eventName || eventName === 'variables_updated' || startupNames.has(eventName)) return;
            try {
              window.webkit.messageHandlers.\(StorySandboxedWKWebView.stscriptMessageName).postMessage({
                mount: window.__yjInlineMount, id: 0, relayEvent: eventKey(eventName), args: args
              });
            } catch (_) {}
          }
          async function emitEvent(eventName,...args) {
            const mount = window.__yjInlineMount;
            await deliverEvent(eventName, args);
            if (mount === window.__yjInlineMount) relayCardEvent(eventName,args);
          }
          function emitNow(eventName,...args) {
            var list=(eventListeners[eventKey(eventName)] || []).slice();
            list.forEach(function(fn) { dispatchNow(fn,args); });
            relayCardEvent(eventName,args);
          }
          function register(name,fn,mode) {
            var key=eventKey(name);
            function noop() {}
            noop.stop=noop.unsubscribe=noop;
            if (!key || typeof fn !== 'function') return noop;
            var list=eventListeners[key] || (eventListeners[key]=[]);
            var moving=mode==='first' || mode==='last';
            var existing=list.find(function(item) {
              return item.listener===fn && (moving || item.once===(mode==='once'));
            });
            if(existing) {
              if(moving) {
                list.splice(list.indexOf(existing),1);
                if(mode==='first')list.unshift(existing);else list.push(existing);
              }
              return existing.stop;
            }
            var called=false;
            function invoke(...args) {
              if(mode==='once') {
                if(called)return;
                called=true;
                stop();
              }
              return fn.apply(eventSource,args);
            }
            function stop() {
              var index=list.indexOf(invoke);
              if(index>=0)list.splice(index,1);
            }
            invoke.listener=fn;
            invoke.once=mode==='once';
            invoke.stop=stop.stop=stop.unsubscribe=stop;
            if(mode==='first')list.unshift(invoke);else list.push(invoke);
            if(startupNames.has(key) && startupArgs.has(key))dispatchNow(invoke,startupArgs.get(key));
            return stop;
          }
          function onEvent(name,fn) { return register(name,fn,'on'); }
          function onceEvent(name,fn) { return register(name,fn,'once'); }
          function firstEvent(name,fn) { return register(name,fn,'first'); }
          function lastEvent(name,fn) { return register(name,fn,'last'); }
          function offEvent(name,fn) {
            var key=eventKey(name), list=eventListeners[key];
            if (!list) return;
            if (fn==null) {
              delete eventListeners[key];
              return;
            }
            list.slice().forEach(function(item) { if(item===fn || item.listener===fn)item.stop(); });
          }
          var eventSource = {events:eventListeners, on:onEvent, once:onceEvent, off:offEvent,
            autoFireLastArgs:startupArgs,autoFireAfterEmit:startupNames,
            makeFirst:firstEvent,makeLast:lastEvent,removeListener:offEvent,emit:emitEvent,emitAndWait:emitNow};
          function executeSlashCommandsWithOptions(command) {
            return invokeSTscript(command).then(function(pipe) {
              return {pipe:pipe, isError:false, isAborted:false};
            }, function(err) {
              return {pipe:'', isError:true, isAborted:false, errorMessage:String(err)};
            });
          }
          function copyMap(map) {
            return Object.fromEntries(Object.keys(map || {}).map(function(key) { return [key, hydrateValue(map[key])]; }));
          }
          function hasItem(object,key) {
            return object != null && Object.prototype.hasOwnProperty.call(object,key);
          }
          // Follow the same literal-first paths as StoryBranchVariableAccessor.
          // A global name is always literal. Nested edits use a detached root.
          function variableSlot(global, key, writing) {
            var map = global ? globalVars : localVars;
            var parts = key.split('.');
            if (global || hasItem(map,key) || parts.length === 1 || parts.includes('')) {
              return {map:map, root:key, value:map[key]};
            }
            var root = parts.shift();
            var parent = hasItem(map,root) ? parseJSONSafe(map[root], undefined) : null;
            if (parent === undefined && hasItem(map,root)) {
              if (writing) throw new Error('Invalid parent variable');
              return {};
            }
            var tree = parent ?? Object.create(null);
            parent = tree;
            for (var i=0; i<parts.length; i++) {
              var name = parts[i];
              if (typeof parent !== 'object' || parent == null) {
                if (writing) throw new Error('Invalid parent variable');
                return {};
              }
              if (Array.isArray(parent)) {
                var index = Number(name);
                if (!/^[+]?[0-9]+$/.test(name) || !Number.isInteger(index) || index > parent.length) {
                  if (writing) throw new Error('Invalid array index');
                  return {};
                }
                name = String(index);
              }
              var item = hasItem(parent,name) ? parent[name] : undefined;
              if (i === parts.length-1) return {
                map:map, root:root, tree:tree, parent:parent, field:name,
                value:item === undefined ? undefined : item === null ? 'null' : stringifyValue(item)
              };
              if (item == null) {
                if (!writing) return {};
                item = Object.create(null);
                Object.defineProperty(parent,name,{value:item,enumerable:true,configurable:true,writable:true});
              }
              parent = item;
            }
          }
          var variableWrites = new WeakMap();
          function commitVariable(global, key, next) {
            var slot = variableSlot(global,key,true);
            var map = slot.map, root = slot.root, remove = next === undefined, updated = next;
            if (slot.parent) {
              if (remove) delete slot.parent[slot.field];
              else Object.defineProperty(slot.parent,slot.field,{
                value:parseJSONSafe(next,next), enumerable:true, writable:true, configurable:true
              });
              updated = JSON.stringify(slot.tree);
            }
            // An empty assignment and a deletion both have an empty slash
            // result. Request a separate receipt so either can be rolled back.
            var entries = variableWrites.get(map);
            if (!entries) { entries = new Map(); variableWrites.set(map,entries); }
            var entry = entries.get(root);
            if (!entry) { entry = {saved:map[root], pending:[]}; entries.set(root,entry); }
            var change = {value:updated, accepted:null};
            entry.pending.push(change);
            if (updated === undefined) delete map[root]; else map[root] = updated;
            function finish(accepted) {
              change.accepted = accepted;
              while (entry.pending.length && entry.pending[0].accepted !== null) {
                var first = entry.pending.shift();
                if (first.accepted) entry.saved = first.value;
              }
              if (!entry.pending.length) entries.delete(root);
              // A native sync replaces the maps, so a late receipt never
              // changes the new branch snapshot.
              if (map === (global ? globalVars : localVars)) {
                var newest = entry.pending.findLast(function(c) { return c.accepted !== false; });
                var visible = newest ? newest.value : entry.saved;
                if (visible === undefined) delete map[root]; else map[root] = visible;
              }
              return accepted && !remove ? next : '';
            }
            var verb = remove ? (global ? '/flushglobalvar ' : '/flushvar ') : (global ? '/setglobalvar ' : '/setvar ');
            var command = verb + quoteKey(key) + (remove ? '' : ' ' + quoteValue(next));
            return invokeSTscript(command,{variableReceipt:true,mount:window.__yjInlineMount})
              .then(function(result) { return finish(result === 'ok'); },function() { return finish(false); });
          }
          // Legacy key snapshots stay enumerable. ST functions are live across
          // resyncs, and chatMetadata always contains just the variable data.
          function inlineVariableScope(global) {
            function source() { return global ? globalVars : localVars; }
            function has(key) {
              return bridgeEnabled && variableSlot(global,String(key).trim(),false).value !== undefined;
            }
            function get(key, args) {
              key = String(args?.key ?? key ?? '').trim();
              if (!bridgeEnabled) return '';
              var value = variableSlot(global,key,false).value;
              if (value === undefined) return '';
              if (args?.index !== undefined) {
                var container = hydrateValue(value), index = String(args.index);
                if (!container || typeof container !== 'object' || !Object.prototype.hasOwnProperty.call(container, index)) return '';
                value = container[index];
                if (typeof value === 'object') return JSON.stringify(value);
              }
              return value != null && String(value).trim() && Number.isFinite(Number(value)) ? Number(value) : value ?? '';
            }
            function set(key, value, args) {
              if (!bridgeEnabled) return '';
              key = String(key ?? '').trim();
              if (!key) throw new Error('Variable name required');
              var next = stringifyValue(value);
              if (args?.index !== undefined) {
                var index = String(args.index), numeric = /^(?:0|[1-9][0-9]*)$/.test(index);
                var owner = hydrateValue(variableSlot(global,key,false).value);
                if (owner == null || owner === '' || owner === 'null') owner = numeric ? [] : Object.create(null);
                if (typeof owner !== 'object' || (Array.isArray(owner) && (!numeric || Number(index) > owner.length))) {
                  throw new Error('Invalid collection or index');
                }
                var item = value;
                switch (args.as) {
                case 'number': case 'float': case 'int':
                  item = args.as === 'int' ? parseInt(value,10) : args.as === 'float' ? parseFloat(value) : Number(value);
                  if (!Number.isFinite(item)) throw new Error('Invalid number');
                  break;
                case 'bool': case 'boolean': item = /^(?:true|yes|on|1)$/i.test(value); break;
                case 'string': case 'str': item = String(value); break;
                case 'null': item = null; break;
                case 'list': case 'array': case 'object': case 'dict': case 'dictionary':
                  item = typeof value === 'string' ? JSON.parse(value) : value;
                  if (!item || typeof item !== 'object' || ((args.as === 'list' || args.as === 'array') && !Array.isArray(item))) {
                    throw new Error('Invalid collection');
                  }
                  break;
                }
                Object.defineProperty(owner, index, { configurable:true, enumerable:true, writable:true, value:item });
                next = JSON.stringify(owner);
              }
              commitVariable(global, key, next);
              return value;
            }
            function del(key) {
              key = String(key ?? '').trim();
              if (!key || !has(key)) return false;
              commitVariable(global, key, undefined);
              return true;
            }
            function add(key, value) {
              if (!bridgeEnabled) return '';
              var before = get(key), list = hydrateValue(before);
              if (Array.isArray(list)) { list.push(value); set(key, list); return list; }
              return set(key, Number.isFinite(Number(before)) && Number.isFinite(Number(value))
                ? Number(before) + Number(value) : String(before || '') + value);
            }
            var fields = bridgeEnabled ? copyMap(source()) : {};
            var methods = { get:get, set:set, del:del, has:has, add:add,
              inc:function(key) { return add(key,1); }, dec:function(key) { return add(key,-1); } };
            Object.keys(methods).forEach(function(key) {
              Object.defineProperty(fields, key, { configurable:true, enumerable:false, value:methods[key] });
            });
            return fields;
          }
          function scopeType(opts) {
            return String(typeof opts === 'string' ? opts : opts?.type ?? 'chat').toLowerCase();
          }
          function scopedValues(opts) {
            if (!bridgeEnabled) return {};
            switch (scopeType(opts)) {
              case 'message': return messageData(messageAt(opts));
              case 'chat': return copyMap(localVars);
              case 'global': return copyMap(globalVars);
              default: return {};
            }
          }
          function messageTarget(opts) {
            var row = messageAt(opts);
            if (!row?.turn_id || row.sequence === 0 || row.is_hearing_projection || row.is_system) return null;
            return {mount:window.__yjInlineMount, turn_id:row.turn_id, is_user:!!row.is_user,
              swipe_id:row.swipe_id, previous:messageData(row)};
          }
          function liveTarget(target) {
            if (!target || target.mount !== window.__yjInlineMount) return;
            return context.chat?.find(row => row.turn_id === target.turn_id && !!row.is_user === target.is_user
              && row.swipe_id === target.swipe_id && !row.is_hearing_projection && !row.is_system);
          }
          async function replaceMessage(target, values) {
            var row = liveTarget(target);
            if (!row || !isRecord(values)) throw new Error('Message is not editable');
            var previous = JSON.stringify(target.previous);
            if (JSON.stringify(row.data) !== previous) throw new Error('Message variables changed');
            var next = clone(values);
            if (JSON.stringify(next) === previous) return next;
            // This is a structured review of a saved message, never a slash
            // command or a collection of writes to the active branch.
            var result = await invokeSTscript('replaceMessageVariables', {...target, variables:next});
            if (result !== 'ok') throw new Error('Message variables were not saved');
            row = liveTarget(target);
            if (row && JSON.stringify(row.data) === previous) row.data = clone(next);
            return next;
          }
          function mergeFields(into, patch) {
            for (var [key, value] of Object.entries(patch)) {
              if (isRecord(value) && hasItem(into,key) && isRecord(into[key])) mergeFields(into[key],value);
              else Object.defineProperty(into,key,{value:clone(value),enumerable:true,writable:true,configurable:true});
            }
            return into;
          }
          function variableField(values,key,assign) {
            var parts = hasItem(values,key) ? [key] : String(key).split('.');
            var leaf = parts.pop(), row = values;
            for (var name of parts) {
              if (!hasItem(row,name) || !row[name] || typeof row[name] !== 'object') {
                if (!assign) return;
                Object.defineProperty(row,name,{value:{},enumerable:true,writable:true,configurable:true});
              }
              row = row[name];
            }
            if (assign) Object.defineProperty(row,leaf,{value:assign.value,enumerable:true,writable:true,configurable:true});
            return hasItem(row,leaf) ? row[leaf] : undefined;
          }
          function cardMessages(range,opts) {
            if (!bridgeEnabled || !Array.isArray(context.chat)) return [];
            var chat = context.chat, last = chat.length - 1;
            var token = String(range ?? '').trim().toLowerCase();
            var start = 0, end = last;
            if (token && token !== '*') {
              var parts = token.match(/^(-?\\d+|last)\\s*(?:-\\s*(-?\\d+|last))?$/);
              if (!parts) return [];
              var offset = i => i === 'last' ? last : Number(i) < 0 ? chat.length + Number(i) : Number(i);
              start = offset(parts[1]);
              end = offset(parts[2] ?? parts[1]);
              if (start > end) [start,end] = [end,start];
            }
            var results = [];
            for (var i = Math.max(0,start); i <= Math.min(end,last); i++) {
              var m = chat[i];
              if (!m) continue;
              var role = m.extra?.type === 'narrator' ? 'system' : m.role || (m.is_system ? 'system' : m.is_user ? 'user' : 'assistant');
              var hidden = !!(m.is_hidden ?? m.is_system);
              if (opts?.role && opts.role !== 'all' && opts.role !== role) continue;
              if (opts?.hide_state && opts.hide_state !== 'all' && (opts.hide_state === 'hidden') !== hidden) continue;
              var item = bindCardRow({...m,role:role,message_id:i,message:m.mes ?? m.message ?? '',is_hidden:hidden,
                data:messageData(m),extra:clone(m.extra || {})});
              item.swipes = [];
              item.swipes[item.swipe_id] = item.message;
              item.swipes_data = item.variables;
              if (opts?.include_swipes) {
                item.swipes_info = [];
                item.swipes_info[item.swipe_id] = item.extra;
              }
              results.push(item);
            }
            return results;
          }
          function substituteLocalMacros(text) {
            if (text == null) return '';
            var str = String(text);
            if (!bridgeEnabled) return str;
            return str.replace(/\\{\\{\\s*(getglobalvar|getvar|var|lastMessageId|messageId|user|char)(?:::([^}]+))?\\s*\\}\\}/gi, function(match, fn, arg) {
              var lower = String(fn || '').toLowerCase();
              if (lower === 'lastmessageid') return String(currentLatestFloor);
              if (lower === 'messageid') return String(currentMessageID());
              if (lower === 'user') return context.name1 || '';
              if (lower === 'char') return context.name2 || '';
              var key = String(arg == null ? '' : arg).trim();
              if (!key) return '';
              if (lower === 'getglobalvar') {
                return Object.prototype.hasOwnProperty.call(globalVars, key) ? String(globalVars[key]) : '';
              }
              return variableSlot(false,key,false).value ?? '';
            });
          }

          window.__yjSyncVariables = function(nextChat, nextGlobal, nextFloor, nextContext) {
            if (!bridgeEnabled) return;
            try {
              // The first document already received its maps at document start.
              // Notify listeners installed by the page without copying chat again.
              if (!arguments.length) {
                emitEvent('variables_updated', { chat: copyMap(localVars), global: copyMap(globalVars) });
                return;
              }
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
              if (nextContext) {
                context = nextContext;
                if (Array.isArray(context.chat)) context.chat.forEach(bindCardRow);
              }
              if (Array.isArray(context.chat)) currentLatestFloor = context.chat.length-1;
              else if (typeof nextFloor === 'number' && isFinite(nextFloor)) {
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
              return invokeSTscript('/getvar ' + k);
            },
            getVariable: function(key,opts) {
              return opts == null ? tavernHelper.getVar(key) : variableField(scopedValues(opts),key);
            },
            setVar: function(key, value) {
              if (!bridgeEnabled) return Promise.resolve('');
              var k = quoteKey(key);
              if (!k) return Promise.resolve('');
              return commitVariable(false,String(key).trim(),stringifyValue(value));
            },
            setVariable: function(key, value, opts) {
              if (!bridgeEnabled) return Promise.resolve('');
              var type = scopeType(opts);
              if (type === 'global') return tavernHelper.setGlobalVar(key,value);
              if (type === 'chat') return tavernHelper.setVar(key,value);
              if (type !== 'message') return Promise.reject(new Error('Variable scope unavailable on this card'));
              return tavernHelper.updateVariablesWith(function(draft) {
                variableField(draft,key,{value:value});
              },opts).then(function(saved) { return variableField(saved,key); });
            },
            getGlobalVar: function(key) {
              if (!bridgeEnabled) return Promise.resolve('');
              var k = quoteKey(key);
              if (!k) return Promise.resolve('');
              return invokeSTscript('/getglobalvar ' + k);
            },
            setGlobalVar: function(key, value) {
              if (!bridgeEnabled) return Promise.resolve('');
              var k = quoteKey(key);
              if (!k) return Promise.resolve('');
              return commitVariable(true,String(key).trim(),stringifyValue(value));
            },
            getVariables: scopedValues,
            replaceVariables: function(vars, opts) {
              if (!bridgeEnabled) return Promise.resolve({});
              var type = scopeType(opts);
              if (type === 'message') return replaceMessage(messageTarget(opts),vars);
              if (type !== 'chat' && type !== 'global') return Promise.reject(new Error('Variable scope unavailable on this card'));
              var useGlobal = type === 'global';
              if (!isRecord(vars)) return Promise.resolve(scopedValues(type));
              var keys = Object.keys(vars);
              var tasks = keys.map(function(k) {
                return useGlobal ? tavernHelper.setGlobalVar(k, vars[k]) : tavernHelper.setVar(k, vars[k]);
              });
              return Promise.all(tasks).then(function() {
                return useGlobal ? copyMap(globalVars) : copyMap(localVars);
              });
            },
            insertOrAssignVariables: function(vars, opts) {
              return tavernHelper.updateVariablesWith(draft => mergeFields(draft,vars),opts);
            },
            updateVariablesWith: async function(updater, opts) {
              if (!bridgeEnabled) return {};
              var type = scopeType(opts), mount = window.__yjInlineMount;
              var target = type === 'message' ? messageTarget(opts) : null;
              if (!target && type !== 'chat' && type !== 'global') throw new Error('Variable scope not editable on this card');
              var snapshot = target ? target.previous : scopedValues(type);
              if (typeof updater !== 'function') return snapshot;
              var draft = clone(snapshot), result = updater(draft);
              if (result && typeof result.then === 'function') result = await result;
              if (mount !== window.__yjInlineMount) throw new Error('Card was replaced');
              var next = isRecord(result) ? result : draft;
              if (target) return replaceMessage(target,next);
              var live = scopedValues(type), changed = Object.create(null);
              for (var key of Object.keys(next)) {
                var old = JSON.stringify(snapshot[key]);
                if (old === JSON.stringify(next[key])) continue;
                if (old !== JSON.stringify(live[key])) throw new Error('Variables changed');
                changed[key] = next[key];
              }
              return tavernHelper.replaceVariables(changed,type);
            },
            getLastMessageId: function() {
              return bridgeEnabled ? currentLatestFloor : 0;
            },
            getCurrentMessageId: currentMessageID,
            get this_message() {
              return {message_id:currentMessageID()};
            },
            getChatMessages: cardMessages,
            getLorebookEntries: function(name) {
              if (!bridgeEnabled) return Promise.resolve([]);
              var arg = (name == null || String(name).trim() === '') ? '' : ' ' + quoteValue(name);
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
              return invokeSTscript('/setlore ' + k + ' ' + quoteValue(content));
            },
            getPreset: function(name) {
              if (!bridgeEnabled) return Promise.resolve(null);
              var arg = (name == null || String(name).trim() === '') ? '' : ' ' + quoteValue(name);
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
            setInput: function(text) { return invokeSTscript('/setinput ' + quoteValue(text)); },
            appendInput: function(text) { return invokeSTscript('/appendinput ' + quoteValue(text)); },
            eventOn: onEvent,
            eventOnce: onceEvent,
            eventMakeFirst: firstEvent,
            eventMakeLast: lastEvent,
            eventClearEvent: function(name) { offEvent(name); },
            eventClearListener: function(fn) {
              if(typeof fn==='function')Object.keys(eventListeners).forEach(function(name){offEvent(name,fn);});
            },
            eventClearAll: function() { Object.keys(eventListeners).forEach(function(name){offEvent(name);}); },
            eventOff: offEvent,
            eventRemoveListener: offEvent,
            eventEmitAndWait: emitNow,
            eventEmit: emitEvent
          };
          window.TavernHelper = Object.assign(window.TavernHelper || {}, tavernHelper);
          Object.keys(tavernHelper).forEach(function(name) {
            if (typeof tavernHelper[name] === 'function' && !window[name]) window[name] = tavernHelper[name];
          });
          Object.defineProperty(window.TavernHelper,'this_message',{configurable:true,get:function(){return tavernHelper.this_message;}});
          window.executeSlashCommands = invokeSTscript;
          window.executeSlashCommandsWithOptions = executeSlashCommandsWithOptions;
          var stEventTypes = {
            MESSAGE_RECEIVED: 'message_received', MESSAGE_SENT: 'message_sent',
            CHAT_CHANGED: 'chat_id_changed', VARIABLES_UPDATED: 'variables_updated',
            GENERATION_AFTER_COMMANDS: 'GENERATION_AFTER_COMMANDS',
            GENERATION_STARTED: 'generation_started', GENERATION_ENDED: 'generation_ended',
            CHARACTER_MESSAGE_RENDERED: 'character_message_rendered', MESSAGE_SWIPED: 'message_swiped',
            MESSAGE_UPDATED: 'message_updated', MESSAGE_EDITED: 'message_edited', MESSAGE_DELETED: 'message_deleted',
            APP_INITIALIZED:'app_initialized', APP_READY: 'app_ready'
          };
          window.eventSource = eventSource;
          window.tavern_events = window.event_types = stEventTypes;

          var virtualTextarea = null;
          var virtualSendButton = null;
          var lastSyncedInput = '';
          var inputWrite = null;
          // Form events have no promise consumer. A detached editor returns
          // the same empty receipt as a dismissed draft, never a positive
          // acknowledgement. Explicit script callers still receive errors.
          function editorCommand(command, form) {
            const mount = window.__yjInlineMount;
            return invokeSTscript(command, form).catch(error => {
              if (!mount || mount !== window.__yjInlineMount) return '';
              throw error;
            });
          }
          function syncInput(nextVal) {
            var text = nextVal == null ? '' : String(nextVal);
            if (inputWrite && inputWrite.text === text) return inputWrite.result;
            var previous = lastSyncedInput;
            lastSyncedInput = text;
            // The setter, input, change and generate() can all describe the
            // same click. Share its one write, including its eventual reply.
            // A card may clear its own textarea first. That must not consume
            // the tap or clear a player's draft.
            var write = { text: text, result: text.trim()
              ? editorCommand('/setinput', { value: text, previous: previous, mount: window.__yjInlineMount }) : Promise.resolve('') };
            inputWrite = write;
            setTimeout(function() { if (inputWrite === write) inputWrite = null; }, 0);
            return write.result;
          }
          function submitVirtualInput() {
            var raw = virtualTextarea ? String(virtualTextarea.value) : lastSyncedInput;
            if (inputWrite && inputWrite.text === raw) return inputWrite.result;
            var val = raw.trim();
            return val ? editorCommand('/send ' + quoteValue(val)) : editorCommand('/trigger');
          }
          function ensureVirtualTavernDOM() {
            if (virtualTextarea && virtualSendButton) return;
            try {
              var protoDesc = Object.getOwnPropertyDescriptor(window.HTMLTextAreaElement && window.HTMLTextAreaElement.prototype, 'value');
              var ta = document.createElement('textarea');
              ta.id = 'send_textarea';
              ta.style.display = 'none';
              ta.setAttribute('aria-hidden', 'true');
              if (protoDesc && protoDesc.get && protoDesc.set) {
                Object.defineProperty(ta, 'value', {
                  configurable: true,
                  get: function() { return protoDesc.get.call(this); },
                  set: function(v) {
                    protoDesc.set.call(this, v == null ? '' : String(v));
                    syncInput(protoDesc.get.call(this));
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
              btn.addEventListener('click', submitVirtualInput);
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
              return {
                extensionSettings: stExtensionSettings,
                saveSettingsDebounced: saveSettingsNoop,
                chat: context.chat || [], name1:context.name1, name2:context.name2,
                chatMetadata: { variables: chatSnap },
                variables: { local: inlineVariableScope(false), global: inlineVariableScope(true) },
                lastMessageId: bridgeEnabled ? currentLatestFloor : 0,
                eventSource: eventSource, eventTypes: stEventTypes,
                event_types: stEventTypes,
                substituteParams: substituteLocalMacros,
                executeSlashCommandsWithOptions: executeSlashCommandsWithOptions,
                executeSlashCommands: invokeSTscript,
                generate: submitVirtualInput
              };
            }
          };

          if (window.__yjTavernLibraries) {
            window.SillyTavern.libs = window.__yjTavernLibraries.namespace();
          }
          window.getContext = window.SillyTavern.getContext;
          async function appReady() {
            for(const key of [stEventTypes.APP_INITIALIZED,stEventTypes.APP_READY]) {
              if(startupArgs.has(key))continue;
              startupArgs.set(key,[]);
              await deliverEvent(key,[]);
            }
          }
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', appReady, {once:true});
          else Promise.resolve().then(appReady);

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
        detachCurrentWebView()
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.frame = bounds
        addSubview(webView)
        attachedWebView = webView
    }

    func detachCurrentWebView() {
        if attachedWebView?.superview === self { attachedWebView?.removeFromSuperview() }
        attachedWebView = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let webView = attachedWebView, webView.superview === self, webView.frame != bounds {
            webView.frame = bounds
        }
    }
}

@MainActor
final class StoryLiveWKWebViewPool: ObservableObject {
    static let shared = StoryLiveWKWebViewPool()
    @Published private(set) var chatRevision = UUID()

    struct HTMLDigest: Equatable, Hashable, Sendable {
        let count: Int
        let h1: UInt64
        let h2: UInt64

        init(_ text: String) {
            var a: UInt64 = 14695981039346656037
            var b: UInt64 = 1099511628211
            var len = 0
            for byte in text.utf8 {
                let u = UInt64(byte)
                a ^= u
                a &*= 1099511628211
                b = (b &* 0x9E3779B185EBCA87) ^ (u &+ 0x517CC1B727220A95)
                len &+= 1
            }
            self.count = len
            self.h1 = a
            self.h2 = b
        }
    }

    struct Key: Equatable, Sendable {
        let sessionID: UUID?
        let blockID: String
        let htmlDigest: HTMLDigest
        let tokens: StoryHTMLStyleTokens
        let interactiveBridgeEnabled: Bool
        let hearingScope: String?
        let accessID: UUID?
        var turnID: UUID? = nil
    }

    final class Entry {
        let key: Key
        let draftSourceID = UUID()
        var webView: WKWebView?
        let proxy: StoryWeakScriptMessageProxy
        var navigation: WKNavigation?
        var hasLoadedContent: Bool = false
        var builtinsInstalled = false
        var latestMeasuredHeight: CGFloat = 0
        var revision: StoryInlineChatSnapshot.Revision?
        var nativeChatID = UUID()
        var lastUsedSeq: UInt64 = 0
        var isMounted: Bool = false

        init(key: Key, proxy: StoryWeakScriptMessageProxy) {
            self.key = key
            self.proxy = proxy
        }
    }

    private static let maxPooledEntries = 12
    private static let sharedProcessPool = WKProcessPool()

    private var entries: [Entry] = []
    private var accessCounter: UInt64 = 0
    private var lastWebInteractionUptime: TimeInterval = 0

    private init() {}

    func recordWebInteraction() {
        lastWebInteractionUptime = ProcessInfo.processInfo.systemUptime
    }

    func didInteractRecently(within window: TimeInterval) -> Bool {
        guard lastWebInteractionUptime > 0 else { return false }
        return (ProcessInfo.processInfo.systemUptime - lastWebInteractionUptime) <= window
    }

    func checkout(_ key: Key) -> Entry {
        // Do not bring back an old member's document (including closures
        // and JS globals) after switching away and back to the same member.
        if let sessionID = key.sessionID {
            entries.removeAll { entry in
                guard !entry.isMounted, entry.key.sessionID == sessionID,
                      entry.key.accessID != key.accessID else { return false }
                teardownRaw(webView: entry.webView, proxy: entry.proxy)
                return true
            }
        }
        accessCounter &+= 1

        // Reuse only a committed page with the same content, theme and access.
        if let existing = entries.first(where: { !$0.isMounted && $0.key == key }) {
            existing.isMounted = true
            existing.lastUsedSeq = accessCounter
            return existing
        }

        // Reserve the exact owner before async work. A fast scroll past a
        // cold block can release this reservation without starting WebKit.
        let entry = Entry(key: key, proxy: StoryWeakScriptMessageProxy(coordinator: nil))
        entry.isMounted = true
        entry.lastUsedSeq = accessCounter
        entries.append(entry)
        evictIfNeeded()
        return entry
    }

    func retireChatPages(sessionID: UUID) {
        let retired = entries.filter { $0.key.sessionID == sessionID && $0.key.interactiveBridgeEnabled }
        guard !retired.isEmpty else { return }
        entries.removeAll { $0.key.sessionID == sessionID && $0.key.interactiveBridgeEnabled }
        for entry in retired {
            entry.proxy.coordinator?.retireChatPage(entry)
            teardownRaw(webView: entry.webView, proxy: entry.proxy)
        }
        chatRevision = UUID()
    }

    func synchronizeChat(sessionID: UUID, chat: String, hearingScope: String?) {
        let js = "window.__yjReplaceChat && window.__yjReplaceChat(\(chat));"
        for entry in entries where entry.isMounted && entry.key.sessionID == sessionID
            && entry.key.hearingScope == hearingScope && entry.key.interactiveBridgeEnabled {
            guard entry.proxy.coordinator?.permitsChatDelivery == true else { continue }
            entry.nativeChatID = UUID()
            entry.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    func remeasure(sessionID: UUID) {
        for entry in entries where entry.isMounted && entry.key.sessionID == sessionID
            && entry.key.interactiveBridgeEnabled && entry.proxy.coordinator != nil {
            entry.webView?.evaluateJavaScript("window.__yjMeasureHeight?.(); void 0;", completionHandler: nil)
        }
    }

    /// Mounted, authorized blocks in this session only. A native delivery never
    /// calls the JS forwarding path, preventing event loops and stale page events.
    func deliver(sessionID: UUID, eventName: String, arguments: [Any], hearingScope: String?, excluding sender: WKWebView? = nil) {
        let payload = StoryTavernBrowserRuntime.payload([eventName, arguments] as [Any])
        let js = "window.__yjReceiveHostEvent && window.__yjReceiveHostEvent(...\(payload));"
        for entry in entries where entry.isMounted && entry.key.sessionID == sessionID
            && entry.key.hearingScope == hearingScope && entry.key.interactiveBridgeEnabled
            && entry.webView !== sender && entry.proxy.coordinator != nil {
            guard entry.proxy.coordinator?.permitsChatDelivery == true else { continue }
            entry.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    func release(_ entry: Entry) {
        entry.isMounted = false
        entry.proxy.coordinator = nil
        // Let a degraded document finish this visit, but retry on remount.
        guard entry.hasLoadedContent, entry.builtinsInstalled, let webView = entry.webView else {
            entries.removeAll { $0 === entry }
            teardownRaw(webView: entry.webView, proxy: entry.proxy)
            return
        }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        accessCounter &+= 1
        entry.lastUsedSeq = accessCounter
        evictIfNeeded()
    }

    func clear() {
        for entry in entries {
            entry.proxy.coordinator?.retireChatPage(entry)
            teardownRaw(webView: entry.webView, proxy: entry.proxy)
        }
        entries.removeAll(keepingCapacity: false)
    }

    /// Invoked when returning to an already-mounted active theater route after `clear()`
    /// so still-mounted `StorySandboxedWKWebView` cards re-attach without respawning while hidden.
    func notifyNeedsRemount() {
        chatRevision = UUID()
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

    func materialize(_ entry: Entry) -> WKWebView {
        if let webView = entry.webView { return webView }
        let config = WKWebViewConfiguration()
        config.processPool = Self.sharedProcessPool
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.allowsInlineMediaPlayback = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let proxy = entry.proxy
        config.userContentController.add(proxy, name: StorySandboxedWKWebView.heightMessageName)
        config.userContentController.add(proxy, name: StorySandboxedWKWebView.stscriptMessageName)
        if entry.key.interactiveBridgeEnabled {
            config.userContentController.add(proxy, contentWorld: .defaultClient, name: StorySandboxedWKWebView.clickMessageName)
            config.userContentController.add(proxy, contentWorld: .defaultClient, name: StorySandboxedWKWebView.optionMessageName)
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.bounces = false
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.panGestureRecognizer.isEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.scrollsToTop = false
        let touchObserver = StoryWebTouchObserver()
        touchObserver.cancelsTouchesInView = false
        touchObserver.delaysTouchesBegan = false
        touchObserver.delaysTouchesEnded = false
        webView.addGestureRecognizer(touchObserver)
        entry.webView = webView
        return webView
    }

    private func teardownRaw(webView: WKWebView?, proxy: StoryWeakScriptMessageProxy) {
        proxy.coordinator = nil
        guard let webView else { return }
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: StorySandboxedWKWebView.heightMessageName)
        controller.removeScriptMessageHandler(forName: StorySandboxedWKWebView.stscriptMessageName)
        controller.removeScriptMessageHandler(forName: StorySandboxedWKWebView.clickMessageName, contentWorld: .defaultClient)
        controller.removeScriptMessageHandler(forName: StorySandboxedWKWebView.optionMessageName, contentWorld: .defaultClient)
        controller.removeAllUserScripts()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
    }
}

/// Passive touch observer attached to inline WKWebViews so any tap inside a web card
/// records recent web interaction (preventing the outer ScrollView tap gesture from toggling
/// theater chrome and distinguishing user-driven height changes from initial async layout).
@MainActor
private final class StoryWebTouchObserver: UIGestureRecognizer {
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        StoryLiveWKWebViewPool.shared.recordWebInteraction()
        state = .failed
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

/// Owned by one theater. Raw turns never enter the environment or the pool.
@MainActor
final class StoryInlineChatCache {
    let options = StoryInlineActionPanels()
    private var cached: (session: StorySession, turns: [StoryTurn], snapshot: StoryInlineChatSnapshot)?

    func snapshot(session: StorySession, turns: [StoryTurn], allowsSharing: Bool) -> StoryInlineChatSnapshot {
        if let cached, cached.snapshot.projection.allowsSharing == allowsSharing,
           cached.session == session, cached.turns == turns {
            return cached.snapshot
        }
        let projection = StoryTavernChatProjection(
            turns: allowsSharing ? StoryTavernChatProjection.heardIncludingOpening(turns, session: session) : [],
            name1: session.playerName, name2: session.characterName,
            hearingScopeKey: StoryTavernChatProjection.scopeKey(session: session, turns: turns),
            allowsSharing: allowsSharing
        )
        let previous = cached?.snapshot
        let snapshot: StoryInlineChatSnapshot
        if let previous, previous.sessionID == session.id, previous.projection == projection {
            snapshot = previous
        } else {
            // Changing members or revoking and re-granting permission must
            // never revive a pooled page with the previous JS globals.
            let sameAccess = previous?.sessionID == session.id
                && previous?.projection.allowsSharing == allowsSharing
                && previous?.projection.hearingScopeKey == projection.hearingScopeKey
            let access = sameAccess ? previous?.access : nil
            previous?.invalidate()
            snapshot = StoryInlineChatSnapshot(sessionID: session.id, projection: projection, access: access ?? .init(),
                turns: allowsSharing ? turns : [], options: options)
        }
        cached = (session, turns, snapshot)
        return snapshot
    }

    func clear() {
        cached?.snapshot.invalidate()
        cached = nil
    }
}

@MainActor
final class StoryInlineChatSnapshot {
    struct Revision: Equatable, Sendable {
        let chat: UUID
        let variables: UUID
        let floor: Int
    }

    @MainActor
    fileprivate final class Access {
        let id = UUID()
        let heights = StoryHTMLHeightCache()
    }

    let sessionID: UUID
    fileprivate let projection: StoryTavernChatProjection
    fileprivate let access: Access
    fileprivate let options: StoryInlineActionPanels
    fileprivate let actionScope: StoryActionSuggestions.Scope?
    fileprivate let turnIDs: [Int: UUID]
    private let id = UUID()
    private var variables = (branch: [String: String](), global: [String: String](), id: UUID())
    private var pending: Task<StoryTavernChatProjection.PreparedContext, Never>?
    private(set) var isCurrent = true

    fileprivate init(sessionID: UUID, projection: StoryTavernChatProjection, access: Access,
                     turns: [StoryTurn], options: StoryInlineActionPanels) {
        self.sessionID = sessionID
        self.projection = projection
        self.access = access
        self.options = options
        actionScope = projection.allowsSharing ? StoryActionSuggestions.scope(sessionID: sessionID, turns: turns) : nil
        // Alternative replies can have identical HTML at the same sequence.
        // Reuse the DOM for a remount or edit, never for a different reply.
        turnIDs = turns.reduce(into: [:]) { $0[$1.sequence] = $1.id }
    }

    func allowsCardBridge(sessionID: UUID?, sequence: Int) -> Bool {
        isCurrent && self.sessionID == sessionID && projection.allowsCardBridge(sequence: sequence)
    }

    fileprivate func revision(branch: [String: String], global: [String: String], floor: Int) -> Revision {
        if variables.branch != branch || variables.global != global {
            variables = (branch, global, UUID())
        }
        return Revision(chat: id, variables: variables.id, floor: floor)
    }

    /// Lazy even when a theater contains hundreds of text-only turns.
    fileprivate func prepare() -> Task<StoryTavernChatProjection.PreparedContext, Never> {
        if let pending { return pending }
        let task = Task.detached(priority: .userInitiated) { [projection] in projection.preparedContext() }
        pending = task
        return task
    }

    fileprivate func invalidate() {
        isCurrent = false
        options.reset()
        pending?.cancel()
        pending = nil
    }
}

private enum StoryWebChatKey: EnvironmentKey {
    static let defaultValue: StoryInlineChatSnapshot? = nil
}

private enum StoryInlineGlobalsKey: EnvironmentKey {
    static let defaultValue: [String: String] = [:]
}

extension EnvironmentValues {
    var storyInlineGlobals: [String: String] {
        get { self[StoryInlineGlobalsKey.self] }
        set { self[StoryInlineGlobalsKey.self] = newValue }
    }

    var storyWebChat: StoryInlineChatSnapshot? {
        get { self[StoryWebChatKey.self] }
        set { self[StoryWebChatKey.self] = newValue }
    }
}

@MainActor
struct StorySandboxedWKWebView: UIViewRepresentable {
    @Environment(\.storyWebChat) private var webChat
    @ObservedObject var pagePool = StoryLiveWKWebViewPool.shared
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
    var onPageFailure: (@MainActor () -> Void)? = nil
    var tracksActionOptions = false

    nonisolated static let heightMessageName = "yjHeight"
    nonisolated static let stscriptMessageName = "yjSTscript"
    nonisolated static let clickMessageName = "yjCardClick"
    nonisolated static let optionMessageName = "yjCardOptions"

    // This observer runs in WebKit's isolated client world. Page messages may
    // request a review, but a self-reported userTriggered flag never grants a tap.
    nonisolated static let clickObserver = """
    (() => {
      const handler = window.webkit.messageHandlers.yjCardClick;
      let latest = 0;
      window.addEventListener('click', event => {
        if (!event.isTrusted) return;
        const current = ++latest, mount = window.__yjInlineMount;
        if (!mount) return;
        handler.postMessage({mount, active:true});
        setTimeout(() => { if (current === latest) handler.postMessage({mount, active:false}); }, 0);
      }, true);
    })();
    """
    private var permitsBridge: Bool {
        interactiveBridgeEnabled && webChat?.allowsCardBridge(sessionID: sessionID, sequence: latestFloor) == true
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            interactiveBridgeEnabled: permitsBridge,
            minHeight: minHeight,
            maxHeight: maxHeight,
            onHeightChange: onHeightChange,
            onBridgeCommand: onBridgeCommand
        )
    }

    func makeUIView(context: Context) -> StoryWKHostContainerView {
        let host = StoryWKHostContainerView(frame: .zero)
        context.coordinator.onPageFailure = onPageFailure
        context.coordinator.attachOrReload(
            in: host,
            sessionID: sessionID,
            blockID: blockID,
            html: html,
            tokens: tokens,
            interactiveBridgeEnabled: permitsBridge,
            branchVariables: branchVariables,
            globalVariables: globalVariables,
            latestFloor: latestFloor,
            projection: webChat,
            tracksActionOptions: tracksActionOptions
        )
        return host
    }

    func updateUIView(_ uiView: StoryWKHostContainerView, context: Context) {
        // A native revocation also invalidates pages when the visible HTML
        // and the current member's rules happen to be unchanged.
        _ = pagePool.chatRevision
        let coordinator = context.coordinator
        coordinator.interactiveBridgeEnabled = permitsBridge
        coordinator.minHeight = minHeight
        coordinator.maxHeight = maxHeight
        coordinator.onHeightChange = onHeightChange
        coordinator.onBridgeCommand = onBridgeCommand
        coordinator.onPageFailure = onPageFailure
        coordinator.attachOrReload(
            in: uiView,
            sessionID: sessionID,
            blockID: blockID,
            html: html,
            tokens: tokens,
            interactiveBridgeEnabled: permitsBridge,
            branchVariables: branchVariables,
            globalVariables: globalVariables,
            latestFloor: latestFloor,
            projection: webChat,
            tracksActionOptions: tracksActionOptions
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
        var onPageFailure: (@MainActor () -> Void)?

        private var activeTasks: [UUID: Task<Void, Never>] = [:]
        private var isDetached = false
        private weak var host: StoryWKHostContainerView?
        private var preparation: Task<Void, Never>?
        private var revision: StoryInlineChatSnapshot.Revision?
        private var projection: StoryInlineChatSnapshot?
        private var branchVariables: [String: String] = [:]
        private var globalVariables: [String: String] = [:]
        private var latestHTML: String = ""
        private var needsHeightDelivery = true
        private var acceptsCardChoice = false
        private var tracksActionOptions = false
        private var optionTicket: UUID?
        // A pooled WKWebView retains its DOM, not permission to replay a tap
        // queued while the previous owner still had it on screen.
        private var mountID = UUID().uuidString
        private var mountScript: String { "window.__yjInlineMount = '\(mountID)'; void 0;\n" }

        fileprivate var permitsChatDelivery: Bool {
            !isDetached && interactiveBridgeEnabled && projection?.isCurrent == true
        }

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
            latestFloor: Int,
            projection candidate: StoryInlineChatSnapshot?,
            tracksActionOptions: Bool = false
        ) {
            let enabled = interactiveBridgeEnabled
                && candidate?.allowsCardBridge(sessionID: sessionID, sequence: latestFloor) == true
            let projection = enabled ? candidate : nil
            let desiredKey = StoryLiveWKWebViewPool.Key(
                sessionID: sessionID, blockID: blockID, htmlDigest: StoryLiveWKWebViewPool.HTMLDigest(html), tokens: tokens,
                interactiveBridgeEnabled: enabled, hearingScope: projection?.projection.hearingScopeKey,
                accessID: candidate?.access.id, turnID: projection?.turnIDs[latestFloor]
            )
            let revision = projection?.revision(branch: branchVariables, global: globalVariables, floor: latestFloor)
            let sameMount = self.host === host && currentEntry?.key == desiredKey
            self.interactiveBridgeEnabled = enabled
            isDetached = false
            if self.projection !== projection || self.tracksActionOptions != tracksActionOptions {
                stopWatchingOptions()
            }
            self.tracksActionOptions = tracksActionOptions
            if sameMount, self.revision == revision {
                if let webView, let entry = currentEntry {
                    syncScrollCapability(in: webView, measuredHeight: entry.latestMeasuredHeight)
                    watchOptionsIfNeeded()
                }
                return
            }

            if !sameMount {
                cancelPendingCommands()
                self.host?.detachCurrentWebView()
                if let previous = currentEntry { StoryLiveWKWebViewPool.shared.release(previous) }
                webView = nil
                self.host = host
                needsHeightDelivery = true
                let entry = StoryLiveWKWebViewPool.shared.checkout(desiredKey)
                entry.proxy.coordinator = self
                currentEntry = entry
                if let loaded = entry.webView, entry.hasLoadedContent {
                    bind(loaded, to: host, measuredHeight: entry.latestMeasuredHeight)
                    if enabled {
                        // The named-world Swift overload imports libswiftWebKit. Use
                        // WebKit's public Objective-C entry point on iOS 16.
                        loaded.__evaluateJavaScript(mountScript, inFrame: nil, in: .defaultClient, completionHandler: nil)
                    }
                    // A page can resize while its handler is disconnected.
                    let reattach = (enabled ? mountScript : "") + "window.__yjMeasureHeight?.(true); void 0;"
                    loaded.evaluateJavaScript(reattach, completionHandler: nil)
                }
            }
            self.revision = revision
            self.projection = projection
            self.branchVariables = enabled ? branchVariables : [:]
            self.globalVariables = enabled ? globalVariables : [:]
            self.latestHTML = html
            prepareIfNeeded()
        }

        private func bind(_ view: WKWebView, to host: StoryWKHostContainerView, measuredHeight: CGFloat) {
            webView = view
            view.navigationDelegate = self
            view.uiDelegate = self
            host.attach(view)
            syncScrollCapability(in: view, measuredHeight: measuredHeight)
        }

        private func prepareIfNeeded() {
            preparation?.cancel()
            preparation = nil
            guard let entry = currentEntry, let host, entry.navigation == nil else { return }
            let loading = !entry.hasLoadedContent
            guard loading || entry.revision != revision else {
                watchOptionsIfNeeded()
                return
            }
            let includeChat = loading || entry.revision?.chat != revision?.chat || entry.revision?.floor != revision?.floor
            let transcript = includeChat ? projection?.prepare() : nil
            let key = entry.key
            let nativeChatID = entry.nativeChatID
            let floor = revision?.floor ?? 0
            let htmlPayload = loading ? latestHTML : ""
            preparation = Task { @MainActor [weak self, weak host, weak entry, branchVariables, globalVariables] in
                if loading { await StoryTavernBuiltins.prepare(inline: true) }
                guard let source = await Self.prepareSource(
                    key: key, html: htmlPayload, loading: loading, transcript: transcript,
                    branch: branchVariables, global: globalVariables, floor: floor
                ), !Task.isCancelled, let self, let entry, let host, !self.isDetached,
                    self.currentEntry === entry, self.host === host, entry.proxy.coordinator === self,
                    !key.interactiveBridgeEnabled || self.permitsChatDelivery else { return }

                self.preparation = nil
                self.apply(source, to: entry, in: host, nativeChatID: nativeChatID)
            }
        }

        // Installation and revision must be committed in one main-actor turn.
        // The page owns script execution and may be reused as soon as this returns.
        private func apply(_ source: Source, to entry: StoryLiveWKWebViewPool.Entry,
                           in host: StoryWKHostContainerView, nativeChatID: UUID) {
            let key = entry.key
            if let document = source.document {
                let view = StoryLiveWKWebViewPool.shared.materialize(entry)
                bind(view, to: host, measuredHeight: 0)
                let controller = view.configuration.userContentController
                controller.removeAllUserScripts()
                entry.builtinsInstalled = StoryTavernBuiltins.install(into: controller, inline: true)
                if key.interactiveBridgeEnabled {
                    controller.addUserScript(WKUserScript(source: mountScript + StorySandboxedWKWebView.clickObserver
                        + "\n" + StoryInlineActionPanels.observer,
                        injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
                }
                let bootstrap = (key.interactiveBridgeEnabled ? mountScript : "") + source.script
                controller.addUserScript(WKUserScript(source: bootstrap, injectionTime: .atDocumentStart,
                                                      forMainFrameOnly: true))
                controller.addUserScript(WKUserScript(source: StoryHTMLDocumentBuilder.heightObserverUserScript,
                                                      injectionTime: .atDocumentEnd, forMainFrameOnly: true))
                entry.navigation = view.loadHTMLString(document, baseURL: nil)
                latestHTML = ""
            } else if let view = entry.webView {
                // A synchronous native host event may already have supplied
                // newer messages while this update was being encoded.
                let script = entry.nativeChatID == nativeChatID ? source.script : source.variablesOnly
                view.evaluateJavaScript(script, completionHandler: nil)
            }
            entry.revision = revision
            watchOptionsIfNeeded()
        }

        private struct Source: Sendable {
            let document: String?
            let script: String
            let variablesOnly: String
        }

        /// Only value data crosses off the main actor. Build the HTML, JSON
        /// and script before creating a cold WKWebView or touching its DOM.
        nonisolated private static func prepareSource(
            key: StoryLiveWKWebViewPool.Key, html: String, loading: Bool,
            transcript: Task<StoryTavernChatProjection.PreparedContext, Never>?,
            branch: [String: String], global: [String: String], floor: Int
        ) async -> Source? {
            guard !Task.isCancelled else { return nil }
            let prepared = await transcript?.value
            guard !Task.isCancelled else { return nil }
            let context = prepared?.contextJSON(sequence: floor)
            if loading {
                let document = StoryHTMLDocumentBuilder.wrap(html: html, tokens: key.tokens)
                guard !Task.isCancelled else { return nil }
                let script = StoryHTMLDocumentBuilder.stscriptBridgeUserScript(
                    enabled: key.interactiveBridgeEnabled, isDark: key.tokens.isDark,
                    initialChatVars: branch, initialGlobalVars: global, latestFloor: max(0, floor),
                    chatContext: context ?? "{}"
                )
                return Source(document: document, script: script, variablesOnly: "")
            }
            let chatJSON = StoryHTMLDocumentBuilder.safeJSONObjectLiteral(branch)
            let globalJSON = StoryHTMLDocumentBuilder.safeJSONObjectLiteral(global)
            let prefix = "window.__yjSyncVariables && window.__yjSyncVariables(\(chatJSON), \(globalJSON), \(max(0, floor))"
            let variables = prefix + ");"
            return Source(document: nil, script: context.map { "\(prefix), \($0));" } ?? variables,
                          variablesOnly: variables)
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

        private func watchOptionsIfNeeded() {
            guard tracksActionOptions, optionTicket == nil, permitsChatDelivery,
                  let webView, let entry = currentEntry, entry.hasLoadedContent, entry.revision == revision,
                  let scope = projection?.actionScope, scope.turnSequence == revision?.floor,
                  scope.turnID == entry.key.turnID else { return }
            let ticket = UUID()
            optionTicket = ticket
            webView.__evaluateJavaScript("window.__yjWatchOptions?.('\(ticket.uuidString)'); void 0;",
                                         inFrame: nil, in: .defaultClient, completionHandler: nil)
        }

        private func stopWatchingOptions() {
            guard let ticket = optionTicket else { return }
            optionTicket = nil
            if let projection, let scope = projection.actionScope {
                projection.options.update(ticket, in: scope, available: false)
            }
            webView?.__evaluateJavaScript("window.__yjWatchOptions?.(null); void 0;",
                                          inFrame: nil, in: .defaultClient, completionHandler: nil)
        }

        private func cancelPendingCommands() {
            stopWatchingOptions()
            if let entry = currentEntry, entry.hasLoadedContent, entry.key.interactiveBridgeEnabled {
                // Settle outstanding JS promises before the cached page can
                // acquire a new mount. No script or command is replayed.
                webView?.evaluateJavaScript("window.__yjReleaseInline?.('\(mountID)'); void 0;", completionHandler: nil)
            }
            mountID = UUID().uuidString
            acceptsCardChoice = false
            preparation?.cancel()
            preparation = nil
            revision = nil
            projection = nil
            branchVariables = [:]
            globalVariables = [:]
            for task in activeTasks.values {
                task.cancel()
            }
            activeTasks.removeAll()
        }

        func retireChatPage(_ entry: StoryLiveWKWebViewPool.Entry) {
            guard currentEntry === entry else { return }
            isDetached = true
            cancelPendingCommands()
            currentEntry = nil
            webView = nil
            host?.detachCurrentWebView()
            host = nil
        }

        func detachToPool(from host: StoryWKHostContainerView) {
            guard self.host === host else { return }
            isDetached = true
            cancelPendingCommands()
            host.detachCurrentWebView()
            self.host = nil
            if let entry = currentEntry {
                StoryLiveWKWebViewPool.shared.release(entry)
                currentEntry = nil
            }
            self.webView = nil
        }

        func handleScriptMessage(_ message: WKScriptMessage) {
            guard !isDetached, message.frameInfo.isMainFrame, let active = webView, message.webView === active else { return }

            if message.name == StorySandboxedWKWebView.optionMessageName {
                guard permitsChatDelivery, let ticket = optionTicket, let projection, let scope = projection.actionScope,
                      let report = message.body as? [String: Any], report["ticket"] as? String == ticket.uuidString,
                      let available = report["available"] as? Bool else { return }
                projection.options.update(ticket, in: scope, available: available)
                return
            }

            if message.name == StorySandboxedWKWebView.clickMessageName {
                guard let click = message.body as? [String: Any], click["mount"] as? String == mountID else { return }
                let isActive = (click["active"] as? Bool) == true
                if isActive {
                    StoryLiveWKWebViewPool.shared.recordWebInteraction()
                }
                acceptsCardChoice = permitsChatDelivery && isActive
                return
            }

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
                guard needsHeightDelivery || abs(clamped - previousHeight) >= 1.0 else { return }
                needsHeightDelivery = false
                currentEntry?.latestMeasuredHeight = clamped
                if let webView {
                    syncScrollCapability(in: webView, measuredHeight: clamped)
                }
                onHeightChange(clamped)
                return
            }

            if message.name == StorySandboxedWKWebView.stscriptMessageName {
                guard permitsChatDelivery, let dict = message.body as? [String: Any],
                      dict["mount"] as? String == mountID else { return }
                if let relayEvent = dict["relayEvent"] as? String, !relayEvent.isEmpty,
                   let sessionID = currentEntry?.key.sessionID {
                    let args = dict["args"] as? [Any] ?? []
                    guard JSONSerialization.isValidJSONObject(args) else { return }
                    StoryPersistentWebHostPool.shared.relayInlineEvent(
                        sessionID: sessionID, eventName: relayEvent, arguments: args, sender: active,
                        hearingScope: currentEntry?.key.hearingScope
                    )
                    return
                }
                guard let reqIDNumber = dict["id"] as? NSNumber,
                      let rawCommand = dict["command"] as? String else {
                    return
                }
                let reqID = reqIDNumber.intValue
                if rawCommand == "replaceMessageVariables" {
                    guard let entry = currentEntry, let sessionID = entry.key.sessionID,
                          let form = dict["form"] as? [String: Any],
                          let change = StoryInlineMessageChange(form, sessionID: sessionID, mount: mountID) else {
                        resolveSTscript(id: reqID, value: "")
                        return
                    }
                    let taskID = UUID()
                    let handler = onBridgeCommand
                    activeTasks[taskID] = Task { @MainActor [weak self, weak active] in
                        defer { self?.activeTasks.removeValue(forKey: taskID) }
                        guard let self, let active, self.webView === active, self.currentEntry === entry,
                              self.permitsChatDelivery, !Task.isCancelled else { return }
                        let result = await handler(.messageVariables(change))
                        guard self.webView === active, self.currentEntry === entry,
                              self.mountID == change.write.callID, !Task.isCancelled else { return }
                        self.resolveSTscript(id: reqID, value: result)
                    }
                    return
                }

                // A form value is data, even if it contains a slash command, quotes or pipes.
                if rawCommand == "/setinput", let form = dict["form"] as? [String: Any],
                   let text = form["value"] as? String, let entry = currentEntry,
                   let sessionID = entry.key.sessionID {
                    guard form["mount"] as? String == mountID,
                          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        resolveSTscript(id: reqID, value: "")
                        return
                    }
                    let choice = acceptsCardChoice ? StoryInlineDraftChoice(sessionID: sessionID,
                        sourceID: entry.draftSourceID, previousInput: form["previous"] as? String ?? "") : nil
                    acceptsCardChoice = false
                    let taskID = UUID()
                    let handler = onBridgeCommand
                    activeTasks[taskID] = Task { @MainActor [weak self, weak active] in
                        defer { self?.activeTasks.removeValue(forKey: taskID) }
                        guard let self, let active, self.webView === active, self.currentEntry === entry,
                              self.permitsChatDelivery, !Task.isCancelled else { return }
                        let result = await handler(.command(.setInput(text), inlineChoice: choice))
                        guard self.webView === active, self.currentEntry === entry,
                              self.permitsChatDelivery, !Task.isCancelled else { return }
                        self.resolveSTscript(id: reqID, value: result)
                    }
                    return
                }

                let segments = StorySTscriptCommandParser.segments(rawCommand)
                let form = dict["form"] as? [String: Any]
                let acknowledgesWrite = form?["variableReceipt"] as? Bool == true && segments.count == 1
                if acknowledgesWrite && form?["mount"] as? String != mountID {
                    resolveSTscript(id: reqID, value: "")
                    return
                }
                guard !segments.isEmpty else {
                    resolveSTscript(id: reqID, value: "")
                    return
                }

                let taskID = UUID()
                let handler = onBridgeCommand
                let task = Task { @MainActor [weak self, weak active] in
                    defer { self?.activeTasks.removeValue(forKey: taskID) }
                    var pipe: String?
                    for segment in segments {
                        guard let self, self.permitsChatDelivery,
                              let active, self.webView === active, !Task.isCancelled else { return }
                        guard let parsed = StorySTscriptCommandParser.parseSegment(segment, pipe: pipe) else {
                            self.resolveSTscript(id: reqID, value: "", error: "快捷命令或参数不可用，已停止管道")
                            return
                        }
                        pipe = await handler(.command(parsed, acknowledgesVariableWrite: acknowledgesWrite))
                    }
                    guard let self, self.permitsChatDelivery,
                          let active, self.webView === active, !Task.isCancelled else { return }
                    self.resolveSTscript(id: reqID, value: pipe ?? "")
                }
                activeTasks[taskID] = task
            }
        }

        private func resolveSTscript(id: Int, value: String, error: String? = nil) {
            guard !isDetached, let webView else { return }
            let encoded = Self.jsStringLiteral(value)
            let failure = error.map { Self.jsStringLiteral($0) } ?? "null"
            let script = "window.__yjResolveSTscript && window.__yjResolveSTscript(\(id), \(encoded), \(failure));"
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
            guard !isDetached, let entry = currentEntry, entry.webView === webView,
                  let navigation, entry.navigation === navigation else { return }
            entry.navigation = nil
            entry.hasLoadedContent = true
            let theme = entry.key.tokens.isDark ? "dark" : "light"
            let announce = permitsChatDelivery && entry.revision == revision
                ? "window.__yjSyncVariables?.();" : ""
            webView.evaluateJavaScript(
                "window.__yjApplyTheme?.('\(theme)'); window.__yjMeasureHeight?.(); \(announce) void 0;",
                completionHandler: nil
            )
            // Changes received while WebKit was navigating must reach the
            // committed document, not its previous about:blank page.
            prepareIfNeeded()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard let navigation, currentEntry?.navigation === navigation else { return }
            pageFailed(webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard let navigation, currentEntry?.navigation === navigation else { return }
            pageFailed(webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            pageFailed(webView)
        }

        private func pageFailed(_ view: WKWebView) {
            guard !isDetached, let entry = currentEntry, entry.webView === view else { return }
            // The page may already have executed a script. Avoid automatic
            // reloads and never offer the failed document back to the pool.
            entry.hasLoadedContent = false
            entry.navigation = nil
            isDetached = true
            cancelPendingCommands()
            onPageFailure?()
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
            initiatedByFrame frame: WKFrameInfo
        ) async {}

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo
        ) async -> Bool { false }

        func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo
        ) async -> String? { nil }
    }
}

// MARK: - Public Inline Frontend Block Card

/// Keep estimates within the current theater and permission scope. Hash
/// short block identifiers, then compare the exact HTML and style on a hit.
@MainActor
fileprivate final class StoryHTMLHeightCache {
    private struct Key: Hashable {
        let blockID: String
        let widthBucket: Int
    }

    struct Layout: Equatable {
        let blockID: String
        let accessID: UUID?
        let interactive: Bool
        let tokens: StoryHTMLStyleTokens
        let htmlDigest: StoryLiveWKWebViewPool.HTMLDigest
    }

    struct Measurement {
        let layout: Layout
        let height: CGFloat
    }

    private let maxEntries = 256
    private var heights: [Key: Measurement] = [:]
    private var order: [Key] = []

    private func key(for layout: Layout) -> Key {
        Key(blockID: layout.blockID, widthBucket: Int((UIScreen.main.bounds.width / 16).rounded()))
    }

    func height(for layout: Layout) -> CGFloat? {
        guard let found = heights[key(for: layout)], found.layout == layout else { return nil }
        return found.height
    }

    func store(_ measurement: Measurement) {
        let key = self.key(for: measurement.layout)
        if heights[key] == nil {
            if order.count >= maxEntries, let oldest = order.first {
                order.removeFirst()
                heights.removeValue(forKey: oldest)
            }
            order.append(key)
        }
        heights[key] = measurement
    }
}

/// Keep the live document mounted while its source sheet is presented.
/// Reading and copying must not replay author scripts or reset a disclosure.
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
    let inline: Bool
    let minHeight: CGFloat
    let maxHeight: CGFloat
    let accessibilityID: String?
    let tracksActionOptions: Bool
    let onBridgeCommand: @MainActor (StorySTscriptBridgeRequest) async -> String

    @State private var showSource = false
    @State private var measurement: StoryHTMLHeightCache.Measurement?
    @State private var failedLayout: StoryHTMLHeightCache.Layout?
    @Environment(\.storyCurrentSessionID) private var storySessionID
    @Environment(\.storyWebChat) private var webChat
    @Environment(\.storyTheaterWillMutateInlineLayout) private var onWillMutateInlineLayout

    init(
        html: String,
        style: StoryResolvedStyle,
        interactiveBridgeEnabled: Bool,
        branchVariables: [String: String] = [:],
        globalVariables: [String: String] = [:],
        latestFloor: Int = 0,
        badgeTitle: String = "前端视图",
        badgeIcon: String = "rectangle.3.group",
        inline: Bool = false,
        minHeight: CGFloat = 80,
        maxHeight: CGFloat? = nil,
        accessibilityID: String? = nil,
        tracksActionOptions: Bool = false,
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
        self.inline = inline
        self.minHeight = inline ? 1 : minHeight
        self.maxHeight = maxHeight ?? (inline ? CGFloat(StoryHTMLDocumentBuilder.maximumAutomaticHeight) : 2400)
        self.accessibilityID = accessibilityID
        self.tracksActionOptions = tracksActionOptions
        self.onBridgeCommand = onBridgeCommand
    }

    var body: some View {
        let tokens = StoryHTMLStyleTokens.cached(for: style)
        let document = inline ? "<div data-yj-inline-prose>\(html)</div>" : html
        let layout = StoryHTMLHeightCache.Layout(
            blockID: accessibilityID ?? "story.htmlBlock.card", accessID: webChat?.access.id,
            interactive: interactiveBridgeEnabled && webChat?.allowsCardBridge(sessionID: storySessionID, sequence: latestFloor) == true,
            tokens: tokens, htmlDigest: StoryLiveWKWebViewPool.HTMLDigest(document)
        )
        VStack(alignment: .leading, spacing: 0) {
            if failedLayout == layout {
                Label("前端内容未能显示，原文仍保留。", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(style.secondary)
                Button("查看源码") { showSource = true }
                    .frame(minHeight: 44)
            } else {
                if !layout.interactive {
                    Text(interactiveBridgeEnabled ? "当前成员仅可查看" : "已关闭剧情交互")
                        .font(.caption).foregroundStyle(style.secondary)
                }
                renderedWebSection(layout: layout, document: document)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            Button { showSource = true } label: {
                Label("查看源码", systemImage: StorySafeSymbol.resolved(badgeIcon, fallback: "rectangle"))
            }
            .accessibilityIdentifier("story.htmlBlock.mode.source")
            Button { UIPasteboard.general.string = html } label: {
                Label("复制 HTML 源码", systemImage: "doc.on.doc")
            }
        }
        .accessibilityAction(named: "查看源码") { showSource = true }
        .accessibilityAction(named: "复制 HTML 源码") { UIPasteboard.general.string = html }
        .sheet(isPresented: $showSource) {
            StoryHTMLSourceSheet(source: html, title: badgeTitle + "源码")
        }
        .accessibilityIdentifier(accessibilityID ?? "story.htmlBlock.card")
    }

    private func renderedWebSection(layout: StoryHTMLHeightCache.Layout, document: String) -> some View {
        let estimate = measurement?.layout == layout ? measurement?.height : webChat?.access.heights.height(for: layout)
        let measuredHeight = estimate ?? (inline ? CGFloat(layout.tokens.baseFontSizePx) * 2 : 112)
        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                StorySandboxedWKWebView(
                    sessionID: storySessionID,
                    blockID: layout.blockID,
                    html: document,
                    tokens: layout.tokens,
                    interactiveBridgeEnabled: interactiveBridgeEnabled,
                    branchVariables: interactiveBridgeEnabled ? branchVariables : [:],
                    globalVariables: interactiveBridgeEnabled ? globalVariables : [:],
                    latestFloor: interactiveBridgeEnabled ? latestFloor : 0,
                    minHeight: minHeight,
                    maxHeight: maxHeight,
                    onHeightChange: { newHeight in
                        if let measurement, measurement.layout == layout, abs(measurement.height - newHeight) < 2 { return }
                        if measurement?.layout == layout,
                           StoryLiveWKWebViewPool.shared.didInteractRecently(within: 1.5) {
                            // A rendered HTML panel changed height right after a user tap inside a web card
                            // (e.g. expanding an in-card disclosure/tab): preserve viewport & release bottom-pin.
                            // Never release bottom-pin on automated initial CSS/font height ticks during cold open.
                            onWillMutateInlineLayout()
                        }
                        let updated = StoryHTMLHeightCache.Measurement(layout: layout, height: newHeight)
                        measurement = updated
                        webChat?.access.heights.store(updated)
                    },
                    onBridgeCommand: onBridgeCommand,
                    onPageFailure: { failedLayout = layout },
                    tracksActionOptions: tracksActionOptions
                )
                .frame(maxWidth: .infinity)
                .frame(height: max(minHeight, min(measuredHeight, maxHeight)))

                if estimate == nil {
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

            if measuredHeight > maxHeight + 1 {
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
}

@MainActor private struct StoryHTMLSourceSheet: View {
    let source: String
    var title = "前端源码"
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: source)
                    .font(.system(.caption, design: .monospaced))
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .accessibilityIdentifier("story.htmlBlock.sourceText")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("story.htmlBlock.mode.render")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(copied ? "已复制" : "复制") {
                        UIPasteboard.general.string = source
                        StoryHaptics.selection()
                        copied = true
                    }
                    .accessibilityLabel(copied ? "已复制" : "复制 HTML 源码")
                    .accessibilityIdentifier("story.htmlBlock.copySource")
                }
            }
        }
    }
}

// MARK: - Turn Narration Subview (Keeps Type Checking Fast)

/// Image markup and the visibility check are part of parsing a reply. Reuse
/// the result on scrolling, changes to the keyboard and a card remount.
struct StoryInlinePanelContent: Sendable {
    let cleanedHTML: String
    let prompts: [String]
    let isVisible: Bool
    let fallback: String?

    init(_ html: String, inlineFallback: String? = nil) {
        if let inlineFallback {
            let content = StoryFrontendBlockParser.inlineIllustrations(in: html, fallback: inlineFallback)
            cleanedHTML = content.html
            fallback = content.fallback
            prompts = content.prompts
            isVisible = content.prompts.isEmpty || !StoryTurnNarrationContentView.isBlankHTMLFragment(content.html)
            return
        }
        fallback = nil
        var textChunks: [String] = []
        var images: [String] = []
        for part in StoryImageTagParser.split(html) {
            switch part {
            case .text(let chunk): textChunks.append(chunk)
            case .imagePrompt(let prompt):
                let value = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { images.append(value) }
            }
        }
        self.cleanedHTML = images.isEmpty ? html : textChunks.joined()
        self.prompts = images
        self.isVisible = !StoryTurnNarrationContentView.isBlankHTMLFragment(cleanedHTML)
    }
}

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
    var preparedPanels: [Int: StoryInlinePanelContent] = [:]
    @Environment(\.storyInlineGlobals) private var inlineGlobals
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
            globalVariables: interactiveBridgeEnabled ? inlineGlobals : [:],
            latestFloor: interactiveBridgeEnabled ? turnSequence : 0,
            badgeTitle: "沉浸模板",
            badgeIcon: StorySafeSymbol.resolved("sparkles.rectangle.stack", fallback: "sparkles"),
            accessibilityID: "story.turn.template.\(turnSequence)",
            tracksActionOptions: true,
            onBridgeCommand: onBridgeCommand
        )
    }

    nonisolated private static let blankStripRegexes: [NSRegularExpression] = [
        #"<!--.*?(?:-->|\z)"#,
        #"<style\b[^>]*>.*?(?:</style\s*>|\z)"#,
        #"<template\b[^>]*>.*?(?:</template\s*>|\z)"#
    ].compactMap { try? NSRegularExpression(pattern: "(?is)\($0)") }

    nonisolated private static let scripts = try! NSRegularExpression(pattern: #"(?is)<script\b[^>]*>.*?(?:</script\s*>|\z)"#)
    nonisolated private static let blankTagStripRegex: NSRegularExpression? = try? NSRegularExpression(pattern: #"(?is)<[^>]+>"#)
    nonisolated private static let dynamicRoot = try! NSRegularExpression(
        pattern: #"(?i)<(?:div|section|main|article|output|form|aside|header|footer)(?=[\s>])"#)
    nonisolated private static let initializer = try! NSRegularExpression(
        pattern: #"(?is)<script\b(?![^>]*\stype\s*=\s*['"]?(?:application/(?:ld\+)?json|text/(?:plain|template)|importmap))[^>]*>\s*(?!</script)\S"#)

    nonisolated static func isBlankHTMLFragment(_ html: String) -> Bool {
        var stripped = html
        for regex in blankStripRegexes {
            let range = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
            stripped = regex.stringByReplacingMatches(in: stripped, options: [], range: range, withTemplate: "")
        }
        let executable = stripped
        let scriptRange = NSRange(stripped.startIndex..., in: stripped)
        let trimmed = scripts.stringByReplacingMatches(in: stripped, range: scriptRange, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        // If every remaining element is explicitly hidden and no visible text exists outside tags, treat as blank.
        let lowered = trimmed.lowercased()
        let hasMediaOrInteractive = lowered.contains("<img") || lowered.contains("<svg")
            || lowered.contains("<canvas") || lowered.contains("<button")
            || lowered.contains("<input") || lowered.contains("<table")
        if hasMediaOrInteractive {
            return false
        }
        // A mount may deliberately start hidden until its own script has
        // populated it. Data islands and scripts without a mount stay inert.
        if dynamicRoot.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil,
           initializer.firstMatch(in: executable, range: scriptRange) != nil { return false }
        if let tagRegex = blankTagStripRegex {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            let visibleText = tagRegex.stringByReplacingMatches(in: trimmed, options: [], range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if visibleText.isEmpty { return true }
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
                let images = StoryFormattedProseView.illustrationLayout(segments, preparedPanels)
                ForEach(Array(segments.enumerated()), id: \.offset) { idx, segment in
                    segmentView(segment, index: idx, renderHTMLPanels: renderHTMLPanels)
                        .environment(\.storyIllustrationOrdinal, images.offsets[idx])
                }
                .environment(\.storyIllustrationCounts, images.counts)
            }
        }
    }

    private func htmlPanel(_ html: String, index: Int, inline: Bool = false) -> some View {
        StoryHTMLBlockWebView(html: html, style: style, interactiveBridgeEnabled: interactiveBridgeEnabled,
                              branchVariables: interactiveBridgeEnabled ? branchVariables : [:],
                              globalVariables: interactiveBridgeEnabled ? inlineGlobals : [:],
                              latestFloor: interactiveBridgeEnabled ? turnSequence : 0, badgeTitle: "前端视图",
                              badgeIcon: "rectangle.3.group", inline: inline, accessibilityID: "story.turn.html.\(turnSequence).\(index)",
                              tracksActionOptions: !inline,
                              onBridgeCommand: onBridgeCommand)
    }

    @ViewBuilder
    private func segmentView(_ segment: StoryProseSegment, index: Int, renderHTMLPanels: Bool) -> some View {
        switch segment {
        case .prose(let proseText):
            let trimmed = proseText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                StoryFormattedProseView(text: trimmed, style: style)
                    .environment(\.storyIllustrationSegment, index)
            }
        case .inlineHTML(let source, let fallback):
            panelBlock(source, index: index, fallback: fallback, renderHTMLPanels: renderHTMLPanels)
        case .html(let htmlFragment):
            panelBlock(htmlFragment, index: index, fallback: nil, renderHTMLPanels: renderHTMLPanels)
        case .details(let summary, let body):
            StoryDetailsDisclosureCard(
                summary: summary,
                bodyText: body,
                style: style,
                accessibilityID: "story.turn.details.\(turnSequence).\(index)"
            )
            .environment(\.storyIllustrationSegment, index)
        case .comment(let commentText):
            let trimmed = commentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                StoryCommentCalloutCard(
                    text: trimmed,
                    style: style,
                    accessibilityID: "story.turn.comment.\(turnSequence).\(index)"
                )
                .environment(\.storyIllustrationSegment, index)
            }
        }
    }
}

extension StoryTurnNarrationContentView {
    @ViewBuilder
    private func panelBlock(_ source: String, index: Int, fallback: String?, renderHTMLPanels: Bool) -> some View {
        let content = preparedPanels[index] ?? StoryInlinePanelContent(source, inlineFallback: fallback)
        if content.isVisible {
            if renderHTMLPanels {
                htmlPanel(content.cleanedHTML, index: index, inline: fallback != nil)
            } else {
                StoryCollapsedHistoricalHTMLCard(source: source, style: style, floorLimit: floorLimit,
                                                 renderingEnabled: blockRenderEnabled, fallback: content.fallback) {
                    htmlPanel(content.cleanedHTML, index: index, inline: fallback != nil)
                }
                .id("\(turnSequence):\(index)")
            }
        }
        ForEach(Array(content.prompts.enumerated()), id: \.offset) { offset, prompt in
            StoryInlineImageCard(prompt: prompt, style: style, slot: "html-\(index)-\(offset)", ordinal: offset)
        }
    }
}

@MainActor private struct StoryCollapsedHistoricalHTMLCard<Panel: View>: View {
    let source: String, style: StoryResolvedStyle, floorLimit: Int, renderingEnabled: Bool
    var fallback: String? = nil
    @ViewBuilder let panel: () -> Panel
    @State private var expanded = false
    @State private var showSource = false
    @Environment(\.storyTheaterWillMutateInlineLayout) private var onWillMutateInlineLayout

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let fallback, !expanded || !renderingEnabled {
                StoryFormattedProseView(text: fallback, style: style)
            }
            Text(renderingEnabled ? "历史前端面板已收起（保留最近 \(floorLimit) 幕自动渲染）" : "前端渲染已关闭")
                .font(.footnote).foregroundStyle(style.secondary)
            StoryFittingRow {
                if renderingEnabled {
                    Button {
                        onWillMutateInlineLayout()
                        expanded.toggle()
                    } label: {
                        Text(expanded ? "收起交互视图" : "展开交互视图")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
                Button { showSource = true } label: {
                    Text("查看源码").frame(minWidth: 44, minHeight: 44)
                }
            }
            .buttonStyle(.bordered).font(.caption)
            if expanded && renderingEnabled { panel() }
        }
        .sheet(isPresented: $showSource) { StoryHTMLSourceSheet(source: source) }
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
    @Environment(\.storyTheaterWillMutateInlineLayout) private var onWillMutateInlineLayout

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
                onWillMutateInlineLayout()
                isExpanded.toggle()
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
    var presetPanel: StoryPresetThoughtPanel? = nil

    @State private var localExpandedOverride: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.storyTheaterWillMutateInlineLayout) private var onWillMutateInlineLayout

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
                onWillMutateInlineLayout()
                localExpandedOverride = !isExpanded
            } label: {
                HStack(spacing: 7) {
                    if isStreaming {
                        ProgressView()
                            .tint(style.secondary)
                            .scaleEffect(0.68)
                            .frame(width: 14, height: 14)
                    } else {
                        Image(systemName: StorySafeSymbol.resolved("brain.head.profile", fallback: "person.crop.circle"))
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
                if let presetPanel { presetPanel }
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

        let rawThinkingText = Text(isStreaming && !trimmedThinking.isEmpty ? "\(displayText) ▍" : displayText)
            .font(.footnote)
            .lineSpacing(5)
            .foregroundStyle(style.secondary.opacity(0.92))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

        let content = HStack(alignment: .top, spacing: 9) {
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(style.secondary.opacity(0.38))
                .frame(width: 2)
                .accessibilityHidden(true)

            if isStreaming {
                rawThinkingText
            } else {
                rawThinkingText.textSelection(.enabled)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)

        if displayText.count > 480 || isStreaming {
            HStack(alignment: .top, spacing: 9) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(style.secondary.opacity(0.38))
                    .frame(width: 2)
                    .padding(.vertical, 10)
                    .accessibilityHidden(true)

                StoryScrollableThinkingTextView(
                    text: isStreaming && !trimmedThinking.isEmpty ? "\(displayText) ▍" : displayText,
                    textColor: UIColor(style.secondary).withAlphaComponent(0.92),
                    selectable: !isStreaming
                )
            }
            .padding(.leading, 12)
            .frame(height: isStreaming ? 210 : 280)
        } else {
            content
        }
    }
}

/// Native read-only `UITextView` box for long Chain-of-Thought cards.
/// Replaces nested vertical SwiftUI `ScrollView` + `.textSelection(.enabled)` which triggers
/// iOS 16 `HostingScrollView` backward offset jumps inside the outer theater `ScrollView`.
@MainActor
private struct StoryScrollableThinkingTextView: UIViewRepresentable {
    let text: String
    let textColor: UIColor
    let selectable: Bool

    final class Coordinator {
        var lastText: String = ""
        var lastColorHex: String = ""
        var lastSelectable: Bool = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = selectable
        view.isScrollEnabled = true
        view.alwaysBounceVertical = true
        view.showsVerticalScrollIndicator = true
        view.scrollsToTop = false
        view.dataDetectorTypes = []
        view.textContainerInset = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 12)
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        applyText(to: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.isSelectable != selectable {
            uiView.isSelectable = selectable
            context.coordinator.lastSelectable = selectable
        }
        applyText(to: uiView, coordinator: context.coordinator)
    }

    private func applyText(to view: UITextView, coordinator: Coordinator) {
        let resolved = textColor.resolvedColor(with: view.traitCollection)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        let colorKey = "\(Int(r * 255)):\(Int(g * 255)):\(Int(b * 255)):\(Int(a * 255))"
        guard coordinator.lastText != text || coordinator.lastColorHex != colorKey else { return }
        coordinator.lastText = text
        coordinator.lastColorHex = colorKey
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.preferredFont(forTextStyle: .footnote),
            .foregroundColor: resolved,
            .paragraphStyle: paragraph
        ]
        view.attributedText = NSAttributedString(string: text, attributes: attrs)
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

    enum InlineRole: Equatable {
        case plain, narration, dialogue, innerThought, italic, bold, boldItalic, cursor
    }

    /// SwiftUI traverses nested Text concatenations when measuring and selecting.
    /// Merge adjacent runs of equal size as they arrive. Level n holds 2^n runs,
    /// keeping the depth logarithmic without splitting a selectable paragraph.
    static func joined<Piece>(
        from spans: [StoryProseInlineSpan], trailingCursor: Bool, layerDialogue: Bool,
        run: (String, InlineRole) -> Piece, join: (Piece, Piece) -> Piece
    ) -> Piece? {
        var levels: [Piece?] = []
        func append(_ text: String, _ role: InlineRole) {
            var block = run(text, role)
            var level = 0
            while level < levels.count {
                guard let older = levels[level] else {
                    levels[level] = block
                    return
                }
                levels[level] = nil
                block = join(older, block)
                level += 1
            }
            levels.append(block)
        }
        for span in spans {
            switch span {
            case .plain(let value):
                guard layerDialogue else { append(value, .plain); continue }
                for segment in StoryProseLayers.dialogueRuns(value) {
                    append(segment.text, segment.isDialogue ? .dialogue : .narration)
                }
            case .innerThought(let value): append(value, .innerThought)
            case .italic(let value): append(value, .italic)
            case .bold(let value): append(value, .bold)
            case .boldItalic(let value): append(value, .boldItalic)
            }
        }
        if trailingCursor { append(" •", .cursor) }
        // Lower levels hold the newest text. Prepend each remaining older block.
        var result: Piece?
        for case let block? in levels {
            if let tail = result { result = join(block, tail) }
            else { result = block }
        }
        return result
    }

    static func inlineText(
        from spans: [StoryProseInlineSpan],
        style: StoryResolvedStyle,
        trailingCursor: Bool = false,
        applyDialogueLayering: Bool = true
    ) -> Text {
        joined(from: spans, trailingCursor: trailingCursor,
               layerDialogue: applyDialogueLayering && style.dialogueLayeringEnabled,
               run: { value, role -> Text in
            let text = Text(verbatim: value)
            switch role {
            case .plain: return text.foregroundColor(style.foreground)
            case .narration: return text.foregroundColor(style.narrationSoftColor)
            case .dialogue: return text.fontWeight(.medium).foregroundColor(style.dialogueHighlightColor)
            case .innerThought: return text.font(style.innerThoughtFont).italic().foregroundColor(style.innerThoughtColor)
            case .italic: return text.italic().foregroundColor(style.foreground.opacity(0.92))
            case .bold: return text.bold().foregroundColor(style.foreground)
            case .boldItalic: return text.bold().italic().foregroundColor(style.foreground)
            case .cursor: return text.foregroundColor(style.accent)
            }
        }, join: { $0 + $1 }) ?? Text("")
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
private enum StoryParsedParagraphCache {
    enum Kind: Sendable {
        case sceneBreak
        case listItem(marker: String, isBullet: Bool, spans: [StoryProseInlineSpan])
        case innerThought([StoryProseInlineSpan])
        case sceneHeader(String)
        case dialogue(speaker: String?, spans: [StoryProseInlineSpan])
        case prose([StoryProseInlineSpan])
    }

    private static let maxEntries = 2000
    private static var storage: [String: Kind] = [:]
    private static var order: [String] = []

    static func resolve(_ paragraph: String, cacheable: Bool = true) -> Kind {
        if let hit = storage[paragraph] { return hit }
        let parsed = compute(paragraph)
        guard cacheable else { return parsed }
        if storage.count >= maxEntries, let oldest = order.first {
            order.removeFirst()
            storage.removeValue(forKey: oldest)
        }
        storage[paragraph] = parsed
        order.append(paragraph)
        return parsed
    }

    private static func compute(_ paragraph: String) -> Kind {
        if StoryProseInlineParser.isSceneBreak(paragraph) {
            return .sceneBreak
        }
        if let listItem = StoryProseLayers.listItem(paragraph) {
            let isBullet = listItem.marker == "-" || listItem.marker == "*" || listItem.marker == "•" || listItem.marker == "·"
            return .listItem(marker: listItem.marker, isBullet: isBullet, spans: StoryProseInlineParser.parse(listItem.body))
        }
        let spans = StoryProseInlineParser.parse(paragraph)
        if StoryProseRichText.isPureInnerThought(spans) {
            return .innerThought(spans)
        }
        if let sceneHeader = StoryProseParagraphView.parseSceneTransitionHeader(paragraph) {
            return .sceneHeader(sceneHeader)
        }
        if let dialogue = StoryProseParagraphView.parseDialogue(paragraph) {
            return .dialogue(speaker: dialogue.speaker, spans: StoryProseInlineParser.parse(dialogue.dialogueText))
        }
        return .prose(spans)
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

    fileprivate struct DialogueSegment {
        let speaker: String?
        let dialogueText: String
    }

    var body: some View {
        switch StoryParsedParagraphCache.resolve(paragraph, cacheable: !trailingCursor) {
        case .sceneBreak:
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

        case .listItem(let marker, let isBullet, let spans):
            let bodyText = StoryProseRichText.inlineText(
                from: spans,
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
                    Text(marker)
                        .font(.system(size: max(12, CGFloat(style.readingTypography.validated.fontSize) - 2), weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(style.accent)
                }
                renderedText(bodyText)
            }
            .padding(.leading, 8)
            .padding(.vertical, 1)

        case .innerThought(let spans):
            let richText = StoryProseRichText.inlineText(
                from: spans,
                style: style,
                trailingCursor: trailingCursor && selectable
            )
            HStack(alignment: .top, spacing: 9) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(style.innerThoughtColor.opacity(0.52))
                    .frame(width: 2)
                    .padding(.vertical, 3)
                    .accessibilityHidden(true)

                renderedText(richText)
            }
            .padding(.leading, 4)

        case .sceneHeader(let sceneHeader):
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

        case .dialogue(let speaker, let dialogueSpans):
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
                    if let speaker {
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

        case .prose(let spans):
            let richText = StoryProseRichText.inlineText(
                from: spans,
                style: style,
                trailingCursor: trailingCursor && selectable
            )
            renderedText(richText)
        }
    }

    fileprivate static func parseSceneTransitionHeader(_ paragraph: String) -> String? {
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

    fileprivate static func parseDialogue(_ paragraph: String) -> DialogueSegment? {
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
    @Environment(\.storyIllustrationCounts) private var turnCounts

    private typealias FormattedBlock = StorySessionTheaterView.FormattedProse

    private static let maxCacheEntries = 120
    private static var parseCache: [String: FormattedBlock] = [:]
    private static var parseCacheOrder: [String] = []
    private static var imageSplitCache: [String: [StoryImageSegment]] = [:]
    private static var imageSplitCacheOrder: [String] = []

    /// Count only rendered image tags, never intervening prose chunks or disclosure headers.
    /// Reuse HTML and prose parsing instead of rescanning the entire turn for every card.
    fileprivate static func illustrationLayout(_ segments: [StoryProseSegment], _ panels: [Int: StoryInlinePanelContent])
        -> (offsets: [Int], counts: [String: Int]) {
        var next = 0
        var counts: [String: Int] = [:]
        func count(_ prompt: String) {
            counts[prompt, default: 0] += 1
            next += 1
        }
        let offsets = segments.enumerated().map { index, segment in
            let start = next
            let text: String
            switch segment {
            case .prose(let value), .comment(let value), .details(_, let value): text = value
            case .inlineHTML(_, let fallback): text = fallback
            case .html(let value):
                if let panel = panels[index] {
                    for prompt in panel.prompts { count(prompt) }
                    return start
                }
                text = value
            }
            if text.range(of: "[img:", options: .caseInsensitive) != nil {
                for case .imagePrompt(let prompt) in cachedImageSplit(text.trimmingCharacters(in: .whitespacesAndNewlines)) { count(prompt) }
            }
            return start
        }
        return (offsets, counts)
    }

    private func imageCounts(_ segments: [StoryImageSegment]) -> [String: Int] {
        if !turnCounts.isEmpty { return turnCounts }
        var counts: [String: Int] = [:]
        for case .imagePrompt(let prompt) in segments { counts[prompt, default: 0] += 1 }
        return counts
    }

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
            let chapterTitles = StoryIllustrationSource.chapterTitles(for: imageSegments)
            let ordinals = StoryIllustrationScene.ordinals(for: imageSegments)
            let counts = imageCounts(imageSegments)
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(imageSegments.enumerated()), id: \.offset) { imageIndex, segment in
                    switch segment {
                    case .text(let proseChunk):
                        let trimmed = proseChunk.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            proseBlock(trimmed)
                        }
                    case .imagePrompt(let prompt):
                        StoryInlineImageCard(prompt: prompt, style: style, slot: "text-\(imageIndex)",
                                             chapterTitle: chapterTitles[imageIndex], ordinal: ordinals[imageIndex] ?? 0)
                    }
                }
            }
            .environment(\.storyIllustrationCounts, counts)
        } else {
            proseBlock(text)
        }
    }

    @ViewBuilder
    private func proseBlock(_ rawText: String) -> some View {
        let formatted = Self.parse(rawText)
        VStack(alignment: .leading, spacing: style.proseParagraphSpacing) {
            if let heading = formatted.chapterHeading {
                Text(heading)
                    .font(style.chapterHeadingFont)
                    .foregroundStyle(style.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(formatted.paragraphs.indices, id: \.self) { index in
                StoryProseParagraphView(paragraph: formatted.paragraphs[index], style: style)
                    .equatable()
            }
        }
    }

    private static func parse(_ raw: String) -> FormattedBlock {
        if let cached = parseCache[raw] {
            return cached
        }
        let result = StorySessionTheaterView.formatProse(StoryProseControls.cleaned(raw))
        if parseCache.count >= maxCacheEntries, let oldest = parseCacheOrder.first {
            parseCacheOrder.removeFirst()
            parseCache.removeValue(forKey: oldest)
        }
        parseCache[raw] = result
        parseCacheOrder.append(raw)
        return result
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
struct StoryInlineImageCard: View {
    let prompt: String
    let style: StoryResolvedStyle
    let slot: String
    var chapterTitle: String? = nil
    var ordinal: Int = 0

    @Environment(\.storyIllustrationOrdinal) private var priorImages
    @Environment(\.storyIllustrationCounts) private var promptCounts
    @Environment(\.storyIllustrationSource) private var source
    @Environment(\.storyCinemaDisplay) private var cinemaDisplay
    @State private var pendingLinks: StoryGalleryLinkIssue?
    @State private var galleryReadError: String?
    @Environment(\.storyIllustrationSegment) private var segmentIndex

    @Environment(\.storyCurrentSessionID) private var sessionID
    @Environment(\.storyWorldGenre) private var sessionWorldGenre
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.storyTheaterWillMutateInlineLayout) private var onWillMutateInlineLayout
    @AppStorage(AppAppearance.storageKey) private var appAppearanceRaw = ""
    @ObservedObject private var styleStore = StoryImageStyleObservableStore.shared
    @State private var customPrompt: String?
    @State private var draftPrompt: String = ""
    @State private var isEditingPrompt = false
    @State private var overrideStyleID: String?
    @State private var isStyleStripExpanded = false
    @State private var isControlsExpanded = false
    @State private var isPresentingStyleManager = false
    @State private var isPresentingVisualManager = false
    @State private var preview: StoryCinemaPreview?
    @State private var retakeTarget: StoryCinemaAction?
    @State private var lastTake: StoryCinemaTake?
    @State private var generatedImage: UIImage?
    @State private var fullImageURL: URL?
    @State private var galleryItemID: UUID?
    @State private var lastGeneratedComposedPrompt: String?
    @State private var recordedStyleID: String?
    @State private var isGenerating = false
    @State private var isQueued = false
    @State private var errorMessage: String?
    @State private var imageLoadTask: Task<Void, Never>?
    @State private var hasAutoTriggered = false
    @State private var cardVisible = false
    @State private var requestedAspect: CGFloat?
    @State private var savedAspect: CGFloat?

    private var scene: StoryIllustrationScene {
        StoryIllustrationScene(source: source?.atChapter(chapterTitle), slot: "\(segmentIndex)-\(slot)",
                               originalPrompt: prompt, imageIndex: priorImages + ordinal, promptCount: promptCounts[prompt])
    }

    private var cardKey: StoryGeneratedImageGalleryStore.GenerationKey {
        .init(sessionID: sessionID, sceneKey: scene.key)
    }

    private func imageAspect(_ size: String) -> CGFloat {
        let parts = size.lowercased().replacingOccurrences(of: "×", with: "x").split(separator: "x")
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 else { return 1 }
        return CGFloat(w) / CGFloat(h)
    }

    private var synchronousCachedItem: StoryGeneratedImageGalleryStore.Item? {
        guard galleryItemID == nil else { return nil }
        return StoryGeneratedImageGalleryStore.shared.cachedItem(for: sessionID, scene: scene, prompt: composedPrompt)
    }

    private var displayedIllustrationImage: UIImage? {
        if let generatedImage { return generatedImage }
        guard let item = synchronousCachedItem else { return nil }
        return item.cachedThumbnail(maxPixelSize: StoryLocalImageCache.cardPixels)
    }

    private var illustrationFrame: some View {
        let displayImage = displayedIllustrationImage
        let current = displayImage.map { $0.size.width / max(1, $0.size.height) }
        let cachedSizeAspect = (synchronousCachedItem?.record.take?.size).map(imageAspect)
        let resolvedFullURL = fullImageURL ?? synchronousCachedItem?.url
        return StoryIllustrationWidthLayout(aspect: current ?? savedAspect ?? cachedSizeAspect ?? requestedAspect ?? 1) {
            RoundedRectangle(cornerRadius: 12).fill(style.subtleSurface)
                .overlay {
                    if let displayImage {
                        StoryViewableIllustration(image: displayImage, cornerRadius: 12, fullImageURL: resolvedFullURL)
                            .contextMenu {
                                if !isGenerating {
                                    StoryCinemaRetakeMenu { retakeTarget = $0 }
                                }
                            }
                            .id(ObjectIdentifier(displayImage))
                            .transition(.opacity)
                            .opacity(isGenerating ? 0.66 : 1)
                    } else {
                        Image(systemName: StorySafeSymbol.resolved(style.worldMotif.symbol, fallback: "book.closed"))
                            .font(.title).foregroundStyle(style.accent.opacity(0.4))
                    }
                }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) {
            if errorMessage != nil && !isGenerating {
                Button("重试") { triggerGenerate(forceRestart: true) }
                    .font(.caption.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 44)
                    .background(style.surface, in: Capsule()).padding(8)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: displayImage.map { ObjectIdentifier($0) })
    }
    private var effectivePrompt: String {
        let candidate = customPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return candidate.isEmpty ? prompt : candidate
    }

    private var activeStyle: StoryImageStylePreset {
        styleStore.preset(for: overrideStyleID)
    }

    private struct PreviewTaskKey: Equatable {
        let preview: StoryCinemaPreview.Key
        let active: Bool
    }

    private var previewKey: StoryCinemaPreview.Key {
        .init(sessionID: sessionID, scene: scene, prompt: effectivePrompt, offset: lastTake?.offset ?? 0,
              editing: isPresentingVisualManager, genre: sessionWorldGenre)
    }

    private var consistencyResult: StoryVisualConsistencyResult {
        if let evidence = lastTake?.evidence, !isEditingPrompt {
            return .init(prompt: effectivePrompt, appliedNames: evidence.people, sceneAdaptedNames: [])
        }
        return preview?.consistency ?? .init(prompt: effectivePrompt, appliedNames: [], sceneAdaptedNames: [])
    }

    private var worldAnchoredResult: (prompt: String, appliedLabel: String?) {
        (preview?.prompt ?? effectivePrompt, preview?.label)
    }

    private var composedPrompt: String {
        StoryImageStylePreset.composePrompt(base: worldAnchoredResult.prompt, style: preview?.artEnabled == false ? nil : activeStyle)
    }

    private var hasPendingStyleChange: Bool {
        guard generatedImage != nil, let previous = lastGeneratedComposedPrompt, preview?.key == previewKey else { return false }
        if lastTake?.evidence != nil { return recordedStyleID != nil && activeStyle.id != recordedStyleID }
        let current = composedPrompt
        return previous != current && !previous.hasPrefix(current + "\n")
    }

    private var modalAppearance: LibraryAppearance {
        let appAppearance = AppAppearance.restored(from: appAppearanceRaw)
        return LibraryAppearance(
            colorScheme: style.isDark ? .dark : .light,
            appAppearance: appAppearance
        )
    }

    private var isImmersiveMinimal: Bool {
        (generatedImage != nil || galleryItemID != nil || synchronousCachedItem != nil)
            && !isGenerating && !isEditingPrompt && !isStyleStripExpanded
            && !isControlsExpanded && errorMessage == nil && galleryReadError == nil
            && pendingLinks?.includes(source?.sequence) != true
    }

    var body: some View {
        Group {
            if isImmersiveMinimal {
                illustrationFrame
                    .overlay(alignment: .bottomTrailing) {
                        Button {
                            StoryHaptics.selection()
                            onWillMutateInlineLayout()
                            isControlsExpanded = true
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.black.opacity(0.38), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .frame(minWidth: 44, minHeight: 44, alignment: .bottomTrailing)
                        .padding(6)
                        .accessibilityLabel("展开插画选项")
                        .accessibilityIdentifier("story.inlineImage.toolsToggle")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: StorySafeSymbol.resolved("photo.artframe", fallback: "photo"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.accent)
                    .accessibilityHidden(true)
                Text("画面生成")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.accent)

                Button {
                    StoryHaptics.selection()
                    onWillMutateInlineLayout()
                    isStyleStripExpanded.toggle()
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
                if generatedImage != nil && !isGenerating && !isEditingPrompt && errorMessage == nil && galleryReadError == nil {
                    Button {
                        StoryHaptics.selection()
                        onWillMutateInlineLayout()
                        isStyleStripExpanded = false
                        isControlsExpanded = false
                    } label: {
                        Text("收起")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(style.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(style.surface.opacity(0.85), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.inlineImage.toolsCollapse")
                }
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

            if generatedImage != nil || isGenerating || requestedAspect != nil || savedAspect != nil {
                illustrationFrame
            } else if imageLoadTask != nil {
                ProgressView("正在读取已保存的画面…").font(.caption)
            }
            if let lastTake, let submitted = lastGeneratedComposedPrompt {
                StoryCinemaEvidenceView(take: lastTake, submitted: submitted, appearance: modalAppearance,
                                        disabled: isGenerating || isEditingPrompt) { retakeTarget = .custom }
                    .id(galleryItemID)
            }
            StoryImageBatchProgressLine(sessionID: sessionID, scene: scene, appearance: modalAppearance)
            StoryImageVariantStrip(sessionID: sessionID, scene: scene, appearance: modalAppearance,
                                   disabled: isGenerating || isEditingPrompt)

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
                StoryFittingRow(spacing: 6) {
                    if let worldLabel = worldAnchoredResult.appliedLabel {
                        Label("世界观：\(worldLabel)", systemImage: StorySafeSymbol.resolved("globe.asia.australia", fallback: "globe"))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(style.accentSoft, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityIdentifier("story.inlineImage.worldBadge")
                    }

                    if !consistencyResult.appliedNames.isEmpty {
                        let adaptedSuffix = consistencyResult.sceneAdaptedNames.isEmpty ? "" : " · 装束随剧情"
                        Label(
                            "形象：\(consistencyResult.appliedNames.joined(separator: " / "))\(adaptedSuffix)",
                            systemImage: StorySafeSymbol.resolved("person.2.crop.square.stack", fallback: "person.2")
                        )
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(style.accentSoft, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityIdentifier("story.inlineImage.consistencyBadge")
                    }
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(style.accent)
                .multilineTextAlignment(.leading)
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

            if let sessionID, let pendingLinks, pendingLinks.includes(source?.sequence) {
                StoryGalleryLinkNotice(sessionID: sessionID, issue: pendingLinks, appearance: modalAppearance)
                    .id(sessionID)
            } else if let sessionID, let galleryReadError {
                Text(galleryReadError)
                    .font(.footnote).foregroundStyle(style.sealAccent)
                    .fixedSize(horizontal: false, vertical: true)
                Button("重新读取画廊") {
                    Task { await StoryGeneratedImageGalleryStore.shared.prepareGallery(sessionID: sessionID) }
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("story.inlineImage.retryGallery")
            }
            actionBarSection
                .disabled(imageLoadTask != nil && generatedImage == nil)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.subtleSurface.opacity(style.isDark ? 0.65 : 0.8), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(style.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
            }
        }
        .onChange(of: isEditingPrompt) { _ in
            onWillMutateInlineLayout()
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
        .sheet(item: $retakeTarget) { action in
            StoryCinemaRetakeSheet(sessionID: sessionID, scene: scene, prompt: effectivePrompt, style: activeStyle,
                                    action: action, offset: lastTake?.offset ?? 0, hasImage: galleryItemID != nil) { request in
                triggerGenerate(forceRestart: true, request: request)
            }
        }
        .task(id: PreviewTaskKey(preview: previewKey, active: !isImmersiveMinimal || displayedIllustrationImage == nil)) {
            let key = previewKey
            guard !key.editing else { return }
            if isImmersiveMinimal && displayedIllustrationImage != nil { return }
            let result = await StoryCinemaPreview.resolve(key)
            guard !Task.isCancelled, key == previewKey else { return }
            preview = result
            syncFromGalleryStore(for: composedPrompt)
            attemptAutoGenerateIfReady()
        }
        .onAppear {
            cardVisible = true
            if let sid = sessionID { StoryGeneratedImageGalleryStore.shared.ensureLoaded(for: sid) }
            syncFromGalleryStore(for: composedPrompt)
            attemptAutoGenerateIfReady()
        }
        .onChange(of: cinemaDisplay?.waiting) { waiting in
            if waiting == false { attemptAutoGenerateIfReady() }
        }
        .onChange(of: cardKey) { _ in
            if let galleryItemID,
               StoryGeneratedImageGalleryStore.shared.cachedItem(for: sessionID, scene: scene, prompt: composedPrompt)?.id == galleryItemID {
                syncFromGalleryStore(for: composedPrompt)
                return
            }
            imageLoadTask?.cancel()
            imageLoadTask = nil
            galleryItemID = nil
            fullImageURL = nil
            customPrompt = nil
            overrideStyleID = nil
            generatedImage = nil
            requestedAspect = nil
            savedAspect = nil
            lastGeneratedComposedPrompt = nil
            recordedStyleID = nil
            lastTake = nil
            retakeTarget = nil
            preview = nil
            hasAutoTriggered = false
            isEditingPrompt = false
            isStyleStripExpanded = false
            isControlsExpanded = false
            draftPrompt = ""
            errorMessage = nil
            syncFromGalleryStore(for: composedPrompt)
            attemptAutoGenerateIfReady()
        }
        .onReceive(StoryGeneratedImageGalleryStore.shared.$linkIssues) { issues in
            let issue = sessionID.flatMap { issues[$0] }
            if pendingLinks != issue { pendingLinks = issue }
        }
        .onReceive(StoryGeneratedImageGalleryStore.shared.$errors) { errors in
            let reason = sessionID.flatMap { errors[$0] }
            if galleryReadError != reason { galleryReadError = reason }
        }
        .onReceive(StoryGeneratedImageGalleryStore.shared.automaticChanges) { id in
            guard id == sessionID, cardVisible else { return }
            syncFromGalleryStore(for: composedPrompt)
            attemptAutoGenerateIfReady()
        }
        // @Published emits in willSet. Read a coherent snapshot only after the store mutation.
        .onReceive(StoryGeneratedImageGalleryStore.shared.$items) { _ in
            guard cardVisible else { return }
            Task { @MainActor in syncFromGalleryStore(for: composedPrompt) }
        }
        .onReceive(StoryGeneratedImageGalleryStore.shared.$generationStatuses) { statuses in
            guard cardVisible else { return }
            syncGenerationStatus(statuses[cardKey], from: .shared)
        }
        .onReceive(StoryGeneratedImageGalleryStore.shared.$loadedSessionIDs) { loaded in
            guard let sid = sessionID, loaded.contains(sid), cardVisible else { return }
            Task { @MainActor in
                guard sessionID == sid, cardVisible else { return }
                syncFromGalleryStore(for: composedPrompt)
                attemptAutoGenerateIfReady()
            }
        }
        .onDisappear {
            cardVisible = false
            imageLoadTask?.cancel()
            imageLoadTask = nil
            generatedImage = nil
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
            return generatedImage == nil ? "生成画面" : "再生成一张"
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
                    Label(primaryTitle, systemImage: StorySafeSymbol.resolved(primaryIcon, fallback: "photo"))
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
                        retakeTarget = .redraw
                    } label: {
                        Label("再拍一条", systemImage: "film")
                            .font(.caption.weight(.medium)).foregroundStyle(style.accent)
                            .padding(.horizontal, 10).frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("story.inlineImage.director")
                    StoryImageBatchButton(appearance: modalAppearance) { count in
                        triggerGenerate(forceRestart: true, count: count)
                    }
                    Button {
                        StoryHaptics.selection()
                        retakeTarget = .moment
                    } label: {
                        Label("换个瞬间", systemImage: StorySafeSymbol.resolved("camera.viewfinder", fallback: "camera"))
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
                        Label("切画风重绘", systemImage: StorySafeSymbol.resolved("paintpalette.fill", fallback: "paintpalette"))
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
                            systemImage: StorySafeSymbol.resolved("person.2.crop.square.stack", fallback: "person.2")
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
        guard cardVisible else { return }
        let status = store.generationStatus(for: sessionID, scene: scene)
        if let cached = store.cachedItem(for: sessionID, scene: scene, prompt: targetPrompt) {
            let changed = galleryItemID != cached.id
            if changed || (generatedImage == nil && imageLoadTask == nil) {
                galleryItemID = cached.id
                fullImageURL = cached.url
                lastGeneratedComposedPrompt = cached.prompt
                recordedStyleID = cached.record.styleID
                lastTake = cached.record.take
                if changed {
                    if cached.scene?.source != nil {
                        customPrompt = cached.record.basePrompt
                        overrideStyleID = cached.record.styleID
                    }
                    if savedAspect == nil, let size = cached.record.take?.size { savedAspect = imageAspect(size) }
                    errorMessage = nil
                }
                let cardPixels = StoryLocalImageCache.cardPixels
                if let fastHit = cached.cachedThumbnail(maxPixelSize: cardPixels) {
                    imageLoadTask?.cancel()
                    imageLoadTask = nil
                    generatedImage = fastHit
                    savedAspect = fastHit.size.width / max(1, fastHit.size.height)
                } else {
                    imageLoadTask?.cancel()
                    imageLoadTask = Task { @MainActor in
                        let image = await cached.thumbnailImage(maxPixelSize: cardPixels)
                        guard !Task.isCancelled, galleryItemID == cached.id else { return }
                        generatedImage = image
                        if let image { savedAspect = image.size.width / max(1, image.size.height) }
                        imageLoadTask = nil
                        if image == nil { errorMessage = "图片文件无法读取，可换一张或重新绘制。" }
                    }
                }
            }
            hasAutoTriggered = true
        } else if store.needsImageChoice(sessionID: sessionID, scene: scene, prompt: targetPrompt) {
            hasAutoTriggered = true
            errorMessage = "画廊有相似的旧图，无法确定是哪一张。已暂停此处自动绘制。"
        }
        syncGenerationStatus(status, from: store)
    }

    private func syncGenerationStatus(_ status: StoryGeneratedImageGalleryStore.GenerationStatus?,
                                      from store: StoryGeneratedImageGalleryStore) {
        switch status {
        case .queued, .generating:
            if let size = store.requestedSizes[cardKey] { requestedAspect = imageAspect(size) }
            isGenerating = true
            isQueued = status == .queued
            errorMessage = nil
            hasAutoTriggered = true
        case .cancelled:
            isGenerating = false
            isQueued = false
            requestedAspect = nil
            hasAutoTriggered = true
        case .failed(let message):
            isGenerating = false
            isQueued = false
            errorMessage = message
            hasAutoTriggered = true
        case nil:
            isGenerating = false
            isQueued = false
            requestedAspect = nil
            galleryReadError = sessionID.flatMap { store.errors[$0] }
        }
    }

    private func attemptAutoGenerateIfReady() {
        guard cardVisible, let sid = sessionID, source != nil,
              cinemaDisplay?.isReady != false || StoryInlineImageGuidance.mode() == .off,
              StoryGeneratedImageGalleryStore.shared.loadedSessionIDs.contains(sid),
              StoryImageRuntimeSettings.autoGenerateEnabled(),
              generatedImage == nil, galleryItemID == nil, imageLoadTask == nil,
              !isGenerating,
              !hasAutoTriggered,
              errorMessage == nil, galleryReadError == nil, preview?.key == previewKey else {
            return
        }
        triggerGenerate(forceRestart: false)
    }

    private func cancelGeneration() {
        StoryGeneratedImageGalleryStore.shared.cancelManagedGeneration(sessionID: sessionID, scene: scene)
        isGenerating = false
        isQueued = false
    }

    private func triggerGenerate(forceRestart: Bool = false, count: Int = 1, request: StoryCinemaRetakeRequest? = nil) {
        if !forceRestart, isGenerating { return }
        if let sid = sessionID, !StoryGeneratedImageGalleryStore.shared.loadedSessionIDs.contains(sid) {
            galleryReadError = StoryGeneratedImageGalleryStore.shared.errors[sid] ?? "画廊正在读取，请稍后再试。"
            return
        }
        errorMessage = nil
        let chosenStyle = request?.style ?? activeStyle
        let base = request?.prompt ?? effectivePrompt
        let retake = request?.retake ?? .init(offset: lastTake?.offset ?? 0)
        let store = StoryGeneratedImageGalleryStore.shared
        let started = store.enqueueManagedGeneration(
            sessionID: sessionID, scene: scene, style: chosenStyle, genre: sessionWorldGenre,
            promptToUse: composedPrompt, effectivePrompt: base, existingGalleryItemID: galleryItemID,
            retake: retake, automatic: !forceRestart, display: cinemaDisplay?.snapshot(), forceRestart: forceRestart, count: count
        )
        if started { hasAutoTriggered = true }
        syncGenerationStatus(store.generationStatus(for: sessionID, scene: scene), from: store)
    }
}

@MainActor
struct StoryImageGallerySheet: View {
    let sessionID: UUID
    let appearance: LibraryAppearance
    var defaultWorldGenre: StoryWorldGenre = .general
    @ObservedObject private var gallery = StoryGeneratedImageGalleryStore.shared
    @State private var selectedItemID: UUID?
    @State private var search = ""
    @State private var isPresentingVisualManager = false
    @Environment(\.dismiss) private var dismiss

    private var sessionItems: [StoryGeneratedImageGalleryStore.Item] {
        gallery.items(for: sessionID).filter { $0.record.containsSearchText(search) }
    }

    private var selectedItem: StoryGeneratedImageGalleryStore.Item? {
        guard let selectedItemID else { return nil }
        return gallery.items(for: sessionID).first(where: { $0.id == selectedItemID })
    }

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                if let links = gallery.linkIssues[sessionID] {
                    StoryGalleryLinkNotice(sessionID: sessionID, issue: links, appearance: appearance)
                        .id(sessionID)
                        .padding(.horizontal, LibraryAppearance.horizontalInset)
                        .padding(.top, 12)
                }
                if let issue = gallery.errors[sessionID] {
                    VStack(spacing: 12) {
                        Text(issue)
                        if gallery.linkIssues[sessionID] == nil {
                            Button("重新读取") { Task { await gallery.prepareGallery(sessionID: sessionID) } }
                        }
                    }
                    .padding()
                } else if sessionItems.isEmpty && !gallery.loadedSessionIDs.contains(sessionID) {
                    ProgressView("正在读取本局插画…")
                        .frame(maxWidth: .infinity).padding(.vertical, 56)
                } else if sessionItems.isEmpty && !search.isEmpty {
                    VStack(spacing: 12) {
                        Text("没找到对应画面")
                        Button("查看全部") { search = "" }
                    }
                    .padding()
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
            .searchable(text: $search, prompt: "章节、幕次、提示词或来源编号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        isPresentingVisualManager = true
                    } label: {
                        Label("形象库", systemImage: StorySafeSymbol.resolved("person.2.crop.square.stack", fallback: "person.2"))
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
            StoryGalleryDetailRoute(sessionID: sessionID, selectedItemID: $selectedItemID,
                                    appearance: appearance, defaultWorldGenre: defaultWorldGenre)
        }
        .accessibilityIdentifier("story.imageGallery.sheet")
        .task(id: sessionID) {
            await gallery.prepareGallery(sessionID: sessionID)
        }
    }
}

@MainActor
private struct StoryGalleryDetailRoute: View {
    let sessionID: UUID
    @Binding var selectedItemID: UUID?
    let appearance: LibraryAppearance
    let defaultWorldGenre: StoryWorldGenre
    @ObservedObject private var gallery = StoryGeneratedImageGalleryStore.shared

    var body: some View {
        if let item = gallery.items(for: sessionID).first(where: { $0.id == selectedItemID }) {
            StoryGalleryDetailSheet(item: item, appearance: appearance, defaultWorldGenre: defaultWorldGenre,
                                    onBrowse: { selectedItemID = $0 })
                .id(item.id)
        }
    }
}

@MainActor
private struct StoryGalleryGridCard: View {
    let item: StoryGeneratedImageGalleryStore.Item
    let appearance: LibraryAppearance
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                Rectangle().fill(appearance.subtleSurface)
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .overlay { StoryGalleryThumbnail(item: item) }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if item.scene != nil && item.record.isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, appearance.accent)
                                .padding(6)
                                .accessibilityLabel("当前选用")
                        }
                    }

                Text(item.record.sceneLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.foreground)
                    .lineLimit(2)
                Text(verbatim: StoryLongTextDisclosure.excerpt(item.record.basePrompt ?? item.prompt))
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
    @Environment(\.storyCinemaDisplay) private var cinemaDisplay
    let item: StoryGeneratedImageGalleryStore.Item
    let appearance: LibraryAppearance
    let defaultWorldGenre: StoryWorldGenre
    let onBrowse: (UUID) -> Void

    @ObservedObject private var gallery = StoryGeneratedImageGalleryStore.shared
    @ObservedObject private var styleStore = StoryImageStyleObservableStore.shared
    @State private var selectedStyleID: String
    @State private var draftPrompt: String
    @State private var isPresentingStyleManager = false
    @State private var isPresentingVisualManager = false
    @State private var preview: StoryCinemaPreview?
    @State private var retakeTarget: StoryCinemaAction?
    @State private var detailVisible = false
    @Environment(\.dismiss) private var dismiss

    init(
        item: StoryGeneratedImageGalleryStore.Item,
        appearance: LibraryAppearance,
        defaultWorldGenre: StoryWorldGenre = .general,
        onBrowse: @escaping (UUID) -> Void
    ) {
        self.onBrowse = onBrowse
        self.item = item
        self.appearance = appearance
        self.defaultWorldGenre = defaultWorldGenre
        // A director receipt can contain a long passage. Only legacy images need
        // to recover the original editable prompt and style from that text.
        if let basePrompt = item.record.basePrompt, let styleID = item.record.styleID {
            _selectedStyleID = State(initialValue: styleID)
            _draftPrompt = State(initialValue: basePrompt)
        } else {
            let parsed = StoryImageStyleObservableStore.splitExistingPrompt(
                item.prompt, presets: StoryImageStyleStore.allPresets()
            )
            _selectedStyleID = State(initialValue: item.record.styleID ?? parsed.styleID)
            _draftPrompt = State(initialValue: item.record.basePrompt ?? parsed.basePrompt)
        }
    }

    private var scene: StoryIllustrationScene {
        item.scene ?? .init(source: nil, slot: "legacy-\(item.id.uuidString)", originalPrompt: item.prompt)
    }

    private var isRegenerating: Bool {
        let phase = gallery.generationStatus(for: item.sessionID, scene: scene)
        return phase == .queued || phase == .generating
    }

    private var errorMessage: String? {
        if case .failed(let message)? = gallery.generationStatus(for: item.sessionID, scene: scene) { return message }
        return nil
    }

    private var previewKey: StoryCinemaPreview.Key {
        .init(sessionID: item.sessionID, scene: scene, prompt: draftPrompt, offset: item.record.take?.offset ?? 0,
              editing: isPresentingVisualManager, genre: defaultWorldGenre)
    }

    private var activeStyle: StoryImageStylePreset {
        styleStore.preset(for: selectedStyleID)
    }

    private var consistencyResult: StoryVisualConsistencyResult {
        if let evidence = item.record.take?.evidence, item.record.basePrompt == draftPrompt {
            return .init(prompt: draftPrompt, appliedNames: evidence.people, sceneAdaptedNames: [])
        }
        return preview?.consistency ?? .init(prompt: draftPrompt, appliedNames: [], sceneAdaptedNames: [])
    }

    private var worldAnchoredResult: (prompt: String, appliedLabel: String?) {
        (preview?.prompt ?? draftPrompt, preview?.label)
    }

    private var composedPromptPreview: String {
        StoryImageStylePreset.composePrompt(base: worldAnchoredResult.prompt, style: preview?.artEnabled == false ? nil : activeStyle)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    StoryGalleryVersionImage(item: item, appearance: appearance, disabled: isRegenerating,
                                             onBrowse: onBrowse, onRetake: { retakeTarget = $0 })
                    if isRegenerating {
                        Button("取消本次重绘", role: .cancel) {
                            gallery.cancelManagedGeneration(sessionID: item.sessionID, scene: scene)
                        }
                        .buttonStyle(.bordered)
                    } else if !item.record.isPluginImageCopy {
                        Button {
                            retakeTarget = .redraw
                        } label: {
                            Label("导演，请再拍一条", systemImage: "film")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("story.imageGallery.retake")
                    }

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

                        if item.sessionID != nil {
                            StoryFittingRow {
                                if let worldLabel = worldAnchoredResult.appliedLabel {
                                    Label("世界观：\(worldLabel)", systemImage: StorySafeSymbol.resolved("globe.asia.australia", fallback: "globe"))
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(appearance.accent)
                                }
                                if !consistencyResult.appliedNames.isEmpty {
                                    Label(
                                        "形象：\(consistencyResult.appliedNames.joined(separator: " / "))",
                                        systemImage: StorySafeSymbol.resolved("person.2.crop.square.stack", fallback: "person.2")
                                    )
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(appearance.accent)
                                } else if worldAnchoredResult.appliedLabel == nil {
                                    Text("配置世界观与角色形象，保持辨识度并贴合原著")
                                        .font(.caption2)
                                        .foregroundStyle(appearance.secondary)
                                }
                                Button {
                                    isPresentingVisualManager = true
                                } label: {
                                    Text("世界观与形象")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(appearance.accent)
                                        .padding(.horizontal, 10)
                                        .frame(minWidth: 44, minHeight: 44)
                                        .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if !activeStyle.promptTokens.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || !consistencyResult.appliedNames.isEmpty
                            || worldAnchoredResult.appliedLabel != nil {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("重绘预览 · 发送时再核对本镜头场记和导演设置")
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
        .sheet(item: $retakeTarget) { action in
            StoryCinemaRetakeSheet(sessionID: item.sessionID, scene: scene, prompt: draftPrompt, style: activeStyle,
                                    action: action, offset: item.record.take?.offset ?? 0, hasImage: item.url != nil) { request in
                regenerate(request)
            }
        }
        .task(id: previewKey) {
            let key = previewKey
            guard !key.editing else { return }
            // Keep the text field responsive while a player edits a long prompt.
            if preview != nil {
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
            let result = await StoryCinemaPreview.resolve(key)
            guard !Task.isCancelled, key == previewKey else { return }
            preview = result
        }
        .onAppear { detailVisible = true }
        .onDisappear { detailVisible = false }
    }

    private func regenerate(_ request: StoryCinemaRetakeRequest? = nil) {
        let trimmed = (request?.prompt ?? draftPrompt).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isRegenerating else { return }
        gallery.enqueueManagedGeneration(
            sessionID: item.sessionID, scene: scene, style: request?.style ?? activeStyle, genre: defaultWorldGenre,
            promptToUse: trimmed, effectivePrompt: trimmed, existingGalleryItemID: item.id,
            retake: request?.retake ?? .init(offset: item.record.take?.offset ?? 0), display: cinemaDisplay?.snapshot(), forceRestart: true
        ) { newID in
            if detailVisible { onBrowse(newID) }
        }
    }
}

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

    private var modeChoices: [(mode: StoryInlineImageGuidance.Mode, label: String)] {
        [(.off, "关闭"), (.inline, "主模型配图"), (.directImage, "直接智能生图"), (.directorAPI, "独立专业导演")]
    }

    private var modeExplanation: String {
        switch selectedMode {
        case .off: return "关闭自动插图引导，不改变预设自带的生图规则。"
        case .inline: return "正文模型同步写入镜头描述，每幕无需额外文字请求。"
        case .directImage: return "保存正文后，在本地选定画面。只给生图模型发送取景范围内的可见原文与允许使用的资料，不增加文字请求。"
        case .directorAPI: return "先保存正文，另请文字模型选择镜头。受辅助请求开关和预算约束，可单独配置导演模型。"
        }
    }

    private var isUsingCustomPrompt: Bool {
        customPromptText.trimmingCharacters(in: .whitespacesAndNewlines)
            != StoryInlineImageGuidance.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                StorySettingIcon(name: StorySafeSymbol.resolved("sparkles.rectangle.stack", fallback: "sparkles"), appearance: appearance)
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

            StoryFittingRow(spacing: 6) {
                ForEach(modeChoices, id: \.mode.rawValue) { item in
                    StorySettingChoice(title: item.label, selected: selectedMode == item.mode, appearance: appearance) {
                        StoryHaptics.selection()
                        selectedMode = item.mode
                        UserDefaults.standard.set(item.mode.rawValue, forKey: StoryInlineImageGuidance.modeKey)
                    }
                    .accessibilityIdentifier("\(accessibilityPrefix).mode.\(item.mode.rawValue)")
                }
            }
            Text(modeExplanation)
                .font(.caption).foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if selectedMode == .directImage {
                StoryCinemaScopeControl(appearance: appearance)
            }
            StoryCinemaSettingsButton(appearance: appearance)

            if selectedMode != .off {
                VStack(alignment: .leading, spacing: 8) {
                    StoryFittingRow(spacing: 6) {
                        Text("每回合生图数量")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("最多 \(maxImagesPerTurn) 张")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(appearance.secondary)
                    }
                    StoryFittingRow(spacing: 6) {
                        ForEach(1...4, id: \.self) { count in
                            StorySettingChoice(title: "\(count) 张", selected: maxImagesPerTurn == count, appearance: appearance) {
                                StoryHaptics.selection()
                                maxImagesPerTurn = count
                                UserDefaults.standard.set(count, forKey: StoryInlineImageGuidance.countKey)
                            }
                            .accessibilityIdentifier("\(accessibilityPrefix).count.\(count)")
                        }
                    }

                    StoryFittingRow(spacing: 6) {
                        Text("出图方式")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(selectedBatchMode == .sequential ? (reuseSceneReference ? "可沿用上一场景" : "不发送上一场景") : "独立并发更快")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                    }
                    StoryFittingRow(spacing: 6) {
                        ForEach(StoryIllustrationBatchMode.allCases, id: \.rawValue) { batch in
                            StorySettingChoice(
                                title: batch == .concurrent ? "独立并发" : "顺序绘制",
                                selected: selectedBatchMode == batch,
                                appearance: appearance
                            ) {
                                StoryHaptics.selection()
                                selectedBatchMode = batch
                                StoryInlineImageGuidance.setBatchMode(batch)
                            }
                            .accessibilityIdentifier("\(accessibilityPrefix).batch.\(batch.rawValue)")
                        }
                    }

                    if selectedBatchMode == .sequential {
                        Toggle(isOn: $reuseSceneReference) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("无其他参考时沿用前一镜场景")
                                Text("仅发送本分支更早的画面，用于场景布局。关闭参考图也会暂停此项。")
                                    .foregroundStyle(appearance.secondary)
                            }
                            .font(.caption)
                        }
                        .tint(appearance.accent)
                        .accessibilityIdentifier("\(accessibilityPrefix).reuseSceneReference")
                    }
                    if showsDirectorToggle && selectedMode.usesPostProcessing {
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
                            Text("允许发送插图参考图")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(appearance.foreground)
                            Text("按本镜头的身份附上定妆照。发型、服装等变化以这一刻的文字为准。关闭后同时停用场景和手动附图。")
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
                            Text("绘图时附上当时的场记。直绘的可见原文由「取景范围」控制。专业导演还会参考前两幕可见的收尾段落。")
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
                                Text("优先用导演专用档，其次用「摘要/任务」。仅在没有上述配置时跟随主模型。")
                                    .font(.caption2)
                                    .foregroundStyle(appearance.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .tint(appearance.accent)
                        .accessibilityIdentifier("\(accessibilityPrefix).directorFollowChat")
                        Text("自动导演需要对应模型的直发授权。专用档开启「允许作为后台任务/分流直发档」，摘要模型在「摘要/任务」点「立即开启」，主模型开启「续写时直接发送」。也可保留现有权限，按幕手动配图。")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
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

            if selectedMode == .inline || (selectedMode == .directorAPI && isUsingCustomPrompt) {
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
