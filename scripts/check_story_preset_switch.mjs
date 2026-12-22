// Only run the app's own API methods in an empty VM. No user packages or models.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
import test from 'node:test';

const source = name => readFileSync(new URL('../App/Story/' + name + '.swift', import.meta.url),'utf8');
const ph = source('StoryPersistentWebHost');
const gp = source('StoryGameplayEnhancementSheets');
const ui = source('StoryPresetSwitchBar');
function method(text, key) {
    const offset = text.indexOf(key);
    assert.ok(offset >= 0);
    const start = text.indexOf('function(', offset);
    let depth = 0;
    for (let i=start;i<text.length;i++) {
        if (text[i]==='{') depth++;
        if (text[i]==='}' && --depth===0) return text.slice(start,i+1);
    }
    assert.fail('missing method ' + key);
}

function page(text) {
    const calls=[], messages=[];
    const ctx={hostPageID:'p', presetName:'A',boundPresetName:'A',pNames:['A','B'],initialOAISettings:{},
        deepMergeObject:Object.assign, nextHostCallId:1, pendingHostCalls:{},
        postBridge:payload=>calls.push(payload),syncPresetEntriesToHost:()=>messages.push(true)};
    ctx.window=ctx;
    vm.createContext(ctx);
    ctx.TavernHelper={
        loadPreset:vm.runInContext('('+method(text, 'loadPreset: function')+')', ctx),
        setPreset:vm.runInContext('('+method(text, 'setPreset: function')+')', ctx)
    };
    vm.runInContext('const hostHelper=window.TavernHelper;',ctx);
    ctx.select=vm.runInContext('('+method(text,'selectPreset: function')+')',ctx);
    ctx.receive=vm.runInContext('('+method(text,'window.__stResolveHostCall = function')+')',ctx);
    return {ctx,calls,messages};
}

for (const [label,text] of [['resident',ph],['manual',gp]]) {
    test(label + ' forwards a request without changing the loaded preset or mixing replies',async()=>{
        const {ctx,calls}=page(text);
        const first=ctx.TavernHelper.loadPreset('B');
        const second=ctx.select(0);
        assert.deepEqual(calls.map(x=>x.name),['B','A']);
        assert.ok(calls.every(x=>x.type==='loadPreset'));
        assert.notEqual(calls[0].callId,calls[1].callId);
        ctx.receive(calls[1].callId,true,null);
        ctx.receive(calls[1].callId,false,null);
        ctx.receive(calls[0].callId,false,null);
        assert.equal(await first,false);
        assert.equal(await second,true);
        assert.equal(ctx.presetName,'A');
        assert.deepEqual(Object.keys(ctx.pendingHostCalls),[]);
        assert.equal(await ctx.select(9),false);
        assert.equal(calls.length,2);
    });
    test(label + ' rejects edits for another preset and keeps local aliases',()=>{
        const {ctx,messages}=page(text);
        assert.throws(()=>ctx.TavernHelper.setPreset('B',{prompts:[1]}),/active preset/);
        assert.deepEqual(messages,[]);
        for (const name of ['current','in_use','A']) ctx.TavernHelper.setPreset(name,{prompts:[name]});
        assert.equal(messages.length,3);
        assert.deepEqual(ctx.initialOAISettings.prompts,['A']);
    });
}

test('resident decision precedes the next bridge event and cancels a prepared or running turn',()=>{
    const dispatch=ph.split('case "loadPreset":')[1].split('case "saveMetadata":')[0];
    assert.match(dispatch,/callId\.hasPrefix\(pageID/);
    assert.doesNotMatch(dispatch,/startPageOperation|await /);
    const start=ph.indexOf('private func handleLoadPreset(');
    const end=ph.indexOf('// MARK: - WKUIDelegate',start);
    assert.ok(start>=0 && end>start,'missing native preset request boundaries');
    const block=ph.slice(start,end);
    assert.match(block,/request\.isCurrent\(\)/);
    assert.match(block,/workspace\?\.cancel\(\)/);
    assert.match(block,/abortVirtualTurn\(/);
    assert.doesNotMatch(block,/activePreset =|__stApplyActivePresetPayload|UserDefaults|await /);
    assert.match(source('StorySessionTheaterView'),/!workspace\.isSealed, resolvedPreset\?\.summary\.id == intent\.presetID/);
});
test('global selection requires native review and retires both old page types',()=>{
    assert.match(ui,/primaryButton: \.default\(Text\("切换全局"\)\)/);
    assert.match(ui,/reviewStoryPresetSwitch\(offer\.request, confirming: prior\)/);
    assert.match(ui,/center\.offer\?\.id == offer\.id, scenePhase == \.active/);
    assert.match(ui,/offer\.canConfirm\(\), pool\.existingHost/);
    assert.match(ui,/guard prior != nil[\s\S]*pool\.release\(sessionID:[\s\S]*retireManualPages[\s\S]*UserDefaults\.standard\.set/);
    assert.match(gp,/self\.webView === page && self\.closeTask == nil && self\.newestWrite == nil/);
    assert.match(gp,/context\.coordinator\.parent\.version\.summary\.id != version\.summary\.id/);
    assert.match(ph,/!pageWrites\.hasPendingWrites/);
});
