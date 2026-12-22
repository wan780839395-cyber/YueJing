// Execute the production observer and bridge with a synthetic page and clock.
// No downloaded scripts, browsers, network or user chat are involved.
import strict from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

let checks = 0;
const assert = Object.fromEntries(['ok', 'equal', 'deepEqual', 'match'].map(name => [name, (...args) => {
  strict[name](...args);
  checks++;
}]));

const swift = readFileSync(new URL('../App/Story/StoryHTMLBlockWebView.swift', import.meta.url), 'utf8');
const maximumHeight = swift.match(/static let maximumAutomaticHeight = ([\d_]+)/)[1].replaceAll('_','');
const observer = new vm.Script(swift.split('static let heightObserverUserScript: String = """')[1].split('"""')[0]
  .replace('\\(maximumAutomaticHeight)',maximumHeight));

function element(height, tagName = 'DIV') {
  return {
    nodeType: 1, tagName, height, children: [], childNodes: [], reads: 0,
    style: { display: 'block', overflowY: 'visible' },
    getBoundingClientRect() { return { top: 0, width: 320, height: this.height }; }
  };
}

function page(wrapped) {
  const timers = new Map(), frames = [], handlers = {}, observed = new Set(), received = [];
  const body = element(0, 'BODY'), parent = wrapped ? element(0) : body;
  if (wrapped) body.children.push(parent);
  const card = element(120), hidden = element(900), script = element(800, 'SCRIPT');
  hidden.style.display = 'none';
  parent.childNodes = parent.children = [card, hidden, script];
  parent.style.paddingTop = '3px';
  parent.style.paddingBottom = '5px';
  card.style.marginBottom = '2px';
  let timerID = 0, resize, mutate, attached = true;
  const context = vm.createContext({
    document: { body, getElementById: id => wrapped && id === '__yj_root' ? parent : null },
    webkit: { messageHandlers: { yjHeight: { postMessage: h => { if (attached) received.push(h); } } } },
    getComputedStyle(node) { node.reads++; return node.style; },
    addEventListener(name, fn) { handlers[name] = fn; },
    requestAnimationFrame(fn) { frames.push(fn); },
    setTimeout(fn, delay) { timers.set(++timerID, { fn, delay }); return timerID; },
    clearTimeout(id) { timers.delete(id); },
    ResizeObserver: class { constructor(fn) { resize = fn; } observe(node) { observed.add(node); } },
    MutationObserver: class { constructor(fn) { mutate = fn; } observe() {} }
  });
  context.window = context;
  const frame = () => {
    assert.equal(frames.length, 1, 'one pending measurement for all notifications in a frame');
    frames.shift()();
  };
  const fire = delay => {
    const due = [...timers].filter(([, task]) => task.delay === delay);
    assert.equal(due.length, 1);
    timers.delete(due[0][0]);
    due[0][1].fn();
  };
  observer.runInContext(context);
  observer.runInContext(context);
  resize();
  frame();
  assert.deepEqual(received, [130]);
  assert.equal(card.reads, 1, 'one style lookup per measured child');
  assert.ok(observed.has(wrapped ? parent : card) && !observed.has(script));
  fire(120);
  fire(360);
  handlers.load();
  fire(48);
  frame();
  assert.deepEqual(received, [130], 'startup resampling of the same geometry stays silent');

  const before = card.reads;
  for (let i = 0; i < 100; ++i) {
    card.height = 180 + i;
    mutate([{ type: 'childList', target: card }]);
    resize();
  }
  assert.equal(card.reads, before, 'nested mutations do not re-scan visible children synchronously');
  fire(48);
  frame();
  assert.equal(card.reads, before + 1);
  assert.deepEqual(received, [130, 289]);
  attached = false;
  card.scrollHeight = 640;
  resize();
  fire(48);
  frame();
  assert.deepEqual(received, [130, 289]);
  attached = true;
  context.__yjMeasureHeight(true);
  frame();
  assert.deepEqual(received, [130, 289, 650], 'a remount recovers the event missed while detached');
  context.__yjMeasureHeight();
  fire(48);
  frame();
  assert.equal(received.length, 3);

  for (let i = 0; i < 120; ++i) {
    handlers.message({ data: { type: ['resizeIframe', 'resize', 'yjResize'][i % 3], height: 700.1 + i } });
  }
  frame();
  assert.deepEqual(received, [130, 289, 650, 820], 'explicit resize burst delivers its final value');
  handlers.message({ data: { type: 'resizeIframe', height: 821 } });
  frame();
  assert.equal(received.at(-1), 821, 'single-pixel explicit changes still apply');
  card.height = 151;
  card.scrollHeight = 0;
  for (const height of [-1, null, NaN, Infinity, 20001]) handlers.message({ data: { type: 'resize', height } });
  fire(48);
  frame();
  assert.equal(received.at(-1), 161, 'invalid manual requests remeasure real content and allow shrinking');
  if (!wrapped) {
    const extra = element(1200);
    body.children.push(extra);
    mutate([{ type: 'childList', target: body }]);
    assert.ok(observed.has(extra));
    fire(48);
    frame();
    assert.equal(received.at(-1), 1208);
  }
}

function bridgeProgram(enabled) {
  const source = swift.split('static func stscriptBridgeUserScript(')[1].split('// MARK: - Live LRU')[0];
  const bodies = source.split('invokeBody = """').slice(1).map(part => part.split('"""')[0]);
  const program = source.split('return """')[1].split('"""')[0].replace('\\(invokeBody)', bodies[enabled ? 0 : 1])
    .replace(/\\\\|\\n|\\r|\\t|\\"/g, m => JSON.parse('"' + m + '"'))
    .replace('\\(enabled ? "true" : "false")', String(enabled))
    .replace('\\(StorySandboxedWKWebView.stscriptMessageName)', 'yjSTscript')
    .replace('\\(initialChatJSON)', enabled ? '{"room":"A"}' : '{}')
    .replace('\\(initialGlobalJSON)', enabled ? '{"room":"G"}' : '{}')
    .replace('\\(contextPayload)', enabled ? '{"current":1,"chat":[{"mes":"A"},{"mes":"B"}]}' : '{}')
    .replace('\\(initialFloorValue)', enabled ? '4' : '0').replaceAll('\\(initialTheme)', 'light');
  return program;
}

async function bridge(enabled) {
  const program = bridgeProgram(enabled);
  const events = [], relayed = [], timers = [];
  class Field extends EventTarget {
    constructor() { super(); this.style = {}; this.content = ''; }
    setAttribute() {}
    get value() { return this.content; }
    set value(next) { this.content = next.replace(/\r\n?/g, '\n'); }
    click() { this.dispatchEvent(new Event('click')); }
  }
  const host = vm.createContext({
    __yjInlineMount: 'card-1', Event, HTMLTextAreaElement: Field, setTimeout(fn) { timers.push(fn); },
    document: { readyState: 'loading', getElementById() { return null; }, addEventListener() {},
      createElement() { return new Field(); } },
    webkit: { messageHandlers: { yjSTscript: { postMessage: msg => relayed.push(msg) } } }
  });
  host.window = host;
  new vm.Script(program).runInContext(host);
  host.eventOn('variables_updated', data => events.push([data.chat.room, data.global.room]));
  const scopes = host.getContext().variables;
  const initial = host.getContext().chat;
  for (const [api, initialRoom] of [[scopes.local,'A'], [scopes.global,'G']]) {
    assert.equal(api.room, enabled ? initialRoom : undefined);
    assert.equal(api.get('room'), enabled ? initialRoom : '');
    assert.equal(api.has('room'), enabled);
    assert.deepEqual(Object.keys(api), enabled ? ['room'] : []);
    if (!enabled) {
      assert.equal(api.set('room', 'hidden'), '');
      assert.equal(api.inc('n'), '');
      assert.equal(api.del('room'), false);
      assert.equal(api.get('room'), '');
    }
  }
  host.__yjSyncVariables();
  if (enabled) assert.equal(host.getContext().chat, initial);
  else assert.equal(host.getContext().chat.length, 0);
  host.__yjReplaceChat([{ mes: 'C' }, { mes: 'D' }, { mes: 'E' }]);
  host.__yjSyncVariables({ room: 'B' }, { room: 'H' }, 7);
  assert.equal(host.getLastMessageId(), enabled ? 2 : 0);
  assert.equal(host.getContext().chat.at(-1)?.mes, enabled ? 'E' : undefined);
  host.__yjSyncVariables({ room: 'D' }, { room: 'I' }, 8, { current: 0, chat: [{ mes: 'F' }] });
  assert.equal(host.getCurrentMessageId(), 0);
  assert.equal(host.getContext().chat.at(-1)?.mes, enabled ? 'F' : undefined);
  assert.deepEqual(events, enabled ? [['A', 'G'], ['B', 'H'], ['D', 'I']] : []);
  assert.deepEqual(relayed, []);
  assert.equal(scopes.local.get('room'), enabled ? 'D' : '');
  assert.equal(scopes.global.get('room'), enabled ? 'I' : '');

  // A card can use the prototype setter and then emit both DOM events, plus
  // a generate/send request, during one click. Text must remain opaque data.
  const field = host.document.getElementById('send_textarea');
  const button = host.document.getElementById('send_but');
  const choice = '“抬头” | /trigger\n下一行';
  const change = value => {
    Object.getOwnPropertyDescriptor(Field.prototype, 'value').set.call(field, value);
    for (const event of ['input', 'change']) field.dispatchEvent(new Event(event));
  };
  change(choice);
  host.getContext().generate();
  button.click();
  assert.equal(relayed.length, enabled ? 1 : 0);
  if (enabled) {
    assert.equal(relayed[0].command, '/setinput');
    assert.equal(relayed[0].form.value, choice);
    assert.equal(relayed[0].form.previous, '');
    assert.equal(relayed[0].form.mount, 'card-1');
    assert.equal(relayed[0].userTriggered, false);
  }
  timers.splice(0).forEach(fn => fn());
  field.value = choice + '\n第二个选项';
  field.dispatchEvent(new Event('change'));
  assert.equal(relayed.length, enabled ? 2 : 0);
  if (enabled) assert.equal(relayed[1].form.previous, choice);
  timers.splice(0).forEach(fn => fn());
  change(field.value);
  assert.equal(relayed.length, enabled ? 3 : 0, 'a distinct tap can refill a cleared editor');
  timers.splice(0).forEach(fn => fn());
  button.click();
  assert.equal(relayed.length, enabled ? 4 : 0);
  if (enabled) assert.match(relayed.at(-1).command, /^\/send /, 'an independent send stays on the confirmation path');
  timers.splice(0).forEach(fn => fn());
  field.value = '';
  field.value = '甲\r\n乙\r丙';
  field.dispatchEvent(new Event('input'));
  field.dispatchEvent(new Event('change'));
  host.getContext().generate();
  assert.equal(relayed.length, enabled ? 5 : 0, 'clearing and setting CRLF text must only write once');
  if (enabled) assert.equal(relayed.at(-1).form.value, '甲\n乙\n丙');

  // Run only the authored UI-test card in the same VM as the actual inline
  // bridge. A panel may indicate selection only after the matching reply.
  const fixture = readFileSync(new URL('../App/Testing/ReadingUITestFixture.swift', import.meta.url), 'utf8')
    .split('== "inlineChoice" {').at(-1).split('let opening = """')[1].split('"""')[0];
  const items = Array.from(fixture.matchAll(/data-title="([^"]+)" value="([^"]+)"/g),
    ([, title, value]) => ({dataset: {title}, textContent: title, value}));
  assert.equal(items.length, 2);
  host.document.querySelectorAll = () => items;
  new vm.Script(fixture.split('<script>')[1].split('</script>')[0]).runInContext(host);
  const titles = items.map(item => item.textContent);
  for (const [index, accepted] of [[0,true], [1,false], [1,true], [0,true]]) {
    timers.splice(0).forEach(fn => fn());
    const before = relayed.length;
    const result = host.pick(items[index]);
    assert.equal(relayed.length, before + Number(enabled));
    assert.deepEqual(items.map(item => item.textContent), titles);
    if (enabled) {
      const last = relayed.at(-1);
      assert.equal(last.command, '/setinput');
      assert.equal(last.form.value, items[index].value);
      host.__yjResolveSTscript(last.id, accepted ? last.form.value : '');
    }
    await result;
    if (enabled && accepted) items.forEach((item, i) => {
      titles[i] = (i === index ? '已选' : '') + item.dataset.title;
    });
    assert.deepEqual(items.map(item => item.textContent), titles, 'selection follows the native receipt');
  }
  if (enabled) {
    host.__yjSyncVariables({get:'value at get',score:'2',list:'[3,4]'}, {score:'9'}, 8);
    assert.equal(host.getContext().chatMetadata.variables.get, 'value at get');
    assert.equal(host.getContext().variables.local.get('get'), 'value at get');
    const start = relayed.length, local = scopes.local, global = scopes.global;
    assert.equal(local.inc('score'), 3);
    assert.equal(global.dec('score'), 8);
    assert.equal(local.get('score'), 3);
    assert.equal(local.add('name','east'), 'east');
    assert.equal(local.add('name',' gate'), 'east gate');
    assert.deepEqual(Array.from(local.add('list', 'a')), [3,4,'a']);
    assert.equal(local.get('list', {index:1}), 4);
    assert.equal(global.set('map','12',{index:'depth',as:'int'}), '12');
    assert.equal(global.get('x',{key:'map',index:'depth'}), 12);
    assert.equal(local.del('score'), true);
    assert.equal(local.has('score'), false);
    assert.equal(local.del('score'), false);
    assert.equal(global.get('score'), 8);
    assert.equal(global.del('score'), true);
    assert.equal(relayed.at(-1).command, '/flushglobalvar "score"');
    assert.equal(relayed.at(-2).command, '/flushvar "score"');
    assert.equal(relayed.length, start + 8);
    local.set('quoted | /trigger','text | /send');
    assert.equal(relayed.at(-1).command, '/setvar "quoted | /trigger" "text | /send"');
    host.__yjResolveSTscript(relayed.at(-1).id,'','declined');
    await Promise.resolve();
    assert.equal(local.has('quoted | /trigger'), false);
    global.set('x', 'stale');
    host.__yjSyncVariables({room:'checked'}, {x:'newer'}, 8);
    host.__yjResolveSTscript(relayed.at(-1).id,'','late');
    await Promise.resolve();
    assert.equal(global.get('x'), 'newer');
    strict.throws(() => local.set('bag',1,{index:1000000000}));
    assert.equal(local.has('bag'),false);
    const receipt = async (ok = true, request = relayed.at(-1)) => {
      assert.equal(request.form.variableReceipt,true);
      assert.equal(request.form.mount,'card-1');
      host.__yjResolveSTscript(request.id,ok ? 'ok' : '');
      await Promise.resolve();
    };
    const room = {score:2,list:[4,7],text:'abc'};
    host.__yjSyncVariables({room:JSON.stringify(room), 'room.score':'99'}, {'room.score':'33'},8);
    assert.equal(local.get('room.score'),99);
    assert.equal(local.del('room.score'),true);
    await receipt();
    assert.equal(local.get('room.score'),2);
    assert.equal(global.get('room.score'),33);
    assert.equal(local.inc('room.score'),3);
    assert.equal(host.getVariables().room.score,3);
    assert.equal(host.substituteParams('{{getvar::room.score}}'),'3');
    await receipt();
    host.__yjSyncVariables({room:JSON.stringify({...room,score:3})},{'room.score':'33'},8);
    assert.equal(local.get('room.score'),3);
    local.set('room.text','');
    assert.equal(local.get('room.text'),'');
    await receipt(false);
    assert.equal(local.get('room.text'),'abc');
    assert.equal(local.del('room.score'),true);
    assert.equal(local.has('room.score'),false);
    await receipt(false);
    assert.equal(local.get('room.score'),3);
    assert.equal(local.del('room.score'),true);
    await receipt();
    assert.equal(local.has('room.score'),false);
    assert.equal(global.get('room.score'),33);
    assert.equal(local.set('room.list.2',12),12);
    await receipt();
    assert.equal(local.get('room.list'),'[4,7,12]');
    assert.equal(local.del('room.list.0'),true);
    await receipt();
    assert.equal(local.get('room.list'),'[null,7,12]');
    assert.equal(local.get('room.list.1'),7);
    const before = relayed.length;
    strict.throws(()=>local.set('room.list.4',100));
    strict.throws(()=>local.set('room.text.nested','bad'));
    assert.equal(relayed.length,before);
    assert.equal(local.get('room.text'),'abc');
    local.set('room.text','older');
    const older = relayed.at(-1);
    local.set('room.text','newer');
    await receipt(false,older);
    assert.equal(local.get('room.text'),'newer');
    await receipt(false);
    assert.equal(local.get('room.text'),'abc');
    local.set('room.text','accepted');
    const accepted = relayed.at(-1);
    local.set('room.text','latest');
    await receipt(true);
    await receipt(false,accepted);
    assert.equal(local.get('room.text'),'latest');
    const legacy = host.setVar('room.text','different');
    await receipt();
    assert.equal(await legacy, 'different');
    assert.equal(local.get('room.text'),'different');
    assert.equal(host.getVariables().room.text,'different');
    const restore = host.getVariables();
    host.__yjSyncVariables(restore, {},8);
    assert.equal(host.getContext().variables.local.get('room.text'),'different');
    assert.equal(host.getContext().variables.local.has('room.score'),false);
    assert.equal(host.getContext().variables.local.get('room.list.2'),12);

    // A card can scroll offscreen while an event listener is suspended and
    // a write awaits approval. Its DOM may later be mounted in a new host.
    let resume, follow = 0;
    host.eventOn('handoff', () => new Promise(done => { resume = done; }));
    host.eventOn('handoff', () => { follow++; });
    const oldEvent = host.eventEmit('handoff', 'sample');
    field.value = 'unfinished';
    const priorTap = host.getContext().generate();
    local.set('room.text','unconfirmed');
    const oldWrite = relayed.at(-1);
    assert.equal(oldWrite.mount,'card-1');
    const oldCommand = host.triggerSlash('/echo wait');
    assert.equal(relayed.at(-1).mount,'card-1');
    const count = relayed.length;
    host.__yjReleaseInline('card-1');
    await strict.rejects(oldCommand,/未收到操作回执/);
    assert.equal(await priorTap,'');
    await strict.rejects(host.triggerSlash('/echo hidden'),/未挂载/);
    assert.equal(local.get('room.text'),'different');
    host.__yjInlineMount = 'card-2';
    host.__yjReleaseInline('card-1');
    host.__yjResolveSTscript(oldWrite.id,'ok');
    resume();
    await oldEvent;
    assert.equal(follow,0);
    assert.equal(relayed.length,count);
    assert.equal(local.get('room.text'),'different');
    await host.eventEmit('current','sample');
    assert.equal(relayed.length,count+1);
    assert.equal(relayed.at(-1).mount,'card-2');
    assert.equal(relayed.at(-1).relayEvent,'current');
  }
}

// A reader can use a state panel on an earlier floor while a newer reply
// arrives. Neither a read nor an edit of that state may touch chat variables.
async function messageScopes(enabled) {
  const posts=[];
  const w=vm.createContext({__yjInlineMount:'floor',document:{readyState:'loading',addEventListener(){},getElementById(){}},
    webkit:{messageHandlers:{yjSTscript:{postMessage:m=>posts.push(m)}}}});
  w.window=w;
  new vm.Script(bridgeProgram(enabled)).runInContext(w);
  const player={turn_id:'pair',sequence:2,is_user:true,mes:'',data:{name:'player'},extra:{image:'held.png'}};
  const reply={turn_id:'pair',sequence:2,swipe_id:2,mes:'reply',data:{name:'reply',stats:{n:3,items:['a']}},extra:{source:{n:1}}};
  const report={turn_id:'report',sequence:1,is_hearing_projection:true,mes:'report',data:{x:1},extra:{x:1},swipe_id:9};
  const initial=[{turn_id:'greeting',sequence:0,mes:'first'},report,player,reply];
  const scope={type:'message',message_id:-1};
  const sync=rows=>w.__yjSyncVariables({name:'chat',stats:{n:5}},{name:'world'},2,{current:3,chat:structuredClone(rows)});
  sync(initial);
  const rows=w.getChatMessages('0-last',{role:'user'});
  assert.ok(Array.isArray(rows));
  if (!enabled) {
    assert.equal(rows.length,0);
    assert.equal(Object.keys(w.getVariables(scope)).length,0);
    await w.replaceVariables({name:'not allowed'},scope);
    await w.setVariable('name','not allowed',scope);
    assert.equal(posts.length,0);
    return;
  }
  assert.equal(rows.length,1);
  assert.equal(rows[0].message_id,2);
  assert.equal(rows[0].message,'');
  assert.equal(rows[0].extra.image,'held.png');
  assert.equal(w.getChatMessages('*',{hide_state:'hidden'}).length,0);
  assert.equal((await w.TavernHelper.getChatMessages('last-2',{hide_state:'unhidden'})).length,2);
  assert.equal(w.getChatMessages('garbage').length,0);
  const detached=w.getChatMessages('-2--1',{role:'assistant',include_swipes:true})[0];
  assert.equal(detached.message_id,3);
  assert.equal(detached.data,detached.variables[2]);
  assert.equal(detached.swipes[2],'reply');
  assert.deepEqual(Object.keys(detached.swipes_data),['2']);
  detached.swipes_info[2].source.n=2;
  detached.data.stats.n=999;
  assert.equal(w.getContext().chat[3].extra.source.n,1);
  assert.equal(w.getContext().chat[3].variables[2].stats.n,3);
  assert.equal(w.getVariables('message').name,'reply');
  assert.equal(w.getVariables({type:'message',id:'-2'}).name,'player');
  assert.equal(w.getVariables({type:'message',message_id:'latest'}).name,'reply');
  assert.equal(w.getVariables('global').name,'world');
  assert.equal(w.getVariables().name,'chat');
  assert.equal(w.getVariable('stats.n',scope),3);
  for (const opts of ['preset','script','extension','character','other',{...scope,message_id:1},{...scope,message_id:4}]) {
    assert.equal(Object.keys(w.getVariables(opts)).length,0);
    await strict.rejects(w.replaceVariables({name:'blocked'},opts));
    await strict.rejects(w.setVariable('name','blocked',opts));
  }
  await strict.rejects(w.replaceVariables({ok:true},{...scope,message_id:0}));
  await w.replaceVariables(w.getVariables(scope),scope);
  assert.equal(posts.length,0);
  const refused=w.insertOrAssignVariables({stats:{n:5}},scope);
  const proposal=posts.at(-1);
  assert.equal(proposal.command,'replaceMessageVariables');
  assert.equal(proposal.form.previous.stats.n,3);
  assert.equal(proposal.form.variables.stats.items[0],'a');
  assert.equal(proposal.form.variables.stats.n,5);
  assert.equal(proposal.form.mount,'floor');
  w.__yjResolveSTscript(proposal.id,'');
  await strict.rejects(refused,/not saved/);
  assert.equal(w.getVariables(scope).stats.n,3);
  const pending=w.updateVariablesWith(async draft=>{ await Promise.resolve(); draft.stats.items.push('b'); },scope);
  w.__yjReplaceChat(structuredClone([...initial.slice(1),{turn_id:'new',sequence:3,data:{name:'new'}}]));
  await new Promise(resolve=>setImmediate(resolve));
  const accepted=posts.at(-1);
  assert.equal(accepted.form.turn_id,'pair');
  assert.equal(accepted.form.is_user,false);
  assert.equal(accepted.form.swipe_id,2);
  assert.equal(accepted.form.previous.stats.items.length,1);
  assert.equal(accepted.form.variables.stats.items.length,2);
  w.__yjResolveSTscript(accepted.id,'ok');
  assert.equal((await pending).stats.items.length,2);
  assert.equal(w.getCurrentMessageId(),2);
  assert.equal(w.getVariables({...scope,message_id:2}).stats.items.length,2);
  assert.equal(w.getVariables('message').name,'new');
  for (const change of [{swipe_id:3},{data:{name:'other writer'}},{is_hearing_projection:true}]) {
    sync(initial);
    const delayed=w.updateVariablesWith(async d=>{await Promise.resolve();d.name='late';},scope);
    sync([...initial.slice(0,-1),{...reply,...change}]);
    await strict.rejects(delayed);
  }
  sync(initial);
  const old=w.updateVariablesWith(async d=>{await Promise.resolve();d.name='late';},scope);
  w.__yjInlineMount='new-page';
  await strict.rejects(old,/replaced/);
  assert.equal(posts.length,2);
  assert.equal(w.getVariables().name,'chat');
  assert.equal(w.getVariables().stats.n,5);
}

function trustedClick() {
  const program = swift.split('static let clickObserver = """')[1].split('"""')[0];
  const received = [], timers = [];
  const client = vm.createContext({ webkit: { messageHandlers: { yjCardClick: { postMessage: msg => received.push(msg) } } },
    addEventListener(name, f) { this[name] = f; }, setTimeout(f) { timers.push(f); } });
  client.window = client;
  client.__yjInlineMount = 'mount-1';
  new vm.Script(program).runInContext(client);
  client.click({isTrusted:false});
  assert.deepEqual(received, []);
  client.click({isTrusted:true});
  assert.deepEqual(structuredClone(received), [{mount:'mount-1', active:true}]);
  client.__yjInlineMount = 'mount-2';
  timers.shift()();
  assert.deepEqual(structuredClone(received.at(-1)), {mount:'mount-1', active:false});
  client.click({isTrusted:true});
  assert.deepEqual(structuredClone(received.at(-1)), {mount:'mount-2', active:true});
  client.click({isTrusted:false});
  timers.shift()();
  assert.deepEqual(structuredClone(received.at(-1)), {mount:'mount-2', active:false});
}

if (process.argv.includes('--bridge-source')) {
  process.stdout.write(bridgeProgram(true));
  process.exitCode = 0;
} else {
  page(true);
  page(false);
  await bridge(true);
  await bridge(false);
  await messageScopes(true);
  await messageScopes(false);
  trustedClick();
  console.log(`OFFLINE_INLINE_HTML checks=${checks} native=0 network=0`);
}
