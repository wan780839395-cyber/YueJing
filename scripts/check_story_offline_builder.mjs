// Exercises just the first-party restrictions with a synthetic global object.
// No HTML file, plugin, real WebKit view, network or user file is opened.
import { readFileSync } from 'node:fs';
import { strict as assert } from 'node:assert';
import { Script, createContext } from 'node:vm';
import test from 'node:test';

const source = file => readFileSync(new URL('../App/Story/' + file + '.swift', import.meta.url), 'utf8');
const host = source('StoryOfflineBuilderHost');
const view = source('StoryOfflineBuilderView');
const library = source('StoryCastManagerView');
const exporter = source('StoryPluginFileExport');
const literal = name => host.split('static let ' + name + ' = """')[1].split('"""')[0];

test('first-party document restrictions remove device and network functions while keeping file objects', async () => {
  const sentinel = () => { throw new Error('network stub must never be invoked'); };
  const navigator = Object.create({sendBeacon: sentinel, geolocation: sentinel, clipboard: sentinel});
  const window = {navigator, File, Blob, FileReader: class {}, URL, fetch: sentinel,
    RTCPeerConnection: sentinel, webkitRTCPeerConnection: sentinel, XMLHttpRequest: sentinel,
    WebSocket: sentinel, Worker: sentinel, open: sentinel};
  Object.setPrototypeOf(window, {fetch: sentinel, WebSocket: sentinel, RTCPeerConnection: sentinel});
  const context = createContext({window, navigator});
  new Script(literal('restrictions')).runInContext(context);
  for (const key of ['fetch','XMLHttpRequest','WebSocket','RTCPeerConnection','webkitRTCPeerConnection',
                     'Worker','SharedWorker','WebTransport','BroadcastChannel','open']) {
    assert.equal(window[key], undefined);
    assert.equal(Reflect.set(window, key, sentinel), false);
  }
  for (const key of ['sendBeacon','geolocation','clipboard','mediaDevices','serviceWorker','credentials']) {
    assert.equal(navigator[key], undefined);
    assert.equal(Object.getPrototypeOf(navigator)[key], undefined);
  }
  for (const key of ['fetch','WebSocket','RTCPeerConnection']) {
    assert.equal(Object.getPrototypeOf(window)[key], undefined);
  }
  const input = new window.File([Uint8Array.from([137,80,78,71,13,10,26,10])], 'fixture.png', {type: 'image/png'});
  const blob = new window.Blob([await input.arrayBuffer()], {type: input.type});
  assert.equal(blob.size, input.size);
  assert.equal(typeof window.URL.createObjectURL, 'function');
  assert.equal(typeof window.FileReader, 'function');
});

test('CSP precedes selected content and admits no external, frame, form or executable URL sources', () => {
  const prefix = literal('prefix');
  const policy = prefix.match(/Content-Security-Policy" content="([^"]+)"/)[1];
  const directives = Object.fromEntries(policy.split(';').map(x => {
    const [directive, ...terms] = x.trim().split(/\s+/);
    return [directive, terms];
  }));
  for (const key of ['default-src','connect-src','frame-src','child-src','worker-src','manifest-src',
                     'object-src','form-action','base-uri']) {
    assert.deepEqual(directives[key], ["'none'"]);
  }
  assert.deepEqual(directives['script-src'], ["'unsafe-inline'"]);
  assert.deepEqual(directives['img-src'], ['data:', 'blob:']);
  assert.ok(host.includes('page = Self.prefix +'));
  assert.ok(host.includes('config.websiteDataStore = .nonPersistent()'));
  assert.ok(host.includes('injectionTime: .atDocumentStart, forMainFrameOnly: false'));
});

test('network content rules block the synthetic URL as a subresource, with an exact document exception', () => {
  const rules = JSON.parse(literal('rules'));
  function blocked(url, type) {
    let result = false;
    for (const {trigger,action} of rules) {
      if (trigger['resource-type'] && !trigger['resource-type'].includes(type)) continue;
      if (new RegExp(trigger['url-filter'], 'i').test(url)) result = action.type === 'block';
    }
    return result;
  }
  for (const url of ['https://example.invalid/a','http://localhost/','wss://example.invalid/x',
                     'ws://example.invalid/','ftp://localhost/f','file:///fixture','https://localhost/?x']) {
    assert.equal(blocked(url, 'document'), true);
    assert.equal(blocked(url, 'raw'), true);
  }
  assert.equal(blocked('https://localhost/', 'document'), false);
  assert.equal(blocked('https://localhost/', 'script'), true);
  assert.ok(host.indexOf('config.userContentController.add(block)') < host.indexOf('web.loadHTMLString(document.page'));
  assert.ok(host.includes('guard acceptsInitialRequest, action.targetFrame?.isMainFrame == true'));
  assert.ok(host.includes('windowFeatures: WKWindowFeatures) -> WKWebView? { nil }'));
});

test('one native launch gate, separate from selection, no shared bridge or automatic card input', () => {
  assert.ok(library.includes('StoryOfflineBuilderView()'));
  assert.ok(library.includes('StoryCharacterCardPackView(card: card)'));
  assert.equal(view.match(/await host\.open\(/g)?.length, 1);
  assert.ok(view.includes('guard trusted, scenePhase == .active, operation == nil, file?.id == selected.id'));
  assert.ok(view.includes('attempt = nil') && view.includes('operation?.cancel()'));
  assert.ok(host.includes('guard active == id else { return }'));
  for (const api of ['WKScriptMessageHandler', 'messageHandlers', 'setURLSchemeHandler', 'loadFileURL',
                     'loadFileRequest', 'loadRequest', 'StoryPersistentWebHost', 'StoryCharacterCardArchive',
                     'evaluateJavaScript', 'URLSession', 'LibraryService', 'UserDefaults', 'StorySession']) {
    assert.equal((host + view).includes(api), false);
  }
});

test('foreground main-document blob export only, user picks a copy, closing cancels transfer', () => {
  assert.ok(host.includes('StoryPluginFileExport(mode: .appearance)'));
  assert.ok(host.includes('files.policy(for: action, in: web)'));
  assert.ok(host.includes('files.adopt(download, from: action, in: web)'));
  assert.ok(host.includes('action.sourceFrame.isMainFrame') && host.includes('activationState == .foregroundActive'));
  assert.ok(host.includes('files.cancel()') && host.includes('active = nil'));
  const closed = host.split('func close()')[1].split('static func isInitialURL')[0];
  assert.ok(closed.includes('previous?.navigationDelegate = StoryBuilderShutdownDelegate.shared'));
  assert.ok(!closed.includes('navigationDelegate = nil'));
  const delegate = host.split('private final class StoryBuilderShutdownDelegate')[1];
  assert.ok(delegate.includes('!action.shouldPerformDownload'));
  assert.ok(delegate.includes('action.request.url?.absoluteString == "about:blank"'));
  assert.ok(delegate.includes('response.response.url?.absoluteString == "about:blank"'));
  assert.ok(view.includes('StoryPluginFileExportBar(files: host.files)'));
  assert.ok(exporter.includes('mode == .appearance ? ["png", "json"]'));
  assert.ok(exporter.includes('forExporting: [file], asCopy: true'));
});
