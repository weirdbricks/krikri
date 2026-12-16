# #2917 - a top-level `+` over tuple literals is a tuple, and a tuple only
# concatenates with another tuple

- Issue: https://github.com/weirdbricks/krikri/issues/2917
- Class: structured output (a value's own type/repr) plus behaviour (a task
  that succeeded where real fails)

**What diverged.** Python's `+` keeps a tuple a tuple (`(1, 2) + (3, 4)` is
the single tuple `(1, 2, 3, 4)`) and refuses every other right operand with a
concatenation TypeError, so in real

    {{ (1, 2) + (3, 4) }}                                   -> the tuple itself
    {{ ((1, 2) + (3, 4)) | string }}                        -> "(1, 2, 3, 4)"
    {{ ((1, 2) + (3, 4)) | default('x') | type_debug }}     -> "tuple"
    {{ ((1, 2)) + ['z'] }}                                  -> fails the task:
      can only concatenate tuple (not "list") to tuple

krikri fell back to its hand-rolled concatenation, answered every one of them
with compact JSON text (`"[1,2,3,4]"`, and `"list"` for `type_debug`), and
silently concatenated the tuple with the list - a stray pair of parentheses
changed what `+` meant.

**Why.** The tuple-literal operands resolved to the plain array of their items,
because the evaluator's JSON store cannot carry a tuple, and the `+` chain was
combined as if every operand had been a list. The operands' own source shape
now decides: two tuple literals concatenate into one, and a tuple meeting any
other operand raises Python's wording (naming the left operand's class). For the
engine to keep the result a tuple, a chain of tuple literals is rewritten to
the single literal it spells before parsing.
