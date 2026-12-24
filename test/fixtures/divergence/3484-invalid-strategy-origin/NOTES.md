# #3484 - unknown strategy: printed a bare [ERROR] line, no Origin block

- Issue: https://github.com/weirdbricks/krikri/issues/3484
- Modules: `ansible.builtin.debug` (play `strategy:` load refusal)
- Class: behaviour (load-refusal block shape)

**What diverged.** An unknown `strategy: nosuchstrat3484` raised a bare `InvalidStrategyError` in the parser, and the CLI printed only the `[ERROR]: Invalid play strategy specified: ...` line. Real ansible-core 2.21.6 prints a PLAY banner to stdout, then the `[ERROR]` line plus an Origin block pointing at the play mapping to stderr, rc=1, preceded by the third-party-strategy deprecation warning pair unless deprecation warnings are off (`env.txt` pins that off so the refusal itself is what the transcript compares). Live-verified with stdout and stderr captured separately.

**Fixture.** Minimal unknown-strategy play only; `expected.out` captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`. The stream split itself is pinned by the CLI test in `test/integration/strategy_test.cr`, which the merged stdout+stderr transcript cannot show.
