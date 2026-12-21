import { createRenderer } from 'svelte/renderer';

const node = (kind, tag) => ({ kind, tag, parent: null, children: [], attrs: {} });
export const moves = [];
function detach(n) {
    if (n.parent) n.parent.children.splice(n.parent.children.indexOf(n), 1);
    n.parent = null;
}

export default createRenderer({
    createElement: tag => node('element', tag),
    createFragment: () => node('fragment'),
    createComment: s => node('comment', s),
    createText: s => node('text', s),
    getParent: n => n.parent,
    getFirstChild: n => n.children[0] ?? null,
    getLastChild: n => n.children.at(-1) ?? null,
    getNextSibling: n => n.parent?.children[n.parent.children.indexOf(n) + 1] ?? null,
    getNodeType: n => n.kind,
    getText: n => n.tag,
    setText(n, s) { n.tag = s; },
    getAttribute: (n, k) => n.attrs[k] ?? null,
    hasAttribute: (n, k) => Object.hasOwn(n.attrs, k),
    setAttribute(n, k, v) { n.attrs[k] = v; },
    removeAttribute(n, k) { delete n.attrs[k]; },
    addEventListener(n, k, f) { n[k] = f; },
    removeEventListener(n, k, f) { if (n[k] === f) delete n[k]; },
    insert(p, n, anchor) {
        if (p.tag === 'column' && n.tag === 'row') moves.push([n, anchor]);
        if (n === anchor) return;
        if (n.kind === 'fragment') {
            for (const child of [...n.children]) this.insert(p, child, anchor);
            return;
        }
        detach(n);
        const index = anchor ? p.children.indexOf(anchor) : p.children.length;
        if (index < 0) throw Error('missing anchor');
        p.children.splice(index, 0, n);
        n.parent = p;
    },
    remove: detach
});
