import $renderer from './host.mjs';
import 'svelte/internal/flags/custom-renderer';
import 'svelte/internal/disclose-version';
import * as $ from 'svelte/internal/client';

var root = $.from_tree([['row', null, ['textfield'], ['label', null, ' ']]]);
var root_1 = $.from_tree([['column']]);

export default function _unknown_($$anchor, $$props) {
	if ($.is_crossing($renderer)) return $.cross($renderer, $$anchor, ($$anchor) => _unknown_($$anchor, $$props));

	var $$previous_renderer = $.push_renderer($renderer);

	try {
		$.push($$props, true);

		let tasks = $.state($.proxy([
			{ id: 10, title: "Pick pears" },
			{ id: 20, title: "Wash apples" },
			{ id: 30, title: "Slice peaches" }
		]));

		function swap() {
			$.set(tasks, [$.get(tasks)[1], $.get(tasks)[0], $.get(tasks)[2]], true);
		}

		function replace() {
			$.get(tasks)[1] = { id: 20, title: "New apples" };
		}

		function get() {
			return $.get(tasks).map((t) => t.title);
		}

		var $$exports = { swap, replace, get };
		var column = root_1();

		$.each(column, 21, () => $.get(tasks), (task) => task.id, ($$anchor, task, $$index) => {
			var row = root();
			var textfield = $.child(row);
			var label = $.sibling(textfield);
			var text = $.only_child(label, true);

			$.reset(row);

			$.template_effect(() => {
				$.set_value(textfield, $.get(task).title);
				$.set_text(text, $.get(task).title);
			});

			$.event('edit', textfield, (value) => ($.get(task).title = value));
			$.append($$anchor, row);
		});

		$.reset(column);
		$.append($$anchor, column);

		return $.pop($$exports);
	} finally {
		$.pop_renderer($$previous_renderer);
	}
}