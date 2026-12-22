"""Source-level transition contracts, not Swift/WKWebView/UI execution."""
from pathlib import Path
import json

ROOT = Path(__file__).resolve().parents[1]
web = (ROOT / 'App/EPUB/EPUBWebView.swift').read_text(encoding='utf-8')
model = (ROOT / 'App/EPUB/EPUBReaderViewModel.swift').read_text(encoding='utf-8')
checks = []
failures = []


def require(condition, label):
    (checks if condition else failures).append(label)


def between(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0] if start in source else ''


ready = between(web, '            runtimeTrace.record(.locatorReady)', '        if payload.kind == .error')
ack = between(web, '    func acknowledgePresentation(for token:', '    /// Reject a current presentation')
require('transitionSnapshot?.removeFromSuperview()' not in ready,
        'locator ready does not uncover the transition before business readiness')
require('readinessTask?.cancel()' not in ready and 'if transitionSnapshot == nil' not in ready,
        'the original deadline remains live with or without a snapshot until acknowledgement')
require('activeRequest?.token == token, readyToken == token' in ack,
        'acknowledgement requires current full token and final locator readiness')
require('transitionSnapshot?.removeFromSuperview()' in ack and 'readinessTask?.cancel()' in ack,
        'accepted acknowledgement releases the cover and existing deadline')
require('readyToken != token || pendingPresentationToken == token' in web,
        'existing deadline can still fail a ready but unacknowledged transition without relying on snapshot success')
require('case preparing, navigating, rebasing, configuring, restoringWindow, awaitingPresentation, ready' in web,
        'diagnostic stage distinguishes business acknowledgement from DOM restore')
require('try await Task.sleep(for: .seconds(15))' in web,
        'readiness deadline is not enlarged')
marked = between(model, 'let marked = try await activeReader.markReady(expectedToken)', 'self.loading = false')
require('self.generation == gen' in marked and 'self.currentToken == expectedToken' in marked and
        'guard marked else' in marked and 'self.rejectUnconfirmedPosition(expectedToken)' in marked,
        'reject false or stale business readiness before publishing the position')
confirmed = between(marked, 'guard marked else', 'self.ready = true')
require('self.ready = true' in marked and 'let acknowledged = self.webView.controller?.acknowledgePresentation(for: expectedToken)' in confirmed and
        'guard acknowledged == true || (acknowledged == nil && self.searchReturn.pendingNavigation == nil) else' in confirmed and
        'self.handleLoadFailure(EPUBError.invalidPosition, token: expectedToken)' in confirmed and
        confirmed.index('acknowledgePresentation(for:') < confirmed.index('guard acknowledged') <
        confirmed.index('self.currentPosition = position') and 'await ' not in marked,
        'after gated markReady, accepted presentation and ready publication share one non-suspending main-actor turn')
error = between(model, '        case .error:', '        case .ready:')
require('generation = UUID()' in error and 'currentToken = nil' in error,
        'locator error synchronously invalidates queued markReady and late ready')
reject = between(model, 'private func rejectUnconfirmedPosition(', 'func suspend()')
invalid = between(model, 'guard let position = try? EPUBLocationScript.makeValidatedPosition(', 'return')
require('webView.controller?.rejectPresentation(for: token)' in reject and
        'handleLoadFailure(EPUBError.invalidPosition, token: token)' in reject and
        'webView.controller?.rejectPresentation(for: token)' in invalid and 'currentToken = nil' in invalid,
        'invalid position and failed current business readiness release/revoke presentation')
require('!request.preserveViewport, loadedDocumentPath != nil, transitionSnapshot == nil' in web and
        'transitionSnapshot.isUserInteractionEnabled = false' in web,
        'natural promotion stays uncovered and snapshots cannot intercept controls')
require('payload.sessionID == current.token.sessionID' in web and 'payload.epoch == current.token.epoch' in web and
        'self.generation == gen' in model and 'self.currentToken == expectedToken' in model,
        'session epoch generation and current-token rejection remain')
print(json.dumps({'passed': not failures, 'checks': checks, 'failures': failures,
                  'native_executed': 0, 'swift_compiled': False, 'device_verified': False}, ensure_ascii=False, indent=2))
raise SystemExit(bool(failures))
