import Foundation
import Testing
@testable import ReaderDomain

struct StoryTavernLiveImportTests {
    @Test func pageStateAliasesStayInTheirOwnScopesForInlineAndPackageImports() throws {
        let text = #"""
        import{this_chid as i,name2 as who,characters as rows,setCharacterId}from"../../../../../../script.js";
        import{selected_group,is_group_generating as active}from"../../../../../group-chats.js";
        function inspect(who){return {who,active:'active',i:'this_chid'}}
        const capture=()=>[i,who,active,rows,selected_group];
        """#
        let source = try #require(URL(string: "https://example.invalid/repo/dist/host/entry.js"))
        let installer = StoryTavernRemoteInstaller.self
        let projected = installer.rewriteHostImports(in: text, source: source, root: "/repo")
        let inline = installer.rewriteHostImports(in: text)
        for result in [projected, inline] {
            #expect(result.contains("const {characters: rows,setCharacterId} = window.__stScriptModule;"))
            #expect(result.contains("const {selected_group} = window.__stGroupModule;"))
            #expect(result.contains("let i = window.__stScriptModule.this_chid;"))
            #expect(result.contains("window.__yjWatchHostValue?.('name2',()=>{who = window.__stScriptModule.name2;});"))
            #expect(result.contains("window.__yjWatchHostValue?.('is_group_generating',()=>{active = window.__stGroupModule.is_group_generating;});"))
            #expect(result.contains("function inspect(who){return {who,active:'active',i:'this_chid'}}"))
            #expect(result.contains("const capture=()=>[i,who,active,rows,selected_group];"))
        }
    }

    @Test func statusBindingsPreserveFalsyValuesAndLeaveSiblingAndNamespaceImportsAlone() throws {
        let source = try #require(URL(string: "https://example.invalid/repo/dist/entry.js"))
        let text = #"""
        import{online_status as state,streamingProcessor,is_send_press,isChatSaving as saving}from"/script.js";
        import * as group from "/scripts/group-chats.js";
        import {this_chid} from "../script.js";
        import {is_group_generating} from "/scripts/utils.js";
        const sample='import {name2} from "/script.js"';
        """#
        let result = StoryTavernRemoteInstaller.rewriteHostImports(in: text, source: source, root: "/repo")
        for (key, alias) in [("online_status", "state"), ("streamingProcessor", "streamingProcessor"),
                             ("is_send_press", "is_send_press"), ("isChatSaving", "saving")] {
            #expect(result.contains("let \(alias) = window.__stScriptModule.\(key);"))
            #expect(result.contains("window.__yjWatchHostValue?.('\(key)',()=>{\(alias) = window.__stScriptModule.\(key);});"))
        }
        #expect(result.contains("const group = window.__stGroupModule;"))
        #expect(result.contains(#"import {this_chid} from "../script.js";"#))
        #expect(result.contains("const {is_group_generating} = window.__stUtilsModule;"))
        #expect(result.contains(#"const sample='import {name2} from "/script.js"';"#))
    }
}
