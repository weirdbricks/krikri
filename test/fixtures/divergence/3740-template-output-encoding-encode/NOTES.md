# 3740: template output_encoding reported wrong failure for unencodable text

Issue: https://github.com/weirdbricks/krikri/issues/3740

The template action plugin only probed whether the codec name existed and
deferred encoding to the template module plugin, which treated any encode
failure as `unknown encoding: <name>`. Real ansible-core 2.21.6 encodes the
rendered result in the action plugin with
`to_bytes(resultant, encoding=output_encoding, errors='surrogate_or_strict')`,
so `output_encoding: ascii` over a template containing `é` fails the task
with Python's UnicodeEncodeError wording.
