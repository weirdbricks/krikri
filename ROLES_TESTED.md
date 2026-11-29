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

## Per-role status

| Role | Status |
| --- | --- |
| 0x0i.systemd | ✅ Clean (rocky, round29932094, 0.9.3250 debug, ansible-core 2.21.6). |
| DavidWittman.redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932168, 0.9.3250 debug, ansible-core 2.21.6). |
| Stouts.limits | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932116, 0.9.3250 debug, ansible-core 2.21.6). |
| UnderGreen.prometheus-exporters-common | ✅ Clean (ubuntu, round29932159, 0.9.3250 debug, ansible-core 2.21.6). |
| ahuffman.resolv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932149, 0.9.3250 debug, ansible-core 2.21.6). |
| ajsalminen.hosts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932098, 0.9.3250 debug, ansible-core 2.21.6). |
| andrewrothstein.kubectl | ✅ Clean (ubuntu, round29932103, 0.9.3250 debug, ansible-core 2.21.6). |
| andrewrothstein.unarchive-deps | ✅ Clean (ubuntu, round29932137, 0.9.3250 debug, ansible-core 2.21.6). |
| ansible-ThoTeam.nexus3-oss | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932163, 0.9.3250 debug, ansible-core 2.21.6). |
| ansiblebit.oracle-java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932123, 0.9.3250 debug, ansible-core 2.21.6). |
| ansistrano.deploy | ❌ Divergent - issue #2018 (ubuntu, round29932121, 0.9.3250 debug, ansible-core 2.21.6). |
| ansistrano.rollback | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932133, 0.9.3250 debug, ansible-core 2.21.6). |
| arillso.ca_certificates | ✅ Clean (ubuntu, round29932181, 0.9.3250 debug, ansible-core 2.21.6). |
| arillso.hosts | ❌ Divergent - issue #2019 (rocky, round29932180, 0.9.3250 debug, ansible-core 2.21.6). |
| arillso.logrotate | ❌ Divergent - issue #2020 (rocky, round29932154, 0.9.3250 debug, ansible-core 2.21.6). |
| artis3n.tailscale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932176, 0.9.3250 debug, ansible-core 2.21.6). |
| buluma.bootstrap | ✅ Clean (rocky, round29932104, 0.9.3250 debug, ansible-core 2.21.6). |
| buluma.buildtools | ✅ Clean (ubuntu, round29932153, 0.9.3250 debug, ansible-core 2.21.6). |
| buluma.ca_certificates | ✅ Clean (ubuntu, round29932177, 0.9.3250 debug, ansible-core 2.21.6). |
| buluma.core_dependencies | ✅ Clean (rocky, round29932146, 0.9.3250 debug, ansible-core 2.21.6). |
| buluma.epel | ✅ Clean (rocky, round29932130, 0.9.3250 debug, ansible-core 2.21.6). |
| buluma.multi | ✅ Clean (ubuntu, round29932189, 0.9.3250 debug, ansible-core 2.21.6). |
| buluma.python_pip | ✅ Clean (rocky, round29932162, 0.9.3250 debug, ansible-core 2.21.6). |
| cloudalchemy.alertmanager | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932136, 0.9.3250 debug, ansible-core 2.21.6). |
| cloudalchemy.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932128, 0.9.3250 debug, ansible-core 2.21.6). |
| cloudalchemy.node_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932117, 0.9.3250 debug, ansible-core 2.21.6). |
| cloudalchemy.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932134, 0.9.3250 debug, ansible-core 2.21.6). |
| clouddrove.ansible_role_docker_elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932188, 0.9.3250 debug, ansible-core 2.21.6). |
| datadog.datadog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932089, 0.9.3250 debug, ansible-core 2.21.6). |
| defunctzombie.coreos-bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932186, 0.9.3250 debug, ansible-core 2.21.6). |
| dev-sec.os-hardening | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932114, 0.9.3250 debug, ansible-core 2.21.6). |
| dev-sec.ssh-hardening | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932112, 0.9.3250 debug, ansible-core 2.21.6). |
| dj-wasabi.telegraf | ❌ Divergent - issue #2021 (rocky, round29932174, 0.9.3250 debug, ansible-core 2.21.6). |
| elliotweiser.osx-command-line-tools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932139, 0.9.3250 debug, ansible-core 2.21.6). |
| evrardjp.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932141, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.ansible | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932157, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.apache | ✅ Clean (ubuntu, round29932093, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932126, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.composer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932095, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.docker | ✅ Clean (ubuntu, round29932087, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.drush | ✅ Clean (ubuntu, round29932101, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.elasticsearch | ✅ Clean (rocky, round29932160, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.filebeat | ✅ Clean (rocky, round29932124, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.firewall | ✅ Clean (rocky, round29932148, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.git | ✅ Clean (ubuntu, round29932125, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.glusterfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932145, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.java | ✅ Clean (rocky, round29932088, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932118, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.kibana | ✅ Clean (ubuntu, round29932161, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.memcached | ✅ Clean (ubuntu, round29932099, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.mysql | ❌ Divergent - issue #2022 (rocky, round29932106, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.nfs | ✅ Clean (rocky, round29932096, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.nginx | ✅ Clean (rocky, round29932090, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.node_exporter | ✅ Clean (rocky, round29932166, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.nodejs | ✅ Clean (ubuntu, round29932113, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.ntp | ✅ Clean (rocky, round29932102, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.php | ✅ Clean (rocky, round29932092, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.php-versions | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932150, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.php-xdebug | ✅ Clean (rocky, round29932100, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.pip | ✅ Clean (ubuntu, round29932091, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.postgresql | ✅ Clean (ubuntu, round29932111, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.redis | ✅ Clean (ubuntu, round29932135, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.repo-epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932107, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.repo-remi | ✅ Clean (rocky, round29932156, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.security | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932132, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.swap | ✅ Clean (ubuntu, round29932147, 0.9.3250 debug, ansible-core 2.21.6). |
| hifis.unattended_upgrades | ✅ Clean (ubuntu, round29932171, 0.9.3250 debug, ansible-core 2.21.6). |
| igor_nikiforov.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932115, 0.9.3250 debug, ansible-core 2.21.6). |
| igor_nikiforov.etcd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932142, 0.9.3250 debug, ansible-core 2.21.6). |
| igor_nikiforov.journald | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932167, 0.9.3250 debug, ansible-core 2.21.6). |
| igor_nikiforov.sysctl | ✅ Clean (ubuntu, round29932169, 0.9.3250 debug, ansible-core 2.21.6). |
| itconsultis.provision-debian-docker | ❌ Divergent - issue #2023 (ubuntu, round29932190, 0.9.3250 debug, ansible-core 2.21.6). |
| jdauphant.nginx | ✅ Clean (ubuntu, round29932183, 0.9.3250 debug, ansible-core 2.21.6). |
| jdauphant.ssl-certs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932120, 0.9.3250 debug, ansible-core 2.21.6). |
| jnv.unattended-upgrades | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932122, 0.9.3250 debug, ansible-core 2.21.6). |
| jpnewman.elk-logstash-indexer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932191, 0.9.3250 debug, ansible-core 2.21.6). |
| krzysztof-magosa.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932129, 0.9.3250 debug, ansible-core 2.21.6). |
| kyl191_openvpn | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29932170, 0.9.3250 debug, ansible-core 2.21.6). |
| lablabs.rke2 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932165, 0.9.3250 debug, ansible-core 2.21.6). |
| lean_delivery.java | ✅ Clean (rocky, round29932184, 0.9.3250 debug, ansible-core 2.21.6). |
| mbaran0v.ansible_role_prometheus_nginxlog_exporter | ✅ Clean (rocky, round29932108, 0.9.3250 debug, ansible-core 2.21.6). |
| mbocquet.tmpfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932140, 0.9.3250 debug, ansible-core 2.21.6). |
| mrlesmithjr.kvm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932152, 0.9.3250 debug, ansible-core 2.21.6). |
| mrlesmithjr.netplan | ✅ Clean (ubuntu, round29932155, 0.9.3250 debug, ansible-core 2.21.6). |
| newrelic.newrelic-infra | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932138, 0.9.3250 debug, ansible-core 2.21.6). |
| newrelic.newrelic_install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932175, 0.9.3250 debug, ansible-core 2.21.6). |
| nginxinc.nginx | ✅ Clean (ubuntu, round29932109, 0.9.3250 debug, ansible-core 2.21.6). |
| nginxinc.nginx_config | ✅ Clean (ubuntu, round29932127, 0.9.3250 debug, ansible-core 2.21.6). |
| nickhammond.logrotate | ✅ Clean (ubuntu, round29932119, 0.9.3250 debug, ansible-core 2.21.6). |
| nickjj.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932178, 0.9.3250 debug, ansible-core 2.21.6). |
| pacifica.ansible_certinfra | ❌ Divergent - issue #2024 (ubuntu, round29932187, 0.9.3250 debug, ansible-core 2.21.6). |
| patrickjahns.promtail | ✅ Clean (ubuntu, round29932185, 0.9.3250 debug, ansible-core 2.21.6). |
| riemers.gitlab-runner | ✅ Clean (ubuntu, round29932143, 0.9.3250 debug, ansible-core 2.21.6). |
| robertdebock.bootstrap | ✅ Clean (rocky, round29932110, 0.9.3250 debug, ansible-core 2.21.6). |
| robertdebock.buildtools | ✅ Clean (ubuntu, round29932173, 0.9.3250 debug, ansible-core 2.21.6). |
| robertdebock.core_dependencies | ✅ Clean (rocky, round29932164, 0.9.3250 debug, ansible-core 2.21.6). |
| robertdebock.epel | ✅ Clean (ubuntu, round29932151, 0.9.3250 debug, ansible-core 2.21.6). |
| robertdebock.python_pip | ✅ Clean (rocky, round29932182, 0.9.3250 debug, ansible-core 2.21.6). |
| rvm.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932172, 0.9.3250 debug, ansible-core 2.21.6). |
| sensu.sensu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932158, 0.9.3250 debug, ansible-core 2.21.6). |
| singleplatform-eng.users | ✅ Clean (ubuntu, round29932097, 0.9.3250 debug, ansible-core 2.21.6). |
| wezhai.minio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932105, 0.9.3250 debug, ansible-core 2.21.6). |
| willshersystems.sshd | ❌ Divergent (ubuntu, round29932179, 0.9.3250 debug, ansible-core 2.21.6). |
| xanmanning.k3s | ✅ Clean (rocky, round29932144, 0.9.3250 debug, ansible-core 2.21.6). |
| yatesr.timezone | ✅ Clean (ubuntu, round29932131, 0.9.3250 debug, ansible-core 2.21.6). |
