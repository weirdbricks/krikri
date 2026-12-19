# Auto-creating a namespaced element in a default-namespace XML document

- issue: #3085 (https://github.com/weirdbricks/krikri/issues/3085)
- task: `community.general.xml` auto-creation with `/ns:...` xpath on a
  document whose namespace is declared as a default `xmlns`

## What diverged

`Document#create_element` turned the empty default-namespace prefix into a
literal `:` prefix, writing an invalid `<:session-config>` element that the
warm run could not parse and that real lxml writes unprefixed (inheriting the
in-scope default namespace).

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
The playbook keeps the path inside its scratch copy; `web.xml` is the issue's
input document. `namespaces` is written as a JSON string (Ansible's dict
coercion accepts it) so the case exercises the default-namespace auto-creation
independently of the literal-dict param wire tracked in #3080.
