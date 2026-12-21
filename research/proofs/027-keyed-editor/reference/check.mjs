import assert from 'node:assert/strict';
import { readFileSync, writeFileSync, unlinkSync } from 'node:fs';
import { compile, VERSION } from 'svelte/compiler';
import { mount, flushSync, unmount } from 'svelte';
import renderer, { moves } from './host.mjs';
import Editor from './editable-component.mjs';

assert.equal(VERSION, '5.62.0');
const source = readFileSync('Editor.svelte', 'utf8').trim();
const generate = s => compile(s, { experimental: { customRenderer: true } }).js.code;
assert.equal(generate(source), readFileSync('editable-component.mjs', 'utf8'));

const target = renderer.createElement('root');
const rows = () => target.children.find(n => n.tag === 'column').children.filter(n => n.tag === 'row');
const app = mount(Editor, { target, renderer });
flushSync();
const field = rows()[1].children[0];
for (const [action, index, title] of [
    [app.swap, 0, 'Wash apples'],
    [() => field.edit('edited'), 0, 'edited'],
    [app.swap, 1, 'edited'],
    [app.replace, 1, 'New apples'],
    [() => field.edit('again'), 1, 'again'],
]) {
    flushSync(action);
    const [editor, label] = rows()[index].children;
    assert.equal(editor, field);
    assert.equal(app.get()[index], title);
    assert.equal(editor.attrs.value, title);
    assert.equal(label.children[0].tag, title);
}
await unmount(app);

// Add only an exported collection setter to drive the same compiled each block.
const extra = `export function select(ids) {
    tasks = ids.map(id => tasks.find(t => t.id === id) ?? {id, title: String(id)});
}`;
writeFileSync('extended.mjs', generate(source.replace('</script>', extra + '</script>')));
const { default: Extended } = await import('./extended.mjs').finally(() => unlinkSync('extended.mjs'));
const list = mount(Extended, { target, renderer });
flushSync();
const keys = new Map(rows().map((n, i) => [n, (i + 1) * 10]));
const lines = [];
function check(ids) {
    moves.length = 0;
    flushSync(() => list.select(ids));
    assert.equal(rows().length, ids.length);
    rows().forEach((n, i) => {
        if (keys.has(n)) assert.equal(keys.get(n), ids[i]);
        keys.set(n, ids[i]);
    });
    const calls = moves.map(([n, before]) =>
        keys.get(n) + '>' + (before?.tag === 'row' ? keys.get(before) : 0));
    lines.push(ids.join(',') + '|' + calls.join(','));
}
function permutations(prefix, rest) {
    if (!rest.length) check(prefix);
    for (const id of rest) permutations([...prefix, id], rest.filter(k => k !== id));
}
permutations([], [10, 20, 30]);
permutations([], [10, 20, 30, 40, 50]);
for (const ids of [[20, 30, 40], [60, 40, 10, 20], [], [30], [10, 20, 30]]) check(ids);
await unmount(list);
const text = lines.join('\n') + '\n';
if (process.argv.includes('--write')) writeFileSync('moves.txt', text);
else assert.equal(readFileSync('moves.txt', 'utf8'), text);
console.log('Svelte', VERSION, 'verified editor and', lines.length, 'collection updates');
