# #2819 - csvfile/ini lookups: every codec, not just UTF-8 and Latin-1

- Issue: https://github.com/weirdbricks/krikri/issues/2819

**What diverged.** Both lookups accept `encoding=` and hand it to a CPython
codec, but krikri only recognised the UTF-8 and Latin-1 spellings and decoded
everything else as UTF-8. A file real ansible reads successfully therefore
either failed here (UTF-16's NUL bytes break the CSV/INI scan) or produced
mojibake (`cp1252`'s 0x80, `iso-8859-15`'s 0xA4). The two plugins also reach
the codec through different seams, and real's behaviour differs with them:

- `csvfile` uses `open(file, encoding=...)`: a text stream whose incremental
  decoder rejects a BOM-less `utf-16`/`utf-32` stream and whose errors are
  strict, so one undecodable byte fails the task with CPython's
  `UnicodeDecodeError` text;
- `ini` uses `DataLoader.get_text_file_contents`, i.e.
  `bytes.decode(encoding)` over the whole file: `utf-16` without a BOM falls
  back to the machine's native byte order instead of failing, and an
  undecodable file is re-decoded with `errors='surrogateescape'` behind a
  deprecation, so the escaped characters reach configparser and the value
  displays as `?` instead of failing the task (`utf-16`/`utf-32` refuse that
  retry and still fail).

**Fixture.** `u16.csv`/`u16be.csv` are UTF-16LE/BE with a BOM and
`u16nobom.csv` is UTF-16LE without one, so the csvfile tasks pin both BOM
paths and the "Stream does not start with BOM" failure; `u16.ini` and
`u16nobom.ini` pin the ini side of each. `cp1252.csv`/`.ini` carry a `€`
(0x80) and `latin15.csv`/`.ini` an `€` (0xA4), characters that are mojibake
under Latin-1/UTF-8, so the two tasks prove the codec is really consulted;
`jp.ini` is iso-2022-jp. `bad.csv`/`bad.ini` hold one byte (0xFF) that is not
valid UTF-8: csvfile fails on it, ini escapes it and prints `r?d`.
`cp1252undef.csv`/`.ini` hold 0x81, one of the five bytes CPython's cp1252
table leaves undefined (glibc's maps it to a C1 control): csvfile fails with
the charmap wording, ini escapes it the same way. The last tasks pin real's
unknown-codec wording, `unknown encoding: <name>`, in the spelling the user
passed.

**Note on the issue's repro.** csvfile's `col` is 0-based in 2.21.6, so the
issue's `col=2` on a two-column file is an `IndexError` in real; these tasks
use `col=1` for the same reason the 2747 fixture does.

**Binary fixtures.** The `.csv`/`.ini` files are committed as bytes (git
handles them) so the case is self-contained; they were produced with

```python
import codecs
rows = "name,color\na,r\u00e9d\n"
open('u16.csv', 'wb').write(codecs.BOM_UTF16_LE + rows.encode('utf-16-le'))
open('u16be.csv', 'wb').write(codecs.BOM_UTF16_BE + rows.encode('utf-16-be'))
open('u16nobom.csv', 'wb').write(rows.encode('utf-16-le'))
open('cp1252.csv', 'wb').write("name,color\na,r\u20acd\n".encode('cp1252'))
open('latin15.csv', 'wb').write("name,color\na,r\u20acd\n".encode('iso-8859-15'))
open('bad.csv', 'wb').write(b"name,color\na,r\xffd\n")
ini = "[s]\nk=r\u00e9d\n"
open('u16.ini', 'wb').write(codecs.BOM_UTF16_LE + ini.encode('utf-16-le'))
open('u16nobom.ini', 'wb').write(ini.encode('utf-16-le'))
open('cp1252.ini', 'wb').write("[s]\nk=r\u20acd\n".encode('cp1252'))
open('latin15.ini', 'wb').write("[s]\nk=r\u20acd\n".encode('iso-8859-15'))
open('jp.ini', 'wb').write("[s]\nk=\u65e5\u672c\n".encode('iso-2022-jp'))
open('bad.ini', 'wb').write(b"[s]\nk=r\xffd\n")
open('cp1252undef.csv', 'wb').write(b"name,color\na,r\x81d\n")
open('cp1252undef.ini', 'wb').write(b"[s]\nk=r\x81d\n")
```

**Capture note.** `PYTHONWARNINGS=ignore` for the box's
`CryptographyDeprecationWarning`, as in the other Python-starting cases.
Everything else is real ansible-core 2.21.6's own transcript.
