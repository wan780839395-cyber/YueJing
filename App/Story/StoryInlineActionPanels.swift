import Combine
import Foundation
import ReaderDomain

/// One theater can display several documents for the same turn. Keep their
/// observations separate and publish only changes to the native action bar.
@MainActor
final class StoryInlineActionPanels {
    typealias Scope = StoryActionSuggestions.Scope
    @Published private(set) var presented: Scope?
    private var active: Set<UUID> = []
    private var owner: Scope?
    private var scheduled = false

    func update(_ ticket: UUID, in scope: Scope, available: Bool) {
        if available {
            if owner != scope { active.removeAll() }
            owner = scope
            guard active.insert(ticket).inserted else { return }
        } else {
            guard active.remove(ticket) != nil else { return }
        }
        publishIfNeeded()
    }

    func reset() {
        active.removeAll()
        owner = nil
        publishIfNeeded()
    }

    private var current: Scope? { active.isEmpty ? nil : owner }

    // Releasing a document may happen inside updateUIView. A replacement
    // can also be mounted in the same turn of the main run loop.
    private func publishIfNeeded() {
        guard current != presented, !scheduled else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            scheduled = false
            if current != presented { presented = current }
        }
    }

    /// Installed only in WebKit's isolated world. Sends a boolean and a
    /// native observation ID. Never reads a choice value or fires a control.
    nonisolated static let observer = #"""
    (() => {
      let stop;
      window.__yjWatchOptions = ticket => {
        stop?.();
        stop = null;
        if (!ticket) return;
        const handler = window.webkit.messageHandlers.yjCardOptions;
        const region = ':is(choices,options,.option-region,#option-region,.oracle-panel,#oracle-panel)';
        const controls = ':is(button,input[type="button"],input[type="submit"],input[type="radio"],' +
          '[role="button"],[role="option"],[role="radio"],[onclick])';
        const unavailable = '[hidden],[inert],[aria-hidden="true" i],[aria-disabled="true" i]';
        function usable(element) {
          if (element.matches(':disabled,[disabled],input[type="hidden"]') || element.closest(unavailable)) return false;
          if (element.checkVisibility && !element.checkVisibility()) return false;
          const style = getComputedStyle(element);
          if (style.visibility !== 'visible' || style.pointerEvents === 'none') return false;
          for (let node = element; node; node = node.parentElement) {
            // A closed disclosure can retain the old button rectangle.
            if (node.localName === 'details' && !node.open &&
                !node.querySelector(':scope > summary')?.contains(element)) return false;
            const css = getComputedStyle(node);
            if (css.opacity === '0' || css.contentVisibility === 'hidden' || css.display === 'none') return false;
            // Collapsing a panel can leave its button at full size. A fixed
            // or absolutely positioned button may escape that clipping box.
            if (node !== element && css.display !== 'contents' && css.display !== 'inline' &&
                (/(hidden|clip)/.test(css.overflowY) && !node.clientHeight ||
                 /(hidden|clip)/.test(css.overflowX) && !node.clientWidth)) {
              if (!['absolute','fixed'].includes(style.position) || node.contains(element.offsetParent)) return false;
            }
          }
          const box = element.getBoundingClientRect();
          return box.width > 0 && box.height > 0;
        }
        let previous, frame = 0;
        function check() {
          frame = 0;
          const available = Array.prototype.some.call(document.querySelectorAll(region + ' ' + controls), usable);
          if (previous === available) return;
          previous = available;
          handler.postMessage({ticket, available});
        }
        const schedule = () => { if (!frame) frame = requestAnimationFrame(check); };
        const changes = new MutationObserver(schedule);
        // Any author attribute (including data-*) can drive a CSS selector.
        // Form state such as :checked can change without mutating the DOM.
        changes.observe(document, {subtree:true, childList:true, attributes:true, characterData:true});
        const layout = new ResizeObserver(schedule);
        layout.observe(document.documentElement);
        const events = ['resize','load','toggle','input','change','reset','transitionend','animationend'];
        events.forEach(name => window.addEventListener(name, schedule, true));
        stop = () => {
          changes.disconnect();
          layout.disconnect();
          events.forEach(name => window.removeEventListener(name, schedule, true));
          if (frame) cancelAnimationFrame(frame);
        };
        check();
      };
    })();
    """#
}
