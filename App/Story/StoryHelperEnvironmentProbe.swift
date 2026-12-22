import Foundation
import SwiftUI
import WebKit

/// A named client world has its own globals. Do not call into a plugin, walk
/// the document, enumerate storage, or publish the test through the page bridge.
@MainActor
final class StoryHelperEnvironmentProbe: ObservableObject {
    struct Report: Decodable {
        enum Result: String, Decodable {
            case ok, failed, unavailable, cancelled, timeout, untested

            var label: String {
                switch self {
                case .ok: "可用"
                case .failed: "失败"
                case .unavailable: "接口不可用"
                case .cancelled: "已取消"
                case .timeout: "超时"
                case .untested: "未测"
                }
            }
        }
        enum Cleanup: String, Decodable {
            case none, done, failed, unknown

            var label: String {
                switch self {
                case .none: "未创建"
                case .done: "已清理"
                case .failed: "清理失败"
                case .unknown: "清理未确认"
                }
            }
        }
        let worker: Result
        let crypto: Result
        let database: Result
        let workerCleanup: Cleanup
        let databaseCleanup: Cleanup
        let end: Result
    }

    @Published private(set) var report: Report?
    @Published private(set) var notice = "尚未检查"
    @Published private(set) var running = false
    @Published private(set) var stopping = false
    private let world = WKContentWorld.world(name: "dev.yuejing.helper-check")
    private weak var webView: WKWebView?
    private var attempt: UUID?
    private var retired = false

    func unavailable() {
        guard !running else { return }
        report = nil
        notice = "未测。请先加载已启用的本局扩展，等生成和审阅结束后再试。"
    }

    func begin(in view: WKWebView) {
        guard !running else { return }
        let id = UUID()
        attempt = id
        webView = view
        retired = false
        running = true
        stopping = false
        report = nil
        notice = "正在检查本页环境…"
        // Keep the named content world without importing the Swift WebKit overlay.
        view.__callAsyncJavaScript(Self.script, arguments: ["id": id.uuidString], inFrame: nil, in: world) { [weak self] value, error in
            let payload = error == nil ? value as? String : nil
            Task { @MainActor [weak self] in self?.finish(id, payload: payload) }
        }
        // The isolated script has its own clock and cleanup grace period.
        // This separate watchdog also covers a suspended or killed web process.
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.attempt == id else { return }
            self.stopScript(id)
            self.finish(id, payload: nil, timedOut: true)
        }
    }

    private func stopScript(_ id: UUID) {
        webView?.__callAsyncJavaScript(
            "const test=globalThis.__yjHelperTest; if(test?.id===id)test.stop('cancelled');",
            arguments: ["id": id.uuidString], inFrame: nil, in: world, completionHandler: { _, _ in }
        )
    }

    func cancel() {
        guard let id = attempt, !stopping else { return }
        stopping = true
        notice = "已申请取消，正在清理…"
        stopScript(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.finish(id, payload: nil)
        }
    }

    func pageRetired() {
        retired = true
        if running { cancel() }
        else if report != nil { notice = "扩展页或请求已变更，以下是上次检查的结果。" }
    }

    private func finish(_ id: UUID, payload: String?, timedOut: Bool = false) {
        guard attempt == id else { return }
        let cancelled = stopping
        attempt = nil
        webView = nil
        running = false
        stopping = false
        guard let payload, let received = try? JSONDecoder().decode(Report.self, from: Data(payload.utf8)) else {
            let status = cancelled ? "已取消" : (timedOut ? "检查超时" : "未收到有效结果")
            notice = status + "，资源与临时库清理未确认。"
            return
        }
        report = received
        if retired { notice = "页面或请求已变更，以下是变更前的检查回执。" }
        else if received.end == .timeout { notice = "检查超时，请核对清理结果。" }
        else if received.end == .cancelled { notice = "检查已取消，请核对清理结果。" }
        else { notice = "检查结束，结果只适用于本页。" }
    }

    static let script = #"""
    'use strict';
    return await new Promise(resolve=>{
      const result={worker:'untested',crypto:'untested',database:'untested',
                    workerCleanup:'none',databaseCleanup:'none',end:'ok'};
      let finished=false, stopped=false, grace;
      let worker=null, url=null, db=null, opening=false, deleting=false, owned=false, transaction=null;
      const name='yj-local-check-'+id;
      const deadline=setTimeout(()=>stop('timeout'),8000);
      function finish(){
        if(finished)return;
        finished=true;
        clearTimeout(deadline);
        clearTimeout(grace);
        if(globalThis.__yjHelperTest?.id===id)delete globalThis.__yjHelperTest;
        resolve(JSON.stringify(result));
      }
      function check(){
        if(!opening && !deleting && !db &&
           [result.worker,result.crypto,result.database].every(value=>value!=='untested'))finish();
      }
      function endWorker(status){
        if(result.worker!=='untested')return;
        result.worker=status;
        let clean=true;
        if(worker)try{worker.terminate();}catch(_){clean=false;}
        if(url)try{URL.revokeObjectURL(url);}catch(_){clean=false;}
        if(worker || url)result.workerCleanup=clean?'done':'failed';
        worker=url=null;
        check();
      }
      function closeDatabase(){
        if(!db)return;
        const current=db;
        db=null;
        try{current.close();}catch(_){if(owned)result.databaseCleanup='failed';check();return;}
        if(!owned){check();return;}
        deleting=true;
        result.databaseCleanup='unknown';
        const receipt=status=>{deleting=false;result.databaseCleanup=status;check();};
        try{
          const deletion=indexedDB.deleteDatabase(name);
          deletion.onsuccess=()=>receipt('done');
          deletion.onerror=()=>receipt('failed');
        }catch(_){receipt('failed');}
      }
      function endDatabase(status){
        if(result.database==='untested')result.database=status;
        transaction=null;
        closeDatabase();
        check();
      }
      function stop(reason){
        if(stopped || finished)return;
        stopped=true;
        clearTimeout(deadline);
        result.end=reason;
        grace=setTimeout(finish,2000);
        if(result.crypto==='untested')result.crypto=reason;
        endWorker(reason);
        if(transaction)try{transaction.abort();}catch(_){}
        endDatabase(reason);
      }
      globalThis.__yjHelperTest={id,stop};
      try{
        if(typeof Worker!=='function' || typeof Blob!=='function' || !URL.createObjectURL){
          endWorker('unavailable');
        }else{
          const code="self.onmessage=e=>self.postMessage(e.data==='probe'?'echo:probe':'invalid');";
          url=URL.createObjectURL(new Blob([code],{type:'application/javascript'}));
          worker=new Worker(url);
          worker.onmessage=e=>endWorker(e.data==='echo:probe'?'ok':'failed');
          worker.onerror=e=>{e.preventDefault();endWorker('failed');};
          worker.onmessageerror=()=>endWorker('failed');
          worker.postMessage('probe');
        }
      }catch(_){endWorker('failed');}
      (async()=>{
        let verdict='failed';
        try{
          if(!globalThis.crypto?.subtle?.digest)verdict='unavailable';
          else{
            const bytes=await crypto.subtle.digest('SHA-256',new Uint8Array([97,98,99]));
            const hex=Array.from(new Uint8Array(bytes),v=>v.toString(16).padStart(2,'0')).join('');
            if(hex==='ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad')verdict='ok';
          }
        }catch(_){}
        if(!stopped)result.crypto=verdict;
        check();
      })();
      function read(){
        if(stopped || !db)return;
        try{
          const read=transaction=db.transaction('sample','readonly');
          let matches=false;
          read.onabort=()=>endDatabase('failed');
          read.oncomplete=()=>endDatabase(matches?'ok':'failed');
          const request=read.objectStore('sample').get('key');
          request.onsuccess=()=>{matches=request.result==='fixed-value';};
        }catch(_){endDatabase('failed');}
      }
      try{
        if(!globalThis.indexedDB?.open || !indexedDB.deleteDatabase){endDatabase('unavailable');return;}
        const request=indexedDB.open(name,1);
        opening=true;
        result.databaseCleanup='unknown';
        request.onupgradeneeded=event=>{
          if(stopped || event.oldVersion!==0){request.transaction.abort();return;}
          // The only store we touch is one created by this exact open.
          try{request.result.createObjectStore('sample');owned=true;}
          catch(_){request.transaction.abort();}
        };
        request.onerror=()=>{
          opening=false;
          if(!owned)result.databaseCleanup='none';
          endDatabase('failed');
        };
        request.onsuccess=()=>{
          opening=false;
          db=request.result;
          if(!owned){result.databaseCleanup='none';endDatabase('failed');return;}
          if(stopped){endDatabase(result.end);return;}
          try{
            const write=transaction=db.transaction('sample','readwrite');
            write.onabort=()=>endDatabase('failed');
            write.oncomplete=read;
            write.objectStore('sample').put('fixed-value','key');
          }catch(_){endDatabase('failed');}
        };
      }catch(_){opening=false;endDatabase('failed');}
    });
    """#
}

@MainActor
struct StoryHelperEnvironmentView: View {
    let sessionID: UUID
    let appearance: LibraryAppearance
    let booting: Bool
    @StateObject private var probe = StoryHelperEnvironmentProbe()

    init(sessionID: UUID, appearance: LibraryAppearance, booting: Bool) {
        self.sessionID = sessionID
        self.appearance = appearance
        self.booting = booting
    }

    var body: some View {
        DisclosureGroup {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("仅在当前常驻页用固定样本检查，不运行助手、不读取已有数据库、不联网。会创建随机命名的临时库，写入一条合成记录，检查后删除。强制退出或清理失败可能留下这条记录。")
                    Text("子页权限可能不同，检查通过也不能证明某个插件可以运行。")
                        .foregroundStyle(appearance.secondary)
                    if probe.running {
                        Button("取消检查", role: .cancel) { probe.cancel() }
                            .disabled(probe.stopping)
                    } else {
                        Button("开始合成检查") {
                            guard let host = StoryPersistentWebHostPool.shared.existingHost(for: sessionID) else {
                                probe.unavailable()
                                return
                            }
                            host.checkHelperEnvironment(probe)
                        }
                        .disabled(booting)
                        .accessibilityIdentifier("story.tavern.helperEnvironment.start")
                    }
                    Text(probe.notice).foregroundStyle(appearance.sealAccent)
                    LabeledContent("Blob Worker 回显", value: probe.report?.worker.label ?? "未测")
                    LabeledContent("WebCrypto SHA-256", value: probe.report?.crypto.label ?? "未测")
                    LabeledContent("IndexedDB 写入与读回", value: probe.report?.database.label ?? "未测")
                    if let report = probe.report {
                        LabeledContent("Worker 与临时地址", value: report.workerCleanup.label)
                        LabeledContent("临时数据库", value: report.databaseCleanup.label)
                    }
                }
                .font(.footnote)
                .padding(.vertical, 8)
            }
            .frame(maxHeight: 300)
        } label: {
            Label("压缩助手环境检查", systemImage: "checkmark.shield")
                .font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(appearance.surface)
        .onDisappear { probe.cancel() }
    }
}
