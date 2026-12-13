Issue: https://github.com/weirdbricks/krikri/issues/2106

A warm run whose changed `ssh_args` break the connection failed the implicit
`Gathering Facts` task with the internal "Plugin execution failed on remote"
text appended after ansible's msg, while real ansible leaves that tail empty
("... Make sure this host can be reached over ssh:"). ssh's silent exit-255
death has no detail of its own, so ansible embeds none; krikri was filling
in its own framing instead. The gather now reports the empty detail, and the
plugin pre-upload pass no longer substitutes its "connection lost"
placeholder for the same silent failure.

Capture notes: the issue's trigger is a warm plugin-state cache, which a
corpus replay cannot have (every replay starts from a fresh HOME, so the
pre-upload verification always runs). The case pins the same observable
condition in-process: the target's first ssh usage is the pipelined module
exec (interpreter pinned so ansible's discovery exec does not run first, and
`ANSIBLE_PIPELINING=True` in env.txt for the "Data could not be sent" lead),
while `always-fail` stands in for ssh and exits 255 without printing
anything, exactly like the issue's silent `ProxyCommand=false` failure. The
transcript's empty tail is the divergence; before the fix krikri appended
"connection lost" there.
