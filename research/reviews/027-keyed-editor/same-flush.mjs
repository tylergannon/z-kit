// Run alongside the Q027 reference component with node --conditions=browser.
import { mount, flushSync, unmount } from 'svelte';
import renderer from './host.mjs';
import Editor from './editable-component.mjs';

for (const replaceFirst of [true, false]) {
    const target = renderer.createElement('root');
    const app = mount(Editor, { target, renderer });
    flushSync();
    const row = () => target.children.find(n => n.tag === 'column').children.filter(n => n.tag === 'row')[1];
    const field = row().children[0];
    flushSync(() => {
        if (replaceFirst) app.replace();
        field.edit('late');
        if (!replaceFirst) app.replace();
    });
    console.log(replaceFirst ? 'replace, edit' : 'edit, replace',
        app.get()[1], row().children[0] === field, field.attrs.value, row().children[1].children[0].tag);
    await unmount(app);
}
