# #2917 - a tuple plus an int fails with Python's tuple wording

- Issue: https://github.com/weirdbricks/krikri/issues/2917
- Class: structured output (the error text that names the operand classes)

**What diverged.** Real fails the task with

    Error rendering template: can only concatenate tuple (not "int") to tuple

while krikri reported the same failure as a list's:

    Error rendering template: can only concatenate list (not "int") to list

**Why.** `((1, 2))` resolved to the plain array of its items - the evaluator's
JSON store cannot carry a tuple - so the `+` operand classes were a list's.
The operand's own source shape now decides, so the wording names the tuple
Python sees. The engine half (the tuple `+` and its TypeError) is the
krikri-jinja shard's.
