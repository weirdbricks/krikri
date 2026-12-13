# entercloudsuite.ansible_cfssl: Create Certs | Show vars certificate directive

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #2438
- role: entercloudsuite.ansible_cfssl
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796653262/entercloudsuite_ansible_cfssl
- phase: cold (block 7)
- task: Create Certs | Show vars certificate directive
- divergence: bytes differ (4614 B ansible, 4614 B krikri)
- first differing line:

  ```
  ansible: ok: [localhost] => (item={'key': 'node_certificate', 'value': {'path': '/etc/ssl/private/private_cert/node/bffac15d2e17', 'configurations_path': '/etc/cfssl/private_cert/node-<HOST>.json', 'certificate_name': 'server', 'configuration': {'CN': 'Server', 'hosts': ['127.0.0.1', 'localhost', 'bffac15d2e17.example.it', 'bffac15d2e17'], 'key': {'algo': 'rsa', 'size': 2048}}}}) => {
  krikri:  ok: [localhost] => (item={'key': 'node_certificate', 'value': {'path': '/etc/ssl/private/private_cert/node/573f9c9fa63d', 'configurations_path': '/etc/cfssl/private_cert/node-<HOST>.json', 'certificate_name': 'server', 'configuration': {'CN': 'Server', 'hosts': ['127.0.0.1', 'localhost', '573f9c9fa63d.example.it', '573f9c9fa63d'], 'key': {'algo': 'rsa', 'size': 2048}}}}) => {
  ```

- round versions: krikri 0.9.3546, ansible-playbook [core 2.21.6]

## Corpus fit

`expected.out` is the ansible side of that one block: what the round itself proves,
with `<WORK>` standing in for each engine's playbook directory in the round and the
round's `testhost` inventory alias rewritten to `localhost`. The banner lost
its `TASK [<role> : ...]` prefix.

krikri's replay (`test/integration/divergence_corpus_test.cr`) compares a case's
whole transcript, and only real ansible may produce one
(`test/fixtures/divergence/README.md`). Capture it from this directory with the
checkout's capture tool (`bin/krikri-capture-case`, or its predecessor
`scripts/capture_divergence_case.sh`):

    bin/krikri-capture-case test/fixtures/divergence/2438-entercloudsuite-ansible-cfssl-create-certs-show-vars-certificate-directive

That overwrites `expected.out` with the full transcript of `playbook.yml` (real
ansible 2.21.6, plus `--check` from `flags.txt` when the case has one), after which
the case replays and only needs listing in `DIVERGENCE_CASES` and its own `it`
block. `inventory.ini` pins the interpreter on the `[local]` host, which is the
only spelling both engines read alike. A file the task reads from a `~` or
relative path (the role or its own earlier tasks created it in the round) is not
in the case yet: copy it in before capturing, or the transcript pins a
file-not-found instead of the divergence.

`roles/entercloudsuite.ansible_cfssl/` is the role tree the round ran, so the real YAML is in the case
even when `playbook.yml` only runs the one divergent task.

The task body was lifted verbatim from `work/roles/entercloudsuite.ansible_cfssl/tasks/create_cert.yml:7`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [Create Certs | Show vars certificate directive] **************************
ok: [localhost] => (item={'key': 'ca', 'value': {'path': '/etc/ssl/private/private_cert/ca', 'configurations_path': '/etc/cfssl/private_cert/ca.json', 'certificate_name': 'ca', 'configuration': {'CN': 'Example CA', 'key': {'algo': 'rsa', 'size': 2048}, 'names': [{'C': 'IT', 'L': 'Milano', 'O': 'Example, SPA', 'OU': 'MyService Cluster Company SPA', 'ST': 'Italy'}], 'ca': {'expiry': '42720h'}}}}) => {
    "item": {
        "key": "ca",
        "value": {
            "certificate_name": "ca",
            "configuration": {
                "CN": "Example CA",
                "ca": {
                    "expiry": "42720h"
                },
                "key": {
                    "algo": "rsa",
                    "size": 2048
                },
                "names": [
                    {
                        "C": "IT",
                        "L": "Milano",
                        "O": "Example, SPA",
                        "OU": "MyService Cluster Company SPA",
                        "ST": "Italy"
                    }
                ]
            },
            "configurations_path": "/etc/cfssl/private_cert/ca.json",
            "path": "/etc/ssl/private/private_cert/ca"
        }
    }
}
ok: [localhost] => (item={'key': 'node_certificate', 'value': {'path': '/etc/ssl/private/private_cert/node/bffac15d2e17', 'configurations_path': '/etc/cfssl/private_cert/node-<HOST>.json', 'certificate_name': 'server', 'configuration': {'CN': 'Server', 'hosts': ['127.0.0.1', 'localhost', 'bffac15d2e17.example.it', 'bffac15d2e17'], 'key': {'algo': 'rsa', 'size': 2048}}}}) => {
    "item": {
        "key": "node_certificate",
        "value": {
            "certificate_name": "server",
            "configuration": {
                "CN": "Server",
                "hosts": [
                    "127.0.0.1",
                    "localhost",
                    "bffac15d2e17.example.it",
                    "bffac15d2e17"
                ],
                "key": {
                    "algo": "rsa",
                    "size": 2048
                }
            },
            "configurations_path": "/etc/cfssl/private_cert/node-<HOST>.json",
            "path": "/etc/ssl/private/private_cert/node/bffac15d2e17"
        }
    }
}
ok: [localhost] => (item={'key': 'certificate_config', 'value': {'path': '/etc/ssl/private/private_cert/certificate', 'configurations_path': '/etc/cfssl/private_cert/certificate.json', 'configuration': {'signing': {'default': {'expiry': '43800h'}, 'profiles': {'server': {'expiry': '43800h', 'usages': ['signing', 'digital signing', 'key encipherment', 'server auth']}, 'peer': {'expiry': '43800h', 'usages': ['signing', 'digital signature', 'key encipherment', 'client auth', 'server auth']}, 'client': {'expiry': '43800h', 'usages': ['signing', 'digital signature', 'key encipherment', 'client auth']}}}}}}) => {
    "item": {
        "key": "certificate_config",
        "value": {
            "configuration": {
                "signing": {
                    "default": {
                        "expiry": "43800h"
                    },
                    "profiles": {
                        "client": {
                            "expiry": "43800h",
                            "usages": [
                                "signing",
                                "digital signature",
                                "key encipherment",
                                "client auth"
                            ]
                        },
                        "peer": {
                            "expiry": "43800h",
                            "usages": [
                                "signing",
                                "digital signature",
                                "key encipherment",
                                "client auth",
                                "server auth"
                            ]
                        },
                        "server": {
                            "expiry": "43800h",
                            "usages": [
                                "signing",
                                "digital signing",
                                "key encipherment",
                                "server auth"
                            ]
                        }
                    }
                }
            },
            "configurations_path": "/etc/cfssl/private_cert/certificate.json",
            "path": "/etc/ssl/private/private_cert/certificate"
        }
    }
}

```

### krikri

```
TASK [Create Certs | Show vars certificate directive] **************************
ok: [localhost] => (item={'key': 'ca', 'value': {'path': '/etc/ssl/private/private_cert/ca', 'configurations_path': '/etc/cfssl/private_cert/ca.json', 'certificate_name': 'ca', 'configuration': {'CN': 'Example CA', 'key': {'algo': 'rsa', 'size': 2048}, 'names': [{'C': 'IT', 'L': 'Milano', 'O': 'Example, SPA', 'OU': 'MyService Cluster Company SPA', 'ST': 'Italy'}], 'ca': {'expiry': '42720h'}}}}) => {
    "item": {
        "key": "ca",
        "value": {
            "certificate_name": "ca",
            "configuration": {
                "CN": "Example CA",
                "ca": {
                    "expiry": "42720h"
                },
                "key": {
                    "algo": "rsa",
                    "size": 2048
                },
                "names": [
                    {
                        "C": "IT",
                        "L": "Milano",
                        "O": "Example, SPA",
                        "OU": "MyService Cluster Company SPA",
                        "ST": "Italy"
                    }
                ]
            },
            "configurations_path": "/etc/cfssl/private_cert/ca.json",
            "path": "/etc/ssl/private/private_cert/ca"
        }
    }
}
ok: [localhost] => (item={'key': 'node_certificate', 'value': {'path': '/etc/ssl/private/private_cert/node/573f9c9fa63d', 'configurations_path': '/etc/cfssl/private_cert/node-<HOST>.json', 'certificate_name': 'server', 'configuration': {'CN': 'Server', 'hosts': ['127.0.0.1', 'localhost', '573f9c9fa63d.example.it', '573f9c9fa63d'], 'key': {'algo': 'rsa', 'size': 2048}}}}) => {
    "item": {
        "key": "node_certificate",
        "value": {
            "certificate_name": "server",
            "configuration": {
                "CN": "Server",
                "hosts": [
                    "127.0.0.1",
                    "localhost",
                    "573f9c9fa63d.example.it",
                    "573f9c9fa63d"
                ],
                "key": {
                    "algo": "rsa",
                    "size": 2048
                }
            },
            "configurations_path": "/etc/cfssl/private_cert/node-<HOST>.json",
            "path": "/etc/ssl/private/private_cert/node/573f9c9fa63d"
        }
    }
}
ok: [localhost] => (item={'key': 'certificate_config', 'value': {'path': '/etc/ssl/private/private_cert/certificate', 'configurations_path': '/etc/cfssl/private_cert/certificate.json', 'configuration': {'signing': {'default': {'expiry': '43800h'}, 'profiles': {'server': {'expiry': '43800h', 'usages': ['signing', 'digital signing', 'key encipherment', 'server auth']}, 'peer': {'expiry': '43800h', 'usages': ['signing', 'digital signature', 'key encipherment', 'client auth', 'server auth']}, 'client': {'expiry': '43800h', 'usages': ['signing', 'digital signature', 'key encipherment', 'client auth']}}}}}}) => {
    "item": {
        "key": "certificate_config",
        "value": {
            "configuration": {
                "signing": {
                    "default": {
                        "expiry": "43800h"
                    },
                    "profiles": {
                        "client": {
                            "expiry": "43800h",
                            "usages": [
                                "signing",
                                "digital signature",
                                "key encipherment",
                                "client auth"
                            ]
                        },
                        "peer": {
                            "expiry": "43800h",
                            "usages": [
                                "signing",
                                "digital signature",
                                "key encipherment",
                                "client auth",
                                "server auth"
                            ]
                        },
                        "server": {
                            "expiry": "43800h",
                            "usages": [
                                "signing",
                                "digital signing",
                                "key encipherment",
                                "server auth"
                            ]
                        }
                    }
                }
            },
            "configurations_path": "/etc/cfssl/private_cert/certificate.json",
            "path": "/etc/ssl/private/private_cert/certificate"
        }
    }
}

```
