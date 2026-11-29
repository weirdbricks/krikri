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
| geerlingguy.apache | ✅ Clean (rocky, round29932519, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932126, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.composer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932095, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.docker | ✅ Clean (ubuntu, round29932087, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.drush | ✅ Clean (ubuntu, round29932101, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.elasticsearch | ✅ Clean (rocky, round29932160, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.filebeat | ✅ Clean (rocky, round29932124, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.firewall | ✅ Clean (rocky, round29932148, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.git | ✅ Clean (ubuntu, round29932520, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.glusterfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932145, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.java | ✅ Clean (rocky, round29932088, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932118, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.kibana | ✅ Clean (ubuntu, round29932161, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.memcached | ✅ Clean (ubuntu, round29932099, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.mysql | ❌ Divergent - issue #2022 (rocky, round29932106, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.nfs | ✅ Clean (rocky, round29932096, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.nginx | ✅ Clean (ubuntu, round29932518, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.node_exporter | ✅ Clean (rocky, round29932166, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.nodejs | ✅ Clean (ubuntu, round29932113, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.ntp | ✅ Clean (rocky, round29932102, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.php | ✅ Clean (rocky, round29932092, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.php-versions | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932150, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.php-xdebug | ✅ Clean (rocky, round29932100, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.pip | ✅ Clean (ubuntu, round29932091, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.postgresql | ✅ Clean (ubuntu, round29932111, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.redis | ✅ Clean (ubuntu, round29932522, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.repo-epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932107, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.repo-remi | ✅ Clean (rocky, round29932156, 0.9.3250 debug, ansible-core 2.21.6). |
| geerlingguy.security | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932521, 0.9.3257 debug, ansible-core 2.21.6). |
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
| A-j-K.docker-install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932527, 0.9.3257 debug, ansible-core 2.21.6). |
| ANXS.postgresql | ❌ Divergent - issue #2029 (rocky, round29932459, 0.9.3257 debug, ansible-core 2.21.6). |
| GROG.package | ✅ Clean (rocky, round29932511, 0.9.3257 debug, ansible-core 2.21.6). |
| MichaelRigart.interfaces | ✅ Clean (rocky, round29932507, 0.9.3257 debug, ansible-core 2.21.6). |
| Oefenweb.dnsmasq | ✅ Clean (ubuntu, round29932516, 0.9.3257 debug, ansible-core 2.21.6). |
| Oefenweb.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932479, 0.9.3257 debug, ansible-core 2.21.6). |
| Oefenweb.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932509, 0.9.3257 debug, ansible-core 2.21.6). |
| Oefenweb.swapfile | ❌ Divergent - issue #2030 (ubuntu, round29932466, 0.9.3257 debug, ansible-core 2.21.6). |
| Stouts.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932502, 0.9.3257 debug, ansible-core 2.21.6). |
| Stouts.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932484, 0.9.3257 debug, ansible-core 2.21.6). |
| andrewrothstein.bash | ✅ Clean (rocky, round29932443, 0.9.3257 debug, ansible-core 2.21.6). |
| andrewrothstein.etcd | ✅ Clean (rocky, round29932457, 0.9.3257 debug, ansible-core 2.21.6). |
| andrewrothstein.etcd-cluster | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932481, 0.9.3257 debug, ansible-core 2.21.6). |
| andrewrothstein.sudoers | ✅ Clean (ubuntu, round29932438, 0.9.3257 debug, ansible-core 2.21.6). |
| andrewrothstein.unarchivedeps | ✅ Clean (ubuntu, round29932488, 0.9.3257 debug, ansible-core 2.21.6). |
| angstwad.docker_ubuntu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932499, 0.9.3257 debug, ansible-core 2.21.6). |
| ansible-network.network-engine | ✅ Clean (rocky, round29932463, 0.9.3257 debug, ansible-core 2.21.6). |
| arillso.authorized_key | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932485, 0.9.3257 debug, ansible-core 2.21.6). |
| arillso.defaultuser | ✅ Clean (ubuntu, round29932454, 0.9.3257 debug, ansible-core 2.21.6). |
| arillso.motd | ✅ Clean (rocky, round29932431, 0.9.3257 debug, ansible-core 2.21.6). |
| arillso.network | ✅ Clean (rocky, round29932453, 0.9.3257 debug, ansible-core 2.21.6). |
| arillso.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932437, 0.9.3257 debug, ansible-core 2.21.6). |
| arillso.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932421, 0.9.3257 debug, ansible-core 2.21.6). |
| arillso.repositories | ❌ Divergent - issue #2030 (ubuntu, round29932456, 0.9.3257 debug, ansible-core 2.21.6). |
| arillso.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932436, 0.9.3257 debug, ansible-core 2.21.6). |
| arillso.sudoers | ✅ Clean (ubuntu, round29932426, 0.9.3257 debug, ansible-core 2.21.6). |
| arillso.traefik | ❌ Divergent - issue #2031 (ubuntu, round29932474, 0.9.3257 debug, ansible-core 2.21.6). |
| arillso.users | ✅ Clean (rocky, round29932439, 0.9.3257 debug, ansible-core 2.21.6). |
| baschny.color_prompt | ✅ Clean (rocky, round29932503, 0.9.3257 debug, ansible-core 2.21.6). |
| bbaassssiiee.wso2zip | ✅ Clean (rocky, round29932524, 0.9.3257 debug, ansible-core 2.21.6). |
| bertvv.bind | ❌ Divergent - issue #2032 (ubuntu, round29932464, 0.9.3257 debug, ansible-core 2.21.6). |
| bertvv.samba | ✅ Clean (ubuntu, round29932500, 0.9.3257 debug, ansible-core 2.21.6). |
| brianshumate.consul | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932472, 0.9.3257 debug, ansible-core 2.21.6). |
| buluma.cron | ✅ Clean (rocky, round29932447, 0.9.3257 debug, ansible-core 2.21.6). |
| buluma.httpd | ✅ Clean (ubuntu, round29932460, 0.9.3257 debug, ansible-core 2.21.6). |
| buluma.java | ✅ Clean (ubuntu, round29932468, 0.9.3257 debug, ansible-core 2.21.6). |
| buluma.openssl | ✅ Clean (rocky, round29932449, 0.9.3257 debug, ansible-core 2.21.6). |
| buluma.selinux | ✅ Clean (ubuntu, round29932482, 0.9.3257 debug, ansible-core 2.21.6). |
| buluma.service | ✅ Clean (rocky, round29932489, 0.9.3257 debug, ansible-core 2.21.6). |
| christiangda.amazon_cloudwatch_agent | ❌ Divergent - issue #2033 (rocky, round29932471, 0.9.3257 debug, ansible-core 2.21.6). |
| cloudalchemy.blackbox-exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932422, 0.9.3257 debug, ansible-core 2.21.6). |
| cloudalchemy.snmp-exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932476, 0.9.3257 debug, ansible-core 2.21.6). |
| clouddrove.ansible_role_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932523, 0.9.3257 debug, ansible-core 2.21.6). |
| criecm.nginx | ❌ Divergent - issue #2034 (ubuntu, round29932526, 0.9.3257 debug, ansible-core 2.21.6). |
| gantsign.golang | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932451, 0.9.3257 debug, ansible-core 2.21.6). |
| gantsign.maven | ✅ Clean (ubuntu, round29932508, 0.9.3257 debug, ansible-core 2.21.6). |
| gantsign.oh-my-zsh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932515, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.apache-php-fpm | ✅ Clean (ubuntu, round29932424, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.clamav | ✅ Clean (ubuntu, round29932420, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.daemonize | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932470, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.docker_arm | ✅ Clean (rocky, round29932501, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.github-users | ✅ Clean (ubuntu, round29932494, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932432, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.helm | ✅ Clean (rocky, round29932429, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.htpasswd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932467, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.mailhog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932425, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.php-mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932490, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.ruby | ✅ Clean (ubuntu, round29932418, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.supervisor | ✅ Clean (rocky, round29932423, 0.9.3257 debug, ansible-core 2.21.6). |
| geerlingguy.varnish | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932434, 0.9.3257 debug, ansible-core 2.21.6). |
| giovtorres.epel | ✅ Clean (rocky, round29932419, 0.9.3257 debug, ansible-core 2.21.6). |
| giovtorres.tuned | ✅ Clean (rocky, round29932491, 0.9.3257 debug, ansible-core 2.21.6). |
| githubixx.ansible_role_wireguard | ✅ Clean (ubuntu, round29932496, 0.9.3257 debug, ansible-core 2.21.6). |
| haxorof.docker_ce | ✅ Clean (rocky, round29932477, 0.9.3257 debug, ansible-core 2.21.6). |
| idealista.prometheus_jmx_exporter_role | ✅ Clean (ubuntu, round29932428, 0.9.3257 debug, ansible-core 2.21.6). |
| itigoag.packages | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932446, 0.9.3257 debug, ansible-core 2.21.6). |
| joshkreud.base | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932525, 0.9.3257 debug, ansible-core 2.21.6). |
| jriguera.configdrive | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932510, 0.9.3257 debug, ansible-core 2.21.6). |
| jtyr.motd | ✅ Clean (ubuntu, round29932452, 0.9.3257 debug, ansible-core 2.21.6). |
| kwoodson.yedit | ✅ Clean (rocky, round29932497, 0.9.3257 debug, ansible-core 2.21.6). |
| monolithprojects.github_actions_runner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932461, 0.9.3257 debug, ansible-core 2.21.6). |
| mrlesmithjr.chrony | ✅ Clean (rocky, round29932455, 0.9.3257 debug, ansible-core 2.21.6). |
| mrlesmithjr.zfs | ✅ Clean (ubuntu, round29932462, 0.9.3257 debug, ansible-core 2.21.6). |
| nvidia_nvidia_driver | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29932465, 0.9.3257 debug, ansible-core 2.21.6). |
| paloaltonetworks.paloaltonetworks | ✅ Clean (rocky, round29932513, 0.9.3257 debug, ansible-core 2.21.6). |
| robertdebock.cron | ✅ Clean (rocky, round29932475, 0.9.3257 debug, ansible-core 2.21.6). |
| robertdebock.docker_compose | ✅ Clean (ubuntu, round29932480, 0.9.3257 debug, ansible-core 2.21.6). |
| robertdebock.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932473, 0.9.3257 debug, ansible-core 2.21.6). |
| robertdebock.httpd | ✅ Clean (ubuntu, round29932486, 0.9.3257 debug, ansible-core 2.21.6). |
| robertdebock.logrotate | ✅ Clean (rocky, round29932517, 0.9.3257 debug, ansible-core 2.21.6). |
| robertdebock.rsyslog | ✅ Clean (rocky, round29932469, 0.9.3257 debug, ansible-core 2.21.6). |
| robertdebock.selinux | ✅ Clean (rocky, round29932493, 0.9.3257 debug, ansible-core 2.21.6). |
| robertdebock.service | ✅ Clean (ubuntu, round29932498, 0.9.3257 debug, ansible-core 2.21.6). |
| robertdebock.sysctl | ✅ Clean (ubuntu, round29932430, 0.9.3257 debug, ansible-core 2.21.6). |
| robertdebock.users | ✅ Clean (rocky, round29932483, 0.9.3257 debug, ansible-core 2.21.6). |
| sbaerlocher.do-agent | ❌ Divergent - issue #2035 (rocky, round29932445, 0.9.3257 debug, ansible-core 2.21.6). |
| sbaerlocher.domain-membership | ✅ Clean (ubuntu, round29932444, 0.9.3257 debug, ansible-core 2.21.6). |
| sbaerlocher.ovirt-guest-agent | ✅ Clean (ubuntu, round29932442, 0.9.3257 debug, ansible-core 2.21.6). |
| sbaerlocher.qemu-guest-agent | ❌ Divergent - issue #2030 (ubuntu, round29932440, 0.9.3257 debug, ansible-core 2.21.6). |
| sbaerlocher.snmp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932427, 0.9.3257 debug, ansible-core 2.21.6). |
| sbaerlocher.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932458, 0.9.3257 debug, ansible-core 2.21.6). |
| sbaerlocher.update_management | ✅ Clean (rocky, round29932433, 0.9.3257 debug, ansible-core 2.21.6). |
| sbaerlocher.veeam-agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932450, 0.9.3257 debug, ansible-core 2.21.6). |
| sbaerlocher.wp-cli | ✅ Clean (rocky, round29932435, 0.9.3257 debug, ansible-core 2.21.6). |
| ssbarnea.ansible_role_helloworld | ✅ Clean (ubuntu, round29932514, 0.9.3257 debug, ansible-core 2.21.6). |
| stackhpc.libvirt-host | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29932448, 0.9.3257 debug, ansible-core 2.21.6). |
| stackhpc.libvirt-vm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932441, 0.9.3257 debug, ansible-core 2.21.6). |
| stackhpc.luks | ❌ Divergent - issue #2036 (ubuntu, round29932512, 0.9.3257 debug, ansible-core 2.21.6). |
| stackhpc.timezone | ✅ Clean (ubuntu, round29932504, 0.9.3257 debug, ansible-core 2.21.6). |
| stefangweichinger.ansible_rclone | ✅ Clean (ubuntu, round29932478, 0.9.3257 debug, ansible-core 2.21.6). |
| timorunge.sssd | ❌ Divergent - issue #2037 (rocky, round29932487, 0.9.3257 debug, ansible-core 2.21.6). |
| weareinteractive.environment | ✅ Clean (rocky, round29932495, 0.9.3257 debug, ansible-core 2.21.6). |
| weareinteractive.sudo | ✅ Clean (ubuntu, round29932492, 0.9.3257 debug, ansible-core 2.21.6). |
| weareinteractive.ufw | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29932505, 0.9.3257 debug, ansible-core 2.21.6). |
| zzet.rbenv | ✅ Clean (ubuntu, round29932506, 0.9.3257 debug, ansible-core 2.21.6). |
