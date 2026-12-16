# #2924 - a meta: handler keeps its listen: topics

- Issue: https://github.com/weirdbricks/krikri/issues/2924
- Class: behaviour (notify by topic)

The `meta:` parse branch bypasses the common task attributes, so its topics
were dropped and a notify by topic found no handler. An empty `listen:` is
legal and names no topic.
