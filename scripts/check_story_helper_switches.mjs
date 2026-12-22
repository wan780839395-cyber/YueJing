// Run the app's own helper bridge in isolation. No package, model, storage or user files.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
import test from 'node:test';

const source = name => readFileSync(new URL('../App/Story/' + name + '.swift',import.meta.url),'utf8');
const runtime = new vm.Script(source('StoryTavernBrowserRuntime').split('static let javascript = #"""')[1].split('"""#')[0]);
function openPage(standalone=false) {
    const buttons=[], posted=[];
    const ctx={event_types:{},eventSource:{},extensionSettings:{},chat:[],name1:'P',name2:'C'};
    const web={
        SillyTavern:{getContext:()=>ctx},TavernHelper:{
            getVariables:()=>({}), appendInexistentScriptButtons:rows=>buttons.push(...rows)
        },__stScriptModule:{},__stEventSource:ctx.eventSource
    };
    web.window=web;
    runtime.runInNewContext(web);
    // A user has enabled an originally disabled task, and separately disabled another.
    const helper=id=>({id,enabled:false,button:{enabled:true,buttons:[{name:id,visible:true}]}});
    const tasks=[
        {id:'on',name:'on',scope:'preset',commands:'',autoEnabled:true,disabled:false,
         helper:helper('on'),savedData:{answer:42}},
        {id:'off',name:'off',scope:'preset',commands:'',autoEnabled:false,disabled:true,
         helper:{id:'off',name:'off',enabled:false}}
    ];
    const independent=[{id:'other',scope:'global',helper:helper('other')}];
    if (standalone) independent.push({id:'on',scope:'global',disabled:false,helper:helper('on'),savedData:{answer:9}});
    const page=web.__yjInstall({session:'branch',preset:'preset',presetVariables:{answer:0}},tasks,independent,
        payload=>posted.push(payload),async()=>{throw Error('No calls expected');});
    return {page,web,buttons,writes:()=>posted.filter(row=>row.type==='scriptVariables')};
}

const lookup = id=>({type:'script',scope:'preset',script_id:id});
test('manual and resident hosts send an explicit task switch, with no data on disabled shells',()=>{
    const swift=source('StoryGameplayEnhancementSheets').split('static func serializeTasksForJS(')[1].split('static func inferModelMetadata(')[0];
    const blocked=swift.split('if !allowTaskBodies || t.disabled {')[1].split('return blocked')[0];
    assert.match(blocked,/"disabled": true/);
    assert.doesNotMatch(blocked,/savedData/);
    assert.match(swift,/"disabled": t\.disabled/);
    assert.match(source('StoryPersistentWebHost'),/serializeTasksForJS\(/);
});
test('reenabling an imported helper restores its buttons and saved data without enabling other plugins',()=>{
    const {web,buttons}=openPage();
    assert.deepEqual(buttons.map(row=>row.name),['on']);
    assert.deepEqual(Array.from(web.getScriptTrees('preset'),row=>row.enabled),[true,false]);
    assert.equal(web.getScriptTrees('global')[0].enabled,false);
    assert.equal(web.getVariables(lookup('on')).answer,42);
});
test('a standalone helper receives its local switch and cannot displace a namesake on a manual preset page',()=>{
    const manual=source('StoryGameplayEnhancementSheets').split('var manualItems: [[String: Any]] = []')[1].split('let manualItemsPayload')[0];
    assert.match(manual,/if currentVersion\.summary\.id == "tavern-script",\s*let bundle = StoryPluginBundleStorage/);
    assert.match(manual,/"disabled": false/);
    assert.match(source('StoryPersistentWebHost'),/item\["disabled"\] = false\s+item\["helper"\] = helper/);
    assert.equal(openPage().page.selectedItem('on').scope,'preset');
    const {web,writes}=openPage(true);
    const target={type:'script',scope:'global',script_id:'on'};
    assert.equal(web.getScriptTrees('global')[1].enabled,true);
    assert.equal(web.getVariable('answer',target),9);
    web.setVariable('answer',10,target);
    assert.equal(web.getVariable('answer',lookup('on')),42);
    assert.deepEqual(writes().map(row=>[row.scope,row.id,row.variables.answer]),[['global','on',10]]);
});
test('a disabled shell cannot overwrite unprojected data through variable helpers',async()=>{
    const {web,writes}=openPage();
    const target=lookup('off');
    web.replaceVariables({answer:1},target);
    web.setVariable('answer',2,target);
    await web.updateVariablesWith(async()=>({answer:3}),target);
    assert.equal(writes().length,0);
    assert.equal(web.getVariable('answer',target),undefined);
    web.setVariable('answer',4,lookup('on'));
    web.setVariable('answer',5,{type:'preset'});
    assert.deepEqual(writes().map(row=>[row.scope,row.id,row.variables.answer]),[
        ['preset','on',4],['presetData','preset',5]
    ]);
});
test('mixed tree replacement is checked before any active row changes',()=>{
    const {web,writes}=openPage();
    const tree=web.getScriptTrees('preset');
    tree[0].data.answer=100;
    tree[1].data.answer=101;
    assert.throws(()=>web.replaceScriptTrees(tree,'preset'));
    assert.equal(writes().length,0);
    assert.equal(web.getVariable('answer',lookup('on')),42);
    delete tree[1].data.answer;
    web.replaceScriptTrees(tree,'preset');
    assert.equal(web.getVariable('answer',lookup('on')),100);
    assert.deepEqual(writes().map(row=>row.id),['on']);
});
