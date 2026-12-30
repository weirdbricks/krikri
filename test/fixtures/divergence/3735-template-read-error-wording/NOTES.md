# 3735 - template source read error wording

- Issue: https://github.com/weirdbricks/krikri/issues/3735
- Class: invented wording in place of the loader's AnsibleParserError text

## What diverged

A template's `src:` that the loader finds but cannot read raises
AnsibleParserError from DataLoader._get_file_contents:

    Task failed: An error occurred while trying to read the file '<path>': [Errno 13] Permission denied: '<path>'

krikri caught the raw File.open error and reported its own
"Failed to read template file: ..." message instead.

## How the case makes the source unreadable

The first task `file`-chmods the template to 0000, so the case works from a
plain git checkout (git keeps no 000 modes). The case needs a non-root user:
root reads any file regardless of its mode. CI runs as uid 1000.
