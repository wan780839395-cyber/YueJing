'use strict';
// Exercise the production locator with deterministic synthetic geometry. Counts are
// Range.getClientRects calls, not WebKit timings or a device frame-rate measurement.
const assert = require('node:assert/strict');
const { harness } = require('./check_epub_horizontal_script.cjs');
const pages = ['a'.repeat(100), '😀' + 'b'.repeat(98), 'c'.repeat(100)];
const plain = value => JSON.parse(JSON.stringify(value)); // Separate VM realms.

function fireTimer(h) {
    assert.equal(h.timers.size, 1);
    const [[id, callback]] = h.timers;
    h.timers.delete(id);
    callback();
    return h.messages.at(-1);
}

function reflow(h) {
    h.window.innerWidth = 400;
    h.model.perPage = 75;
    h.model.pages = 4;
    h.emit('resize');
    h.flush();
    return h.messages.at(-1);
}

function burst(mode, texts, rotate) {
    const events = harness(texts, mode), full = harness(texts, mode);
    for (const h of [events, full]) h.configure({targetNode: 0, targetOffset: 45, preserveTargetAnchor: true});
    const schedule = events.window.setTimeout;
    const delays = [];
    events.window.setTimeout = (callback, ms) => { delays.push(ms); return schedule(callback); };
    let expected, eventCalls = 0, fullCalls = 0;
    for (const page of [2, 1, 0, 2, 0, 1]) {
        const position = mode === 'paged' ? [page * 320, 0] : [0, page * 240];
        for (const h of [events, full]) h.window.scrollTo(...position);
        const before = events.rangeCalls, reference = full.rangeCalls;
        events.emit('scroll');
        expected = full.api.sampleNow();
        const cost = events.rangeCalls - before, referenceCost = full.rangeCalls - reference;
        assert.ok(cost > 0 && cost < referenceCost, mode + ' event/full range calls: ' + cost + '/' + referenceCost);
        eventCalls += cost;
        fullCalls += referenceCost;
        assert.equal(expected.visibleText, pages[page]);
        assert.equal(expected.node, texts.length === 1 ? 0 : page);
        assert.equal(expected.utf16Offset, texts.length === 1 ? page * 100 : 0);
        events.emit('scroll'); // Duplicate pixels must not resample or restart the timer.
        assert.equal(events.rangeCalls, before + cost);
    }
    assert.deepEqual(delays, [90]);
    assert.deepEqual(events.messages.map(m => m.kind), ['ready']);
    if (rotate) {
        // No sampleNow or timer on the event side until after resize. This makes
        // a stale pre-reflow anchor observable even if final sampling is correct.
        const actual = reflow(events);
        assert.equal(actual.kind, 'scroll');
        assert.equal(actual.node, expected.node);
        assert.equal(actual.utf16Offset, expected.utf16Offset);
        expected = reflow(full);
        assert.deepEqual(plain(actual), plain(expected));
    }
    const messageCount = events.messages.length;
    assert.deepEqual(plain(fireTimer(events)), plain(expected));
    assert.equal(events.messages.length, messageCount + 1);
    assert.deepEqual(plain(events.api.sampleNow()), plain(expected));
    console.log('PASS', mode, texts.length, 'spans, resize=' + rotate, '6 event/full range calls:', eventCalls, '/', fullCalls);
}

for (const mode of ['scroll', 'paged']) {
    for (const texts of [[pages.join('')], pages]) {
        for (const rotate of [false, true]) burst(mode, texts, rotate);
    }
    for (const delta of [2, 3]) {
        const h = harness(undefined, mode);
        h.configure({targetNode: 0, targetOffset: 45, preserveTargetAnchor: true});
        const x = h.window.scrollX, y = h.window.scrollY;
        h.window.scrollTo(x + (mode === 'paged' ? delta : 0), y + (mode === 'scroll' ? delta : 0));
        h.emit('scroll');
        const firstVisible = mode === 'scroll' ? 40 : 0;
        assert.equal(reflow(h).utf16Offset, delta === 2 ? 45 : firstVisible, mode + ' target movement threshold');
    }
    console.log('PASS', mode, 'saved anchor preserved at 2px, released at 3px before resize');

    const gap = harness(undefined, mode);
    gap.configure();
    gap.window.scrollTo(...(mode === 'paged' ? [320, 0] : [0, 240]));
    gap.emit('scroll');
    gap.model.customRect = (_, __, rect) => rect(-99, -99);
    const hidden = fireTimer(gap);
    assert.equal(hidden.visibleText, '');
    assert.equal(hidden.utf16Offset, 100);
    console.log('PASS', mode, 'no visible text at report time retains the latest event anchor');
}

const long = harness(['a'.repeat(599) + '😀z']);
long.model.customRect = (_, __, rect) => rect(20, 20);
long.configure();
long.window.scrollTo(1, 0);
long.emit('scroll');
assert.equal(fireTimer(long).visibleText, 'a'.repeat(599) + '😀');
console.log('PASS full report keeps a whole surrogate pair across the 600-unit boundary');
