# #2548 - rpm_key's armor decoder and packet walk (8.9% divergent share)

- Issue: https://github.com/weirdbricks/krikri/issues/2548
- Playbook: kpg-playbook discovery stats (rpm_key divergent in 24 of 271
  cases, 8.9%); this case is the generated rpm_key matrix's key-file
  half, verified shape by shape against real ansible-core 2.21.6 + rpm
  4.19.1 (Rocky Linux 10).
- Class: output text / structured result - a key file ansible refuses
  imports here (or the reverse), and the failure wording differs.

**What diverged.** `plugins/rpm_key.cr` had ported the *shape* of
rpm_key.py's `LibRPM` class but not the framing rules librpm actually
enforces, so its decoder accepted and rejected different files than
real. Live-verified divergences (each one reproduced by running the same
playbook under real ansible and krikri-playbook in a real-rpm
container):

- END marker: librpm requires the END line to name the SAME armor type
  as BEGIN. The old decoder stopped at any `-----END PGP `, so a
  `PUBLIC KEY BLOCK` body closed by `-----END PGP MESSAGE-----` (or an
  END-less file) imported here where real fails `Unable to parse PGP key
  armor`.
- Armor type: only `PUBLIC KEY BLOCK`, `MESSAGE`, `PRIVATE KEY BLOCK`,
  `SIGNATURE` and `ARMORED FILE` parse. `SIGNED MESSAGE` (and anything
  else) is a parse failure in real; the old decoder accepted it and let
  `rpm --import` reject it with a different message.
- Marker dashes: the surrounding dash runs are cosmetic to librpm (0
  through 7 dashes parse); the old decoder required the canonical five.
  A space inside the marker, lowercase, or a marker glued to preceding
  text is refused by both.
- Armor headers: header lines (`Version: ...`) are only recognized
  before the blank line that ends them; a header without that blank line
  is a parse failure in real (the old decoder skipped `:`-bearing lines
  anywhere, including inside the body, so a body containing one parsed
  here and failed in real).
- Base64 body: interior spaces/tabs are ignored and blank lines skipped;
  the assembled body must still be padded, 4-aligned base64. An unpadded
  body fails in real, the old decoder ignored the failure differently.
  Padding also ends a *quantum*: a body carrying data after a pad
  decodes to both parts (a CRC line written without its `=`, e.g.
  `wyWz`, is body data), where the old decoder failed the parse.
- CRC line: `=` plus exactly four characters. A wrong checksum is
  accepted (never verified); a short or long line is a parse failure.
- Packet walk: librpm never clamps a declared body length against the
  buffer. A key packet whose body overruns is still collected, and the
  version byte read is whatever follows its header (a five-octet
  0xffffffff length yields `Unhandled key version 0x67`, not a parse
  failure); a zero-length key body at the end reads version `None` and
  librpm dies in `f"{None:#04x}"` (`unsupported format string passed to
  NoneType.__format__`). A truncated *first* packet yields `Failed to
  get keyid`, a truncated *trailing* packet still imports. The old
  walker treated every overrun as `Unable to parse PGP key armor`.

**Why this is not an in-process corpus case.** rpm_key's module side
needs librpm: `LibRPM.__init__` runs `ctypes.util.find_library('rpm')`
before it looks at `key:` at all, so on the Debian spec host (no rpm,
no librpm) real ansible fails every task with
`Module failed: Error: Could not find librpm library` and never reaches
the parser - there is no input a corpus case could carry that makes real
ansible exercise the armor rules here. The case therefore ships only a
`task.yml` (live/cases.txt schedules it) for a real-rpm round, and the
rules above are pinned in-process against the plugin binary by
`test/integration/rpm_key_armor_framing_test.cr` (fake rpm/rpmkeys on
PATH + fixtures), which is what runs in CI.

**Known gap, deliberately not emulated.** An armor with an EMPTY body
(`-----BEGIN PGP PUBLIC KEY BLOCK-----` / blank / `-----END ...`) makes
librpm's pgpParsePkts return a non-null pointer to a zero-length buffer,
and rpm_key.py's `self._libc.free(pkt)` then dies with SIGSEGV: real
ansible reports `rc: -11`, empty module stdout and `Module result
deserialization failed: No start of json char found`. krikri cannot
(and must not) crash a module process to produce that shape, so it
reports `Unable to parse PGP key armor` for the same file. Every other
shape probed - 25 hand-built framing/packet cases and 120 randomly
mutated armors run engine-to-engine in the real-rpm image - matches
byte for byte, apart from Python's per-run set-iteration order in the
`fingerprint:` message (hash-randomized upstream; masked by the kpg
tester).
