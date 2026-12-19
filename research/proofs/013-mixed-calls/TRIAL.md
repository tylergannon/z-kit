# Mixed calls · question and failure conditions

Mark the state type once in a module that is also plain Zig. Can a user write one
helper with one body and call it on a reactive task and a local draft **in
the same handler**? Try generating concrete functions versus leaving the
choice to Zig's compile-time parameter inference. A third policy can reject
mixed use. Keep the same runtime, data, entry points and test trace.

Fail a strategy for divergent values, a saved value turning into a live
reference, missing reactive invalidation, a draft notifying the UI, or a
runtime decision between plain and reactive code. Inspect the compiled calls
and deliberately supply an indirect call to check the inspection itself.

Try same-typed nested fields on two paths, two parameters of mixed origin,
equal targets, reordered arguments, aliases across a change of selection,
selection between targets at runtime, and an unsupported pointer escape.
Record where bookkeeping goes and what the author loses. The generated code
does not need to be product-ready.
