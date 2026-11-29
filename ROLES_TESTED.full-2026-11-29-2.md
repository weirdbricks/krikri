# Roles Tested

Roles the automated loop has run as real-host `krikri-playbook` vs
`ansible-playbook` rounds, with each role's **current** status. A role's row
is rewritten when it is re-run.

The 2026-11-28 reset cleared this table so the Galaxy draw starts again at
the top of the download ranking, since the roles tested so far (about
14,000) put the draw deep into the long tail. The previous table, every
round before the reset, is kept beside this file in
`ROLES_TESTED.full-2026-11-28.md`.

A second reset on 2026-11-28 cleared the table again so the draw restarts from
the top; the rows it held are kept in `ROLES_TESTED.full-2026-11-28-2.md`.

A third reset on 2026-11-29 cleared the table so roles fixed since then are
re-drawn and should come back clean or as matched failures; the rows it held
are kept in `ROLES_TESTED.full-2026-11-29.md`.

## Per-role status

| Role | Status |
| --- | --- |
| 0x0i.systemd | ✅ Clean (rocky, round29932968, 0.9.3270 debug, ansible-core 2.21.6). |
| DavidWittman.redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933042, 0.9.3270 debug, ansible-core 2.21.6). |
| Stouts.limits | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932990, 0.9.3270 debug, ansible-core 2.21.6). |
| UnderGreen.prometheus-exporters-common | ✅ Clean (ubuntu, round29933033, 0.9.3270 debug, ansible-core 2.21.6). |
| ahuffman.resolv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933023, 0.9.3270 debug, ansible-core 2.21.6). |
| ajsalminen.hosts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932972, 0.9.3270 debug, ansible-core 2.21.6). |
| andrewrothstein.kubectl | ✅ Clean (ubuntu, round29932977, 0.9.3270 debug, ansible-core 2.21.6). |
| andrewrothstein.unarchive-deps | ✅ Clean (ubuntu, round29933011, 0.9.3270 debug, ansible-core 2.21.6). |
| ansible-ThoTeam.nexus3-oss | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933037, 0.9.3270 debug, ansible-core 2.21.6). |
| ansiblebit.oracle-java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932997, 0.9.3270 debug, ansible-core 2.21.6). |
| ansistrano.deploy | ❌ Divergent - issue #2057 (ubuntu, round29932995, 0.9.3270 debug, ansible-core 2.21.6). |
| ansistrano.rollback | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933007, 0.9.3270 debug, ansible-core 2.21.6). |
| arillso.ca_certificates | ✅ Clean (ubuntu, round29933055, 0.9.3270 debug, ansible-core 2.21.6). |
| arillso.hosts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933054, 0.9.3270 debug, ansible-core 2.21.6). |
| arillso.logrotate | ✅ Clean (rocky, round29933028, 0.9.3270 debug, ansible-core 2.21.6). |
| artis3n.tailscale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933050, 0.9.3270 debug, ansible-core 2.21.6). |
| buluma.bootstrap | ✅ Clean (rocky, round29932978, 0.9.3270 debug, ansible-core 2.21.6). |
| buluma.buildtools | ✅ Clean (ubuntu, round29933027, 0.9.3270 debug, ansible-core 2.21.6). |
| buluma.ca_certificates | ✅ Clean (ubuntu, round29933051, 0.9.3270 debug, ansible-core 2.21.6). |
| buluma.core_dependencies | ✅ Clean (rocky, round29933020, 0.9.3270 debug, ansible-core 2.21.6). |
| buluma.epel | ✅ Clean (rocky, round29933004, 0.9.3270 debug, ansible-core 2.21.6). |
| buluma.python_pip | ✅ Clean (rocky, round29933036, 0.9.3270 debug, ansible-core 2.21.6). |
| cloudalchemy.alertmanager | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933010, 0.9.3270 debug, ansible-core 2.21.6). |
| cloudalchemy.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933002, 0.9.3270 debug, ansible-core 2.21.6). |
| cloudalchemy.node_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932991, 0.9.3270 debug, ansible-core 2.21.6). |
| cloudalchemy.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933008, 0.9.3270 debug, ansible-core 2.21.6). |
| datadog.datadog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932963, 0.9.3270 debug, ansible-core 2.21.6). |
| defunctzombie.coreos-bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933060, 0.9.3270 debug, ansible-core 2.21.6). |
| dev-sec.os-hardening | ❌ Divergent - issue #2058 (rocky, round29932988, 0.9.3270 debug, ansible-core 2.21.6). |
| dev-sec.ssh-hardening | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932986, 0.9.3270 debug, ansible-core 2.21.6). |
| dj-wasabi.telegraf | ✅ Clean (rocky, round29933048, 0.9.3270 debug, ansible-core 2.21.6). |
| eendroroy.pyenv | ✅ Clean (ubuntu, round29933063, 0.9.3270 debug, ansible-core 2.21.6). |
| elliotweiser.osx-command-line-tools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933013, 0.9.3270 debug, ansible-core 2.21.6). |
| evrardjp.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933015, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.ansible | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933031, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.apache | ✅ Clean (ubuntu, round29932967, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933000, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.composer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932969, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.docker | ✅ Clean (ubuntu, round29932961, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.drush | ✅ Clean (ubuntu, round29932975, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.elasticsearch | ✅ Clean (rocky, round29933034, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.filebeat | ✅ Clean (rocky, round29932998, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.firewall | ✅ Clean (rocky, round29933022, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.git | ✅ Clean (ubuntu, round29932999, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.glusterfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933019, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.java | ✅ Clean (rocky, round29932962, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932992, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.kibana | ✅ Clean (ubuntu, round29933035, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.memcached | ✅ Clean (ubuntu, round29932973, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932980, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.nfs | ✅ Clean (rocky, round29932970, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.nginx | ✅ Clean (rocky, round29932964, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.node_exporter | ✅ Clean (rocky, round29933040, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.nodejs | ✅ Clean (ubuntu, round29932987, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.ntp | ✅ Clean (rocky, round29932976, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.php | ✅ Clean (rocky, round29932966, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.php-versions | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933024, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.php-xdebug | ✅ Clean (rocky, round29932974, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.pip | ✅ Clean (ubuntu, round29932965, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.postgresql | ✅ Clean (ubuntu, round29932985, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.redis | ✅ Clean (ubuntu, round29933009, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.repo-epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932981, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.repo-remi | ✅ Clean (rocky, round29933030, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.security | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933006, 0.9.3270 debug, ansible-core 2.21.6). |
| geerlingguy.swap | ❌ Divergent - issue #2057 (ubuntu, round29933021, 0.9.3270 debug, ansible-core 2.21.6). |
| hifis.unattended_upgrades | ✅ Clean (ubuntu, round29933045, 0.9.3270 debug, ansible-core 2.21.6). |
| igor_nikiforov.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932989, 0.9.3270 debug, ansible-core 2.21.6). |
| igor_nikiforov.etcd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933016, 0.9.3270 debug, ansible-core 2.21.6). |
| igor_nikiforov.journald | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933041, 0.9.3270 debug, ansible-core 2.21.6). |
| igor_nikiforov.sysctl | ✅ Clean (ubuntu, round29933043, 0.9.3270 debug, ansible-core 2.21.6). |
| inovia-team.phantomjs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933065, 0.9.3270 debug, ansible-core 2.21.6). |
| jdauphant.nginx | ✅ Clean (ubuntu, round29933057, 0.9.3270 debug, ansible-core 2.21.6). |
| jdauphant.ssl-certs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932994, 0.9.3270 debug, ansible-core 2.21.6). |
| jnv.unattended-upgrades | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932996, 0.9.3270 debug, ansible-core 2.21.6). |
| konstruktoid.hardening | ❌ Divergent - issue #2059 (ubuntu, round29933062, 0.9.3270 debug, ansible-core 2.21.6). |
| krzysztof-magosa.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933003, 0.9.3270 debug, ansible-core 2.21.6). |
| kyl191_openvpn | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29933044, 0.9.3270 debug, ansible-core 2.21.6). |
| lablabs.rke2 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933039, 0.9.3270 debug, ansible-core 2.21.6). |
| lean_delivery.java | ✅ Clean (rocky, round29933058, 0.9.3270 debug, ansible-core 2.21.6). |
| mats116.php5-fpm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933064, 0.9.3270 debug, ansible-core 2.21.6). |
| mbaran0v.ansible_role_prometheus_nginxlog_exporter | ✅ Clean (rocky, round29932982, 0.9.3270 debug, ansible-core 2.21.6). |
| mbocquet.tmpfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933014, 0.9.3270 debug, ansible-core 2.21.6). |
| mrlesmithjr.kvm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933026, 0.9.3270 debug, ansible-core 2.21.6). |
| mrlesmithjr.netplan | ✅ Clean (ubuntu, round29933029, 0.9.3270 debug, ansible-core 2.21.6). |
| newrelic.newrelic-infra | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933012, 0.9.3270 debug, ansible-core 2.21.6). |
| newrelic.newrelic_install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933049, 0.9.3270 debug, ansible-core 2.21.6). |
| nginxinc.nginx | ✅ Clean (ubuntu, round29932983, 0.9.3270 debug, ansible-core 2.21.6). |
| nginxinc.nginx_config | ✅ Clean (ubuntu, round29933001, 0.9.3270 debug, ansible-core 2.21.6). |
| nickhammond.logrotate | ✅ Clean (ubuntu, round29932993, 0.9.3270 debug, ansible-core 2.21.6). |
| nickjj.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933052, 0.9.3270 debug, ansible-core 2.21.6). |
| patrickjahns.promtail | ✅ Clean (ubuntu, round29933059, 0.9.3270 debug, ansible-core 2.21.6). |
| riemers.gitlab-runner | ✅ Clean (ubuntu, round29933017, 0.9.3270 debug, ansible-core 2.21.6). |
| robertdebock.bootstrap | ✅ Clean (rocky, round29932984, 0.9.3270 debug, ansible-core 2.21.6). |
| robertdebock.buildtools | ✅ Clean (ubuntu, round29933047, 0.9.3270 debug, ansible-core 2.21.6). |
| robertdebock.core_dependencies | ✅ Clean (rocky, round29933038, 0.9.3270 debug, ansible-core 2.21.6). |
| robertdebock.epel | ✅ Clean (ubuntu, round29933025, 0.9.3270 debug, ansible-core 2.21.6). |
| robertdebock.python_pip | ✅ Clean (rocky, round29933056, 0.9.3270 debug, ansible-core 2.21.6). |
| rvm.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933046, 0.9.3270 debug, ansible-core 2.21.6). |
| sensu.sensu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933032, 0.9.3270 debug, ansible-core 2.21.6). |
| singleplatform-eng.users | ✅ Clean (ubuntu, round29932971, 0.9.3270 debug, ansible-core 2.21.6). |
| webarchitect609.k8slens | ✅ Clean (ubuntu, round29933061, 0.9.3270 debug, ansible-core 2.21.6). |
| wezhai.minio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932979, 0.9.3270 debug, ansible-core 2.21.6). |
| willshersystems.sshd | ✅ Clean (ubuntu, round29933053, 0.9.3270 debug, ansible-core 2.21.6). |
| xanmanning.k3s | ✅ Clean (rocky, round29933018, 0.9.3270 debug, ansible-core 2.21.6). |
| yatesr.timezone | ✅ Clean (ubuntu, round29933005, 0.9.3270 debug, ansible-core 2.21.6). |
