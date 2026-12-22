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

A fourth reset on 2026-11-29 cleared the table again so every role is retested
after the pinned collection snapshot, the divergent-role re-draw and the harness
pass landed; the rows it held are kept in `ROLES_TESTED.full-2026-11-29-2.md`.

## Per-role status

| Role | Status |
| --- | --- |
| ANXS.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933560, 0.9.3271 debug, ansible-core 2.21.6). |
| DavidWittman.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933500, 0.9.3271 debug, ansible-core 2.21.6). |
| Oefenweb.swapfile | ✅ Clean (ubuntu, round29937392, 0.9.3398 debug, ansible-core 2.21.6). |
| Stouts.limits | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933476, 0.9.3271 debug, ansible-core 2.21.6). |
| UnderGreen.prometheus-exporters-common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933491, 0.9.3271 debug, ansible-core 2.21.6). |
| andrewrothstein.bash | ✅ Clean (ubuntu, round29933544, 0.9.3271 debug, ansible-core 2.21.6). |
| andrewrothstein.etcd | ✅ Clean (ubuntu, round29933558, 0.9.3271 debug, ansible-core 2.21.6). |
| andrewrothstein.sudoers | ✅ Clean (rocky, round29933539, 0.9.3271 debug, ansible-core 2.21.6). |
| ansible-ThoTeam.nexus3-oss | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933495, 0.9.3271 debug, ansible-core 2.21.6). |
| ansible-network.network-engine | ✅ Clean (ubuntu, round29933564, 0.9.3271 debug, ansible-core 2.21.6). |
| ansistrano.deploy | ✅ Clean (rocky, round29933477, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.ca_certificates | ✅ Clean (rocky, round29933513, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.defaultuser | ✅ Clean (rocky, round29933555, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.hosts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935123, 0.9.3323 debug, ansible-core 2.21.6). |
| arillso.motd | ✅ Clean (ubuntu, round29955171, 0.9.3868 debug, ansible-core 2.21.6). |
| arillso.network | ✅ Clean (ubuntu, round29933554, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.ntp | ✅ Clean (ubuntu, round29933538, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.postfix | ✅ Clean (ubuntu, round29933522, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.repositories | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944010, 0.9.3541 debug, ansible-core 2.21.6). |
| arillso.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933537, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.sudoers | ✅ Clean (rocky, round29933527, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.traefik | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933575, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.users | ✅ Clean (ubuntu, round29933540, 0.9.3271 debug, ansible-core 2.21.6). |
| artis3n.tailscale | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933508, 0.9.3271 debug, ansible-core 2.21.6). |
| bertvv.bind | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933770, 0.9.3281 debug, ansible-core 2.21.6). |
| brianshumate.consul | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933573, 0.9.3271 debug, ansible-core 2.21.6). |
| buluma.ca_certificates | ✅ Clean (rocky, round29933509, 0.9.3271 debug, ansible-core 2.21.6). |
| buluma.cron | ✅ Clean (ubuntu, round29933548, 0.9.3271 debug, ansible-core 2.21.6). |
| buluma.httpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935126, 0.9.3323 debug, ansible-core 2.21.6). |
| buluma.java | ✅ Clean (rocky, round29933569, 0.9.3271 debug, ansible-core 2.21.6). |
| buluma.multi | ✅ Clean (ubuntu, round29933585, 0.9.3271 debug, ansible-core 2.21.6). |
| buluma.openssl | ✅ Clean (ubuntu, round29933550, 0.9.3271 debug, ansible-core 2.21.6). |
| buluma.python_pip | ✅ Clean (ubuntu, round29933494, 0.9.3271 debug, ansible-core 2.21.6). |
| chmduquesne.network_interfaces | ❌ Divergent - issue #2065 (ubuntu, round29933581, 0.9.3271 debug, ansible-core 2.21.6). |
| christiangda.amazon_cloudwatch_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933572, 0.9.3271 debug, ansible-core 2.21.6). |
| cloudalchemy.alertmanager | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933482, 0.9.3271 debug, ansible-core 2.21.6). |
| cloudalchemy.blackbox-exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933523, 0.9.3271 debug, ansible-core 2.21.6). |
| cloudalchemy.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933481, 0.9.3271 debug, ansible-core 2.21.6). |
| defunctzombie.coreos-bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933518, 0.9.3271 debug, ansible-core 2.21.6). |
| dj-wasabi.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935244, 0.9.3326 debug, ansible-core 2.21.6). |
| dubzland.networking | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942562, 0.9.3521 debug, ansible-core 2.21.6). |
| evrardjp.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933484, 0.9.3271 debug, ansible-core 2.21.6). |
| gantsign.golang | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933552, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.apache | ✅ Clean (rocky, round29965083, 0.9.4026 debug, ansible-core 2.21.6). |
| geerlingguy.apache-php-fpm | ✅ Clean (rocky, round29933525, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933478, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.clamav | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933521, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.daemonize | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933571, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.elasticsearch | ✅ Clean (ubuntu, round29933492, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.firewall | ✅ Clean (ubuntu, round29933488, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.git | ✅ Clean (ubuntu, round29965084, 0.9.4026 debug, ansible-core 2.21.6). |
| geerlingguy.gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933533, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.glusterfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933486, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.helm | ✅ Clean (ubuntu, round29933530, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.htpasswd | ✅ Clean (ubuntu, round29933568, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.kibana | ✅ Clean (rocky, round29933493, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.mailhog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933526, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.nginx | ✅ Clean (ubuntu, round29965082, 0.9.4026 debug, ansible-core 2.21.6). |
| geerlingguy.node_exporter | ✅ Clean (rocky, round29964577, 0.9.4018 debug, ansible-core 2.21.6). |
| geerlingguy.redis | ✅ Clean (ubuntu, round29965086, 0.9.4026 debug, ansible-core 2.21.6). |
| geerlingguy.ruby | ✅ Clean (rocky, round29933519, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.security | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965085, 0.9.4026 debug, ansible-core 2.21.6). |
| geerlingguy.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933524, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.swap | ✅ Clean (ubuntu, round29948813, 0.9.3600 debug, ansible-core 2.21.6). |
| geerlingguy.varnish | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933535, 0.9.3271 debug, ansible-core 2.21.6). |
| giovtorres.epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933520, 0.9.3271 debug, ansible-core 2.21.6). |
| hifis.unattended_upgrades | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933503, 0.9.3271 debug, ansible-core 2.21.6). |
| idealista.prometheus_jmx_exporter_role | ✅ Clean (rocky, round29933529, 0.9.3271 debug, ansible-core 2.21.6). |
| igor_nikiforov.journald | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933499, 0.9.3271 debug, ansible-core 2.21.6). |
| igor_nikiforov.sysctl | ✅ Clean (rocky, round29933501, 0.9.3271 debug, ansible-core 2.21.6). |
| inovia-team.phantomjs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933584, 0.9.3271 debug, ansible-core 2.21.6). |
| itigoag.packages | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933769, 0.9.3281 debug, ansible-core 2.21.6). |
| jdauphant.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933515, 0.9.3271 debug, ansible-core 2.21.6). |
| jtyr.motd | ✅ Clean (rocky, round29933553, 0.9.3271 debug, ansible-core 2.21.6). |
| juju4.gift | ✅ Clean (ubuntu, round29960573, 0.9.3965 debug, ansible-core 2.21.6). |
| krzysztof-magosa.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933480, 0.9.3271 debug, ansible-core 2.21.6). |
| kyl191.openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933502, 0.9.3271 debug, ansible-core 2.21.6). |
| lablabs.rke2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933497, 0.9.3271 debug, ansible-core 2.21.6). |
| lean_delivery.java | ✅ Clean (ubuntu, round29933516, 0.9.3271 debug, ansible-core 2.21.6). |
| mbocquet.tmpfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933483, 0.9.3271 debug, ansible-core 2.21.6). |
| monolithprojects.github_actions_runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933562, 0.9.3271 debug, ansible-core 2.21.6). |
| mrlesmithjr.chrony | ✅ Clean (ubuntu, round29933556, 0.9.3271 debug, ansible-core 2.21.6). |
| mrlesmithjr.netplan | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933489, 0.9.3271 debug, ansible-core 2.21.6). |
| mrlesmithjr.zfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933563, 0.9.3271 debug, ansible-core 2.21.6). |
| newrelic.newrelic_install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933507, 0.9.3271 debug, ansible-core 2.21.6). |
| nginxinc.nginx_config | ✅ Clean (rocky, round29933479, 0.9.3271 debug, ansible-core 2.21.6). |
| nickjj.docker | ✅ Clean (ubuntu, round29933510, 0.9.3271 debug, ansible-core 2.21.6). |
| nvidia.nvidia_driver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933566, 0.9.3271 debug, ansible-core 2.21.6). |
| patrickjahns.promtail | ✅ Clean (rocky, round29933517, 0.9.3271 debug, ansible-core 2.21.6). |
| robertdebock.buildtools | ✅ Clean (rocky, round29933505, 0.9.3271 debug, ansible-core 2.21.6). |
| robertdebock.core_dependencies | ✅ Clean (ubuntu, round29933496, 0.9.3271 debug, ansible-core 2.21.6). |
| robertdebock.fail2ban | ✅ Clean (ubuntu, round29933574, 0.9.3271 debug, ansible-core 2.21.6). |
| robertdebock.python_pip | ✅ Clean (ubuntu, round29933514, 0.9.3271 debug, ansible-core 2.21.6). |
| robertdebock.rsyslog | ✅ Clean (ubuntu, round29933570, 0.9.3271 debug, ansible-core 2.21.6). |
| robertdebock.sysctl | ✅ Clean (rocky, round29933531, 0.9.3271 debug, ansible-core 2.21.6). |
| rvm.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933504, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.do-agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933546, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.domain-membership | ✅ Clean (rocky, round29933545, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.ovirt-guest-agent | ✅ Clean (rocky, round29933543, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.qemu-guest-agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940278, 0.9.3469 debug, ansible-core 2.21.6). |
| sbaerlocher.snmp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933528, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933559, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.update_management | ✅ Clean (ubuntu, round29933534, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.veeam-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933551, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.wp-cli | ✅ Clean (ubuntu, round29933536, 0.9.3271 debug, ansible-core 2.21.6). |
| sensu.sensu | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933490, 0.9.3271 debug, ansible-core 2.21.6). |
| stackhpc.libvirt-host | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933549, 0.9.3271 debug, ansible-core 2.21.6). |
| stackhpc.libvirt-vm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933542, 0.9.3271 debug, ansible-core 2.21.6). |
| willshersystems.sshd | ✅ Clean (ubuntu, round29960046, 0.9.3954 debug, ansible-core 2.21.6). |
| xanmanning.k3s | ✅ Clean (rocky, round29933485, 0.9.3271 debug, ansible-core 2.21.6). |
| GROG.authorized-key | ✅ Clean (rocky, round29933816, 0.9.3281 debug, ansible-core 2.21.6). |
| GROG.management-user | ✅ Clean (rocky, round29933864, 0.9.3281 debug, ansible-core 2.21.6). |
| GROG.package | ✅ Clean (ubuntu, round29933807, 0.9.3281 debug, ansible-core 2.21.6). |
| GROG.sudo | ✅ Clean (ubuntu, round29933833, 0.9.3281 debug, ansible-core 2.21.6). |
| GROG.user | ✅ Clean (rocky, round29933820, 0.9.3281 debug, ansible-core 2.21.6). |
| MichaelRigart.interfaces | ✅ Clean (ubuntu, round29933803, 0.9.3281 debug, ansible-core 2.21.6). |
| Oefenweb.dnsmasq | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933812, 0.9.3281 debug, ansible-core 2.21.6). |
| Oefenweb.fail2ban | ✅ Clean (ubuntu, round29933775, 0.9.3281 debug, ansible-core 2.21.6). |
| Oefenweb.postfix | ✅ Clean (ubuntu, round29933805, 0.9.3281 debug, ansible-core 2.21.6). |
| PowerDNS.pdns | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935250, 0.9.3326 debug, ansible-core 2.21.6). |
| Stouts.collectd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933845, 0.9.3281 debug, ansible-core 2.21.6). |
| Stouts.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933798, 0.9.3281 debug, ansible-core 2.21.6). |
| Stouts.hostname | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933841, 0.9.3281 debug, ansible-core 2.21.6). |
| Stouts.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933780, 0.9.3281 debug, ansible-core 2.21.6). |
| Stouts.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933832, 0.9.3281 debug, ansible-core 2.21.6). |
| Stouts.python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933836, 0.9.3281 debug, ansible-core 2.21.6). |
| andrewrothstein.alpine-glibc-shim | ✅ Clean (ubuntu, round29933823, 0.9.3281 debug, ansible-core 2.21.6). |
| andrewrothstein.calicoctl | ✅ Clean (rocky, round29933842, 0.9.3281 debug, ansible-core 2.21.6). |
| andrewrothstein.etcd-cluster | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933777, 0.9.3281 debug, ansible-core 2.21.6). |
| andrewrothstein.kind | ✅ Clean (rocky, round29933846, 0.9.3281 debug, ansible-core 2.21.6). |
| andrewrothstein.unarchivedeps | ✅ Clean (rocky, round29933784, 0.9.3281 debug, ansible-core 2.21.6). |
| angstwad.docker_ubuntu | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933795, 0.9.3281 debug, ansible-core 2.21.6). |
| arillso.authorized_key | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933781, 0.9.3281 debug, ansible-core 2.21.6). |
| atosatto.docker-swarm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933851, 0.9.3281 debug, ansible-core 2.21.6). |
| baschny.color_prompt | ✅ Clean (ubuntu, round29933799, 0.9.3281 debug, ansible-core 2.21.6). |
| bdellegrazie.ansible-role-prometheus_exporter | ✅ Clean (ubuntu, round29933859, 0.9.3281 debug, ansible-core 2.21.6). |
| bertvv.dhcp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933857, 0.9.3281 debug, ansible-core 2.21.6). |
| bertvv.samba | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933796, 0.9.3281 debug, ansible-core 2.21.6). |
| bit_kitchen_openwrt_storage | ⚠ ansible's own python crashed gathering facts; nothing to compare (ubuntu, round29940037, 0.9.3458 debug, ansible-core 2.21.6). |
| bobbyrenwick.pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933827, 0.9.3281 debug, ansible-core 2.21.6). |
| borgbase.ansible_role_borgbackup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933867, 0.9.3281 debug, ansible-core 2.21.6). |
| brianshumate.vault | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933844, 0.9.3281 debug, ansible-core 2.21.6). |
| buluma.git | ✅ Clean (rocky, round29933854, 0.9.3281 debug, ansible-core 2.21.6). |
| buluma.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935245, 0.9.3326 debug, ansible-core 2.21.6). |
| buluma.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933840, 0.9.3281 debug, ansible-core 2.21.6). |
| buluma.selinux | ✅ Clean (rocky, round29933778, 0.9.3281 debug, ansible-core 2.21.6). |
| buluma.service | ✅ Clean (ubuntu, round29933785, 0.9.3281 debug, ansible-core 2.21.6). |
| christiangda.awscli_configure | ✅ Clean (ubuntu, round29935638, 0.9.3339 debug, ansible-core 2.21.6). |
| cloudalchemy.snmp-exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933772, 0.9.3281 debug, ansible-core 2.21.6). |
| dhoeric.aws-ssm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933819, 0.9.3281 debug, ansible-core 2.21.6). |
| entercloudsuite.prometheus-exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933863, 0.9.3281 debug, ansible-core 2.21.6). |
| exphost.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933875, 0.9.3281 debug, ansible-core 2.21.6). |
| gantsign.maven | ✅ Clean (rocky, round29933804, 0.9.3281 debug, ansible-core 2.21.6). |
| gantsign.oh-my-zsh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933811, 0.9.3281 debug, ansible-core 2.21.6). |
| gantsign.visual-studio-code | ✅ Clean (ubuntu, round29933861, 0.9.3281 debug, ansible-core 2.21.6). |
| geerlingguy.aws-inspector | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933817, 0.9.3281 debug, ansible-core 2.21.6). |
| geerlingguy.awx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933824, 0.9.3281 debug, ansible-core 2.21.6). |
| geerlingguy.docker_arm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933797, 0.9.3281 debug, ansible-core 2.21.6). |
| geerlingguy.github-users | ✅ Clean (rocky, round29933790, 0.9.3281 debug, ansible-core 2.21.6). |
| geerlingguy.kubernetes | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935246, 0.9.3326 debug, ansible-core 2.21.6). |
| geerlingguy.logstash | ✅ Clean (rocky, round29933818, 0.9.3281 debug, ansible-core 2.21.6). |
| geerlingguy.packer | ✅ Clean (rocky, round29933838, 0.9.3281 debug, ansible-core 2.21.6). |
| geerlingguy.php-mysql | ✅ Clean (rocky, round29933786, 0.9.3281 debug, ansible-core 2.21.6). |
| geerlingguy.postfix | ✅ Clean (rocky, round29933852, 0.9.3281 debug, ansible-core 2.21.6). |
| geerlingguy.rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935248, 0.9.3326 debug, ansible-core 2.21.6). |
| geerlingguy_solr | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29935247, 0.9.3326 debug, ansible-core 2.21.6). |
| geerlingguy.ssh-chroot-jail | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933843, 0.9.3281 debug, ansible-core 2.21.6). |
| giovtorres.tuned | ✅ Clean (ubuntu, round29933787, 0.9.3281 debug, ansible-core 2.21.6). |
| githubixx.ansible_role_wireguard | ✅ Clean (rocky, round29933792, 0.9.3281 debug, ansible-core 2.21.6). |
| githubixx.kubernetes_ca | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935350, 0.9.3326 debug, ansible-core 2.21.6). |
| haxorof.docker_ce | ✅ Clean (ubuntu, round29933773, 0.9.3281 debug, ansible-core 2.21.6). |
| ipr-cnrs.glpi_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933866, 0.9.3281 debug, ansible-core 2.21.6). |
| ipr-cnrs.nftables | ✅ Clean (ubuntu, round29933829, 0.9.3281 debug, ansible-core 2.21.6). |
| jfrog-qa.QaAnsibleRole | ✅ Clean (rocky, round29933856, 0.9.3281 debug, ansible-core 2.21.6). |
| jriguera.configdrive | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933806, 0.9.3281 debug, ansible-core 2.21.6). |
| kamaln7.swapfile | ✅ Clean (rocky, round29933814, 0.9.3281 debug, ansible-core 2.21.6). |
| kbrebanov.rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933848, 0.9.3281 debug, ansible-core 2.21.6). |
| kwoodson.yedit | ✅ Clean (ubuntu, round29933793, 0.9.3281 debug, ansible-core 2.21.6). |
| l3d.restic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935249, 0.9.3326 debug, ansible-core 2.21.6). |
| manala.cron | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933834, 0.9.3281 debug, ansible-core 2.21.6). |
| mesaguy.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933821, 0.9.3281 debug, ansible-core 2.21.6). |
| mrlesmithjr.domain-join | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933853, 0.9.3281 debug, ansible-core 2.21.6). |
| nuclon.sql_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964578, 0.9.4018 debug, ansible-core 2.21.6). |
| nvidia.nvidia_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933831, 0.9.3281 debug, ansible-core 2.21.6). |
| ome.cadvisor | ✅ Clean (rocky, round29933860, 0.9.3281 debug, ansible-core 2.21.6). |
| paloaltonetworks.paloaltonetworks | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933809, 0.9.3281 debug, ansible-core 2.21.6). |
| robertdebock.cron | ✅ Clean (ubuntu, round29933771, 0.9.3281 debug, ansible-core 2.21.6). |
| robertdebock.docker_compose | ✅ Clean (rocky, round29933776, 0.9.3281 debug, ansible-core 2.21.6). |
| robertdebock.hashicorp | ✅ Clean (rocky, round29933868, 0.9.3281 debug, ansible-core 2.21.6). |
| robertdebock.httpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933782, 0.9.3281 debug, ansible-core 2.21.6). |
| robertdebock.java | ✅ Clean (ubuntu, round29933847, 0.9.3281 debug, ansible-core 2.21.6). |
| robertdebock.logrotate | ✅ Clean (ubuntu, round29933813, 0.9.3281 debug, ansible-core 2.21.6). |
| robertdebock.mysql | ✅ Clean (ubuntu, round29933976, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.openssl | ✅ Clean (rocky, round29933830, 0.9.3281 debug, ansible-core 2.21.6). |
| robertdebock.selinux | ✅ Clean (ubuntu, round29933789, 0.9.3281 debug, ansible-core 2.21.6). |
| robertdebock.service | ✅ Clean (rocky, round29933794, 0.9.3281 debug, ansible-core 2.21.6). |
| robertdebock.users | ✅ Clean (ubuntu, round29933779, 0.9.3281 debug, ansible-core 2.21.6). |
| roles-ansible.restic | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933978, 0.9.3289 debug, ansible-core 2.21.6). |
| ruzickap.vmwaretools | ✅ Clean (rocky, round29933862, 0.9.3281 debug, ansible-core 2.21.6). |
| ryandaniels.create_users | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933849, 0.9.3281 debug, ansible-core 2.21.6). |
| samdoran.fish | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933835, 0.9.3281 debug, ansible-core 2.21.6). |
| ssbarnea.ansible_role_helloworld | ✅ Clean (rocky, round29933810, 0.9.3281 debug, ansible-core 2.21.6). |
| stackhpc.luks | ✅ Clean (ubuntu, round29964764, 0.9.4022 debug, ansible-core 2.21.6). |
| stackhpc.timezone | ✅ Clean (rocky, round29933800, 0.9.3281 debug, ansible-core 2.21.6). |
| staticdev.pyenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933826, 0.9.3281 debug, ansible-core 2.21.6). |
| stefangweichinger.ansible_rclone | ✅ Clean (rocky, round29933774, 0.9.3281 debug, ansible-core 2.21.6). |
| stuvusIT.reverse_proxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955653, 0.9.3884 debug, ansible-core 2.21.6). |
| timorunge.sssd | ✅ Clean (ubuntu, round29933783, 0.9.3281 debug, ansible-core 2.21.6). |
| weareinteractive.environment | ✅ Clean (ubuntu, round29933791, 0.9.3281 debug, ansible-core 2.21.6). |
| weareinteractive.openssl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933858, 0.9.3281 debug, ansible-core 2.21.6). |
| weareinteractive.sudo | ✅ Clean (rocky, round29933788, 0.9.3281 debug, ansible-core 2.21.6). |
| weareinteractive.ufw | ✅ Clean (ubuntu, round29933801, 0.9.3281 debug, ansible-core 2.21.6). |
| zzet.rbenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933802, 0.9.3281 debug, ansible-core 2.21.6). |
| A-j-K.docker-install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946752, 0.9.3567 debug, ansible-core 2.21.6). |
| GROG.debug-variable | ✅ Clean (ubuntu, round29934022, 0.9.3289 debug, ansible-core 2.21.6). |
| MindPointGroup.rhel9_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934058, 0.9.3289 debug, ansible-core 2.21.6). |
| Oefenweb.apt | ✅ Clean (ubuntu, round29933990, 0.9.3289 debug, ansible-core 2.21.6). |
| Oefenweb.ssh_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934053, 0.9.3289 debug, ansible-core 2.21.6). |
| Oefenweb.sysctl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934029, 0.9.3289 debug, ansible-core 2.21.6). |
| PowerDNS.pdns_recursor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934465, 0.9.3303 debug, ansible-core 2.21.6). |
| RedHatGov.openstack_instance | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965088, 0.9.4026 debug, ansible-core 2.21.6). |
| William-Yeh.fluentd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933985, 0.9.3289 debug, ansible-core 2.21.6). |
| adriagalin.motd | ✅ Clean (ubuntu, round29933980, 0.9.3289 debug, ansible-core 2.21.6). |
| alvistack.jira | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933987, 0.9.3289 debug, ansible-core 2.21.6). |
| andrewrothstein.conda-env | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934039, 0.9.3289 debug, ansible-core 2.21.6). |
| andrewrothstein.kubernetes-helm | ✅ Clean (rocky, round29934019, 0.9.3289 debug, ansible-core 2.21.6). |
| andrewrothstein.temurin | ✅ Clean (rocky, round29934017, 0.9.3289 debug, ansible-core 2.21.6). |
| ansible-network.config_manager | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933979, 0.9.3289 debug, ansible-core 2.21.6). |
| atosatto.minio | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934043, 0.9.3289 debug, ansible-core 2.21.6). |
| avanov.pyenv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934004, 0.9.3289 debug, ansible-core 2.21.6). |
| bennojoy.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934065, 0.9.3289 debug, ansible-core 2.21.6). |
| bmeme.drupal | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934067, 0.9.3289 debug, ansible-core 2.21.6). |
| buluma.apt_autostart | ✅ Clean (rocky, round29934015, 0.9.3289 debug, ansible-core 2.21.6). |
| buluma.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934064, 0.9.3289 debug, ansible-core 2.21.6). |
| buluma.hashicorp | ✅ Clean (ubuntu, round29934070, 0.9.3289 debug, ansible-core 2.21.6). |
| buluma.pip | ✅ Clean (rocky, round29933999, 0.9.3289 debug, ansible-core 2.21.6). |
| buluma.repo_epel | ✅ Clean (rocky, round29934037, 0.9.3289 debug, ansible-core 2.21.6). |
| buluma.zabbix_repository | ✅ Clean (rocky, round29935647, 0.9.3339 debug, ansible-core 2.21.6). |
| caddy_ansible.caddy_ansible | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935642, 0.9.3339 debug, ansible-core 2.21.6). |
| ckaserer.tftp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934027, 0.9.3289 debug, ansible-core 2.21.6). |
| cloudalchemy.pushgateway | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961415, 0.9.3984 debug, ansible-core 2.21.6). |
| darkwizard242.python3 | ✅ Clean (ubuntu, round29934024, 0.9.3289 debug, ansible-core 2.21.6). |
| deekayen.awscli2 | ✅ Clean (ubuntu, round29934000, 0.9.3289 debug, ansible-core 2.21.6). |
| entercloudsuite.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934018, 0.9.3289 debug, ansible-core 2.21.6). |
| entercloudsuite.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934061, 0.9.3289 debug, ansible-core 2.21.6). |
| entercloudsuite.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934060, 0.9.3289 debug, ansible-core 2.21.6). |
| ericsysmin.chrony | ✅ Clean (ubuntu, round29934038, 0.9.3289 debug, ansible-core 2.21.6). |
| exploide.dnf-automatic | ✅ Clean (rocky, round29934003, 0.9.3289 debug, ansible-core 2.21.6). |
| gahan-corporation.tower | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933998, 0.9.3289 debug, ansible-core 2.21.6). |
| galaxyproject.postgresql | ✅ Clean (ubuntu, round29934020, 0.9.3289 debug, ansible-core 2.21.6). |
| gantsign.java | ✅ Clean (ubuntu, round29933982, 0.9.3289 debug, ansible-core 2.21.6). |
| geerlingguy.collectd-signalfx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934002, 0.9.3289 debug, ansible-core 2.21.6). |
| geerlingguy.containerd | ✅ Clean (ubuntu, round29934066, 0.9.3289 debug, ansible-core 2.21.6). |
| geerlingguy.dotfiles | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934031, 0.9.3289 debug, ansible-core 2.21.6). |
| geerlingguy.elasticsearch-curator | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934051, 0.9.3289 debug, ansible-core 2.21.6). |
| geerlingguy.fluentd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934028, 0.9.3289 debug, ansible-core 2.21.6). |
| geerlingguy.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934008, 0.9.3289 debug, ansible-core 2.21.6). |
| geerlingguy.php-pecl | ✅ Clean (rocky, round29934021, 0.9.3289 debug, ansible-core 2.21.6). |
| genadipost.foreman_repositories | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961412, 0.9.3984 debug, ansible-core 2.21.6). |
| geoffreyvanwyk.moodle_uninstall | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934084, 0.9.3289 debug, ansible-core 2.21.6). |
| grulicht.portainer_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934063, 0.9.3289 debug, ansible-core 2.21.6). |
| huxcrux.unattended_upgrades | ✅ Clean (rocky, round29934069, 0.9.3289 debug, ansible-core 2.21.6). |
| imntreal.epic_odb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934074, 0.9.3289 debug, ansible-core 2.21.6). |
| inverse_inc.gitlab_buildpkg_tools | ✅ Clean (rocky, round29935639, 0.9.3339 debug, ansible-core 2.21.6). |
| johanmeiring.sftp-server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934054, 0.9.3289 debug, ansible-core 2.21.6). |
| jonaspammer.bootstrap | ✅ Clean (ubuntu, round29934016, 0.9.3289 debug, ansible-core 2.21.6). |
| jpnewman.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934030, 0.9.3289 debug, ansible-core 2.21.6). |
| juju4.auditd | ✅ Clean (rocky, round29934025, 0.9.3289 debug, ansible-core 2.21.6). |
| l3d.gitea | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933989, 0.9.3289 debug, ansible-core 2.21.6). |
| lae.netbox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934068, 0.9.3289 debug, ansible-core 2.21.6). |
| marcinpraczko.goss-install | ✅ Clean (rocky, round29934001, 0.9.3289 debug, ansible-core 2.21.6). |
| mrlesmithjr.manage_lvm | ✅ Clean (ubuntu, round29934042, 0.9.3289 debug, ansible-core 2.21.6). |
| mrlesmithjr.mdadm | ✅ Clean (rocky, round29934041, 0.9.3289 debug, ansible-core 2.21.6). |
| mrlesmithjr.postfix | ✅ Clean (ubuntu, round29934036, 0.9.3289 debug, ansible-core 2.21.6). |
| mrlesmithjr.squid | ✅ Clean (ubuntu, round29934052, 0.9.3289 debug, ansible-core 2.21.6). |
| oasis_roles.rhsm | ✅ Clean (rocky, round29934033, 0.9.3289 debug, ansible-core 2.21.6). |
| ome.fluentd | ✅ Clean (rocky, round29933983, 0.9.3289 debug, ansible-core 2.21.6). |
| ome.nfs_mount | ✅ Clean (rocky, round29934007, 0.9.3289 debug, ansible-core 2.21.6). |
| ome.prometheus_postgres | ✅ Clean (ubuntu, round29934062, 0.9.3289 debug, ansible-core 2.21.6). |
| openmicroscopy.network-cloud-interfaces | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935643, 0.9.3339 debug, ansible-core 2.21.6). |
| orachide.fluentbit | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934072, 0.9.3289 debug, ansible-core 2.21.6). |
| pkorobeinikov.apt-repository | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933996, 0.9.3289 debug, ansible-core 2.21.6). |
| rhtconsulting.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934049, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.apt_autostart | ✅ Clean (ubuntu, round29934050, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.autofs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935644, 0.9.3339 debug, ansible-core 2.21.6). |
| robertdebock.ca_certificates | ✅ Clean (ubuntu, round29933986, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.docker_ce | ✅ Clean (rocky, round29934075, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.elastic_repo | ✅ Clean (rocky, round29934059, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.gitlab_runner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934023, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.grub | ✅ Clean (rocky, round29934057, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.haveged | ✅ Clean (ubuntu, round29934040, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.php | ✅ Clean (ubuntu, round29934026, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.php_fpm | ✅ Clean (rocky, round29934073, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.postfix | ✅ Clean (ubuntu, round29934012, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.reboot | ✅ Clean (rocky, round29934011, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.ulimit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934055, 0.9.3289 debug, ansible-core 2.21.6). |
| robertdebock.vault | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934048, 0.9.3289 debug, ansible-core 2.21.6). |
| roles-ansible.gitea | ✅ Clean (rocky, round29933997, 0.9.3289 debug, ansible-core 2.21.6). |
| russia9.initial_server_setup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936406, 0.9.3358 debug, ansible-core 2.21.6). |
| shelleg.ansible_role_portainer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933993, 0.9.3289 debug, ansible-core 2.21.6). |
| signalfx.smart_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934032, 0.9.3289 debug, ansible-core 2.21.6). |
| srsp.oracle-java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935645, 0.9.3339 debug, ansible-core 2.21.6). |
| stackhpc.ansible-role-dell-powerconnect-switch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934045, 0.9.3289 debug, ansible-core 2.21.6). |
| stackhpc.ansible-role-mellanox-switch | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934044, 0.9.3289 debug, ansible-core 2.21.6). |
| stackhpc.ansible-role-os-networks | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935646, 0.9.3339 debug, ansible-core 2.21.6). |
| stackhpc.grafana-conf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934013, 0.9.3289 debug, ansible-core 2.21.6). |
| stackhpc.os-images | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933992, 0.9.3289 debug, ansible-core 2.21.6). |
| stackhpc.os-openstackclient | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935641, 0.9.3339 debug, ansible-core 2.21.6). |
| stackhpc.os_openstacksdk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934014, 0.9.3289 debug, ansible-core 2.21.6). |
| stackhpc.systemd_networkd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934005, 0.9.3289 debug, ansible-core 2.21.6). |
| stuvusIT.systemd-timesyncd | ✅ Clean (ubuntu, round29934010, 0.9.3289 debug, ansible-core 2.21.6). |
| weareinteractive.cron | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934071, 0.9.3289 debug, ansible-core 2.21.6). |
| weareinteractive.users | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934056, 0.9.3289 debug, ansible-core 2.21.6). |
| weareinteractive.vsftpd | ✅ Clean (ubuntu, round29933984, 0.9.3289 debug, ansible-core 2.21.6). |
| ypsman.timedatectl | ✅ Clean (ubuntu, round29934034, 0.9.3289 debug, ansible-core 2.21.6). |
| Comcast.sdkman | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936303, 0.9.3358 debug, ansible-core 2.21.6). |
| GROG.reboot | ✅ Clean (rocky, round29934490, 0.9.3303 debug, ansible-core 2.21.6). |
| GoogleCloudPlatform.google_cloud_ops_agents | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934471, 0.9.3303 debug, ansible-core 2.21.6). |
| MindPointGroup.rhel9_stig | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934513, 0.9.3303 debug, ansible-core 2.21.6). |
| Oefenweb.latest_r | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934540, 0.9.3303 debug, ansible-core 2.21.6). |
| Oefenweb.locales | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934536, 0.9.3303 debug, ansible-core 2.21.6). |
| SimpliField.transparent-huge-pages | ✅ Clean (ubuntu, round29934473, 0.9.3303 debug, ansible-core 2.21.6). |
| alertlogic.al_agents | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934496, 0.9.3303 debug, ansible-core 2.21.6). |
| andrewrothstein.epel | ✅ Clean (ubuntu, round29934481, 0.9.3303 debug, ansible-core 2.21.6). |
| andrewrothstein.git | ✅ Clean (rocky, round29934546, 0.9.3303 debug, ansible-core 2.21.6). |
| andrewrothstein.sops | ✅ Clean (ubuntu, round29934561, 0.9.3303 debug, ansible-core 2.21.6). |
| andrewrothstein.terraform | ✅ Clean (rocky, round29934554, 0.9.3303 debug, ansible-core 2.21.6). |
| ansible-network.cisco_ios | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934531, 0.9.3303 debug, ansible-core 2.21.6). |
| azure.azure_modules | ✅ Clean (rocky, round29934512, 0.9.3303 debug, ansible-core 2.21.6). |
| bdellegrazie.ca_certificates | ✅ Clean (ubuntu, round29934549, 0.9.3303 debug, ansible-core 2.21.6). |
| bdellegrazie.haproxy_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934542, 0.9.3303 debug, ansible-core 2.21.6). |
| bertvv.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934525, 0.9.3303 debug, ansible-core 2.21.6). |
| bodsch.snapd | ✅ Clean (rocky, round29936301, 0.9.3358 debug, ansible-core 2.21.6). |
| buluma.apache | ✅ Clean (ubuntu, round29934489, 0.9.3303 debug, ansible-core 2.21.6). |
| buluma.common | ✅ Clean (rocky, round29935921, 0.9.3344 debug, ansible-core 2.21.6). |
| buluma.docker | ✅ Clean (ubuntu, round29934553, 0.9.3303 debug, ansible-core 2.21.6). |
| buluma.npm | ✅ Clean (rocky, round29934530, 0.9.3303 debug, ansible-core 2.21.6). |
| buluma.postfix | ✅ Clean (ubuntu, round29934543, 0.9.3303 debug, ansible-core 2.21.6). |
| buluma.reboot | ✅ Clean (ubuntu, round29934505, 0.9.3303 debug, ansible-core 2.21.6). |
| buluma.setuptools | ✅ Clean (ubuntu, round29934467, 0.9.3303 debug, ansible-core 2.21.6). |
| buluma.systemd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934491, 0.9.3303 debug, ansible-core 2.21.6). |
| claranet.sshd | ✅ Clean (ubuntu, round29934557, 0.9.3303 debug, ansible-core 2.21.6). |
| clay584.parse_genie | ✅ Clean (rocky, round29934488, 0.9.3303 debug, ansible-core 2.21.6). |
| cloudalchemy.mysqld_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958470, 0.9.3937 debug, ansible-core 2.21.6). |
| cloudalchemy.process_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960155, 0.9.3954 debug, ansible-core 2.21.6). |
| diodonfrost.terraform | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934551, 0.9.3303 debug, ansible-core 2.21.6). |
| entercloudsuite.orchestrator | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934474, 0.9.3303 debug, ansible-core 2.21.6). |
| fauust.mariadb | ✅ Clean (rocky, round29934500, 0.9.3303 debug, ansible-core 2.21.6). |
| florianutz.ubuntu1804_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934469, 0.9.3303 debug, ansible-core 2.21.6). |
| fpm-git.nimble-streamer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934528, 0.9.3303 debug, ansible-core 2.21.6). |
| fuzzymistborn.autorestic | ✅ Clean (ubuntu, round29934523, 0.9.3303 debug, ansible-core 2.21.6). |
| galaxyproject.cvmfs | ✅ Clean (rocky, round29934472, 0.9.3303 debug, ansible-core 2.21.6). |
| gantsign.antigen | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934477, 0.9.3303 debug, ansible-core 2.21.6). |
| gantsign.intellij | ✅ Clean (ubuntu, round29934563, 0.9.3303 debug, ansible-core 2.21.6). |
| gantsign.keyboard | ✅ Clean (rocky, round29934564, 0.9.3303 debug, ansible-core 2.21.6). |
| gantsign.postman | ✅ Clean (ubuntu, round29934537, 0.9.3303 debug, ansible-core 2.21.6). |
| geerlingguy.passenger | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934482, 0.9.3303 debug, ansible-core 2.21.6). |
| grzegorznowak.nvm_node | ✅ Clean (ubuntu, round29935922, 0.9.3344 debug, ansible-core 2.21.6). |
| guidugli.firewall | ✅ Clean (ubuntu, round29934571, 0.9.3303 debug, ansible-core 2.21.6). |
| hifis.unattended-upgrades | ✅ Clean (ubuntu, round29934545, 0.9.3303 debug, ansible-core 2.21.6). |
| hispanico.nginx_revproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934560, 0.9.3303 debug, ansible-core 2.21.6). |
| idealista.fluentd-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934559, 0.9.3303 debug, ansible-core 2.21.6). |
| imntreal.smallstep_ca | ✅ Clean (rocky, round29934534, 0.9.3303 debug, ansible-core 2.21.6). |
| influxdata.chrony | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934552, 0.9.3303 debug, ansible-core 2.21.6). |
| inmotionhosting.apache | ✅ Clean (rocky, round29934506, 0.9.3303 debug, ansible-core 2.21.6). |
| inmotionhosting.letsencrypt | ✅ Clean (ubuntu, round29934517, 0.9.3303 debug, ansible-core 2.21.6). |
| inmotionhosting.monit | ✅ Clean (ubuntu, round29934541, 0.9.3303 debug, ansible-core 2.21.6). |
| inmotionhosting.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935919, 0.9.3344 debug, ansible-core 2.21.6). |
| inmotionhosting.nginx_proxy | ✅ Clean (rocky, round29934508, 0.9.3303 debug, ansible-core 2.21.6). |
| inmotionhosting.php_fpm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934507, 0.9.3303 debug, ansible-core 2.21.6). |
| inmotionhosting.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934509, 0.9.3303 debug, ansible-core 2.21.6). |
| inmotionhosting.wordpress | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934515, 0.9.3303 debug, ansible-core 2.21.6). |
| inviqa.jumpcloud | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934494, 0.9.3303 debug, ansible-core 2.21.6). |
| istvano.microk8s | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934526, 0.9.3303 debug, ansible-core 2.21.6). |
| jiri_kremser.spark_operator | ❌ Divergent - issue #2112 (ubuntu, round29934570, 0.9.3303 debug, ansible-core 2.21.6). |
| joshkreud.base | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934572, 0.9.3303 debug, ansible-core 2.21.6). |
| jsecchiero.orchestrator | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934479, 0.9.3303 debug, ansible-core 2.21.6). |
| jumperfly.coredns | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937062, 0.9.3387 debug, ansible-core 2.21.6). |
| kevinquick.ansible_role_squid | ✅ Clean (rocky, round29934524, 0.9.3303 debug, ansible-core 2.21.6). |
| kostyrev.openswan | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934539, 0.9.3303 debug, ansible-core 2.21.6). |
| lrk.sonarqube | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934497, 0.9.3303 debug, ansible-core 2.21.6). |
| mdelapenya.go | ✅ Clean (rocky, round29934492, 0.9.3303 debug, ansible-core 2.21.6). |
| mkayontour.icingaweb2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934544, 0.9.3303 debug, ansible-core 2.21.6). |
| mrlesmithjr.ansible_dnsmasq | ✅ Clean (rocky, round29934486, 0.9.3303 debug, ansible-core 2.21.6). |
| mrlesmithjr.frr | ✅ Clean (ubuntu, round29960467, 0.9.3965 debug, ansible-core 2.21.6). |
| nbigot.ansible-fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934518, 0.9.3303 debug, ansible-core 2.21.6). |
| nephelaiio.git | ✅ Clean (rocky, round29934522, 0.9.3303 debug, ansible-core 2.21.6). |
| nickjj.acme_sh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934532, 0.9.3303 debug, ansible-core 2.21.6). |
| nvidia.enroot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935920, 0.9.3344 debug, ansible-core 2.21.6). |
| ocha.yarn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934533, 0.9.3303 debug, ansible-core 2.21.6). |
| ome.basedeps | ✅ Clean (ubuntu, round29934555, 0.9.3303 debug, ansible-core 2.21.6). |
| ome.deploy_archive | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934521, 0.9.3303 debug, ansible-core 2.21.6). |
| ome.haproxy | ✅ Clean (ubuntu, round29934483, 0.9.3303 debug, ansible-core 2.21.6). |
| pacifica.ansible_pacifica | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936556, 0.9.3370 debug, ansible-core 2.21.6). |
| paulfantom.restic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934558, 0.9.3303 debug, ansible-core 2.21.6). |
| r_pufky.pihole | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936300, 0.9.3358 debug, ansible-core 2.21.6). |
| robertdebock.container_docs | ✅ Clean (rocky, round29934548, 0.9.3303 debug, ansible-core 2.21.6). |
| robertdebock.git | ✅ Clean (rocky, round29934514, 0.9.3303 debug, ansible-core 2.21.6). |
| robertdebock.nextcloud | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934767, 0.9.3316 debug, ansible-core 2.21.6). |
| robertdebock.nginx | ✅ Clean (ubuntu, round29934535, 0.9.3303 debug, ansible-core 2.21.6). |
| robertdebock.npm | ✅ Clean (ubuntu, round29934527, 0.9.3303 debug, ansible-core 2.21.6). |
| robertdebock.squid | ✅ Clean (ubuntu, round29934547, 0.9.3303 debug, ansible-core 2.21.6). |
| robertdebock.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934562, 0.9.3303 debug, ansible-core 2.21.6). |
| rockandska.erlang | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934529, 0.9.3303 debug, ansible-core 2.21.6). |
| sagikazarmark.qbittorrent_nox | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934480, 0.9.3303 debug, ansible-core 2.21.6). |
| skoneka.anxs-postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934495, 0.9.3303 debug, ansible-core 2.21.6). |
| systemli.coturn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934470, 0.9.3303 debug, ansible-core 2.21.6). |
| tecris.ansible-maven | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934468, 0.9.3303 debug, ansible-core 2.21.6). |
| tenhishadow.pve_on_debian | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934519, 0.9.3303 debug, ansible-core 2.21.6). |
| thomas_maurice.ansible_role_gitea | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934493, 0.9.3303 debug, ansible-core 2.21.6). |
| torian.phantomjs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934498, 0.9.3303 debug, ansible-core 2.21.6). |
| troykinsella.concourse | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934516, 0.9.3303 debug, ansible-core 2.21.6). |
| uoi-io.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934484, 0.9.3303 debug, ansible-core 2.21.6). |
| wcm_io_devops.apache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934476, 0.9.3303 debug, ansible-core 2.21.6). |
| weareinteractive.apt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934520, 0.9.3303 debug, ansible-core 2.21.6). |
| weareinteractive.newrelic | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934485, 0.9.3303 debug, ansible-core 2.21.6). |
| webofmars.dummy | ✅ Clean (ubuntu, round29934501, 0.9.3303 debug, ansible-core 2.21.6). |
| zaxos.tomcat-ansible-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934475, 0.9.3303 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.ez | ✅ Clean (rocky, round29934828, 0.9.3316 debug, ansible-core 2.21.6). |
| Graylog2.graylog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934864, 0.9.3316 debug, ansible-core 2.21.6). |
| MindPointGroup.rhel7_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934824, 0.9.3316 debug, ansible-core 2.21.6). |
| Oefenweb.keepalived | ✅ Clean (ubuntu, round29934821, 0.9.3316 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel8_stig | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934816, 0.9.3316 debug, ansible-core 2.21.6). |
| STEAMULO.steamengine | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934852, 0.9.3316 debug, ansible-core 2.21.6). |
| ableton.pkg_mgr_path | ✅ Clean (ubuntu, round29934843, 0.9.3316 debug, ansible-core 2.21.6). |
| ableton.prometheus_node_exporter | ✅ Clean (ubuntu, round29936560, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.bazelisk | ✅ Clean (rocky, round29934790, 0.9.3316 debug, ansible-core 2.21.6). |
| andrewrothstein.gcc-toolbox | ✅ Clean (rocky, round29934844, 0.9.3316 debug, ansible-core 2.21.6). |
| andrewrothstein.go | ✅ Clean (rocky, round29934780, 0.9.3316 debug, ansible-core 2.21.6). |
| andrewrothstein.hashi | ✅ Clean (ubuntu, round29934855, 0.9.3316 debug, ansible-core 2.21.6). |
| andrewrothstein.jq | ✅ Clean (rocky, round29934838, 0.9.3316 debug, ansible-core 2.21.6). |
| andrewrothstein.openjdk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934802, 0.9.3316 debug, ansible-core 2.21.6). |
| andrewrothstein.packer | ✅ Clean (ubuntu, round29934803, 0.9.3316 debug, ansible-core 2.21.6). |
| ansible-lockdown.ubuntu24_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958471, 0.9.3937 debug, ansible-core 2.21.6). |
| azure.azure_preview_modules | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934850, 0.9.3316 debug, ansible-core 2.21.6). |
| brunobenchimol.certbot_dns | ✅ Clean (ubuntu, round29934775, 0.9.3316 debug, ansible-core 2.21.6). |
| buluma.elastic_repo | ✅ Clean (rocky, round29934804, 0.9.3316 debug, ansible-core 2.21.6). |
| buluma.logrotate | ✅ Clean (ubuntu, round29934831, 0.9.3316 debug, ansible-core 2.21.6). |
| buluma.nginx | ✅ Clean (ubuntu, round29934833, 0.9.3316 debug, ansible-core 2.21.6). |
| buluma.postgres | ✅ Clean (rocky, round29936559, 0.9.3370 debug, ansible-core 2.21.6). |
| buluma.sysctl | ✅ Clean (rocky, round29934784, 0.9.3316 debug, ansible-core 2.21.6). |
| buluma.timezone | ✅ Clean (rocky, round29934834, 0.9.3316 debug, ansible-core 2.21.6). |
| christiangda.awscli | ✅ Clean (rocky, round29934800, 0.9.3316 debug, ansible-core 2.21.6). |
| claranet.motd | ✅ Clean (ubuntu, round29934777, 0.9.3316 debug, ansible-core 2.21.6). |
| claranet.users | ✅ Clean (ubuntu, round29934781, 0.9.3316 debug, ansible-core 2.21.6). |
| darkwizard242.unzip | ✅ Clean (rocky, round29934820, 0.9.3316 debug, ansible-core 2.21.6). |
| devoinc.rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934842, 0.9.3316 debug, ansible-core 2.21.6). |
| devoinc.systemd_service | ✅ Clean (rocky, round29934866, 0.9.3316 debug, ansible-core 2.21.6). |
| devoinc.users | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934861, 0.9.3316 debug, ansible-core 2.21.6). |
| diodonfrost.amazon_cloudwatch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934808, 0.9.3316 debug, ansible-core 2.21.6). |
| diodonfrost.amazon_codedeploy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934860, 0.9.3316 debug, ansible-core 2.21.6). |
| dj-wasabi.zabbix-server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934837, 0.9.3316 debug, ansible-core 2.21.6). |
| ecgalaxy.bootstrap | ✅ Clean (rocky, round29934854, 0.9.3316 debug, ansible-core 2.21.6). |
| ecgalaxy.common_packages | ✅ Clean (rocky, round29934830, 0.9.3316 debug, ansible-core 2.21.6). |
| elan.simple_nginx_reverse_proxy | ✅ Clean (rocky, round29934788, 0.9.3316 debug, ansible-core 2.21.6). |
| entercloudsuite.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934822, 0.9.3316 debug, ansible-core 2.21.6). |
| entercloudsuite.kibana | ✅ Clean (ubuntu, round29934823, 0.9.3316 debug, ansible-core 2.21.6). |
| gabops.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934826, 0.9.3316 debug, ansible-core 2.21.6). |
| galaxyproject.galaxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934874, 0.9.3316 debug, ansible-core 2.21.6). |
| geerlingguy.adminer | ✅ Clean (ubuntu, round29934863, 0.9.3316 debug, ansible-core 2.21.6). |
| geerlingguy.php-memcached | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934801, 0.9.3316 debug, ansible-core 2.21.6). |
| idealista.java_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934858, 0.9.3316 debug, ansible-core 2.21.6). |
| jasonheecs.ubuntu-fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934827, 0.9.3316 debug, ansible-core 2.21.6). |
| jlund.golang | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934786, 0.9.3316 debug, ansible-core 2.21.6). |
| jonaspammer.core_dependencies | ✅ Clean (ubuntu, round29934809, 0.9.3316 debug, ansible-core 2.21.6). |
| l3d.acmetool | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934794, 0.9.3316 debug, ansible-core 2.21.6). |
| l3d.akku_warning | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936557, 0.9.3370 debug, ansible-core 2.21.6). |
| l3d.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934796, 0.9.3316 debug, ansible-core 2.21.6). |
| levonet.ci_github_pr_description | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934848, 0.9.3316 debug, ansible-core 2.21.6). |
| levonet.ci_jira_comment | ✅ Clean (ubuntu, round29934847, 0.9.3316 debug, ansible-core 2.21.6). |
| libre_ops.metabase | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934846, 0.9.3316 debug, ansible-core 2.21.6). |
| lmickh.sysctl | ✅ Clean (ubuntu, round29934849, 0.9.3316 debug, ansible-core 2.21.6). |
| manageiq.manageiq_vmdb | ✅ Clean (rocky, round29934814, 0.9.3316 debug, ansible-core 2.21.6). |
| manala.apt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934782, 0.9.3316 debug, ansible-core 2.21.6). |
| manala.bind | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934819, 0.9.3316 debug, ansible-core 2.21.6). |
| manala.influxdb | ✅ Clean (ubuntu, round29934793, 0.9.3316 debug, ansible-core 2.21.6). |
| manala.motd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934795, 0.9.3316 debug, ansible-core 2.21.6). |
| manala.ohmyzsh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934859, 0.9.3316 debug, ansible-core 2.21.6). |
| manala.php | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936558, 0.9.3370 debug, ansible-core 2.21.6). |
| martin-micimo.haproxy | ✅ Clean (ubuntu, round29934872, 0.9.3316 debug, ansible-core 2.21.6). |
| maxhoesel.ddclient | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934818, 0.9.3316 debug, ansible-core 2.21.6). |
| maxhoesel.postfix_nullclient | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934817, 0.9.3316 debug, ansible-core 2.21.6). |
| mikinhas.docker | ✅ Clean (ubuntu, round29955170, 0.9.3868 debug, ansible-core 2.21.6). |
| monolithprojects.user_management | ✅ Clean (ubuntu, round29934787, 0.9.3316 debug, ansible-core 2.21.6). |
| nephelaiio.plugins | ✅ Clean (ubuntu, round29934799, 0.9.3316 debug, ansible-core 2.21.6). |
| nertwork.ansible_openvpnas | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934857, 0.9.3316 debug, ansible-core 2.21.6). |
| nertwork.nextcloud_containerized | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934856, 0.9.3316 debug, ansible-core 2.21.6). |
| nicolai86.finalize-release | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934851, 0.9.3316 debug, ansible-core 2.21.6). |
| oasis_roles.system_repositories | ✅ Clean (ubuntu, round29934797, 0.9.3316 debug, ansible-core 2.21.6). |
| ome.ice | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935128, 0.9.3323 debug, ansible-core 2.21.6). |
| ome.java | ✅ Clean (ubuntu, round29934815, 0.9.3316 debug, ansible-core 2.21.6). |
| ome.nginx | ✅ Clean (ubuntu, round29934845, 0.9.3316 debug, ansible-core 2.21.6). |
| ome.omero_common | ✅ Clean (rocky, round29934770, 0.9.3316 debug, ansible-core 2.21.6). |
| ome_omero_web | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29934862, 0.9.3316 debug, ansible-core 2.21.6). |
| ome.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934839, 0.9.3316 debug, ansible-core 2.21.6). |
| ome.postgresql_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934841, 0.9.3316 debug, ansible-core 2.21.6). |
| ome.python3_virtualenv | ✅ Clean (rocky, round29934840, 0.9.3316 debug, ansible-core 2.21.6). |
| ome.selinux_utils | ✅ Clean (ubuntu, round29934805, 0.9.3316 debug, ansible-core 2.21.6). |
| ome.ssl_certificate | ✅ Clean (ubuntu, round29934865, 0.9.3316 debug, ansible-core 2.21.6). |
| patrickjahns.openvpn_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934772, 0.9.3316 debug, ansible-core 2.21.6). |
| pgolm.monit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934778, 0.9.3316 debug, ansible-core 2.21.6). |
| ricsanfre.minio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934783, 0.9.3316 debug, ansible-core 2.21.6). |
| robertdebock.auditd | ✅ Clean (ubuntu, round29934785, 0.9.3316 debug, ansible-core 2.21.6). |
| robertdebock.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934776, 0.9.3316 debug, ansible-core 2.21.6). |
| robertdebock.locale | ✅ Clean (rocky, round29934810, 0.9.3316 debug, ansible-core 2.21.6). |
| robertdebock.openssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934812, 0.9.3316 debug, ansible-core 2.21.6). |
| robertdebock.postgres | ✅ Clean (ubuntu, round29934835, 0.9.3316 debug, ansible-core 2.21.6). |
| robertdebock.scl | ✅ Clean (ubuntu, round29934779, 0.9.3316 debug, ansible-core 2.21.6). |
| robertdebock.zabbix_repository | ✅ Clean (ubuntu, round29934811, 0.9.3316 debug, ansible-core 2.21.6). |
| roots.mailpit | ✅ Clean (ubuntu, round29934789, 0.9.3316 debug, ansible-core 2.21.6). |
| rtshome.pgsql | ✅ Clean (rocky, round29934774, 0.9.3316 debug, ansible-core 2.21.6). |
| sdarwin_vnc | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29934829, 0.9.3316 debug, ansible-core 2.21.6). |
| systemli.apt_repositories | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934806, 0.9.3316 debug, ansible-core 2.21.6). |
| threatstack.threatstack-ansible | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934792, 0.9.3316 debug, ansible-core 2.21.6). |
| tigattack.mergerfs | ✅ Clean (ubuntu, round29934769, 0.9.3316 debug, ansible-core 2.21.6). |
| uspdev.vimspell | ✅ Clean (rocky, round29961103, 0.9.3975 debug, ansible-core 2.21.6). |
| weareinteractive.php5_newrelic | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934825, 0.9.3316 debug, ansible-core 2.21.6). |
| weehal.sssd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29934836, 0.9.3316 debug, ansible-core 2.21.6). |
| xe0nic.ansible_vprotect_node | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934773, 0.9.3316 debug, ansible-core 2.21.6). |
| xe0nic.ansible_vprotect_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29934771, 0.9.3316 debug, ansible-core 2.21.6). |
| 0x0i.systemd | ✅ Clean (rocky, round29935076, 0.9.3323 debug, ansible-core 2.21.6). |
| William-Yeh.oracle_java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935166, 0.9.3323 debug, ansible-core 2.21.6). |
| abims_sbr.singularity | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935147, 0.9.3323 debug, ansible-core 2.21.6). |
| ableton.amtool | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935149, 0.9.3323 debug, ansible-core 2.21.6). |
| ableton.jenkins_swarm_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935131, 0.9.3323 debug, ansible-core 2.21.6). |
| ahuffman.resolv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935115, 0.9.3323 debug, ansible-core 2.21.6). |
| ajsalminen.hosts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935080, 0.9.3323 debug, ansible-core 2.21.6). |
| alvistack.openjdk | ✅ Clean (rocky, round29935164, 0.9.3323 debug, ansible-core 2.21.6). |
| andrelohmann.keycloak | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935141, 0.9.3323 debug, ansible-core 2.21.6). |
| andrewrothstein.kubectl | ✅ Clean (ubuntu, round29935085, 0.9.3323 debug, ansible-core 2.21.6). |
| andrewrothstein.node | ✅ Clean (rocky, round29935136, 0.9.3323 debug, ansible-core 2.21.6). |
| andrewrothstein.unarchive-deps | ✅ Clean (ubuntu, round29935109, 0.9.3323 debug, ansible-core 2.21.6). |
| andrewrothstein.vault | ✅ Clean (ubuntu, round29935151, 0.9.3323 debug, ansible-core 2.21.6). |
| ansible-lockdown.rhel8_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935156, 0.9.3323 debug, ansible-core 2.21.6). |
| ansible-lockdown.rhel9_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935130, 0.9.3323 debug, ansible-core 2.21.6). |
| ansiblebit.oracle-java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935103, 0.9.3323 debug, ansible-core 2.21.6). |
| ansistrano.rollback | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935108, 0.9.3323 debug, ansible-core 2.21.6). |
| arillso.logrotate | ✅ Clean (rocky, round29935120, 0.9.3323 debug, ansible-core 2.21.6). |
| azavea.java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935158, 0.9.3323 debug, ansible-core 2.21.6). |
| bdellegrazie.postgres_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935138, 0.9.3323 debug, ansible-core 2.21.6). |
| benthomasson.hello_role | ✅ Clean (ubuntu, round29935161, 0.9.3323 debug, ansible-core 2.21.6). |
| buluma.bootstrap | ✅ Clean (rocky, round29935086, 0.9.3323 debug, ansible-core 2.21.6). |
| buluma.buildtools | ✅ Clean (ubuntu, round29935119, 0.9.3323 debug, ansible-core 2.21.6). |
| buluma.core_dependencies | ✅ Clean (rocky, round29935114, 0.9.3323 debug, ansible-core 2.21.6). |
| buluma.epel | ✅ Clean (rocky, round29935106, 0.9.3323 debug, ansible-core 2.21.6). |
| buluma.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935170, 0.9.3323 debug, ansible-core 2.21.6). |
| christiangda.epel_repo | ✅ Clean (ubuntu, round29935139, 0.9.3323 debug, ansible-core 2.21.6). |
| cloudalchemy.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935105, 0.9.3323 debug, ansible-core 2.21.6). |
| cloudalchemy.node_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964485, 0.9.4016 debug, ansible-core 2.21.6). |
| clouddrove.ansible_role_docker_elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935177, 0.9.3323 debug, ansible-core 2.21.6). |
| criecm.common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935134, 0.9.3323 debug, ansible-core 2.21.6). |
| datadog.datadog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935073, 0.9.3323 debug, ansible-core 2.21.6). |
| deekayen.repo_ius | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935145, 0.9.3323 debug, ansible-core 2.21.6). |
| dev-sec.os-hardening | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938634, 0.9.3430 debug, ansible-core 2.21.6). |
| dev-sec.ssh-hardening | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935094, 0.9.3323 debug, ansible-core 2.21.6). |
| devoinc.openjdk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935163, 0.9.3323 debug, ansible-core 2.21.6). |
| dj-wasabi.zabbix-web | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935142, 0.9.3323 debug, ansible-core 2.21.6). |
| elliotweiser.osx-command-line-tools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935111, 0.9.3323 debug, ansible-core 2.21.6). |
| fastparrot.yourls | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935150, 0.9.3323 debug, ansible-core 2.21.6). |
| gantsign.helm | ✅ Clean (rocky, round29935152, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.ansible | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935122, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.composer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935077, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.docker | ✅ Clean (ubuntu, round29935071, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.drush | ✅ Clean (ubuntu, round29935083, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.filebeat | ✅ Clean (rocky, round29935104, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.java | ✅ Clean (rocky, round29935072, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935099, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.memcached | ✅ Clean (ubuntu, round29935081, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961104, 0.9.3975 debug, ansible-core 2.21.6). |
| geerlingguy.nfs | ✅ Clean (rocky, round29935078, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.nodejs | ✅ Clean (ubuntu, round29935095, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.ntp | ✅ Clean (rocky, round29935084, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.php | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935075, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.php-versions | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960800, 0.9.3971 debug, ansible-core 2.21.6). |
| geerlingguy.php-xdebug | ✅ Clean (rocky, round29935082, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.pip | ✅ Clean (rocky, round29935074, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.postgresql | ✅ Clean (ubuntu, round29935093, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.repo-epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935089, 0.9.3323 debug, ansible-core 2.21.6). |
| geerlingguy.repo-remi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935121, 0.9.3323 debug, ansible-core 2.21.6). |
| ichundu.squid | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935135, 0.9.3323 debug, ansible-core 2.21.6). |
| idealista.prometheus_apache_exporter_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935160, 0.9.3323 debug, ansible-core 2.21.6). |
| igor_nikiforov.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935097, 0.9.3323 debug, ansible-core 2.21.6). |
| igor_nikiforov.etcd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935112, 0.9.3323 debug, ansible-core 2.21.6). |
| indigo-dc.nfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935144, 0.9.3323 debug, ansible-core 2.21.6). |
| influxdata.chronograf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935153, 0.9.3323 debug, ansible-core 2.21.6). |
| infothrill.lynis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935168, 0.9.3323 debug, ansible-core 2.21.6). |
| jdauphant.ssl-certs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935101, 0.9.3323 debug, ansible-core 2.21.6). |
| jnv.debian-backports | ✅ Clean (ubuntu, round29935155, 0.9.3323 debug, ansible-core 2.21.6). |
| jnv.unattended-upgrades | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935102, 0.9.3323 debug, ansible-core 2.21.6). |
| l3d.acmetool_fix | ✅ Clean (ubuntu, round29935165, 0.9.3323 debug, ansible-core 2.21.6). |
| lionslair.acme_sh | ❌ Divergent - issue #2136 (ubuntu, round29935176, 0.9.3323 debug, ansible-core 2.21.6). |
| mbaran0v.ansible_role_prometheus_nginxlog_exporter | ✅ Clean (rocky, round29935090, 0.9.3323 debug, ansible-core 2.21.6). |
| mongrelion.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935148, 0.9.3323 debug, ansible-core 2.21.6). |
| mrlesmithjr.kvm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935118, 0.9.3323 debug, ansible-core 2.21.6). |
| nertwork.librenms_containerized | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935132, 0.9.3323 debug, ansible-core 2.21.6). |
| newrelic.newrelic-infra | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935110, 0.9.3323 debug, ansible-core 2.21.6). |
| nginxinc.nginx | ✅ Clean (ubuntu, round29935091, 0.9.3323 debug, ansible-core 2.21.6). |
| nickhammond.logrotate | ✅ Clean (rocky, round29935100, 0.9.3323 debug, ansible-core 2.21.6). |
| nickjj.fail2ban | ✅ Clean (ubuntu, round29935133, 0.9.3323 debug, ansible-core 2.21.6). |
| ome.omero_user | ✅ Clean (rocky, round29935154, 0.9.3323 debug, ansible-core 2.21.6). |
| pescobar.apache_tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935159, 0.9.3323 debug, ansible-core 2.21.6). |
| pescobar.selinux_disable | ✅ Clean (rocky, round29935140, 0.9.3323 debug, ansible-core 2.21.6). |
| pescobar.upgrade_all_packages | ✅ Clean (rocky, round29936725, 0.9.3377 debug, ansible-core 2.21.6). |
| riemers.gitlab-runner | ✅ Clean (ubuntu, round29935113, 0.9.3323 debug, ansible-core 2.21.6). |
| robertdebock.bootstrap | ✅ Clean (rocky, round29935092, 0.9.3323 debug, ansible-core 2.21.6). |
| robertdebock.dnsmasq | ✅ Clean (rocky, round29935162, 0.9.3323 debug, ansible-core 2.21.6). |
| robertdebock.epel | ✅ Clean (ubuntu, round29935117, 0.9.3323 debug, ansible-core 2.21.6). |
| sansible.users_and_groups | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935146, 0.9.3323 debug, ansible-core 2.21.6). |
| sbaerlocher_qemu-guest-agent | ❌ TF_APPLY_FAILED (ubuntu, round29936724, 0.9.3377 debug, ansible-core 2.21.6). |
| sbaerlocher.traefik | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935137, 0.9.3323 debug, ansible-core 2.21.6). |
| singleplatform-eng.users | ✅ Clean (ubuntu, round29935079, 0.9.3323 debug, ansible-core 2.21.6). |
| sscheib.openwrt_bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935143, 0.9.3323 debug, ansible-core 2.21.6). |
| torian.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935157, 0.9.3323 debug, ansible-core 2.21.6). |
| tosin2013.quarkus_cafe_demo_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935178, 0.9.3323 debug, ansible-core 2.21.6). |
| wezhai.minio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935087, 0.9.3323 debug, ansible-core 2.21.6). |
| yatesr.timezone | ✅ Clean (ubuntu, round29935107, 0.9.3323 debug, ansible-core 2.21.6). |
| ypsman.ipv6_disable | ✅ Clean (ubuntu, round29935167, 0.9.3323 debug, ansible-core 2.21.6). |
| ANXS.apt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935275, 0.9.3326 debug, ansible-core 2.21.6). |
| ANXS.build-essential | ✅ Clean (rocky, round29935299, 0.9.3326 debug, ansible-core 2.21.6). |
| CSCfi.apache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935301, 0.9.3326 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-vlan | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935293, 0.9.3326 debug, ansible-core 2.21.6). |
| GROG.fqdn | ✅ Clean (rocky, round29936962, 0.9.3387 debug, ansible-core 2.21.6). |
| GROG.group | ✅ Clean (rocky, round29935269, 0.9.3326 debug, ansible-core 2.21.6). |
| MindPointGroup.debian11_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935255, 0.9.3326 debug, ansible-core 2.21.6). |
| MindPointGroup.kubernetes_stig | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935256, 0.9.3326 debug, ansible-core 2.21.6). |
| Oefenweb.ssh_keys | ✅ Clean (ubuntu, round29935298, 0.9.3326 debug, ansible-core 2.21.6). |
| Oefenweb.wordpress | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935260, 0.9.3326 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel8_pci_dss | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935328, 0.9.3326 debug, ansible-core 2.21.6). |
| Topface.chronos_task | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935266, 0.9.3326 debug, ansible-core 2.21.6). |
| ableton.ccache | ✅ Clean (ubuntu, round29935284, 0.9.3326 debug, ansible-core 2.21.6). |
| ableton.jenkins_jcasc | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935282, 0.9.3326 debug, ansible-core 2.21.6). |
| ableton.nix | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935648, 0.9.3339 debug, ansible-core 2.21.6). |
| ahuffman.sudoers | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935304, 0.9.3326 debug, ansible-core 2.21.6). |
| amarao.flyway | ✅ Clean (rocky, round29935291, 0.9.3326 debug, ansible-core 2.21.6). |
| amtega.select_hostvars | ✅ Clean (rocky, round29935267, 0.9.3326 debug, ansible-core 2.21.6). |
| andrewrothstein.docker-compose | ✅ Clean (rocky, round29936960, 0.9.3387 debug, ansible-core 2.21.6). |
| andrewrothstein.restic | ✅ Clean (ubuntu, round29935306, 0.9.3326 debug, ansible-core 2.21.6). |
| andrewrothstein.starship | ✅ Clean (ubuntu, round29935278, 0.9.3326 debug, ansible-core 2.21.6). |
| andrewrothstein.tls | ✅ Clean (rocky, round29935333, 0.9.3326 debug, ansible-core 2.21.6). |
| ansible-network.cisco_nxos | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935309, 0.9.3326 debug, ansible-core 2.21.6). |
| arknoll.selenium | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936961, 0.9.3387 debug, ansible-core 2.21.6). |
| bertvv.hosts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935650, 0.9.3339 debug, ansible-core 2.21.6). |
| bimdata.ferm | ✅ Clean (ubuntu, round29935262, 0.9.3326 debug, ansible-core 2.21.6). |
| buluma.php_fpm | ✅ Clean (ubuntu, round29935330, 0.9.3326 debug, ansible-core 2.21.6). |
| buluma.php_versions | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935283, 0.9.3326 debug, ansible-core 2.21.6). |
| buluma.ruby | ✅ Clean (rocky, round29935331, 0.9.3326 debug, ansible-core 2.21.6). |
| cbrunnkvist.ansistrano-symfony-deploy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935334, 0.9.3326 debug, ansible-core 2.21.6). |
| cjw296.createtag | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935310, 0.9.3326 debug, ansible-core 2.21.6). |
| cloudalchemy.bind_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963732, 0.9.4001 debug, ansible-core 2.21.6). |
| ctorgalson.files | ✅ Clean (rocky, round29935327, 0.9.3326 debug, ansible-core 2.21.6). |
| darkwizard242.googlechrome | ✅ Clean (rocky, round29935339, 0.9.3326 debug, ansible-core 2.21.6). |
| deep-security.deep-security-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935285, 0.9.3326 debug, ansible-core 2.21.6). |
| dev-sec.nginx-hardening | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935274, 0.9.3326 debug, ansible-core 2.21.6). |
| diodonfrost.git_lfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935261, 0.9.3326 debug, ansible-core 2.21.6). |
| diodonfrost.terragrunt | ✅ Clean (rocky, round29935335, 0.9.3326 debug, ansible-core 2.21.6). |
| dokku_bot.ansible_dokku | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935295, 0.9.3326 debug, ansible-core 2.21.6). |
| ericsysmin.kubectl | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935320, 0.9.3326 debug, ansible-core 2.21.6). |
| ezamriy.acpid | ✅ Clean (ubuntu, round29935288, 0.9.3326 debug, ansible-core 2.21.6). |
| ezamriy.cloudlinux_extras | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935296, 0.9.3326 debug, ansible-core 2.21.6). |
| f5devcentral.f5ansible | ✅ Clean (ubuntu, round29935316, 0.9.3326 debug, ansible-core 2.21.6). |
| fedelemantuano.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935313, 0.9.3326 debug, ansible-core 2.21.6). |
| gabops.cron | ✅ Clean (ubuntu, round29935286, 0.9.3326 debug, ansible-core 2.21.6). |
| gabops.packages_os | ✅ Clean (rocky, round29935257, 0.9.3326 debug, ansible-core 2.21.6). |
| gantsign.minikube | ✅ Clean (rocky, round29935265, 0.9.3326 debug, ansible-core 2.21.6). |
| geerlingguy.php-redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935276, 0.9.3326 debug, ansible-core 2.21.6). |
| geerlingguy.php-tideways | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935300, 0.9.3326 debug, ansible-core 2.21.6). |
| gucharbon.setup_loki | ❌ Divergent - issue #2172 (rocky, round29936027, 0.9.3344 debug, ansible-core 2.21.6). |
| hifis.netplan | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935318, 0.9.3326 debug, ansible-core 2.21.6). |
| hifis.ssh_keys | ✅ Clean (rocky, round29935251, 0.9.3326 debug, ansible-core 2.21.6). |
| idealista.prometheus_jmx_exporter-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935280, 0.9.3326 debug, ansible-core 2.21.6). |
| idealista.zookeeper_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935292, 0.9.3326 debug, ansible-core 2.21.6). |
| idiv-biodiversity.ssl_certificates | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935321, 0.9.3326 debug, ansible-core 2.21.6). |
| jdauphant.unbound | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935649, 0.9.3339 debug, ansible-core 2.21.6). |
| jgeusebroek.sysstat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935332, 0.9.3326 debug, ansible-core 2.21.6). |
| johnpion.bind | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935268, 0.9.3326 debug, ansible-core 2.21.6). |
| justereseau.nfs_mount | ✅ Clean (ubuntu, round29935264, 0.9.3326 debug, ansible-core 2.21.6). |
| lenovo.lxca-config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935342, 0.9.3326 debug, ansible-core 2.21.6). |
| lenovo.lxca-inventory | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935341, 0.9.3326 debug, ansible-core 2.21.6). |
| mlangry.zsh | ❌ Divergent (ubuntu, round29947417, 0.9.3588 debug, ansible-core 2.21.6). |
| monolithprojects_hashicorp_tools | ❌ TF_APPLY_FAILED (ubuntu, round29935252, 0.9.3326 debug, ansible-core 2.21.6). |
| monolithprojects.hassio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935258, 0.9.3326 debug, ansible-core 2.21.6). |
| monolithprojects.homeassistant_compliance | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935259, 0.9.3326 debug, ansible-core 2.21.6). |
| monolithprojects.system_update | ✅ Clean (rocky, round29935253, 0.9.3326 debug, ansible-core 2.21.6). |
| mrlesmithjr.netdata | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935279, 0.9.3326 debug, ansible-core 2.21.6). |
| nephelaiio.elastic_repo | ✅ Clean (rocky, round29935277, 0.9.3326 debug, ansible-core 2.21.6). |
| nephelaiio.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935337, 0.9.3326 debug, ansible-core 2.21.6). |
| ome.cli_utils | ✅ Clean (rocky, round29935319, 0.9.3326 debug, ansible-core 2.21.6). |
| ome.docker | ✅ Clean (rocky, round29935305, 0.9.3326 debug, ansible-core 2.21.6). |
| ome.iptables_raw | ✅ Clean (rocky, round29935273, 0.9.3326 debug, ansible-core 2.21.6). |
| ome.lvm_partition | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935314, 0.9.3326 debug, ansible-core 2.21.6). |
| ome.omero_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936959, 0.9.3387 debug, ansible-core 2.21.6). |
| ome.redis | ✅ Clean (rocky, round29935323, 0.9.3326 debug, ansible-core 2.21.6). |
| robertdebock.ca | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935317, 0.9.3326 debug, ansible-core 2.21.6). |
| robertdebock.obsproject | ✅ Clean (ubuntu, round29935270, 0.9.3326 debug, ansible-core 2.21.6). |
| robertdebock.powertools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936964, 0.9.3387 debug, ansible-core 2.21.6). |
| robertdebock.redis | ✅ Clean (rocky, round29935289, 0.9.3326 debug, ansible-core 2.21.6). |
| robertdebock.terraform | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935343, 0.9.3326 debug, ansible-core 2.21.6). |
| rolehippie.fluentbit | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935352, 0.9.3326 debug, ansible-core 2.21.6). |
| rossmcdonald.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935297, 0.9.3326 debug, ansible-core 2.21.6). |
| sansible.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935336, 0.9.3326 debug, ansible-core 2.21.6). |
| stackhpc.dell-powerconnect-switch | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935324, 0.9.3326 debug, ansible-core 2.21.6). |
| stackhpc.mellanox-switch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935325, 0.9.3326 debug, ansible-core 2.21.6). |
| stackhpc.vxlan | ✅ Clean (ubuntu, round29935340, 0.9.3326 debug, ansible-core 2.21.6). |
| systemli.jitsi_meet | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936965, 0.9.3387 debug, ansible-core 2.21.6). |
| systemli.needrestart | ✅ Clean (ubuntu, round29935294, 0.9.3326 debug, ansible-core 2.21.6). |
| tecnativa.hetzner_rescue_installimage | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936963, 0.9.3387 debug, ansible-core 2.21.6). |
| viasite-ansible.zsh | ✅ Clean (ubuntu, round29935254, 0.9.3326 debug, ansible-core 2.21.6). |
| wcm_io_devops.aem_dispatcher | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935651, 0.9.3339 debug, ansible-core 2.21.6). |
| wcm_io_devops.aem_dispatcher_flush | ✅ Clean (rocky, round29935315, 0.9.3326 debug, ansible-core 2.21.6). |
| wcm_io_devops.aem_security | ✅ Clean (rocky, round29935311, 0.9.3326 debug, ansible-core 2.21.6). |
| wcm_io_devops.aem_service | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935303, 0.9.3326 debug, ansible-core 2.21.6). |
| wcm_io_devops.conga_maven | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935307, 0.9.3326 debug, ansible-core 2.21.6). |
| wtanaka.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935312, 0.9.3326 debug, ansible-core 2.21.6). |
| 3-shake_ansible-role-suricata | ❌ Galaxy install failed (ubuntu, round29939425, 0.9.3448 debug, ansible-core 2.21.6). |
| CTL-Fed-Security.freeipa-client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935655, 0.9.3339 debug, ansible-core 2.21.6). |
| ItinerisLtd.trellis_flush_rewrite_rules_during_deploy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935679, 0.9.3339 debug, ansible-core 2.21.6). |
| ItinerisLtd.trellis_purge_kinsta_cache_during_deploy | ✅ Clean (ubuntu, round29935704, 0.9.3339 debug, ansible-core 2.21.6). |
| ItinerisLtd.trellis_purge_wp_rocket_cache_during_deploy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935708, 0.9.3339 debug, ansible-core 2.21.6). |
| MartinVerges.network_interface | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935687, 0.9.3339 debug, ansible-core 2.21.6). |
| MindPointGroup.rhel8_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935711, 0.9.3339 debug, ansible-core 2.21.6). |
| Oefenweb.ufw | ✅ Clean (ubuntu, round29935690, 0.9.3339 debug, ansible-core 2.21.6). |
| alvistack.confluence | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935705, 0.9.3339 debug, ansible-core 2.21.6). |
| andrewrothstein.gitlab_runner | ✅ Clean (rocky, round29935697, 0.9.3339 debug, ansible-core 2.21.6). |
| andrewrothstein.java-oracle | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937285, 0.9.3398 debug, ansible-core 2.21.6). |
| andrewrothstein.pkg-upgrade | ✅ Clean (rocky, round29937286, 0.9.3398 debug, ansible-core 2.21.6). |
| andrewrothstein.velero | ✅ Clean (ubuntu, round29935696, 0.9.3339 debug, ansible-core 2.21.6). |
| ansible-lockdown.ubuntu22_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935677, 0.9.3339 debug, ansible-core 2.21.6). |
| azavea.pip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935729, 0.9.3339 debug, ansible-core 2.21.6). |
| badpacketsllc.aws_cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935694, 0.9.3339 debug, ansible-core 2.21.6). |
| buluma.docker_ce | ✅ Clean (ubuntu, round29935730, 0.9.3339 debug, ansible-core 2.21.6). |
| buluma.redis | ✅ Clean (rocky, round29935713, 0.9.3339 debug, ansible-core 2.21.6). |
| buluma.remi | ✅ Clean (ubuntu, round29935702, 0.9.3339 debug, ansible-core 2.21.6). |
| buluma.users | ✅ Clean (ubuntu, round29935734, 0.9.3339 debug, ansible-core 2.21.6). |
| buluma.zabbix_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935685, 0.9.3339 debug, ansible-core 2.21.6). |
| centinel.dnf_automatic | ✅ Clean (ubuntu, round29935674, 0.9.3339 debug, ansible-core 2.21.6). |
| claranet.apt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937287, 0.9.3398 debug, ansible-core 2.21.6). |
| deekayen.mde | ✅ Clean (ubuntu, round29935654, 0.9.3339 debug, ansible-core 2.21.6). |
| devoinc.secret | ✅ Clean (rocky, round29935733, 0.9.3339 debug, ansible-core 2.21.6). |
| dynatrace.OneAgent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935721, 0.9.3339 debug, ansible-core 2.21.6). |
| ecgalaxy.aws_cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935716, 0.9.3339 debug, ansible-core 2.21.6). |
| filviu.activemq | ✅ Clean (rocky, round29935657, 0.9.3339 debug, ansible-core 2.21.6). |
| filviu.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935658, 0.9.3339 debug, ansible-core 2.21.6). |
| filviu.graylogsidecar | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935660, 0.9.3339 debug, ansible-core 2.21.6). |
| filviu.hetzner_installimage | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935665, 0.9.3339 debug, ansible-core 2.21.6). |
| filviu.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935661, 0.9.3339 debug, ansible-core 2.21.6). |
| filviu.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935663, 0.9.3339 debug, ansible-core 2.21.6). |
| filviu.temurin | ✅ Clean (ubuntu, round29935668, 0.9.3339 debug, ansible-core 2.21.6). |
| filviu.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935664, 0.9.3339 debug, ansible-core 2.21.6). |
| fubarhouse.golang | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935653, 0.9.3339 debug, ansible-core 2.21.6). |
| galaxyproject.miniconda | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935718, 0.9.3339 debug, ansible-core 2.21.6). |
| gantsign.bat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935719, 0.9.3339 debug, ansible-core 2.21.6). |
| githubixx.cilium_cli | ✅ Clean (rocky, round29935731, 0.9.3339 debug, ansible-core 2.21.6). |
| githubixx.containerd | ✅ Clean (rocky, round29935695, 0.9.3339 debug, ansible-core 2.21.6). |
| githubixx.runc | ✅ Clean (ubuntu, round29935722, 0.9.3339 debug, ansible-core 2.21.6). |
| konstruktoid_hardening | ❌ TF_APPLY_FAILED (ubuntu, round29939692, 0.9.3448 debug, ansible-core 2.21.6). |
| kostiantyn-nemchenko.mongodb_exporter | ✅ Clean (rocky, round29935689, 0.9.3339 debug, ansible-core 2.21.6). |
| l3d.no_sleep | ✅ Clean (rocky, round29935723, 0.9.3339 debug, ansible-core 2.21.6). |
| l3d.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937284, 0.9.3398 debug, ansible-core 2.21.6). |
| lean_delivery.gitlab_runner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935701, 0.9.3339 debug, ansible-core 2.21.6). |
| lean_delivery.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935670, 0.9.3339 debug, ansible-core 2.21.6). |
| louim.bedrock-site-protect | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935725, 0.9.3339 debug, ansible-core 2.21.6). |
| m4rcu5nl.zerotier-one | ✅ Clean (rocky, round29935717, 0.9.3339 debug, ansible-core 2.21.6). |
| manala.apparmor | ✅ Clean (ubuntu, round29935682, 0.9.3339 debug, ansible-core 2.21.6). |
| mhutter.docker-systemd-service | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935692, 0.9.3339 debug, ansible-core 2.21.6). |
| nickjj.swapfile | ✅ Clean (rocky, round29935703, 0.9.3339 debug, ansible-core 2.21.6). |
| ntd.nut | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935681, 0.9.3339 debug, ansible-core 2.21.6). |
| ome.network | ✅ Clean (ubuntu, round29935672, 0.9.3339 debug, ansible-core 2.21.6). |
| ome.nginx_proxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935666, 0.9.3339 debug, ansible-core 2.21.6). |
| ome.omero_prometheus_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935673, 0.9.3339 debug, ansible-core 2.21.6). |
| ome.omero_web_django_prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935667, 0.9.3339 debug, ansible-core 2.21.6). |
| ome_prometheus | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29935691, 0.9.3339 debug, ansible-core 2.21.6). |
| ome.prometheus_jmx | ✅ Clean (ubuntu, round29935678, 0.9.3339 debug, ansible-core 2.21.6). |
| ome.prometheus_node | ✅ Clean (ubuntu, round29963731, 0.9.4001 debug, ansible-core 2.21.6). |
| ome.sudoers | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935680, 0.9.3339 debug, ansible-core 2.21.6). |
| ome.upgrade_distpackages | ✅ Clean (rocky, round29935683, 0.9.3339 debug, ansible-core 2.21.6). |
| ome.versioncontrol_utils | ✅ Clean (rocky, round29935669, 0.9.3339 debug, ansible-core 2.21.6). |
| ontic.awscli | ✅ Clean (rocky, round29947418, 0.9.3588 debug, ansible-core 2.21.6). |
| osc.open_ondemand | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935652, 0.9.3339 debug, ansible-core 2.21.6). |
| ovirt.image-template | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935707, 0.9.3339 debug, ansible-core 2.21.6). |
| revenni.base | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935745, 0.9.3339 debug, ansible-core 2.21.6). |
| rhevm-qe-automation.ansible-role-seal | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935726, 0.9.3339 debug, ansible-core 2.21.6). |
| robertdebock.at | ✅ Clean (ubuntu, round29935686, 0.9.3339 debug, ansible-core 2.21.6). |
| robertdebock.common | ✅ Clean (ubuntu, round29935736, 0.9.3339 debug, ansible-core 2.21.6). |
| robertdebock.haproxy | ✅ Clean (ubuntu, round29935700, 0.9.3339 debug, ansible-core 2.21.6). |
| robertdebock.openvpn | ✅ Clean (ubuntu, round29935728, 0.9.3339 debug, ansible-core 2.21.6). |
| robertdebock.remi | ✅ Clean (rocky, round29935693, 0.9.3339 debug, ansible-core 2.21.6). |
| robertdebock.software | ✅ Clean (ubuntu, round29935676, 0.9.3339 debug, ansible-core 2.21.6). |
| roles-ansible.base | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935720, 0.9.3339 debug, ansible-core 2.21.6). |
| sansible.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935724, 0.9.3339 debug, ansible-core 2.21.6). |
| smlloyd.authselect | ✅ Clean (rocky, round29935659, 0.9.3339 debug, ansible-core 2.21.6). |
| stackhpc.os-networks | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935688, 0.9.3339 debug, ansible-core 2.21.6). |
| stephdewit.nvm | ✅ Clean (ubuntu, round29935684, 0.9.3339 debug, ansible-core 2.21.6). |
| stonesoupkitchen.apparmor | ✅ Clean (ubuntu, round29935714, 0.9.3339 debug, ansible-core 2.21.6). |
| stylers_ansible-gitlab-runner | ❌ TF_APPLY_FAILED (ubuntu, round29935746, 0.9.3339 debug, ansible-core 2.21.6). |
| thefinn93.letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935712, 0.9.3339 debug, ansible-core 2.21.6). |
| wcm_io_devops.aem_cms | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935735, 0.9.3339 debug, ansible-core 2.21.6). |
| wcm_io_devops.conga_ansible_controlhost | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935710, 0.9.3339 debug, ansible-core 2.21.6). |
| wcm_io_devops.conga_host_facts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935715, 0.9.3339 debug, ansible-core 2.21.6). |
| weareinteractive.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935709, 0.9.3339 debug, ansible-core 2.21.6). |
| weareinteractive.vim | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935675, 0.9.3339 debug, ansible-core 2.21.6). |
| wftech.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935727, 0.9.3339 debug, ansible-core 2.21.6). |
| wftech.pdns_recursor | ✅ Clean (ubuntu, round29935732, 0.9.3339 debug, ansible-core 2.21.6). |
| Ansible-Security-Compliance.rhel7-role-hipaa | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935987, 0.9.3344 debug, ansible-core 2.21.6). |
| Bessonov.docker-swarm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936011, 0.9.3344 debug, ansible-core 2.21.6). |
| Frzk.chrony | ✅ Clean (ubuntu, round29935936, 0.9.3344 debug, ansible-core 2.21.6). |
| MindPointGroup.ubuntu20_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935980, 0.9.3344 debug, ansible-core 2.21.6). |
| MindPointGroup.ubuntu22_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935999, 0.9.3344 debug, ansible-core 2.21.6). |
| Oefenweb.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935994, 0.9.3344 debug, ansible-core 2.21.6). |
| Oefenweb.yarn | ✅ Clean (ubuntu, round29935998, 0.9.3344 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel7_stig | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937461, 0.9.3404 debug, ansible-core 2.21.6). |
| RedHatOfficial_rhel9_cis | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29940579, 0.9.3480 debug, ansible-core 2.21.6). |
| Stouts.sudo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935938, 0.9.3344 debug, ansible-core 2.21.6). |
| VerosK.acme_sh | ✅ Clean (ubuntu, round29935976, 0.9.3344 debug, ansible-core 2.21.6). |
| alannix_lw.lacework_agent_ansible_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935990, 0.9.3344 debug, ansible-core 2.21.6). |
| andrewrothstein.argocd | ✅ Clean (rocky, round29936017, 0.9.3344 debug, ansible-core 2.21.6). |
| andrewrothstein.consul | ✅ Clean (ubuntu, round29935966, 0.9.3344 debug, ansible-core 2.21.6). |
| andrewrothstein.java-oracle-jre | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936002, 0.9.3344 debug, ansible-core 2.21.6). |
| andrewrothstein.k9s | ✅ Clean (ubuntu, round29936012, 0.9.3344 debug, ansible-core 2.21.6). |
| andrewrothstein.rke | ✅ Clean (ubuntu, round29935992, 0.9.3344 debug, ansible-core 2.21.6). |
| andrewrothstein.vault-app | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935934, 0.9.3344 debug, ansible-core 2.21.6). |
| ansible_security.ids_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935986, 0.9.3344 debug, ansible-core 2.21.6). |
| appsilon.mount_efs | ✅ Clean (ubuntu, round29935964, 0.9.3344 debug, ansible-core 2.21.6). |
| appsilon.r_language | ✅ Clean (ubuntu, round29935968, 0.9.3344 debug, ansible-core 2.21.6). |
| appsilon.rstudio_pro_drivers | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935971, 0.9.3344 debug, ansible-core 2.21.6). |
| asagage.orion-node-manage | ✅ Clean (rocky, round29935973, 0.9.3344 debug, ansible-core 2.21.6). |
| bodsch.fail2ban | ✅ Clean (rocky, round29935953, 0.9.3344 debug, ansible-core 2.21.6). |
| boutetnico.fail2ban | ✅ Clean (ubuntu, round29935948, 0.9.3344 debug, ansible-core 2.21.6). |
| bpbradley.komodo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935950, 0.9.3344 debug, ansible-core 2.21.6). |
| buluma.hostname | ✅ Clean (rocky, round29935937, 0.9.3344 debug, ansible-core 2.21.6). |
| buluma.rpmfusion | ✅ Clean (ubuntu, round29935970, 0.9.3344 debug, ansible-core 2.21.6). |
| buluma.rsyslog | ✅ Clean (ubuntu, round29935926, 0.9.3344 debug, ansible-core 2.21.6). |
| buluma.scl | ✅ Clean (rocky, round29936015, 0.9.3344 debug, ansible-core 2.21.6). |
| c2platform.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935988, 0.9.3344 debug, ansible-core 2.21.6). |
| cchurch.virtualenv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935956, 0.9.3344 debug, ansible-core 2.21.6). |
| claranet.sudo | ✅ Clean (rocky, round29935931, 0.9.3344 debug, ansible-core 2.21.6). |
| cloudalchemy.coredns | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935932, 0.9.3344 debug, ansible-core 2.21.6). |
| cmprescott.chrome | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935969, 0.9.3344 debug, ansible-core 2.21.6). |
| coopdevs.backups_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935979, 0.9.3344 debug, ansible-core 2.21.6). |
| coopdevs.sys-admins-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935965, 0.9.3344 debug, ansible-core 2.21.6). |
| ctorgalson.macos_hostname | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936001, 0.9.3344 debug, ansible-core 2.21.6). |
| dev-sec.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935983, 0.9.3344 debug, ansible-core 2.21.6). |
| do1jlr.base | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935947, 0.9.3344 debug, ansible-core 2.21.6). |
| eRadical.php_fpm_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964692, 0.9.4021 debug, ansible-core 2.21.6). |
| galaxyproject.nginx | ✅ Clean (rocky, round29935933, 0.9.3344 debug, ansible-core 2.21.6). |
| geerlingguy.blackfire | ✅ Clean (rocky, round29935951, 0.9.3344 debug, ansible-core 2.21.6). |
| geerlingguy.munin-node | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935939, 0.9.3344 debug, ansible-core 2.21.6). |
| geerlingguy.nut_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935975, 0.9.3344 debug, ansible-core 2.21.6). |
| geerlingguy.puppet | ✅ Clean (rocky, round29936009, 0.9.3344 debug, ansible-core 2.21.6). |
| geerlingguy.samba | ✅ Clean (ubuntu, round29935924, 0.9.3344 debug, ansible-core 2.21.6). |
| grzegorznowak.ansible_ssh_login_notifications | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936010, 0.9.3344 debug, ansible-core 2.21.6). |
| idealista.consul-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935958, 0.9.3344 debug, ansible-core 2.21.6). |
| idealista.redis_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935981, 0.9.3344 debug, ansible-core 2.21.6). |
| idiv_biodiversity.systemd_timesyncd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937459, 0.9.3404 debug, ansible-core 2.21.6). |
| jloh.nagios_nrpe_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935982, 0.9.3344 debug, ansible-core 2.21.6). |
| l3d.ansile_version | ✅ Clean (ubuntu, round29935952, 0.9.3344 debug, ansible-core 2.21.6). |
| l3d.epel | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935959, 0.9.3344 debug, ansible-core 2.21.6). |
| l3d.grafana_kiosk | ✅ Clean (ubuntu, round29935960, 0.9.3344 debug, ansible-core 2.21.6). |
| l3d.ranger | ✅ Clean (ubuntu, round29935962, 0.9.3344 debug, ansible-core 2.21.6). |
| l3d.resolvconf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937460, 0.9.3404 debug, ansible-core 2.21.6). |
| l3d.unbound | ✅ Clean (rocky, round29935935, 0.9.3344 debug, ansible-core 2.21.6). |
| l3d.xrandr_help | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935963, 0.9.3344 debug, ansible-core 2.21.6). |
| lean_delivery.sonarqube | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935995, 0.9.3344 debug, ansible-core 2.21.6). |
| lespocky.telegraf_docker_in_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935925, 0.9.3344 debug, ansible-core 2.21.6). |
| mrlesmithjr_mariadb_galera_cluster | ❌ TF_INIT_FAILED (ubuntu, round29941371, 0.9.3490 debug, ansible-core 2.21.6). |
| nephelaiio.pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937462, 0.9.3404 debug, ansible-core 2.21.6). |
| newtonne.cloudwatchagent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935930, 0.9.3344 debug, ansible-core 2.21.6). |
| ocha.dotnet-core | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936007, 0.9.3344 debug, ansible-core 2.21.6). |
| ome.postgresql_backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935972, 0.9.3344 debug, ansible-core 2.21.6). |
| ome.system_monitor_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935991, 0.9.3344 debug, ansible-core 2.21.6). |
| osx_provisioner.homebrew_retry | ✅ Clean (rocky, round29935949, 0.9.3344 debug, ansible-core 2.21.6). |
| outsideopen.bigfix_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935927, 0.9.3344 debug, ansible-core 2.21.6). |
| ovirt.repositories | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936006, 0.9.3344 debug, ansible-core 2.21.6). |
| ricsanfre.storage | ✅ Clean (ubuntu, round29936014, 0.9.3344 debug, ansible-core 2.21.6). |
| riemers.ansible-gitlab-runner | ✅ Clean (rocky, round29941228, 0.9.3488 debug, ansible-core 2.21.6). |
| robertdebock.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935967, 0.9.3344 debug, ansible-core 2.21.6). |
| robertdebock.hostname | ✅ Clean (ubuntu, round29935946, 0.9.3344 debug, ansible-core 2.21.6). |
| robertdebock.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935957, 0.9.3344 debug, ansible-core 2.21.6). |
| robertdebock.kubectl | ✅ Clean (rocky, round29935989, 0.9.3344 debug, ansible-core 2.21.6). |
| robertdebock.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935955, 0.9.3344 debug, ansible-core 2.21.6). |
| robertdebock.modprobe | ✅ Clean (ubuntu, round29936008, 0.9.3344 debug, ansible-core 2.21.6). |
| roles-ansible.ntp | ✅ Clean (ubuntu, round29935954, 0.9.3344 debug, ansible-core 2.21.6). |
| roles-ansible.ranger | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935961, 0.9.3344 debug, ansible-core 2.21.6). |
| sebthebert.ubuntu_pro | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935940, 0.9.3344 debug, ansible-core 2.21.6). |
| shelleg.gradle | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935977, 0.9.3344 debug, ansible-core 2.21.6). |
| simoncaron_pve_acme | ❌ TF_APPLY_FAILED (ubuntu, round29935984, 0.9.3344 debug, ansible-core 2.21.6). |
| sleighzy.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935942, 0.9.3344 debug, ansible-core 2.21.6). |
| smlloyd.sssd_ad | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936005, 0.9.3344 debug, ansible-core 2.21.6). |
| smlloyd.xrdp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936004, 0.9.3344 debug, ansible-core 2.21.6). |
| stackhpc.nfs | ✅ Clean (rocky, round29935993, 0.9.3344 debug, ansible-core 2.21.6). |
| sunfoxcz.dkim | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936000, 0.9.3344 debug, ansible-core 2.21.6). |
| syncrou.manageiq-vmdb | ✅ Clean (ubuntu, round29935978, 0.9.3344 debug, ansible-core 2.21.6). |
| systemli.letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935997, 0.9.3344 debug, ansible-core 2.21.6). |
| tigattack.rclone_rc_remotes | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935928, 0.9.3344 debug, ansible-core 2.21.6). |
| usegalaxy_eu.gie_proxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935945, 0.9.3344 debug, ansible-core 2.21.6). |
| vihuhool.postgresql | ❌ Divergent - issue #2178 (ubuntu, round29936025, 0.9.3344 debug, ansible-core 2.21.6). |
| weareinteractive.pm2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29935985, 0.9.3344 debug, ansible-core 2.21.6). |
| weareinteractive.swap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936003, 0.9.3344 debug, ansible-core 2.21.6). |
| zfuller.monstaftp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29935944, 0.9.3344 debug, ansible-core 2.21.6). |
| Anthony25.unbound | ✅ Clean (ubuntu, round29936318, 0.9.3358 debug, ansible-core 2.21.6). |
| IDR.redmine_tracker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936383, 0.9.3358 debug, ansible-core 2.21.6). |
| Oefenweb.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936319, 0.9.3358 debug, ansible-core 2.21.6). |
| PowerDNS.dnsdist | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936350, 0.9.3358 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel8_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936324, 0.9.3358 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel9_stig | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936334, 0.9.3358 debug, ansible-core 2.21.6). |
| Rheinwerk.update_postfix_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938091, 0.9.3414 debug, ansible-core 2.21.6). |
| StackFocus.postfix-dovecot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936329, 0.9.3358 debug, ansible-core 2.21.6). |
| StackFocus.postmaster | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936335, 0.9.3358 debug, ansible-core 2.21.6). |
| William-Yeh.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936369, 0.9.3358 debug, ansible-core 2.21.6). |
| andrewrothstein.flink | ✅ Clean (ubuntu, round29936354, 0.9.3358 debug, ansible-core 2.21.6). |
| andrewrothstein.flux | ✅ Clean (ubuntu, round29936376, 0.9.3358 debug, ansible-core 2.21.6). |
| andrewrothstein.gcc_toolbox | ✅ Clean (rocky, round29936349, 0.9.3358 debug, ansible-core 2.21.6). |
| andrewrothstein.gh | ✅ Clean (rocky, round29936365, 0.9.3358 debug, ansible-core 2.21.6). |
| andrewrothstein.helmfile | ✅ Clean (ubuntu, round29936322, 0.9.3358 debug, ansible-core 2.21.6). |
| andrewrothstein.k3d | ✅ Clean (rocky, round29936327, 0.9.3358 debug, ansible-core 2.21.6). |
| andrewrothstein.kubernetes_helm | ✅ Clean (ubuntu, round29936344, 0.9.3358 debug, ansible-core 2.21.6). |
| andrewrothstein.minikube | ✅ Clean (rocky, round29936371, 0.9.3358 debug, ansible-core 2.21.6). |
| andrewrothstein.trivy | ✅ Clean (ubuntu, round29936388, 0.9.3358 debug, ansible-core 2.21.6). |
| andrewrothstein.yarn | ✅ Clean (ubuntu, round29936370, 0.9.3358 debug, ansible-core 2.21.6). |
| ansible-lockdown.deb12_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936348, 0.9.3358 debug, ansible-core 2.21.6). |
| atlassian.ixgbevf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936347, 0.9.3358 debug, ansible-core 2.21.6). |
| bbatsche.base | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936375, 0.9.3358 debug, ansible-core 2.21.6). |
| bertiewils.doppler_cli | ✅ Clean (rocky, round29936397, 0.9.3358 debug, ansible-core 2.21.6). |
| bertvv.tftp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936390, 0.9.3358 debug, ansible-core 2.21.6). |
| buluma.backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936320, 0.9.3358 debug, ansible-core 2.21.6). |
| buluma.container_docs | ✅ Clean (ubuntu, round29936382, 0.9.3358 debug, ansible-core 2.21.6). |
| buluma.locale | ✅ Clean (rocky, round29936315, 0.9.3358 debug, ansible-core 2.21.6). |
| buluma.microsoft_repository_keys | ✅ Clean (rocky, round29936313, 0.9.3358 debug, ansible-core 2.21.6). |
| buluma.openssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936381, 0.9.3358 debug, ansible-core 2.21.6). |
| buluma.sudo | ✅ Clean (rocky, round29938086, 0.9.3414 debug, ansible-core 2.21.6). |
| buluma.vector | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936317, 0.9.3358 debug, ansible-core 2.21.6). |
| cimon-io.asdf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936345, 0.9.3358 debug, ansible-core 2.21.6). |
| claranet.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936364, 0.9.3358 debug, ansible-core 2.21.6). |
| darkwizard242.azurecli | ✅ Clean (rocky, round29936309, 0.9.3358 debug, ansible-core 2.21.6). |
| dharrisio.aws-cloudwatch-logs-agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936326, 0.9.3358 debug, ansible-core 2.21.6). |
| diodonfrost.bacula_client | ✅ Clean (ubuntu, round29936362, 0.9.3358 debug, ansible-core 2.21.6). |
| drwahl.clouds-yaml | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936312, 0.9.3358 debug, ansible-core 2.21.6). |
| drwahl.grafana_containerized | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938085, 0.9.3414 debug, ansible-core 2.21.6). |
| drwahl.zabbix_containerized | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936310, 0.9.3358 debug, ansible-core 2.21.6). |
| galaxyproject.slurm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938088, 0.9.3414 debug, ansible-core 2.21.6). |
| geerlingguy.go | ✅ Clean (rocky, round29936325, 0.9.3358 debug, ansible-core 2.21.6). |
| geerlingguy.mas | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936307, 0.9.3358 debug, ansible-core 2.21.6). |
| geerlingguy.raspberry-pi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936384, 0.9.3358 debug, ansible-core 2.21.6). |
| goozbach-ansible.EPEL | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936398, 0.9.3358 debug, ansible-core 2.21.6). |
| griggheo.consul-template | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936377, 0.9.3358 debug, ansible-core 2.21.6). |
| grycap.docker | ✅ Clean (ubuntu, round29936396, 0.9.3358 debug, ansible-core 2.21.6). |
| grzegorznowak.query_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936561, 0.9.3370 debug, ansible-core 2.21.6). |
| hifis.gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936966, 0.9.3387 debug, ansible-core 2.21.6). |
| hifis.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936368, 0.9.3358 debug, ansible-core 2.21.6). |
| hspaans.nrpe | ✅ Clean (ubuntu, round29936394, 0.9.3358 debug, ansible-core 2.21.6). |
| hurricanehrndz.rustup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936359, 0.9.3358 debug, ansible-core 2.21.6). |
| idealista.prometheus_node_exporter-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936328, 0.9.3358 debug, ansible-core 2.21.6). |
| inkatze.wildfly | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936346, 0.9.3358 debug, ansible-core 2.21.6). |
| jobscore.beats | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936341, 0.9.3358 debug, ansible-core 2.21.6). |
| jobscore.cloudwatch-logs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936387, 0.9.3358 debug, ansible-core 2.21.6). |
| jonjozwiak.bluecat-ipam-rest | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936342, 0.9.3358 debug, ansible-core 2.21.6). |
| konstruktoid.hardening | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964763, 0.9.4022 debug, ansible-core 2.21.6). |
| leboncoin.mtail | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936373, 0.9.3358 debug, ansible-core 2.21.6). |
| luisico.swarm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941480, 0.9.3490 debug, ansible-core 2.21.6). |
| lukasic.mariadb | ✅ Clean (ubuntu, round29936314, 0.9.3358 debug, ansible-core 2.21.6). |
| manala.locales | ✅ Clean (ubuntu, round29936360, 0.9.3358 debug, ansible-core 2.21.6). |
| manala.ngrok | ✅ Clean (rocky, round29936333, 0.9.3358 debug, ansible-core 2.21.6). |
| manala.rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936351, 0.9.3358 debug, ansible-core 2.21.6). |
| markosamuli.asdf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936343, 0.9.3358 debug, ansible-core 2.21.6). |
| maztch.ansible_role_gifsicle | ✅ Clean (ubuntu, round29936338, 0.9.3358 debug, ansible-core 2.21.6). |
| mdsketch.teleport | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938090, 0.9.3414 debug, ansible-core 2.21.6). |
| mikegleasonjr.firewall | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936316, 0.9.3358 debug, ansible-core 2.21.6). |
| mplachter.cerebro | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936356, 0.9.3358 debug, ansible-core 2.21.6). |
| mtchavez.consul-template | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936358, 0.9.3358 debug, ansible-core 2.21.6). |
| nephelaiio.docker | ✅ Clean (ubuntu, round29936374, 0.9.3358 debug, ansible-core 2.21.6). |
| nephelaiio.heartbeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936399, 0.9.3358 debug, ansible-core 2.21.6). |
| nephelaiio.metricbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936372, 0.9.3358 debug, ansible-core 2.21.6). |
| nephelaiio.nfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936330, 0.9.3358 debug, ansible-core 2.21.6). |
| nleutner.newrelic-php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936337, 0.9.3358 debug, ansible-core 2.21.6). |
| ome.omero_web | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936306, 0.9.3358 debug, ansible-core 2.21.6). |
| openmicroscopy.nfs-mount | ✅ Clean (ubuntu, round29936352, 0.9.3358 debug, ansible-core 2.21.6). |
| ovirt.engine-setup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936321, 0.9.3358 debug, ansible-core 2.21.6). |
| ricsanfre.k8s_cli | ✅ Clean (rocky, round29936385, 0.9.3358 debug, ansible-core 2.21.6). |
| ricsanfre.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936355, 0.9.3358 debug, ansible-core 2.21.6). |
| robertdebock.cargo | ✅ Clean (rocky, round29936357, 0.9.3358 debug, ansible-core 2.21.6). |
| robertdebock.microsoft_repository_keys | ✅ Clean (ubuntu, round29936332, 0.9.3358 debug, ansible-core 2.21.6). |
| sdarwin.vnc | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936305, 0.9.3358 debug, ansible-core 2.21.6). |
| smbambling.scl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936393, 0.9.3358 debug, ansible-core 2.21.6). |
| smlloyd.minio_podman | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938089, 0.9.3414 debug, ansible-core 2.21.6). |
| speechmatics.hostname | ✅ Clean (rocky, round29936323, 0.9.3358 debug, ansible-core 2.21.6). |
| spk83.dumb-init | ✅ Clean (ubuntu, round29936366, 0.9.3358 debug, ansible-core 2.21.6). |
| stackhpc.os-shade | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936363, 0.9.3358 debug, ansible-core 2.21.6). |
| tanadeau.ansible_role_rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936339, 0.9.3358 debug, ansible-core 2.21.6). |
| tbaczynski.chrony | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936331, 0.9.3358 debug, ansible-core 2.21.6). |
| theoapp.theo_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936353, 0.9.3358 debug, ansible-core 2.21.6). |
| usegalaxy_eu.tpv_auto_lint | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936367, 0.9.3358 debug, ansible-core 2.21.6). |
| v0112358.keydb_active_replication | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936340, 0.9.3358 debug, ansible-core 2.21.6). |
| weakcamel.loki | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936361, 0.9.3358 debug, ansible-core 2.21.6). |
| weareinteractive.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936391, 0.9.3358 debug, ansible-core 2.21.6). |
| webarchitect609.jet_brains_toolbox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938087, 0.9.3414 debug, ansible-core 2.21.6). |
| zaxos.lvm-ansible-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936308, 0.9.3358 debug, ansible-core 2.21.6). |
| ANXS.cron | ✅ Clean (ubuntu, round29936614, 0.9.3370 debug, ansible-core 2.21.6). |
| Aisbergg.networkmanager | ✅ Clean (rocky, round29936609, 0.9.3370 debug, ansible-core 2.21.6). |
| CreditCardsCom.airflow | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936573, 0.9.3370 debug, ansible-core 2.21.6). |
| HanXHX.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936633, 0.9.3370 debug, ansible-core 2.21.6). |
| Im0.cisco_upgrader | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936590, 0.9.3370 debug, ansible-core 2.21.6). |
| Oefenweb.dns | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936653, 0.9.3370 debug, ansible-core 2.21.6). |
| Oefenweb.limits | ✅ Clean (rocky, round29936567, 0.9.3370 debug, ansible-core 2.21.6). |
| Oefenweb.sudoers | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936625, 0.9.3370 debug, ansible-core 2.21.6). |
| Rheinwerk.update_consul_config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936591, 0.9.3370 debug, ansible-core 2.21.6). |
| Rheinwerk.update_rs_collector_config | ✅ Clean (ubuntu, round29936566, 0.9.3370 debug, ansible-core 2.21.6). |
| Rheinwerk.update_scollector_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938093, 0.9.3414 debug, ansible-core 2.21.6). |
| Rheinwerk.update_sshd_config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938092, 0.9.3414 debug, ansible-core 2.21.6). |
| SimpliField.packages | ✅ Clean (rocky, round29936595, 0.9.3370 debug, ansible-core 2.21.6). |
| aalaesar.install_nextcloud | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938096, 0.9.3414 debug, ansible-core 2.21.6). |
| ableton.clang | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936585, 0.9.3370 debug, ansible-core 2.21.6). |
| alexdzyoba.jmx-exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936619, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.argo | ✅ Clean (rocky, round29936599, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.carvel | ✅ Clean (ubuntu, round29936632, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.cilium | ✅ Clean (rocky, round29936655, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.cluster_api | ✅ Clean (rocky, round29936641, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.docker_compose | ✅ Clean (rocky, round29936647, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.gpg | ✅ Clean (rocky, round29936571, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.istio | ✅ Clean (rocky, round29936589, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.kubefwd | ✅ Clean (rocky, round29936643, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.kubeshark | ✅ Clean (ubuntu, round29936644, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.kubevirt | ✅ Clean (ubuntu, round29936654, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.liquibase | ✅ Clean (ubuntu, round29936636, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.minio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936728, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.nomad | ✅ Clean (ubuntu, round29936650, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.nss-pam-ldap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936637, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.openssl | ✅ Clean (rocky, round29936583, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.pinniped | ✅ Clean (ubuntu, round29936642, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.task | ✅ Clean (rocky, round29936577, 0.9.3370 debug, ansible-core 2.21.6). |
| andrewrothstein.terragrunt | ✅ Clean (rocky, round29936593, 0.9.3370 debug, ansible-core 2.21.6). |
| ansible-lockdown.rhel10_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936631, 0.9.3370 debug, ansible-core 2.21.6). |
| ansible_security.ids_rule | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936648, 0.9.3370 debug, ansible-core 2.21.6). |
| appsilon.rstudio_workbench | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936564, 0.9.3370 debug, ansible-core 2.21.6). |
| azmodude.rar | ❌ Divergent (rocky, round29964897, 0.9.4025 debug, ansible-core 2.21.6). |
| bartdorlandt.poetry | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936727, 0.9.3377 debug, ansible-core 2.21.6). |
| computology.packagecloud | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936586, 0.9.3370 debug, ansible-core 2.21.6). |
| darkwizard242.cis_ubuntu_2004 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936617, 0.9.3370 debug, ansible-core 2.21.6). |
| drwahl.openstack | ✅ Clean (ubuntu, round29936602, 0.9.3370 debug, ansible-core 2.21.6). |
| dualmi.outline_keys | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936601, 0.9.3370 debug, ansible-core 2.21.6). |
| elnappo.apt_cacher_ng | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936613, 0.9.3370 debug, ansible-core 2.21.6). |
| entanet_devops.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936624, 0.9.3370 debug, ansible-core 2.21.6). |
| entanet_devops.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936639, 0.9.3370 debug, ansible-core 2.21.6). |
| f500.dumpall | ✅ Clean (rocky, round29936627, 0.9.3370 debug, ansible-core 2.21.6). |
| galaxyproject.tusd | ✅ Clean (ubuntu, round29936604, 0.9.3370 debug, ansible-core 2.21.6). |
| gantsign.ctop | ✅ Clean (rocky, round29936581, 0.9.3370 debug, ansible-core 2.21.6). |
| geerlingguy.drupal | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936646, 0.9.3370 debug, ansible-core 2.21.6). |
| geerlingguy.drupal-console | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936582, 0.9.3370 debug, ansible-core 2.21.6). |
| geerlingguy.exim | ✅ Clean (ubuntu, round29936568, 0.9.3370 debug, ansible-core 2.21.6). |
| geerlingguy.packer-debian | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936629, 0.9.3370 debug, ansible-core 2.21.6). |
| ginsys.nullmailer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936651, 0.9.3370 debug, ansible-core 2.21.6). |
| githubixx.kubectl | ✅ Clean (rocky, round29936607, 0.9.3370 debug, ansible-core 2.21.6). |
| hifis.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936563, 0.9.3370 debug, ansible-core 2.21.6). |
| huxoll.azure-cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936630, 0.9.3370 debug, ansible-core 2.21.6). |
| idealista.tomcat-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936620, 0.9.3370 debug, ansible-core 2.21.6). |
| im_mortal.trellis_redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936587, 0.9.3370 debug, ansible-core 2.21.6). |
| initlabopen.php-fpm-pools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936588, 0.9.3370 debug, ansible-core 2.21.6). |
| jonaspammer.apache2 | ✅ Clean (ubuntu, round29938095, 0.9.3414 debug, ansible-core 2.21.6). |
| kawaz.postfix_relay | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936729, 0.9.3377 debug, ansible-core 2.21.6). |
| linux-system-roles.tuned | ✅ Clean (ubuntu, round29936592, 0.9.3370 debug, ansible-core 2.21.6). |
| locp.cassandra | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936616, 0.9.3370 debug, ansible-core 2.21.6). |
| maxhoesel.nut_netclient | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936611, 0.9.3370 debug, ansible-core 2.21.6). |
| maxim-nazarenko.zabbix-agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936594, 0.9.3370 debug, ansible-core 2.21.6). |
| mkayontour.influxdb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936623, 0.9.3370 debug, ansible-core 2.21.6). |
| moira-alert.moira-trigger-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936615, 0.9.3370 debug, ansible-core 2.21.6). |
| mondoo.client | ✅ Clean (ubuntu, round29936618, 0.9.3370 debug, ansible-core 2.21.6). |
| morgangraphics.ansible_role_nvm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936578, 0.9.3370 debug, ansible-core 2.21.6). |
| nephelaiio.gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936597, 0.9.3370 debug, ansible-core 2.21.6). |
| nephelaiio.packetbeat | ✅ Clean (rocky, round29936635, 0.9.3370 debug, ansible-core 2.21.6). |
| ome.omego | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936600, 0.9.3370 debug, ansible-core 2.21.6). |
| ome.omero_python_deps | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936603, 0.9.3370 debug, ansible-core 2.21.6). |
| ontic.logrotate | ✅ Clean (ubuntu, round29936640, 0.9.3370 debug, ansible-core 2.21.6). |
| retr0h.logrotate | ✅ Clean (rocky, round29936605, 0.9.3370 debug, ansible-core 2.21.6). |
| ricsanfre.dnsmasq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936580, 0.9.3370 debug, ansible-core 2.21.6). |
| ricsanfre.firewall | ✅ Clean (rocky, round29936579, 0.9.3370 debug, ansible-core 2.21.6). |
| ricsanfre.security | ✅ Clean (ubuntu, round29936576, 0.9.3370 debug, ansible-core 2.21.6). |
| robertdebock.ntp | ✅ Clean (rocky, round29936649, 0.9.3370 debug, ansible-core 2.21.6). |
| robertdebock.vault_configuration | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936622, 0.9.3370 debug, ansible-core 2.21.6). |
| ruzickap.proxy_settings | ✅ Clean (ubuntu, round29936574, 0.9.3370 debug, ansible-core 2.21.6). |
| samdoran.caddy | ❌ Divergent - issue #2204 (rocky, round29936662, 0.9.3370 debug, ansible-core 2.21.6). |
| sansible.gocd_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936612, 0.9.3370 debug, ansible-core 2.21.6). |
| sansible.gocd_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936598, 0.9.3370 debug, ansible-core 2.21.6). |
| savoirfairelinux.nexus3-oss | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936610, 0.9.3370 debug, ansible-core 2.21.6). |
| shomatan.docker-compose | ✅ Clean (ubuntu, round29946753, 0.9.3567 debug, ansible-core 2.21.6). |
| simoncaron_pve_addons | ❌ TF_APPLY_FAILED (ubuntu, round29936572, 0.9.3370 debug, ansible-core 2.21.6). |
| simoncaron.pve_nvidia_passthrough | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936652, 0.9.3370 debug, ansible-core 2.21.6). |
| systemli.jitsi_meet_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936626, 0.9.3370 debug, ansible-core 2.21.6). |
| thiagoalmeidasa.aws_efs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936606, 0.9.3370 debug, ansible-core 2.21.6). |
| tigattack.linux_it87_driver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936584, 0.9.3370 debug, ansible-core 2.21.6). |
| tigattack.restic_rest_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936570, 0.9.3370 debug, ansible-core 2.21.6). |
| tumf.systemd-service | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936628, 0.9.3370 debug, ansible-core 2.21.6). |
| xanmanning.kind | ✅ Clean (rocky, round29936645, 0.9.3370 debug, ansible-core 2.21.6). |
| ymajik.netdata | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936575, 0.9.3370 debug, ansible-core 2.21.6). |
| 0x0i.phoronix | ✅ Clean (rocky, round29964691, 0.9.4021 debug, ansible-core 2.21.6). |
| IronicBadger.proxmox_nag_removal | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936758, 0.9.3377 debug, ansible-core 2.21.6). |
| Oefenweb.logrotated | ✅ Clean (ubuntu, round29936806, 0.9.3377 debug, ansible-core 2.21.6). |
| Oefenweb.sysfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936799, 0.9.3377 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel7_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936792, 0.9.3377 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel7_rht_ccp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936749, 0.9.3377 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel8_rht_ccp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936752, 0.9.3377 debug, ansible-core 2.21.6). |
| Rheinwerk.update_haproxy_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936816, 0.9.3377 debug, ansible-core 2.21.6). |
| Stouts.openvpn | ✅ Clean (ubuntu, round29936798, 0.9.3377 debug, ansible-core 2.21.6). |
| ZeroDowntime.entropy_haveged | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936830, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.cfssl | ✅ Clean (rocky, round29936735, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.couchdb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936800, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.docker_engine | ✅ Clean (rocky, round29936807, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.dolt | ✅ Clean (ubuntu, round29936742, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.gator | ✅ Clean (rocky, round29936747, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.go_dev | ✅ Clean (rocky, round29936743, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.java-oracle-jdk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936797, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.k3sup | ✅ Clean (rocky, round29936819, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.keycloak | ✅ Clean (rocky, round29936759, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.kn | ✅ Clean (rocky, round29936821, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.kops | ✅ Clean (ubuntu, round29936790, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.kubelogin | ✅ Clean (rocky, round29936751, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.kubeseal | ✅ Clean (ubuntu, round29936794, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.opa | ✅ Clean (rocky, round29936733, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.pack | ✅ Clean (rocky, round29936781, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.pkg_upgrade | ✅ Clean (rocky, round29936823, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.pki | ✅ Clean (rocky, round29936813, 0.9.3377 debug, ansible-core 2.21.6). |
| andrewrothstein.vcluster | ✅ Clean (rocky, round29936787, 0.9.3377 debug, ansible-core 2.21.6). |
| ansible-network.arista_eos | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936755, 0.9.3377 debug, ansible-core 2.21.6). |
| arillso.restic | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936746, 0.9.3377 debug, ansible-core 2.21.6). |
| atosatto.packages-extras | ✅ Clean (rocky, round29936791, 0.9.3377 debug, ansible-core 2.21.6). |
| buluma.daemonize | ✅ Clean (ubuntu, round29936744, 0.9.3377 debug, ansible-core 2.21.6). |
| buluma.mount | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936780, 0.9.3377 debug, ansible-core 2.21.6). |
| buluma.phpmyadmin | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936788, 0.9.3377 debug, ansible-core 2.21.6). |
| buluma.ulimit | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936814, 0.9.3377 debug, ansible-core 2.21.6). |
| claranet.acl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936737, 0.9.3377 debug, ansible-core 2.21.6). |
| claranet.composer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936804, 0.9.3377 debug, ansible-core 2.21.6). |
| codethinklabs.buildbox_casd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938532, 0.9.3430 debug, ansible-core 2.21.6). |
| crazikpl.chrony | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936761, 0.9.3377 debug, ansible-core 2.21.6). |
| danielrolls.nix | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936779, 0.9.3377 debug, ansible-core 2.21.6). |
| darkwizard242.adoptopenjdk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938530, 0.9.3430 debug, ansible-core 2.21.6). |
| darkwizard242.cni | ✅ Clean (ubuntu, round29936812, 0.9.3377 debug, ansible-core 2.21.6). |
| devoinc.sudo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938535, 0.9.3430 debug, ansible-core 2.21.6). |
| diodonfrost_python | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29938195, 0.9.3420 debug, ansible-core 2.21.6). |
| diodonfrost.sonar_scanner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936767, 0.9.3377 debug, ansible-core 2.21.6). |
| entanet_devops.application | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936786, 0.9.3377 debug, ansible-core 2.21.6). |
| entanet_devops.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936750, 0.9.3377 debug, ansible-core 2.21.6). |
| entanet_devops.packages | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936745, 0.9.3377 debug, ansible-core 2.21.6). |
| entanet_devops.rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936802, 0.9.3377 debug, ansible-core 2.21.6). |
| entanet_devops.salt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936772, 0.9.3377 debug, ansible-core 2.21.6). |
| gantsign.inotify | ✅ Clean (ubuntu, round29936740, 0.9.3377 debug, ansible-core 2.21.6). |
| geerlingguy.backup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936757, 0.9.3377 debug, ansible-core 2.21.6). |
| geerlingguy.php-pgsql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936778, 0.9.3377 debug, ansible-core 2.21.6). |
| geerlingguy.php-xhprof | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936784, 0.9.3377 debug, ansible-core 2.21.6). |
| geerlingguy.pimpmylog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936754, 0.9.3377 debug, ansible-core 2.21.6). |
| idealista.prometheus_mysqld_exporter_role | ✅ Clean (rocky, round29936741, 0.9.3377 debug, ansible-core 2.21.6). |
| idealista.timescaledb_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936732, 0.9.3377 debug, ansible-core 2.21.6). |
| idiv_biodiversity.lmod | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936810, 0.9.3377 debug, ansible-core 2.21.6). |
| j0lly.ssh-aws | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936817, 0.9.3377 debug, ansible-core 2.21.6). |
| jonaspammer.pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936748, 0.9.3377 debug, ansible-core 2.21.6). |
| juju4_falco | ❌ TF_APPLY_FAILED (ubuntu, round29936730, 0.9.3377 debug, ansible-core 2.21.6). |
| kevincoakley.facter | ✅ Clean (ubuntu, round29936738, 0.9.3377 debug, ansible-core 2.21.6). |
| lean_delivery.jenkins_slave | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940389, 0.9.3472 debug, ansible-core 2.21.6). |
| levonet.ci_github_rm_branch | ✅ Clean (rocky, round29937113, 0.9.3391 debug, ansible-core 2.21.6). |
| marcelnijenhof.firewalld | ✅ Clean (rocky, round29936739, 0.9.3377 debug, ansible-core 2.21.6). |
| markosamuli.linuxbrew | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940279, 0.9.3469 debug, ansible-core 2.21.6). |
| markosamuli.pyenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936789, 0.9.3377 debug, ansible-core 2.21.6). |
| milinda.sbt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960968, 0.9.3972 debug, ansible-core 2.21.6). |
| mrlesmithjr.cloud-init | ✅ Clean (ubuntu, round29936762, 0.9.3377 debug, ansible-core 2.21.6). |
| mrlesmithjr.nfs-server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936731, 0.9.3377 debug, ansible-core 2.21.6). |
| nephelaiio.ubuntu_installer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936808, 0.9.3377 debug, ansible-core 2.21.6). |
| ngetchell.vscode | ✅ Clean (rocky, round29936753, 0.9.3377 debug, ansible-core 2.21.6). |
| nishiki.phpfpm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936793, 0.9.3377 debug, ansible-core 2.21.6). |
| nl2go.hetzner_installimage | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936811, 0.9.3377 debug, ansible-core 2.21.6). |
| nleiva.grafana_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936764, 0.9.3377 debug, ansible-core 2.21.6). |
| nodesource.node | ✅ Clean (ubuntu, round29936782, 0.9.3377 debug, ansible-core 2.21.6). |
| quocvu.pyenv-python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936776, 0.9.3377 debug, ansible-core 2.21.6). |
| redhataccess.redhat-access-insights-client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936774, 0.9.3377 debug, ansible-core 2.21.6). |
| robertdebock.auto_update | ✅ Clean (ubuntu, round29936736, 0.9.3377 debug, ansible-core 2.21.6). |
| robertdebock.consul | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936785, 0.9.3377 debug, ansible-core 2.21.6). |
| robertdebock.firewall | ✅ Clean (ubuntu, round29938191, 0.9.3414 debug, ansible-core 2.21.6). |
| robertdebock.xrdp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936775, 0.9.3377 debug, ansible-core 2.21.6). |
| sansible.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936734, 0.9.3377 debug, ansible-core 2.21.6). |
| sansible.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936801, 0.9.3377 debug, ansible-core 2.21.6). |
| sansible.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936815, 0.9.3377 debug, ansible-core 2.21.6). |
| scicore.slurm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938529, 0.9.3430 debug, ansible-core 2.21.6). |
| smola.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936822, 0.9.3377 debug, ansible-core 2.21.6). |
| stevenjlho.deployer | ✅ Clean (rocky, round29936765, 0.9.3377 debug, ansible-core 2.21.6). |
| tavexit.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936795, 0.9.3377 debug, ansible-core 2.21.6). |
| tbaczynski.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936803, 0.9.3377 debug, ansible-core 2.21.6). |
| tenhishadow.manage_bind | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938531, 0.9.3430 debug, ansible-core 2.21.6). |
| thiagomgo.awslogs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936773, 0.9.3377 debug, ansible-core 2.21.6). |
| tommarshall.awscli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936756, 0.9.3377 debug, ansible-core 2.21.6). |
| torian.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936796, 0.9.3377 debug, ansible-core 2.21.6). |
| usegalaxy_eu.flower | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938533, 0.9.3430 debug, ansible-core 2.21.6). |
| weareinteractive.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936771, 0.9.3377 debug, ansible-core 2.21.6). |
| whiskerlabs.watchdog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936809, 0.9.3377 debug, ansible-core 2.21.6). |
| A-j-K.kubernetes-binaries-raw | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942866, 0.9.3530 debug, ansible-core 2.21.6). |
| ANXS.hostname | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937050, 0.9.3387 debug, ansible-core 2.21.6). |
| Duologic.postgresql_repository | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937052, 0.9.3387 debug, ansible-core 2.21.6). |
| IronicBadger.snapraid | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936970, 0.9.3387 debug, ansible-core 2.21.6). |
| Oefenweb.percona_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937026, 0.9.3387 debug, ansible-core 2.21.6). |
| Oefenweb.redis | ✅ Clean (ubuntu, round29937011, 0.9.3387 debug, ansible-core 2.21.6). |
| Oefenweb.timezone | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937014, 0.9.3387 debug, ansible-core 2.21.6). |
| andrewrothstein.alpineglibcshim | ✅ Clean (rocky, round29937056, 0.9.3387 debug, ansible-core 2.21.6). |
| andrewrothstein.docker_cli_plugin | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938902, 0.9.3439 debug, ansible-core 2.21.6). |
| andrewrothstein.etcd_cluster | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936984, 0.9.3387 debug, ansible-core 2.21.6). |
| andrewrothstein.olm | ✅ Clean (rocky, round29937038, 0.9.3387 debug, ansible-core 2.21.6). |
| andrewrothstein.opentofu | ✅ Clean (rocky, round29936972, 0.9.3387 debug, ansible-core 2.21.6). |
| andrewrothstein.operator_sdk | ✅ Clean (ubuntu, round29937035, 0.9.3387 debug, ansible-core 2.21.6). |
| andrewrothstein_spark | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29938536, 0.9.3430 debug, ansible-core 2.21.6). |
| andrewrothstein.synopsysctl | ✅ Clean (ubuntu, round29937055, 0.9.3387 debug, ansible-core 2.21.6). |
| andrewrothstein.trident | ✅ Clean (rocky, round29937046, 0.9.3387 debug, ansible-core 2.21.6). |
| andrewrothstein.yq | ✅ Clean (ubuntu, round29937027, 0.9.3387 debug, ansible-core 2.21.6). |
| ansible-network.cisco_iosxr | ✅ Clean (rocky, round29937044, 0.9.3387 debug, ansible-core 2.21.6). |
| ansible_security.ids_install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936975, 0.9.3387 debug, ansible-core 2.21.6). |
| ansiblebit.launchpad-ppa-webupd8 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937008, 0.9.3387 debug, ansible-core 2.21.6). |
| bbaassssiiee.wso2zip | ✅ Clean (rocky, round29942413, 0.9.3513 debug, ansible-core 2.21.6). |
| bimdata.fluentbit | ✅ Clean (ubuntu, round29937013, 0.9.3387 debug, ansible-core 2.21.6). |
| brianshumate.nomad | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936995, 0.9.3387 debug, ansible-core 2.21.6). |
| buluma.facts | ✅ Clean (rocky, round29936986, 0.9.3387 debug, ansible-core 2.21.6). |
| buluma.forensics | ✅ Clean (ubuntu, round29936987, 0.9.3387 debug, ansible-core 2.21.6). |
| buluma.maintenance | ✅ Clean (ubuntu, round29937003, 0.9.3387 debug, ansible-core 2.21.6). |
| buluma.terraform | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936973, 0.9.3387 debug, ansible-core 2.21.6). |
| buluma.test_connection | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937034, 0.9.3387 debug, ansible-core 2.21.6). |
| buluma.update_package_cache | ✅ Clean (ubuntu, round29937005, 0.9.3387 debug, ansible-core 2.21.6). |
| buluma.upgrade | ✅ Clean (ubuntu, round29936971, 0.9.3387 debug, ansible-core 2.21.6). |
| chmduquesne.iptables_persistent | ✅ Clean (ubuntu, round29937015, 0.9.3387 debug, ansible-core 2.21.6). |
| cimon-io.systemd-service | ✅ Clean (rocky, round29937054, 0.9.3387 debug, ansible-core 2.21.6). |
| claranet.redis | ⚠ only a community module krikri does not track differs (ubuntu, round29936999, 0.9.3387 debug, ansible-core 2.21.6). |
| clutterbox.dehydrated | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938901, 0.9.3439 debug, ansible-core 2.21.6). |
| compscidr.gpg | ✅ Clean (rocky, round29936978, 0.9.3387 debug, ansible-core 2.21.6). |
| crazikpl.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936990, 0.9.3387 debug, ansible-core 2.21.6). |
| dbrennand.autorestic | ✅ Clean (ubuntu, round29937043, 0.9.3387 debug, ansible-core 2.21.6). |
| derjd.journald | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937007, 0.9.3387 debug, ansible-core 2.21.6). |
| devoinc.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937004, 0.9.3387 debug, ansible-core 2.21.6). |
| dockpack.base_goss | ✅ Clean (rocky, round29942561, 0.9.3521 debug, ansible-core 2.21.6). |
| dresden-weekly.network-interfaces | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937017, 0.9.3387 debug, ansible-core 2.21.6). |
| emmetog.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937031, 0.9.3387 debug, ansible-core 2.21.6). |
| enix.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936969, 0.9.3387 debug, ansible-core 2.21.6). |
| entanet_devops.apt_get_wrapper | ✅ Clean (rocky, round29936998, 0.9.3387 debug, ansible-core 2.21.6). |
| entanet_devops.generate_sign_cert | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936992, 0.9.3387 debug, ansible-core 2.21.6). |
| entanet_devops.upgrade | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936980, 0.9.3387 debug, ansible-core 2.21.6). |
| f5devcentral.bigiq_move_app_dashboard | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936988, 0.9.3387 debug, ansible-core 2.21.6). |
| f5devcentral.bigiq_pinning_deploy_objects | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937002, 0.9.3387 debug, ansible-core 2.21.6). |
| fedejaure.rpi_lcd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937039, 0.9.3387 debug, ansible-core 2.21.6). |
| florianutz.Ubuntu1604-CIS | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937028, 0.9.3387 debug, ansible-core 2.21.6). |
| gametize.install-root-cert | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936974, 0.9.3387 debug, ansible-core 2.21.6). |
| gantsign.zswap | ✅ Clean (ubuntu, round29936983, 0.9.3387 debug, ansible-core 2.21.6). |
| geerlingguy.solr | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936957, 0.9.3387 debug, ansible-core 2.21.6). |
| gkarthiks.ansible_drill | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960218, 0.9.3956 debug, ansible-core 2.21.6). |
| grycap.kubernetes | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937114, 0.9.3391 debug, ansible-core 2.21.6). |
| grycap.nfs | ✅ Clean (ubuntu, round29936993, 0.9.3387 debug, ansible-core 2.21.6). |
| gzevd.docuum | ✅ Clean (rocky, round29937000, 0.9.3387 debug, ansible-core 2.21.6). |
| hifis.redis | ✅ Clean (ubuntu, round29937029, 0.9.3387 debug, ansible-core 2.21.6). |
| infothrill.nullmailer | ✅ Clean (ubuntu, round29936985, 0.9.3387 debug, ansible-core 2.21.6). |
| jamescarr.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937030, 0.9.3387 debug, ansible-core 2.21.6). |
| jonaspammer.shellcheck | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937025, 0.9.3387 debug, ansible-core 2.21.6). |
| juju4_ipv6 | ❌ TF_APPLY_FAILED (ubuntu, round29936982, 0.9.3387 debug, ansible-core 2.21.6). |
| juju4.redhat_epel | ✅ Clean (ubuntu, round29937045, 0.9.3387 debug, ansible-core 2.21.6). |
| kbrebanov.unzip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936979, 0.9.3387 debug, ansible-core 2.21.6). |
| kso512.install-check_mk-server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936977, 0.9.3387 debug, ansible-core 2.21.6). |
| lean_delivery.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936997, 0.9.3387 debug, ansible-core 2.21.6). |
| lecorguille.singularity | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937010, 0.9.3387 debug, ansible-core 2.21.6). |
| lesmyrmidons.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937047, 0.9.3387 debug, ansible-core 2.21.6). |
| markosamuli_linuxbrew | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29938534, 0.9.3430 debug, ansible-core 2.21.6). |
| memoryleak.users | ✅ Clean (rocky, round29937020, 0.9.3387 debug, ansible-core 2.21.6). |
| monolithprojects.hashicorp_tools | ✅ Clean (rocky, round29936958, 0.9.3387 debug, ansible-core 2.21.6). |
| monolithprojects.homebrew | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937023, 0.9.3387 debug, ansible-core 2.21.6). |
| mrlesmithjr.ansible_es_apm_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936996, 0.9.3387 debug, ansible-core 2.21.6). |
| mrlesmithjr.rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938904, 0.9.3439 debug, ansible-core 2.21.6). |
| oasis_roles.ocp_client_install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937022, 0.9.3387 debug, ansible-core 2.21.6). |
| openmicroscopy.basedeps | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937040, 0.9.3387 debug, ansible-core 2.21.6). |
| openmicroscopy.selinux-utils | ✅ Clean (ubuntu, round29937041, 0.9.3387 debug, ansible-core 2.21.6). |
| pixelart.chrome | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937006, 0.9.3387 debug, ansible-core 2.21.6). |
| redhat_sap.sap_hostagent | ✅ Clean (ubuntu, round29937049, 0.9.3387 debug, ansible-core 2.21.6). |
| robertdebock.backup | ✅ Clean (rocky, round29936994, 0.9.3387 debug, ansible-core 2.21.6). |
| robertdebock.rpmfusion | ✅ Clean (rocky, round29937036, 0.9.3387 debug, ansible-core 2.21.6). |
| robinandeer.miniconda | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29936989, 0.9.3387 debug, ansible-core 2.21.6). |
| rockandska.rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937009, 0.9.3387 debug, ansible-core 2.21.6). |
| rolehippie.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937048, 0.9.3387 debug, ansible-core 2.21.6). |
| rolehippie.rclone | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937012, 0.9.3387 debug, ansible-core 2.21.6). |
| ryandaniels.server_update_reboot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937021, 0.9.3387 debug, ansible-core 2.21.6). |
| sansible.ssmtp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29936976, 0.9.3387 debug, ansible-core 2.21.6). |
| tbaczynski.bind_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937042, 0.9.3387 debug, ansible-core 2.21.6). |
| tbaczynski.node_exporter | ✅ Clean (ubuntu, round29937037, 0.9.3387 debug, ansible-core 2.21.6). |
| vcc_caeit.squid | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937018, 0.9.3387 debug, ansible-core 2.21.6). |
| wcm_io_devops.jenkins_facts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937016, 0.9.3387 debug, ansible-core 2.21.6). |
| wcm_io_devops.jenkins_service | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937053, 0.9.3387 debug, ansible-core 2.21.6). |
| weareinteractive.docker_compose | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937019, 0.9.3387 debug, ansible-core 2.21.6). |
| weareinteractive.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937051, 0.9.3387 debug, ansible-core 2.21.6). |
| Comcast.pypi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937169, 0.9.3391 debug, ansible-core 2.21.6). |
| Oefenweb.rstudio_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937121, 0.9.3391 debug, ansible-core 2.21.6). |
| Rheinwerk.update_logrotate_config | ✅ Clean (ubuntu, round29937190, 0.9.3391 debug, ansible-core 2.21.6). |
| Tripwire.te_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937159, 0.9.3391 debug, ansible-core 2.21.6). |
| ableton.rustup_init | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937141, 0.9.3391 debug, ansible-core 2.21.6). |
| agmalpartida.sshkeys | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947008, 0.9.3577 debug, ansible-core 2.21.6). |
| andrewrothstein.anaconda | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937292, 0.9.3398 debug, ansible-core 2.21.6). |
| andrewrothstein.couchdb-cluster | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937136, 0.9.3391 debug, ansible-core 2.21.6). |
| andrewrothstein.curl | ✅ Clean (rocky, round29937125, 0.9.3391 debug, ansible-core 2.21.6). |
| andrewrothstein.docker-cleanup | ✅ Clean (rocky, round29938910, 0.9.3439 debug, ansible-core 2.21.6). |
| andrewrothstein.jaeger | ✅ Clean (ubuntu, round29937180, 0.9.3391 debug, ansible-core 2.21.6). |
| andrewrothstein.juicefs | ✅ Clean (ubuntu, round29937118, 0.9.3391 debug, ansible-core 2.21.6). |
| andrewrothstein.kafka | ✅ Clean (rocky, round29937195, 0.9.3391 debug, ansible-core 2.21.6). |
| andrewrothstein.kpack | ✅ Clean (ubuntu, round29937160, 0.9.3391 debug, ansible-core 2.21.6). |
| andrewrothstein.powershell | ✅ Clean (rocky, round29937185, 0.9.3391 debug, ansible-core 2.21.6). |
| andrewrothstein.r | ✅ Clean (rocky, round29937135, 0.9.3391 debug, ansible-core 2.21.6). |
| andrewrothstein.tea | ✅ Clean (ubuntu, round29937188, 0.9.3391 debug, ansible-core 2.21.6). |
| andrewrothstein.tigerbeetle | ✅ Clean (ubuntu, round29937146, 0.9.3391 debug, ansible-core 2.21.6). |
| andrewrothstein.tkn | ✅ Clean (rocky, round29937187, 0.9.3391 debug, ansible-core 2.21.6). |
| ansible-network.cloud_vpn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938909, 0.9.3439 debug, ansible-core 2.21.6). |
| appsilon.rstudio_connect | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960996, 0.9.3975 debug, ansible-core 2.21.6). |
| arillso.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937179, 0.9.3391 debug, ansible-core 2.21.6). |
| aruhier.systemd_networkd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937175, 0.9.3391 debug, ansible-core 2.21.6). |
| asg1612.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937116, 0.9.3391 debug, ansible-core 2.21.6). |
| ayltai.macos_setup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937221, 0.9.3391 debug, ansible-core 2.21.6). |
| bertvv.pxeserver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937170, 0.9.3391 debug, ansible-core 2.21.6). |
| btravouillon.clustershell | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937202, 0.9.3391 debug, ansible-core 2.21.6). |
| buluma.go | ✅ Clean (rocky, round29937131, 0.9.3391 debug, ansible-core 2.21.6). |
| buluma.haproxy | ✅ Clean (ubuntu, round29937168, 0.9.3391 debug, ansible-core 2.21.6). |
| ccdc.cpp_gui_dev_tools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937293, 0.9.3398 debug, ansible-core 2.21.6). |
| consensys.hyperledger_besu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937139, 0.9.3391 debug, ansible-core 2.21.6). |
| crazikpl.bind_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937142, 0.9.3391 debug, ansible-core 2.21.6). |
| crazikpl.node_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937144, 0.9.3391 debug, ansible-core 2.21.6). |
| crazikpl.pdns_exporter | ✅ Clean (rocky, round29960446, 0.9.3962 debug, ansible-core 2.21.6). |
| darkwizard242.goofys | ✅ Clean (rocky, round29937173, 0.9.3391 debug, ansible-core 2.21.6). |
| darkwizard242.lazydocker | ✅ Clean (ubuntu, round29937158, 0.9.3391 debug, ansible-core 2.21.6). |
| dborisov.java | ✅ Clean (rocky, round29937167, 0.9.3391 debug, ansible-core 2.21.6). |
| dev-sec.mysql-hardening | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937164, 0.9.3391 debug, ansible-core 2.21.6). |
| diodonfrost.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937186, 0.9.3391 debug, ansible-core 2.21.6). |
| diodonfrost.packer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937127, 0.9.3391 debug, ansible-core 2.21.6). |
| drwahl.roundcube | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938908, 0.9.3439 debug, ansible-core 2.21.6). |
| ecgalaxy.task | ✅ Clean (ubuntu, round29937140, 0.9.3391 debug, ansible-core 2.21.6). |
| enix.postgresql_replication | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937148, 0.9.3391 debug, ansible-core 2.21.6). |
| entercloudsuite.filesystem | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937163, 0.9.3391 debug, ansible-core 2.21.6). |
| f500.ufw | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937133, 0.9.3391 debug, ansible-core 2.21.6). |
| futurice.pip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937161, 0.9.3391 debug, ansible-core 2.21.6). |
| galaxyproject.gxadmin | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937192, 0.9.3391 debug, ansible-core 2.21.6). |
| geerlingguy.bad_judgement | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937130, 0.9.3391 debug, ansible-core 2.21.6). |
| giner.barman | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937191, 0.9.3391 debug, ansible-core 2.21.6). |
| giner.tfenv | ✅ Clean (ubuntu, round29937174, 0.9.3391 debug, ansible-core 2.21.6). |
| gsoft.azure_devops_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937184, 0.9.3391 debug, ansible-core 2.21.6). |
| hashbangcode.imagemagick | ✅ Clean (ubuntu, round29937128, 0.9.3391 debug, ansible-core 2.21.6). |
| idealista.mysql_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937134, 0.9.3391 debug, ansible-core 2.21.6). |
| idealista.prometheus_apache_exporter-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937138, 0.9.3391 debug, ansible-core 2.21.6). |
| jedimt.nvidia_container_toolkit | ✅ Clean (rocky, round29937183, 0.9.3391 debug, ansible-core 2.21.6). |
| jradtilbrook.pgbouncer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937157, 0.9.3391 debug, ansible-core 2.21.6). |
| jtyr.sudo | ✅ Clean (rocky, round29937181, 0.9.3391 debug, ansible-core 2.21.6). |
| konstruktoid.docker_rootless | ✅ Clean (ubuntu, round29937166, 0.9.3391 debug, ansible-core 2.21.6). |
| lifeofguenter.nullmailer | ✅ Clean (ubuntu, round29938907, 0.9.3439 debug, ansible-core 2.21.6). |
| lkiesow.dnf_autoupdate | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937178, 0.9.3391 debug, ansible-core 2.21.6). |
| maxim-nazarenko.zabbix-common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937149, 0.9.3391 debug, ansible-core 2.21.6). |
| mediapop.unarchive | ✅ Clean (ubuntu, round29937162, 0.9.3391 debug, ansible-core 2.21.6). |
| nephelaiio.centos_installer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937196, 0.9.3391 debug, ansible-core 2.21.6). |
| newrelic.newrelic_java_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937132, 0.9.3391 debug, ansible-core 2.21.6). |
| oasis_roles.molecule_docker_ci | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937129, 0.9.3391 debug, ansible-core 2.21.6). |
| oatakan.rhn | ✅ Clean (ubuntu, round29938911, 0.9.3439 debug, ansible-core 2.21.6). |
| ome.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937112, 0.9.3391 debug, ansible-core 2.21.6). |
| openmicroscopy.ice | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937211, 0.9.3391 debug, ansible-core 2.21.6). |
| openmicroscopy.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937143, 0.9.3391 debug, ansible-core 2.21.6). |
| ovirt.disaster-recovery | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937205, 0.9.3391 debug, ansible-core 2.21.6). |
| pluggero.nerdfonts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937207, 0.9.3391 debug, ansible-core 2.21.6). |
| pluggero.rustup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937123, 0.9.3391 debug, ansible-core 2.21.6). |
| ricsanfre.backup | ✅ Clean (rocky, round29937165, 0.9.3391 debug, ansible-core 2.21.6). |
| ricsanfre.fluentbit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937197, 0.9.3391 debug, ansible-core 2.21.6). |
| ricsanfre.iscsi_target | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937155, 0.9.3391 debug, ansible-core 2.21.6). |
| robertdebock.spamassassin | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937198, 0.9.3391 debug, ansible-core 2.21.6). |
| robertdebock.zabbix_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937176, 0.9.3391 debug, ansible-core 2.21.6). |
| roots.msmtp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937182, 0.9.3391 debug, ansible-core 2.21.6). |
| sansible.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937194, 0.9.3391 debug, ansible-core 2.21.6). |
| scicore.biomedit_transfers_tool | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937199, 0.9.3391 debug, ansible-core 2.21.6). |
| sebamontini.memcached | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937203, 0.9.3391 debug, ansible-core 2.21.6). |
| sebamontini.openresty | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937193, 0.9.3391 debug, ansible-core 2.21.6). |
| sebdanielsson.cloudflared | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937154, 0.9.3391 debug, ansible-core 2.21.6). |
| siamaksade.openshift_gogs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937119, 0.9.3391 debug, ansible-core 2.21.6). |
| siamaksade.openshift_sonatype_nexus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937200, 0.9.3391 debug, ansible-core 2.21.6). |
| siamaksade.openshift_workshopper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937209, 0.9.3391 debug, ansible-core 2.21.6). |
| sleighzy.kafka | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937291, 0.9.3398 debug, ansible-core 2.21.6). |
| stackhpc.stackhpc_prometheus_slurm_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961413, 0.9.3984 debug, ansible-core 2.21.6). |
| staticdev.python_developer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937177, 0.9.3391 debug, ansible-core 2.21.6). |
| stuvusIT.smartd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937210, 0.9.3391 debug, ansible-core 2.21.6). |
| stuvusIT.zfs-storage | ✅ Clean (ubuntu, round29964575, 0.9.4018 debug, ansible-core 2.21.6). |
| tbaczynski.blackbox_exporter | ✅ Clean (rocky, round29937145, 0.9.3391 debug, ansible-core 2.21.6). |
| thomaslorentsen.ansible-git-client | ✅ Clean (rocky, round29937115, 0.9.3391 debug, ansible-core 2.21.6). |
| thomaslorentsen.golang | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937126, 0.9.3391 debug, ansible-core 2.21.6). |
| thomaslorentsen.ssh-client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938906, 0.9.3439 debug, ansible-core 2.21.6). |
| thomaslorentsen.ssh-server | ✅ Clean (ubuntu, round29937122, 0.9.3391 debug, ansible-core 2.21.6). |
| thomaslorentsen.sudo | ✅ Clean (rocky, round29937117, 0.9.3391 debug, ansible-core 2.21.6). |
| torian.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937137, 0.9.3391 debug, ansible-core 2.21.6). |
| torian.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937201, 0.9.3391 debug, ansible-core 2.21.6). |
| torian.strongswan | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937171, 0.9.3391 debug, ansible-core 2.21.6). |
| usegalaxy_eu.apptainer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937153, 0.9.3391 debug, ansible-core 2.21.6). |
| weareinteractive.apache2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937151, 0.9.3391 debug, ansible-core 2.21.6). |
| 030.ansible_git_crypt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937369, 0.9.3398 debug, ansible-core 2.21.6). |
| Aisbergg.snapper | ✅ Clean (ubuntu, round29937339, 0.9.3398 debug, ansible-core 2.21.6). |
| IronicBadger.bash_aliases | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937330, 0.9.3398 debug, ansible-core 2.21.6). |
| MindPointGroup.ubuntu24_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937329, 0.9.3398 debug, ansible-core 2.21.6). |
| SimpliField.node | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937353, 0.9.3398 debug, ansible-core 2.21.6). |
| aalaesar.deploy_ssl_certificate | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941229, 0.9.3488 debug, ansible-core 2.21.6). |
| alvistack.podman | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939587, 0.9.3448 debug, ansible-core 2.21.6). |
| andrewrothstein.coder | ✅ Clean (ubuntu, round29937301, 0.9.3398 debug, ansible-core 2.21.6). |
| andrewrothstein.dragonfly2 | ✅ Clean (ubuntu, round29937343, 0.9.3398 debug, ansible-core 2.21.6). |
| andrewrothstein.kpt | ✅ Clean (rocky, round29937352, 0.9.3398 debug, ansible-core 2.21.6). |
| andrewrothstein.kubic | ✅ Clean (rocky, round29937344, 0.9.3398 debug, ansible-core 2.21.6). |
| andrewrothstein.podman | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937295, 0.9.3398 debug, ansible-core 2.21.6). |
| andrewrothstein.splunk_uf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946754, 0.9.3567 debug, ansible-core 2.21.6). |
| andrewrothstein.talos | ✅ Clean (rocky, round29937378, 0.9.3398 debug, ansible-core 2.21.6). |
| andrewrothstein.up | ✅ Clean (ubuntu, round29937307, 0.9.3398 debug, ansible-core 2.21.6). |
| asg1612.ansible-role-nfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937338, 0.9.3398 debug, ansible-core 2.21.6). |
| asg1612.gocd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937350, 0.9.3398 debug, ansible-core 2.21.6). |
| asg1612.oracle-java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937337, 0.9.3398 debug, ansible-core 2.21.6). |
| azavea.papertrail | ✅ Clean (ubuntu, round29937349, 0.9.3398 debug, ansible-core 2.21.6). |
| bbatsche.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937303, 0.9.3398 debug, ansible-core 2.21.6). |
| bcook254.adguardhome | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937320, 0.9.3398 debug, ansible-core 2.21.6). |
| buluma.aide | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937357, 0.9.3398 debug, ansible-core 2.21.6). |
| buluma.filesystem | ✅ Clean (ubuntu, round29937313, 0.9.3398 debug, ansible-core 2.21.6). |
| buluma.influxdb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937367, 0.9.3398 debug, ansible-core 2.21.6). |
| buluma.ntp | ✅ Clean (rocky, round29937362, 0.9.3398 debug, ansible-core 2.21.6). |
| buluma.rundeck | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937370, 0.9.3398 debug, ansible-core 2.21.6). |
| buluma.security | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937374, 0.9.3398 debug, ansible-core 2.21.6). |
| buluma.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937317, 0.9.3398 debug, ansible-core 2.21.6). |
| darkwizard242.jq | ✅ Clean (rocky, round29937328, 0.9.3398 debug, ansible-core 2.21.6). |
| deekayen.moltensalt | ✅ Clean (ubuntu, round29937299, 0.9.3398 debug, ansible-core 2.21.6). |
| deekayen_pgadmin4 | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29937334, 0.9.3398 debug, ansible-core 2.21.6). |
| do1jlr.gitea | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937318, 0.9.3398 debug, ansible-core 2.21.6). |
| dsegurag.coredns | ❌ Divergent (ubuntu, round29942412, 0.9.3513 debug, ansible-core 2.21.6). |
| ecgalaxy.java_openjdk | ✅ Clean (ubuntu, round29937305, 0.9.3398 debug, ansible-core 2.21.6). |
| eduardolmedeiros.azcopy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937308, 0.9.3398 debug, ansible-core 2.21.6). |
| entanet_devops.php | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937375, 0.9.3398 debug, ansible-core 2.21.6). |
| entanet_devops.php_7_3_ppa | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937331, 0.9.3398 debug, ansible-core 2.21.6). |
| entercloudsuite.consul-template | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937322, 0.9.3398 debug, ansible-core 2.21.6). |
| entercloudsuite.mysql-innobackupex | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937312, 0.9.3398 debug, ansible-core 2.21.6). |
| ezamriy.grub_no_splashimage | ✅ Clean (ubuntu, round29937379, 0.9.3398 debug, ansible-core 2.21.6). |
| fiaasco.borgbackup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937345, 0.9.3398 debug, ansible-core 2.21.6). |
| galaxyproject.proftpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937348, 0.9.3398 debug, ansible-core 2.21.6). |
| gantsign.pyenv | ✅ Clean (rocky, round29937304, 0.9.3398 debug, ansible-core 2.21.6). |
| geerlingguy.repo-dotdeb | ✅ Clean (rocky, round29941230, 0.9.3488 debug, ansible-core 2.21.6). |
| gronke.dhparam | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937323, 0.9.3398 debug, ansible-core 2.21.6). |
| grycap_kubernetes | ❌ TF_APPLY_FAILED (ubuntu, round29937390, 0.9.3398 debug, ansible-core 2.21.6). |
| grycap.ssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937336, 0.9.3398 debug, ansible-core 2.21.6). |
| idealista.apache_httpd-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937302, 0.9.3398 debug, ansible-core 2.21.6). |
| idealista.goreplay_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937368, 0.9.3398 debug, ansible-core 2.21.6). |
| indigo-dc.os_users | ✅ Clean (rocky, round29937364, 0.9.3398 debug, ansible-core 2.21.6). |
| jsecchiero.mysql-innobackupex | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937326, 0.9.3398 debug, ansible-core 2.21.6). |
| jtyr.ulimit | ✅ Clean (ubuntu, round29937341, 0.9.3398 debug, ansible-core 2.21.6). |
| lrk.flyway | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937310, 0.9.3398 debug, ansible-core 2.21.6). |
| lyr.elasticsearch_exporter | ✅ Clean (ubuntu, round29937333, 0.9.3398 debug, ansible-core 2.21.6). |
| mrlesmithjr.apache2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937316, 0.9.3398 debug, ansible-core 2.21.6). |
| mrlesmithjr.influxdb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941231, 0.9.3488 debug, ansible-core 2.21.6). |
| mrlesmithjr.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937311, 0.9.3398 debug, ansible-core 2.21.6). |
| mrlesmithjr.prometheus-node-exporter | ✅ Clean (ubuntu, round29937355, 0.9.3398 debug, ansible-core 2.21.6). |
| nephelaiio.mongodb_repo | ✅ Clean (rocky, round29937380, 0.9.3398 debug, ansible-core 2.21.6). |
| nvjacobo.caddy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937360, 0.9.3398 debug, ansible-core 2.21.6). |
| oatakan.rhel_upgrade | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937381, 0.9.3398 debug, ansible-core 2.21.6). |
| ome.logrotate | ✅ Clean (rocky, round29937346, 0.9.3398 debug, ansible-core 2.21.6). |
| openmicroscopy.lvm-partition | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937361, 0.9.3398 debug, ansible-core 2.21.6). |
| openmicroscopy.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937321, 0.9.3398 debug, ansible-core 2.21.6). |
| openmicroscopy.omero-common | ✅ Clean (ubuntu, round29937371, 0.9.3398 debug, ansible-core 2.21.6). |
| openmicroscopy.omero-python-deps | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937297, 0.9.3398 debug, ansible-core 2.21.6). |
| outwire.restic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937324, 0.9.3398 debug, ansible-core 2.21.6). |
| ovirt.v2v-conversion-host | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937298, 0.9.3398 debug, ansible-core 2.21.6). |
| peschmae.nextcloud | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937365, 0.9.3398 debug, ansible-core 2.21.6). |
| peschmae.postgresql_backup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937366, 0.9.3398 debug, ansible-core 2.21.6). |
| pluggero.common_pkgs | ✅ Clean (ubuntu, round29937373, 0.9.3398 debug, ansible-core 2.21.6). |
| pluggero.user_setup | ✅ Clean (ubuntu, round29937377, 0.9.3398 debug, ansible-core 2.21.6). |
| rembik.bootstrap | ✅ Clean (ubuntu, round29937325, 0.9.3398 debug, ansible-core 2.21.6). |
| ricsanfre.vault | ✅ Clean (rocky, round29937358, 0.9.3398 debug, ansible-core 2.21.6). |
| robertdebock.gnome | ✅ Clean (ubuntu, round29946915, 0.9.3577 debug, ansible-core 2.21.6). |
| robertdebock.ruby | ✅ Clean (ubuntu, round29937351, 0.9.3398 debug, ansible-core 2.21.6). |
| robertdebock.vault_initialize | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937376, 0.9.3398 debug, ansible-core 2.21.6). |
| rossmcdonald.influxdb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937315, 0.9.3398 debug, ansible-core 2.21.6). |
| sansible.kafka | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937327, 0.9.3398 debug, ansible-core 2.21.6). |
| sansible.rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937359, 0.9.3398 debug, ansible-core 2.21.6). |
| sansible.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937332, 0.9.3398 debug, ansible-core 2.21.6). |
| sgaunet.gh_role_installer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937340, 0.9.3398 debug, ansible-core 2.21.6). |
| siamaksade.openshift_common_facts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937356, 0.9.3398 debug, ansible-core 2.21.6). |
| simoncaron.pve_acme | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937288, 0.9.3398 debug, ansible-core 2.21.6). |
| slapper.ansible_victoriametrics_cluster_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937342, 0.9.3398 debug, ansible-core 2.21.6). |
| stackbuilders.sb-debian-base | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937314, 0.9.3398 debug, ansible-core 2.21.6). |
| uchida.miniconda | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937309, 0.9.3398 debug, ansible-core 2.21.6). |
| usegalaxy_eu.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937296, 0.9.3398 debug, ansible-core 2.21.6). |
| usegalaxy_eu.galaxy_systemd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937300, 0.9.3398 debug, ansible-core 2.21.6). |
| victorock.paloalto_panos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937363, 0.9.3398 debug, ansible-core 2.21.6). |
| vmware.coreos-bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937347, 0.9.3398 debug, ansible-core 2.21.6). |
| weaselkeeper.logging | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937294, 0.9.3398 debug, ansible-core 2.21.6). |
| yabusygin.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937354, 0.9.3398 debug, ansible-core 2.21.6). |
| Lusitaniae.prometheus-exporter-installer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941235, 0.9.3488 debug, ansible-core 2.21.6). |
| Oefenweb.memcached | ✅ Clean (ubuntu, round29960801, 0.9.3971 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel7_pci_dss | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937498, 0.9.3404 debug, ansible-core 2.21.6). |
| Rheinwerk.update_mongos_config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937485, 0.9.3404 debug, ansible-core 2.21.6). |
| RocketChat.Server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937471, 0.9.3404 debug, ansible-core 2.21.6). |
| Stouts.rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937500, 0.9.3404 debug, ansible-core 2.21.6). |
| andrelohmann.nodesource | ✅ Clean (ubuntu, round29937536, 0.9.3404 debug, ansible-core 2.21.6). |
| andrelohmann.wkhtmltopdf | ✅ Clean (ubuntu, round29937496, 0.9.3404 debug, ansible-core 2.21.6). |
| andrewrothstein.python | ✅ Clean (rocky, round29937513, 0.9.3404 debug, ansible-core 2.21.6). |
| andrewsomething.do-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937501, 0.9.3404 debug, ansible-core 2.21.6). |
| antoiner77.caddy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937488, 0.9.3404 debug, ansible-core 2.21.6). |
| austincloudguru.splunk_forwarder | ✅ Clean (rocky, round29937475, 0.9.3404 debug, ansible-core 2.21.6). |
| azavea.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937528, 0.9.3404 debug, ansible-core 2.21.6). |
| bsmeding.docker | ✅ Clean (ubuntu, round29937542, 0.9.3404 debug, ansible-core 2.21.6). |
| buluma.ansible | ✅ Clean (rocky, round29937525, 0.9.3404 debug, ansible-core 2.21.6). |
| buluma.centos_base | ✅ Clean (rocky, round29937467, 0.9.3404 debug, ansible-core 2.21.6). |
| buluma.diskspace | ✅ Clean (ubuntu, round29937534, 0.9.3404 debug, ansible-core 2.21.6). |
| buluma.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937529, 0.9.3404 debug, ansible-core 2.21.6). |
| buluma.investigate | ✅ Clean (ubuntu, round29937504, 0.9.3404 debug, ansible-core 2.21.6). |
| buluma.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937468, 0.9.3404 debug, ansible-core 2.21.6). |
| buluma.moodle | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937535, 0.9.3404 debug, ansible-core 2.21.6). |
| buluma.storage | ✅ Clean (rocky, round29937515, 0.9.3404 debug, ansible-core 2.21.6). |
| claranet.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960702, 0.9.3967 debug, ansible-core 2.21.6). |
| cloudtooling.logging | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937481, 0.9.3404 debug, ansible-core 2.21.6). |
| compscidr.lapce | ✅ Clean (ubuntu, round29937518, 0.9.3404 debug, ansible-core 2.21.6). |
| crazikpl.awx_deploy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937540, 0.9.3404 debug, ansible-core 2.21.6). |
| crazikpl.logging | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937541, 0.9.3404 debug, ansible-core 2.21.6). |
| darkwizard242.go | ✅ Clean (rocky, round29937487, 0.9.3404 debug, ansible-core 2.21.6). |
| devoinc.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937505, 0.9.3404 debug, ansible-core 2.21.6). |
| devoinc.sysctl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937469, 0.9.3404 debug, ansible-core 2.21.6). |
| diogenxs.ansible_role_loki | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937530, 0.9.3404 debug, ansible-core 2.21.6). |
| ecgalaxy.containers_toolbox | ✅ Clean (ubuntu, round29937482, 0.9.3404 debug, ansible-core 2.21.6). |
| ewypych.ansible_template | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957521, 0.9.3919 debug, ansible-core 2.21.6). |
| gabops.papertrail | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937497, 0.9.3404 debug, ansible-core 2.21.6). |
| geerlingguy.munin | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937557, 0.9.3404 debug, ansible-core 2.21.6). |
| githubixx.iscsi_target | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937489, 0.9.3404 debug, ansible-core 2.21.6). |
| hadret.rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937477, 0.9.3404 debug, ansible-core 2.21.6). |
| hifis.gitlab_runner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937491, 0.9.3404 debug, ansible-core 2.21.6). |
| humio.java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937495, 0.9.3404 debug, ansible-core 2.21.6). |
| humio.server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937548, 0.9.3404 debug, ansible-core 2.21.6). |
| idealista.apache_exporter-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937507, 0.9.3404 debug, ansible-core 2.21.6). |
| idealista.nginx-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937466, 0.9.3404 debug, ansible-core 2.21.6). |
| indigo-dc.zabbix-agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937464, 0.9.3404 debug, ansible-core 2.21.6). |
| inmotionhosting.wordpress_ultrastack | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937476, 0.9.3404 debug, ansible-core 2.21.6). |
| jasonheecs.digitalocean | ❌ Divergent - issue #2248 (ubuntu, round29937567, 0.9.3404 debug, ansible-core 2.21.6). |
| kakawait.cntlm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937508, 0.9.3404 debug, ansible-core 2.21.6). |
| kbrebanov.java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937547, 0.9.3404 debug, ansible-core 2.21.6). |
| kibatic.traefik | ✅ Clean (ubuntu, round29937510, 0.9.3404 debug, ansible-core 2.21.6). |
| lafranceinsoumise.backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937516, 0.9.3404 debug, ansible-core 2.21.6). |
| lexa-uw.nginx-configuration | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937539, 0.9.3404 debug, ansible-core 2.21.6). |
| lfit.docker-install | ✅ Clean (ubuntu, round29937514, 0.9.3404 debug, ansible-core 2.21.6). |
| lfit.haveged-install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937519, 0.9.3404 debug, ansible-core 2.21.6). |
| lfit.java-install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937555, 0.9.3404 debug, ansible-core 2.21.6). |
| lfit.lf-dev-libs | ✅ Clean (ubuntu, round29937520, 0.9.3404 debug, ansible-core 2.21.6). |
| lfit.lf-recommended-tools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937521, 0.9.3404 debug, ansible-core 2.21.6). |
| lfit.mono-install | ✅ Clean (ubuntu, round29937472, 0.9.3404 debug, ansible-core 2.21.6). |
| lfit.packer-install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937553, 0.9.3404 debug, ansible-core 2.21.6). |
| lfit.protobuf-install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937526, 0.9.3404 debug, ansible-core 2.21.6). |
| lfit.python-install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941237, 0.9.3488 debug, ansible-core 2.21.6). |
| lfit.system-update | ✅ Clean (rocky, round29941236, 0.9.3488 debug, ansible-core 2.21.6). |
| logdna.logdna | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937554, 0.9.3404 debug, ansible-core 2.21.6). |
| marcinpraczko.hello_world | ✅ Clean (ubuntu, round29937506, 0.9.3404 debug, ansible-core 2.21.6). |
| markosamuli.gcloud | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937551, 0.9.3404 debug, ansible-core 2.21.6). |
| maxlareo.rkhunter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937479, 0.9.3404 debug, ansible-core 2.21.6). |
| mesaguy.hashicorp | ✅ Clean (ubuntu, round29937524, 0.9.3404 debug, ansible-core 2.21.6). |
| mila.infiniband | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937499, 0.9.3404 debug, ansible-core 2.21.6). |
| mrlesmithjr.etc-hosts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941233, 0.9.3488 debug, ansible-core 2.21.6). |
| mullholland.motd | ✅ Clean (ubuntu, round29937486, 0.9.3404 debug, ansible-core 2.21.6). |
| mychiara.wp-cli | ✅ Clean (rocky, round29937511, 0.9.3404 debug, ansible-core 2.21.6). |
| nl2go.hetzner_vswitch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937483, 0.9.3404 debug, ansible-core 2.21.6). |
| oasis_roles.ocp_pull_secrets | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937531, 0.9.3404 debug, ansible-core 2.21.6). |
| ome.nfs_share | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937492, 0.9.3404 debug, ansible-core 2.21.6). |
| openmicroscopy.java | ✅ Clean (rocky, round29937545, 0.9.3404 debug, ansible-core 2.21.6). |
| penguineer.dehydrated_cron | ✅ Clean (rocky, round29937523, 0.9.3404 debug, ansible-core 2.21.6). |
| penguineer.flipper_zero_desktop | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937549, 0.9.3404 debug, ansible-core 2.21.6). |
| ppst0.dotnet | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937502, 0.9.3404 debug, ansible-core 2.21.6). |
| riemers_ansible-gitlab-runner | ❌ TF_APPLY_FAILED (ubuntu, round29937463, 0.9.3404 debug, ansible-core 2.21.6). |
| robertdebock.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937503, 0.9.3404 debug, ansible-core 2.21.6). |
| robertdebock.collabora_online | ✅ Clean (ubuntu, round29937480, 0.9.3404 debug, ansible-core 2.21.6). |
| sansible.golang | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937543, 0.9.3404 debug, ansible-core 2.21.6). |
| sansible.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937465, 0.9.3404 debug, ansible-core 2.21.6). |
| shibumi.systemd-conf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937533, 0.9.3404 debug, ansible-core 2.21.6). |
| siamaksade.openshift_coolstore | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937544, 0.9.3404 debug, ansible-core 2.21.6). |
| siamaksade.openshift_jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937493, 0.9.3404 debug, ansible-core 2.21.6). |
| simoncaron.nut | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937473, 0.9.3404 debug, ansible-core 2.21.6). |
| spk83.add-user | ✅ Clean (ubuntu, round29937490, 0.9.3404 debug, ansible-core 2.21.6). |
| spk83.kill-supervisor-eventlistener | ✅ Clean (rocky, round29937537, 0.9.3404 debug, ansible-core 2.21.6). |
| spk83.supervisord-eventlistener | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937532, 0.9.3404 debug, ansible-core 2.21.6). |
| tecnativa_docker | ❌ TF_APPLY_FAILED (ubuntu, round29937470, 0.9.3404 debug, ansible-core 2.21.6). |
| terentev-mn.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937517, 0.9.3404 debug, ansible-core 2.21.6). |
| timorunge.freeipa_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941234, 0.9.3488 debug, ansible-core 2.21.6). |
| timorunge.freeipa_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937474, 0.9.3404 debug, ansible-core 2.21.6). |
| wittdennis.kubeadm_join | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29937527, 0.9.3404 debug, ansible-core 2.21.6). |
| wittdennis.kubernetes_node_drain | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937550, 0.9.3404 debug, ansible-core 2.21.6). |
| wittdennis.kubernetes_node_uncordon | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937546, 0.9.3404 debug, ansible-core 2.21.6). |
| wittdennis.pause | ✅ Clean (ubuntu, round29937552, 0.9.3404 debug, ansible-core 2.21.6). |
| wunzeco.elasticsearch-curator | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29937556, 0.9.3404 debug, ansible-core 2.21.6). |
| zaxos.docker-ce-ansible-role | ✅ Clean (ubuntu, round29937484, 0.9.3404 debug, ansible-core 2.21.6). |
| Asymmetrik.nifi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938158, 0.9.3414 debug, ansible-core 2.21.6). |
| ChristopherDavenport.universal-java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938108, 0.9.3414 debug, ansible-core 2.21.6). |
| Duologic.sentry | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938141, 0.9.3414 debug, ansible-core 2.21.6). |
| FloeDesignTechnologies.exim4 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938164, 0.9.3414 debug, ansible-core 2.21.6). |
| IronicBadger.docker_compose_generator | ✅ Clean (ubuntu, round29938125, 0.9.3414 debug, ansible-core 2.21.6). |
| accelize.xilinx_xrt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938160, 0.9.3414 debug, ansible-core 2.21.6). |
| andrewrothstein.docker-machine | ✅ Clean (ubuntu, round29938123, 0.9.3414 debug, ansible-core 2.21.6). |
| andrewrothstein.doppler | ✅ Clean (rocky, round29938168, 0.9.3414 debug, ansible-core 2.21.6). |
| andrewrothstein.htpasswd_deps | ✅ Clean (rocky, round29938128, 0.9.3414 debug, ansible-core 2.21.6). |
| andrewrothstein.jfrogcli | ✅ Clean (rocky, round29938172, 0.9.3414 debug, ansible-core 2.21.6). |
| andrewrothstein.krew | ✅ Clean (ubuntu, round29938105, 0.9.3414 debug, ansible-core 2.21.6). |
| andrewrothstein.mkcert | ✅ Clean (rocky, round29938142, 0.9.3414 debug, ansible-core 2.21.6). |
| andrewrothstein.vagrant | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938102, 0.9.3414 debug, ansible-core 2.21.6). |
| aosmialowski.swapfile | ✅ Clean (rocky, round29938130, 0.9.3414 debug, ansible-core 2.21.6). |
| arknoll.firefox | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938166, 0.9.3414 debug, ansible-core 2.21.6). |
| artem_shestakov.fluentbit | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938155, 0.9.3414 debug, ansible-core 2.21.6). |
| azavea.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938152, 0.9.3414 debug, ansible-core 2.21.6). |
| bdellegrazie.nginx_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938136, 0.9.3414 debug, ansible-core 2.21.6). |
| bitintheskud.ansible-role-ecs-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939935, 0.9.3458 debug, ansible-core 2.21.6). |
| bodsch.k0s | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938143, 0.9.3414 debug, ansible-core 2.21.6). |
| bodsch.mariadb | ❌ Divergent - issue #2262 (ubuntu, round29938167, 0.9.3414 debug, ansible-core 2.21.6). |
| bodsch.syslog_ng | ❌ Divergent - issue #2263 (ubuntu, round29938129, 0.9.3414 debug, ansible-core 2.21.6). |
| bradfordwagner.go-releaser-install | ✅ Clean (ubuntu, round29938151, 0.9.3414 debug, ansible-core 2.21.6). |
| btravouillon.ifupdown | ✅ Clean (ubuntu, round29938137, 0.9.3414 debug, ansible-core 2.21.6). |
| buluma.auto_update | ✅ Clean (ubuntu, round29938121, 0.9.3414 debug, ansible-core 2.21.6). |
| buluma.ca | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938148, 0.9.3414 debug, ansible-core 2.21.6). |
| buluma.metricbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938115, 0.9.3414 debug, ansible-core 2.21.6). |
| buluma.openvpn | ✅ Clean (ubuntu, round29938097, 0.9.3414 debug, ansible-core 2.21.6). |
| buluma.snmpd | ✅ Clean (ubuntu, round29938107, 0.9.3414 debug, ansible-core 2.21.6). |
| buluma.vagrant | ✅ Clean (rocky, round29938180, 0.9.3414 debug, ansible-core 2.21.6). |
| buluma.vault | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938109, 0.9.3414 debug, ansible-core 2.21.6). |
| calidaedev.authorized_keys | ✅ Clean (rocky, round29938184, 0.9.3414 debug, ansible-core 2.21.6). |
| claranet.log4shell | ✅ Clean (ubuntu, round29964894, 0.9.4025 debug, ansible-core 2.21.6). |
| darkwizard242.terraform | ✅ Clean (ubuntu, round29938165, 0.9.3414 debug, ansible-core 2.21.6). |
| deekayen.sadpuppet | ✅ Clean (rocky, round29938120, 0.9.3414 debug, ansible-core 2.21.6). |
| dwcramer.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938118, 0.9.3414 debug, ansible-core 2.21.6). |
| escalate.swap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938098, 0.9.3414 debug, ansible-core 2.21.6). |
| ezamriy_vbox_guest | ❌ TF_INIT_FAILED (ubuntu, round29941239, 0.9.3488 debug, ansible-core 2.21.6). |
| gabops.repo_epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938171, 0.9.3414 debug, ansible-core 2.21.6). |
| gantsign.ansible-role-golang | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938163, 0.9.3414 debug, ansible-core 2.21.6). |
| geerlingguy.packer_rhel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938179, 0.9.3414 debug, ansible-core 2.21.6). |
| geerlingguy.phpmyadmin | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938117, 0.9.3414 debug, ansible-core 2.21.6). |
| gibbs.update_motd | ✅ Clean (rocky, round29938156, 0.9.3414 debug, ansible-core 2.21.6). |
| humio.kafka | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938147, 0.9.3414 debug, ansible-core 2.21.6). |
| jedimt.network_setup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948811, 0.9.3600 debug, ansible-core 2.21.6). |
| jeffwidman.yum-cron | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938177, 0.9.3414 debug, ansible-core 2.21.6). |
| jtyr.yumrepo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939934, 0.9.3458 debug, ansible-core 2.21.6). |
| lean_delivery.hybris_deploy_artifacts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938099, 0.9.3414 debug, ansible-core 2.21.6). |
| lean_delivery.weblogic | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938149, 0.9.3414 debug, ansible-core 2.21.6). |
| lfit.shellcheck-install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938124, 0.9.3414 debug, ansible-core 2.21.6). |
| lrk.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938127, 0.9.3414 debug, ansible-core 2.21.6). |
| macunha1.github_actions_runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938111, 0.9.3414 debug, ansible-core 2.21.6). |
| manala.beanstalkd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938110, 0.9.3414 debug, ansible-core 2.21.6). |
| manala.files | ✅ Clean (rocky, round29938176, 0.9.3414 debug, ansible-core 2.21.6). |
| manala.make | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938144, 0.9.3414 debug, ansible-core 2.21.6). |
| micalexander.dmux | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938192, 0.9.3414 debug, ansible-core 2.21.6). |
| mrlesmithjr.nfs-client | ✅ Clean (rocky, round29938100, 0.9.3414 debug, ansible-core 2.21.6). |
| mullholland.os_updates | ✅ Clean (ubuntu, round29938131, 0.9.3414 debug, ansible-core 2.21.6). |
| mullholland.repository_elrepo | ✅ Clean (ubuntu, round29938133, 0.9.3414 debug, ansible-core 2.21.6). |
| narutox900.prometheus_apache_exporter_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938145, 0.9.3414 debug, ansible-core 2.21.6). |
| oasis_roles.molecule_openstack_ci | ⚠ only a community module krikri does not track differs (ubuntu, round29938161, 0.9.3414 debug, ansible-core 2.21.6). |
| ol3d.pikvm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938140, 0.9.3414 debug, ansible-core 2.21.6). |
| ome.analysis_tools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938157, 0.9.3414 debug, ansible-core 2.21.6). |
| ome.anonymous_ftp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938162, 0.9.3414 debug, ansible-core 2.21.6). |
| ome.docker_tools | ✅ Clean (rocky, round29938170, 0.9.3414 debug, ansible-core 2.21.6). |
| ome.hosts_populate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938174, 0.9.3414 debug, ansible-core 2.21.6). |
| ome.local_accounts | ✅ Clean (rocky, round29938178, 0.9.3414 debug, ansible-core 2.21.6). |
| ome.network_cloud_interfaces | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938181, 0.9.3414 debug, ansible-core 2.21.6). |
| openmicroscopy.omego | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938103, 0.9.3414 debug, ansible-core 2.21.6). |
| ovirt.hosted_engine_setup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938119, 0.9.3414 debug, ansible-core 2.21.6). |
| redhat_sap.sap_hana_deployment | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938113, 0.9.3414 debug, ansible-core 2.21.6). |
| redhat_sap.sap_s4hana_deployment | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939936, 0.9.3458 debug, ansible-core 2.21.6). |
| riponbanik.ansible_role_aws_cloudwatch_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938196, 0.9.3420 debug, ansible-core 2.21.6). |
| robertdebock.environment | ✅ Clean (ubuntu, round29938175, 0.9.3414 debug, ansible-core 2.21.6). |
| robertdebock.swap | ✅ Clean (rocky, round29938122, 0.9.3414 debug, ansible-core 2.21.6). |
| sansible.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938150, 0.9.3414 debug, ansible-core 2.21.6). |
| sansible.security_hardening | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938116, 0.9.3414 debug, ansible-core 2.21.6). |
| siamaksade.openshift_eclipse_che | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938153, 0.9.3414 debug, ansible-core 2.21.6). |
| simoncaron.pve_addons | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938094, 0.9.3414 debug, ansible-core 2.21.6). |
| stackhpc.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938114, 0.9.3414 debug, ansible-core 2.21.6). |
| systemli.sshd | ✅ Clean (ubuntu, round29938135, 0.9.3414 debug, ansible-core 2.21.6). |
| tenantcloud.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938159, 0.9.3414 debug, ansible-core 2.21.6). |
| thiagoalmeidasa.aws_ecr_credential_helper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938112, 0.9.3414 debug, ansible-core 2.21.6). |
| tigattack.immich_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938139, 0.9.3414 debug, ansible-core 2.21.6). |
| torian.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938173, 0.9.3414 debug, ansible-core 2.21.6). |
| tulibraries.ansible_role_networking | ✅ Clean (rocky, round29938146, 0.9.3414 debug, ansible-core 2.21.6). |
| wcm_io_devops.apache_service | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938183, 0.9.3414 debug, ansible-core 2.21.6). |
| wittdennis.install_kubernetes_component | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938101, 0.9.3414 debug, ansible-core 2.21.6). |
| wittdennis.kubeadm_upgrade | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938104, 0.9.3414 debug, ansible-core 2.21.6). |
| wittdennis.kubernetes_prepare_node | ✅ Clean (rocky, round29938106, 0.9.3414 debug, ansible-core 2.21.6). |
| wittdennis.wireguard_ui | ✅ Clean (rocky, round29938154, 0.9.3414 debug, ansible-core 2.21.6). |
| wtanaka.gcloud_sdk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938182, 0.9.3414 debug, ansible-core 2.21.6). |
| CTL-Fed-Security.ansible_ipaserver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938285, 0.9.3420 debug, ansible-core 2.21.6). |
| IFB.glusterfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938265, 0.9.3420 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel9_cis_server_l1 | ✅ Clean (rocky, round29946918, 0.9.3577 debug, ansible-core 2.21.6). |
| Rheinwerk.install_cd_build_artifacts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938256, 0.9.3420 debug, ansible-core 2.21.6). |
| Rheinwerk.unix_users | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938255, 0.9.3420 debug, ansible-core 2.21.6). |
| agoloncser.git | ✅ Clean (ubuntu, round29938231, 0.9.3420 debug, ansible-core 2.21.6). |
| andrewrothstein.hadoop | ✅ Clean (rocky, round29938278, 0.9.3420 debug, ansible-core 2.21.6). |
| andrewrothstein.openshift-origin-client-tools | ✅ Clean (rocky, round29938276, 0.9.3420 debug, ansible-core 2.21.6). |
| andrewrothstein.proxify | ✅ Clean (ubuntu, round29938213, 0.9.3420 debug, ansible-core 2.21.6). |
| appsilon.rstudio_package_manager | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938270, 0.9.3420 debug, ansible-core 2.21.6). |
| azavea.gunicorn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938244, 0.9.3420 debug, ansible-core 2.21.6). |
| azavea.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938208, 0.9.3420 debug, ansible-core 2.21.6). |
| azavea.nodejs | ✅ Clean (rocky, round29938280, 0.9.3420 debug, ansible-core 2.21.6). |
| batfish.base | ✅ Clean (ubuntu, round29938267, 0.9.3420 debug, ansible-core 2.21.6). |
| bennoislost.n98-magerun | ✅ Clean (rocky, round29938248, 0.9.3420 debug, ansible-core 2.21.6). |
| bodsch.apparmor | ✅ Clean (ubuntu, round29938225, 0.9.3420 debug, ansible-core 2.21.6). |
| buluma.anaconda | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938252, 0.9.3420 debug, ansible-core 2.21.6). |
| buluma.atom | ✅ Clean (ubuntu, round29938247, 0.9.3420 debug, ansible-core 2.21.6). |
| buluma.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938287, 0.9.3420 debug, ansible-core 2.21.6). |
| buluma.collectd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938272, 0.9.3420 debug, ansible-core 2.21.6). |
| buluma.environment | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938200, 0.9.3420 debug, ansible-core 2.21.6). |
| buluma.owncloud | ✅ Clean (rocky, round29940285, 0.9.3469 debug, ansible-core 2.21.6). |
| buluma.spamassassin | ✅ Clean (rocky, round29938292, 0.9.3420 debug, ansible-core 2.21.6). |
| buluma.turn | ✅ Clean (ubuntu, round29938199, 0.9.3420 debug, ansible-core 2.21.6). |
| buluma.victoriametrics | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940286, 0.9.3469 debug, ansible-core 2.21.6). |
| buluma.zabbix_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938234, 0.9.3420 debug, ansible-core 2.21.6). |
| cimon-io.postgresql-client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938254, 0.9.3420 debug, ansible-core 2.21.6). |
| coglinev3.ansible_python | ✅ Clean (rocky, round29938290, 0.9.3420 debug, ansible-core 2.21.6). |
| coglinev3_veracrypt | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29964982, 0.9.4026 debug, ansible-core 2.21.6). |
| consensys.web3signer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938204, 0.9.3420 debug, ansible-core 2.21.6). |
| couchbaselabs.couchbase_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938274, 0.9.3420 debug, ansible-core 2.21.6). |
| dotstrap.xcode | ✅ Clean (rocky, round29942126, 0.9.3508 debug, ansible-core 2.21.6). |
| enix.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938288, 0.9.3420 debug, ansible-core 2.21.6). |
| entanet_devops.ansible_role_php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938216, 0.9.3420 debug, ansible-core 2.21.6). |
| estenrye.cis_ubuntu_2004 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938221, 0.9.3420 debug, ansible-core 2.21.6). |
| gantsign.sdkman | ✅ Clean (ubuntu, round29938263, 0.9.3420 debug, ansible-core 2.21.6). |
| grycap.im | ✅ Clean (ubuntu, round29938219, 0.9.3420 debug, ansible-core 2.21.6). |
| grycap.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938232, 0.9.3420 debug, ansible-core 2.21.6). |
| heytrav.packer | ✅ Clean (rocky, round29938250, 0.9.3420 debug, ansible-core 2.21.6). |
| hwwilliams.logwatch | ✅ Clean (rocky, round29938224, 0.9.3420 debug, ansible-core 2.21.6). |
| ikke_t.awx_pod | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938209, 0.9.3420 debug, ansible-core 2.21.6). |
| infOpen.openjdk-jre | ✅ Clean (ubuntu, round29938229, 0.9.3420 debug, ansible-core 2.21.6). |
| influxdata.kapacitor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938286, 0.9.3420 debug, ansible-core 2.21.6). |
| infothrill.rpi_boot_config | ✅ Clean (ubuntu, round29938201, 0.9.3420 debug, ansible-core 2.21.6). |
| instana.instana-agent-ansible | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938271, 0.9.3420 debug, ansible-core 2.21.6). |
| jaredhocutt.jetbrains_toolbox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938273, 0.9.3420 debug, ansible-core 2.21.6). |
| jindrichskupa.ansible_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938257, 0.9.3420 debug, ansible-core 2.21.6). |
| jonaspammer.checkmk_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938269, 0.9.3420 debug, ansible-core 2.21.6). |
| jtprogru.install_atop | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938226, 0.9.3420 debug, ansible-core 2.21.6). |
| juju4.falco | ✅ Clean (rocky, round29938194, 0.9.3420 debug, ansible-core 2.21.6). |
| kbrebanov.squid | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938242, 0.9.3420 debug, ansible-core 2.21.6). |
| kosssi.gitconfig | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938238, 0.9.3420 debug, ansible-core 2.21.6). |
| kostiantyn-nemchenko.patroni | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938233, 0.9.3420 debug, ansible-core 2.21.6). |
| lfit.puppet-install | ✅ Clean (rocky, round29938210, 0.9.3420 debug, ansible-core 2.21.6). |
| lfit.sysstat-install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938214, 0.9.3420 debug, ansible-core 2.21.6). |
| lifeofguenter.reset-locale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938218, 0.9.3420 debug, ansible-core 2.21.6). |
| lrk.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938235, 0.9.3420 debug, ansible-core 2.21.6). |
| mackerelio.mackerel-agent | ✅ Clean (rocky, round29961101, 0.9.3975 debug, ansible-core 2.21.6). |
| manala.proftpd | ✅ Clean (ubuntu, round29938253, 0.9.3420 debug, ansible-core 2.21.6). |
| maricaantonacci.security | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938246, 0.9.3420 debug, ansible-core 2.21.6). |
| mats116.php5-fpm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938302, 0.9.3420 debug, ansible-core 2.21.6). |
| mattgeddes.libvirt_kvm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938261, 0.9.3420 debug, ansible-core 2.21.6). |
| metno.chrony | ✅ Clean (ubuntu, round29940282, 0.9.3469 debug, ansible-core 2.21.6). |
| mgodlewski.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938198, 0.9.3420 debug, ansible-core 2.21.6). |
| micxer.docker_compose_homestack | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938275, 0.9.3420 debug, ansible-core 2.21.6). |
| micxer.zfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938282, 0.9.3420 debug, ansible-core 2.21.6). |
| mtlynch.ustreamer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938220, 0.9.3420 debug, ansible-core 2.21.6). |
| nephelaiio.kind | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938207, 0.9.3420 debug, ansible-core 2.21.6). |
| nkakouros.easyrsa | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938258, 0.9.3420 debug, ansible-core 2.21.6). |
| nl2go.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940287, 0.9.3469 debug, ansible-core 2.21.6). |
| oasis_roles.ocp_install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938223, 0.9.3420 debug, ansible-core 2.21.6). |
| ome.omero_logmonitor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938197, 0.9.3420 debug, ansible-core 2.21.6). |
| ome.reboot_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938211, 0.9.3420 debug, ansible-core 2.21.6). |
| ome.storage_volume_initialise | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938215, 0.9.3420 debug, ansible-core 2.21.6). |
| openmicroscopy.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938217, 0.9.3420 debug, ansible-core 2.21.6). |
| openmicroscopy.nginx-proxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938259, 0.9.3420 debug, ansible-core 2.21.6). |
| openmicroscopy.omero-server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938239, 0.9.3420 debug, ansible-core 2.21.6). |
| openmicroscopy.sudoers | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938284, 0.9.3420 debug, ansible-core 2.21.6). |
| pandemonium1986.kubectl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938264, 0.9.3420 debug, ansible-core 2.21.6). |
| pimvh.cloud_init | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938283, 0.9.3420 debug, ansible-core 2.21.6). |
| pluggero.upgrade | ✅ Clean (ubuntu, round29938245, 0.9.3420 debug, ansible-core 2.21.6). |
| pluggero.virtualbox_guest | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938277, 0.9.3420 debug, ansible-core 2.21.6). |
| redhat-sap.sap_s4hana_deployment | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938228, 0.9.3420 debug, ansible-core 2.21.6). |
| robertdebock.maintenance | ✅ Clean (rocky, round29938202, 0.9.3420 debug, ansible-core 2.21.6). |
| robertdebock.storage | ✅ Clean (rocky, round29938236, 0.9.3420 debug, ansible-core 2.21.6). |
| robertdebock.xinetd | ✅ Clean (ubuntu, round29938241, 0.9.3420 debug, ansible-core 2.21.6). |
| roles-ansible.forgejo_runner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938268, 0.9.3420 debug, ansible-core 2.21.6). |
| sansible.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938205, 0.9.3420 debug, ansible-core 2.21.6). |
| snyssen.compose_deploy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938249, 0.9.3420 debug, ansible-core 2.21.6). |
| sorrowless.nginx | ✅ Clean (ubuntu, round29938227, 0.9.3420 debug, ansible-core 2.21.6). |
| thermistor.acme_sh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938260, 0.9.3420 debug, ansible-core 2.21.6). |
| timorunge.freeipa_server_backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938281, 0.9.3420 debug, ansible-core 2.21.6). |
| trombik.apt_repo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938212, 0.9.3420 debug, ansible-core 2.21.6). |
| tschifftner.exim4_sendonly | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938240, 0.9.3420 debug, ansible-core 2.21.6). |
| uchida.docker | ✅ Clean (ubuntu, round29938243, 0.9.3420 debug, ansible-core 2.21.6). |
| usegalaxy_eu.htcondor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940284, 0.9.3469 debug, ansible-core 2.21.6). |
| usegalaxy_eu.influxdbserver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938289, 0.9.3420 debug, ansible-core 2.21.6). |
| usegalaxy_eu.rabbitmqserver | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938262, 0.9.3420 debug, ansible-core 2.21.6). |
| wittdennis.install_caddy | ✅ Clean (rocky, round29940283, 0.9.3469 debug, ansible-core 2.21.6). |
| HanXHX.debian-sury | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938597, 0.9.3430 debug, ansible-core 2.21.6). |
| HanXHX.lvm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938610, 0.9.3430 debug, ansible-core 2.21.6). |
| IDR.idr_jupyter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938627, 0.9.3430 debug, ansible-core 2.21.6). |
| ItinerisLtd.trellis_backup_during_deploy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938563, 0.9.3430 debug, ansible-core 2.21.6). |
| Oefenweb.hostname | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938539, 0.9.3430 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel8_cui | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938613, 0.9.3430 debug, ansible-core 2.21.6). |
| Rheinwerk.disable_crash_reporters | ✅ Clean (rocky, round29938541, 0.9.3430 debug, ansible-core 2.21.6). |
| Stouts.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938595, 0.9.3430 debug, ansible-core 2.21.6). |
| Stouts.timezone | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938590, 0.9.3430 debug, ansible-core 2.21.6). |
| T2L.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938542, 0.9.3430 debug, ansible-core 2.21.6). |
| T2L.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938609, 0.9.3430 debug, ansible-core 2.21.6). |
| accelize.linux_kernel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940391, 0.9.3472 debug, ansible-core 2.21.6). |
| adfinis-sygroup.icinga2_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944436, 0.9.3552 debug, ansible-core 2.21.6). |
| alvaroaleman.freeipa-client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938547, 0.9.3430 debug, ansible-core 2.21.6). |
| amritsingh.ec2_monitor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938625, 0.9.3430 debug, ansible-core 2.21.6). |
| andrewrothstein.bazel | ✅ Clean (rocky, round29938599, 0.9.3430 debug, ansible-core 2.21.6). |
| andrewrothstein.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938606, 0.9.3430 debug, ansible-core 2.21.6). |
| andrewrothstein.nss-pam-ldap-configure | ✅ Clean (ubuntu, round29938550, 0.9.3430 debug, ansible-core 2.21.6). |
| avnes.k9s | ✅ Clean (ubuntu, round29938578, 0.9.3430 debug, ansible-core 2.21.6). |
| azavea.unzip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938543, 0.9.3430 debug, ansible-core 2.21.6). |
| bertvv.rh-base | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938596, 0.9.3430 debug, ansible-core 2.21.6). |
| blackstar257.perl | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938572, 0.9.3430 debug, ansible-core 2.21.6). |
| bodsch.htpasswd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938591, 0.9.3430 debug, ansible-core 2.21.6). |
| bodsch.promtail | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938553, 0.9.3430 debug, ansible-core 2.21.6). |
| buluma.consul | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938562, 0.9.3430 debug, ansible-core 2.21.6). |
| buluma.debug | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941241, 0.9.3488 debug, ansible-core 2.21.6). |
| buluma.dns | ✅ Clean (rocky, round29938545, 0.9.3430 debug, ansible-core 2.21.6). |
| buluma.eclipse | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938614, 0.9.3430 debug, ansible-core 2.21.6). |
| buluma.lynis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938618, 0.9.3430 debug, ansible-core 2.21.6). |
| buluma.modprobe | ✅ Clean (rocky, round29938611, 0.9.3430 debug, ansible-core 2.21.6). |
| buluma.types | ✅ Clean (rocky, round29938567, 0.9.3430 debug, ansible-core 2.21.6). |
| buluma.unowned_files | ✅ Clean (ubuntu, round29938558, 0.9.3430 debug, ansible-core 2.21.6). |
| calvinbui.ansible_pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938616, 0.9.3430 debug, ansible-core 2.21.6). |
| cowdogmoo.firefox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938592, 0.9.3430 debug, ansible-core 2.21.6). |
| darkwizard242.crictl | ✅ Clean (ubuntu, round29938552, 0.9.3430 debug, ansible-core 2.21.6). |
| darkwizard242.helmfile | ✅ Clean (ubuntu, round29938554, 0.9.3430 debug, ansible-core 2.21.6). |
| darkwizard242.trivy | ✅ Clean (ubuntu, round29938620, 0.9.3430 debug, ansible-core 2.21.6). |
| deekayen.cloudwatch_monitoring_scripts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938575, 0.9.3430 debug, ansible-core 2.21.6). |
| ecgalaxy.ca_certificates | ✅ Clean (rocky, round29938577, 0.9.3430 debug, ansible-core 2.21.6). |
| ecgalaxy.maven | ✅ Clean (ubuntu, round29938602, 0.9.3430 debug, ansible-core 2.21.6). |
| ecgalaxy.nodejs | ✅ Clean (ubuntu, round29938570, 0.9.3430 debug, ansible-core 2.21.6). |
| ecgalaxy.summon | ✅ Clean (rocky, round29938579, 0.9.3430 debug, ansible-core 2.21.6). |
| ecgalaxy.terraform | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938617, 0.9.3430 debug, ansible-core 2.21.6). |
| ecgalaxy.vscode | ✅ Clean (rocky, round29938583, 0.9.3430 debug, ansible-core 2.21.6). |
| elnebuloso.nvm | ✅ Clean (ubuntu, round29938612, 0.9.3430 debug, ansible-core 2.21.6). |
| ernestas-poskus.ansible-prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938571, 0.9.3430 debug, ansible-core 2.21.6). |
| florianutz.ubuntu2004_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938608, 0.9.3430 debug, ansible-core 2.21.6). |
| galaxyproject.repos | ✅ Clean (rocky, round29938569, 0.9.3430 debug, ansible-core 2.21.6). |
| gremid.clojure | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938635, 0.9.3430 debug, ansible-core 2.21.6). |
| grycap.cri_o | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938555, 0.9.3430 debug, ansible-core 2.21.6). |
| idealista.postgresql_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938566, 0.9.3430 debug, ansible-core 2.21.6). |
| idealista.prometheus_redis_exporter_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938607, 0.9.3430 debug, ansible-core 2.21.6). |
| iquzart.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938540, 0.9.3430 debug, ansible-core 2.21.6). |
| jindrichskupa.ansible_compose | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938600, 0.9.3430 debug, ansible-core 2.21.6). |
| juju4.ipv6 | ✅ Clean (rocky, round29938537, 0.9.3430 debug, ansible-core 2.21.6). |
| kilip.gpg | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938582, 0.9.3430 debug, ansible-core 2.21.6). |
| kostiantyn-nemchenko.clickhouse | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938585, 0.9.3430 debug, ansible-core 2.21.6). |
| levonet.ci_registry_rm_container | ✅ Clean (ubuntu, round29938624, 0.9.3430 debug, ansible-core 2.21.6). |
| likg.csf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938598, 0.9.3430 debug, ansible-core 2.21.6). |
| manala.composer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938605, 0.9.3430 debug, ansible-core 2.21.6). |
| manala.deploy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940390, 0.9.3472 debug, ansible-core 2.21.6). |
| manala.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938580, 0.9.3430 debug, ansible-core 2.21.6). |
| manala.timezone | ✅ Clean (ubuntu, round29938574, 0.9.3430 debug, ansible-core 2.21.6). |
| megabyte-labs.homebrew | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938601, 0.9.3430 debug, ansible-core 2.21.6). |
| moviedo.nvm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938560, 0.9.3430 debug, ansible-core 2.21.6). |
| ome.omero_web_apps | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938561, 0.9.3430 debug, ansible-core 2.21.6). |
| ome.python_pydata | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938615, 0.9.3430 debug, ansible-core 2.21.6). |
| ontic.git | ✅ Clean (rocky, round29938603, 0.9.3430 debug, ansible-core 2.21.6). |
| openmicroscopy.omero-web | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938564, 0.9.3430 debug, ansible-core 2.21.6). |
| pinkeen.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938604, 0.9.3430 debug, ansible-core 2.21.6). |
| ricsanfre.bind9 | ✅ Clean (ubuntu, round29938594, 0.9.3430 debug, ansible-core 2.21.6). |
| rlex.victoriametrics | ✅ Clean (rocky, round29938551, 0.9.3430 debug, ansible-core 2.21.6). |
| rolehippie.starship | ✅ Clean (rocky, round29938581, 0.9.3430 debug, ansible-core 2.21.6). |
| route1337.jumpcloud | ✅ Clean (rocky, round29938619, 0.9.3430 debug, ansible-core 2.21.6). |
| ryandaniels.connectivity_test | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938538, 0.9.3430 debug, ansible-core 2.21.6). |
| samdoran.yum_cron | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938586, 0.9.3430 debug, ansible-core 2.21.6). |
| sansible.php | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938546, 0.9.3430 debug, ansible-core 2.21.6). |
| shifteoops.nodejs_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944330, 0.9.3546 debug, ansible-core 2.21.6). |
| singleplatform-eng.awscli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938626, 0.9.3430 debug, ansible-core 2.21.6). |
| slashpai.ansible_prometheus_msteams | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938544, 0.9.3430 debug, ansible-core 2.21.6). |
| solval.gitlab_runner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938557, 0.9.3430 debug, ansible-core 2.21.6). |
| stackbuilders.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938584, 0.9.3430 debug, ansible-core 2.21.6). |
| stephrobert.motd | ✅ Clean (ubuntu, round29938588, 0.9.3430 debug, ansible-core 2.21.6). |
| tbaczynski.metricbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938548, 0.9.3430 debug, ansible-core 2.21.6). |
| tehtbl.bootstrap | ✅ Clean (ubuntu, round29938568, 0.9.3430 debug, ansible-core 2.21.6). |
| trombik.redhat_repo | ✅ Clean (rocky, round29938621, 0.9.3430 debug, ansible-core 2.21.6). |
| ufz.zammad | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938565, 0.9.3430 debug, ansible-core 2.21.6). |
| usegalaxy_eu.ansible_nginx_upload_module | ✅ Clean (rocky, round29938587, 0.9.3430 debug, ansible-core 2.21.6). |
| weaselkeeper.awx_deploy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938559, 0.9.3430 debug, ansible-core 2.21.6). |
| wilmardo.nrpe_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938589, 0.9.3430 debug, ansible-core 2.21.6). |
| x-drum.rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938573, 0.9.3430 debug, ansible-core 2.21.6). |
| ypsman.hostname | ✅ Clean (rocky, round29938593, 0.9.3430 debug, ansible-core 2.21.6). |
| ypsman.hosts | ✅ Clean (ubuntu, round29938556, 0.9.3430 debug, ansible-core 2.21.6). |
| ChristopherDavenport.openssl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941244, 0.9.3488 debug, ansible-core 2.21.6). |
| Oefenweb.nodejs | ✅ Clean (ubuntu, round29938979, 0.9.3439 debug, ansible-core 2.21.6). |
| Oefenweb.snmpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938976, 0.9.3439 debug, ansible-core 2.21.6). |
| Rheinwerk.yedit | ✅ Clean (ubuntu, round29938957, 0.9.3439 debug, ansible-core 2.21.6). |
| SimpliField.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938966, 0.9.3439 debug, ansible-core 2.21.6). |
| T2L.solr | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938988, 0.9.3439 debug, ansible-core 2.21.6). |
| Turgon37.sudoers | ✅ Clean (ubuntu, round29938951, 0.9.3439 debug, ansible-core 2.21.6). |
| William-Yeh.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938916, 0.9.3439 debug, ansible-core 2.21.6). |
| accelize.accelize_drm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938973, 0.9.3439 debug, ansible-core 2.21.6). |
| andrewrothstein.jupyter-profile | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938943, 0.9.3439 debug, ansible-core 2.21.6). |
| andrewrothstein.trust-ca | ✅ Clean (rocky, round29938920, 0.9.3439 debug, ansible-core 2.21.6). |
| ansible-network.yang | ✅ Clean (rocky, round29938950, 0.9.3439 debug, ansible-core 2.21.6). |
| ansibleguy.infra_certs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938964, 0.9.3439 debug, ansible-core 2.21.6). |
| azavea.git | ✅ Clean (ubuntu, round29938923, 0.9.3439 debug, ansible-core 2.21.6). |
| bodsch.snakeoil | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938918, 0.9.3439 debug, ansible-core 2.21.6). |
| bsmeding.awx_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938947, 0.9.3439 debug, ansible-core 2.21.6). |
| bsmeding.gitlab_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938982, 0.9.3439 debug, ansible-core 2.21.6). |
| bsmeding.nginx_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938954, 0.9.3439 debug, ansible-core 2.21.6). |
| btravouillon.nhc | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938989, 0.9.3439 debug, ansible-core 2.21.6). |
| buluma_gitlab | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29957415, 0.9.3919 debug, ansible-core 2.21.6). |
| buluma.molecule | ✅ Clean (rocky, round29938986, 0.9.3439 debug, ansible-core 2.21.6). |
| buluma.puppet | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938944, 0.9.3439 debug, ansible-core 2.21.6). |
| buluma.qemu | ✅ Clean (rocky, round29938980, 0.9.3439 debug, ansible-core 2.21.6). |
| buluma.roundcubemail | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938978, 0.9.3439 debug, ansible-core 2.21.6). |
| buluma.tune2fs | ✅ Clean (rocky, round29938984, 0.9.3439 debug, ansible-core 2.21.6). |
| buluma.varnish | ✅ Clean (ubuntu, round29938985, 0.9.3439 debug, ansible-core 2.21.6). |
| buluma.xinetd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938970, 0.9.3439 debug, ansible-core 2.21.6). |
| chrisvanmeer_hashicorp | ❌ TF_APPLY_FAILED (ubuntu, round29940585, 0.9.3480 debug, ansible-core 2.21.6). |
| clifside.openjdk8 | ✅ Clean (rocky, round29949152, 0.9.3611 debug, ansible-core 2.21.6). |
| cohesity.cohesity_ansible_role | ✅ Clean (ubuntu, round29938925, 0.9.3439 debug, ansible-core 2.21.6). |
| darkraiden.ansible-pip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938940, 0.9.3439 debug, ansible-core 2.21.6). |
| deekayen.pgadmin4 | ✅ Clean (rocky, round29938912, 0.9.3439 debug, ansible-core 2.21.6). |
| derjd.icinga2downtime | ✅ Clean (rocky, round29941242, 0.9.3488 debug, ansible-core 2.21.6). |
| diodonfrost.p10k | ✅ Clean (rocky, round29941248, 0.9.3488 debug, ansible-core 2.21.6). |
| ecgalaxy.docker | ✅ Clean (ubuntu, round29938941, 0.9.3439 debug, ansible-core 2.21.6). |
| gabops.appoptics | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938932, 0.9.3439 debug, ansible-core 2.21.6). |
| gantsign.default-web-browser | ✅ Clean (ubuntu, round29938987, 0.9.3439 debug, ansible-core 2.21.6). |
| gantsign.lightdm | ✅ Clean (ubuntu, round29938917, 0.9.3439 debug, ansible-core 2.21.6). |
| gantsign.pin-to-launcher | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938929, 0.9.3439 debug, ansible-core 2.21.6). |
| giovtorres.bash-completion | ✅ Clean (ubuntu, round29938997, 0.9.3439 debug, ansible-core 2.21.6). |
| grycap.clues | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944009, 0.9.3541 debug, ansible-core 2.21.6). |
| grycap.kubefaas | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938958, 0.9.3439 debug, ansible-core 2.21.6). |
| grycap.kubeminio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938919, 0.9.3439 debug, ansible-core 2.21.6). |
| grycap.kubeoscar | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938972, 0.9.3439 debug, ansible-core 2.21.6). |
| itnok.is_ubuntu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938992, 0.9.3439 debug, ansible-core 2.21.6). |
| jobscore.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941249, 0.9.3488 debug, ansible-core 2.21.6). |
| jobscore_ruby | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29938967, 0.9.3439 debug, ansible-core 2.21.6). |
| jpnewman.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938915, 0.9.3439 debug, ansible-core 2.21.6). |
| jtprogru.configure_timesyncd | ✅ Clean (ubuntu, round29938913, 0.9.3439 debug, ansible-core 2.21.6). |
| jtprogru.install_base_soft | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938922, 0.9.3439 debug, ansible-core 2.21.6). |
| jtprogru.logrotate | ✅ Clean (ubuntu, round29938931, 0.9.3439 debug, ansible-core 2.21.6). |
| jtprogru.sysctl | ✅ Clean (rocky, round29938924, 0.9.3439 debug, ansible-core 2.21.6). |
| jtyr.jenkins_slave | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938974, 0.9.3439 debug, ansible-core 2.21.6). |
| kobanyan.jenkins-jnlp-slave | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938959, 0.9.3439 debug, ansible-core 2.21.6). |
| kravietz.wireguard_vpn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938952, 0.9.3439 debug, ansible-core 2.21.6). |
| lukas-bednar_nested_virtualization | ❌ TF_INIT_FAILED (ubuntu, round29941245, 0.9.3488 debug, ansible-core 2.21.6). |
| manala.git | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938975, 0.9.3439 debug, ansible-core 2.21.6). |
| manala.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938948, 0.9.3439 debug, ansible-core 2.21.6). |
| manala.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938996, 0.9.3439 debug, ansible-core 2.21.6). |
| manala.phpmyadmin | ✅ Clean (ubuntu, round29938993, 0.9.3439 debug, ansible-core 2.21.6). |
| manala.ssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938930, 0.9.3439 debug, ansible-core 2.21.6). |
| manala.vim | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938946, 0.9.3439 debug, ansible-core 2.21.6). |
| manala.zsh | ✅ Clean (ubuntu, round29938971, 0.9.3439 debug, ansible-core 2.21.6). |
| marksabbath.trellis_redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941243, 0.9.3488 debug, ansible-core 2.21.6). |
| metno.packages | ✅ Clean (ubuntu, round29938955, 0.9.3439 debug, ansible-core 2.21.6). |
| mila.cobbler | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938945, 0.9.3439 debug, ansible-core 2.21.6). |
| nephelaiio.xclip | ✅ Clean (rocky, round29938968, 0.9.3439 debug, ansible-core 2.21.6). |
| oasis_roles.update_ca_trust | ✅ Clean (rocky, round29938998, 0.9.3439 debug, ansible-core 2.21.6). |
| oatakan_rhel_template_build | ❌ TF_INIT_FAILED (ubuntu, round29941375, 0.9.3490 debug, ansible-core 2.21.6). |
| oatakan.rhel_vcenter_template | ❌ Divergent - issue #2478 (rocky, round29947005, 0.9.3577 debug, ansible-core 2.21.6). |
| ome.minio_s3_gateway | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938991, 0.9.3439 debug, ansible-core 2.21.6). |
| openmicroscopy.ansible-role-prometheus-node | ✅ Clean (rocky, round29938936, 0.9.3439 debug, ansible-core 2.21.6). |
| openmicroscopy.haproxy | ✅ Clean (rocky, round29938934, 0.9.3439 debug, ansible-core 2.21.6). |
| openmicroscopy.omero-user | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938995, 0.9.3439 debug, ansible-core 2.21.6). |
| razvancrainea.opensips_cli | ✅ Clean (ubuntu, round29938935, 0.9.3439 debug, ansible-core 2.21.6). |
| rbicker.icinga2node | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938926, 0.9.3439 debug, ansible-core 2.21.6). |
| robertdebock.snmpd | ✅ Clean (ubuntu, round29938961, 0.9.3439 debug, ansible-core 2.21.6). |
| robertdebock.update_package_cache | ✅ Clean (ubuntu, round29938937, 0.9.3439 debug, ansible-core 2.21.6). |
| sicruse.powerline-fonts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938981, 0.9.3439 debug, ansible-core 2.21.6). |
| silverlogic.rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938949, 0.9.3439 debug, ansible-core 2.21.6). |
| silverlogic.rvm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938956, 0.9.3439 debug, ansible-core 2.21.6). |
| solarwinds.uamsclient | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938942, 0.9.3439 debug, ansible-core 2.21.6). |
| sorrowless.prometheus_statsd_exporter | ✅ Clean (rocky, round29938994, 0.9.3439 debug, ansible-core 2.21.6). |
| sorrowless.tls | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941246, 0.9.3488 debug, ansible-core 2.21.6). |
| stuart.stuart_go_carbon | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29938928, 0.9.3439 debug, ansible-core 2.21.6). |
| tulibraries.ansible_role_passenger_apache | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938927, 0.9.3439 debug, ansible-core 2.21.6). |
| uchida.nvidia-repo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938965, 0.9.3439 debug, ansible-core 2.21.6). |
| usegalaxy_eu.rustus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29938953, 0.9.3439 debug, ansible-core 2.21.6). |
| ChristopherDavenport.apache-portable-runtime | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939365, 0.9.3448 debug, ansible-core 2.21.6). |
| Rheinwerk.ansible_role_haproxy18 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939386, 0.9.3448 debug, ansible-core 2.21.6). |
| Rheinwerk.consul | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939337, 0.9.3448 debug, ansible-core 2.21.6). |
| Rheinwerk.update_consul_template_config | ✅ Clean (ubuntu, round29939370, 0.9.3448 debug, ansible-core 2.21.6). |
| Spybull.multipath | ✅ Clean (rocky, round29939367, 0.9.3448 debug, ansible-core 2.21.6). |
| abdennour.bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964693, 0.9.4021 debug, ansible-core 2.21.6). |
| adfinis-sygroup.grub | ✅ Clean (rocky, round29939341, 0.9.3448 debug, ansible-core 2.21.6). |
| andrewrothstein.kustomize | ✅ Clean (ubuntu, round29939388, 0.9.3448 debug, ansible-core 2.21.6). |
| andrewrothstein.nfs-client | ✅ Clean (ubuntu, round29939372, 0.9.3448 debug, ansible-core 2.21.6). |
| andrewrothstein.pomerium | ✅ Clean (ubuntu, round29939390, 0.9.3448 debug, ansible-core 2.21.6). |
| ansible-lockdown.deb13_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939332, 0.9.3448 debug, ansible-core 2.21.6). |
| avinetworks.network_interface | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939325, 0.9.3448 debug, ansible-core 2.21.6). |
| azavea.ntp | ✅ Clean (ubuntu, round29939396, 0.9.3448 debug, ansible-core 2.21.6). |
| bertvv.dnsmasq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939392, 0.9.3448 debug, ansible-core 2.21.6). |
| brianhartsock.smartmontools | ✅ Clean (ubuntu, round29939358, 0.9.3448 debug, ansible-core 2.21.6). |
| btravouillon.lustre | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939377, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.alternatives | ✅ Clean (rocky, round29939323, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.cargo | ✅ Clean (rocky, round29939335, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.checkmk_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939393, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.confluence | ✅ Clean (rocky, round29944327, 0.9.3546 debug, ansible-core 2.21.6). |
| buluma.etherpad | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939418, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.jira | ✅ Clean (rocky, round29964483, 0.9.4016 debug, ansible-core 2.21.6). |
| buluma.nfs | ✅ Clean (rocky, round29965087, 0.9.4026 debug, ansible-core 2.21.6). |
| buluma.telegraf | ✅ Clean (ubuntu, round29939366, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.tftpd | ✅ Clean (ubuntu, round29939346, 0.9.3448 debug, ansible-core 2.21.6). |
| ccdc.ntp_configuration | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939356, 0.9.3448 debug, ansible-core 2.21.6). |
| ccdc.package_manager_configuration | ✅ Clean (rocky, round29939333, 0.9.3448 debug, ansible-core 2.21.6). |
| ccollicutt.ansible_crio_from_source | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939406, 0.9.3448 debug, ansible-core 2.21.6). |
| darkwizard242.git | ✅ Clean (rocky, round29939415, 0.9.3448 debug, ansible-core 2.21.6). |
| darkwizard242.openjdk8 | ✅ Clean (ubuntu, round29939360, 0.9.3448 debug, ansible-core 2.21.6). |
| darkwizard242.pip | ✅ Clean (rocky, round29939411, 0.9.3448 debug, ansible-core 2.21.6). |
| darkwizard242.speedtest | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939384, 0.9.3448 debug, ansible-core 2.21.6). |
| deekayen.aws_cloudwatch_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939385, 0.9.3448 debug, ansible-core 2.21.6). |
| dgibbs64.netdata | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942456, 0.9.3521 debug, ansible-core 2.21.6). |
| diodonfrost.puppet_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939342, 0.9.3448 debug, ansible-core 2.21.6). |
| don_rumata.ansible_role_install_flatpak | ✅ Clean (rocky, round29939349, 0.9.3448 debug, ansible-core 2.21.6). |
| dragomirr.kafka | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939352, 0.9.3448 debug, ansible-core 2.21.6). |
| ecgalaxy.intellij | ✅ Clean (ubuntu, round29939334, 0.9.3448 debug, ansible-core 2.21.6). |
| entercloudsuite.consul | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939329, 0.9.3448 debug, ansible-core 2.21.6). |
| entercloudsuite.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939414, 0.9.3448 debug, ansible-core 2.21.6). |
| futurice.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939391, 0.9.3448 debug, ansible-core 2.21.6). |
| gantsign.antigen_bundles | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939389, 0.9.3448 debug, ansible-core 2.21.6). |
| giovtorres.docker-machine | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939380, 0.9.3448 debug, ansible-core 2.21.6). |
| grycap.munge | ✅ Clean (ubuntu, round29939402, 0.9.3448 debug, ansible-core 2.21.6). |
| grzegorznowak.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939398, 0.9.3448 debug, ansible-core 2.21.6). |
| hadret.containers | ✅ Clean (rocky, round29939401, 0.9.3448 debug, ansible-core 2.21.6). |
| idealista.prometheus_node_exporter_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939354, 0.9.3448 debug, ansible-core 2.21.6). |
| idiv-biodiversity.nrpe | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939395, 0.9.3448 debug, ansible-core 2.21.6). |
| idiv_biodiversity.postfix | ✅ Clean (rocky, round29939397, 0.9.3448 debug, ansible-core 2.21.6). |
| infOpen.base-packages | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939361, 0.9.3448 debug, ansible-core 2.21.6). |
| iroquoisorg.supervisord | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939413, 0.9.3448 debug, ansible-core 2.21.6). |
| jobscore.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939327, 0.9.3448 debug, ansible-core 2.21.6). |
| jobscore.postfix_sendgrid | ✅ Clean (ubuntu, round29939324, 0.9.3448 debug, ansible-core 2.21.6). |
| jobscore.prometheus_pagespeed_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939344, 0.9.3448 debug, ansible-core 2.21.6). |
| jobscore.prometheus_passenger_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939340, 0.9.3448 debug, ansible-core 2.21.6). |
| jobscore.prometheus_resque_exporter | ✅ Clean (rocky, round29939343, 0.9.3448 debug, ansible-core 2.21.6). |
| kosssi.phpstorm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939330, 0.9.3448 debug, ansible-core 2.21.6). |
| lae.system_ldap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939399, 0.9.3448 debug, ansible-core 2.21.6). |
| levonet.ci_get_free_port | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939345, 0.9.3448 debug, ansible-core 2.21.6). |
| liquibase.liquibase | ✅ Clean (rocky, round29939373, 0.9.3448 debug, ansible-core 2.21.6). |
| manala.accounts | ✅ Clean (rocky, round29939403, 0.9.3448 debug, ansible-core 2.21.6). |
| manala.alternatives | ✅ Clean (rocky, round29939339, 0.9.3448 debug, ansible-core 2.21.6). |
| manala.environment | ✅ Clean (rocky, round29939363, 0.9.3448 debug, ansible-core 2.21.6). |
| manala.npm | ✅ Clean (ubuntu, round29939350, 0.9.3448 debug, ansible-core 2.21.6). |
| manala.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939378, 0.9.3448 debug, ansible-core 2.21.6). |
| manala.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939381, 0.9.3448 debug, ansible-core 2.21.6). |
| manala.yarn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939417, 0.9.3448 debug, ansible-core 2.21.6). |
| marverix.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964895, 0.9.4025 debug, ansible-core 2.21.6). |
| memiah.aws-cli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939371, 0.9.3448 debug, ansible-core 2.21.6). |
| miteshget.satellite_installation | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942455, 0.9.3521 debug, ansible-core 2.21.6). |
| mullholland.docker | ✅ Clean (rocky, round29939347, 0.9.3448 debug, ansible-core 2.21.6). |
| mullholland.repository_epel | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939407, 0.9.3448 debug, ansible-core 2.21.6). |
| nephelaiio.postgresql_repo | ✅ Clean (ubuntu, round29939336, 0.9.3448 debug, ansible-core 2.21.6). |
| nginxinc.nginx_management_suite | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939383, 0.9.3448 debug, ansible-core 2.21.6). |
| nl2go.openjdk | ✅ Clean (ubuntu, round29939338, 0.9.3448 debug, ansible-core 2.21.6). |
| oasis_roles.firewalld | ✅ Clean (ubuntu, round29939412, 0.9.3448 debug, ansible-core 2.21.6). |
| opendevshop.aegir-apache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939353, 0.9.3448 debug, ansible-core 2.21.6). |
| opendevshop.aegir-user | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939328, 0.9.3448 debug, ansible-core 2.21.6). |
| openmicroscopy.ssl-certificate | ✅ Clean (rocky, round29939387, 0.9.3448 debug, ansible-core 2.21.6). |
| racqspace.microk8s | ✅ Clean (ubuntu, round29942720, 0.9.3524 debug, ansible-core 2.21.6). |
| razvancrainea.opensips_cp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939379, 0.9.3448 debug, ansible-core 2.21.6). |
| robertdebock.ansible | ✅ Clean (rocky, round29939355, 0.9.3448 debug, ansible-core 2.21.6). |
| robertdebock.openbao | ✅ Clean (ubuntu, round29939394, 0.9.3448 debug, ansible-core 2.21.6). |
| robertdebock.upgrade | ✅ Clean (ubuntu, round29939376, 0.9.3448 debug, ansible-core 2.21.6). |
| rolehippie.blockdev | ✅ Clean (ubuntu, round29939416, 0.9.3448 debug, ansible-core 2.21.6). |
| sansible.newrelic_integration_infra | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939351, 0.9.3448 debug, ansible-core 2.21.6). |
| sfuhrm.adoptopenjdk_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939400, 0.9.3448 debug, ansible-core 2.21.6). |
| stackhpc.grubcmdline | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939375, 0.9.3448 debug, ansible-core 2.21.6). |
| stuvusIT.slapd-base | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939382, 0.9.3448 debug, ansible-core 2.21.6). |
| stuvusIT.slapd-config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939348, 0.9.3448 debug, ansible-core 2.21.6). |
| systemli.bind9 | ✅ Clean (ubuntu, round29939326, 0.9.3448 debug, ansible-core 2.21.6). |
| systemli.roundcube | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939408, 0.9.3448 debug, ansible-core 2.21.6). |
| tecnativa.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942259, 0.9.3513 debug, ansible-core 2.21.6). |
| timorunge.pmm_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939359, 0.9.3448 debug, ansible-core 2.21.6). |
| tschifftner.sury | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939368, 0.9.3448 debug, ansible-core 2.21.6). |
| tulibraries.ansible_rails_app | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939374, 0.9.3448 debug, ansible-core 2.21.6). |
| ussrlongbow.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939404, 0.9.3448 debug, ansible-core 2.21.6). |
| voronaff.aerospike | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939357, 0.9.3448 debug, ansible-core 2.21.6). |
| votum.ngrok | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939364, 0.9.3448 debug, ansible-core 2.21.6). |
| xanmanning.helm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939362, 0.9.3448 debug, ansible-core 2.21.6). |
| ANXS.git | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939594, 0.9.3448 debug, ansible-core 2.21.6). |
| David-Igou.haproxy | ✅ Clean (rocky, round29939602, 0.9.3448 debug, ansible-core 2.21.6). |
| HanXHX.debian_bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939630, 0.9.3448 debug, ansible-core 2.21.6). |
| MichaelRigart.aliases | ✅ Clean (ubuntu, round29939599, 0.9.3448 debug, ansible-core 2.21.6). |
| NBZ4live.php_fpm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939626, 0.9.3448 debug, ansible-core 2.21.6). |
| Oefenweb.nfs_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939646, 0.9.3448 debug, ansible-core 2.21.6). |
| Oefenweb.ntp | ✅ Clean (ubuntu, round29939625, 0.9.3448 debug, ansible-core 2.21.6). |
| Oefenweb.percona_toolkit | ✅ Clean (ubuntu, round29939609, 0.9.3448 debug, ansible-core 2.21.6). |
| Rheinwerk.mongos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939669, 0.9.3448 debug, ansible-core 2.21.6). |
| Rheinwerk.ops_tools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939613, 0.9.3448 debug, ansible-core 2.21.6). |
| Rheinwerk.zulu_jdk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939601, 0.9.3448 debug, ansible-core 2.21.6). |
| abdennour.helmfile | ✅ Clean (ubuntu, round29939673, 0.9.3448 debug, ansible-core 2.21.6). |
| agoloncser.emacs | ✅ Clean (ubuntu, round29939641, 0.9.3448 debug, ansible-core 2.21.6). |
| ahharu.mdadm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939648, 0.9.3448 debug, ansible-core 2.21.6). |
| alvistack.gnome_desktop | ✅ Clean (rocky, round29939610, 0.9.3448 debug, ansible-core 2.21.6). |
| andrewrothstein.iproute | ✅ Clean (ubuntu, round29939653, 0.9.3448 debug, ansible-core 2.21.6). |
| andrewrothstein.ruby | ✅ Clean (ubuntu, round29939607, 0.9.3448 debug, ansible-core 2.21.6). |
| ansible-city.aws_bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939638, 0.9.3448 debug, ansible-core 2.21.6). |
| ansible-lockdown.amazon2023_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939600, 0.9.3448 debug, ansible-core 2.21.6). |
| ansible-lockdown.rhel9_stig | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960997, 0.9.3975 debug, ansible-core 2.21.6). |
| ansibleguy.infra_nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939681, 0.9.3448 debug, ansible-core 2.21.6). |
| barkingiguana.rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939658, 0.9.3448 debug, ansible-core 2.21.6). |
| barkingiguana.runit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939668, 0.9.3448 debug, ansible-core 2.21.6). |
| barkingiguana.site_root | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939662, 0.9.3448 debug, ansible-core 2.21.6). |
| bertvv.httpd | ✅ Clean (rocky, round29939686, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.dotfiles | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939649, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.f5ansible | ✅ Clean (ubuntu, round29939645, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.icingaweb2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939596, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.mate | ✅ Clean (ubuntu, round29939675, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.restore | ✅ Clean (ubuntu, round29939635, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.ssh_keys | ✅ Clean (rocky, round29939612, 0.9.3448 debug, ansible-core 2.21.6). |
| buluma.travis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958469, 0.9.3937 debug, ansible-core 2.21.6). |
| capitanh.scmmanager_ansible_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939683, 0.9.3448 debug, ansible-core 2.21.6). |
| cdriehuys.virtualenv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939677, 0.9.3448 debug, ansible-core 2.21.6). |
| christiangda.amazon_ssm_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939647, 0.9.3448 debug, ansible-core 2.21.6). |
| cloudalchemy.systemd_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942457, 0.9.3521 debug, ansible-core 2.21.6). |
| collivier.xtesting | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939932, 0.9.3458 debug, ansible-core 2.21.6). |
| consensys.teku | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939682, 0.9.3448 debug, ansible-core 2.21.6). |
| crowdskout.elasticsearch-cerebro | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939637, 0.9.3448 debug, ansible-core 2.21.6). |
| darkwizard242.atom | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939608, 0.9.3448 debug, ansible-core 2.21.6). |
| darkwizard242.inspec | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939679, 0.9.3448 debug, ansible-core 2.21.6). |
| darkwizard242.openrazer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939639, 0.9.3448 debug, ansible-core 2.21.6). |
| darkwizard242.packer | ✅ Clean (ubuntu, round29939659, 0.9.3448 debug, ansible-core 2.21.6). |
| darkwizard242.polychromatic | ✅ Clean (rocky, round29939644, 0.9.3448 debug, ansible-core 2.21.6). |
| darkwizard242.shellcheck | ✅ Clean (rocky, round29939624, 0.9.3448 debug, ansible-core 2.21.6). |
| darkwizard242.tfsec | ✅ Clean (ubuntu, round29939629, 0.9.3448 debug, ansible-core 2.21.6). |
| darkwizard242.tilix | ✅ Clean (rocky, round29939632, 0.9.3448 debug, ansible-core 2.21.6). |
| ecgalaxy.google_chrome | ✅ Clean (rocky, round29939674, 0.9.3448 debug, ansible-core 2.21.6). |
| elan.docker_install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939667, 0.9.3448 debug, ansible-core 2.21.6). |
| ericsysmin.python3 | ✅ Clean (rocky, round29939672, 0.9.3448 debug, ansible-core 2.21.6). |
| geerlingguy.hdparm | ✅ Clean (rocky, round29939636, 0.9.3448 debug, ansible-core 2.21.6). |
| githubixx.harden_linux | ✅ Clean (ubuntu, round29942261, 0.9.3513 debug, ansible-core 2.21.6). |
| gwerlas.system | ✅ Clean (rocky, round29944437, 0.9.3552 debug, ansible-core 2.21.6). |
| hbjydev.restic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939628, 0.9.3448 debug, ansible-core 2.21.6). |
| infOpen.airflow | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939670, 0.9.3448 debug, ansible-core 2.21.6). |
| infOpen.locales | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939652, 0.9.3448 debug, ansible-core 2.21.6). |
| infOpen.openjdk-jdk | ✅ Clean (ubuntu, round29939623, 0.9.3448 debug, ansible-core 2.21.6). |
| jacoelho.softwareraid | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939631, 0.9.3448 debug, ansible-core 2.21.6). |
| jaywink.letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939654, 0.9.3448 debug, ansible-core 2.21.6). |
| joe-speedboat.os_update | ✅ Clean (ubuntu, round29939665, 0.9.3448 debug, ansible-core 2.21.6). |
| kbrebanov.sshpass | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939598, 0.9.3448 debug, ansible-core 2.21.6). |
| kbrebanov.terraform | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939657, 0.9.3448 debug, ansible-core 2.21.6). |
| levonet.ci_save_server_state | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939680, 0.9.3448 debug, ansible-core 2.21.6). |
| luizgavalda.gnome_extensions | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939618, 0.9.3448 debug, ansible-core 2.21.6). |
| manala.mailhog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939651, 0.9.3448 debug, ansible-core 2.21.6). |
| mdklatt.tmpdir | ✅ Clean (ubuntu, round29939617, 0.9.3448 debug, ansible-core 2.21.6). |
| mergermarket.datadog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939643, 0.9.3448 debug, ansible-core 2.21.6). |
| mergermarket.ssh_users_sync | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939640, 0.9.3448 debug, ansible-core 2.21.6). |
| mergermarket.update_notifications | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939642, 0.9.3448 debug, ansible-core 2.21.6). |
| mullholland.lvm_management | ✅ Clean (ubuntu, round29941477, 0.9.3490 debug, ansible-core 2.21.6). |
| nmusatti.source_python | ✅ Clean (ubuntu, round29939595, 0.9.3448 debug, ansible-core 2.21.6). |
| opendevshop.aegir-nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939604, 0.9.3448 debug, ansible-core 2.21.6). |
| openmicroscopy.network | ✅ Clean (rocky, round29939622, 0.9.3448 debug, ansible-core 2.21.6). |
| openmicroscopy.system-monitor-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939614, 0.9.3448 debug, ansible-core 2.21.6). |
| openmicroscopy.versioncontrol-utils | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939663, 0.9.3448 debug, ansible-core 2.21.6). |
| osx_provisioner.asdf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939597, 0.9.3448 debug, ansible-core 2.21.6). |
| pluggero.python | ✅ Clean (ubuntu, round29939627, 0.9.3448 debug, ansible-core 2.21.6). |
| reimarstier.jetbrains_installer | ✅ Clean (ubuntu, round29939621, 0.9.3448 debug, ansible-core 2.21.6). |
| robertdebock.dovecot | ✅ Clean (ubuntu, round29939671, 0.9.3448 debug, ansible-core 2.21.6). |
| robertdebock.rundeck | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939593, 0.9.3448 debug, ansible-core 2.21.6). |
| sansible.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939676, 0.9.3448 debug, ansible-core 2.21.6). |
| sansible.swap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939666, 0.9.3448 debug, ansible-core 2.21.6). |
| schuam.dotfiles | ✅ Clean (ubuntu, round29963734, 0.9.4001 debug, ansible-core 2.21.6). |
| secfigo.terraform | ✅ Clean (ubuntu, round29939615, 0.9.3448 debug, ansible-core 2.21.6). |
| simoncaron_pve_apcupsd | ❌ TF_INIT_FAILED (ubuntu, round29941377, 0.9.3490 debug, ansible-core 2.21.6). |
| so5.ssh_hostbased_auth | ✅ Clean (ubuntu, round29939655, 0.9.3448 debug, ansible-core 2.21.6). |
| stackhpc.sriov | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939605, 0.9.3448 debug, ansible-core 2.21.6). |
| systemli.dovecot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939634, 0.9.3448 debug, ansible-core 2.21.6). |
| tcharl.ansible_routing | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939619, 0.9.3448 debug, ansible-core 2.21.6). |
| ten7.digitalocean_kubeconfig | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939939, 0.9.3458 debug, ansible-core 2.21.6). |
| trainline-eu.ansible_barman_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939661, 0.9.3448 debug, ansible-core 2.21.6). |
| trombik.x509_certificate | ✅ Clean (ubuntu, round29939685, 0.9.3448 debug, ansible-core 2.21.6). |
| uchida_nvidia-container-runtime | ❌ TF_INIT_FAILED (ubuntu, round29941378, 0.9.3490 debug, ansible-core 2.21.6). |
| uchida.nvidia-driver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939633, 0.9.3448 debug, ansible-core 2.21.6). |
| vkill.incron | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939606, 0.9.3448 debug, ansible-core 2.21.6). |
| woohgit.docker-gc | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939684, 0.9.3448 debug, ansible-core 2.21.6). |
| yurihs.autossh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939656, 0.9.3448 debug, ansible-core 2.21.6). |
| ANXS.monit | ✅ Clean (ubuntu, round29939982, 0.9.3458 debug, ansible-core 2.21.6). |
| Aplyca.SyncS3Content | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940028, 0.9.3458 debug, ansible-core 2.21.6). |
| AustinCloudGuru.consul | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939994, 0.9.3458 debug, ansible-core 2.21.6). |
| HanXHX.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939964, 0.9.3458 debug, ansible-core 2.21.6). |
| IFB.ansible_tools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939977, 0.9.3458 debug, ansible-core 2.21.6). |
| MindPointGroup.ubuntu18_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940008, 0.9.3458 debug, ansible-core 2.21.6). |
| Oefenweb.conntrack | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939945, 0.9.3458 debug, ansible-core 2.21.6). |
| adfinis-sygroup.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939989, 0.9.3458 debug, ansible-core 2.21.6). |
| adfinis-sygroup.pkg_mirror | ✅ Clean (rocky, round29939975, 0.9.3458 debug, ansible-core 2.21.6). |
| adfinis-sygroup_pki | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29939984, 0.9.3458 debug, ansible-core 2.21.6). |
| aleksanderbl29.hyperhdr | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939985, 0.9.3458 debug, ansible-core 2.21.6). |
| aleksanderbl29.sonos_stream | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939983, 0.9.3458 debug, ansible-core 2.21.6). |
| alekseyp.papertrail | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939963, 0.9.3458 debug, ansible-core 2.21.6). |
| andrewrothstein.tflint | ✅ Clean (ubuntu, round29939976, 0.9.3458 debug, ansible-core 2.21.6). |
| ansible-city.aws_foundation | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939949, 0.9.3458 debug, ansible-core 2.21.6). |
| ansible.nginx-container | ✅ Clean (rocky, round29939955, 0.9.3458 debug, ansible-core 2.21.6). |
| aroberts.zfs_exporter | ✅ Clean (rocky, round29955172, 0.9.3868 debug, ansible-core 2.21.6). |
| austincloudguru.codedeploy_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939966, 0.9.3458 debug, ansible-core 2.21.6). |
| azavea.build-essential | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939991, 0.9.3458 debug, ansible-core 2.21.6). |
| azavea.postgis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940001, 0.9.3458 debug, ansible-core 2.21.6). |
| azavea.postgresql-support | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939947, 0.9.3458 debug, ansible-core 2.21.6). |
| azavea.python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943818, 0.9.3537 debug, ansible-core 2.21.6). |
| azavea.redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940023, 0.9.3458 debug, ansible-core 2.21.6). |
| azavea.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959515, 0.9.3949 debug, ansible-core 2.21.6). |
| b1-systems.suseconnect | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940005, 0.9.3458 debug, ansible-core 2.21.6). |
| buluma.desktop | ✅ Clean (ubuntu, round29940000, 0.9.3458 debug, ansible-core 2.21.6). |
| buluma.fish | ✅ Clean (ubuntu, round29939986, 0.9.3458 debug, ansible-core 2.21.6). |
| buluma_gitlab_ee | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29939969, 0.9.3458 debug, ansible-core 2.21.6). |
| buluma.obsproject | ✅ Clean (ubuntu, round29940016, 0.9.3458 debug, ansible-core 2.21.6). |
| buluma.thunderbird | ✅ Clean (ubuntu, round29939950, 0.9.3458 debug, ansible-core 2.21.6). |
| ctorgalson.oh-my-zsh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939974, 0.9.3458 debug, ansible-core 2.21.6). |
| darkwizard242.awscli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940002, 0.9.3458 debug, ansible-core 2.21.6). |
| darkwizard242.docker | ✅ Clean (ubuntu, round29940010, 0.9.3458 debug, ansible-core 2.21.6). |
| darkwizard242.flux | ✅ Clean (ubuntu, round29939952, 0.9.3458 debug, ansible-core 2.21.6). |
| darkwizard242.httpie | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939971, 0.9.3458 debug, ansible-core 2.21.6). |
| darkwizard242.jenkinslts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940015, 0.9.3458 debug, ansible-core 2.21.6). |
| darkwizard242.node_exporter | ✅ Clean (ubuntu, round29939948, 0.9.3458 debug, ansible-core 2.21.6). |
| darkwizard242.s3cmd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939944, 0.9.3458 debug, ansible-core 2.21.6). |
| david-igou.openshift_agent_install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940025, 0.9.3458 debug, ansible-core 2.21.6). |
| diodonfrost.python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939933, 0.9.3458 debug, ansible-core 2.21.6). |
| dwcramer.upstart | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940018, 0.9.3458 debug, ansible-core 2.21.6). |
| dylancwood.debian-pgbouncer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939965, 0.9.3458 debug, ansible-core 2.21.6). |
| ecgalaxy.vault4summon | ✅ Clean (rocky, round29939961, 0.9.3458 debug, ansible-core 2.21.6). |
| entanet_devops.kafka | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940006, 0.9.3458 debug, ansible-core 2.21.6). |
| escalate.common | ✅ Clean (ubuntu, round29939962, 0.9.3458 debug, ansible-core 2.21.6). |
| freehck.user-func | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939960, 0.9.3458 debug, ansible-core 2.21.6). |
| fubarhouse.macdock | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940014, 0.9.3458 debug, ansible-core 2.21.6). |
| gantsign.git_credential_manager | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939973, 0.9.3458 debug, ansible-core 2.21.6). |
| gantsign.intellij-plugins | ✅ Clean (rocky, round29939987, 0.9.3458 debug, ansible-core 2.21.6). |
| githubixx.lvm | ✅ Clean (ubuntu, round29939946, 0.9.3458 debug, ansible-core 2.21.6). |
| hadret.restic | ✅ Clean (ubuntu, round29939954, 0.9.3458 debug, ansible-core 2.21.6). |
| idealista.nodejs_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940027, 0.9.3458 debug, ansible-core 2.21.6). |
| infOpen.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940009, 0.9.3458 debug, ansible-core 2.21.6). |
| infOpen.ntp | ✅ Clean (ubuntu, round29939972, 0.9.3458 debug, ansible-core 2.21.6). |
| irixjp.role_example_hello | ✅ Clean (ubuntu, round29940022, 0.9.3458 debug, ansible-core 2.21.6). |
| itnok.manage_pkg_ubuntu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939981, 0.9.3458 debug, ansible-core 2.21.6). |
| jaredhocutt.gnome_extensions | ✅ Clean (ubuntu, round29939978, 0.9.3458 debug, ansible-core 2.21.6). |
| kevincoakley.prometheus_node_exporter | ✅ Clean (ubuntu, round29939942, 0.9.3458 debug, ansible-core 2.21.6). |
| kimdre.hcloud-backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939968, 0.9.3458 debug, ansible-core 2.21.6). |
| mahdi22.linux_joindomain | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940003, 0.9.3458 debug, ansible-core 2.21.6). |
| manala.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939956, 0.9.3458 debug, ansible-core 2.21.6). |
| manala.ntp | ✅ Clean (ubuntu, round29940012, 0.9.3458 debug, ansible-core 2.21.6). |
| manala.phantomjs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940029, 0.9.3458 debug, ansible-core 2.21.6). |
| manala.phppgadmin | ✅ Clean (ubuntu, round29939970, 0.9.3458 debug, ansible-core 2.21.6). |
| mrlesmithjr.ansible_bootstrap_python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939999, 0.9.3458 debug, ansible-core 2.21.6). |
| nephelaiio.tmux | ✅ Clean (rocky, round29939951, 0.9.3458 debug, ansible-core 2.21.6). |
| ngetchell.ansible-powershell | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939992, 0.9.3458 debug, ansible-core 2.21.6). |
| nickpack.android_sdk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939996, 0.9.3458 debug, ansible-core 2.21.6). |
| nl2go.hetzner_firewall | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943902, 0.9.3541 debug, ansible-core 2.21.6). |
| ome.rsync_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940026, 0.9.3458 debug, ansible-core 2.21.6). |
| openmicroscopy.ansible-role-prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940031, 0.9.3458 debug, ansible-core 2.21.6). |
| openmicroscopy.ansible-role-prometheus-postgres | ✅ Clean (ubuntu, round29940030, 0.9.3458 debug, ansible-core 2.21.6). |
| openmicroscopy.upgrade-distpackages | ✅ Clean (rocky, round29939959, 0.9.3458 debug, ansible-core 2.21.6). |
| pablerass.xvfb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940019, 0.9.3458 debug, ansible-core 2.21.6). |
| pacifica.ansible_drupalvm | ✅ Clean (rocky, round29939995, 0.9.3458 debug, ansible-core 2.21.6). |
| pinkeen.postfix-relay | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939990, 0.9.3458 debug, ansible-core 2.21.6). |
| pixelart.nssdb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940021, 0.9.3458 debug, ansible-core 2.21.6). |
| pluggero.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940007, 0.9.3458 debug, ansible-core 2.21.6). |
| professormanhattan.homebrew | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939943, 0.9.3458 debug, ansible-core 2.21.6). |
| robertdebock.podman | ✅ Clean (rocky, round29939997, 0.9.3458 debug, ansible-core 2.21.6). |
| rolehippie.journalbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940024, 0.9.3458 debug, ansible-core 2.21.6). |
| sansible.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939980, 0.9.3458 debug, ansible-core 2.21.6). |
| so5.pbspro | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939953, 0.9.3458 debug, ansible-core 2.21.6). |
| sunscrapers.python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940013, 0.9.3458 debug, ansible-core 2.21.6). |
| systemli.mumble | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940017, 0.9.3458 debug, ansible-core 2.21.6). |
| trombik.freebsd_pkg_repo | ✅ Clean (rocky, round29939979, 0.9.3458 debug, ansible-core 2.21.6). |
| tulibraries.ansible_role_jumphost | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940011, 0.9.3458 debug, ansible-core 2.21.6). |
| tulibraries.ansible_role_server_bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29939998, 0.9.3458 debug, ansible-core 2.21.6). |
| verdaccio.ansible_verdaccio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943817, 0.9.3537 debug, ansible-core 2.21.6). |
| weareinteractive.git | ✅ Clean (rocky, round29939941, 0.9.3458 debug, ansible-core 2.21.6). |
| weareinteractive.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940004, 0.9.3458 debug, ansible-core 2.21.6). |
| webplates.xtrabackup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943819, 0.9.3537 debug, ansible-core 2.21.6). |
| zorun.garage | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29939957, 0.9.3458 debug, ansible-core 2.21.6). |
| ANXS.tmpreaper | ✅ Clean (ubuntu, round29940294, 0.9.3469 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel9_pci_dss | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940346, 0.9.3469 debug, ansible-core 2.21.6). |
| TypistTech.trellis-newrelic-php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940297, 0.9.3469 debug, ansible-core 2.21.6). |
| adfinis-sygroup.iptables | ✅ Clean (rocky, round29940313, 0.9.3469 debug, ansible-core 2.21.6). |
| andrewrothstein.go-dev | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940323, 0.9.3469 debug, ansible-core 2.21.6). |
| andrewrothstein.redis | ✅ Clean (rocky, round29940307, 0.9.3469 debug, ansible-core 2.21.6). |
| andrewrothstein.spark | ✅ Clean (ubuntu, round29940280, 0.9.3469 debug, ansible-core 2.21.6). |
| andrewrothstein.ssh-client | ✅ Clean (ubuntu, round29940300, 0.9.3469 debug, ansible-core 2.21.6). |
| andrewrothstein.supervisord-program | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940363, 0.9.3469 debug, ansible-core 2.21.6). |
| andrewrothstein.tmux | ✅ Clean (rocky, round29940319, 0.9.3469 debug, ansible-core 2.21.6). |
| ansible-lockdown.rhel7_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940290, 0.9.3469 debug, ansible-core 2.21.6). |
| ansible-roles.bash_aliases | ✅ Clean (ubuntu, round29940342, 0.9.3469 debug, ansible-core 2.21.6). |
| ansible.install-gcloud | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940304, 0.9.3469 debug, ansible-core 2.21.6). |
| ansiblebit.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940296, 0.9.3469 debug, ansible-core 2.21.6). |
| azavea.aws-cli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940351, 0.9.3469 debug, ansible-core 2.21.6). |
| boutetnico.influxdb | ✅ Clean (ubuntu, round29940312, 0.9.3469 debug, ansible-core 2.21.6). |
| boutetnico.percona_release | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940299, 0.9.3469 debug, ansible-core 2.21.6). |
| brucellino.code_rade_testbench | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940288, 0.9.3469 debug, ansible-core 2.21.6). |
| buluma.handbrake | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940339, 0.9.3469 debug, ansible-core 2.21.6). |
| buluma.openjdk | ✅ Clean (rocky, round29940301, 0.9.3469 debug, ansible-core 2.21.6). |
| buluma.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940306, 0.9.3469 debug, ansible-core 2.21.6). |
| buluma.zabbix_proxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940370, 0.9.3469 debug, ansible-core 2.21.6). |
| ccdc.expand_artifactory_archives | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940356, 0.9.3469 debug, ansible-core 2.21.6). |
| chrisvanmeer.pxeserver | ✅ Clean (ubuntu, round29940292, 0.9.3469 debug, ansible-core 2.21.6). |
| darkwizard242.awless | ✅ Clean (rocky, round29940367, 0.9.3469 debug, ansible-core 2.21.6). |
| darkwizard242.awsvault | ✅ Clean (ubuntu, round29940334, 0.9.3469 debug, ansible-core 2.21.6). |
| darkwizard242.dockercompose | ✅ Clean (rocky, round29940337, 0.9.3469 debug, ansible-core 2.21.6). |
| darkwizard242.duf | ✅ Clean (rocky, round29940371, 0.9.3469 debug, ansible-core 2.21.6). |
| darkwizard242.eksctl | ✅ Clean (rocky, round29940329, 0.9.3469 debug, ansible-core 2.21.6). |
| darkwizard242.hugo | ✅ Clean (ubuntu, round29940336, 0.9.3469 debug, ansible-core 2.21.6). |
| darkwizard242.mc | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940324, 0.9.3469 debug, ansible-core 2.21.6). |
| darkwizard242.ruby | ✅ Clean (ubuntu, round29940358, 0.9.3469 debug, ansible-core 2.21.6). |
| darkwizard242.subversion | ✅ Clean (rocky, round29940357, 0.9.3469 debug, ansible-core 2.21.6). |
| darkwizard242_virtualbox | ❌ TF_INIT_FAILED (ubuntu, round29941380, 0.9.3490 debug, ansible-core 2.21.6). |
| darkwizard242.vscode | ✅ Clean (ubuntu, round29940364, 0.9.3469 debug, ansible-core 2.21.6). |
| devon_mar.step_cert | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940321, 0.9.3469 debug, ansible-core 2.21.6). |
| ecgalaxy.oracle_instantclient | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944439, 0.9.3552 debug, ansible-core 2.21.6). |
| elan.monitoring_node_exporter | ✅ Clean (ubuntu, round29940376, 0.9.3469 debug, ansible-core 2.21.6). |
| elan.monitoring_prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940333, 0.9.3469 debug, ansible-core 2.21.6). |
| entanet_devops.consul | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940317, 0.9.3469 debug, ansible-core 2.21.6). |
| ericsysmin.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940344, 0.9.3469 debug, ansible-core 2.21.6). |
| fgci.cuda | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940289, 0.9.3469 debug, ansible-core 2.21.6). |
| gantsign.atom | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940340, 0.9.3469 debug, ansible-core 2.21.6). |
| gantsign.gnome-proxy | ✅ Clean (ubuntu, round29940362, 0.9.3469 debug, ansible-core 2.21.6). |
| gantsign.kubernetes | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940373, 0.9.3469 debug, ansible-core 2.21.6). |
| geerlingguy.svn | ✅ Clean (ubuntu, round29940350, 0.9.3469 debug, ansible-core 2.21.6). |
| hudecof.resolv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940327, 0.9.3469 debug, ansible-core 2.21.6). |
| idiv-biodiversity.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940325, 0.9.3469 debug, ansible-core 2.21.6). |
| infOpen.account-management | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940314, 0.9.3469 debug, ansible-core 2.21.6). |
| infOpen.lynis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940332, 0.9.3469 debug, ansible-core 2.21.6). |
| jpnewman.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940316, 0.9.3469 debug, ansible-core 2.21.6). |
| jygastaud.apache-ondrej | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940293, 0.9.3469 debug, ansible-core 2.21.6). |
| kazauwa.headscale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940305, 0.9.3469 debug, ansible-core 2.21.6). |
| kosssi.kosssi_apticron | ✅ Clean (rocky, round29940361, 0.9.3469 debug, ansible-core 2.21.6). |
| lifeofguenter.resolvconf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940368, 0.9.3469 debug, ansible-core 2.21.6). |
| linux-system-roles.image_builder | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940374, 0.9.3469 debug, ansible-core 2.21.6). |
| macunha1.confluent_kafka | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944438, 0.9.3552 debug, ansible-core 2.21.6). |
| major.mailgun | ✅ Clean (rocky, round29940375, 0.9.3469 debug, ansible-core 2.21.6). |
| manala.java | ✅ Clean (ubuntu, round29940302, 0.9.3469 debug, ansible-core 2.21.6). |
| manala.kernel | ✅ Clean (rocky, round29940303, 0.9.3469 debug, ansible-core 2.21.6). |
| manala.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940349, 0.9.3469 debug, ansible-core 2.21.6). |
| me_vlad.wowza | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940360, 0.9.3469 debug, ansible-core 2.21.6). |
| mergermarket.utils | ✅ Clean (rocky, round29940309, 0.9.3469 debug, ansible-core 2.21.6). |
| migibert.terraform | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940295, 0.9.3469 debug, ansible-core 2.21.6). |
| mircomasa.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940328, 0.9.3469 debug, ansible-core 2.21.6). |
| mircomasa.microk8s | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940322, 0.9.3469 debug, ansible-core 2.21.6). |
| niainalens.gcp_secret_manager | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940326, 0.9.3469 debug, ansible-core 2.21.6). |
| nikosmeds.haproxy_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940315, 0.9.3469 debug, ansible-core 2.21.6). |
| nl2go.hetzner_key | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940310, 0.9.3469 debug, ansible-core 2.21.6). |
| nl2go.ip_route | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940354, 0.9.3469 debug, ansible-core 2.21.6). |
| nl2go.kafka | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940331, 0.9.3469 debug, ansible-core 2.21.6). |
| nl2go.network_encryption | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940335, 0.9.3469 debug, ansible-core 2.21.6). |
| openmicroscopy.ansible-role-prometheus-jmx | ✅ Clean (rocky, round29940291, 0.9.3469 debug, ansible-core 2.21.6). |
| pinkeen.selinux-disable | ✅ Clean (ubuntu, round29940366, 0.9.3469 debug, ansible-core 2.21.6). |
| pluggero.alacritty | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940343, 0.9.3469 debug, ansible-core 2.21.6). |
| pluggero.firefox | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940353, 0.9.3469 debug, ansible-core 2.21.6). |
| pluggero.fish | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940359, 0.9.3469 debug, ansible-core 2.21.6). |
| pluggero.golang | ✅ Clean (ubuntu, round29940348, 0.9.3469 debug, ansible-core 2.21.6). |
| pluggero.neovim | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940369, 0.9.3469 debug, ansible-core 2.21.6). |
| pluggero.rofi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940372, 0.9.3469 debug, ansible-core 2.21.6). |
| redhat_sap.sap_hana_hsr | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940311, 0.9.3469 debug, ansible-core 2.21.6). |
| robertdebock.digitalocean_agent | ✅ Clean (rocky, round29940345, 0.9.3469 debug, ansible-core 2.21.6). |
| robertdebock.mount | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940320, 0.9.3469 debug, ansible-core 2.21.6). |
| simoncaron_pve_permissions | ❌ TF_APPLY_FAILED (ubuntu, round29941379, 0.9.3490 debug, ansible-core 2.21.6). |
| tcharl.ansible_hostname | ✅ Clean (rocky, round29940377, 0.9.3469 debug, ansible-core 2.21.6). |
| tcharl.ansible_volumes | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940298, 0.9.3469 debug, ansible-core 2.21.6). |
| tomhesse.jellyfin | ✅ Clean (ubuntu, round29940330, 0.9.3469 debug, ansible-core 2.21.6). |
| usegalaxy_eu.fs_maintenance | ✅ Clean (ubuntu, round29940318, 0.9.3469 debug, ansible-core 2.21.6). |
| wtanaka.apache-kafka | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940308, 0.9.3469 debug, ansible-core 2.21.6). |
| wtanaka.chrome | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940338, 0.9.3469 debug, ansible-core 2.21.6). |
| wtanaka.oracle-java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940355, 0.9.3469 debug, ansible-core 2.21.6). |
| ANXS.perl | ✅ Clean (ubuntu, round29940485, 0.9.3472 debug, ansible-core 2.21.6). |
| ChristopherDavenport.universal-tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940454, 0.9.3472 debug, ansible-core 2.21.6). |
| HanXHX.debian_sury | ✅ Clean (ubuntu, round29940431, 0.9.3472 debug, ansible-core 2.21.6). |
| IronicBadger.figurine | ✅ Clean (rocky, round29940414, 0.9.3472 debug, ansible-core 2.21.6). |
| MakarenaLabs.wordpress | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940407, 0.9.3472 debug, ansible-core 2.21.6). |
| ahuffman.sat6_create_hosts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940416, 0.9.3472 debug, ansible-core 2.21.6). |
| alvistack.bitbucket | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940438, 0.9.3472 debug, ansible-core 2.21.6). |
| andrelohmann.root_colored_prompt | ✅ Clean (ubuntu, round29940477, 0.9.3472 debug, ansible-core 2.21.6). |
| andrewrothstein.elrepo | ✅ Clean (ubuntu, round29940397, 0.9.3472 debug, ansible-core 2.21.6). |
| andrewrothstein.goreleaser | ✅ Clean (rocky, round29940398, 0.9.3472 debug, ansible-core 2.21.6). |
| andrewrothstein.nettools | ✅ Clean (rocky, round29940452, 0.9.3472 debug, ansible-core 2.21.6). |
| ansibleguy.infra_mariadb | ✅ Clean (rocky, round29957418, 0.9.3919 debug, ansible-core 2.21.6). |
| azavea.memcached | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940403, 0.9.3472 debug, ansible-core 2.21.6). |
| babidi34.openclaw | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940428, 0.9.3472 debug, ansible-core 2.21.6). |
| bbatsche.MySQL | ✅ Clean (rocky, round29940476, 0.9.3472 debug, ansible-core 2.21.6). |
| bngsudheer.centos_base | ✅ Clean (ubuntu, round29940425, 0.9.3472 debug, ansible-core 2.21.6). |
| brianhartsock.avahi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940448, 0.9.3472 debug, ansible-core 2.21.6). |
| buluma.firefox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940451, 0.9.3472 debug, ansible-core 2.21.6). |
| buluma.gitlab_ce | ✅ Clean (rocky, round29940412, 0.9.3472 debug, ansible-core 2.21.6). |
| buluma.kernel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940401, 0.9.3472 debug, ansible-core 2.21.6). |
| buluma.maven | ✅ Clean (ubuntu, round29940453, 0.9.3472 debug, ansible-core 2.21.6). |
| buluma.perforce | ✅ Clean (rocky, round29940484, 0.9.3472 debug, ansible-core 2.21.6). |
| buluma.umask | ✅ Clean (ubuntu, round29940393, 0.9.3472 debug, ansible-core 2.21.6). |
| cchurch.uwsgi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940464, 0.9.3472 debug, ansible-core 2.21.6). |
| chrisvanmeer.certmonitor | ✅ Clean (ubuntu, round29957423, 0.9.3919 debug, ansible-core 2.21.6). |
| cmacrae.consul | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940426, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.asciinema | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940402, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.awsnuke | ✅ Clean (ubuntu, round29940413, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.checkov | ✅ Clean (rocky, round29940456, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.gcloudsdk | ✅ Clean (rocky, round29940400, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.locust | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940415, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.logrotate | ✅ Clean (ubuntu, round29940399, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.nodejs | ✅ Clean (rocky, round29940468, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940410, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.saws | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940465, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.scout | ✅ Clean (rocky, round29940396, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.serverspec | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957419, 0.9.3919 debug, ansible-core 2.21.6). |
| darkwizard242.simplescreenrecorder | ✅ Clean (ubuntu, round29940409, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.sslscan | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940408, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.subfinder | ✅ Clean (ubuntu, round29940405, 0.9.3472 debug, ansible-core 2.21.6). |
| darkwizard242.terraforming | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957420, 0.9.3919 debug, ansible-core 2.21.6). |
| diodonfrost.ohmyzsh | ✅ Clean (ubuntu, round29940433, 0.9.3472 debug, ansible-core 2.21.6). |
| elan.monitoring_blackbox_exporter | ✅ Clean (rocky, round29940434, 0.9.3472 debug, ansible-core 2.21.6). |
| elan.monitoring_promtail | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944930, 0.9.3556 debug, ansible-core 2.21.6). |
| entanet_devops.new_relic_apm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940443, 0.9.3472 debug, ansible-core 2.21.6). |
| eyebrowkang.garage | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940480, 0.9.3472 debug, ansible-core 2.21.6). |
| ezamriy.epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957421, 0.9.3919 debug, ansible-core 2.21.6). |
| fubarhouse.rust | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940474, 0.9.3472 debug, ansible-core 2.21.6). |
| gantsign.apt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940478, 0.9.3472 debug, ansible-core 2.21.6). |
| gantsign.terminator | ✅ Clean (ubuntu, round29940479, 0.9.3472 debug, ansible-core 2.21.6). |
| geerlingguy.sanoid | ✅ Clean (ubuntu, round29940445, 0.9.3472 debug, ansible-core 2.21.6). |
| howtodojo.acct | ✅ Clean (rocky, round29940482, 0.9.3472 debug, ansible-core 2.21.6). |
| indigo-dc.openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940429, 0.9.3472 debug, ansible-core 2.21.6). |
| infOpen.curl | ✅ Clean (ubuntu, round29940461, 0.9.3472 debug, ansible-core 2.21.6). |
| infOpen.transparent-huge-pages | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940486, 0.9.3472 debug, ansible-core 2.21.6). |
| infothrill.datadog_check_lynis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940470, 0.9.3472 debug, ansible-core 2.21.6). |
| infothrill.hd_idle | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940392, 0.9.3472 debug, ansible-core 2.21.6). |
| infothrill.runit | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940419, 0.9.3472 debug, ansible-core 2.21.6). |
| itnok.update_ubuntu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940460, 0.9.3472 debug, ansible-core 2.21.6). |
| jdauphant.dns | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940488, 0.9.3472 debug, ansible-core 2.21.6). |
| jtprogru.profile | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940483, 0.9.3472 debug, ansible-core 2.21.6). |
| manala.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940472, 0.9.3472 debug, ansible-core 2.21.6). |
| marvel-nccr.current_user | ✅ Clean (ubuntu, round29940473, 0.9.3472 debug, ansible-core 2.21.6). |
| mergermarket.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940440, 0.9.3472 debug, ansible-core 2.21.6). |
| mpataki.ha_aws | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940466, 0.9.3472 debug, ansible-core 2.21.6). |
| mrlesmithjr.kea-dhcp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940487, 0.9.3472 debug, ansible-core 2.21.6). |
| mtlynch_tinypilot | ❌ TF_APPLY_FAILED (ubuntu, round29940442, 0.9.3472 debug, ansible-core 2.21.6). |
| mullholland.pip | ✅ Clean (ubuntu, round29940447, 0.9.3472 debug, ansible-core 2.21.6). |
| nl2go.clickhouse | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940446, 0.9.3472 debug, ansible-core 2.21.6). |
| nl2go.hetzner_failover | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940423, 0.9.3472 debug, ansible-core 2.21.6). |
| nl2go.vpn_gateway | ✅ Clean (rocky, round29940422, 0.9.3472 debug, ansible-core 2.21.6). |
| oukooveu.libreswan | ✅ Clean (ubuntu, round29940449, 0.9.3472 debug, ansible-core 2.21.6). |
| pluggero.bibata_cursor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940427, 0.9.3472 debug, ansible-core 2.21.6). |
| pluggero.yazi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940430, 0.9.3472 debug, ansible-core 2.21.6). |
| pulp.pulp_rpm_prerequisites | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940435, 0.9.3472 debug, ansible-core 2.21.6). |
| radek_sprta.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940394, 0.9.3472 debug, ansible-core 2.21.6). |
| rolehippie.graylog_sidecar | ✅ Clean (ubuntu, round29940463, 0.9.3472 debug, ansible-core 2.21.6). |
| rolehippie.nullmailer | ✅ Clean (ubuntu, round29940457, 0.9.3472 debug, ansible-core 2.21.6). |
| roles-ansible.no_sleep | ✅ Clean (ubuntu, round29940459, 0.9.3472 debug, ansible-core 2.21.6). |
| severalnines.clustercontrol | ✅ Clean (rocky, round29940420, 0.9.3472 debug, ansible-core 2.21.6). |
| silverlogic.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940436, 0.9.3472 debug, ansible-core 2.21.6). |
| softasap.sa_loki | ✅ Clean (ubuntu, round29940421, 0.9.3472 debug, ansible-core 2.21.6). |
| thiagoalmeidasa.certbot_route53 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940467, 0.9.3472 debug, ansible-core 2.21.6). |
| thomashesry.ansible_logrotate | ✅ Clean (ubuntu, round29940441, 0.9.3472 debug, ansible-core 2.21.6). |
| thomasjpfan.docker-swarm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940458, 0.9.3472 debug, ansible-core 2.21.6). |
| tinyblargon.cpu_scaling_governor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940418, 0.9.3472 debug, ansible-core 2.21.6). |
| venafi.ansible_role_venafi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940417, 0.9.3472 debug, ansible-core 2.21.6). |
| volker-raschek.bind9 | ✅ Clean (ubuntu, round29940475, 0.9.3472 debug, ansible-core 2.21.6). |
| volker-raschek.git | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957422, 0.9.3919 debug, ansible-core 2.21.6). |
| volker-raschek.root | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940444, 0.9.3472 debug, ansible-core 2.21.6). |
| volker-raschek.sudo | ✅ Clean (ubuntu, round29940437, 0.9.3472 debug, ansible-core 2.21.6). |
| volker-raschek.unix_users | ✅ Clean (ubuntu, round29940439, 0.9.3472 debug, ansible-core 2.21.6). |
| wilmardo.plex | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940481, 0.9.3472 debug, ansible-core 2.21.6). |
| wittdennis.alpine_distro_upgrade | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940471, 0.9.3472 debug, ansible-core 2.21.6). |
| wtanaka.monit | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940469, 0.9.3472 debug, ansible-core 2.21.6). |
| wtanaka.vim | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940424, 0.9.3472 debug, ansible-core 2.21.6). |
| wunzeco.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940455, 0.9.3472 debug, ansible-core 2.21.6). |
| AlexeySetevoi.clickhouse | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940661, 0.9.3480 debug, ansible-core 2.21.6). |
| LukasGibb.s3cmd | ✅ Clean (ubuntu, round29940630, 0.9.3480 debug, ansible-core 2.21.6). |
| Oefenweb.shiny_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940645, 0.9.3480 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel9_ospp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940622, 0.9.3480 debug, ansible-core 2.21.6). |
| Stouts.redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940589, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.ansible | ✅ Clean (ubuntu, round29940642, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.apache | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940620, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.console | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940655, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940633, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.graphite | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940624, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.hostname | ✅ Clean (rocky, round29940597, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup_hw_vm_tools | ❌ TF_INIT_FAILED (ubuntu, round29941383, 0.9.3490 debug, ansible-core 2.21.6). |
| adfinis-sygroup.hwraid | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940676, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.ipmi | ✅ Clean (ubuntu, round29940660, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.motd | ✅ Clean (ubuntu, round29940650, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.network | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940677, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940636, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940674, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.ntp | ✅ Clean (ubuntu, round29940648, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.php_fpm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940641, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.rsyslog | ✅ Clean (ubuntu, round29940672, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.snmp | ✅ Clean (ubuntu, round29940600, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.ssh | ✅ Clean (rocky, round29940663, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940673, 0.9.3480 debug, ansible-core 2.21.6). |
| adfinis-sygroup.upgrade | ✅ Clean (ubuntu, round29940662, 0.9.3480 debug, ansible-core 2.21.6). |
| andrewrothstein_libvirt | ❌ TF_INIT_FAILED (ubuntu, round29941382, 0.9.3490 debug, ansible-core 2.21.6). |
| ansibleguy_infra_nftables | ❌ TF_APPLY_FAILED (ubuntu, round29940619, 0.9.3480 debug, ansible-core 2.21.6). |
| azavea.python-security | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940644, 0.9.3480 debug, ansible-core 2.21.6). |
| azavea.terraform | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940652, 0.9.3480 debug, ansible-core 2.21.6). |
| azmelanar.timezone | ✅ Clean (rocky, round29940667, 0.9.3480 debug, ansible-core 2.21.6). |
| benjamin-smith.aws-inspector-agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940588, 0.9.3480 debug, ansible-core 2.21.6). |
| buluma.mediawiki | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940643, 0.9.3480 debug, ansible-core 2.21.6). |
| buluma.node_red | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940657, 0.9.3480 debug, ansible-core 2.21.6). |
| chasinglogic.podman | ✅ Clean (rocky, round29940587, 0.9.3480 debug, ansible-core 2.21.6). |
| chrisvanmeer.atop | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940607, 0.9.3480 debug, ansible-core 2.21.6). |
| chrisvanmeer.tty_sessions | ✅ Clean (rocky, round29940659, 0.9.3480 debug, ansible-core 2.21.6). |
| consensys.geth | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940614, 0.9.3480 debug, ansible-core 2.21.6). |
| consensys.nethermind | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940617, 0.9.3480 debug, ansible-core 2.21.6). |
| cvi.thanos | ✅ Clean (ubuntu, round29940654, 0.9.3480 debug, ansible-core 2.21.6). |
| dbrennand.beszel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940590, 0.9.3480 debug, ansible-core 2.21.6). |
| dgibbs64.landscape_client | ✅ Clean (rocky, round29940627, 0.9.3480 debug, ansible-core 2.21.6). |
| djungle_io.godaddy_ansible_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940601, 0.9.3480 debug, ansible-core 2.21.6). |
| ecgalaxy.docker_compose | ✅ Clean (rocky, round29940621, 0.9.3480 debug, ansible-core 2.21.6). |
| elan.monitoring_alertmanager | ✅ Clean (rocky, round29940595, 0.9.3480 debug, ansible-core 2.21.6). |
| elan.monitoring_loki | ✅ Clean (rocky, round29940625, 0.9.3480 debug, ansible-core 2.21.6). |
| ericsysmin.yarn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940618, 0.9.3480 debug, ansible-core 2.21.6). |
| gantsign.audio | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940605, 0.9.3480 debug, ansible-core 2.21.6). |
| gantsign.maven-notifier | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940628, 0.9.3480 debug, ansible-core 2.21.6). |
| gantsign.timezone | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940591, 0.9.3480 debug, ansible-core 2.21.6). |
| githubixx.cfssl | ✅ Clean (rocky, round29940631, 0.9.3480 debug, ansible-core 2.21.6). |
| grycap.slurm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940623, 0.9.3480 debug, ansible-core 2.21.6). |
| iroquoisorg.env | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940637, 0.9.3480 debug, ansible-core 2.21.6). |
| jacoelho.stunnel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940640, 0.9.3480 debug, ansible-core 2.21.6). |
| jgeusebroek.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940606, 0.9.3480 debug, ansible-core 2.21.6). |
| jobscore.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940583, 0.9.3480 debug, ansible-core 2.21.6). |
| jtyr.grub_cmdline | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940586, 0.9.3480 debug, ansible-core 2.21.6). |
| lean_delivery.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940612, 0.9.3480 debug, ansible-core 2.21.6). |
| mambaorg.micromamba | ✅ Clean (ubuntu, round29940592, 0.9.3480 debug, ansible-core 2.21.6). |
| manala.ansible_galaxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940616, 0.9.3480 debug, ansible-core 2.21.6). |
| manala.mount | ✅ Clean (ubuntu, round29940646, 0.9.3480 debug, ansible-core 2.21.6). |
| manala.phpredisadmin | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940634, 0.9.3480 debug, ansible-core 2.21.6). |
| manala.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940594, 0.9.3480 debug, ansible-core 2.21.6). |
| mergermarket.ebs_volumes | ✅ Clean (rocky, round29940665, 0.9.3480 debug, ansible-core 2.21.6). |
| mk-ansible-roles.disk-init | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940647, 0.9.3480 debug, ansible-core 2.21.6). |
| mrlesmithjr.mariadb_galera_cluster | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941463, 0.9.3492 debug, ansible-core 2.21.6). |
| ogerbron.satellite6_content_views | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940608, 0.9.3480 debug, ansible-core 2.21.6). |
| openmicroscopy.deploy_archive | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940593, 0.9.3480 debug, ansible-core 2.21.6). |
| openmicroscopy.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940626, 0.9.3480 debug, ansible-core 2.21.6). |
| paloaltonetworks.spatula | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940653, 0.9.3480 debug, ansible-core 2.21.6). |
| pluggero.lazygit | ✅ Clean (ubuntu, round29940602, 0.9.3480 debug, ansible-core 2.21.6). |
| robertdebock.collectd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940675, 0.9.3480 debug, ansible-core 2.21.6). |
| robertdebock.openbao_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940611, 0.9.3480 debug, ansible-core 2.21.6). |
| robgmills.pure-ftpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940603, 0.9.3480 debug, ansible-core 2.21.6). |
| sansible.aws_ec2_perf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940671, 0.9.3480 debug, ansible-core 2.21.6). |
| sansible.vernemq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940610, 0.9.3480 debug, ansible-core 2.21.6). |
| searchmetrics.ansible-role-docker-clickhouse | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940632, 0.9.3480 debug, ansible-core 2.21.6). |
| suzuki-shunsuke.rbenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940615, 0.9.3480 debug, ansible-core 2.21.6). |
| thulium_drake.motd | ✅ Clean (ubuntu, round29940656, 0.9.3480 debug, ansible-core 2.21.6). |
| thulium_drake.nullmailer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940613, 0.9.3480 debug, ansible-core 2.21.6). |
| tinyblargon.docker_deploy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941265, 0.9.3488 debug, ansible-core 2.21.6). |
| tinyblargon_qemu_guest_agent | ❌ TF_APPLY_FAILED (ubuntu, round29940635, 0.9.3480 debug, ansible-core 2.21.6). |
| tschifftner.common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940629, 0.9.3480 debug, ansible-core 2.21.6). |
| tschoonj.ansible_role_guacamole_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940638, 0.9.3480 debug, ansible-core 2.21.6). |
| valentinzberea.wordpress | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940687, 0.9.3480 debug, ansible-core 2.21.6). |
| vcc_caeit.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940609, 0.9.3480 debug, ansible-core 2.21.6). |
| woohgit.teleport | ✅ Clean (ubuntu, round29940604, 0.9.3480 debug, ansible-core 2.21.6). |
| wtanaka.apache-flink | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940598, 0.9.3480 debug, ansible-core 2.21.6). |
| wunzeco.cassandra | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940668, 0.9.3480 debug, ansible-core 2.21.6). |
| wunzeco_docker | ❌ TF_INIT_FAILED (ubuntu, round29941381, 0.9.3490 debug, ansible-core 2.21.6). |
| wunzeco.kong | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940670, 0.9.3480 debug, ansible-core 2.21.6). |
| yourlabs.aptrepo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940666, 0.9.3480 debug, ansible-core 2.21.6). |
| yourlabs.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941264, 0.9.3488 debug, ansible-core 2.21.6). |
| yourlabs.firewall | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29940596, 0.9.3480 debug, ansible-core 2.21.6). |
| yourlabs.pip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940651, 0.9.3480 debug, ansible-core 2.21.6). |
| yourlabs.timer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29940639, 0.9.3480 debug, ansible-core 2.21.6). |
| AerisCloud.repos | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941292, 0.9.3488 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-interface | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941319, 0.9.3488 debug, ansible-core 2.21.6). |
| RedHatOfficial_rhel9_cis_server_l1 | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29941240, 0.9.3488 debug, ansible-core 2.21.6). |
| Rheinwerk.ulimits_setup | ✅ Clean (ubuntu, round29941279, 0.9.3488 debug, ansible-core 2.21.6). |
| Stouts.backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941283, 0.9.3488 debug, ansible-core 2.21.6). |
| TypistTech.trellis-cloudflare-origin-ca | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941321, 0.9.3488 debug, ansible-core 2.21.6). |
| adfinis-sygroup.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941270, 0.9.3488 debug, ansible-core 2.21.6). |
| adfinis-sygroup.rpcbind | ✅ Clean (rocky, round29941286, 0.9.3488 debug, ansible-core 2.21.6). |
| adfinis-sygroup.users | ✅ Clean (ubuntu, round29941325, 0.9.3488 debug, ansible-core 2.21.6). |
| alvistack.containers_common | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941301, 0.9.3488 debug, ansible-core 2.21.6). |
| alvistack.crun | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941293, 0.9.3488 debug, ansible-core 2.21.6). |
| amritsingh.eye | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941252, 0.9.3488 debug, ansible-core 2.21.6). |
| amritsingh.mongo_s3_backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941297, 0.9.3488 debug, ansible-core 2.21.6). |
| andrewrothstein.ipxe | ✅ Clean (ubuntu, round29941323, 0.9.3488 debug, ansible-core 2.21.6). |
| andrewrothstein.protoc | ✅ Clean (ubuntu, round29941303, 0.9.3488 debug, ansible-core 2.21.6). |
| andrewrothstein_qemu | ❌ TF_INIT_FAILED (ubuntu, round29941384, 0.9.3490 debug, ansible-core 2.21.6). |
| andrewrothstein.wget | ✅ Clean (rocky, round29941296, 0.9.3488 debug, ansible-core 2.21.6). |
| ansibleguy.infra_nftables | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941261, 0.9.3488 debug, ansible-core 2.21.6). |
| baztian.pip_venv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941269, 0.9.3488 debug, ansible-core 2.21.6). |
| bodsch.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941287, 0.9.3488 debug, ansible-core 2.21.6). |
| bodsch.monitoring_plugins | ✅ Clean (rocky, round29941316, 0.9.3488 debug, ansible-core 2.21.6). |
| buluma.apt_repository | ✅ Clean (rocky, round29941288, 0.9.3488 debug, ansible-core 2.21.6). |
| chrisvanmeer.hashicorp | ✅ Clean (rocky, round29941250, 0.9.3488 debug, ansible-core 2.21.6). |
| consensys.erigon | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941290, 0.9.3488 debug, ansible-core 2.21.6). |
| darkwizard242_vagrant | ❌ TF_INIT_FAILED (ubuntu, round29941376, 0.9.3490 debug, ansible-core 2.21.6). |
| dbrennand.caddy_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941320, 0.9.3488 debug, ansible-core 2.21.6). |
| diodonfrost.vagrant | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941253, 0.9.3488 debug, ansible-core 2.21.6). |
| ericsysmin.cfnbootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942563, 0.9.3521 debug, ansible-core 2.21.6). |
| ericsysmin.gcsfuse | ✅ Clean (ubuntu, round29941313, 0.9.3488 debug, ansible-core 2.21.6). |
| f5devcentral.bigiq_onboard | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941304, 0.9.3488 debug, ansible-core 2.21.6). |
| gantsign.pwquality | ✅ Clean (ubuntu, round29941315, 0.9.3488 debug, ansible-core 2.21.6). |
| gantsign.sdkman_init | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941281, 0.9.3488 debug, ansible-core 2.21.6). |
| ggiinnoo.remi_repo | ✅ Clean (rocky, round29941284, 0.9.3488 debug, ansible-core 2.21.6). |
| guidugli.banner | ✅ Clean (rocky, round29941294, 0.9.3488 debug, ansible-core 2.21.6). |
| hashbangcode.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941299, 0.9.3488 debug, ansible-core 2.21.6). |
| idealista.airflow-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941310, 0.9.3488 debug, ansible-core 2.21.6). |
| idealista.clickhouse | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941326, 0.9.3488 debug, ansible-core 2.21.6). |
| idealista.monit-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941308, 0.9.3488 debug, ansible-core 2.21.6). |
| idealista.oracle_instant_client_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941311, 0.9.3488 debug, ansible-core 2.21.6). |
| idealista.rsyslog_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941314, 0.9.3488 debug, ansible-core 2.21.6). |
| iroquoisorg.users | ✅ Clean (ubuntu, round29941309, 0.9.3488 debug, ansible-core 2.21.6). |
| jindrichskupa.ansible_developer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941300, 0.9.3488 debug, ansible-core 2.21.6). |
| jobscore.passenger_nginx | ✅ Clean (ubuntu, round29941251, 0.9.3488 debug, ansible-core 2.21.6). |
| jpnewman.elk-topbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941332, 0.9.3488 debug, ansible-core 2.21.6). |
| l3d.role_install_workstaton_packages | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941275, 0.9.3488 debug, ansible-core 2.21.6). |
| l3d.role_pulseaudio_archlinux | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941278, 0.9.3488 debug, ansible-core 2.21.6). |
| labpositiva.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941312, 0.9.3488 debug, ansible-core 2.21.6). |
| liksi.mount_data_disk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941295, 0.9.3488 debug, ansible-core 2.21.6). |
| manala.sqlite | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941302, 0.9.3488 debug, ansible-core 2.21.6). |
| mtlynch.tinypilot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941259, 0.9.3488 debug, ansible-core 2.21.6). |
| nginxinc.nginx_app_protect | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941277, 0.9.3488 debug, ansible-core 2.21.6). |
| nl2go.clickhouse_backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941289, 0.9.3488 debug, ansible-core 2.21.6). |
| olipinski.smartd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941282, 0.9.3488 debug, ansible-core 2.21.6). |
| ontic.exim | ✅ Clean (ubuntu, round29941307, 0.9.3488 debug, ansible-core 2.21.6). |
| robertdebock_gnome | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29941232, 0.9.3488 debug, ansible-core 2.21.6). |
| robertdebock.lynis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941285, 0.9.3488 debug, ansible-core 2.21.6). |
| robertdebock.nfsserver | ✅ Clean (ubuntu, round29941291, 0.9.3488 debug, ansible-core 2.21.6). |
| rolehippie.syncthing | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941306, 0.9.3488 debug, ansible-core 2.21.6). |
| rolehippie.yq | ✅ Clean (rocky, round29941324, 0.9.3488 debug, ansible-core 2.21.6). |
| sansible.ansible | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941280, 0.9.3488 debug, ansible-core 2.21.6). |
| sansible.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941276, 0.9.3488 debug, ansible-core 2.21.6). |
| sansible.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941273, 0.9.3488 debug, ansible-core 2.21.6). |
| sorrowless.prometheus_postgres_exporter | ✅ Clean (rocky, round29941318, 0.9.3488 debug, ansible-core 2.21.6). |
| steamulo.sftpgo | ✅ Clean (ubuntu, round29941317, 0.9.3488 debug, ansible-core 2.21.6). |
| supertarto.apache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941322, 0.9.3488 debug, ansible-core 2.21.6). |
| tehtbl.reboot | ✅ Clean (ubuntu, round29941305, 0.9.3488 debug, ansible-core 2.21.6). |
| tinyblargon.qemu_guest_agent | ✅ Clean (rocky, round29941262, 0.9.3488 debug, ansible-core 2.21.6). |
| uchida.nvidia-container-runtime | ✅ Clean (rocky, round29941468, 0.9.3492 debug, ansible-core 2.21.6). |
| wittdennis.install_etcdctl | ✅ Clean (rocky, round29941298, 0.9.3488 debug, ansible-core 2.21.6). |
| wittdennis.node_exporter | ✅ Clean (rocky, round29941272, 0.9.3488 debug, ansible-core 2.21.6). |
| wittdennis.wireguard_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941267, 0.9.3488 debug, ansible-core 2.21.6). |
| wunzeco.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941271, 0.9.3488 debug, ansible-core 2.21.6). |
| Oefenweb.autossh_tunnel_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941398, 0.9.3490 debug, ansible-core 2.21.6). |
| Oefenweb.gnu_parallel | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941454, 0.9.3490 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel8_ospp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941392, 0.9.3490 debug, ansible-core 2.21.6). |
| Rheinwerk.aws_jdk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941456, 0.9.3490 debug, ansible-core 2.21.6). |
| Rheinwerk.haproxy22 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941397, 0.9.3490 debug, ansible-core 2.21.6). |
| Rheinwerk.update_rs_collector_ng_config | ✅ Clean (rocky, round29941436, 0.9.3490 debug, ansible-core 2.21.6). |
| Stouts.deploy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941447, 0.9.3490 debug, ansible-core 2.21.6). |
| William-Yeh.uwsgi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941400, 0.9.3490 debug, ansible-core 2.21.6). |
| Yannik.enable-standard-cronjobs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941414, 0.9.3490 debug, ansible-core 2.21.6). |
| adriagalin.timezone | ✅ Clean (ubuntu, round29941427, 0.9.3490 debug, ansible-core 2.21.6). |
| ahuffman.patching | ✅ Clean (rocky, round29941458, 0.9.3490 debug, ansible-core 2.21.6). |
| alexey-medvedchikov.pgbouncer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941461, 0.9.3490 debug, ansible-core 2.21.6). |
| alexey-medvedchikov.rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941453, 0.9.3490 debug, ansible-core 2.21.6). |
| andrewrothstein.ca_certs | ✅ Clean (ubuntu, round29941463, 0.9.3490 debug, ansible-core 2.21.6). |
| andrewrothstein.julia | ✅ Clean (rocky, round29941432, 0.9.3490 debug, ansible-core 2.21.6). |
| andrewrothstein.nerdctl | ✅ Clean (ubuntu, round29941431, 0.9.3490 debug, ansible-core 2.21.6). |
| andrewrothstein.sonarscannercli | ✅ Clean (ubuntu, round29941433, 0.9.3490 debug, ansible-core 2.21.6). |
| ansible-network.vyos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941437, 0.9.3490 debug, ansible-core 2.21.6). |
| ansibleguy.infra_apache | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941455, 0.9.3490 debug, ansible-core 2.21.6). |
| ansibleguy.infra_docker_minimal | ✅ Clean (rocky, round29941446, 0.9.3490 debug, ansible-core 2.21.6). |
| brentwg.packages | ✅ Clean (ubuntu, round29941441, 0.9.3490 debug, ansible-core 2.21.6). |
| buluma_ruby_gems | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29947075, 0.9.3582 debug, ansible-core 2.21.6). |
| buluma.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941422, 0.9.3490 debug, ansible-core 2.21.6). |
| ccdc.cpp_troubleshooting_tools | ✅ Clean (rocky, round29941460, 0.9.3490 debug, ansible-core 2.21.6). |
| chrisevett.inspec | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941434, 0.9.3490 debug, ansible-core 2.21.6). |
| chusiang.php7 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941438, 0.9.3490 debug, ansible-core 2.21.6). |
| coopdevs.ansible_restic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941424, 0.9.3490 debug, ansible-core 2.21.6). |
| darkwizard242.bravebrowser | ✅ Clean (ubuntu, round29941443, 0.9.3490 debug, ansible-core 2.21.6). |
| darkwizard242.cloc | ✅ Clean (ubuntu, round29941393, 0.9.3490 debug, ansible-core 2.21.6). |
| darkwizard242.keybase | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941477, 0.9.3492 debug, ansible-core 2.21.6). |
| darkwizard242.mkcert | ✅ Clean (rocky, round29941420, 0.9.3490 debug, ansible-core 2.21.6). |
| darkwizard242.onepassword | ✅ Clean (ubuntu, round29941387, 0.9.3490 debug, ansible-core 2.21.6). |
| darkwizard242.stacer | ✅ Clean (rocky, round29941408, 0.9.3490 debug, ansible-core 2.21.6). |
| darkwizard242.syft | ✅ Clean (rocky, round29941406, 0.9.3490 debug, ansible-core 2.21.6). |
| ecgalaxy.aws_workspace_tweaks | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941399, 0.9.3490 debug, ansible-core 2.21.6). |
| elan.secure_sshd | ✅ Clean (rocky, round29941442, 0.9.3490 debug, ansible-core 2.21.6). |
| ezamriy.vbox_guest | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941373, 0.9.3490 debug, ansible-core 2.21.6). |
| grycap.nomad | ✅ Clean (ubuntu, round29941467, 0.9.3490 debug, ansible-core 2.21.6). |
| hadenlabs_common | ❌ TF_INIT_FAILED (ubuntu, round29941445, 0.9.3490 debug, ansible-core 2.21.6). |
| hurricanehrndz.pam_yubikey | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941466, 0.9.3490 debug, ansible-core 2.21.6). |
| hussainweb.chezmoi | ✅ Clean (rocky, round29941450, 0.9.3490 debug, ansible-core 2.21.6). |
| idiv-biodiversity.locale | ✅ Clean (ubuntu, round29941429, 0.9.3490 debug, ansible-core 2.21.6). |
| idiv-biodiversity.nvidia-driver | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941390, 0.9.3490 debug, ansible-core 2.21.6). |
| idiv-biodiversity.repo-xcat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941417, 0.9.3490 debug, ansible-core 2.21.6). |
| ikke_t.container_image_cleanup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941395, 0.9.3490 debug, ansible-core 2.21.6). |
| jahrik.nerd_fonts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941428, 0.9.3490 debug, ansible-core 2.21.6). |
| jimbydamonk.libselinux-python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941396, 0.9.3490 debug, ansible-core 2.21.6). |
| l3d.install_firefox | ✅ Clean (ubuntu, round29941449, 0.9.3490 debug, ansible-core 2.21.6). |
| libre_ops.wal2json | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941403, 0.9.3490 debug, ansible-core 2.21.6). |
| lifeofguenter.php7-cli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941402, 0.9.3490 debug, ansible-core 2.21.6). |
| lisael.ansible_traefikee | ✅ Clean (rocky, round29941444, 0.9.3490 debug, ansible-core 2.21.6). |
| lukas-bednar.nested_virtualization | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941374, 0.9.3490 debug, ansible-core 2.21.6). |
| manala.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941464, 0.9.3490 debug, ansible-core 2.21.6). |
| manala.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941410, 0.9.3490 debug, ansible-core 2.21.6). |
| manala.maxscale | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941407, 0.9.3490 debug, ansible-core 2.21.6). |
| manala.thumbor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941425, 0.9.3490 debug, ansible-core 2.21.6). |
| maxlareo.chkrootkit | ✅ Clean (ubuntu, round29941439, 0.9.3490 debug, ansible-core 2.21.6). |
| mergermarket.cloudwatch_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941465, 0.9.3490 debug, ansible-core 2.21.6). |
| michaelpporter.certbot_cloudflare | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941452, 0.9.3490 debug, ansible-core 2.21.6). |
| mlangry.google-chrome | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941401, 0.9.3490 debug, ansible-core 2.21.6). |
| nikosch86_proxmox_backup_server | ❌ TF_INIT_FAILED (ubuntu, round29941457, 0.9.3490 debug, ansible-core 2.21.6). |
| openmicroscopy.postgresql_backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941413, 0.9.3490 debug, ansible-core 2.21.6). |
| papanito.cloudflared | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941416, 0.9.3490 debug, ansible-core 2.21.6). |
| pluggero_wireshark | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29957425, 0.9.3919 debug, ansible-core 2.21.6). |
| rileyschuit.rpi-opensprinkler | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941404, 0.9.3490 debug, ansible-core 2.21.6). |
| robertdebock.filesystem | ✅ Clean (ubuntu, round29941411, 0.9.3490 debug, ansible-core 2.21.6). |
| robertdebock.vault_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941470, 0.9.3490 debug, ansible-core 2.21.6). |
| rolehippie.github_runner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941386, 0.9.3490 debug, ansible-core 2.21.6). |
| sansible.amazon_inspector_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941426, 0.9.3490 debug, ansible-core 2.21.6). |
| sansible.composer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941448, 0.9.3490 debug, ansible-core 2.21.6). |
| sansible.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941421, 0.9.3490 debug, ansible-core 2.21.6). |
| sansible.newrelic_agent_php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941468, 0.9.3490 debug, ansible-core 2.21.6). |
| shelleg.activemq | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941418, 0.9.3490 debug, ansible-core 2.21.6). |
| snyssen.oh-my-zsh-p10k | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941391, 0.9.3490 debug, ansible-core 2.21.6). |
| sourcejedi.etckeeper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941394, 0.9.3490 debug, ansible-core 2.21.6). |
| stephdewit.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941430, 0.9.3490 debug, ansible-core 2.21.6). |
| stephdewit.sshca | ✅ Clean (rocky, round29941440, 0.9.3490 debug, ansible-core 2.21.6). |
| tcharl.ansible_securehost | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941462, 0.9.3490 debug, ansible-core 2.21.6). |
| torian.nomad | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941435, 0.9.3490 debug, ansible-core 2.21.6). |
| uZer.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941451, 0.9.3490 debug, ansible-core 2.21.6). |
| udelarinterior.jitsi_meet | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941412, 0.9.3490 debug, ansible-core 2.21.6). |
| vantaworks.goss | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941405, 0.9.3490 debug, ansible-core 2.21.6). |
| wunzeco.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941415, 0.9.3490 debug, ansible-core 2.21.6). |
| wunzeco.users | ✅ Clean (rocky, round29941388, 0.9.3490 debug, ansible-core 2.21.6). |
| xolyu.mariadb | ✅ Clean (ubuntu, round29941389, 0.9.3490 debug, ansible-core 2.21.6). |
| ypsman.aws_cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941419, 0.9.3490 debug, ansible-core 2.21.6). |
| ypsman.resolv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941469, 0.9.3490 debug, ansible-core 2.21.6). |
| 6nsh.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941496, 0.9.3492 debug, ansible-core 2.21.6). |
| ANXS.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941485, 0.9.3492 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.docker | ✅ Clean (rocky, round29941550, 0.9.3492 debug, ansible-core 2.21.6). |
| HanXHX.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941478, 0.9.3492 debug, ansible-core 2.21.6). |
| Oefenweb.apparmor | ✅ Clean (ubuntu, round29941557, 0.9.3492 debug, ansible-core 2.21.6). |
| Turgon37.apache2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941530, 0.9.3492 debug, ansible-core 2.21.6). |
| abims_sbr.sequenceserver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941509, 0.9.3492 debug, ansible-core 2.21.6). |
| adfinis-sygroup.epel | ✅ Clean (ubuntu, round29941501, 0.9.3492 debug, ansible-core 2.21.6). |
| adfinis-sygroup.gitlab_runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941491, 0.9.3492 debug, ansible-core 2.21.6). |
| adfinis-sygroup.hw_vm_tools | ✅ Clean (ubuntu, round29941473, 0.9.3492 debug, ansible-core 2.21.6). |
| alvistack.git | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941483, 0.9.3492 debug, ansible-core 2.21.6). |
| alvistack.obs_studio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941551, 0.9.3492 debug, ansible-core 2.21.6). |
| andrewrothstein.kubernetes | ✅ Clean (ubuntu, round29941489, 0.9.3492 debug, ansible-core 2.21.6). |
| andrewrothstein.libvirt | ✅ Clean (rocky, round29941472, 0.9.3492 debug, ansible-core 2.21.6). |
| andrewrothstein.qemu | ✅ Clean (rocky, round29941474, 0.9.3492 debug, ansible-core 2.21.6). |
| andrewrothstein.virtualbox | ✅ Clean (ubuntu, round29941503, 0.9.3492 debug, ansible-core 2.21.6). |
| ansible-lockdown.rhel8_stig | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941527, 0.9.3492 debug, ansible-core 2.21.6). |
| arillso.localization | ✅ Clean (rocky, round29941504, 0.9.3492 debug, ansible-core 2.21.6). |
| azavea.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941559, 0.9.3492 debug, ansible-core 2.21.6). |
| badsectorlabs.ludus_elastic_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941494, 0.9.3492 debug, ansible-core 2.21.6). |
| badsectorlabs_ludus_elastic_container | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29963625, 0.9.4001 debug, ansible-core 2.21.6). |
| bennojoy.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941484, 0.9.3492 debug, ansible-core 2.21.6). |
| buluma.ad_auth | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941616, 0.9.3500 debug, ansible-core 2.21.6). |
| buluma.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941545, 0.9.3492 debug, ansible-core 2.21.6). |
| ccdc.macos_cpp_developer_mode | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941510, 0.9.3492 debug, ansible-core 2.21.6). |
| ccdc.system_python | ✅ Clean (rocky, round29941486, 0.9.3492 debug, ansible-core 2.21.6). |
| cchurch.django | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941558, 0.9.3492 debug, ansible-core 2.21.6). |
| chaosmail.sublime-text | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941480, 0.9.3492 debug, ansible-core 2.21.6). |
| chrisvanmeer.snmpd | ✅ Clean (ubuntu, round29941529, 0.9.3492 debug, ansible-core 2.21.6). |
| craigpearson.trellis_ca_certificates | ✅ Clean (ubuntu, round29941507, 0.9.3492 debug, ansible-core 2.21.6). |
| darkwizard242.grype | ✅ Clean (ubuntu, round29941539, 0.9.3492 debug, ansible-core 2.21.6). |
| darkwizard242.kubeadm | ✅ Clean (ubuntu, round29941553, 0.9.3492 debug, ansible-core 2.21.6). |
| darkwizard242.kubectl | ✅ Clean (rocky, round29941536, 0.9.3492 debug, ansible-core 2.21.6). |
| darkwizard242.lens | ✅ Clean (rocky, round29941552, 0.9.3492 debug, ansible-core 2.21.6). |
| darkwizard242.msteams | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941513, 0.9.3492 debug, ansible-core 2.21.6). |
| darkwizard242.ulauncher | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941537, 0.9.3492 debug, ansible-core 2.21.6). |
| darkwizard242.vagrant | ✅ Clean (ubuntu, round29941614, 0.9.3500 debug, ansible-core 2.21.6). |
| darkwizard242.virtualbox | ✅ Clean (rocky, round29941470, 0.9.3492 debug, ansible-core 2.21.6). |
| deekayen.alagent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941531, 0.9.3492 debug, ansible-core 2.21.6). |
| dgibbs64.postfix_send_only_relay | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941542, 0.9.3492 debug, ansible-core 2.21.6). |
| dockpack.base_java8 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941520, 0.9.3492 debug, ansible-core 2.21.6). |
| ericsysmin.epel | ✅ Clean (ubuntu, round29941511, 0.9.3492 debug, ansible-core 2.21.6). |
| ericsysmin.kompose | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941502, 0.9.3492 debug, ansible-core 2.21.6). |
| galaxyproject.opendkim | ✅ Clean (ubuntu, round29941521, 0.9.3492 debug, ansible-core 2.21.6). |
| galaxyproject.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941620, 0.9.3500 debug, ansible-core 2.21.6). |
| geerlingguy.gogs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941540, 0.9.3492 debug, ansible-core 2.21.6). |
| geerlingguy.php-pear | ✅ Clean (rocky, round29941492, 0.9.3492 debug, ansible-core 2.21.6). |
| geoffreyvanwyk.php | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941535, 0.9.3492 debug, ansible-core 2.21.6). |
| githubixx.etcd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941618, 0.9.3500 debug, ansible-core 2.21.6). |
| hadenlabs.authorization | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941621, 0.9.3500 debug, ansible-core 2.21.6). |
| hadenlabs.common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941615, 0.9.3500 debug, ansible-core 2.21.6). |
| humio.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941495, 0.9.3492 debug, ansible-core 2.21.6). |
| idiv-biodiversity.hosts | ✅ Clean (rocky, round29941508, 0.9.3492 debug, ansible-core 2.21.6). |
| idiv-biodiversity.sysstat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941479, 0.9.3492 debug, ansible-core 2.21.6). |
| infOpen.sysfs | ✅ Clean (rocky, round29941526, 0.9.3492 debug, ansible-core 2.21.6). |
| iroquoisorg.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941512, 0.9.3492 debug, ansible-core 2.21.6). |
| jtprogru.admins_access | ✅ Clean (ubuntu, round29941523, 0.9.3492 debug, ansible-core 2.21.6). |
| jtprogru.hosts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941617, 0.9.3500 debug, ansible-core 2.21.6). |
| jtprogru.install_elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941554, 0.9.3492 debug, ansible-core 2.21.6). |
| juwai.common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941498, 0.9.3492 debug, ansible-core 2.21.6). |
| libre_ops.multi_redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941505, 0.9.3492 debug, ansible-core 2.21.6). |
| lifeofguenter.php7-fpm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941560, 0.9.3492 debug, ansible-core 2.21.6). |
| lucasmaurice.linux_motd | ✅ Clean (rocky, round29941562, 0.9.3492 debug, ansible-core 2.21.6). |
| manala.systemd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941519, 0.9.3492 debug, ansible-core 2.21.6). |
| maxhoesel.smb_mount | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941518, 0.9.3492 debug, ansible-core 2.21.6). |
| mergermarket.npm_client | ✅ Clean (rocky, round29941534, 0.9.3492 debug, ansible-core 2.21.6). |
| mrlesmithjr.snmpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941506, 0.9.3492 debug, ansible-core 2.21.6). |
| nephelaiio.rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941493, 0.9.3492 debug, ansible-core 2.21.6). |
| nephosolutions.sshguard | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941481, 0.9.3492 debug, ansible-core 2.21.6). |
| nikosch86.proxmox_backup_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941476, 0.9.3492 debug, ansible-core 2.21.6). |
| nsg.graphite | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941532, 0.9.3492 debug, ansible-core 2.21.6). |
| nusenu.relayor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941497, 0.9.3492 debug, ansible-core 2.21.6). |
| oatakan.rhel_template_build | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941465, 0.9.3492 debug, ansible-core 2.21.6). |
| officel.ulimit | ✅ Clean (ubuntu, round29941570, 0.9.3492 debug, ansible-core 2.21.6). |
| openmicroscopy.logrotate | ✅ Clean (rocky, round29941544, 0.9.3492 debug, ansible-core 2.21.6). |
| pegasyseng.hyperledger_besu | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941517, 0.9.3492 debug, ansible-core 2.21.6). |
| pluggero.burpsuite | ✅ Clean (ubuntu, round29941547, 0.9.3492 debug, ansible-core 2.21.6). |
| pluggero.git | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941490, 0.9.3492 debug, ansible-core 2.21.6). |
| pluggero.i3wm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941549, 0.9.3492 debug, ansible-core 2.21.6). |
| robertdebock.artifactory | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941499, 0.9.3492 debug, ansible-core 2.21.6). |
| robertdebock.dhcpd | ✅ Clean (ubuntu, round29941487, 0.9.3492 debug, ansible-core 2.21.6). |
| sansible.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941548, 0.9.3492 debug, ansible-core 2.21.6). |
| simoncaron.pve_apcupsd | ✅ Clean (ubuntu, round29941467, 0.9.3492 debug, ansible-core 2.21.6). |
| simoncaron.pve_permissions | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941469, 0.9.3492 debug, ansible-core 2.21.6). |
| t2d.raspotify | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941528, 0.9.3492 debug, ansible-core 2.21.6). |
| thulium_drake.sshd | ✅ Clean (rocky, round29941514, 0.9.3492 debug, ansible-core 2.21.6). |
| tinyblargon.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941538, 0.9.3492 debug, ansible-core 2.21.6). |
| torian.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941561, 0.9.3492 debug, ansible-core 2.21.6). |
| trfore.mongodb_install | ✅ Clean (rocky, round29941524, 0.9.3492 debug, ansible-core 2.21.6). |
| veselahouba.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941619, 0.9.3500 debug, ansible-core 2.21.6). |
| webarchitect609.k8slens | ✅ Clean (ubuntu, round29944008, 0.9.3541 debug, ansible-core 2.21.6). |
| wunzeco.consul | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941546, 0.9.3492 debug, ansible-core 2.21.6). |
| wunzeco.consul-template | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941555, 0.9.3492 debug, ansible-core 2.21.6). |
| wunzeco.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941471, 0.9.3492 debug, ansible-core 2.21.6). |
| wunzeco.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941541, 0.9.3492 debug, ansible-core 2.21.6). |
| wunzeco.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941488, 0.9.3492 debug, ansible-core 2.21.6). |
| wunzeco.registrator | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941556, 0.9.3492 debug, ansible-core 2.21.6). |
| yauh.java8 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941522, 0.9.3492 debug, ansible-core 2.21.6). |
| Aisbergg.beats | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941695, 0.9.3500 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-bgp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941662, 0.9.3500 debug, ansible-core 2.21.6). |
| MindPointGroup.amazon2_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941682, 0.9.3500 debug, ansible-core 2.21.6). |
| MindPointGroup.rhel8_stig | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941646, 0.9.3500 debug, ansible-core 2.21.6). |
| MindPointGroup.suse15_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941628, 0.9.3500 debug, ansible-core 2.21.6). |
| Oefenweb.git_lfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941696, 0.9.3500 debug, ansible-core 2.21.6). |
| Oefenweb.user | ✅ Clean (rocky, round29941631, 0.9.3500 debug, ansible-core 2.21.6). |
| William-Yeh.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941626, 0.9.3500 debug, ansible-core 2.21.6). |
| ableton.sccache | ✅ Clean (ubuntu, round29941636, 0.9.3500 debug, ansible-core 2.21.6). |
| acch.spectrum_scale | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941664, 0.9.3500 debug, ansible-core 2.21.6). |
| adfinis-sygroup.groups | ✅ Clean (ubuntu, round29941704, 0.9.3500 debug, ansible-core 2.21.6). |
| adfinis-sygroup.libvirt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941673, 0.9.3500 debug, ansible-core 2.21.6). |
| agoloncser.ubuntu_ppa | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941643, 0.9.3500 debug, ansible-core 2.21.6). |
| alecunsolo.chezmoi | ✅ Clean (rocky, round29941701, 0.9.3500 debug, ansible-core 2.21.6). |
| alvistack.bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941692, 0.9.3500 debug, ansible-core 2.21.6). |
| alvistack.python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941709, 0.9.3500 debug, ansible-core 2.21.6). |
| alvistack.timezone | ✅ Clean (ubuntu, round29941712, 0.9.3500 debug, ansible-core 2.21.6). |
| andrewrothstein.htpasswd-deps | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941676, 0.9.3500 debug, ansible-core 2.21.6). |
| andrewrothstein.maven | ✅ Clean (ubuntu, round29941690, 0.9.3500 debug, ansible-core 2.21.6). |
| ansibleguy.linux_ufw | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941659, 0.9.3500 debug, ansible-core 2.21.6). |
| brentwg.powershell | ✅ Clean (rocky, round29941663, 0.9.3500 debug, ansible-core 2.21.6). |
| buluma.sensu | ✅ Clean (ubuntu, round29941706, 0.9.3500 debug, ansible-core 2.21.6). |
| bytepark.netdata | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941685, 0.9.3500 debug, ansible-core 2.21.6). |
| cloudalchemy.memcached_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941661, 0.9.3500 debug, ansible-core 2.21.6). |
| darexsu.firewalld | ✅ Clean (rocky, round29941675, 0.9.3500 debug, ansible-core 2.21.6). |
| darkwizard242.containerd | ✅ Clean (ubuntu, round29941640, 0.9.3500 debug, ansible-core 2.21.6). |
| darkwizard242.hadolint | ✅ Clean (rocky, round29941681, 0.9.3500 debug, ansible-core 2.21.6). |
| darkwizard242.helm | ✅ Clean (ubuntu, round29941632, 0.9.3500 debug, ansible-core 2.21.6). |
| darkwizard242.hostctl | ✅ Clean (ubuntu, round29941710, 0.9.3500 debug, ansible-core 2.21.6). |
| darkwizard242.kubelet | ✅ Clean (ubuntu, round29941622, 0.9.3500 debug, ansible-core 2.21.6). |
| darkwizard242.kubens | ✅ Clean (ubuntu, round29941670, 0.9.3500 debug, ansible-core 2.21.6). |
| darkwizard242.minikube | ✅ Clean (rocky, round29941627, 0.9.3500 debug, ansible-core 2.21.6). |
| darkwizard242.uget | ✅ Clean (ubuntu, round29941630, 0.9.3500 debug, ansible-core 2.21.6). |
| deekayen.alremote | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942020, 0.9.3508 debug, ansible-core 2.21.6). |
| deimosfr.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941637, 0.9.3500 debug, ansible-core 2.21.6). |
| freehck.disable_swap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941634, 0.9.3500 debug, ansible-core 2.21.6). |
| fubarhouse.curl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941669, 0.9.3500 debug, ansible-core 2.21.6). |
| galaxyproject.pulsar | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942019, 0.9.3508 debug, ansible-core 2.21.6). |
| gantsign.hub | ✅ Clean (rocky, round29941705, 0.9.3500 debug, ansible-core 2.21.6). |
| gantsign.kompose | ✅ Clean (ubuntu, round29941694, 0.9.3500 debug, ansible-core 2.21.6). |
| gantsign.pipenv | ✅ Clean (rocky, round29941677, 0.9.3500 debug, ansible-core 2.21.6). |
| geerlingguy.logstash-forwarder | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941644, 0.9.3500 debug, ansible-core 2.21.6). |
| grycap.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941649, 0.9.3500 debug, ansible-core 2.21.6). |
| haos616.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941654, 0.9.3500 debug, ansible-core 2.21.6). |
| haos616.haproxy-letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941660, 0.9.3500 debug, ansible-core 2.21.6). |
| hedii.ffmpeg | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941625, 0.9.3500 debug, ansible-core 2.21.6). |
| idiv_biodiversity.ssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941679, 0.9.3500 debug, ansible-core 2.21.6). |
| idiv_biodiversity.ssh_audited | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941674, 0.9.3500 debug, ansible-core 2.21.6). |
| iroquoisorg.nginx_vhost | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941693, 0.9.3500 debug, ansible-core 2.21.6). |
| iroquoisorg.openssl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941665, 0.9.3500 debug, ansible-core 2.21.6). |
| iroquoisorg.php7 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941629, 0.9.3500 debug, ansible-core 2.21.6). |
| iroquoisorg.tools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941703, 0.9.3500 debug, ansible-core 2.21.6). |
| jason_riddle.tailscale | ✅ Clean (rocky, round29961263, 0.9.3980 debug, ansible-core 2.21.6). |
| jonaspammer.openssl | ✅ Clean (rocky, round29941711, 0.9.3500 debug, ansible-core 2.21.6). |
| juju4.gpgkey_generate | ✅ Clean (rocky, round29941687, 0.9.3500 debug, ansible-core 2.21.6). |
| lotusnoir.apps_graylog_exporter | ✅ Clean (ubuntu, round29941672, 0.9.3500 debug, ansible-core 2.21.6). |
| manala.sudo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941683, 0.9.3500 debug, ansible-core 2.21.6). |
| mitre.yedit | ✅ Clean (rocky, round29941713, 0.9.3500 debug, ansible-core 2.21.6). |
| mrlesmithjr.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941642, 0.9.3500 debug, ansible-core 2.21.6). |
| nmasse-itix.threescale-cicd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941635, 0.9.3500 debug, ansible-core 2.21.6). |
| nmusatti.docker_ce | ✅ Clean (ubuntu, round29941666, 0.9.3500 debug, ansible-core 2.21.6). |
| oasis_roles.nmcli_add_addrs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941698, 0.9.3500 debug, ansible-core 2.21.6). |
| ome.munin_node | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941684, 0.9.3500 debug, ansible-core 2.21.6). |
| opentelekomcloud.vpc | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941689, 0.9.3500 debug, ansible-core 2.21.6). |
| oxlorg.wireguard | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941641, 0.9.3500 debug, ansible-core 2.21.6). |
| php-coder.jetty | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942127, 0.9.3508 debug, ansible-core 2.21.6). |
| pluggero.vm_share_helper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941633, 0.9.3500 debug, ansible-core 2.21.6). |
| racqspace.unattended_upgrades | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941623, 0.9.3500 debug, ansible-core 2.21.6). |
| realorangeone.reflector | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941624, 0.9.3500 debug, ansible-core 2.21.6). |
| robertdebock.systemd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941647, 0.9.3500 debug, ansible-core 2.21.6). |
| sansible.newrelic_agent_java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941686, 0.9.3500 debug, ansible-core 2.21.6). |
| sgaduuw.timesyncd | ✅ Clean (ubuntu, round29941708, 0.9.3500 debug, ansible-core 2.21.6). |
| sig-ansible.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941707, 0.9.3500 debug, ansible-core 2.21.6). |
| skriptfabrik.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941667, 0.9.3500 debug, ansible-core 2.21.6). |
| stuvusIT.systemd-udevd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941702, 0.9.3500 debug, ansible-core 2.21.6). |
| stylers.ansible-gitlab-runner | ❌ Divergent - issue #2378 (ubuntu, round29941719, 0.9.3500 debug, ansible-core 2.21.6). |
| supertarto.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941668, 0.9.3500 debug, ansible-core 2.21.6). |
| supertarto.php | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941680, 0.9.3500 debug, ansible-core 2.21.6). |
| systemli.mariadb | ✅ Clean (ubuntu, round29941648, 0.9.3500 debug, ansible-core 2.21.6). |
| tcharl.ansible_containerization | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941688, 0.9.3500 debug, ansible-core 2.21.6). |
| tcharl.ansible_nameserver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942018, 0.9.3508 debug, ansible-core 2.21.6). |
| thedumbtechguy.ping | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941700, 0.9.3500 debug, ansible-core 2.21.6). |
| thulium_drake.ansible_controller | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941656, 0.9.3500 debug, ansible-core 2.21.6). |
| tinyblargon.certbot | ✅ Clean (ubuntu, round29941678, 0.9.3500 debug, ansible-core 2.21.6). |
| tomereli.proxy | ✅ Clean (ubuntu, round29941652, 0.9.3500 debug, ansible-core 2.21.6). |
| trevorr.vault | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941651, 0.9.3500 debug, ansible-core 2.21.6). |
| usegalaxy_eu.ssh_manager | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941655, 0.9.3500 debug, ansible-core 2.21.6). |
| webarchitect609.google_chrome | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941697, 0.9.3500 debug, ansible-core 2.21.6). |
| whiskerlabs.python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941658, 0.9.3500 debug, ansible-core 2.21.6). |
| wiggels.ufw_forward | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941653, 0.9.3500 debug, ansible-core 2.21.6). |
| winterheart.maxmind_geoipupdate | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941650, 0.9.3500 debug, ansible-core 2.21.6). |
| wunzeco.nginx-docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941639, 0.9.3500 debug, ansible-core 2.21.6). |
| youbond.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29941638, 0.9.3500 debug, ansible-core 2.21.6). |
| zorun.nsd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29941671, 0.9.3500 debug, ansible-core 2.21.6). |
| 2kloc.trellis-monit | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942090, 0.9.3508 debug, ansible-core 2.21.6). |
| ANXS.generic-users | ✅ Clean (ubuntu, round29942080, 0.9.3508 debug, ansible-core 2.21.6). |
| Aplyca.AnsibleTower | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942114, 0.9.3508 debug, ansible-core 2.21.6). |
| CSCfi.systemd-journal | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942074, 0.9.3508 debug, ansible-core 2.21.6). |
| CTL-Fed-Security.ansible_grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942061, 0.9.3508 debug, ansible-core 2.21.6). |
| ChromaticHQ.aws-cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942024, 0.9.3508 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-vrf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942071, 0.9.3508 debug, ansible-core 2.21.6). |
| HomeSecExplorer.autoupdate | ✅ Clean (rocky, round29942065, 0.9.3508 debug, ansible-core 2.21.6). |
| Oefenweb.pycharm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942086, 0.9.3508 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel7_cui | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942101, 0.9.3508 debug, ansible-core 2.21.6). |
| Rheinwerk.scollector | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942110, 0.9.3508 debug, ansible-core 2.21.6). |
| Synehan.os_update | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942266, 0.9.3513 debug, ansible-core 2.21.6). |
| accelize.aws_fpga | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942066, 0.9.3508 debug, ansible-core 2.21.6). |
| adfinis-sygroup.isc_dhcp_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942117, 0.9.3508 debug, ansible-core 2.21.6). |
| adfinis-sygroup.systemd_journald | ✅ Clean (ubuntu, round29942056, 0.9.3508 debug, ansible-core 2.21.6). |
| aloysius-lim.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942052, 0.9.3508 debug, ansible-core 2.21.6). |
| alvistack.locales | ✅ Clean (rocky, round29942029, 0.9.3508 debug, ansible-core 2.21.6). |
| alvistack.postgres | ✅ Clean (rocky, round29942043, 0.9.3508 debug, ansible-core 2.21.6). |
| andrelohmann.docker | ✅ Clean (ubuntu, round29942030, 0.9.3508 debug, ansible-core 2.21.6). |
| andrewrothstein.docker-py | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942034, 0.9.3508 debug, ansible-core 2.21.6). |
| andrewrothstein.luajit | ✅ Clean (ubuntu, round29942265, 0.9.3513 debug, ansible-core 2.21.6). |
| andrewrothstein.matchbox | ✅ Clean (ubuntu, round29942082, 0.9.3508 debug, ansible-core 2.21.6). |
| andrewrothstein.nats | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942057, 0.9.3508 debug, ansible-core 2.21.6). |
| anmoel.kubernetes | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942059, 0.9.3508 debug, ansible-core 2.21.6). |
| antonchernik.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942078, 0.9.3508 debug, ansible-core 2.21.6). |
| azavea.daemontools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942067, 0.9.3508 debug, ansible-core 2.21.6). |
| azavea.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942068, 0.9.3508 debug, ansible-core 2.21.6). |
| azavea.packer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942055, 0.9.3508 debug, ansible-core 2.21.6). |
| barangerjeanmarc.site_lamp | ✅ Clean (ubuntu, round29942060, 0.9.3508 debug, ansible-core 2.21.6). |
| baztian.python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942116, 0.9.3508 debug, ansible-core 2.21.6). |
| benjamin-smith.ondrej-php-repo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942094, 0.9.3508 debug, ansible-core 2.21.6). |
| besmirzanaj.ansible_resolv_conf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942103, 0.9.3508 debug, ansible-core 2.21.6). |
| buluma.at | ✅ Clean (rocky, round29942031, 0.9.3508 debug, ansible-core 2.21.6). |
| buluma.gotop | ✅ Clean (rocky, round29942033, 0.9.3508 debug, ansible-core 2.21.6). |
| buluma.revealmd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942072, 0.9.3508 debug, ansible-core 2.21.6). |
| buluma.sosreport | ✅ Clean (rocky, round29942083, 0.9.3508 debug, ansible-core 2.21.6). |
| buluma.ssh_chroot_jail | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942073, 0.9.3508 debug, ansible-core 2.21.6). |
| capitanh.microk8s_ansible_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942096, 0.9.3508 debug, ansible-core 2.21.6). |
| ccdc.build_machine_desktop_environment | ⚠ only a community module krikri does not track differs (rocky, round29942087, 0.9.3508 debug, ansible-core 2.21.6). |
| colstrom.apt-repository | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942045, 0.9.3508 debug, ansible-core 2.21.6). |
| ctorgalson.dotfiles | ✅ Clean (ubuntu, round29942108, 0.9.3508 debug, ansible-core 2.21.6). |
| ctorgalson.vim | ✅ Clean (ubuntu, round29942040, 0.9.3508 debug, ansible-core 2.21.6). |
| darexsu.php | ✅ Clean (rocky, round29942079, 0.9.3508 debug, ansible-core 2.21.6). |
| darkwizard242.infracost | ✅ Clean (rocky, round29942099, 0.9.3508 debug, ansible-core 2.21.6). |
| darkwizard242.kubescape | ✅ Clean (ubuntu, round29942088, 0.9.3508 debug, ansible-core 2.21.6). |
| darkwizard242.lazygit | ✅ Clean (rocky, round29942053, 0.9.3508 debug, ansible-core 2.21.6). |
| darkwizard242.terrascan | ✅ Clean (ubuntu, round29942104, 0.9.3508 debug, ansible-core 2.21.6). |
| elan.bbb_coturn | ✅ Clean (rocky, round29942035, 0.9.3508 debug, ansible-core 2.21.6). |
| elan.bbb_opencast_integration | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942081, 0.9.3508 debug, ansible-core 2.21.6). |
| escalate.cron | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942109, 0.9.3508 debug, ansible-core 2.21.6). |
| escalate.luxtronik | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942032, 0.9.3508 debug, ansible-core 2.21.6). |
| florianutz.DockerCE-CIS | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942038, 0.9.3508 debug, ansible-core 2.21.6). |
| freehck.var_loader | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942036, 0.9.3508 debug, ansible-core 2.21.6). |
| fubarhouse.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942112, 0.9.3508 debug, ansible-core 2.21.6). |
| gantsign.backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942263, 0.9.3513 debug, ansible-core 2.21.6). |
| grycap.hadoop | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942106, 0.9.3508 debug, ansible-core 2.21.6). |
| honomoa.docker_deployment | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942064, 0.9.3508 debug, ansible-core 2.21.6). |
| honomoa.pip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942069, 0.9.3508 debug, ansible-core 2.21.6). |
| idealista.prometheus_blackbox_exporter_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942037, 0.9.3508 debug, ansible-core 2.21.6). |
| iroquoisorg.php_fpm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942027, 0.9.3508 debug, ansible-core 2.21.6). |
| iroquoisorg.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942042, 0.9.3508 debug, ansible-core 2.21.6). |
| iroquoisorg.redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942075, 0.9.3508 debug, ansible-core 2.21.6). |
| jdauphant.sublimetext | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942100, 0.9.3508 debug, ansible-core 2.21.6). |
| jebovic.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942105, 0.9.3508 debug, ansible-core 2.21.6). |
| jgeusebroek.maxmind_geoip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942089, 0.9.3508 debug, ansible-core 2.21.6). |
| juwai.python27 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942076, 0.9.3508 debug, ansible-core 2.21.6). |
| juwai.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942107, 0.9.3508 debug, ansible-core 2.21.6). |
| lotusnoir.apps_kea | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942092, 0.9.3508 debug, ansible-core 2.21.6). |
| lvps.389ds_replication | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942039, 0.9.3508 debug, ansible-core 2.21.6). |
| manala.shorewall | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942077, 0.9.3508 debug, ansible-core 2.21.6). |
| markosamuli.nvm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942264, 0.9.3513 debug, ansible-core 2.21.6). |
| martinmicunda.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942051, 0.9.3508 debug, ansible-core 2.21.6). |
| mila.bareos | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942041, 0.9.3508 debug, ansible-core 2.21.6). |
| morgangraphics.ansible-role-nvm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942097, 0.9.3508 debug, ansible-core 2.21.6). |
| mrlesmithjr.ansible_apt_sources | ✅ Clean (rocky, round29942113, 0.9.3508 debug, ansible-core 2.21.6). |
| nwalke.prometheus-rabbitmq-exporter | ✅ Clean (ubuntu, round29942062, 0.9.3508 debug, ansible-core 2.21.6). |
| oasis_roles.passwordless_ssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942095, 0.9.3508 debug, ansible-core 2.21.6). |
| ome.munin | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942111, 0.9.3508 debug, ansible-core 2.21.6). |
| onegreyonewhite.package_installer | ✅ Clean (rocky, round29942049, 0.9.3508 debug, ansible-core 2.21.6). |
| ontic.hostname | ✅ Clean (rocky, round29942023, 0.9.3508 debug, ansible-core 2.21.6). |
| opentelekomcloud.bastion | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942070, 0.9.3508 debug, ansible-core 2.21.6). |
| pandemonium1986_ohmyzsh | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29942022, 0.9.3508 debug, ansible-core 2.21.6). |
| pluggero.openssh | ✅ Clean (ubuntu, round29942044, 0.9.3508 debug, ansible-core 2.21.6). |
| pluggero.tigervnc | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942085, 0.9.3508 debug, ansible-core 2.21.6). |
| robertdebock.tigervnc | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942102, 0.9.3508 debug, ansible-core 2.21.6). |
| rubyisbeautiful.git-deployable-app | ✅ Clean (rocky, round29942093, 0.9.3508 debug, ansible-core 2.21.6). |
| softasap.sa_java_corretto | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942050, 0.9.3508 debug, ansible-core 2.21.6). |
| thom8.php-upload-progress | ✅ Clean (rocky, round29942025, 0.9.3508 debug, ansible-core 2.21.6). |
| thystips.php_fpm_exporter | ✅ Clean (ubuntu, round29942098, 0.9.3508 debug, ansible-core 2.21.6). |
| torian.geoip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942026, 0.9.3508 debug, ansible-core 2.21.6). |
| torian.python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942063, 0.9.3508 debug, ansible-core 2.21.6). |
| trombik.sysctl | ✅ Clean (ubuntu, round29942028, 0.9.3508 debug, ansible-core 2.21.6). |
| viasite-ansible.swapfile | ✅ Clean (rocky, round29942047, 0.9.3508 debug, ansible-core 2.21.6). |
| voidquark.el_patching | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942084, 0.9.3508 debug, ansible-core 2.21.6). |
| weareinteractive.htpasswd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942048, 0.9.3508 debug, ansible-core 2.21.6). |
| wunzeco.awsagent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942046, 0.9.3508 debug, ansible-core 2.21.6). |
| Dalee.install-nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942343, 0.9.3513 debug, ansible-core 2.21.6). |
| Open-Future-Belgium.PostgreSQL-For-RHEL6x | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942312, 0.9.3513 debug, ansible-core 2.21.6). |
| RedHatOfficial_rhel9_hipaa | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29942284, 0.9.3513 debug, ansible-core 2.21.6). |
| abessifi.sqlplus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942358, 0.9.3513 debug, ansible-core 2.21.6). |
| abtris.nginx-passenger | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942323, 0.9.3513 debug, ansible-core 2.21.6). |
| adfinis-sygroup._template | ✅ Clean (rocky, round29942318, 0.9.3513 debug, ansible-core 2.21.6). |
| adfinis-sygroup.azure_linux_image | ✅ Clean (rocky, round29960303, 0.9.3957 debug, ansible-core 2.21.6). |
| adfinis-sygroup.firewalld | ✅ Clean (rocky, round29942270, 0.9.3513 debug, ansible-core 2.21.6). |
| adfinis-sygroup.openshift_backup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942304, 0.9.3513 debug, ansible-core 2.21.6). |
| adfinis-sygroup.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942267, 0.9.3513 debug, ansible-core 2.21.6). |
| adfinis-sygroup.sqlite | ✅ Clean (ubuntu, round29942293, 0.9.3513 debug, ansible-core 2.21.6). |
| adfinis.the_bastion | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942317, 0.9.3513 debug, ansible-core 2.21.6). |
| aklinkert.docker_cleanup | ✅ Clean (ubuntu, round29942341, 0.9.3513 debug, ansible-core 2.21.6). |
| anasbouzid.systemd | ✅ Clean (rocky, round29942356, 0.9.3513 debug, ansible-core 2.21.6). |
| andrewrothstein.dumb-init | ✅ Clean (ubuntu, round29942331, 0.9.3513 debug, ansible-core 2.21.6). |
| andrewrothstein.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942325, 0.9.3513 debug, ansible-core 2.21.6). |
| ansibleguy.infra_pki | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942301, 0.9.3513 debug, ansible-core 2.21.6). |
| ansibleguy.linux_networking | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942357, 0.9.3513 debug, ansible-core 2.21.6). |
| ansibleguy.linux_users | ✅ Clean (rocky, round29960703, 0.9.3967 debug, ansible-core 2.21.6). |
| appsilon.python_install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942300, 0.9.3513 debug, ansible-core 2.21.6). |
| arolfes.soapui | ✅ Clean (ubuntu, round29942283, 0.9.3513 debug, ansible-core 2.21.6). |
| azmodude.timezone | ✅ Clean (ubuntu, round29942277, 0.9.3513 debug, ansible-core 2.21.6). |
| besmirzanaj.ansible_rsyslog_logzio | ✅ Clean (ubuntu, round29942273, 0.9.3513 debug, ansible-core 2.21.6). |
| bodsch.rspamd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942291, 0.9.3513 debug, ansible-core 2.21.6). |
| bradfordwagner.golang | ✅ Clean (rocky, round29942316, 0.9.3513 debug, ansible-core 2.21.6). |
| buluma.jitsi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942338, 0.9.3513 debug, ansible-core 2.21.6). |
| buluma.nodejs | ✅ Clean (rocky, round29942336, 0.9.3513 debug, ansible-core 2.21.6). |
| buluma.powertools | ✅ Clean (ubuntu, round29942327, 0.9.3513 debug, ansible-core 2.21.6). |
| cafelungo.foxpass | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942315, 0.9.3513 debug, ansible-core 2.21.6). |
| charlesrocket.dotfiles | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942282, 0.9.3513 debug, ansible-core 2.21.6). |
| claranet.apache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942322, 0.9.3513 debug, ansible-core 2.21.6). |
| cristian04.cloudwatch_monitoring | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942353, 0.9.3513 debug, ansible-core 2.21.6). |
| darkwizard242.dive | ✅ Clean (rocky, round29942332, 0.9.3513 debug, ansible-core 2.21.6). |
| diodonfrost.update_package_manager_cache | ✅ Clean (rocky, round29942306, 0.9.3513 debug, ansible-core 2.21.6). |
| ecgalaxy.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946926, 0.9.3577 debug, ansible-core 2.21.6). |
| fullcontact.hesiod | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942289, 0.9.3513 debug, ansible-core 2.21.6). |
| gantsign.atom-packages | ✅ Clean (ubuntu, round29942279, 0.9.3513 debug, ansible-core 2.21.6). |
| gantsign.fd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942344, 0.9.3513 debug, ansible-core 2.21.6). |
| gcoop-libre.mysqldump | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942326, 0.9.3513 debug, ansible-core 2.21.6). |
| githubixx.cert_manager_kubernetes | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942302, 0.9.3513 debug, ansible-core 2.21.6). |
| hudecof.grub-password | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942335, 0.9.3513 debug, ansible-core 2.21.6). |
| indigo-dc.cvmfs-client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942349, 0.9.3513 debug, ansible-core 2.21.6). |
| infOpen.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942352, 0.9.3513 debug, ansible-core 2.21.6). |
| iroquoisorg.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942339, 0.9.3513 debug, ansible-core 2.21.6). |
| iroquoisorg.composer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942285, 0.9.3513 debug, ansible-core 2.21.6). |
| iroquoisorg.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942337, 0.9.3513 debug, ansible-core 2.21.6). |
| iroquoisorg.swapfile | ✅ Clean (ubuntu, round29942351, 0.9.3513 debug, ansible-core 2.21.6). |
| jkanclerz.deploy-finalize | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942296, 0.9.3513 debug, ansible-core 2.21.6). |
| jkanclerz.deploy-project | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942294, 0.9.3513 debug, ansible-core 2.21.6). |
| jkanclerz.deploy-setup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942305, 0.9.3513 debug, ansible-core 2.21.6). |
| juju4.harden_sysctl | ✅ Clean (ubuntu, round29942333, 0.9.3513 debug, ansible-core 2.21.6). |
| kodekloud1.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942310, 0.9.3513 debug, ansible-core 2.21.6). |
| l3d.weechat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942314, 0.9.3513 debug, ansible-core 2.21.6). |
| lean_delivery.solr_standalone | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942350, 0.9.3513 debug, ansible-core 2.21.6). |
| lnovara.deploy-user | ✅ Clean (rocky, round29942342, 0.9.3513 debug, ansible-core 2.21.6). |
| marvel-nccr.slurm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942290, 0.9.3513 debug, ansible-core 2.21.6). |
| mattandes.jenkins_casc | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942271, 0.9.3513 debug, ansible-core 2.21.6). |
| mergermarket.cloudwatch_monitoring | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942269, 0.9.3513 debug, ansible-core 2.21.6). |
| mila.ipahealthcheck_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942345, 0.9.3513 debug, ansible-core 2.21.6). |
| mimacom.bamboo-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942346, 0.9.3513 debug, ansible-core 2.21.6). |
| nekeal.users | ✅ Clean (rocky, round29942320, 0.9.3513 debug, ansible-core 2.21.6). |
| nephelaiio.pyenv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961262, 0.9.3980 debug, ansible-core 2.21.6). |
| noobient.selinux_cil | ✅ Clean (ubuntu, round29942287, 0.9.3513 debug, ansible-core 2.21.6). |
| ohtomi.jenkins2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942276, 0.9.3513 debug, ansible-core 2.21.6). |
| openmicroscopy_analysis-tools | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29942292, 0.9.3513 debug, ansible-core 2.21.6). |
| openmicroscopy.cli-utils | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942321, 0.9.3513 debug, ansible-core 2.21.6). |
| openmicroscopy.docker-tools | ✅ Clean (rocky, round29942274, 0.9.3513 debug, ansible-core 2.21.6). |
| openmicroscopy.local-accounts | ✅ Clean (rocky, round29942308, 0.9.3513 debug, ansible-core 2.21.6). |
| openmicroscopy.nfs-share | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942347, 0.9.3513 debug, ansible-core 2.21.6). |
| openmicroscopy.nginx-ssl-selfsigned | ✅ Clean (rocky, round29942328, 0.9.3513 debug, ansible-core 2.21.6). |
| opsta.nexus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942295, 0.9.3513 debug, ansible-core 2.21.6). |
| pluggero.borgbackup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942286, 0.9.3513 debug, ansible-core 2.21.6). |
| razvancrainea.opensips | ✅ Clean (rocky, round29942272, 0.9.3513 debug, ansible-core 2.21.6). |
| riemers.gitlab_runner | ✅ Clean (rocky, round29942348, 0.9.3513 debug, ansible-core 2.21.6). |
| robertdebock.aide | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942268, 0.9.3513 debug, ansible-core 2.21.6). |
| rolehippie.mdadm | ✅ Clean (ubuntu, round29942281, 0.9.3513 debug, ansible-core 2.21.6). |
| roles-ansible.weechat | ✅ Clean (ubuntu, round29942311, 0.9.3513 debug, ansible-core 2.21.6). |
| ryandaniels.iptables_docker | ✅ Clean (ubuntu, round29942303, 0.9.3513 debug, ansible-core 2.21.6). |
| sansible.datadog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942340, 0.9.3513 debug, ansible-core 2.21.6). |
| sansible.nexus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942354, 0.9.3513 debug, ansible-core 2.21.6). |
| simoncaron.traefik | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942278, 0.9.3513 debug, ansible-core 2.21.6). |
| sourcejedi.rpmfusion__impl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942330, 0.9.3513 debug, ansible-core 2.21.6). |
| sourcejedi.rpmfusion_free | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942334, 0.9.3513 debug, ansible-core 2.21.6). |
| staticdev.signal | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944242, 0.9.3546 debug, ansible-core 2.21.6). |
| thulium_drake.apache_revproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942299, 0.9.3513 debug, ansible-core 2.21.6). |
| tschifftner.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942298, 0.9.3513 debug, ansible-core 2.21.6). |
| volker-raschek.dhcpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942324, 0.9.3513 debug, ansible-core 2.21.6). |
| volker-raschek.networking | ✅ Clean (ubuntu, round29942329, 0.9.3513 debug, ansible-core 2.21.6). |
| wayofdev.dotfiles | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942297, 0.9.3513 debug, ansible-core 2.21.6). |
| wtanaka.virtualbox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942307, 0.9.3513 debug, ansible-core 2.21.6). |
| youbond.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942309, 0.9.3513 debug, ansible-core 2.21.6). |
| zaxos.glusterfs-client-ansible-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942355, 0.9.3513 debug, ansible-core 2.21.6). |
| Anthony25.systemd-networkd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942381, 0.9.3513 debug, ansible-core 2.21.6). |
| Oefenweb.cron_apt | ✅ Clean (ubuntu, round29942392, 0.9.3513 debug, ansible-core 2.21.6). |
| PolarisAlpha.RHEL7-STIG | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942359, 0.9.3513 debug, ansible-core 2.21.6). |
| Primexz.sp_utm_beszel | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942323, 0.9.3513 debug, ansible-core 2.21.6). |
| Primexz.sp_utm_node_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942462, 0.9.3521 debug, ansible-core 2.21.6). |
| Rheinwerk.ansible | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942363, 0.9.3513 debug, ansible-core 2.21.6). |
| Rheinwerk.install_root_ca_certs | ✅ Clean (ubuntu, round29942350, 0.9.3513 debug, ansible-core 2.21.6). |
| aklinkert.docker_compose_stack | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942307, 0.9.3513 debug, ansible-core 2.21.6). |
| andrewmackett.splunk_common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942329, 0.9.3513 debug, ansible-core 2.21.6). |
| andrewrothstein.ca-certs | ✅ Clean (ubuntu, round29942382, 0.9.3513 debug, ansible-core 2.21.6). |
| andrewrothstein.cassandra | ✅ Clean (rocky, round29942351, 0.9.3513 debug, ansible-core 2.21.6). |
| andrewrothstein.consul-template | ✅ Clean (rocky, round29942385, 0.9.3513 debug, ansible-core 2.21.6). |
| andrewrothstein.pivnet | ✅ Clean (rocky, round29942327, 0.9.3513 debug, ansible-core 2.21.6). |
| anhnt094.clickhouse | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942383, 0.9.3513 debug, ansible-core 2.21.6). |
| atosatto.alertmanager | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942396, 0.9.3513 debug, ansible-core 2.21.6). |
| azavea.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942316, 0.9.3513 debug, ansible-core 2.21.6). |
| azavea.phantomjs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942370, 0.9.3513 debug, ansible-core 2.21.6). |
| azavea.scala | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942465, 0.9.3521 debug, ansible-core 2.21.6). |
| baztian.asdf | ✅ Clean (ubuntu, round29942354, 0.9.3513 debug, ansible-core 2.21.6). |
| bngsudheer.opendkim | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942377, 0.9.3513 debug, ansible-core 2.21.6). |
| buluma.transmission | ✅ Clean (ubuntu, round29942388, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942337, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942347, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942319, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942333, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_container_common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942335, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_defaults | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942334, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_facts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942340, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_fetch_keys | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942345, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_handler | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942338, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_infra | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942339, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_iscsi_gw | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942344, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_mds | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942332, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_mgr | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942331, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_mon | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942326, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_nfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942336, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_osd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942330, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_rbd_mirror | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942346, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_rgw | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942343, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.ceph_validate | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942342, 0.9.3513 debug, ansible-core 2.21.6). |
| ceph.installer_checkpoint | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942341, 0.9.3513 debug, ansible-core 2.21.6). |
| cmusei.fixbuf | ✅ Clean (ubuntu, round29942358, 0.9.3513 debug, ansible-core 2.21.6). |
| crazikpl.blackbox_exporter | ✅ Clean (rocky, round29942315, 0.9.3513 debug, ansible-core 2.21.6). |
| crazikpl.metricbeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942317, 0.9.3513 debug, ansible-core 2.21.6). |
| darexsu.nginx | ✅ Clean (rocky, round29942401, 0.9.3513 debug, ansible-core 2.21.6). |
| davidkarban.git | ✅ Clean (rocky, round29942357, 0.9.3513 debug, ansible-core 2.21.6). |
| deekayen.repo_mono | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942324, 0.9.3513 debug, ansible-core 2.21.6). |
| drewbarrett.postfix | ✅ Clean (rocky, round29942361, 0.9.3513 debug, ansible-core 2.21.6). |
| dynatrace.Dynatrace-Agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942404, 0.9.3513 debug, ansible-core 2.21.6). |
| ecgalaxy.gopass | ✅ Clean (rocky, round29942309, 0.9.3513 debug, ansible-core 2.21.6). |
| escalate.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942313, 0.9.3513 debug, ansible-core 2.21.6). |
| fnzv.beats | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942369, 0.9.3513 debug, ansible-core 2.21.6). |
| gantsign.zram_config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942325, 0.9.3513 debug, ansible-core 2.21.6). |
| ggiinnoo.nginx | ✅ Clean (rocky, round29942311, 0.9.3513 debug, ansible-core 2.21.6). |
| grycap.galaxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942308, 0.9.3513 debug, ansible-core 2.21.6). |
| grycap.kuberegistry | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942374, 0.9.3513 debug, ansible-core 2.21.6). |
| grycap.spark | ✅ Clean (ubuntu, round29942394, 0.9.3513 debug, ansible-core 2.21.6). |
| iroquoisorg.blackfire | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942389, 0.9.3513 debug, ansible-core 2.21.6). |
| jahrik.yay | ✅ Clean (ubuntu, round29942320, 0.9.3513 debug, ansible-core 2.21.6). |
| jenstimmerman.vaultwarden | ❌ Divergent - issue #2400 (rocky, round29942321, 0.9.3513 debug, ansible-core 2.21.6). |
| jtyr.ansible_vmware_vm_provisioning | ✅ Clean (rocky, round29942405, 0.9.3513 debug, ansible-core 2.21.6). |
| juwai.consul-template | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942355, 0.9.3513 debug, ansible-core 2.21.6). |
| juwai.memcached | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942322, 0.9.3513 debug, ansible-core 2.21.6). |
| l50.sliver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942318, 0.9.3513 debug, ansible-core 2.21.6). |
| labpositiva.authorization | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942364, 0.9.3513 debug, ansible-core 2.21.6). |
| labpositiva.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942372, 0.9.3513 debug, ansible-core 2.21.6). |
| labpositiva.uwsgi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942390, 0.9.3513 debug, ansible-core 2.21.6). |
| levonet.docker_postgres | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942391, 0.9.3513 debug, ansible-core 2.21.6). |
| lifeofguenter.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942352, 0.9.3513 debug, ansible-core 2.21.6). |
| manala.network | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942379, 0.9.3513 debug, ansible-core 2.21.6). |
| morbidick.ansible-role-oauth2-proxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942464, 0.9.3521 debug, ansible-core 2.21.6). |
| oasis_roles.hostname | ✅ Clean (rocky, round29942365, 0.9.3513 debug, ansible-core 2.21.6). |
| ontic.ntp | ✅ Clean (ubuntu, round29942356, 0.9.3513 debug, ansible-core 2.21.6). |
| openmicroscopy.munin | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942367, 0.9.3513 debug, ansible-core 2.21.6). |
| openmicroscopy.munin-node | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942376, 0.9.3513 debug, ansible-core 2.21.6). |
| openmicroscopy.omero-logmonitor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942403, 0.9.3513 debug, ansible-core 2.21.6). |
| openmicroscopy.python-pydata | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942310, 0.9.3513 debug, ansible-core 2.21.6). |
| openmicroscopy.storage-volume-initialise | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942393, 0.9.3513 debug, ansible-core 2.21.6). |
| opentelekomcloud.keypair | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942463, 0.9.3521 debug, ansible-core 2.21.6). |
| opentelekomcloud.security_group | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942366, 0.9.3513 debug, ansible-core 2.21.6). |
| opentelekomcloud.server_common | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942328, 0.9.3513 debug, ansible-core 2.21.6). |
| opichon.docker-mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942397, 0.9.3513 debug, ansible-core 2.21.6). |
| pluggero.satty | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942348, 0.9.3513 debug, ansible-core 2.21.6). |
| pluggero.swaywm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942314, 0.9.3513 debug, ansible-core 2.21.6). |
| sorrowless.prometheus_grok_exporter | ✅ Clean (ubuntu, round29942360, 0.9.3513 debug, ansible-core 2.21.6). |
| sorrowless.rbenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942353, 0.9.3513 debug, ansible-core 2.21.6). |
| sthdev.install_gnome | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942402, 0.9.3513 debug, ansible-core 2.21.6). |
| supertarto.glpi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942380, 0.9.3513 debug, ansible-core 2.21.6). |
| tag1consulting.borgbackup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942384, 0.9.3513 debug, ansible-core 2.21.6). |
| thorian93.webserver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942400, 0.9.3513 debug, ansible-core 2.21.6). |
| thulium_drake.apt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942761, 0.9.3530 debug, ansible-core 2.21.6). |
| thulium_drake.dns_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942312, 0.9.3513 debug, ansible-core 2.21.6). |
| tomereli.oh_my_zsh_p10k | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942349, 0.9.3513 debug, ansible-core 2.21.6). |
| uZer.crontab | ✅ Clean (rocky, round29942395, 0.9.3513 debug, ansible-core 2.21.6). |
| weareinteractive.hosts | ✅ Clean (rocky, round29942371, 0.9.3513 debug, ansible-core 2.21.6). |
| wunzeco.google-chrome | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942362, 0.9.3513 debug, ansible-core 2.21.6). |
| yourlabs.fqdn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942378, 0.9.3513 debug, ansible-core 2.21.6). |
| yourlabs.k8s | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942387, 0.9.3513 debug, ansible-core 2.21.6). |
| yourlabs.ssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942375, 0.9.3513 debug, ansible-core 2.21.6). |
| ANTS-Framework.linux_adbinding | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942485, 0.9.3521 debug, ansible-core 2.21.6). |
| ANXS.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942514, 0.9.3521 debug, ansible-core 2.21.6). |
| Aisbergg.lm_sensors | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942489, 0.9.3521 debug, ansible-core 2.21.6). |
| AnsibleShipyard.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942502, 0.9.3521 debug, ansible-core 2.21.6). |
| CSCfi.jetty | ✅ Clean (ubuntu, round29942543, 0.9.3521 debug, ansible-core 2.21.6). |
| CoffeeITWorks.ansible_burp2_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942533, 0.9.3521 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.unixodbc-cfg | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942527, 0.9.3521 debug, ansible-core 2.21.6). |
| HanXHX.mysql | ✅ Clean (ubuntu, round29942515, 0.9.3521 debug, ansible-core 2.21.6). |
| Oefenweb.ca_certificates | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942466, 0.9.3521 debug, ansible-core 2.21.6). |
| Oefenweb.docker | ✅ Clean (ubuntu, round29942467, 0.9.3521 debug, ansible-core 2.21.6). |
| Oefenweb.duply_backup | ✅ Clean (rocky, round29942506, 0.9.3521 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel10_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942472, 0.9.3521 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel7_c2s | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942491, 0.9.3521 debug, ansible-core 2.21.6). |
| Rheinwerk.awscli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942496, 0.9.3521 debug, ansible-core 2.21.6). |
| Rheinwerk.sshd | ✅ Clean (rocky, round29942542, 0.9.3521 debug, ansible-core 2.21.6). |
| Rheinwerk.transparent_hugepage_setup | ✅ Clean (rocky, round29942510, 0.9.3521 debug, ansible-core 2.21.6). |
| Stouts.graphite-api | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942493, 0.9.3521 debug, ansible-core 2.21.6). |
| Temelio.ssmtp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942505, 0.9.3521 debug, ansible-core 2.21.6). |
| Temelio.statsd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942545, 0.9.3521 debug, ansible-core 2.21.6). |
| William-Yeh.monit | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942539, 0.9.3521 debug, ansible-core 2.21.6). |
| William-Yeh.reset-locale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942486, 0.9.3521 debug, ansible-core 2.21.6). |
| agoloncser.git_config | ✅ Clean (ubuntu, round29942475, 0.9.3521 debug, ansible-core 2.21.6). |
| agoloncser.gnupg | ✅ Clean (ubuntu, round29942531, 0.9.3521 debug, ansible-core 2.21.6). |
| andrewrothstein.matchbox-config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942552, 0.9.3521 debug, ansible-core 2.21.6). |
| andrewrothstein.om | ✅ Clean (ubuntu, round29942517, 0.9.3521 debug, ansible-core 2.21.6). |
| andrewrothstein.thanos | ✅ Clean (rocky, round29942550, 0.9.3521 debug, ansible-core 2.21.6). |
| azavea.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942530, 0.9.3521 debug, ansible-core 2.21.6). |
| bennojoy.network_interface | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942469, 0.9.3521 debug, ansible-core 2.21.6). |
| bngsudheer.dhparam | ✅ Clean (ubuntu, round29942487, 0.9.3521 debug, ansible-core 2.21.6). |
| boutetnico.ca_certificates | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942494, 0.9.3521 debug, ansible-core 2.21.6). |
| brpaz.swarm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942519, 0.9.3521 debug, ansible-core 2.21.6). |
| bsmeding.webmin | ✅ Clean (ubuntu, round29964788, 0.9.4025 debug, ansible-core 2.21.6). |
| buluma.fathom | ✅ Clean (rocky, round29942468, 0.9.3521 debug, ansible-core 2.21.6). |
| buluma.local | ✅ Clean (rocky, round29942518, 0.9.3521 debug, ansible-core 2.21.6). |
| buluma.podman | ✅ Clean (rocky, round29942540, 0.9.3521 debug, ansible-core 2.21.6). |
| buluma.sonarqube | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942521, 0.9.3521 debug, ansible-core 2.21.6). |
| calvinbui.ansible_apt | ✅ Clean (rocky, round29942482, 0.9.3521 debug, ansible-core 2.21.6). |
| charliemaiors.nodejs | ✅ Clean (rocky, round29942532, 0.9.3521 debug, ansible-core 2.21.6). |
| constrict0r.aptitude | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942544, 0.9.3521 debug, ansible-core 2.21.6). |
| coopdevs.monitoring_role | ✅ Clean (ubuntu, round29942553, 0.9.3521 debug, ansible-core 2.21.6). |
| donat-b.restic | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942471, 0.9.3521 debug, ansible-core 2.21.6). |
| elan.opencast_mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942541, 0.9.3521 debug, ansible-core 2.21.6). |
| freehck.crontask | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942488, 0.9.3521 debug, ansible-core 2.21.6). |
| galexrt.raid-check | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942507, 0.9.3521 debug, ansible-core 2.21.6). |
| gortc.disk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942501, 0.9.3521 debug, ansible-core 2.21.6). |
| grycap.consul | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942481, 0.9.3521 debug, ansible-core 2.21.6). |
| grycap.mesos | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942538, 0.9.3521 debug, ansible-core 2.21.6). |
| grycap.motley_cue | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942508, 0.9.3521 debug, ansible-core 2.21.6). |
| iroquoisorg.pip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942548, 0.9.3521 debug, ansible-core 2.21.6). |
| jenstimmerman_vaultwarden | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29959110, 0.9.3945 debug, ansible-core 2.21.6). |
| joenyland.dropbear_initramfs | ✅ Clean (ubuntu, round29942551, 0.9.3521 debug, ansible-core 2.21.6). |
| jradtilbrook.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942484, 0.9.3521 debug, ansible-core 2.21.6). |
| juwai.libzmq | ✅ Clean (rocky, round29942480, 0.9.3521 debug, ansible-core 2.21.6). |
| layereight.wifi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942490, 0.9.3521 debug, ansible-core 2.21.6). |
| lucasmaurice.node_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942478, 0.9.3521 debug, ansible-core 2.21.6). |
| lucasmaurice.openvpn_client | ✅ Clean (ubuntu, round29942503, 0.9.3521 debug, ansible-core 2.21.6). |
| lucasmaurice.users | ✅ Clean (ubuntu, round29942523, 0.9.3521 debug, ansible-core 2.21.6). |
| manala.vault | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942498, 0.9.3521 debug, ansible-core 2.21.6). |
| martinmicunda.bower | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942513, 0.9.3521 debug, ansible-core 2.21.6). |
| matisku.teamcity-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942476, 0.9.3521 debug, ansible-core 2.21.6). |
| mrlesmithjr.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942536, 0.9.3521 debug, ansible-core 2.21.6). |
| naftulikay.base | ✅ Clean (rocky, round29942554, 0.9.3521 debug, ansible-core 2.21.6). |
| ngine_io.blocky_dns | ✅ Clean (ubuntu, round29942547, 0.9.3521 debug, ansible-core 2.21.6). |
| nickdtodd.system-limits | ✅ Clean (rocky, round29942524, 0.9.3521 debug, ansible-core 2.21.6). |
| nickjj.letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942483, 0.9.3521 debug, ansible-core 2.21.6). |
| noobient.rpm_policy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942500, 0.9.3521 debug, ansible-core 2.21.6). |
| openmicroscopy.rsync-server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942529, 0.9.3521 debug, ansible-core 2.21.6). |
| orachide.springboot_service | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942628, 0.9.3524 debug, ansible-core 2.21.6). |
| paperless_ngx.paperless_ngx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942528, 0.9.3521 debug, ansible-core 2.21.6). |
| pedrocarmona.github-git-lfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942535, 0.9.3521 debug, ansible-core 2.21.6). |
| phil_avery.og_oec | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942479, 0.9.3521 debug, ansible-core 2.21.6). |
| pluggero.gpg | ✅ Clean (ubuntu, round29942477, 0.9.3521 debug, ansible-core 2.21.6). |
| provizanta.clang | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942499, 0.9.3521 debug, ansible-core 2.21.6). |
| rhythmictech.ansible_role_efs_utils | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942525, 0.9.3521 debug, ansible-core 2.21.6). |
| robertdebock.alternatives | ✅ Clean (rocky, round29942522, 0.9.3521 debug, ansible-core 2.21.6). |
| robertdebock.ansible_lint | ✅ Clean (rocky, round29942492, 0.9.3521 debug, ansible-core 2.21.6). |
| rubyisbeautiful.multi-app | ✅ Clean (ubuntu, round29942497, 0.9.3521 debug, ansible-core 2.21.6). |
| sansible.aws_ena_driver | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942474, 0.9.3521 debug, ansible-core 2.21.6). |
| sgaunet.awscli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942495, 0.9.3521 debug, ansible-core 2.21.6). |
| shhirose.firewalld | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942520, 0.9.3521 debug, ansible-core 2.21.6). |
| suzuki-shunsuke.nvm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942537, 0.9.3521 debug, ansible-core 2.21.6). |
| sy_base.etchosts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942534, 0.9.3521 debug, ansible-core 2.21.6). |
| tcharl.ansible_role_libvirt_host | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942504, 0.9.3521 debug, ansible-core 2.21.6). |
| thorian93.apache2 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942509, 0.9.3521 debug, ansible-core 2.21.6). |
| thorian93.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942546, 0.9.3521 debug, ansible-core 2.21.6). |
| torian.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942470, 0.9.3521 debug, ansible-core 2.21.6). |
| transitiv.nodesource | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942629, 0.9.3524 debug, ansible-core 2.21.6). |
| vaulttec.zsh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942630, 0.9.3524 debug, ansible-core 2.21.6). |
| vmware.ansible_role_greengrass_awscli | ✅ Clean (rocky, round29942516, 0.9.3521 debug, ansible-core 2.21.6). |
| xilonz.trellis_backup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942512, 0.9.3521 debug, ansible-core 2.21.6). |
| 1it.users | ✅ Clean (ubuntu, round29942665, 0.9.3524 debug, ansible-core 2.21.6). |
| AbdoulNdiaye.Blackfire | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942616, 0.9.3524 debug, ansible-core 2.21.6). |
| Aplyca.BuildBranchesSites | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942625, 0.9.3524 debug, ansible-core 2.21.6). |
| Aplyca.Release | ✅ Clean (rocky, round29942624, 0.9.3524 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.ansible_k3s | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942650, 0.9.3524 debug, ansible-core 2.21.6). |
| FlatKey.firewalld | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942669, 0.9.3524 debug, ansible-core 2.21.6). |
| IDR.openstack_idr_keypairs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942626, 0.9.3524 debug, ansible-core 2.21.6). |
| P4T12ICK.ludus_ar_splunk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942676, 0.9.3524 debug, ansible-core 2.21.6). |
| PeterMosmans.customize-gnome | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942622, 0.9.3524 debug, ansible-core 2.21.6). |
| Stouts.sentry | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942697, 0.9.3524 debug, ansible-core 2.21.6). |
| Traackr.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942658, 0.9.3524 debug, ansible-core 2.21.6). |
| adarnimrod.debian-bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942666, 0.9.3524 debug, ansible-core 2.21.6). |
| adfinis-sygroup.pki | ✅ Clean (ubuntu, round29942623, 0.9.3524 debug, ansible-core 2.21.6). |
| ahmam.kdump | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942698, 0.9.3524 debug, ansible-core 2.21.6). |
| amtega.check_platform | ✅ Clean (ubuntu, round29942617, 0.9.3524 debug, ansible-core 2.21.6). |
| andrewrothstein.gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942677, 0.9.3524 debug, ansible-core 2.21.6). |
| andrewrothstein.gradle | ✅ Clean (ubuntu, round29942671, 0.9.3524 debug, ansible-core 2.21.6). |
| andrewrothstein.luarocks | ✅ Clean (ubuntu, round29942673, 0.9.3524 debug, ansible-core 2.21.6). |
| andrewrothstein.skaffold | ✅ Clean (rocky, round29942638, 0.9.3524 debug, ansible-core 2.21.6). |
| ansibleguy.addons_nftables | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942687, 0.9.3524 debug, ansible-core 2.21.6). |
| ansibleguy.infra_wireguard | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942702, 0.9.3524 debug, ansible-core 2.21.6). |
| ansibleguy.sw_semaphore | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942664, 0.9.3524 debug, ansible-core 2.21.6). |
| ansibleguy.sw_zoneminder | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942653, 0.9.3524 debug, ansible-core 2.21.6). |
| apolloclark.osquery | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942693, 0.9.3524 debug, ansible-core 2.21.6). |
| azavea.virtualbox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942633, 0.9.3524 debug, ansible-core 2.21.6). |
| bertvv.vsftpd | ✅ Clean (ubuntu, round29942691, 0.9.3524 debug, ansible-core 2.21.6). |
| bertvv.wordpress | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942681, 0.9.3524 debug, ansible-core 2.21.6). |
| buluma.azure_cli | ✅ Clean (ubuntu, round29942635, 0.9.3524 debug, ansible-core 2.21.6). |
| buluma.docker_compose | ✅ Clean (ubuntu, round29942643, 0.9.3524 debug, ansible-core 2.21.6). |
| buluma.gitlab_ee | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942621, 0.9.3524 debug, ansible-core 2.21.6). |
| buluma.munin | ✅ Clean (ubuntu, round29942655, 0.9.3524 debug, ansible-core 2.21.6). |
| buluma.rclone | ✅ Clean (rocky, round29942714, 0.9.3524 debug, ansible-core 2.21.6). |
| buluma.swap | ✅ Clean (ubuntu, round29942679, 0.9.3524 debug, ansible-core 2.21.6). |
| buluma.teams | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942668, 0.9.3524 debug, ansible-core 2.21.6). |
| ccdc.teamcity_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942695, 0.9.3524 debug, ansible-core 2.21.6). |
| ccdc.xdummy | ✅ Clean (rocky, round29942688, 0.9.3524 debug, ansible-core 2.21.6). |
| cchurch.scm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942705, 0.9.3524 debug, ansible-core 2.21.6). |
| chadek.nginx_certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942678, 0.9.3524 debug, ansible-core 2.21.6). |
| chriswayg.msmtp-mailer | ✅ Clean (ubuntu, round29942619, 0.9.3524 debug, ansible-core 2.21.6). |
| constrict0r.sourcez | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942692, 0.9.3524 debug, ansible-core 2.21.6). |
| darexsu.mariadb | ✅ Clean (ubuntu, round29942683, 0.9.3524 debug, ansible-core 2.21.6). |
| darexsu.mysql | ✅ Clean (rocky, round29942708, 0.9.3524 debug, ansible-core 2.21.6). |
| darkwizard242.istioctl | ✅ Clean (rocky, round29942634, 0.9.3524 debug, ansible-core 2.21.6). |
| dj-wasabi.zabbix-agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942615, 0.9.3524 debug, ansible-core 2.21.6). |
| dochang.pip | ✅ Clean (ubuntu, round29942661, 0.9.3524 debug, ansible-core 2.21.6). |
| elnebuloso.package-cleanup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942704, 0.9.3524 debug, ansible-core 2.21.6). |
| elnur.spring-boot-app | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942696, 0.9.3524 debug, ansible-core 2.21.6). |
| f5devcentral.atc_deploy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942618, 0.9.3524 debug, ansible-core 2.21.6). |
| gantsign.molecule | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942711, 0.9.3524 debug, ansible-core 2.21.6). |
| geoffreyvanwyk.moodle | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942675, 0.9.3524 debug, ansible-core 2.21.6). |
| githubixx.traefik_kubernetes | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942685, 0.9.3524 debug, ansible-core 2.21.6). |
| goooseman.nvm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942694, 0.9.3524 debug, ansible-core 2.21.6). |
| grycap.htcondor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942706, 0.9.3524 debug, ansible-core 2.21.6). |
| grycap.nvidia_driver | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942670, 0.9.3524 debug, ansible-core 2.21.6). |
| grycap.storm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942640, 0.9.3524 debug, ansible-core 2.21.6). |
| hadrienpatte.self_signed_certificate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942654, 0.9.3524 debug, ansible-core 2.21.6). |
| hwwilliams.zfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942710, 0.9.3524 debug, ansible-core 2.21.6). |
| iesplin.burp_suite | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942656, 0.9.3524 debug, ansible-core 2.21.6). |
| ikke_t.grafana_podman | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943822, 0.9.3537 debug, ansible-core 2.21.6). |
| indigo-dc.galaxycloud-os | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942690, 0.9.3524 debug, ansible-core 2.21.6). |
| indigo-dc.jupyterhub | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942662, 0.9.3524 debug, ansible-core 2.21.6). |
| iroquoisorg.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942646, 0.9.3524 debug, ansible-core 2.21.6). |
| iroquoisorg.ufw | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942649, 0.9.3524 debug, ansible-core 2.21.6). |
| jasonheecs.ubuntu-python-raw | ✅ Clean (ubuntu, round29942689, 0.9.3524 debug, ansible-core 2.21.6). |
| jetune.java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942680, 0.9.3524 debug, ansible-core 2.21.6). |
| jffz.netdata | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942644, 0.9.3524 debug, ansible-core 2.21.6). |
| jkanclerz.deploy-project-php-symfony | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942657, 0.9.3524 debug, ansible-core 2.21.6). |
| juwai.nginx | ✅ Clean (rocky, round29942672, 0.9.3524 debug, ansible-core 2.21.6). |
| kbrebanov.erlang | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942674, 0.9.3524 debug, ansible-core 2.21.6). |
| mablanco.antirootkits | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942652, 0.9.3524 debug, ansible-core 2.21.6). |
| markahesketh.ufw | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942700, 0.9.3524 debug, ansible-core 2.21.6). |
| mk-ansible-roles.check_reboot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942641, 0.9.3524 debug, ansible-core 2.21.6). |
| mk-ansible-roles.setup_nfs_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942642, 0.9.3524 debug, ansible-core 2.21.6). |
| mrlesmithjr.change-hostname | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942659, 0.9.3524 debug, ansible-core 2.21.6). |
| mrlesmithjr.config-interfaces | ✅ Clean (ubuntu, round29942707, 0.9.3524 debug, ansible-core 2.21.6). |
| mrlesmithjr.elk-kibana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942712, 0.9.3524 debug, ansible-core 2.21.6). |
| mrlesmithjr.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942639, 0.9.3524 debug, ansible-core 2.21.6). |
| nwoetzel.eclipse | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942667, 0.9.3524 debug, ansible-core 2.21.6). |
| oasis_roles.chrony | ✅ Clean (rocky, round29942660, 0.9.3524 debug, ansible-core 2.21.6). |
| olipinski.openbao | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942709, 0.9.3524 debug, ansible-core 2.21.6). |
| openmicroscopy.omero_prometheus_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942701, 0.9.3524 debug, ansible-core 2.21.6). |
| pluggero.tool_installer | ✅ Clean (ubuntu, round29942713, 0.9.3524 debug, ansible-core 2.21.6). |
| rbicker.nextcloud | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942686, 0.9.3524 debug, ansible-core 2.21.6). |
| rchouinard.secure_sshd | ✅ Clean (ubuntu, round29942631, 0.9.3524 debug, ansible-core 2.21.6). |
| rdeknijf.chromedriver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942651, 0.9.3524 debug, ansible-core 2.21.6). |
| robertdebock.desktop | ✅ Clean (ubuntu, round29942663, 0.9.3524 debug, ansible-core 2.21.6). |
| skriptfabrik.pacemaker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942762, 0.9.3530 debug, ansible-core 2.21.6). |
| tbaczynski.auditbeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942682, 0.9.3524 debug, ansible-core 2.21.6). |
| thorian93.ssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942684, 0.9.3524 debug, ansible-core 2.21.6). |
| thulium_drake.ipa_ssl | ✅ Clean (ubuntu, round29942647, 0.9.3524 debug, ansible-core 2.21.6). |
| thystips.gh_assets | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942763, 0.9.3530 debug, ansible-core 2.21.6). |
| usegalaxy_eu.grafana_matrix_forwarder | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942699, 0.9.3524 debug, ansible-core 2.21.6). |
| veselahouba.docker_container | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942703, 0.9.3524 debug, ansible-core 2.21.6). |
| volker-raschek.certificate_authority | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942632, 0.9.3524 debug, ansible-core 2.21.6). |
| yethal.nushell | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942636, 0.9.3524 debug, ansible-core 2.21.6). |
| ANXS.timezone | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942820, 0.9.3530 debug, ansible-core 2.21.6). |
| AlbanAndrieu.cmake | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942799, 0.9.3530 debug, ansible-core 2.21.6). |
| JRemitz.jenkins_docker_base | ✅ Clean (ubuntu, round29942777, 0.9.3530 debug, ansible-core 2.21.6). |
| KAMI911.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942836, 0.9.3530 debug, ansible-core 2.21.6). |
| Oefenweb.htop | ✅ Clean (ubuntu, round29942765, 0.9.3530 debug, ansible-core 2.21.6). |
| Oefenweb.pip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942848, 0.9.3530 debug, ansible-core 2.21.6). |
| Oefenweb.rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942844, 0.9.3530 debug, ansible-core 2.21.6). |
| PCextreme.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942786, 0.9.3530 debug, ansible-core 2.21.6). |
| Rheinwerk.sysdig_user_audit | ✅ Clean (ubuntu, round29942771, 0.9.3530 debug, ansible-core 2.21.6). |
| adarnimrod.openbsd-bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942837, 0.9.3530 debug, ansible-core 2.21.6). |
| amtega.python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943829, 0.9.3537 debug, ansible-core 2.21.6). |
| andrewrothstein.supervisord | ✅ Clean (ubuntu, round29942857, 0.9.3530 debug, ansible-core 2.21.6). |
| ansible-roles.ssh_known_hosts | ✅ Clean (rocky, round29942840, 0.9.3530 debug, ansible-core 2.21.6). |
| ansibleguy.infra_django_apache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942806, 0.9.3530 debug, ansible-core 2.21.6). |
| ansibleguy.infra_openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942817, 0.9.3530 debug, ansible-core 2.21.6). |
| ansibleguy.linux_bootstrap | ✅ Clean (rocky, round29942782, 0.9.3530 debug, ansible-core 2.21.6). |
| ansibleguy.sw_awx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943825, 0.9.3537 debug, ansible-core 2.21.6). |
| ansibleguy.sw_mailcow | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942795, 0.9.3530 debug, ansible-core 2.21.6). |
| ansibleguy.sw_nextcloud | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943824, 0.9.3537 debug, ansible-core 2.21.6). |
| ansibleguy.sw_proxmox_mail_gw | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942809, 0.9.3530 debug, ansible-core 2.21.6). |
| ansibleguy.sw_zabbix | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942804, 0.9.3530 debug, ansible-core 2.21.6). |
| aruhier.ansible_role_unbound | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942814, 0.9.3530 debug, ansible-core 2.21.6). |
| automium.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942774, 0.9.3530 debug, ansible-core 2.21.6). |
| azavea.vagrant | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942793, 0.9.3530 debug, ansible-core 2.21.6). |
| bennojoy.openldap_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942811, 0.9.3530 debug, ansible-core 2.21.6). |
| buluma.dsvpn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942780, 0.9.3530 debug, ansible-core 2.21.6). |
| buluma.earlyoom | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942853, 0.9.3530 debug, ansible-core 2.21.6). |
| buluma.elasticsearch_curator | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942858, 0.9.3530 debug, ansible-core 2.21.6). |
| bviktor.thirdparty | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942812, 0.9.3530 debug, ansible-core 2.21.6). |
| ccdc.cpp_build_machine_macos_configuration | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942823, 0.9.3530 debug, ansible-core 2.21.6). |
| ccdc.cpp_required_system_libraries | ✅ Clean (rocky, round29942798, 0.9.3530 debug, ansible-core 2.21.6). |
| cchurch.memcached | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959215, 0.9.3945 debug, ansible-core 2.21.6). |
| chriscowley.unifi_exporter | ✅ Clean (rocky, round29942784, 0.9.3530 debug, ansible-core 2.21.6). |
| chrismeyersfsu.required_vars | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942768, 0.9.3530 debug, ansible-core 2.21.6). |
| constrict0r.groups | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942856, 0.9.3530 debug, ansible-core 2.21.6). |
| constrict0r.jsnode | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942787, 0.9.3530 debug, ansible-core 2.21.6). |
| constrict0r.pyp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942819, 0.9.3530 debug, ansible-core 2.21.6). |
| constrict0r.sysconfig | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942813, 0.9.3530 debug, ansible-core 2.21.6). |
| constrict0r.task | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942842, 0.9.3530 debug, ansible-core 2.21.6). |
| constrict0r.upgrade | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942797, 0.9.3530 debug, ansible-core 2.21.6). |
| debops-contrib.etckeeper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943828, 0.9.3537 debug, ansible-core 2.21.6). |
| dmotte.disable_ipv6 | ✅ Clean (ubuntu, round29942855, 0.9.3530 debug, ansible-core 2.21.6). |
| elnur.ec2-init | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942781, 0.9.3530 debug, ansible-core 2.21.6). |
| entercloudsuite.pmm_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942769, 0.9.3530 debug, ansible-core 2.21.6). |
| fiaasco.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942854, 0.9.3530 debug, ansible-core 2.21.6). |
| finalgene.users | ✅ Clean (ubuntu, round29942773, 0.9.3530 debug, ansible-core 2.21.6). |
| freehck.script_with_locks | ✅ Clean (rocky, round29942818, 0.9.3530 debug, ansible-core 2.21.6). |
| fubarhouse.commons | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942808, 0.9.3530 debug, ansible-core 2.21.6). |
| gcoop-libre.volumes | ✅ Clean (ubuntu, round29942839, 0.9.3530 debug, ansible-core 2.21.6). |
| godleon.docker | ✅ Clean (ubuntu, round29943827, 0.9.3537 debug, ansible-core 2.21.6). |
| grycap.chronos | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942794, 0.9.3530 debug, ansible-core 2.21.6). |
| grycap.marathon | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942776, 0.9.3530 debug, ansible-core 2.21.6). |
| grzegorznowak.server_performance_assesment | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942852, 0.9.3530 debug, ansible-core 2.21.6). |
| hashbangcode.sendmail | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942789, 0.9.3530 debug, ansible-core 2.21.6). |
| idealista.consul_keystore_role | ✅ Clean (rocky, round29942766, 0.9.3530 debug, ansible-core 2.21.6). |
| imcitius.ansible_transparent_huge_pages | ✅ Clean (ubuntu, round29942825, 0.9.3530 debug, ansible-core 2.21.6). |
| indigo-dc.galaxycloud-refdata | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942832, 0.9.3530 debug, ansible-core 2.21.6). |
| indigo-dc.oneclient | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942775, 0.9.3530 debug, ansible-core 2.21.6). |
| jsecchiero.strongswan | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942826, 0.9.3530 debug, ansible-core 2.21.6). |
| kbrebanov.pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942783, 0.9.3530 debug, ansible-core 2.21.6). |
| lean_delivery.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942815, 0.9.3530 debug, ansible-core 2.21.6). |
| likg.timezone | ✅ Clean (ubuntu, round29942845, 0.9.3530 debug, ansible-core 2.21.6). |
| lobsterdore.fabio | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942822, 0.9.3530 debug, ansible-core 2.21.6). |
| lucasmaurice.common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942800, 0.9.3530 debug, ansible-core 2.21.6). |
| manala.cloud_init | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942796, 0.9.3530 debug, ansible-core 2.21.6). |
| manala.pam_ssh_agent_auth | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942850, 0.9.3530 debug, ansible-core 2.21.6). |
| matic-insurance.docker-redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942810, 0.9.3530 debug, ansible-core 2.21.6). |
| mdklatt.python3 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942846, 0.9.3530 debug, ansible-core 2.21.6). |
| mergermarket.pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942831, 0.9.3530 debug, ansible-core 2.21.6). |
| mikegleasonjr.swap | ✅ Clean (ubuntu, round29942841, 0.9.3530 debug, ansible-core 2.21.6). |
| mila.slurm_job_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942770, 0.9.3530 debug, ansible-core 2.21.6). |
| mrlesmithjr.ansible-debian-autoupdates | ✅ Clean (ubuntu, round29942821, 0.9.3530 debug, ansible-core 2.21.6). |
| mrlesmithjr.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942764, 0.9.3530 debug, ansible-core 2.21.6). |
| mrlesmithjr.samba | ✅ Clean (ubuntu, round29942803, 0.9.3530 debug, ansible-core 2.21.6). |
| mullholland.packages | ✅ Clean (rocky, round29942790, 0.9.3530 debug, ansible-core 2.21.6). |
| nahsi.vaultagent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942849, 0.9.3530 debug, ansible-core 2.21.6). |
| oasis_roles.reboot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942834, 0.9.3530 debug, ansible-core 2.21.6). |
| openmicroscopy.hosts-populate | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942827, 0.9.3530 debug, ansible-core 2.21.6). |
| robertdebock.cups | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942805, 0.9.3530 debug, ansible-core 2.21.6). |
| robertdebock.eclipse | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942847, 0.9.3530 debug, ansible-core 2.21.6). |
| robertdebock.investigate | ✅ Clean (ubuntu, round29942767, 0.9.3530 debug, ansible-core 2.21.6). |
| stackhpc.openhpc | ✅ Clean (ubuntu, round29942785, 0.9.3530 debug, ansible-core 2.21.6). |
| stafwag.cloud_localds | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942788, 0.9.3530 debug, ansible-core 2.21.6). |
| stafwag.qemu_img | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942851, 0.9.3530 debug, ansible-core 2.21.6). |
| tenantcloud.metricbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942833, 0.9.3530 debug, ansible-core 2.21.6). |
| thorian93.common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942828, 0.9.3530 debug, ansible-core 2.21.6). |
| thorian93.upgrade | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942772, 0.9.3530 debug, ansible-core 2.21.6). |
| trombik.language_ruby | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942778, 0.9.3530 debug, ansible-core 2.21.6). |
| ucsdlib.ansible-role-phantomjs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942830, 0.9.3530 debug, ansible-core 2.21.6). |
| uoi-io.libvirt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942792, 0.9.3530 debug, ansible-core 2.21.6). |
| vmware.vmware-workstation | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942816, 0.9.3530 debug, ansible-core 2.21.6). |
| warhorse.traefik_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943830, 0.9.3537 debug, ansible-core 2.21.6). |
| weareinteractive.timezone | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29942779, 0.9.3530 debug, ansible-core 2.21.6). |
| ypsman.apt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29942824, 0.9.3530 debug, ansible-core 2.21.6). |
| ypsman.base-packages | ✅ Clean (rocky, round29942838, 0.9.3530 debug, ansible-core 2.21.6). |
| 14rcole.ansible_role_lp_dummy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943841, 0.9.3537 debug, ansible-core 2.21.6). |
| AerisCloud.dynamodb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943894, 0.9.3537 debug, ansible-core 2.21.6). |
| ElaoInfra.mailcatcher | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943893, 0.9.3537 debug, ansible-core 2.21.6). |
| MichaelRigart.brightbox-ruby | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943849, 0.9.3537 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel10_ospp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943821, 0.9.3537 debug, ansible-core 2.21.6). |
| Restless-ET.aws-scripts-mon | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943912, 0.9.3537 debug, ansible-core 2.21.6). |
| Rheinwerk.set_server_timezone | ✅ Clean (rocky, round29943864, 0.9.3537 debug, ansible-core 2.21.6). |
| Stouts.apt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943839, 0.9.3537 debug, ansible-core 2.21.6). |
| Stouts.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943884, 0.9.3537 debug, ansible-core 2.21.6). |
| adfinis.icinga2_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943832, 0.9.3537 debug, ansible-core 2.21.6). |
| aloysius-lim.elasticsearch_api | ✅ Clean (rocky, round29943882, 0.9.3537 debug, ansible-core 2.21.6). |
| andock-ci.ansible_role_ssh_keys | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943908, 0.9.3537 debug, ansible-core 2.21.6). |
| andrelohmann.sury_php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943860, 0.9.3537 debug, ansible-core 2.21.6). |
| andrewrothstein.govc | ✅ Clean (rocky, round29943862, 0.9.3537 debug, ansible-core 2.21.6). |
| andrewrothstein.kubebuilder | ✅ Clean (ubuntu, round29943843, 0.9.3537 debug, ansible-core 2.21.6). |
| andrewrothstein.lua | ✅ Clean (ubuntu, round29943869, 0.9.3537 debug, ansible-core 2.21.6). |
| andrewrothstein.useful-groups | ✅ Clean (rocky, round29943842, 0.9.3537 debug, ansible-core 2.21.6). |
| atosatto.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943913, 0.9.3537 debug, ansible-core 2.21.6). |
| benformosa.updatedb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943833, 0.9.3537 debug, ansible-core 2.21.6). |
| bimdata.graylog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943873, 0.9.3537 debug, ansible-core 2.21.6). |
| bviktor.firewalld | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943879, 0.9.3537 debug, ansible-core 2.21.6). |
| bviktor.github_release | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943889, 0.9.3537 debug, ansible-core 2.21.6). |
| calvinbui.ansible_datadog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943903, 0.9.3537 debug, ansible-core 2.21.6). |
| calvinbui.ansible_docker | ✅ Clean (ubuntu, round29943845, 0.9.3537 debug, ansible-core 2.21.6). |
| ccdc.cpp_compiler | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943834, 0.9.3537 debug, ansible-core 2.21.6). |
| ccdc.scm_providers | ✅ Clean (rocky, round29943846, 0.9.3537 debug, ansible-core 2.21.6). |
| chadek.deploy_archive | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943870, 0.9.3537 debug, ansible-core 2.21.6). |
| cloudtooling.springboot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943904, 0.9.3541 debug, ansible-core 2.21.6). |
| cmusei.silk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943903, 0.9.3541 debug, ansible-core 2.21.6). |
| constrict0r.userconfig | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943840, 0.9.3537 debug, ansible-core 2.21.6). |
| csirtgadgets.cif | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943857, 0.9.3537 debug, ansible-core 2.21.6). |
| deluxebrain.ansible_role_dotnet_core | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943854, 0.9.3537 debug, ansible-core 2.21.6). |
| dev-sec.ansible_apache_hardening | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943851, 0.9.3537 debug, ansible-core 2.21.6). |
| dsegurag.ssl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943902, 0.9.3537 debug, ansible-core 2.21.6). |
| f500.beanstalkd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943855, 0.9.3537 debug, ansible-core 2.21.6). |
| galexrt.kernel-modules | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943909, 0.9.3537 debug, ansible-core 2.21.6). |
| gantsign.kops | ✅ Clean (rocky, round29943866, 0.9.3537 debug, ansible-core 2.21.6). |
| gantsign.swapspace | ✅ Clean (ubuntu, round29943863, 0.9.3537 debug, ansible-core 2.21.6). |
| geerlingguy.sonar-runner | ✅ Clean (rocky, round29943876, 0.9.3537 debug, ansible-core 2.21.6). |
| green_leader.codium | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943837, 0.9.3537 debug, ansible-core 2.21.6). |
| grycap.octave | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943831, 0.9.3537 debug, ansible-core 2.21.6). |
| idealista.apache_httpd_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943914, 0.9.3537 debug, ansible-core 2.21.6). |
| idealista.consul_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943905, 0.9.3537 debug, ansible-core 2.21.6). |
| insspb.hostname | ✅ Clean (ubuntu, round29943867, 0.9.3537 debug, ansible-core 2.21.6). |
| iquzart.cis_centos_8 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943885, 0.9.3537 debug, ansible-core 2.21.6). |
| j91321.auditbeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943906, 0.9.3537 debug, ansible-core 2.21.6). |
| jalessio.ROS | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943907, 0.9.3537 debug, ansible-core 2.21.6). |
| jradtilbrook.metricbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943883, 0.9.3537 debug, ansible-core 2.21.6). |
| kurron.base | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943872, 0.9.3537 debug, ansible-core 2.21.6). |
| laggyluke.newrelic-sysmond | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943915, 0.9.3537 debug, ansible-core 2.21.6). |
| lean_delivery.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943905, 0.9.3541 debug, ansible-core 2.21.6). |
| lean_delivery.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943891, 0.9.3537 debug, ansible-core 2.21.6). |
| levonet.docker_project_deploy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943910, 0.9.3537 debug, ansible-core 2.21.6). |
| m13tlabs.nvm | ✅ Clean (ubuntu, round29943823, 0.9.3537 debug, ansible-core 2.21.6). |
| mbocquet.dhcp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943847, 0.9.3537 debug, ansible-core 2.21.6). |
| micafer.ganglia | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943877, 0.9.3537 debug, ansible-core 2.21.6). |
| micko920.homelab_base_system | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943868, 0.9.3537 debug, ansible-core 2.21.6). |
| mrlesmithjr.manage-lvm | ✅ Clean (ubuntu, round29943881, 0.9.3537 debug, ansible-core 2.21.6). |
| mtpereira.passenger | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943859, 0.9.3537 debug, ansible-core 2.21.6). |
| nahsi.cadvisor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943904, 0.9.3537 debug, ansible-core 2.21.6). |
| nahsi.consul | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943911, 0.9.3537 debug, ansible-core 2.21.6). |
| nephelaiio.rxvt-unicode | ✅ Clean (rocky, round29943916, 0.9.3537 debug, ansible-core 2.21.6). |
| nephelaiio.zip | ✅ Clean (ubuntu, round29943887, 0.9.3537 debug, ansible-core 2.21.6). |
| nickjj.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943880, 0.9.3537 debug, ansible-core 2.21.6). |
| nycrecords.rhsm | ✅ Clean (ubuntu, round29943871, 0.9.3537 debug, ansible-core 2.21.6). |
| openmicroscopy.omero-web-apps | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943861, 0.9.3537 debug, ansible-core 2.21.6). |
| openmicroscopy.reboot-server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943853, 0.9.3537 debug, ansible-core 2.21.6). |
| pescobar.dehydrated | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943858, 0.9.3537 debug, ansible-core 2.21.6). |
| pluggero.tmux | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943820, 0.9.3537 debug, ansible-core 2.21.6). |
| provizanta.terraform | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943901, 0.9.3537 debug, ansible-core 2.21.6). |
| redouane.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943848, 0.9.3537 debug, ansible-core 2.21.6). |
| robertdebock.logwatch | ✅ Clean (rocky, round29943844, 0.9.3537 debug, ansible-core 2.21.6). |
| robertdebock.molecule | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943856, 0.9.3537 debug, ansible-core 2.21.6). |
| sergkondr-ansible.install-python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943836, 0.9.3537 debug, ansible-core 2.21.6). |
| smartlogic.github_keys | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943835, 0.9.3537 debug, ansible-core 2.21.6). |
| stafwag.virt_install_import | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943878, 0.9.3537 debug, ansible-core 2.21.6). |
| thbe.common | ✅ Clean (rocky, round29943852, 0.9.3537 debug, ansible-core 2.21.6). |
| thorian93.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943888, 0.9.3537 debug, ansible-core 2.21.6). |
| thorian93.certmanage | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943895, 0.9.3537 debug, ansible-core 2.21.6). |
| thorian93.journald | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943890, 0.9.3537 debug, ansible-core 2.21.6). |
| thorian93.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943875, 0.9.3537 debug, ansible-core 2.21.6). |
| thorian93.nextcloud | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943897, 0.9.3537 debug, ansible-core 2.21.6). |
| thorian93.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943898, 0.9.3537 debug, ansible-core 2.21.6). |
| thorian93.sudo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943892, 0.9.3537 debug, ansible-core 2.21.6). |
| torian.newrelic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943896, 0.9.3537 debug, ansible-core 2.21.6). |
| trombik.sensu_go_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943865, 0.9.3537 debug, ansible-core 2.21.6). |
| tschifftner.n98_magerun | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943899, 0.9.3537 debug, ansible-core 2.21.6). |
| v0112358.redis_cluster | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943838, 0.9.3537 debug, ansible-core 2.21.6). |
| vitalk.secure-ssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943900, 0.9.3537 debug, ansible-core 2.21.6). |
| ANXS.python | ✅ Clean (ubuntu, round29943994, 0.9.3541 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.geoip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943927, 0.9.3541 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.ip | ✅ Clean (rocky, round29943935, 0.9.3541 debug, ansible-core 2.21.6). |
| MaxValue.security | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943997, 0.9.3541 debug, ansible-core 2.21.6). |
| Oefenweb.bash | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943931, 0.9.3541 debug, ansible-core 2.21.6). |
| Oefenweb.slack | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943929, 0.9.3541 debug, ansible-core 2.21.6). |
| Stouts.celery | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943946, 0.9.3541 debug, ansible-core 2.21.6). |
| aarna-stream.docker_engine | ✅ Clean (ubuntu, round29943998, 0.9.3541 debug, ansible-core 2.21.6). |
| aarna-stream.podman | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943996, 0.9.3541 debug, ansible-core 2.21.6). |
| aem_design.aem_verify | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943962, 0.9.3541 debug, ansible-core 2.21.6). |
| alvistack.crowd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943955, 0.9.3541 debug, ansible-core 2.21.6). |
| amtega.gitlab_mr_fact | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943985, 0.9.3541 debug, ansible-core 2.21.6). |
| andrewrothstein.linkerd | ✅ Clean (ubuntu, round29943984, 0.9.3541 debug, ansible-core 2.21.6). |
| andrewrothstein.pandoc | ✅ Clean (ubuntu, round29943908, 0.9.3541 debug, ansible-core 2.21.6). |
| andrewrothstein.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944251, 0.9.3546 debug, ansible-core 2.21.6). |
| andrewrothstein.zookeeper | ✅ Clean (rocky, round29943913, 0.9.3541 debug, ansible-core 2.21.6). |
| azavea.apache2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943983, 0.9.3541 debug, ansible-core 2.21.6). |
| azavea.collectd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943989, 0.9.3541 debug, ansible-core 2.21.6). |
| bodsch.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943917, 0.9.3541 debug, ansible-core 2.21.6). |
| boutetnico.geoipupdate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943941, 0.9.3541 debug, ansible-core 2.21.6). |
| buluma.gnome | ✅ Clean (ubuntu, round29943934, 0.9.3541 debug, ansible-core 2.21.6). |
| buluma_solr | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29943925, 0.9.3541 debug, ansible-core 2.21.6). |
| ccdc_cpp_required_tools | ❌ TF_APPLY_FAILED (ubuntu, round29943976, 0.9.3541 debug, ansible-core 2.21.6). |
| cdomingos.multipath | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944000, 0.9.3541 debug, ansible-core 2.21.6). |
| chombourger_packer-debian | ❌ TF_APPLY_FAILED (ubuntu, round29944243, 0.9.3546 debug, ansible-core 2.21.6). |
| chusiang.helloworld | ✅ Clean (ubuntu, round29943956, 0.9.3541 debug, ansible-core 2.21.6). |
| claranet.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943909, 0.9.3541 debug, ansible-core 2.21.6). |
| constrict0r.constructor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943945, 0.9.3541 debug, ansible-core 2.21.6). |
| constrict0r.servicez | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943987, 0.9.3541 debug, ansible-core 2.21.6). |
| constrict0r.users | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943949, 0.9.3541 debug, ansible-core 2.21.6). |
| darkwizard242.nordvpn | ✅ Clean (ubuntu, round29943928, 0.9.3541 debug, ansible-core 2.21.6). |
| darthwade.wordpress | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943915, 0.9.3541 debug, ansible-core 2.21.6). |
| davidalger.cloud_sql_proxy | ✅ Clean (rocky, round29943973, 0.9.3541 debug, ansible-core 2.21.6). |
| davidalger.repo_ius | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944246, 0.9.3546 debug, ansible-core 2.21.6). |
| dochang.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944249, 0.9.3546 debug, ansible-core 2.21.6). |
| drpsychick_ansible_testing | ❌ TF_APPLY_FAILED (ubuntu, round29943940, 0.9.3541 debug, ansible-core 2.21.6). |
| elreydetoda.textbelt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944244, 0.9.3546 debug, ansible-core 2.21.6). |
| entercloudsuite.ansible_cfssl | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944442, 0.9.3552 debug, ansible-core 2.21.6). |
| exphost.create_user | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943971, 0.9.3541 debug, ansible-core 2.21.6). |
| franckdelage.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943970, 0.9.3541 debug, ansible-core 2.21.6). |
| grofers.barman | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943999, 0.9.3541 debug, ansible-core 2.21.6). |
| grycap.glusterfs | ✅ Clean (rocky, round29943975, 0.9.3541 debug, ansible-core 2.21.6). |
| grycap.horovod | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944001, 0.9.3541 debug, ansible-core 2.21.6). |
| guisea.automysqlbackup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943942, 0.9.3541 debug, ansible-core 2.21.6). |
| indigo-dc.slurm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943930, 0.9.3541 debug, ansible-core 2.21.6). |
| justereseau.oxidized | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943988, 0.9.3541 debug, ansible-core 2.21.6). |
| kevincoakley.disk | ✅ Clean (ubuntu, round29943954, 0.9.3541 debug, ansible-core 2.21.6). |
| kunik.deploy-npm-install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943978, 0.9.3541 debug, ansible-core 2.21.6). |
| labpositiva.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943921, 0.9.3541 debug, ansible-core 2.21.6). |
| labpositiva.opbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943950, 0.9.3541 debug, ansible-core 2.21.6). |
| lafarer.osx-defaults | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943958, 0.9.3541 debug, ansible-core 2.21.6). |
| ldx.cpufrequtils | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943936, 0.9.3541 debug, ansible-core 2.21.6). |
| lean_delivery.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943974, 0.9.3541 debug, ansible-core 2.21.6). |
| mahdi22.mariadb_install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943959, 0.9.3541 debug, ansible-core 2.21.6). |
| manala.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943960, 0.9.3541 debug, ansible-core 2.21.6). |
| manala.oauth2_proxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943965, 0.9.3541 debug, ansible-core 2.21.6). |
| marvel-nccr.cp2k | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943981, 0.9.3541 debug, ansible-core 2.21.6). |
| marvel-nccr.quantum_espresso | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943953, 0.9.3541 debug, ansible-core 2.21.6). |
| marvel-nccr.simulationbase | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943924, 0.9.3541 debug, ansible-core 2.21.6). |
| naftulikay.time | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943990, 0.9.3541 debug, ansible-core 2.21.6). |
| nahsi.nodeexporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943966, 0.9.3541 debug, ansible-core 2.21.6). |
| nahsi.nomad | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943923, 0.9.3541 debug, ansible-core 2.21.6). |
| nahsi.promtail | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943972, 0.9.3541 debug, ansible-core 2.21.6). |
| nahsi.vault | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943977, 0.9.3541 debug, ansible-core 2.21.6). |
| nativetouch.aws-metrics | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943957, 0.9.3541 debug, ansible-core 2.21.6). |
| nephelaiio.unifi_controller | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943932, 0.9.3541 debug, ansible-core 2.21.6). |
| nycrecords.yum_config_manager | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943912, 0.9.3541 debug, ansible-core 2.21.6). |
| openmicroscopy.cadvisor | ✅ Clean (rocky, round29943939, 0.9.3541 debug, ansible-core 2.21.6). |
| php-coder.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943980, 0.9.3541 debug, ansible-core 2.21.6). |
| remyma.ansible-artemis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943969, 0.9.3541 debug, ansible-core 2.21.6). |
| robertdebock.gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943964, 0.9.3541 debug, ansible-core 2.21.6). |
| robertdebock.lvm | ✅ Clean (rocky, round29943933, 0.9.3541 debug, ansible-core 2.21.6). |
| robertdebock.mssql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964896, 0.9.4025 debug, ansible-core 2.21.6). |
| robertdebock.tftpd | ✅ Clean (rocky, round29943979, 0.9.3541 debug, ansible-core 2.21.6). |
| rolehippie.apache | ✅ Clean (ubuntu, round29943986, 0.9.3541 debug, ansible-core 2.21.6). |
| securCom.nftables | ✅ Clean (rocky, round29943963, 0.9.3541 debug, ansible-core 2.21.6). |
| serverbee.selinux_custom_module | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943992, 0.9.3541 debug, ansible-core 2.21.6). |
| sfromm.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943918, 0.9.3541 debug, ansible-core 2.21.6). |
| sky_joker.ansible_vmware_govcsim_provisioner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943968, 0.9.3541 debug, ansible-core 2.21.6). |
| softasap.sa_box_bootstap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943961, 0.9.3541 debug, ansible-core 2.21.6). |
| stafwag.libvirt | ✅ Clean (ubuntu, round29943938, 0.9.3541 debug, ansible-core 2.21.6). |
| stephrobert.bootstrap | ✅ Clean (rocky, round29943991, 0.9.3541 debug, ansible-core 2.21.6). |
| tcharl.ansible_virtualization | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943911, 0.9.3541 debug, ansible-core 2.21.6). |
| tehtbl.update | ✅ Clean (rocky, round29943919, 0.9.3541 debug, ansible-core 2.21.6). |
| thedumbtechguy.unattended-upgrades | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943967, 0.9.3541 debug, ansible-core 2.21.6). |
| thorian93.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943916, 0.9.3541 debug, ansible-core 2.21.6). |
| thorian93.firewall | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943920, 0.9.3541 debug, ansible-core 2.21.6). |
| thorian93.proxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943943, 0.9.3541 debug, ansible-core 2.21.6). |
| thulium_drake.adjoin | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943951, 0.9.3541 debug, ansible-core 2.21.6). |
| timorunge.proxysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943993, 0.9.3541 debug, ansible-core 2.21.6). |
| tommarshall.mycli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29943947, 0.9.3541 debug, ansible-core 2.21.6). |
| trombik.hosts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943922, 0.9.3541 debug, ansible-core 2.21.6). |
| tssgery.docker_compose_generator | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943948, 0.9.3541 debug, ansible-core 2.21.6). |
| votum.vagrant-gitconfig | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943906, 0.9.3541 debug, ansible-core 2.21.6). |
| wunzeco.influxdb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29943914, 0.9.3541 debug, ansible-core 2.21.6). |
| ypsman.sshd_config | ✅ Clean (rocky, round29943995, 0.9.3541 debug, ansible-core 2.21.6). |
| AerisCloud.disk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944224, 0.9.3546 debug, ansible-core 2.21.6). |
| Aplyca.S3fs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944280, 0.9.3546 debug, ansible-core 2.21.6). |
| CarlosLongarela.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944281, 0.9.3546 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.ansible_go | ✅ Clean (ubuntu, round29944309, 0.9.3546 debug, ansible-core 2.21.6). |
| Dalee.install-locales | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944263, 0.9.3546 debug, ansible-core 2.21.6). |
| ONLYOFFICE.documentserver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944289, 0.9.3546 debug, ansible-core 2.21.6). |
| SimpliField.mongo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944275, 0.9.3546 debug, ansible-core 2.21.6). |
| UnderGreen.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944222, 0.9.3546 debug, ansible-core 2.21.6). |
| aarna-stream.kind | ✅ Clean (rocky, round29944254, 0.9.3546 debug, ansible-core 2.21.6). |
| aarna-stream.kubectl | ✅ Clean (ubuntu, round29944253, 0.9.3546 debug, ansible-core 2.21.6). |
| aarna-stream.kubic | ✅ Clean (rocky, round29944260, 0.9.3546 debug, ansible-core 2.21.6). |
| aarna-stream.tls | ✅ Clean (ubuntu, round29944255, 0.9.3546 debug, ansible-core 2.21.6). |
| adrianjuhl.git | ✅ Clean (rocky, round29944286, 0.9.3546 debug, ansible-core 2.21.6). |
| amtega.epel | ✅ Clean (rocky, round29944228, 0.9.3546 debug, ansible-core 2.21.6). |
| amtega.etc_hosts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944225, 0.9.3546 debug, ansible-core 2.21.6). |
| amtega.mounts | ✅ Clean (rocky, round29944226, 0.9.3546 debug, ansible-core 2.21.6). |
| amtega.packages | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944229, 0.9.3546 debug, ansible-core 2.21.6). |
| amtega.proxy_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944227, 0.9.3546 debug, ansible-core 2.21.6). |
| andrelohmann.percona_mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944312, 0.9.3546 debug, ansible-core 2.21.6). |
| andrelohmann.prometheus_nginx_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944259, 0.9.3546 debug, ansible-core 2.21.6). |
| andrewrothstein.coredns | ✅ Clean (ubuntu, round29944295, 0.9.3546 debug, ansible-core 2.21.6). |
| andrewrothstein.miniconda | ✅ Clean (ubuntu, round29944221, 0.9.3546 debug, ansible-core 2.21.6). |
| andrewrothstein.popeye | ✅ Clean (rocky, round29944308, 0.9.3546 debug, ansible-core 2.21.6). |
| andrewrothstein.scala | ✅ Clean (rocky, round29944314, 0.9.3546 debug, ansible-core 2.21.6). |
| ansible_security.ids_rule_facts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944233, 0.9.3546 debug, ansible-core 2.21.6). |
| asg1612.ansible_role_prom_grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944234, 0.9.3546 debug, ansible-core 2.21.6). |
| asg1612.traefik | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944232, 0.9.3546 debug, ansible-core 2.21.6). |
| azavea.statsite | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944315, 0.9.3546 debug, ansible-core 2.21.6). |
| bdellegrazie.ansible-role-serverspec_test_dependencies | ✅ Clean (rocky, round29944278, 0.9.3546 debug, ansible-core 2.21.6). |
| bodsch.awscli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944230, 0.9.3546 debug, ansible-core 2.21.6). |
| bramford.packer | ✅ Clean (ubuntu, round29944299, 0.9.3546 debug, ansible-core 2.21.6). |
| buluma.bareos_repository | ✅ Clean (ubuntu, round29944231, 0.9.3546 debug, ansible-core 2.21.6). |
| buluma.zabbix_web | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944236, 0.9.3546 debug, ansible-core 2.21.6). |
| bviktor.selinux_cil | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944262, 0.9.3546 debug, ansible-core 2.21.6). |
| bviktor.servicecheck | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944292, 0.9.3546 debug, ansible-core 2.21.6). |
| ccdc.cpp_required_tools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944443, 0.9.3552 debug, ansible-core 2.21.6). |
| chameleon.docker_service | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944445, 0.9.3552 debug, ansible-core 2.21.6). |
| chameleon.periodic_task | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944313, 0.9.3546 debug, ansible-core 2.21.6). |
| csuka.mongodb_ubuntu | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944307, 0.9.3546 debug, ansible-core 2.21.6). |
| cytopia.cloudformation | ✅ Clean (ubuntu, round29944239, 0.9.3546 debug, ansible-core 2.21.6). |
| darexsu.apache | ✅ Clean (ubuntu, round29944285, 0.9.3546 debug, ansible-core 2.21.6). |
| davidalger.php_fpm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944320, 0.9.3546 debug, ansible-core 2.21.6). |
| djalexd.docker-swarm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944300, 0.9.3546 debug, ansible-core 2.21.6). |
| don_rumata.ansible_role_install_aptly | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944303, 0.9.3546 debug, ansible-core 2.21.6). |
| drpsychick.ansible_testing | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944247, 0.9.3546 debug, ansible-core 2.21.6). |
| ea31337.wine | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944272, 0.9.3546 debug, ansible-core 2.21.6). |
| elan.opencast_firewalld | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944270, 0.9.3546 debug, ansible-core 2.21.6). |
| ggiinnoo.webserver | ✅ Clean (rocky, round29944302, 0.9.3546 debug, ansible-core 2.21.6). |
| githubixx.kubernetes_worker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944284, 0.9.3546 debug, ansible-core 2.21.6). |
| hadrienpatte.jellyfin | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944287, 0.9.3546 debug, ansible-core 2.21.6). |
| hampusstrom.headscale | ❌ Divergent - issue #2439 (ubuntu, round29944326, 0.9.3546 debug, ansible-core 2.21.6). |
| hpcloud-mon.kafka | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944311, 0.9.3546 debug, ansible-core 2.21.6). |
| hspaans.wpcli | ✅ Clean (rocky, round29944282, 0.9.3546 debug, ansible-core 2.21.6). |
| idealista_solr_role | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29944237, 0.9.3546 debug, ansible-core 2.21.6). |
| infOpen.xvfb | ✅ Clean (ubuntu, round29944267, 0.9.3546 debug, ansible-core 2.21.6). |
| jradtilbrook.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944293, 0.9.3546 debug, ansible-core 2.21.6). |
| jsecchiero.pmm_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944265, 0.9.3546 debug, ansible-core 2.21.6). |
| julb.shell_aliases | ✅ Clean (ubuntu, round29944273, 0.9.3546 debug, ansible-core 2.21.6). |
| juwai.laravel | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944310, 0.9.3546 debug, ansible-core 2.21.6). |
| juwai.php-zerorpc | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944283, 0.9.3546 debug, ansible-core 2.21.6). |
| kosssi.apt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944268, 0.9.3546 debug, ansible-core 2.21.6). |
| lifeofguenter.timesync | ✅ Clean (ubuntu, round29944271, 0.9.3546 debug, ansible-core 2.21.6). |
| lrk.ansible_role_sjk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944238, 0.9.3546 debug, ansible-core 2.21.6). |
| marvel-nccr_ubuntu_desktop | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29957433, 0.9.3919 debug, ansible-core 2.21.6). |
| marverix.chromium | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944446, 0.9.3552 debug, ansible-core 2.21.6). |
| mayniklas.yubikey_ssh | ✅ Clean (ubuntu, round29944235, 0.9.3546 debug, ansible-core 2.21.6). |
| mickaelperrin.ansible_bitwarden_lookup_plugin | ✅ Clean (rocky, round29944304, 0.9.3546 debug, ansible-core 2.21.6). |
| mircomasa.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944240, 0.9.3546 debug, ansible-core 2.21.6). |
| mkubenka.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944258, 0.9.3546 debug, ansible-core 2.21.6). |
| mosonyi.kafka_exporter | ✅ Clean (rocky, round29944274, 0.9.3546 debug, ansible-core 2.21.6). |
| oasis_roles.satellite_storage | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944298, 0.9.3546 debug, ansible-core 2.21.6). |
| ohr486.elixir | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944305, 0.9.3546 debug, ansible-core 2.21.6). |
| openmicroscopy.omero-web-runtime | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944290, 0.9.3546 debug, ansible-core 2.21.6). |
| oxlorg.pki | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944317, 0.9.3546 debug, ansible-core 2.21.6). |
| pngmbh.ansible_traefik_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944318, 0.9.3546 debug, ansible-core 2.21.6). |
| ricsanfre.rustfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944266, 0.9.3546 debug, ansible-core 2.21.6). |
| robertdebock.clamav | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944294, 0.9.3546 debug, ansible-core 2.21.6). |
| robertdebock.update | ✅ Clean (ubuntu, round29944223, 0.9.3546 debug, ansible-core 2.21.6). |
| rolehippie.coredns | ✅ Clean (rocky, round29944296, 0.9.3546 debug, ansible-core 2.21.6). |
| rolehippie.traefik | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944269, 0.9.3546 debug, ansible-core 2.21.6). |
| rzfeeser.ansible_role_minecraft | ✅ Clean (ubuntu, round29944261, 0.9.3546 debug, ansible-core 2.21.6). |
| spk83.gitlab-config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944252, 0.9.3546 debug, ansible-core 2.21.6). |
| supertarto.wikijs | ✅ Clean (ubuntu, round29944291, 0.9.3546 debug, ansible-core 2.21.6). |
| tcharl.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944297, 0.9.3546 debug, ansible-core 2.21.6). |
| thulium_drake.ldap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944257, 0.9.3546 debug, ansible-core 2.21.6). |
| thulium_drake.nginx_revproxy | ✅ Clean (rocky, round29944256, 0.9.3546 debug, ansible-core 2.21.6). |
| torian.celery | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944279, 0.9.3546 debug, ansible-core 2.21.6). |
| tschifftner.users | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944264, 0.9.3546 debug, ansible-core 2.21.6). |
| tvieira.powerline-fonts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944306, 0.9.3546 debug, ansible-core 2.21.6). |
| ypsman.backports | ✅ Clean (rocky, round29944288, 0.9.3546 debug, ansible-core 2.21.6). |
| ypsman.docker | ✅ Clean (ubuntu, round29944319, 0.9.3546 debug, ansible-core 2.21.6). |
| ypsman.ssl | ✅ Clean (ubuntu, round29944301, 0.9.3546 debug, ansible-core 2.21.6). |
| zeerayne.openwrt | ✅ Clean (ubuntu, round29944241, 0.9.3546 debug, ansible-core 2.21.6). |
| AdopteUnOps.upgrade-packages | ✅ Clean (ubuntu, round29944504, 0.9.3552 debug, ansible-core 2.21.6). |
| Lusitaniae.sa_loki_promtail | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944451, 0.9.3552 debug, ansible-core 2.21.6). |
| Oefenweb.mailcatcher | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944521, 0.9.3552 debug, ansible-core 2.21.6). |
| Oefenweb_virtualbox | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29957437, 0.9.3919 debug, ansible-core 2.21.6). |
| P4T12ICK.ludus_ar_windows | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957434, 0.9.3919 debug, ansible-core 2.21.6). |
| PeterMosmans.virtualbox-guest | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944478, 0.9.3552 debug, ansible-core 2.21.6). |
| adelaidearnauld.helloweb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957588, 0.9.3919 debug, ansible-core 2.21.6). |
| andrewrothstein.dnsmasq | ✅ Clean (rocky, round29944457, 0.9.3552 debug, ansible-core 2.21.6). |
| andrewrothstein.docker_binaries | ✅ Clean (rocky, round29944473, 0.9.3552 debug, ansible-core 2.21.6). |
| andrewrothstein.flyway | ✅ Clean (ubuntu, round29944514, 0.9.3552 debug, ansible-core 2.21.6). |
| andrewrothstein.nancy | ✅ Clean (ubuntu, round29944472, 0.9.3552 debug, ansible-core 2.21.6). |
| andrewrothstein.rstudio-server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944518, 0.9.3552 debug, ansible-core 2.21.6). |
| andrewrothstein.rust | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944456, 0.9.3552 debug, ansible-core 2.21.6). |
| andrewrothstein.service_account | ✅ Clean (rocky, round29944527, 0.9.3552 debug, ansible-core 2.21.6). |
| andrewrothstein.subgit | ✅ Clean (rocky, round29957436, 0.9.3919 debug, ansible-core 2.21.6). |
| andrewrothstein.tfsec | ✅ Clean (rocky, round29944511, 0.9.3552 debug, ansible-core 2.21.6). |
| ansible-roles.php_fpm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944482, 0.9.3552 debug, ansible-core 2.21.6). |
| antmelekhin.java | ✅ Clean (ubuntu, round29944506, 0.9.3552 debug, ansible-core 2.21.6). |
| anton_sidelnikov.terraform | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944493, 0.9.3552 debug, ansible-core 2.21.6). |
| automium.consul | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944503, 0.9.3552 debug, ansible-core 2.21.6). |
| azavea.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944489, 0.9.3552 debug, ansible-core 2.21.6). |
| azavea.yarn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944516, 0.9.3552 debug, ansible-core 2.21.6). |
| bennoislost.modman | ✅ Clean (ubuntu, round29944488, 0.9.3552 debug, ansible-core 2.21.6). |
| bimdata.fluentd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944491, 0.9.3552 debug, ansible-core 2.21.6). |
| bingoarun.rabbitmq-container | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944528, 0.9.3552 debug, ansible-core 2.21.6). |
| blackstar257.resolv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944454, 0.9.3552 debug, ansible-core 2.21.6). |
| brucellino.consul | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944480, 0.9.3552 debug, ansible-core 2.21.6). |
| buluma.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944505, 0.9.3552 debug, ansible-core 2.21.6). |
| buluma.glusterfs | ✅ Clean (ubuntu, round29944440, 0.9.3552 debug, ansible-core 2.21.6). |
| buluma.rabbitvcs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944531, 0.9.3552 debug, ansible-core 2.21.6). |
| chombourger.packer-debian | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944441, 0.9.3552 debug, ansible-core 2.21.6). |
| consensys.lighthouse | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944479, 0.9.3552 debug, ansible-core 2.21.6). |
| ctorgalson.nerdfonts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944525, 0.9.3552 debug, ansible-core 2.21.6). |
| cyberitas.java11 | ✅ Clean (rocky, round29944487, 0.9.3552 debug, ansible-core 2.21.6). |
| diodonfrost.logrotate | ✅ Clean (ubuntu, round29944520, 0.9.3552 debug, ansible-core 2.21.6). |
| dockpack.base_cmake | ✅ Clean (rocky, round29944455, 0.9.3552 debug, ansible-core 2.21.6). |
| ei-grad.newrelic-npi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944526, 0.9.3552 debug, ansible-core 2.21.6). |
| elan.opencast_selinux | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944460, 0.9.3552 debug, ansible-core 2.21.6). |
| entanet_devops.craft | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944485, 0.9.3552 debug, ansible-core 2.21.6). |
| exterrestris.sanoid | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944470, 0.9.3552 debug, ansible-core 2.21.6). |
| gdamjan.uwsgi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944515, 0.9.3552 debug, ansible-core 2.21.6). |
| geerlingguy.tomcat6 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944495, 0.9.3552 debug, ansible-core 2.21.6). |
| gremid.iipsrv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944523, 0.9.3552 debug, ansible-core 2.21.6). |
| grzegorzfranus.github_runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944458, 0.9.3552 debug, ansible-core 2.21.6). |
| grzegorzfranus.tailscale | ✅ Clean (rocky, round29944517, 0.9.3552 debug, ansible-core 2.21.6). |
| hanru.lsyncd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944508, 0.9.3552 debug, ansible-core 2.21.6). |
| hurricanehrndz.nerdfonts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944535, 0.9.3552 debug, ansible-core 2.21.6). |
| iesplin.vscode | ✅ Clean (ubuntu, round29944522, 0.9.3552 debug, ansible-core 2.21.6). |
| infOpen.rsync-server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957439, 0.9.3919 debug, ansible-core 2.21.6). |
| ipr-cnrs.fusioninventory | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944469, 0.9.3552 debug, ansible-core 2.21.6). |
| ivansible.lin_base | ✅ Clean (ubuntu, round29944474, 0.9.3552 debug, ansible-core 2.21.6). |
| jahrik.zsh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944510, 0.9.3552 debug, ansible-core 2.21.6). |
| jkrue.theia_ide | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944532, 0.9.3552 debug, ansible-core 2.21.6). |
| jonaspammer.goaccess | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944471, 0.9.3552 debug, ansible-core 2.21.6). |
| jonaspammer.motd | ✅ Clean (rocky, round29944481, 0.9.3552 debug, ansible-core 2.21.6). |
| jpnewman.elk-logstash-indexer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947419, 0.9.3588 debug, ansible-core 2.21.6). |
| jswetzen.automatic-ripping-machine | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944542, 0.9.3552 debug, ansible-core 2.21.6). |
| kaihei777.ansible_role_efs_lightsail | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944502, 0.9.3552 debug, ansible-core 2.21.6). |
| kaihei777.ansible_role_goofys | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944500, 0.9.3552 debug, ansible-core 2.21.6). |
| kaihei777.ansible_role_mysql_community_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944448, 0.9.3552 debug, ansible-core 2.21.6). |
| kbrebanov.openvpn_as | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944465, 0.9.3552 debug, ansible-core 2.21.6). |
| kbrebanov.packer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944466, 0.9.3552 debug, ansible-core 2.21.6). |
| l3d.avahi_client | ✅ Clean (ubuntu, round29944476, 0.9.3552 debug, ansible-core 2.21.6). |
| metno.dns | ✅ Clean (ubuntu, round29944462, 0.9.3552 debug, ansible-core 2.21.6). |
| mimacom.lvs-snapshot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944459, 0.9.3552 debug, ansible-core 2.21.6). |
| mrlesmithjr.guacamole | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944486, 0.9.3552 debug, ansible-core 2.21.6). |
| mrlesmithjr.lighttpd | ✅ Clean (rocky, round29944507, 0.9.3552 debug, ansible-core 2.21.6). |
| mrlesmithjr.sensu | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944534, 0.9.3552 debug, ansible-core 2.21.6). |
| naftulikay.vagrant-base | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957440, 0.9.3919 debug, ansible-core 2.21.6). |
| netresearch.certificates_from_vault | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944529, 0.9.3552 debug, ansible-core 2.21.6). |
| nierdz.nextcloud | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944477, 0.9.3552 debug, ansible-core 2.21.6). |
| nolte.msopenjdk | ✅ Clean (ubuntu, round29944490, 0.9.3552 debug, ansible-core 2.21.6). |
| onelove-roles.freebsd-common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944475, 0.9.3552 debug, ansible-core 2.21.6). |
| ontic.account | ✅ Clean (ubuntu, round29944452, 0.9.3552 debug, ansible-core 2.21.6). |
| papanito.rsyslog | ✅ Clean (rocky, round29944509, 0.9.3552 debug, ansible-core 2.21.6). |
| pwelch.avahi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944463, 0.9.3552 debug, ansible-core 2.21.6). |
| rolehippie.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944461, 0.9.3552 debug, ansible-core 2.21.6). |
| rolehippie.swap | ✅ Clean (rocky, round29944519, 0.9.3552 debug, ansible-core 2.21.6). |
| sansible.newrelic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944453, 0.9.3552 debug, ansible-core 2.21.6). |
| sansible.pyenv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944484, 0.9.3552 debug, ansible-core 2.21.6). |
| seregatte.openresty | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944524, 0.9.3552 debug, ansible-core 2.21.6). |
| sorrowless.pw_policy | ✅ Clean (ubuntu, round29944530, 0.9.3552 debug, ansible-core 2.21.6). |
| stephrobert.openscap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944494, 0.9.3552 debug, ansible-core 2.21.6). |
| tbaczynski.pdns_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944533, 0.9.3552 debug, ansible-core 2.21.6). |
| torian.consul | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944496, 0.9.3552 debug, ansible-core 2.21.6). |
| trombik.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944498, 0.9.3552 debug, ansible-core 2.21.6). |
| tsukune_ch.canonical_livepatch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944447, 0.9.3552 debug, ansible-core 2.21.6). |
| unglaublicherdude.ansible_build_and_push_docker_image | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944513, 0.9.3552 debug, ansible-core 2.21.6). |
| warhorse.cobaltstrike_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957484, 0.9.3919 debug, ansible-core 2.21.6). |
| warhorse.neo4j_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944501, 0.9.3552 debug, ansible-core 2.21.6). |
| wittdennis.install-helm | ✅ Clean (ubuntu, round29944468, 0.9.3552 debug, ansible-core 2.21.6). |
| xanmanning.terraform | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944512, 0.9.3552 debug, ansible-core 2.21.6). |
| ypsman.cleanup | ✅ Not planned - ansible-side failure; not a krikri gap (ubuntu, round29964695, 0.9.4021 debug, ansible-core 2.21.6). |
| zorlin.netbird | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944499, 0.9.3552 debug, ansible-core 2.21.6). |
| AttestationLegale.luarocks | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944974, 0.9.3556 debug, ansible-core 2.21.6). |
| CSCfi.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944985, 0.9.3556 debug, ansible-core 2.21.6). |
| GROG.poweroff | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944995, 0.9.3556 debug, ansible-core 2.21.6). |
| HanXHX.firewall | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29945000, 0.9.3556 debug, ansible-core 2.21.6). |
| HanXHX.phalcon | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944990, 0.9.3556 debug, ansible-core 2.21.6). |
| KAMI911.java_open_jdk11 | ✅ Clean (ubuntu, round29945017, 0.9.3556 debug, ansible-core 2.21.6). |
| MindPointGroup.stig_rhel6 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944961, 0.9.3556 debug, ansible-core 2.21.6). |
| Oefenweb.network_interfaces | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959517, 0.9.3949 debug, ansible-core 2.21.6). |
| P4T12ICK.ar_guacamole | ✅ Clean (ubuntu, round29945003, 0.9.3556 debug, ansible-core 2.21.6). |
| PeterMosmans.apache2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946928, 0.9.3577 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel9_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944925, 0.9.3556 debug, ansible-core 2.21.6). |
| RedHatOfficial_rhel9_cui | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29944982, 0.9.3556 debug, ansible-core 2.21.6). |
| ScorpionResponse.pip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944980, 0.9.3556 debug, ansible-core 2.21.6). |
| Turgon37.ssh_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944962, 0.9.3556 debug, ansible-core 2.21.6). |
| abh.timezone | ✅ Clean (ubuntu, round29944975, 0.9.3556 debug, ansible-core 2.21.6). |
| adfinis-sygroup.icinga2_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944935, 0.9.3556 debug, ansible-core 2.21.6). |
| adfinis-sygroup.icinga2_master | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944936, 0.9.3556 debug, ansible-core 2.21.6). |
| adfinis-sygroup.icinga2_web | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944932, 0.9.3556 debug, ansible-core 2.21.6). |
| adfinis.bareos_console | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944951, 0.9.3556 debug, ansible-core 2.21.6). |
| andrelohmann.mysql_grants | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29945010, 0.9.3556 debug, ansible-core 2.21.6). |
| andrewrothstein.jupyter-supervisord | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944979, 0.9.3556 debug, ansible-core 2.21.6). |
| apham0001.pure_ftpd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946929, 0.9.3577 debug, ansible-core 2.21.6). |
| arillso.wireguard | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961261, 0.9.3980 debug, ansible-core 2.21.6). |
| asg1612.dockerswarm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944927, 0.9.3556 debug, ansible-core 2.21.6). |
| ashokc.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944957, 0.9.3556 debug, ansible-core 2.21.6). |
| azavea.beaver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944967, 0.9.3556 debug, ansible-core 2.21.6). |
| azavea.curator | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944949, 0.9.3556 debug, ansible-core 2.21.6). |
| azavea.pgweb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29945006, 0.9.3556 debug, ansible-core 2.21.6). |
| azavea.relp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944956, 0.9.3556 debug, ansible-core 2.21.6). |
| bellackn.hass_control | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29945008, 0.9.3556 debug, ansible-core 2.21.6). |
| bennojoy.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944928, 0.9.3556 debug, ansible-core 2.21.6). |
| buluma.firewall | ✅ Clean (ubuntu, round29944991, 0.9.3556 debug, ansible-core 2.21.6). |
| buluma.passenger | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946649, 0.9.3567 debug, ansible-core 2.21.6). |
| bytepark.base | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29945020, 0.9.3556 debug, ansible-core 2.21.6). |
| bytepark.motd | ✅ Clean (rocky, round29945016, 0.9.3556 debug, ansible-core 2.21.6). |
| calvinbui.ansible_authorized_keys | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946651, 0.9.3567 debug, ansible-core 2.21.6). |
| calvinbui.ansible_docker_network | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944998, 0.9.3556 debug, ansible-core 2.21.6). |
| capitanh.zsh_ansible_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944981, 0.9.3556 debug, ansible-core 2.21.6). |
| charlesrocket.git | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944997, 0.9.3556 debug, ansible-core 2.21.6). |
| charliemaiors.ffmpeg | ✅ Clean (rocky, round29944946, 0.9.3556 debug, ansible-core 2.21.6). |
| cimon-io.imagemagick | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959111, 0.9.3945 debug, ansible-core 2.21.6). |
| consensys.nimbus | ✅ Clean (ubuntu, round29944987, 0.9.3556 debug, ansible-core 2.21.6). |
| criecm.ldap_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29945012, 0.9.3556 debug, ansible-core 2.21.6). |
| darexsu.zabbix_server | ✅ Clean (ubuntu, round29945009, 0.9.3556 debug, ansible-core 2.21.6). |
| dgibbs64.qemu_guest_agent | ✅ Clean (rocky, round29944984, 0.9.3556 debug, ansible-core 2.21.6). |
| dockpack.gitlab_runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944953, 0.9.3556 debug, ansible-core 2.21.6). |
| don_rumata.ansible_role_install_snap | ✅ Clean (rocky, round29944972, 0.9.3556 debug, ansible-core 2.21.6). |
| ebbba.coturn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29945015, 0.9.3556 debug, ansible-core 2.21.6). |
| elan.opencast_nginx | ✅ Clean (ubuntu, round29945007, 0.9.3556 debug, ansible-core 2.21.6). |
| engonzal.package | ✅ Clean (rocky, round29944944, 0.9.3556 debug, ansible-core 2.21.6). |
| fkautz.bridge-utils-install | ✅ Clean (ubuntu, round29945019, 0.9.3556 debug, ansible-core 2.21.6). |
| fkautz.openvswitch-install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29945004, 0.9.3556 debug, ansible-core 2.21.6). |
| galaxyproject.postgresql_objects | ✅ Clean (ubuntu, round29944923, 0.9.3556 debug, ansible-core 2.21.6). |
| gantsign.lazygit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944986, 0.9.3556 debug, ansible-core 2.21.6). |
| geerlingguy.sonar | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944931, 0.9.3556 debug, ansible-core 2.21.6). |
| gekmihesg_openwrt | ⚠ ansible's own python crashed gathering facts; nothing to compare (ubuntu, round29960995, 0.9.3975 debug, ansible-core 2.21.6). |
| iamenr0s.ansible_role_pkg_management | ✅ Clean (rocky, round29944966, 0.9.3556 debug, ansible-core 2.21.6). |
| ikke_t.podman_container_systemd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944926, 0.9.3556 debug, ansible-core 2.21.6). |
| indigo-dc.galaxycloud-indigorepo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944989, 0.9.3556 debug, ansible-core 2.21.6). |
| infOpen.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944960, 0.9.3556 debug, ansible-core 2.21.6). |
| jamdoog.teleport | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29945005, 0.9.3556 debug, ansible-core 2.21.6). |
| jaredhocutt.google_chrome | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944947, 0.9.3556 debug, ansible-core 2.21.6). |
| jnv.mosh | ✅ Clean (rocky, round29944964, 0.9.3556 debug, ansible-core 2.21.6). |
| juju4.semaphoreui | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961156, 0.9.3980 debug, ansible-core 2.21.6). |
| kevincoakley.neo4j | ✅ Clean (rocky, round29945018, 0.9.3556 debug, ansible-core 2.21.6). |
| lborguetti.system-update | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944954, 0.9.3556 debug, ansible-core 2.21.6). |
| lesfurets.python3 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29945001, 0.9.3556 debug, ansible-core 2.21.6). |
| levonet.docker_influxdb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944968, 0.9.3556 debug, ansible-core 2.21.6). |
| lifeofguenter.dotnetcore-sdk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944988, 0.9.3556 debug, ansible-core 2.21.6). |
| mashimom.oh-my-zsh | ✅ Clean (ubuntu, round29944933, 0.9.3556 debug, ansible-core 2.21.6). |
| mrlesmithjr.base | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29945014, 0.9.3556 debug, ansible-core 2.21.6). |
| mullholland.repository_powertools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944950, 0.9.3556 debug, ansible-core 2.21.6). |
| noobient.thirdparty | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944948, 0.9.3556 debug, ansible-core 2.21.6). |
| ovirt.infra | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944921, 0.9.3556 debug, ansible-core 2.21.6). |
| pallxk.code_server | ✅ Clean (ubuntu, round29945013, 0.9.3556 debug, ansible-core 2.21.6). |
| professormanhattan.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944983, 0.9.3556 debug, ansible-core 2.21.6). |
| provizanta.bind | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959112, 0.9.3945 debug, ansible-core 2.21.6). |
| provizanta.microk8s | ✅ Clean (ubuntu, round29944963, 0.9.3556 debug, ansible-core 2.21.6). |
| robertdebock.bareos_repository | ✅ Clean (rocky, round29944924, 0.9.3556 debug, ansible-core 2.21.6). |
| robertdebock.dns | ✅ Clean (ubuntu, round29946654, 0.9.3567 debug, ansible-core 2.21.6). |
| sansible.newrelic_integration_kafka | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944952, 0.9.3556 debug, ansible-core 2.21.6). |
| sansible.openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944937, 0.9.3556 debug, ansible-core 2.21.6). |
| sebdanielsson.xcaddy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944976, 0.9.3556 debug, ansible-core 2.21.6). |
| simoncaron.cpu_scaling_governor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944969, 0.9.3556 debug, ansible-core 2.21.6). |
| softasap.sa-vpn-softether | ✅ Clean (ubuntu, round29946652, 0.9.3567 debug, ansible-core 2.21.6). |
| spk83.python3 | ✅ Clean (ubuntu, round29944993, 0.9.3556 debug, ansible-core 2.21.6). |
| stuart.dockercheck | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944959, 0.9.3556 debug, ansible-core 2.21.6). |
| systemli.etherpad | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944973, 0.9.3556 debug, ansible-core 2.21.6). |
| systemli.onion | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944978, 0.9.3556 debug, ansible-core 2.21.6). |
| tehtbl.ssh_server | ✅ Clean (rocky, round29944992, 0.9.3556 debug, ansible-core 2.21.6). |
| thorian93.nfs_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944977, 0.9.3556 debug, ansible-core 2.21.6). |
| thorian93.wordpress | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944970, 0.9.3556 debug, ansible-core 2.21.6). |
| tjtoml.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29945011, 0.9.3556 debug, ansible-core 2.21.6). |
| tmiller02.geckodriver | ✅ Clean (rocky, round29944994, 0.9.3556 debug, ansible-core 2.21.6). |
| totaldebug.deluge | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944958, 0.9.3556 debug, ansible-core 2.21.6). |
| trombik.git | ✅ Clean (rocky, round29944996, 0.9.3556 debug, ansible-core 2.21.6). |
| vrischmann.prometheus_node_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29944955, 0.9.3556 debug, ansible-core 2.21.6). |
| yourlabs.compose | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29944934, 0.9.3556 debug, ansible-core 2.21.6). |
| Bessonov.docker-compose | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946655, 0.9.3567 debug, ansible-core 2.21.6). |
| Dalee.install-docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946672, 0.9.3567 debug, ansible-core 2.21.6). |
| Dalee.install-php56 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946662, 0.9.3567 debug, ansible-core 2.21.6). |
| Dalee_install-postgresql | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29946712, 0.9.3567 debug, ansible-core 2.21.6). |
| Geodan.pywinrm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946714, 0.9.3567 debug, ansible-core 2.21.6). |
| RedHatOfficial_rhel8_anssi_bp28_enhanced | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29957494, 0.9.3919 debug, ansible-core 2.21.6). |
| Rheinwerk.haproxy17 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946696, 0.9.3567 debug, ansible-core 2.21.6). |
| SimpliField.mongo-replica-set | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946716, 0.9.3567 debug, ansible-core 2.21.6). |
| Stouts.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946697, 0.9.3567 debug, ansible-core 2.21.6). |
| William-Yeh.consul_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946666, 0.9.3567 debug, ansible-core 2.21.6). |
| adleviton.trellis_wordfence | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946694, 0.9.3567 debug, ansible-core 2.21.6). |
| adrianjuhl.rbenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946711, 0.9.3567 debug, ansible-core 2.21.6). |
| ajeleznov.manage-known-hosts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946708, 0.9.3567 debug, ansible-core 2.21.6). |
| alexinthesky.secure-docker-daemon | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946721, 0.9.3567 debug, ansible-core 2.21.6). |
| amtega.rpmfusion | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946935, 0.9.3577 debug, ansible-core 2.21.6). |
| andrelohmann.mailhog | ✅ Clean (ubuntu, round29946676, 0.9.3567 debug, ansible-core 2.21.6). |
| andrewrothstein.corkscrew | ✅ Clean (ubuntu, round29946728, 0.9.3567 debug, ansible-core 2.21.6). |
| andrewrothstein.vault-ssh-helper | ✅ Clean (ubuntu, round29946688, 0.9.3567 debug, ansible-core 2.21.6). |
| ansible-city.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946692, 0.9.3567 debug, ansible-core 2.21.6). |
| ansibleguy.sw_ansible_webui | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946725, 0.9.3567 debug, ansible-core 2.21.6). |
| aussielunix.locale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946683, 0.9.3567 debug, ansible-core 2.21.6). |
| babineaum.sonar | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946745, 0.9.3567 debug, ansible-core 2.21.6). |
| bassinator.localisation | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946677, 0.9.3567 debug, ansible-core 2.21.6). |
| billyrayvalentine.squid | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946931, 0.9.3577 debug, ansible-core 2.21.6). |
| bytepark.dehydrated | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946687, 0.9.3567 debug, ansible-core 2.21.6). |
| bytepark.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946718, 0.9.3567 debug, ansible-core 2.21.6). |
| ccremer.zfs-auto-snapshot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946732, 0.9.3567 debug, ansible-core 2.21.6). |
| chadek.vault_promote | ✅ Clean (ubuntu, round29946698, 0.9.3567 debug, ansible-core 2.21.6). |
| ctorgalson.linuxbrew | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946707, 0.9.3567 debug, ansible-core 2.21.6). |
| danielino.debug | ✅ Clean (rocky, round29946685, 0.9.3567 debug, ansible-core 2.21.6). |
| darexsu.elasticsearch | ✅ Clean (ubuntu, round29946722, 0.9.3567 debug, ansible-core 2.21.6). |
| davidkarban.bootstrap | ✅ Clean (ubuntu, round29946658, 0.9.3567 debug, ansible-core 2.21.6). |
| davidkarban.openssh | ✅ Clean (ubuntu, round29946686, 0.9.3567 debug, ansible-core 2.21.6). |
| delphix.target-host | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946736, 0.9.3567 debug, ansible-core 2.21.6). |
| devsoul.phing | ✅ Clean (rocky, round29946733, 0.9.3567 debug, ansible-core 2.21.6). |
| devsoul.phpunit | ✅ Clean (rocky, round29946693, 0.9.3567 debug, ansible-core 2.21.6). |
| dj-wasabi.zabbix-javagateway | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946682, 0.9.3567 debug, ansible-core 2.21.6). |
| dodas.helm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946724, 0.9.3567 debug, ansible-core 2.21.6). |
| eddster2309.garage | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946668, 0.9.3567 debug, ansible-core 2.21.6). |
| fkautz.golang-install | ✅ Clean (rocky, round29946665, 0.9.3567 debug, ansible-core 2.21.6). |
| fkautz.kubernetes-install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946671, 0.9.3567 debug, ansible-core 2.21.6). |
| fourforbusiness.oh-my-zsh | ✅ Clean (rocky, round29946661, 0.9.3567 debug, ansible-core 2.21.6). |
| freehck.script_mysql_backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946720, 0.9.3567 debug, ansible-core 2.21.6). |
| gabops.zabbix_repo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946741, 0.9.3567 debug, ansible-core 2.21.6). |
| gantsign.maven-color | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946702, 0.9.3567 debug, ansible-core 2.21.6). |
| geometrylabs.cloud_helper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946735, 0.9.3567 debug, ansible-core 2.21.6). |
| geometrylabs.polkadot_base | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946726, 0.9.3567 debug, ansible-core 2.21.6). |
| gliech.incus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946715, 0.9.3567 debug, ansible-core 2.21.6). |
| heytrav.influxdb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946667, 0.9.3567 debug, ansible-core 2.21.6). |
| idealista.nodejs-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946729, 0.9.3567 debug, ansible-core 2.21.6). |
| idealista.prometheus_server-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946684, 0.9.3567 debug, ansible-core 2.21.6). |
| idealista.redis-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946730, 0.9.3567 debug, ansible-core 2.21.6). |
| indigo-dc.clues | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946673, 0.9.3567 debug, ansible-core 2.21.6). |
| jahrik.nvim | ✅ Clean (ubuntu, round29946734, 0.9.3567 debug, ansible-core 2.21.6). |
| jeqo.oracle-database | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946656, 0.9.3567 debug, ansible-core 2.21.6). |
| jmutai.hetzner_storage_box_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946659, 0.9.3567 debug, ansible-core 2.21.6). |
| jonathanio.users | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946681, 0.9.3567 debug, ansible-core 2.21.6). |
| kevincoakley.postgres | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946675, 0.9.3567 debug, ansible-core 2.21.6). |
| kso512.checkmk_server | ✅ Clean (ubuntu, round29946710, 0.9.3567 debug, ansible-core 2.21.6). |
| lean_delivery.zabbix_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946690, 0.9.3567 debug, ansible-core 2.21.6). |
| levonet.docker_telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946713, 0.9.3567 debug, ansible-core 2.21.6). |
| luisarizmendi.ocp_libvirt_ipi_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946719, 0.9.3567 debug, ansible-core 2.21.6). |
| markosamuli.aws_tools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946705, 0.9.3567 debug, ansible-core 2.21.6). |
| marvel-nccr.python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946670, 0.9.3567 debug, ansible-core 2.21.6). |
| ome.omero_ms_image_region | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946669, 0.9.3567 debug, ansible-core 2.21.6). |
| pgvillage.avchecker | ✅ Clean (rocky, round29946731, 0.9.3567 debug, ansible-core 2.21.6). |
| pgvillage.etcd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946660, 0.9.3567 debug, ansible-core 2.21.6). |
| ricardogama.golang-extended | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946706, 0.9.3567 debug, ansible-core 2.21.6). |
| robertdebock.luks | ✅ Clean (ubuntu, round29946738, 0.9.3567 debug, ansible-core 2.21.6). |
| robertdebock.sysstat | ✅ Clean (rocky, round29946679, 0.9.3567 debug, ansible-core 2.21.6). |
| saucelabs-ansible.awscli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946689, 0.9.3567 debug, ansible-core 2.21.6). |
| sean797.foreman_installer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946699, 0.9.3567 debug, ansible-core 2.21.6). |
| sebamontini.metricbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946740, 0.9.3567 debug, ansible-core 2.21.6). |
| sfromm.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946930, 0.9.3577 debug, ansible-core 2.21.6). |
| shrikeh-ansible-roles.jumpcloud | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946727, 0.9.3567 debug, ansible-core 2.21.6). |
| softasap.sa_prometheus_exporters | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946703, 0.9.3567 debug, ansible-core 2.21.6). |
| spk83.docker-provision-thinpool | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946691, 0.9.3567 debug, ansible-core 2.21.6). |
| spk83.swap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946739, 0.9.3567 debug, ansible-core 2.21.6). |
| syntro_gmbh.silverstripe | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946737, 0.9.3567 debug, ansible-core 2.21.6). |
| systemli.apache24 | ✅ Clean (ubuntu, round29947081, 0.9.3582 debug, ansible-core 2.21.6). |
| tcharl.kubernetes | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946933, 0.9.3577 debug, ansible-core 2.21.6). |
| tjtoml.letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946664, 0.9.3567 debug, ansible-core 2.21.6). |
| tjtoml.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946680, 0.9.3567 debug, ansible-core 2.21.6). |
| trombik.java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946709, 0.9.3567 debug, ansible-core 2.21.6). |
| ussrlongbow.redis_container | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946723, 0.9.3567 debug, ansible-core 2.21.6). |
| vrischmann.restic | ✅ Clean (rocky, round29946663, 0.9.3567 debug, ansible-core 2.21.6). |
| wayofdev.dock | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946932, 0.9.3577 debug, ansible-core 2.21.6). |
| weareinteractive.ssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946701, 0.9.3567 debug, ansible-core 2.21.6). |
| webarchitect609.sublime_text | ✅ Clean (ubuntu, round29946744, 0.9.3567 debug, ansible-core 2.21.6). |
| wtanaka.slack | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946743, 0.9.3567 debug, ansible-core 2.21.6). |
| wunzeco.ssh-config | ✅ Clean (ubuntu, round29946742, 0.9.3567 debug, ansible-core 2.21.6). |
| Anthony25.tlp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946990, 0.9.3577 debug, ansible-core 2.21.6). |
| CSCfi.389-ds | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947082, 0.9.3582 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-logging | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947064, 0.9.3582 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-ntp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947065, 0.9.3582 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-snmp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947066, 0.9.3582 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-system | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947063, 0.9.3582 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-users | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947067, 0.9.3582 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-vlt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947068, 0.9.3582 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-xstp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947070, 0.9.3582 debug, ansible-core 2.21.6). |
| ElaoInfra.acl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946964, 0.9.3577 debug, ansible-core 2.21.6). |
| Oefenweb.docker_machine | ✅ Clean (ubuntu, round29946997, 0.9.3577 debug, ansible-core 2.21.6). |
| Rheinwerk.oracle_jdk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946994, 0.9.3577 debug, ansible-core 2.21.6). |
| SimpliField.mongo-backup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946958, 0.9.3577 debug, ansible-core 2.21.6). |
| Stouts.iptables | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946955, 0.9.3577 debug, ansible-core 2.21.6). |
| aadl.softwareupdate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946996, 0.9.3577 debug, ansible-core 2.21.6). |
| adfinis.bareos_repository | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947069, 0.9.3582 debug, ansible-core 2.21.6). |
| agoloncser.git_repos | ✅ Clean (rocky, round29946992, 0.9.3577 debug, ansible-core 2.21.6). |
| agoloncser.shell_fish | ✅ Clean (rocky, round29946938, 0.9.3577 debug, ansible-core 2.21.6). |
| ajeleznov.oracle-jdk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946957, 0.9.3577 debug, ansible-core 2.21.6). |
| amtega.tftpd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946917, 0.9.3577 debug, ansible-core 2.21.6). |
| andrewrothstein.glab | ✅ Clean (ubuntu, round29946947, 0.9.3577 debug, ansible-core 2.21.6). |
| andrewrothstein.swig | ✅ Clean (ubuntu, round29946943, 0.9.3577 debug, ansible-core 2.21.6). |
| artis3n.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946982, 0.9.3577 debug, ansible-core 2.21.6). |
| bodsch.loki | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946922, 0.9.3577 debug, ansible-core 2.21.6). |
| bodsch.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946919, 0.9.3577 debug, ansible-core 2.21.6). |
| brentwg.azure-cli | ✅ Clean (rocky, round29946986, 0.9.3577 debug, ansible-core 2.21.6). |
| buluma.irslackd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946988, 0.9.3577 debug, ansible-core 2.21.6). |
| camilin87.elastalert | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946924, 0.9.3577 debug, ansible-core 2.21.6). |
| cholletk.ansible_role_shelly | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946920, 0.9.3577 debug, ansible-core 2.21.6). |
| chusiang.switch-apt-mirror | ✅ Clean (ubuntu, round29946973, 0.9.3577 debug, ansible-core 2.21.6). |
| cmprescott.autofs | ✅ Clean (rocky, round29946912, 0.9.3577 debug, ansible-core 2.21.6). |
| cowops.debian-beanstalkd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946970, 0.9.3577 debug, ansible-core 2.21.6). |
| csmart.virt_infra | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946956, 0.9.3577 debug, ansible-core 2.21.6). |
| darexsu.zabbix_gui | ✅ Clean (rocky, round29946972, 0.9.3577 debug, ansible-core 2.21.6). |
| deiga.sbt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946954, 0.9.3577 debug, ansible-core 2.21.6). |
| derekpurdy.configure_prometheus_unraid | ✅ Clean (ubuntu, round29946961, 0.9.3577 debug, ansible-core 2.21.6). |
| diodonfrost.opentofu | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946967, 0.9.3577 debug, ansible-core 2.21.6). |
| dj-wasabi.zabbix-proxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946900, 0.9.3577 debug, ansible-core 2.21.6). |
| f500.project_deploy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946925, 0.9.3577 debug, ansible-core 2.21.6). |
| fvarovillodres.lamp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946966, 0.9.3577 debug, ansible-core 2.21.6). |
| gcoop-libre.ca-certificates | ✅ Clean (ubuntu, round29946969, 0.9.3577 debug, ansible-core 2.21.6). |
| geometrylabs.polkadot_library | ✅ Clean (ubuntu, round29946953, 0.9.3577 debug, ansible-core 2.21.6). |
| itnok.install_ros2_ubuntu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946940, 0.9.3577 debug, ansible-core 2.21.6). |
| j91321.sysmon | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946983, 0.9.3577 debug, ansible-core 2.21.6). |
| juju4_harden_apache | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29946981, 0.9.3577 debug, ansible-core 2.21.6). |
| juju4_misp | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29961307, 0.9.3984 debug, ansible-core 2.21.6). |
| justereseau.awx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946979, 0.9.3577 debug, ansible-core 2.21.6). |
| lcd1232.prometheus_postgres | ✅ Clean (rocky, round29946978, 0.9.3577 debug, ansible-core 2.21.6). |
| lean_delivery.jmeter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946906, 0.9.3577 debug, ansible-core 2.21.6). |
| lifeofguenter.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946991, 0.9.3577 debug, ansible-core 2.21.6). |
| lukasic.wgui | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946944, 0.9.3577 debug, ansible-core 2.21.6). |
| marvel-nccr.raspa | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946977, 0.9.3577 debug, ansible-core 2.21.6). |
| marvel-nccr.zeopp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946974, 0.9.3577 debug, ansible-core 2.21.6). |
| mawalu.wireguard_private_networking | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946910, 0.9.3577 debug, ansible-core 2.21.6). |
| mbocquet.postgrey | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946950, 0.9.3577 debug, ansible-core 2.21.6). |
| mrlesmithjr.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946962, 0.9.3577 debug, ansible-core 2.21.6). |
| nephelaiio.devtools | ✅ Clean (ubuntu, round29946911, 0.9.3577 debug, ansible-core 2.21.6). |
| officel.timezone | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946975, 0.9.3577 debug, ansible-core 2.21.6). |
| openwisp.openwisp2-imagegenerator | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946968, 0.9.3577 debug, ansible-core 2.21.6). |
| ovirt.vm-infra | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946908, 0.9.3577 debug, ansible-core 2.21.6). |
| pandemonium1986.pip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946936, 0.9.3577 debug, ansible-core 2.21.6). |
| paulRbr.docker-gc | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946963, 0.9.3577 debug, ansible-core 2.21.6). |
| pgvillage.firewall | ✅ Clean (rocky, round29946946, 0.9.3577 debug, ansible-core 2.21.6). |
| pgvillage.haproxy | ✅ Clean (ubuntu, round29960153, 0.9.3954 debug, ansible-core 2.21.6). |
| pgvillage.keepalived | ✅ Clean (rocky, round29947084, 0.9.3582 debug, ansible-core 2.21.6). |
| pgvillage.nagios | ✅ Clean (ubuntu, round29946949, 0.9.3577 debug, ansible-core 2.21.6). |
| pgvillage.pgfga | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946948, 0.9.3577 debug, ansible-core 2.21.6). |
| pgvillage.pgquartz | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946959, 0.9.3577 debug, ansible-core 2.21.6). |
| pgvillage.pgroute66 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946952, 0.9.3577 debug, ansible-core 2.21.6). |
| pgvillage.walg | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946960, 0.9.3577 debug, ansible-core 2.21.6). |
| robdyke.maven | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946951, 0.9.3577 debug, ansible-core 2.21.6). |
| robertdebock.tailscale | ✅ Clean (ubuntu, round29946909, 0.9.3577 debug, ansible-core 2.21.6). |
| salessandri.youtrack | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946987, 0.9.3577 debug, ansible-core 2.21.6). |
| sansible.newrelic_plugin_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946980, 0.9.3577 debug, ansible-core 2.21.6). |
| smlloyd.repo_epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946913, 0.9.3577 debug, ansible-core 2.21.6). |
| spk83.gitlab-runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946995, 0.9.3577 debug, ansible-core 2.21.6). |
| stackhpc.beegfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946984, 0.9.3577 debug, ansible-core 2.21.6). |
| stackhpc.os-container-clusters | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946939, 0.9.3577 debug, ansible-core 2.21.6). |
| systemli.schleuder | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946989, 0.9.3577 debug, ansible-core 2.21.6). |
| systemli.userli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946985, 0.9.3577 debug, ansible-core 2.21.6). |
| thulium_drake_acme_ssl | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29946923, 0.9.3577 debug, ansible-core 2.21.6). |
| tigattack.frigate_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946914, 0.9.3577 debug, ansible-core 2.21.6). |
| trombik.cfssl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946998, 0.9.3577 debug, ansible-core 2.21.6). |
| trombik.redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29946976, 0.9.3577 debug, ansible-core 2.21.6). |
| ussrlongbow.cforiginpull | ✅ Clean (ubuntu, round29946993, 0.9.3577 debug, ansible-core 2.21.6). |
| wtanaka.unzip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29946945, 0.9.3577 debug, ansible-core 2.21.6). |
| ypsman.update | ✅ Clean (ubuntu, round29946971, 0.9.3577 debug, ansible-core 2.21.6). |
| AlbanAndrieu_eclipse | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29947105, 0.9.3582 debug, ansible-core 2.21.6). |
| HarryHarcourt.Ansible-RHEL7-CIS-Benchmarks | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947112, 0.9.3582 debug, ansible-core 2.21.6). |
| SimpliField.hostname | ✅ Clean (rocky, round29947122, 0.9.3582 debug, ansible-core 2.21.6). |
| SimpliField.postgres | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947143, 0.9.3582 debug, ansible-core 2.21.6). |
| aalaesar.manage-bind | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947320, 0.9.3588 debug, ansible-core 2.21.6). |
| aarna-stream.git | ✅ Clean (rocky, round29947120, 0.9.3582 debug, ansible-core 2.21.6). |
| aarna-stream.kpt | ✅ Clean (ubuntu, round29947119, 0.9.3582 debug, ansible-core 2.21.6). |
| aarna-stream.unarchive-deps | ✅ Clean (rocky, round29947114, 0.9.3582 debug, ansible-core 2.21.6). |
| abaez.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947123, 0.9.3582 debug, ansible-core 2.21.6). |
| aminvakil.create_user | ✅ Clean (rocky, round29947116, 0.9.3582 debug, ansible-core 2.21.6). |
| andock.build | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947086, 0.9.3582 debug, ansible-core 2.21.6). |
| andock.environment | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947094, 0.9.3582 debug, ansible-core 2.21.6). |
| andrewrothstein.systemd_service | ✅ Clean (rocky, round29947136, 0.9.3582 debug, ansible-core 2.21.6). |
| armov.redis_custom | ✅ Clean (ubuntu, round29947157, 0.9.3582 debug, ansible-core 2.21.6). |
| atosatto.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947134, 0.9.3582 debug, ansible-core 2.21.6). |
| bbatsche.MongoDB-Install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947078, 0.9.3582 debug, ansible-core 2.21.6). |
| bdellegrazie.node_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947144, 0.9.3582 debug, ansible-core 2.21.6). |
| buluma.ara | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947102, 0.9.3582 debug, ansible-core 2.21.6). |
| buluma.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947072, 0.9.3582 debug, ansible-core 2.21.6). |
| bviktor.rpm_policy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947096, 0.9.3582 debug, ansible-core 2.21.6). |
| cchurch.admin-users | ✅ Clean (ubuntu, round29947312, 0.9.3588 debug, ansible-core 2.21.6). |
| chrisvanmeer.certmonitor_vault | ✅ Clean (ubuntu, round29947077, 0.9.3582 debug, ansible-core 2.21.6). |
| cloudalchemy_bind_exporter | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29947170, 0.9.3582 debug, ansible-core 2.21.6). |
| constrict0r.unify | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947074, 0.9.3582 debug, ansible-core 2.21.6). |
| dalibo.repo_dalibo_labs | ✅ Clean (ubuntu, round29947121, 0.9.3582 debug, ansible-core 2.21.6). |
| darexsu.openvpn | ✅ Clean (rocky, round29947108, 0.9.3582 debug, ansible-core 2.21.6). |
| dgibbs64.generate_ssh_keys | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947111, 0.9.3582 debug, ansible-core 2.21.6). |
| dgnest.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947117, 0.9.3582 debug, ansible-core 2.21.6). |
| dgnest.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947101, 0.9.3582 debug, ansible-core 2.21.6). |
| dictcp.php-elasticache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947158, 0.9.3582 debug, ansible-core 2.21.6). |
| dotstrap.fish | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947137, 0.9.3582 debug, ansible-core 2.21.6). |
| edmondscommerce.copr-repository | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947097, 0.9.3582 debug, ansible-core 2.21.6). |
| elan.monitoring_mysqld_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947104, 0.9.3582 debug, ansible-core 2.21.6). |
| entercloudsuite.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947138, 0.9.3582 debug, ansible-core 2.21.6). |
| f500.locale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947140, 0.9.3582 debug, ansible-core 2.21.6). |
| fradee.magentotools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947098, 0.9.3582 debug, ansible-core 2.21.6). |
| galaxyproject.galaxy_toolshed | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947129, 0.9.3582 debug, ansible-core 2.21.6). |
| getstackhead.stackhead_webserver_nginx | ✅ Clean (rocky, round29947146, 0.9.3582 debug, ansible-core 2.21.6). |
| hurricanehrndz.pyenv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947153, 0.9.3582 debug, ansible-core 2.21.6). |
| hybridadmin.exabgp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947076, 0.9.3582 debug, ansible-core 2.21.6). |
| idealista.prometheus_solr_exporter_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947160, 0.9.3582 debug, ansible-core 2.21.6). |
| initlabopen.generic_directories | ✅ Clean (ubuntu, round29947127, 0.9.3582 debug, ansible-core 2.21.6). |
| jebovic.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947161, 0.9.3582 debug, ansible-core 2.21.6). |
| jgeusebroek.epel | ✅ Clean (rocky, round29947154, 0.9.3582 debug, ansible-core 2.21.6). |
| jtprogru.gohugo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947106, 0.9.3582 debug, ansible-core 2.21.6). |
| juju4.zeek | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947321, 0.9.3588 debug, ansible-core 2.21.6). |
| justereseau.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947126, 0.9.3582 debug, ansible-core 2.21.6). |
| kbrebanov.resolv_conf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947148, 0.9.3582 debug, ansible-core 2.21.6). |
| kibatic.docker-systemd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947118, 0.9.3582 debug, ansible-core 2.21.6). |
| libyanspider.firewall_ansible_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947150, 0.9.3582 debug, ansible-core 2.21.6). |
| likg.apt-repo-sury-org | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947103, 0.9.3582 debug, ansible-core 2.21.6). |
| lirlia.ruby | ✅ Clean (ubuntu, round29947113, 0.9.3582 debug, ansible-core 2.21.6). |
| lotusnoir.apps_rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947085, 0.9.3582 debug, ansible-core 2.21.6). |
| lucascbeyeler.zimbra | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947089, 0.9.3582 debug, ansible-core 2.21.6). |
| lukapetrovic-git.cilium | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947152, 0.9.3582 debug, ansible-core 2.21.6). |
| manala.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947090, 0.9.3582 debug, ansible-core 2.21.6). |
| maxrainer.centos_app_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947149, 0.9.3582 debug, ansible-core 2.21.6). |
| maxrainer.routing_bgp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947155, 0.9.3582 debug, ansible-core 2.21.6). |
| michaelsjp.ansible_role_bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947147, 0.9.3582 debug, ansible-core 2.21.6). |
| mimacom.bamboo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947141, 0.9.3582 debug, ansible-core 2.21.6). |
| mrlesmithjr.avahi | ✅ Clean (ubuntu, round29947087, 0.9.3582 debug, ansible-core 2.21.6). |
| mrlesmithjr.bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947135, 0.9.3582 debug, ansible-core 2.21.6). |
| ngine_io.vernemq | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947319, 0.9.3588 debug, ansible-core 2.21.6). |
| oasis_roles.cockpit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947100, 0.9.3582 debug, ansible-core 2.21.6). |
| openmicroscopy.anonymous-ftp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947110, 0.9.3582 debug, ansible-core 2.21.6). |
| opsta.ntp | ✅ Clean (ubuntu, round29947131, 0.9.3582 debug, ansible-core 2.21.6). |
| pgvillage.chainsmith | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947109, 0.9.3582 debug, ansible-core 2.21.6). |
| pressbooks.princexml | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947099, 0.9.3582 debug, ansible-core 2.21.6). |
| riponbanik.ansible_role_aws_ssm_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947107, 0.9.3582 debug, ansible-core 2.21.6). |
| samyroad.ohmyzsh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947088, 0.9.3582 debug, ansible-core 2.21.6). |
| servergrove.symfony2 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947095, 0.9.3582 debug, ansible-core 2.21.6). |
| snoopotic.ansible_role_ssh_keys | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947139, 0.9.3582 debug, ansible-core 2.21.6). |
| steamulo.basic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947092, 0.9.3582 debug, ansible-core 2.21.6). |
| supertarto.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947156, 0.9.3582 debug, ansible-core 2.21.6). |
| suzuki-shunsuke.pyenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947128, 0.9.3582 debug, ansible-core 2.21.6). |
| ten7.flightdeck_cluster | ✅ Clean (ubuntu, round29947159, 0.9.3582 debug, ansible-core 2.21.6). |
| thorian93.unattended_upgrade | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947115, 0.9.3582 debug, ansible-core 2.21.6). |
| thulium_drake.wireguard | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947142, 0.9.3582 debug, ansible-core 2.21.6). |
| tripleawwy.traefik_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947145, 0.9.3582 debug, ansible-core 2.21.6). |
| trombik.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947130, 0.9.3582 debug, ansible-core 2.21.6). |
| tschifftner.autoupdate | ✅ Clean (ubuntu, round29947151, 0.9.3582 debug, ansible-core 2.21.6). |
| veselahouba.heplify | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947093, 0.9.3582 debug, ansible-core 2.21.6). |
| volker-raschek.rspamd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947133, 0.9.3582 debug, ansible-core 2.21.6). |
| webarchitect609_k8slens | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29947171, 0.9.3582 debug, ansible-core 2.21.6). |
| wunzeco.docker-registry-v2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947162, 0.9.3582 debug, ansible-core 2.21.6). |
| wunzeco.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947091, 0.9.3582 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-lag | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947314, 0.9.3588 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-lldp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947315, 0.9.3588 debug, ansible-core 2.21.6). |
| MoHD20.Radarr | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947396, 0.9.3588 debug, ansible-core 2.21.6). |
| Oefenweb.composer | ✅ Clean (rocky, round29947359, 0.9.3588 debug, ansible-core 2.21.6). |
| Oefenweb.percona_server_tools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947381, 0.9.3588 debug, ansible-core 2.21.6). |
| Rheinwerk.update_tomcat_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947386, 0.9.3588 debug, ansible-core 2.21.6). |
| SimpliField.file-retention | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947395, 0.9.3588 debug, ansible-core 2.21.6). |
| SimpliField.network-hosts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947328, 0.9.3588 debug, ansible-core 2.21.6). |
| SimpliField.ssl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947405, 0.9.3588 debug, ansible-core 2.21.6). |
| Xenion1987.user_management | ✅ Clean (ubuntu, round29947340, 0.9.3588 debug, ansible-core 2.21.6). |
| ZeroDowntime.epel_repo | ✅ Clean (rocky, round29947345, 0.9.3588 debug, ansible-core 2.21.6). |
| adrianjuhl.thycotic_cli | ✅ Clean (rocky, round29947387, 0.9.3588 debug, ansible-core 2.21.6). |
| aeimer.install_bat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947380, 0.9.3588 debug, ansible-core 2.21.6). |
| alvistack.teamviewer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948714, 0.9.3600 debug, ansible-core 2.21.6). |
| andreaswolf.letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947402, 0.9.3588 debug, ansible-core 2.21.6). |
| andrewrothstein.azurecli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947406, 0.9.3588 debug, ansible-core 2.21.6). |
| andrewrothstein.gosec | ✅ Clean (rocky, round29947349, 0.9.3588 debug, ansible-core 2.21.6). |
| andrewrothstein.ipfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947339, 0.9.3588 debug, ansible-core 2.21.6). |
| andrewrothstein.prometheus-installer | ✅ Clean (ubuntu, round29947360, 0.9.3588 debug, ansible-core 2.21.6). |
| avnes.conky | ✅ Clean (rocky, round29947369, 0.9.3588 debug, ansible-core 2.21.6). |
| avnes.plank | ✅ Clean (ubuntu, round29964576, 0.9.4018 debug, ansible-core 2.21.6). |
| avnes.tint2 | ✅ Clean (rocky, round29947373, 0.9.3588 debug, ansible-core 2.21.6). |
| bodsch.automysqlbackup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947348, 0.9.3588 debug, ansible-core 2.21.6). |
| bodsch.registry | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947392, 0.9.3588 debug, ansible-core 2.21.6). |
| bwinfosec.ssh_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947374, 0.9.3588 debug, ansible-core 2.21.6). |
| colstrom.fast | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947338, 0.9.3588 debug, ansible-core 2.21.6). |
| darexsu.kibana | ✅ Clean (rocky, round29947377, 0.9.3588 debug, ansible-core 2.21.6). |
| darexsu.logstash | ✅ Clean (ubuntu, round29947382, 0.9.3588 debug, ansible-core 2.21.6). |
| darkraiden.ansible-codedeploy-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947337, 0.9.3588 debug, ansible-core 2.21.6). |
| davidalger.n98_magerun | ✅ Clean (rocky, round29947333, 0.9.3588 debug, ansible-core 2.21.6). |
| davidkarban.common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947357, 0.9.3588 debug, ansible-core 2.21.6). |
| dustinrue.mysql | ❌ Divergent - issue #2977 (ubuntu, round29957837, 0.9.3921 debug, ansible-core 2.21.6). |
| dwagelaar.auditd | ✅ Clean (rocky, round29947399, 0.9.3588 debug, ansible-core 2.21.6). |
| dwcramer.ansible | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947383, 0.9.3588 debug, ansible-core 2.21.6). |
| ecgalaxy.microsoft_edge | ✅ Clean (ubuntu, round29947364, 0.9.3588 debug, ansible-core 2.21.6). |
| emilienm.routed_lb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947329, 0.9.3588 debug, ansible-core 2.21.6). |
| evrardjp.tinc | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947394, 0.9.3588 debug, ansible-core 2.21.6). |
| f500.bashrc | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947351, 0.9.3588 debug, ansible-core 2.21.6). |
| f500.debian | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947376, 0.9.3588 debug, ansible-core 2.21.6). |
| f500.repo_dotdeb | ✅ Clean (ubuntu, round29947366, 0.9.3588 debug, ansible-core 2.21.6). |
| fabiocruzcoelho.envoyproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947362, 0.9.3588 debug, ansible-core 2.21.6). |
| finalgene.linux_patchday | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947341, 0.9.3588 debug, ansible-core 2.21.6). |
| frack113.ludus_ghosts_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955549, 0.9.3884 debug, ansible-core 2.21.6). |
| fronczek.role_motd | ✅ Clean (rocky, round29947397, 0.9.3588 debug, ansible-core 2.21.6). |
| fronczek.role_snmp | ✅ Clean (ubuntu, round29947346, 0.9.3588 debug, ansible-core 2.21.6). |
| gantsign.gitkraken | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947350, 0.9.3588 debug, ansible-core 2.21.6). |
| gforcada.compile-python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947408, 0.9.3588 debug, ansible-core 2.21.6). |
| gmazoyer.netbox | ⚠ only a community module krikri does not track differs (ubuntu, round29947388, 0.9.3588 debug, ansible-core 2.21.6). |
| hspaans.fd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948721, 0.9.3600 debug, ansible-core 2.21.6). |
| hspaans.nagios | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947367, 0.9.3588 debug, ansible-core 2.21.6). |
| iambryancs.ppa-ondrej | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947344, 0.9.3588 debug, ansible-core 2.21.6). |
| iamenr0s.ansible_role_kernel_configuration | ✅ Clean (ubuntu, round29947356, 0.9.3588 debug, ansible-core 2.21.6). |
| idealista.nginx_role | ✅ Clean (ubuntu, round29958171, 0.9.3931 debug, ansible-core 2.21.6). |
| idealista_solrcloud-role | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29947316, 0.9.3588 debug, ansible-core 2.21.6). |
| indexyz.bbr | ✅ Clean (ubuntu, round29947384, 0.9.3588 debug, ansible-core 2.21.6). |
| iomz.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947358, 0.9.3588 debug, ansible-core 2.21.6). |
| itnok.install_ros_ubuntu | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948720, 0.9.3600 debug, ansible-core 2.21.6). |
| jasonsbarr.trellis-redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947371, 0.9.3588 debug, ansible-core 2.21.6). |
| joshbenner.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947332, 0.9.3588 debug, ansible-core 2.21.6). |
| jpnewman.apache | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947400, 0.9.3588 debug, ansible-core 2.21.6). |
| juju4.snmpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947407, 0.9.3588 debug, ansible-core 2.21.6). |
| justereseau.exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947331, 0.9.3588 debug, ansible-core 2.21.6). |
| juwai.consul | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947335, 0.9.3588 debug, ansible-core 2.21.6). |
| juwai.consul-alerts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947411, 0.9.3588 debug, ansible-core 2.21.6). |
| juwai.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947401, 0.9.3588 debug, ansible-core 2.21.6). |
| kibatic.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947393, 0.9.3588 debug, ansible-core 2.21.6). |
| libyanspider.wazuh_agent_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947403, 0.9.3588 debug, ansible-core 2.21.6). |
| lmickh.elasticsearch-exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947322, 0.9.3588 debug, ansible-core 2.21.6). |
| lrk.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947390, 0.9.3588 debug, ansible-core 2.21.6). |
| mamono210.molecule_ec2_driver | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947361, 0.9.3588 debug, ansible-core 2.21.6). |
| marvel-nccr.editors | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947363, 0.9.3588 debug, ansible-core 2.21.6). |
| maxrainer.firewall_generic | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948716, 0.9.3600 debug, ansible-core 2.21.6). |
| maxrainer.network_reporting | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948715, 0.9.3600 debug, ansible-core 2.21.6). |
| mego22.newrelic-sysmond | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947355, 0.9.3588 debug, ansible-core 2.21.6). |
| miglesiassarria.sftp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947326, 0.9.3588 debug, ansible-core 2.21.6). |
| mikroways.workstation | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949066, 0.9.3611 debug, ansible-core 2.21.6). |
| moletti.apt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947379, 0.9.3588 debug, ansible-core 2.21.6). |
| mrlesmithjr.ansible-docker-swarm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947347, 0.9.3588 debug, ansible-core 2.21.6). |
| pgvillage.linux | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947353, 0.9.3588 debug, ansible-core 2.21.6). |
| redhat-cip.openstack-certification | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947375, 0.9.3588 debug, ansible-core 2.21.6). |
| rolehippie.storage | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947365, 0.9.3588 debug, ansible-core 2.21.6). |
| ryandaniels.firewalld | ✅ Clean (ubuntu, round29947324, 0.9.3588 debug, ansible-core 2.21.6). |
| sirkjohannsen.metricbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947404, 0.9.3588 debug, ansible-core 2.21.6). |
| smehan.compile-python3 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947410, 0.9.3588 debug, ansible-core 2.21.6). |
| solval.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947370, 0.9.3588 debug, ansible-core 2.21.6). |
| svendewindt.omsagentlinux | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947385, 0.9.3588 debug, ansible-core 2.21.6). |
| systemli.drift | ✅ Clean (rocky, round29947391, 0.9.3588 debug, ansible-core 2.21.6). |
| tcharl.ansible_orchestration_cli | ✅ Clean (ubuntu, round29947334, 0.9.3588 debug, ansible-core 2.21.6). |
| tcomerma.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29947343, 0.9.3588 debug, ansible-core 2.21.6). |
| ten7.pantheon_deploy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947368, 0.9.3588 debug, ansible-core 2.21.6). |
| udienz.bind | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948722, 0.9.3600 debug, ansible-core 2.21.6). |
| wtanaka.jq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29947330, 0.9.3588 debug, ansible-core 2.21.6). |
| xtrinch.kiosk | ❌ Divergent - issue #3059 (ubuntu, round29960595, 0.9.3967 debug, ansible-core 2.21.6). |
| zen.teleport | ✅ Clean (rocky, round29947409, 0.9.3588 debug, ansible-core 2.21.6). |
| 0x0i.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948792, 0.9.3600 debug, ansible-core 2.21.6). |
| ANXS.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948741, 0.9.3600 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-acl | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948708, 0.9.3600 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-copy-config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948707, 0.9.3600 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-dns | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948706, 0.9.3600 debug, ansible-core 2.21.6). |
| Oefenweb.duply | ✅ Clean (ubuntu, round29948804, 0.9.3600 debug, ansible-core 2.21.6). |
| Rheinwerk.ntpdate_cron | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948765, 0.9.3600 debug, ansible-core 2.21.6). |
| Stouts.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948735, 0.9.3600 debug, ansible-core 2.21.6). |
| William-Yeh.es_cluster_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948758, 0.9.3600 debug, ansible-core 2.21.6). |
| Xenion1987.sudoers | ✅ Clean (rocky, round29948731, 0.9.3600 debug, ansible-core 2.21.6). |
| aalaesar.backup_nextcloud | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949071, 0.9.3611 debug, ansible-core 2.21.6). |
| alvistack.flatpak | ✅ Clean (ubuntu, round29948766, 0.9.3600 debug, ansible-core 2.21.6). |
| aminvakil.php_initial | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948771, 0.9.3600 debug, ansible-core 2.21.6). |
| andrewrothstein.emacs | ✅ Clean (rocky, round29948745, 0.9.3600 debug, ansible-core 2.21.6). |
| andrewrothstein.lftp | ✅ Clean (rocky, round29948755, 0.9.3600 debug, ansible-core 2.21.6). |
| andrewrothstein.nss-pam-ldap-supervisord | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948733, 0.9.3600 debug, ansible-core 2.21.6). |
| andrewrothstein.screen | ✅ Clean (rocky, round29948795, 0.9.3600 debug, ansible-core 2.21.6). |
| andrewrothstein.zookeeper-cluster | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948784, 0.9.3600 debug, ansible-core 2.21.6). |
| ansibleguy.sw_graylog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948764, 0.9.3600 debug, ansible-core 2.21.6). |
| antmelekhin.gitlab_runner | ✅ Clean (ubuntu, round29948730, 0.9.3600 debug, ansible-core 2.21.6). |
| apolloclark.auditbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948782, 0.9.3600 debug, ansible-core 2.21.6). |
| averagebit.k3d | ✅ Clean (rocky, round29948797, 0.9.3600 debug, ansible-core 2.21.6). |
| chusiang.vim-and-vi-mode | ✅ Clean (rocky, round29948737, 0.9.3600 debug, ansible-core 2.21.6). |
| cloudalchemy.fluentd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948757, 0.9.3600 debug, ansible-core 2.21.6). |
| danylevskyi.swap | ✅ Clean (ubuntu, round29948774, 0.9.3600 debug, ansible-core 2.21.6). |
| dborisov.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949053, 0.9.3611 debug, ansible-core 2.21.6). |
| devops37.node_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948710, 0.9.3600 debug, ansible-core 2.21.6). |
| diodonfrost.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948776, 0.9.3600 debug, ansible-core 2.21.6). |
| diodonfrost.ssh_hardening | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949072, 0.9.3611 debug, ansible-core 2.21.6). |
| dockpack.base_nettime | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948748, 0.9.3600 debug, ansible-core 2.21.6). |
| dockpack.base_utils | ✅ Clean (ubuntu, round29948802, 0.9.3600 debug, ansible-core 2.21.6). |
| drpsychick.ansible_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948736, 0.9.3600 debug, ansible-core 2.21.6). |
| dt_digitalteam.ansible_couchbase | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948777, 0.9.3600 debug, ansible-core 2.21.6). |
| elan.opencast_opensearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949068, 0.9.3611 debug, ansible-core 2.21.6). |
| elnebuloso.compass | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948742, 0.9.3600 debug, ansible-core 2.21.6). |
| elnebuloso.docker-mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948738, 0.9.3600 debug, ansible-core 2.21.6). |
| enix.teleport | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948801, 0.9.3600 debug, ansible-core 2.21.6). |
| entanet_devops.amazon_cloudwatch_agent | ✅ Clean (ubuntu, round29948762, 0.9.3600 debug, ansible-core 2.21.6). |
| exphost.download | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949070, 0.9.3611 debug, ansible-core 2.21.6). |
| gcoop-libre.apt_pin | ✅ Clean (rocky, round29948759, 0.9.3600 debug, ansible-core 2.21.6). |
| hashbangcode.pantheon-cli | ✅ Clean (ubuntu, round29948778, 0.9.3600 debug, ansible-core 2.21.6). |
| henriklynggaard.phpstorm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948739, 0.9.3600 debug, ansible-core 2.21.6). |
| hpcloud-mon.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948750, 0.9.3600 debug, ansible-core 2.21.6). |
| hspaans.certificates | ✅ Clean (rocky, round29948753, 0.9.3600 debug, ansible-core 2.21.6). |
| hspaans.fetchmail | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948794, 0.9.3600 debug, ansible-core 2.21.6). |
| hxpro.epel | ✅ Clean (ubuntu, round29948740, 0.9.3600 debug, ansible-core 2.21.6). |
| indigo-dc.galaxycloud-tools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948724, 0.9.3600 debug, ansible-core 2.21.6). |
| inhumantsar.private-repos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948772, 0.9.3600 debug, ansible-core 2.21.6). |
| j1ngk3.sssd_ldap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948734, 0.9.3600 debug, ansible-core 2.21.6). |
| jetune.glusterfs_client | ✅ Clean (rocky, round29948783, 0.9.3600 debug, ansible-core 2.21.6). |
| justereseau.cloudflare_acme | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949069, 0.9.3611 debug, ansible-core 2.21.6). |
| lean_delivery.endeca_mdex | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948781, 0.9.3600 debug, ansible-core 2.21.6). |
| lean_delivery.hybris_bootstrap_node | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948751, 0.9.3600 debug, ansible-core 2.21.6). |
| lotusnoir.apps_consul_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948800, 0.9.3600 debug, ansible-core 2.21.6). |
| lotusnoir.apps_java | ✅ Clean (rocky, round29948725, 0.9.3600 debug, ansible-core 2.21.6). |
| lucasmaurice.awx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948767, 0.9.3600 debug, ansible-core 2.21.6). |
| manala.gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948796, 0.9.3600 debug, ansible-core 2.21.6). |
| markosamuli.terraform | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948727, 0.9.3600 debug, ansible-core 2.21.6). |
| megabyte-labs.java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948791, 0.9.3600 debug, ansible-core 2.21.6). |
| noobient.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948761, 0.9.3600 debug, ansible-core 2.21.6). |
| nycrecords.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948756, 0.9.3600 debug, ansible-core 2.21.6). |
| oasis_roles.satellite | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948787, 0.9.3600 debug, ansible-core 2.21.6). |
| openmicroscopy.samba-client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948798, 0.9.3600 debug, ansible-core 2.21.6). |
| opsta.java | ✅ Clean (ubuntu, round29948754, 0.9.3600 debug, ansible-core 2.21.6). |
| perryk.nginx_modsec3_crs3 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948770, 0.9.3600 debug, ansible-core 2.21.6). |
| philnewm.gnome | ❌ Divergent - issue #3156 (ubuntu, round29964378, 0.9.4016 debug, ansible-core 2.21.6). |
| pluggero.bash | ✅ Clean (ubuntu, round29948744, 0.9.3600 debug, ansible-core 2.21.6). |
| rarrais.ros | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948785, 0.9.3600 debug, ansible-core 2.21.6). |
| realloc.packages | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948799, 0.9.3600 debug, ansible-core 2.21.6). |
| rgibert.user_setup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948729, 0.9.3600 debug, ansible-core 2.21.6). |
| robertdebock.cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948728, 0.9.3600 debug, ansible-core 2.21.6). |
| robertdebock.phpmyadmin | ✅ Clean (ubuntu, round29948746, 0.9.3600 debug, ansible-core 2.21.6). |
| rolehippie.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948780, 0.9.3600 debug, ansible-core 2.21.6). |
| semuadmin.webmin | ✅ Clean (rocky, round29948773, 0.9.3600 debug, ansible-core 2.21.6). |
| sorrowless.dante | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948769, 0.9.3600 debug, ansible-core 2.21.6). |
| sorrowless.prometheus_node_exporter | ✅ Clean (ubuntu, round29948790, 0.9.3600 debug, ansible-core 2.21.6). |
| tcharl.ansible_orchestration | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948732, 0.9.3600 debug, ansible-core 2.21.6). |
| tcharl.nfs_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948779, 0.9.3600 debug, ansible-core 2.21.6). |
| tenhishadow.salt_minion | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948805, 0.9.3600 debug, ansible-core 2.21.6). |
| thulium_drake.nfs_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948789, 0.9.3600 debug, ansible-core 2.21.6). |
| trevorr.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948711, 0.9.3600 debug, ansible-core 2.21.6). |
| trombik.mosquitto | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948793, 0.9.3600 debug, ansible-core 2.21.6). |
| tschifftner.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948775, 0.9.3600 debug, ansible-core 2.21.6). |
| ussrlongbow.cloudflareips | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948747, 0.9.3600 debug, ansible-core 2.21.6). |
| wunzeco.breakerbox-docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948709, 0.9.3600 debug, ansible-core 2.21.6). |
| wunzeco.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29948743, 0.9.3600 debug, ansible-core 2.21.6). |
| xat59.vsftpd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948788, 0.9.3600 debug, ansible-core 2.21.6). |
| yogo1212.ansible_go | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948760, 0.9.3600 debug, ansible-core 2.21.6). |
| zaxos.glances-ansible-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29948768, 0.9.3600 debug, ansible-core 2.21.6). |
| CSCfi.shibboleth-sp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949079, 0.9.3611 debug, ansible-core 2.21.6). |
| DavidWittman.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949080, 0.9.3611 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-aaa | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949054, 0.9.3611 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-dcb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949056, 0.9.3611 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-ecmp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949057, 0.9.3611 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-flow-monitor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949061, 0.9.3611 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-image-upgrade | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949048, 0.9.3611 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-prefix-list | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949055, 0.9.3611 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-qos | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949062, 0.9.3611 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-route-map | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949059, 0.9.3611 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-sflow | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949063, 0.9.3611 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos-vrrp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949060, 0.9.3611 debug, ansible-core 2.21.6). |
| Oefenweb.duplicity | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949086, 0.9.3611 debug, ansible-core 2.21.6). |
| Oefenweb.innotop | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949110, 0.9.3611 debug, ansible-core 2.21.6). |
| Oefenweb.logcheck | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949082, 0.9.3611 debug, ansible-core 2.21.6). |
| Rheinwerk.grafana | ✅ Clean (ubuntu, round29949137, 0.9.3611 debug, ansible-core 2.21.6). |
| SimpliField.ntp | ✅ Clean (ubuntu, round29949087, 0.9.3611 debug, ansible-core 2.21.6). |
| Tahvok.vim | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949142, 0.9.3611 debug, ansible-core 2.21.6). |
| TheRealJohnDavies.plexmediaserver | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949134, 0.9.3611 debug, ansible-core 2.21.6). |
| TvL2386.newrelic-infrastructure | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949103, 0.9.3611 debug, ansible-core 2.21.6). |
| adfinis.pkg_mirror | ✅ Clean (rocky, round29955066, 0.9.3868 debug, ansible-core 2.21.6). |
| advertine.cloudflare-purge | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949122, 0.9.3611 debug, ansible-core 2.21.6). |
| alemorvan.patchmanagement | ✅ Clean (ubuntu, round29949093, 0.9.3611 debug, ansible-core 2.21.6). |
| alvistack.snapd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949109, 0.9.3611 debug, ansible-core 2.21.6). |
| andrelohmann.iptables | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949083, 0.9.3611 debug, ansible-core 2.21.6). |
| andrewrothstein.node-n | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949135, 0.9.3611 debug, ansible-core 2.21.6). |
| ansiblebit.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949097, 0.9.3611 debug, ansible-core 2.21.6). |
| ansibleguy.sw_odoo_community | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949130, 0.9.3611 debug, ansible-core 2.21.6). |
| avinash6784.oracle-java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949117, 0.9.3611 debug, ansible-core 2.21.6). |
| badsectorlabs.ludus_remnux | ✅ Clean (ubuntu, round29949139, 0.9.3611 debug, ansible-core 2.21.6). |
| blackbaud.linux-hardening | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949091, 0.9.3611 debug, ansible-core 2.21.6). |
| bodsch.container | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949049, 0.9.3611 debug, ansible-core 2.21.6). |
| brentwg.terraform | ✅ Clean (ubuntu, round29949141, 0.9.3611 debug, ansible-core 2.21.6). |
| brianshumate.hubot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949078, 0.9.3611 debug, ansible-core 2.21.6). |
| buluma.update | ✅ Clean (ubuntu, round29949045, 0.9.3611 debug, ansible-core 2.21.6). |
| buluma.virtualbox | ✅ Clean (ubuntu, round29949051, 0.9.3611 debug, ansible-core 2.21.6). |
| cloudalchemy.smokeping_prober | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949116, 0.9.3611 debug, ansible-core 2.21.6). |
| clutterbox.apt-http-proxy | ✅ Clean (ubuntu, round29949081, 0.9.3611 debug, ansible-core 2.21.6). |
| coglinev3.ansible_bender | ✅ Clean (rocky, round29949046, 0.9.3611 debug, ansible-core 2.21.6). |
| derjd.reboot | ✅ Clean (ubuntu, round29949119, 0.9.3611 debug, ansible-core 2.21.6). |
| devops.tomcat7 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949129, 0.9.3611 debug, ansible-core 2.21.6). |
| dgibbs64.linux_admin_packages | ✅ Clean (rocky, round29949126, 0.9.3611 debug, ansible-core 2.21.6). |
| diodonfrost.pulumi | ✅ Clean (ubuntu, round29949107, 0.9.3611 debug, ansible-core 2.21.6). |
| dockpack.base_conda | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955065, 0.9.3868 debug, ansible-core 2.21.6). |
| dockpack.hardened7 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949100, 0.9.3611 debug, ansible-core 2.21.6). |
| f500.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949127, 0.9.3611 debug, ansible-core 2.21.6). |
| fifty2technology.restic_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949092, 0.9.3611 debug, ansible-core 2.21.6). |
| finalgene.zigbee2mqtt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949101, 0.9.3611 debug, ansible-core 2.21.6). |
| fourforbusiness.copy-files | ✅ Clean (rocky, round29949094, 0.9.3611 debug, ansible-core 2.21.6). |
| freehck.pkg_install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949125, 0.9.3611 debug, ansible-core 2.21.6). |
| galaxyproject.self_signed_certs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949077, 0.9.3611 debug, ansible-core 2.21.6). |
| geerlingguy.ecr_container_build | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949044, 0.9.3611 debug, ansible-core 2.21.6). |
| gmazoyer.peering_manager | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949058, 0.9.3611 debug, ansible-core 2.21.6). |
| informaticsmatters.infrastructure_user | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949115, 0.9.3611 debug, ansible-core 2.21.6). |
| iroquoisorg.pgbouncer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949074, 0.9.3611 debug, ansible-core 2.21.6). |
| itnok.install_prometheus_node_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949114, 0.9.3611 debug, ansible-core 2.21.6). |
| jgeusebroek.ssl-certs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949123, 0.9.3611 debug, ansible-core 2.21.6). |
| jtyr.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949050, 0.9.3611 debug, ansible-core 2.21.6). |
| juju4.openwebui | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958172, 0.9.3931 debug, ansible-core 2.21.6). |
| kamelzcs.celery | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949120, 0.9.3611 debug, ansible-core 2.21.6). |
| koichirok.google_chrome | ✅ Clean (ubuntu, round29955067, 0.9.3868 debug, ansible-core 2.21.6). |
| lean_delivery.oracle_db | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949128, 0.9.3611 debug, ansible-core 2.21.6). |
| loliee.zsh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949108, 0.9.3611 debug, ansible-core 2.21.6). |
| manala.dhcp | ✅ Clean (ubuntu, round29949111, 0.9.3611 debug, ansible-core 2.21.6). |
| manala.glusterfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949124, 0.9.3611 debug, ansible-core 2.21.6). |
| mattias-jonsson.hostsfile | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949088, 0.9.3611 debug, ansible-core 2.21.6). |
| maxrainer.cisco_ise | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949113, 0.9.3611 debug, ansible-core 2.21.6). |
| michaelwasher.krew | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949073, 0.9.3611 debug, ansible-core 2.21.6). |
| mivek.inadyn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949136, 0.9.3611 debug, ansible-core 2.21.6). |
| opsta.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949112, 0.9.3611 debug, ansible-core 2.21.6). |
| pandemonium1986.init | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949102, 0.9.3611 debug, ansible-core 2.21.6). |
| pandemonium1986.ohmyzsh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949052, 0.9.3611 debug, ansible-core 2.21.6). |
| paulchubatyy.percona | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949099, 0.9.3611 debug, ansible-core 2.21.6). |
| philnewm_gnome | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29964469, 0.9.4018 debug, ansible-core 2.21.6). |
| pylabs.sysbase | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949105, 0.9.3611 debug, ansible-core 2.21.6). |
| redbeard28.pip3 | ✅ Clean (rocky, round29949118, 0.9.3611 debug, ansible-core 2.21.6). |
| robertdebock.ara | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949084, 0.9.3611 debug, ansible-core 2.21.6). |
| robertdebock.mitogen | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949089, 0.9.3611 debug, ansible-core 2.21.6). |
| robertdebock.zabbix_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949076, 0.9.3611 debug, ansible-core 2.21.6). |
| sansible.mosquitto | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949047, 0.9.3611 debug, ansible-core 2.21.6). |
| spirkaa.nano | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949096, 0.9.3611 debug, ansible-core 2.21.6). |
| spirkaa.zsh_prezto | ✅ Clean (rocky, round29949098, 0.9.3611 debug, ansible-core 2.21.6). |
| supertarto.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949140, 0.9.3611 debug, ansible-core 2.21.6). |
| suzuki-shunsuke.docker_ce_centos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949131, 0.9.3611 debug, ansible-core 2.21.6). |
| taktus.fzf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949095, 0.9.3611 debug, ansible-core 2.21.6). |
| tehtbl.cron | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949090, 0.9.3611 debug, ansible-core 2.21.6). |
| tigattack.unifi_network_application | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949043, 0.9.3611 debug, ansible-core 2.21.6). |
| tobias_richter.apt_config | ✅ Clean (ubuntu, round29949075, 0.9.3611 debug, ansible-core 2.21.6). |
| tomc603.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29949104, 0.9.3611 debug, ansible-core 2.21.6). |
| viasite-ansible.nginx-vhosts | ✅ Clean (rocky, round29949138, 0.9.3611 debug, ansible-core 2.21.6). |
| zhan9san.postgres_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29949085, 0.9.3611 debug, ansible-core 2.21.6). |
| 1mr.adduser | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955161, 0.9.3868 debug, ansible-core 2.21.6). |
| AAROC.cvmfs-client-2-2 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955109, 0.9.3868 debug, ansible-core 2.21.6). |
| AnsibleShipyard.mesos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955115, 0.9.3868 debug, ansible-core 2.21.6). |
| BROADSoftware.hdfs_modules | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955128, 0.9.3868 debug, ansible-core 2.21.6). |
| HanXHX.redis | ✅ Clean (ubuntu, round29955085, 0.9.3868 debug, ansible-core 2.21.6). |
| IronicBadger.hddtemp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955151, 0.9.3868 debug, ansible-core 2.21.6). |
| Oefenweb.dropbox | ✅ Clean (ubuntu, round29955125, 0.9.3868 debug, ansible-core 2.21.6). |
| Oefenweb.ssh_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955142, 0.9.3868 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel7_ospp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955088, 0.9.3868 debug, ansible-core 2.21.6). |
| Stouts.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955092, 0.9.3868 debug, ansible-core 2.21.6). |
| Thulium-Drake.firewalld | ✅ Clean (ubuntu, round29955097, 0.9.3868 debug, ansible-core 2.21.6). |
| ageres210784.ansible_gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963733, 0.9.4001 debug, ansible-core 2.21.6). |
| amtega.artifact | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955117, 0.9.3868 debug, ansible-core 2.21.6). |
| andrewrothstein.buildah | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955087, 0.9.3868 debug, ansible-core 2.21.6). |
| andrewrothstein.critools | ✅ Clean (ubuntu, round29955113, 0.9.3868 debug, ansible-core 2.21.6). |
| andrewrothstein.flannel | ✅ Clean (ubuntu, round29955077, 0.9.3868 debug, ansible-core 2.21.6). |
| ansiblebit.pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955099, 0.9.3868 debug, ansible-core 2.21.6). |
| antmelekhin.microsoft_repository | ✅ Clean (ubuntu, round29955103, 0.9.3868 debug, ansible-core 2.21.6). |
| apolloclark.packetbeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955152, 0.9.3868 debug, ansible-core 2.21.6). |
| bassinator.pi_aseba | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955090, 0.9.3868 debug, ansible-core 2.21.6). |
| baztian.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957501, 0.9.3919 debug, ansible-core 2.21.6). |
| bdellegrazie.gluster_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955075, 0.9.3868 debug, ansible-core 2.21.6). |
| boutetnico.systemd | ✅ Clean (rocky, round29955108, 0.9.3868 debug, ansible-core 2.21.6). |
| brentwg.packer | ✅ Clean (rocky, round29955156, 0.9.3868 debug, ansible-core 2.21.6). |
| buluma.victoriametrics_cluster | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955070, 0.9.3868 debug, ansible-core 2.21.6). |
| bunkerity.bunkerweb | ✅ Clean (ubuntu, round29955101, 0.9.3868 debug, ansible-core 2.21.6). |
| caarlos0-graveyard.java-dev | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955157, 0.9.3868 debug, ansible-core 2.21.6). |
| d3atiq.netplan_networking | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955104, 0.9.3868 debug, ansible-core 2.21.6). |
| darexsu.docker | ✅ Clean (rocky, round29955136, 0.9.3868 debug, ansible-core 2.21.6). |
| devoinc.osquery | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955074, 0.9.3868 debug, ansible-core 2.21.6). |
| dj-wasabi.ossec-server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955134, 0.9.3868 debug, ansible-core 2.21.6). |
| enix.elastic_repo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955147, 0.9.3868 debug, ansible-core 2.21.6). |
| f500.php_composer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955138, 0.9.3868 debug, ansible-core 2.21.6). |
| f500.vim | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955072, 0.9.3868 debug, ansible-core 2.21.6). |
| finalgene.node_red | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955094, 0.9.3868 debug, ansible-core 2.21.6). |
| fourforbusiness.basic-setup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955140, 0.9.3868 debug, ansible-core 2.21.6). |
| fourforbusiness.mysql-prepare-db | ✅ Clean (ubuntu, round29955552, 0.9.3884 debug, ansible-core 2.21.6). |
| fradee.general | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955120, 0.9.3868 debug, ansible-core 2.21.6). |
| galexrt.ansible-ntpdate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955086, 0.9.3868 debug, ansible-core 2.21.6). |
| geometrylabs.polkadot_health_check | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955078, 0.9.3868 debug, ansible-core 2.21.6). |
| giovtorres.rngd | ✅ Clean (rocky, round29955118, 0.9.3868 debug, ansible-core 2.21.6). |
| gsoft.eventstore | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955082, 0.9.3868 debug, ansible-core 2.21.6). |
| gzm55.require_implicity_localhost | ✅ Clean (ubuntu, round29955153, 0.9.3868 debug, ansible-core 2.21.6). |
| idealista.mysql-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955135, 0.9.3868 debug, ansible-core 2.21.6). |
| indigo-dc.galaxycloud-fastconfig | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955079, 0.9.3868 debug, ansible-core 2.21.6). |
| irixjp.role_example_uptime | ✅ Clean (ubuntu, round29955091, 0.9.3868 debug, ansible-core 2.21.6). |
| itnok.config_itnokterm_ubuntu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955112, 0.9.3868 debug, ansible-core 2.21.6). |
| jetune.initserver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955083, 0.9.3868 debug, ansible-core 2.21.6). |
| jpnewman.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955106, 0.9.3868 debug, ansible-core 2.21.6). |
| juju4.volatility | ✅ Clean (ubuntu, round29955107, 0.9.3868 debug, ansible-core 2.21.6). |
| kdelee.aws_cloudtrail_bucket | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955148, 0.9.3868 debug, ansible-core 2.21.6). |
| koichirok.chromedriver | ✅ Clean (ubuntu, round29955073, 0.9.3868 debug, ansible-core 2.21.6). |
| lifeofguenter.php5-cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955081, 0.9.3868 debug, ansible-core 2.21.6). |
| lifeofguenter.php5-fpm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955162, 0.9.3868 debug, ansible-core 2.21.6). |
| m13tlabs.dev | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955076, 0.9.3868 debug, ansible-core 2.21.6). |
| morbidick.semaphore | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955131, 0.9.3868 debug, ansible-core 2.21.6). |
| mrlesmithjr.glusterfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955084, 0.9.3868 debug, ansible-core 2.21.6). |
| mrlesmithjr.mariadb-mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955143, 0.9.3868 debug, ansible-core 2.21.6). |
| mrlesmithjr.pacemaker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955145, 0.9.3868 debug, ansible-core 2.21.6). |
| mtze.docker_swap_grub | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955110, 0.9.3868 debug, ansible-core 2.21.6). |
| mullholland.repository_caddy | ✅ Clean (ubuntu, round29955139, 0.9.3868 debug, ansible-core 2.21.6). |
| nephosolutions.sftp_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955114, 0.9.3868 debug, ansible-core 2.21.6). |
| networklore.nagios | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955100, 0.9.3868 debug, ansible-core 2.21.6). |
| nexeck.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955126, 0.9.3868 debug, ansible-core 2.21.6). |
| niall_byrne.ansible_role_osx_defaults | ✅ Clean (rocky, round29960700, 0.9.3967 debug, ansible-core 2.21.6). |
| noobient.firewalld | ✅ Clean (ubuntu, round29955141, 0.9.3868 debug, ansible-core 2.21.6). |
| oasis_roles.users_and_groups | ✅ Clean (rocky, round29955124, 0.9.3868 debug, ansible-core 2.21.6). |
| openwisp.influxdb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955122, 0.9.3868 debug, ansible-core 2.21.6). |
| opichon.install_docker_ce | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955095, 0.9.3868 debug, ansible-core 2.21.6). |
| opsta.install_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955133, 0.9.3868 debug, ansible-core 2.21.6). |
| osx_provisioner.downloader | ✅ Clean (ubuntu, round29955105, 0.9.3868 debug, ansible-core 2.21.6). |
| osx_provisioner.symlinks | ✅ Clean (ubuntu, round29955129, 0.9.3868 debug, ansible-core 2.21.6). |
| perryk.liquidprompt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955119, 0.9.3868 debug, ansible-core 2.21.6). |
| pgvillage.minio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955069, 0.9.3868 debug, ansible-core 2.21.6). |
| pluggero.ufw | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955098, 0.9.3868 debug, ansible-core 2.21.6). |
| pluggero.usbguard | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955160, 0.9.3868 debug, ansible-core 2.21.6). |
| practical-ansible.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955158, 0.9.3868 debug, ansible-core 2.21.6). |
| retr0h.etcd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955096, 0.9.3868 debug, ansible-core 2.21.6). |
| robertdebock.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955146, 0.9.3868 debug, ansible-core 2.21.6). |
| robertdebock.omsagent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955080, 0.9.3868 debug, ansible-core 2.21.6). |
| robertdebock.openbao_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955064, 0.9.3868 debug, ansible-core 2.21.6). |
| robertdebock.vagrant | ✅ Clean (ubuntu, round29955123, 0.9.3868 debug, ansible-core 2.21.6). |
| rotoro_cloud.mysql_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955116, 0.9.3868 debug, ansible-core 2.21.6). |
| sorrowless.prometheus_mysqld_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955089, 0.9.3868 debug, ansible-core 2.21.6). |
| sorrowless.prometheus_scripts_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955121, 0.9.3868 debug, ansible-core 2.21.6). |
| stackhpc.monasca-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955154, 0.9.3868 debug, ansible-core 2.21.6). |
| suzuki-shunsuke.git-ubuntu | ✅ Clean (ubuntu, round29955155, 0.9.3868 debug, ansible-core 2.21.6). |
| thbe.rhel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964760, 0.9.4022 debug, ansible-core 2.21.6). |
| thorian93.matomo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955093, 0.9.3868 debug, ansible-core 2.21.6). |
| trombik.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955144, 0.9.3868 debug, ansible-core 2.21.6). |
| vmware.govc | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955159, 0.9.3868 debug, ansible-core 2.21.6). |
| warhorse.nighthawk_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955102, 0.9.3868 debug, ansible-core 2.21.6). |
| warhorse.parrotos_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955553, 0.9.3884 debug, ansible-core 2.21.6). |
| wiggels.snipeit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955150, 0.9.3868 debug, ansible-core 2.21.6). |
| zaiste.node | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955071, 0.9.3868 debug, ansible-core 2.21.6). |
| ANXS.oracle-jdk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955573, 0.9.3884 debug, ansible-core 2.21.6). |
| BROADSoftware.ranger_modules | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955644, 0.9.3884 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.portainer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955627, 0.9.3884 debug, ansible-core 2.21.6). |
| MindPointGroup.amazon2023_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955622, 0.9.3884 debug, ansible-core 2.21.6). |
| Oefenweb.tinyproxy | ✅ Clean (ubuntu, round29955636, 0.9.3884 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel9_hipaa | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955546, 0.9.3884 debug, ansible-core 2.21.6). |
| SimpliField.gcloud-sdk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955565, 0.9.3884 debug, ansible-core 2.21.6). |
| SimpliField.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955608, 0.9.3884 debug, ansible-core 2.21.6). |
| Stouts.wsgi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955638, 0.9.3884 debug, ansible-core 2.21.6). |
| Temelio.sysfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955637, 0.9.3884 debug, ansible-core 2.21.6). |
| aboveops.flush_handlers | ✅ Clean (rocky, round29955603, 0.9.3884 debug, ansible-core 2.21.6). |
| adamruzicka.wireguard | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955617, 0.9.3884 debug, ansible-core 2.21.6). |
| afpacket.patch_linux | ✅ Clean (ubuntu, round29955604, 0.9.3884 debug, ansible-core 2.21.6). |
| ageres210784.ansible_walg | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955579, 0.9.3884 debug, ansible-core 2.21.6). |
| almaops.ct_gitlab_runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955620, 0.9.3884 debug, ansible-core 2.21.6). |
| amtega.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959119, 0.9.3945 debug, ansible-core 2.21.6). |
| andrelohmann.accounts | ✅ Clean (ubuntu, round29955574, 0.9.3884 debug, ansible-core 2.21.6). |
| andrewgodgivens.ansible_prometheus_ipmi_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955589, 0.9.3884 debug, ansible-core 2.21.6). |
| andrewgodgivens.prometheus_smartctl_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955641, 0.9.3884 debug, ansible-core 2.21.6). |
| andrewrothstein.cron | ✅ Clean (ubuntu, round29955568, 0.9.3884 debug, ansible-core 2.21.6). |
| andrewrothstein.docker-registry | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955580, 0.9.3884 debug, ansible-core 2.21.6). |
| andrewrothstein.dotnet | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955555, 0.9.3884 debug, ansible-core 2.21.6). |
| andrewrothstein.openresty | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955643, 0.9.3884 debug, ansible-core 2.21.6). |
| apolloclark.heartbeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955633, 0.9.3884 debug, ansible-core 2.21.6). |
| apolloclark.metricbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955602, 0.9.3884 debug, ansible-core 2.21.6). |
| baztian.adr_tools | ✅ Clean (rocky, round29955611, 0.9.3884 debug, ansible-core 2.21.6). |
| beetboxvm.modx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955584, 0.9.3884 debug, ansible-core 2.21.6). |
| bennojoy.memcached | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955575, 0.9.3884 debug, ansible-core 2.21.6). |
| boredomwontgetus.cmkclient | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959117, 0.9.3945 debug, ansible-core 2.21.6). |
| bradfordwagner.docker-buildkit | ✅ Clean (ubuntu, round29955642, 0.9.3884 debug, ansible-core 2.21.6). |
| buluma_packer_rhel | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29955598, 0.9.3884 debug, ansible-core 2.21.6). |
| caarlos0-graveyard.eclipse | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955607, 0.9.3884 debug, ansible-core 2.21.6). |
| chriswayg.mailcow | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959120, 0.9.3945 debug, ansible-core 2.21.6). |
| claranet.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955615, 0.9.3884 debug, ansible-core 2.21.6). |
| clouddrove.ansible_role_mount_efs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955613, 0.9.3884 debug, ansible-core 2.21.6). |
| coaxial.base | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955596, 0.9.3884 debug, ansible-core 2.21.6). |
| cogini.users | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955585, 0.9.3884 debug, ansible-core 2.21.6). |
| darexsu.filebeat | ✅ Clean (ubuntu, round29955634, 0.9.3884 debug, ansible-core 2.21.6). |
| enix.deb | ✅ Clean (ubuntu, round29955576, 0.9.3884 debug, ansible-core 2.21.6). |
| escalate.locale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955597, 0.9.3884 debug, ansible-core 2.21.6). |
| escalate.msmtp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955593, 0.9.3884 debug, ansible-core 2.21.6). |
| escalate.ssh_login | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964762, 0.9.4022 debug, ansible-core 2.21.6). |
| ezamriy.yum_proxy | ✅ Clean (ubuntu, round29955614, 0.9.3884 debug, ansible-core 2.21.6). |
| fatal-exception.auditd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955626, 0.9.3884 debug, ansible-core 2.21.6). |
| gzm55.require_disabe_become | ✅ Clean (rocky, round29955563, 0.9.3884 debug, ansible-core 2.21.6). |
| inhumantsar.local-user | ✅ Clean (rocky, round29955605, 0.9.3884 debug, ansible-core 2.21.6). |
| jetune.docker | ✅ Clean (ubuntu, round29961260, 0.9.3980 debug, ansible-core 2.21.6). |
| jm1.kvm_nested_virtualization | ✅ Clean (rocky, round29955569, 0.9.3884 debug, ansible-core 2.21.6). |
| jtprogru.grafanaoss | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955556, 0.9.3884 debug, ansible-core 2.21.6). |
| juju4_sumocollector | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29955606, 0.9.3884 debug, ansible-core 2.21.6). |
| justereseau.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955623, 0.9.3884 debug, ansible-core 2.21.6). |
| juwai.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955609, 0.9.3884 debug, ansible-core 2.21.6). |
| juwai.php-memcached | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955601, 0.9.3884 debug, ansible-core 2.21.6). |
| kilip.regolith | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955578, 0.9.3884 debug, ansible-core 2.21.6). |
| kost_virtualbox | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29955566, 0.9.3884 debug, ansible-core 2.21.6). |
| kurron.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955590, 0.9.3884 debug, ansible-core 2.21.6). |
| labpositiva_common | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29955612, 0.9.3884 debug, ansible-core 2.21.6). |
| labpositiva.python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955630, 0.9.3884 debug, ansible-core 2.21.6). |
| lean_delivery.endeca_platformservices | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955625, 0.9.3884 debug, ansible-core 2.21.6). |
| lean_delivery.jboss | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955562, 0.9.3884 debug, ansible-core 2.21.6). |
| leanbit.nvm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955558, 0.9.3884 debug, ansible-core 2.21.6). |
| manala.backup_manager | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955639, 0.9.3884 debug, ansible-core 2.21.6). |
| mivek.pgbackrest | ✅ Clean (ubuntu, round29955592, 0.9.3884 debug, ansible-core 2.21.6). |
| mrlesmithjr.oracle-java8 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955621, 0.9.3884 debug, ansible-core 2.21.6). |
| mrlesmithjr.passenger | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955632, 0.9.3884 debug, ansible-core 2.21.6). |
| naftulikay.python-dev | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955583, 0.9.3884 debug, ansible-core 2.21.6). |
| niftymist.baseline | ✅ Clean (ubuntu, round29955640, 0.9.3884 debug, ansible-core 2.21.6). |
| openmicroscopy.analysis-tools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955547, 0.9.3884 debug, ansible-core 2.21.6). |
| openshift_labs.workshop_deployment_tracker | ✅ Clean (ubuntu, round29955618, 0.9.3884 debug, ansible-core 2.21.6). |
| openwisp.wireguard_openwisp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955567, 0.9.3884 debug, ansible-core 2.21.6). |
| opsta.gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955599, 0.9.3884 debug, ansible-core 2.21.6). |
| opstree_devops.java | ✅ Clean (ubuntu, round29955610, 0.9.3884 debug, ansible-core 2.21.6). |
| osx_provisioner.homeshick | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955557, 0.9.3884 debug, ansible-core 2.21.6). |
| pcanham.users | ✅ Clean (ubuntu, round29955582, 0.9.3884 debug, ansible-core 2.21.6). |
| philnewm.podman_rootless_user | ✅ Clean (ubuntu, round29959118, 0.9.3945 debug, ansible-core 2.21.6). |
| pimvh.systemd_failmail | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955559, 0.9.3884 debug, ansible-core 2.21.6). |
| pluggero.pam | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955591, 0.9.3884 debug, ansible-core 2.21.6). |
| pluggero.virtualbox | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955595, 0.9.3884 debug, ansible-core 2.21.6). |
| redbeard28.basetools | ✅ Clean (ubuntu, round29955564, 0.9.3884 debug, ansible-core 2.21.6). |
| robertdebock.anaconda | ✅ Clean (ubuntu, round29955570, 0.9.3884 debug, ansible-core 2.21.6). |
| robertdebock_virtualbox | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29957505, 0.9.3919 debug, ansible-core 2.21.6). |
| robertdebock.zabbix_web | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955571, 0.9.3884 debug, ansible-core 2.21.6). |
| ryanlelek.firewall | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955624, 0.9.3884 debug, ansible-core 2.21.6). |
| ryanlelek.git-repo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955628, 0.9.3884 debug, ansible-core 2.21.6). |
| ryanlelek.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959116, 0.9.3945 debug, ansible-core 2.21.6). |
| ryanlelek.timezone | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955587, 0.9.3884 debug, ansible-core 2.21.6). |
| sorrowless.ca | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955581, 0.9.3884 debug, ansible-core 2.21.6). |
| sorrowless.ipsecvpn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955631, 0.9.3884 debug, ansible-core 2.21.6). |
| sorrowless.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955594, 0.9.3884 debug, ansible-core 2.21.6). |
| spk83.tcsh | ✅ Clean (ubuntu, round29955588, 0.9.3884 debug, ansible-core 2.21.6). |
| stuvusIT.upgrade | ✅ Clean (rocky, round29955577, 0.9.3884 debug, ansible-core 2.21.6). |
| ten7.drupal_backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29955572, 0.9.3884 debug, ansible-core 2.21.6). |
| ultral.ansible_docker_centos | ✅ Clean (rocky, round29955561, 0.9.3884 debug, ansible-core 2.21.6). |
| vmware.ansible-role-sshkeys | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960219, 0.9.3956 debug, ansible-core 2.21.6). |
| volker-raschek.act_runner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29955619, 0.9.3884 debug, ansible-core 2.21.6). |
| 030.ansible_bfg | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957503, 0.9.3919 debug, ansible-core 2.21.6). |
| CSCfi.dell | ✅ Clean (rocky, round29957508, 0.9.3919 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.singularity | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957496, 0.9.3919 debug, ansible-core 2.21.6). |
| Dalee_bootstrap | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29957457, 0.9.3919 debug, ansible-core 2.21.6). |
| EclecticIQ.infrastructure-agent-ansible | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957487, 0.9.3919 debug, ansible-core 2.21.6). |
| SimpliField.path | ✅ Clean (ubuntu, round29957495, 0.9.3919 debug, ansible-core 2.21.6). |
| SimpliField.users | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957493, 0.9.3919 debug, ansible-core 2.21.6). |
| abelboldu.openstack-repo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957447, 0.9.3919 debug, ansible-core 2.21.6). |
| acimadamore.raspberry_pi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957486, 0.9.3919 debug, ansible-core 2.21.6). |
| adarnimrod.users | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957465, 0.9.3919 debug, ansible-core 2.21.6). |
| aerogear.install_socat | ✅ Clean (ubuntu, round29957473, 0.9.3919 debug, ansible-core 2.21.6). |
| agoloncser.pyenv | ✅ Clean (ubuntu, round29957467, 0.9.3919 debug, ansible-core 2.21.6). |
| andrelohmann.zulu_openjdk | ✅ Clean (ubuntu, round29957469, 0.9.3919 debug, ansible-core 2.21.6). |
| andrewrothstein.docker-binaries | ✅ Clean (rocky, round29957470, 0.9.3919 debug, ansible-core 2.21.6). |
| ansible-lockdown_rhel9_stig | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29957416, 0.9.3919 debug, ansible-core 2.21.6). |
| arillso.openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957452, 0.9.3919 debug, ansible-core 2.21.6). |
| azavea.swapfile | ✅ Clean (rocky, round29957472, 0.9.3919 debug, ansible-core 2.21.6). |
| bassinator.nodered | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957474, 0.9.3919 debug, ansible-core 2.21.6). |
| bojanzelic.zfs_datasets | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957430, 0.9.3919 debug, ansible-core 2.21.6). |
| buluma.dnsmasq | ✅ Clean (ubuntu, round29957511, 0.9.3919 debug, ansible-core 2.21.6). |
| buluma.ruby_gems | ✅ Clean (rocky, round29957426, 0.9.3919 debug, ansible-core 2.21.6). |
| buluma.solr | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957483, 0.9.3919 debug, ansible-core 2.21.6). |
| bytepark.cronjob | ✅ Clean (rocky, round29957512, 0.9.3919 debug, ansible-core 2.21.6). |
| consensys.lodestar | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957500, 0.9.3919 debug, ansible-core 2.21.6). |
| consensys.prysm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957510, 0.9.3919 debug, ansible-core 2.21.6). |
| cristian04.ansible-ioncube | ✅ Clean (ubuntu, round29957507, 0.9.3919 debug, ansible-core 2.21.6). |
| dgnest.authorization | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957494, 0.9.3919 debug, ansible-core 2.21.6). |
| dgnest.common | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957455, 0.9.3919 debug, ansible-core 2.21.6). |
| dgnest.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957484, 0.9.3919 debug, ansible-core 2.21.6). |
| dgnest.opbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957479, 0.9.3919 debug, ansible-core 2.21.6). |
| dgnest.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957453, 0.9.3919 debug, ansible-core 2.21.6). |
| dgnest.python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957476, 0.9.3919 debug, ansible-core 2.21.6). |
| dgnest.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957463, 0.9.3919 debug, ansible-core 2.21.6). |
| dgnest.uwsgi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957480, 0.9.3919 debug, ansible-core 2.21.6). |
| dockpack.base_epel | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957506, 0.9.3919 debug, ansible-core 2.21.6). |
| eendroroy.nodenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957468, 0.9.3919 debug, ansible-core 2.21.6). |
| elboletaire.transmission | ✅ Clean (ubuntu, round29957481, 0.9.3919 debug, ansible-core 2.21.6). |
| f500.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957448, 0.9.3919 debug, ansible-core 2.21.6). |
| fubarhouse.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957505, 0.9.3919 debug, ansible-core 2.21.6). |
| fubarhouse.yarn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957432, 0.9.3919 debug, ansible-core 2.21.6). |
| giovtorres.yum-cron | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957504, 0.9.3919 debug, ansible-core 2.21.6). |
| hudecof.ferm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957478, 0.9.3919 debug, ansible-core 2.21.6). |
| idealista.prometheus_consul_exporter-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957464, 0.9.3919 debug, ansible-core 2.21.6). |
| idealista.solr_role | ❌ Divergent - issue #2972 (ubuntu, round29957417, 0.9.3919 debug, ansible-core 2.21.6). |
| idealista.solrcloud-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957428, 0.9.3919 debug, ansible-core 2.21.6). |
| ipr-cnrs.xymon | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957482, 0.9.3919 debug, ansible-core 2.21.6). |
| juwai.zerorpc-python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957485, 0.9.3919 debug, ansible-core 2.21.6). |
| kmcquade.vault_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957456, 0.9.3919 debug, ansible-core 2.21.6). |
| kunik.deploy-upstart-scripts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957509, 0.9.3919 debug, ansible-core 2.21.6). |
| lean_delivery.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957445, 0.9.3919 debug, ansible-core 2.21.6). |
| lumina.helm_install | ✅ Clean (ubuntu, round29957443, 0.9.3919 debug, ansible-core 2.21.6). |
| lumina.kubernetes_install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957451, 0.9.3919 debug, ansible-core 2.21.6). |
| manala.ansible | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957471, 0.9.3919 debug, ansible-core 2.21.6). |
| manala.aptly | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957461, 0.9.3919 debug, ansible-core 2.21.6). |
| manala.heka | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957459, 0.9.3919 debug, ansible-core 2.21.6). |
| manala.opcache_dashboard | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957460, 0.9.3919 debug, ansible-core 2.21.6). |
| manala.rtail | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957462, 0.9.3919 debug, ansible-core 2.21.6). |
| marvel-nccr.add_user | ✅ Clean (ubuntu, round29957491, 0.9.3919 debug, ansible-core 2.21.6). |
| mrlesmithjr.shorewall | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957444, 0.9.3919 debug, ansible-core 2.21.6). |
| mullholland.repository_hashicorp | ✅ Clean (rocky, round29957442, 0.9.3919 debug, ansible-core 2.21.6). |
| nephelaiio.growfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957498, 0.9.3919 debug, ansible-core 2.21.6). |
| oatakan.debian_template_build | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957488, 0.9.3919 debug, ansible-core 2.21.6). |
| robertdebock.apt_repository | ✅ Clean (rocky, round29957450, 0.9.3919 debug, ansible-core 2.21.6). |
| robertdebock.mediawiki | ✅ Clean (ubuntu, round29957475, 0.9.3919 debug, ansible-core 2.21.6). |
| sorrowless.iptables | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957454, 0.9.3919 debug, ansible-core 2.21.6). |
| systemli.spamassassin | ✅ Clean (ubuntu, round29957477, 0.9.3919 debug, ansible-core 2.21.6). |
| tcharl.etchost_append | ✅ Clean (ubuntu, round29957441, 0.9.3919 debug, ansible-core 2.21.6). |
| tcharl.freeipa_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957438, 0.9.3919 debug, ansible-core 2.21.6). |
| thorian93.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957502, 0.9.3919 debug, ansible-core 2.21.6). |
| thulium_drake.acme_ssl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957424, 0.9.3919 debug, ansible-core 2.21.6). |
| thulium_drake.branding | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957446, 0.9.3919 debug, ansible-core 2.21.6). |
| thulium_drake.firewalld | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957492, 0.9.3919 debug, ansible-core 2.21.6). |
| torian.uwsgi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957449, 0.9.3919 debug, ansible-core 2.21.6). |
| trombik.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957499, 0.9.3919 debug, ansible-core 2.21.6). |
| troykinsella.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957489, 0.9.3919 debug, ansible-core 2.21.6). |
| usegalaxy_eu.walle | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957466, 0.9.3919 debug, ansible-core 2.21.6). |
| veselahouba.letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957501, 0.9.3919 debug, ansible-core 2.21.6). |
| webarchitect609.yandex_cloud_cli | ✅ Clean (ubuntu, round29957483, 0.9.3919 debug, ansible-core 2.21.6). |
| willhallonline.acme_sh | ✅ Clean (rocky, round29957490, 0.9.3919 debug, ansible-core 2.21.6). |
| AerisCloud.consul | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957544, 0.9.3919 debug, ansible-core 2.21.6). |
| Aisbergg.chrony | ✅ Clean (rocky, round29957490, 0.9.3919 debug, ansible-core 2.21.6). |
| AlbanAndrieu.eclipse | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957498, 0.9.3919 debug, ansible-core 2.21.6). |
| Ansible-Security-Compliance.rhel7-role-stig-rhel7-disa | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957575, 0.9.3919 debug, ansible-core 2.21.6). |
| Dalee.install-postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957495, 0.9.3919 debug, ansible-core 2.21.6). |
| ElaoInfra.npm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957526, 0.9.3919 debug, ansible-core 2.21.6). |
| NINEJKH.git | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957570, 0.9.3919 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel9_cui | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957493, 0.9.3919 debug, ansible-core 2.21.6). |
| ScorpionResponse.supervisord | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957515, 0.9.3919 debug, ansible-core 2.21.6). |
| William-Yeh.sudo-agent-forwarding | ✅ Clean (ubuntu, round29957555, 0.9.3919 debug, ansible-core 2.21.6). |
| acandid.httpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957486, 0.9.3919 debug, ansible-core 2.21.6). |
| ageres210784.sysctl | ✅ Clean (rocky, round29957574, 0.9.3919 debug, ansible-core 2.21.6). |
| andrewrothstein.cmake | ✅ Clean (rocky, round29957562, 0.9.3919 debug, ansible-core 2.21.6). |
| andrewrothstein.consul-cluster | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957528, 0.9.3919 debug, ansible-core 2.21.6). |
| ansiblebit.wkhtmltopdf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957545, 0.9.3919 debug, ansible-core 2.21.6). |
| apolloclark.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957516, 0.9.3919 debug, ansible-core 2.21.6). |
| avnes.kubectx | ✅ Clean (rocky, round29957552, 0.9.3919 debug, ansible-core 2.21.6). |
| bilalcaliskan.remi | ✅ Clean (rocky, round29957578, 0.9.3919 debug, ansible-core 2.21.6). |
| boutetnico.pmm_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957561, 0.9.3919 debug, ansible-core 2.21.6). |
| buluma.mssql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957571, 0.9.3919 debug, ansible-core 2.21.6). |
| buluma.packer_rhel | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957506, 0.9.3919 debug, ansible-core 2.21.6). |
| caseraw.ansible_role_chrony | ✅ Clean (ubuntu, round29957563, 0.9.3919 debug, ansible-core 2.21.6). |
| cchurch.zerotier | ✅ Clean (rocky, round29957534, 0.9.3919 debug, ansible-core 2.21.6). |
| colstrom.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957572, 0.9.3919 debug, ansible-core 2.21.6). |
| coopdevs.zulip_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957576, 0.9.3919 debug, ansible-core 2.21.6). |
| deluxebrain.ansible_role_nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957537, 0.9.3919 debug, ansible-core 2.21.6). |
| dgnest.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957487, 0.9.3919 debug, ansible-core 2.21.6). |
| dockpack.base_crontab | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957569, 0.9.3919 debug, ansible-core 2.21.6). |
| dockpack.base_rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957519, 0.9.3919 debug, ansible-core 2.21.6). |
| dockpack.secure_ssh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957577, 0.9.3919 debug, ansible-core 2.21.6). |
| enix.proxmox_ve | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957520, 0.9.3919 debug, ansible-core 2.21.6). |
| escalate.home_assistant | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957568, 0.9.3919 debug, ansible-core 2.21.6). |
| escalate.influxdb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957564, 0.9.3919 debug, ansible-core 2.21.6). |
| escalate.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957580, 0.9.3919 debug, ansible-core 2.21.6). |
| freehck.mkdir | ✅ Clean (ubuntu, round29957573, 0.9.3919 debug, ansible-core 2.21.6). |
| gesof.aerospike | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957559, 0.9.3919 debug, ansible-core 2.21.6). |
| githubixx.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957488, 0.9.3919 debug, ansible-core 2.21.6). |
| hax0rbana_adam.collabora_online | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957535, 0.9.3919 debug, ansible-core 2.21.6). |
| heroqu.nodejs4x | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957549, 0.9.3919 debug, ansible-core 2.21.6). |
| idealista.nexus-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957582, 0.9.3919 debug, ansible-core 2.21.6). |
| indigo-dc.galaxycloud-tooldeps | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957553, 0.9.3919 debug, ansible-core 2.21.6). |
| influxdata.influxdb-enterprise | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957547, 0.9.3919 debug, ansible-core 2.21.6). |
| jahrik.vim | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957546, 0.9.3919 debug, ansible-core 2.21.6). |
| jbertozzi_cis_rhel8 | ❌ ANSIBLE_CORE_INSTALL_FAILED (ubuntu, round29957529, 0.9.3919 debug, ansible-core 2.21.6). |
| jebovic.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957521, 0.9.3919 debug, ansible-core 2.21.6). |
| juju4.harden_apache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957729, 0.9.3921 debug, ansible-core 2.21.6). |
| juju4.misp | ❌ Divergent - issue #2975 (rocky, round29957496, 0.9.3919 debug, ansible-core 2.21.6). |
| juju4.sumocollector | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957508, 0.9.3919 debug, ansible-core 2.21.6). |
| justereseau.heartbeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957514, 0.9.3919 debug, ansible-core 2.21.6). |
| kilip.chezmoi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957548, 0.9.3919 debug, ansible-core 2.21.6). |
| kost.virtualbox | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957504, 0.9.3919 debug, ansible-core 2.21.6). |
| labpositiva.common | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957509, 0.9.3919 debug, ansible-core 2.21.6). |
| labpositiva.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957558, 0.9.3919 debug, ansible-core 2.21.6). |
| labpositiva.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957565, 0.9.3919 debug, ansible-core 2.21.6). |
| manala.graylog_sidecar | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957491, 0.9.3919 debug, ansible-core 2.21.6). |
| manala.mongo_express | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957492, 0.9.3919 debug, ansible-core 2.21.6). |
| martin-v.letsencryptsh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957533, 0.9.3919 debug, ansible-core 2.21.6). |
| mbaran0v.ansible_role_prometheus_rabbitmq_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957527, 0.9.3919 debug, ansible-core 2.21.6). |
| mikecher.backup_files_ansible_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957557, 0.9.3919 debug, ansible-core 2.21.6). |
| mrlesmithjr.phpipam | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957531, 0.9.3919 debug, ansible-core 2.21.6). |
| mrlesmithjr.powershell | ✅ Clean (rocky, round29957536, 0.9.3919 debug, ansible-core 2.21.6). |
| mtpereira.ghost | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957566, 0.9.3919 debug, ansible-core 2.21.6). |
| naftulikay.rust-dev | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957530, 0.9.3919 debug, ansible-core 2.21.6). |
| nickjj.iptables | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957551, 0.9.3919 debug, ansible-core 2.21.6). |
| pcanham.systemd_mount | ✅ Clean (rocky, round29957550, 0.9.3919 debug, ansible-core 2.21.6). |
| reallyenglish.java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957560, 0.9.3919 debug, ansible-core 2.21.6). |
| robertdebock.oracle_instant_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957538, 0.9.3919 debug, ansible-core 2.21.6). |
| roles-ansible.nginx_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957525, 0.9.3919 debug, ansible-core 2.21.6). |
| ryanlelek.daemon-nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957532, 0.9.3919 debug, ansible-core 2.21.6). |
| ryanlelek.logout | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957541, 0.9.3919 debug, ansible-core 2.21.6). |
| ryanlelek.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957543, 0.9.3919 debug, ansible-core 2.21.6). |
| ryanlelek.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957523, 0.9.3919 debug, ansible-core 2.21.6). |
| ryanlelek.packages | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957522, 0.9.3919 debug, ansible-core 2.21.6). |
| ryanlelek.providers | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957540, 0.9.3919 debug, ansible-core 2.21.6). |
| saucelabs-ansible.pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957567, 0.9.3919 debug, ansible-core 2.21.6). |
| shrikeh-ansible-roles.facl | ✅ Clean (ubuntu, round29957517, 0.9.3919 debug, ansible-core 2.21.6). |
| sorrowless.apprise | ✅ Clean (rocky, round29957556, 0.9.3919 debug, ansible-core 2.21.6). |
| sorrowless.ssh_trust | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957539, 0.9.3919 debug, ansible-core 2.21.6). |
| ssachtleben.apache-mcrypt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957524, 0.9.3919 debug, ansible-core 2.21.6). |
| stevenharradine.locale | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957579, 0.9.3919 debug, ansible-core 2.21.6). |
| thorian93.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957489, 0.9.3919 debug, ansible-core 2.21.6). |
| trfore.jsvc | ✅ Clean (rocky, round29957518, 0.9.3919 debug, ansible-core 2.21.6). |
| ussrlongbow.virtualbox | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957542, 0.9.3919 debug, ansible-core 2.21.6). |
| webbylab.common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957554, 0.9.3919 debug, ansible-core 2.21.6). |
| wf72.systemd_timesyncd | ✅ Clean (ubuntu, round29957581, 0.9.3919 debug, ansible-core 2.21.6). |
| 030.ansible_ssllabs_scan | ✅ Clean (ubuntu, round29957764, 0.9.3921 debug, ansible-core 2.21.6). |
| AlbanAndrieu.jmeter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957810, 0.9.3921 debug, ansible-core 2.21.6). |
| Aplyca.AppProvision | ✅ Clean (ubuntu, round29957742, 0.9.3921 debug, ansible-core 2.21.6). |
| CSCfi.hp-firmware-upgrade | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957788, 0.9.3921 debug, ansible-core 2.21.6). |
| Linaro.erp-get-build | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957792, 0.9.3921 debug, ansible-core 2.21.6). |
| Linaro.erp-run-test-suite | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957825, 0.9.3921 debug, ansible-core 2.21.6). |
| Linaro.mr-provisioner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957820, 0.9.3921 debug, ansible-core 2.21.6). |
| Oefenweb.rc_local | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957789, 0.9.3921 debug, ansible-core 2.21.6). |
| Rheinwerk.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957765, 0.9.3921 debug, ansible-core 2.21.6). |
| Rheinwerk.tomcat_server | ✅ Clean (ubuntu, round29957760, 0.9.3921 debug, ansible-core 2.21.6). |
| adfinis.icinga2_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960047, 0.9.3954 debug, ansible-core 2.21.6). |
| aem_design.aem_license | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957781, 0.9.3921 debug, ansible-core 2.21.6). |
| alvistack.skopeo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957816, 0.9.3921 debug, ansible-core 2.21.6). |
| andock-ci.build | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957740, 0.9.3921 debug, ansible-core 2.21.6). |
| andrelohmann.terraform | ✅ Clean (ubuntu, round29957774, 0.9.3921 debug, ansible-core 2.21.6). |
| andrewrothstein.emacs-build | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957751, 0.9.3921 debug, ansible-core 2.21.6). |
| andrewrothstein.flannel-cluster | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957738, 0.9.3921 debug, ansible-core 2.21.6). |
| andrewrothstein.hugo | ✅ Clean (rocky, round29957743, 0.9.3921 debug, ansible-core 2.21.6). |
| andyceo.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957783, 0.9.3921 debug, ansible-core 2.21.6). |
| azavea.golang | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957780, 0.9.3921 debug, ansible-core 2.21.6). |
| azavea.mapnik | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957748, 0.9.3921 debug, ansible-core 2.21.6). |
| bartdorlandt.starship | ✅ Clean (rocky, round29957795, 0.9.3921 debug, ansible-core 2.21.6). |
| bassinator.mosquitto | ✅ Clean (ubuntu, round29957770, 0.9.3921 debug, ansible-core 2.21.6). |
| bastiaanvanassche.s3fs-fuse | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957811, 0.9.3921 debug, ansible-core 2.21.6). |
| bilalcaliskan.kafka_exporter | ✅ Clean (ubuntu, round29957732, 0.9.3921 debug, ansible-core 2.21.6). |
| bingo_soft.php_versions | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957821, 0.9.3921 debug, ansible-core 2.21.6). |
| bmeme.percona_server | ✅ Clean (rocky, round29957733, 0.9.3921 debug, ansible-core 2.21.6). |
| clickfreak.fluentd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957747, 0.9.3921 debug, ansible-core 2.21.6). |
| ctorgalson.releases | ✅ Clean (ubuntu, round29957782, 0.9.3921 debug, ansible-core 2.21.6). |
| darexsu.mongodb | ✅ Clean (ubuntu, round29957818, 0.9.3921 debug, ansible-core 2.21.6). |
| dockpack.base_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957817, 0.9.3921 debug, ansible-core 2.21.6). |
| dockpack.base_git | ✅ Clean (rocky, round29957803, 0.9.3921 debug, ansible-core 2.21.6). |
| enix.beats | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957813, 0.9.3921 debug, ansible-core 2.21.6). |
| entercloudsuite.ansible_php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957785, 0.9.3921 debug, ansible-core 2.21.6). |
| escalate.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957809, 0.9.3921 debug, ansible-core 2.21.6). |
| fradee.mailcatcher | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957737, 0.9.3921 debug, ansible-core 2.21.6). |
| gotansible.runit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957759, 0.9.3921 debug, ansible-core 2.21.6). |
| groks.systemd-journal | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957756, 0.9.3921 debug, ansible-core 2.21.6). |
| hpcloud-mon.percona | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957793, 0.9.3921 debug, ansible-core 2.21.6). |
| incubateurpe.containerd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957815, 0.9.3921 debug, ansible-core 2.21.6). |
| incubateurpe.crio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957790, 0.9.3921 debug, ansible-core 2.21.6). |
| incubateurpe.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957755, 0.9.3921 debug, ansible-core 2.21.6). |
| infOpen.git | ✅ Clean (rocky, round29957775, 0.9.3921 debug, ansible-core 2.21.6). |
| istvano.kustomize | ✅ Clean (rocky, round29957823, 0.9.3921 debug, ansible-core 2.21.6). |
| ivansible.cert_base | ✅ Clean (ubuntu, round29957778, 0.9.3921 debug, ansible-core 2.21.6). |
| jahrik.alacritty | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957761, 0.9.3921 debug, ansible-core 2.21.6). |
| jetune.groovy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957808, 0.9.3921 debug, ansible-core 2.21.6). |
| jprltsnz.netdata | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957763, 0.9.3921 debug, ansible-core 2.21.6). |
| jriguera.dnsmasq | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957745, 0.9.3921 debug, ansible-core 2.21.6). |
| jtyr.ansible_docker_swarm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957768, 0.9.3921 debug, ansible-core 2.21.6). |
| juju4.adduser | ✅ Clean (rocky, round29957731, 0.9.3921 debug, ansible-core 2.21.6). |
| kagux.silversearcher_ag | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957753, 0.9.3921 debug, ansible-core 2.21.6). |
| kbrebanov.easy_rsa | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957754, 0.9.3921 debug, ansible-core 2.21.6). |
| kbrebanov.git | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957797, 0.9.3921 debug, ansible-core 2.21.6). |
| kbrebanov.rundeck | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957769, 0.9.3921 debug, ansible-core 2.21.6). |
| kliwniloc.borgbackup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957757, 0.9.3921 debug, ansible-core 2.21.6). |
| lciolecki.structure | ✅ Clean (ubuntu, round29957776, 0.9.3921 debug, ansible-core 2.21.6). |
| lotusnoir.system_repo_epel | ✅ Clean (ubuntu, round29957758, 0.9.3921 debug, ansible-core 2.21.6). |
| lucascbeyeler.baseline | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957814, 0.9.3921 debug, ansible-core 2.21.6). |
| marcusianlevine.nginx-container | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957826, 0.9.3921 debug, ansible-core 2.21.6). |
| marvel-nccr.quantum_mobile_customizations | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957766, 0.9.3921 debug, ansible-core 2.21.6). |
| memiah.mysql-s3-backup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957791, 0.9.3921 debug, ansible-core 2.21.6). |
| mmannerm.bash_it | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957744, 0.9.3921 debug, ansible-core 2.21.6). |
| mrlesmithjr.timezone | ✅ Clean (ubuntu, round29957824, 0.9.3921 debug, ansible-core 2.21.6). |
| mrlesmithjr.users | ✅ Clean (rocky, round29957773, 0.9.3921 debug, ansible-core 2.21.6). |
| mtangaro.vault_secrets | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957812, 0.9.3921 debug, ansible-core 2.21.6). |
| mtlynch.storj | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957819, 0.9.3921 debug, ansible-core 2.21.6). |
| n0emis.bigbluebutton | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957739, 0.9.3921 debug, ansible-core 2.21.6). |
| naftulikay.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957822, 0.9.3921 debug, ansible-core 2.21.6). |
| naftulikay.packer | ✅ Clean (rocky, round29957767, 0.9.3921 debug, ansible-core 2.21.6). |
| noobient.github_release | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964574, 0.9.4018 debug, ansible-core 2.21.6). |
| notthebee.ubuntu_autoinstall | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957802, 0.9.3921 debug, ansible-core 2.21.6). |
| nvjacobo.snowflake | ✅ Clean (ubuntu, round29957762, 0.9.3921 debug, ansible-core 2.21.6). |
| officel.httpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957801, 0.9.3921 debug, ansible-core 2.21.6). |
| opsta.docker_compose | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957779, 0.9.3921 debug, ansible-core 2.21.6). |
| opsta.host_preparation | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958025, 0.9.3927 debug, ansible-core 2.21.6). |
| osx_provisioner.jumpcloud | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957794, 0.9.3921 debug, ansible-core 2.21.6). |
| practical-ansible.nginx_project | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957798, 0.9.3921 debug, ansible-core 2.21.6). |
| redbeard28.python3_apt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957777, 0.9.3921 debug, ansible-core 2.21.6). |
| redhat-nfvpe.vm-spinup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957771, 0.9.3921 debug, ansible-core 2.21.6). |
| redirectionio.agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957787, 0.9.3921 debug, ansible-core 2.21.6). |
| robertdebock.qemu | ✅ Clean (ubuntu, round29957786, 0.9.3921 debug, ansible-core 2.21.6). |
| robertdebock.tune2fs | ✅ Clean (rocky, round29957827, 0.9.3921 debug, ansible-core 2.21.6). |
| rolehippie.modprobe | ✅ Clean (ubuntu, round29957806, 0.9.3921 debug, ansible-core 2.21.6). |
| rolehippie.sudo | ✅ Clean (ubuntu, round29957750, 0.9.3921 debug, ansible-core 2.21.6). |
| sleepy-nols.jellyfin | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957736, 0.9.3921 debug, ansible-core 2.21.6). |
| sorrowless.rsnapshot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957734, 0.9.3921 debug, ansible-core 2.21.6). |
| suhlig.caddy_file_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957807, 0.9.3921 debug, ansible-core 2.21.6). |
| thulium_drake.yum_repository | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957741, 0.9.3921 debug, ansible-core 2.21.6). |
| tomhesse.traefik | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958174, 0.9.3931 debug, ansible-core 2.21.6). |
| tyhal.cuda | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957746, 0.9.3921 debug, ansible-core 2.21.6). |
| veselahouba.nginx | ✅ Clean (ubuntu, round29957804, 0.9.3921 debug, ansible-core 2.21.6). |
| vpeltot.beanstalkd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957796, 0.9.3921 debug, ansible-core 2.21.6). |
| webarchitect609.php_versions | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957799, 0.9.3921 debug, ansible-core 2.21.6). |
| webbylab.sources | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957800, 0.9.3921 debug, ansible-core 2.21.6). |
| wunzeco.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29957752, 0.9.3921 debug, ansible-core 2.21.6). |
| wunzeco.kapacitor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29957749, 0.9.3921 debug, ansible-core 2.21.6). |
| Bessonov.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958055, 0.9.3927 debug, ansible-core 2.21.6). |
| CSCfi.nrpe | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958040, 0.9.3927 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.jupyterhub | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958111, 0.9.3927 debug, ansible-core 2.21.6). |
| Dalee.bootstrap-docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958074, 0.9.3927 debug, ansible-core 2.21.6). |
| ElaoInfra.cron | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958052, 0.9.3927 debug, ansible-core 2.21.6). |
| ElaoInfra.ohmyzsh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958116, 0.9.3927 debug, ansible-core 2.21.6). |
| ISU-Ansible.chrony | ✅ Clean (rocky, round29958048, 0.9.3927 debug, ansible-core 2.21.6). |
| NINEJKH.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958120, 0.9.3927 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel10_hipaa | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958035, 0.9.3927 debug, ansible-core 2.21.6). |
| Temelio.account_management | ✅ Clean (rocky, round29958046, 0.9.3927 debug, ansible-core 2.21.6). |
| abessifi.weblogic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958054, 0.9.3927 debug, ansible-core 2.21.6). |
| aleemladha_wazuh_server_install | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29959122, 0.9.3945 debug, ansible-core 2.21.6). |
| amida-tech.duo-ssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958034, 0.9.3927 debug, ansible-core 2.21.6). |
| amtega.apache | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958363, 0.9.3937 debug, ansible-core 2.21.6). |
| amtega.win_dns_records | ✅ Clean (ubuntu, round29958049, 0.9.3927 debug, ansible-core 2.21.6). |
| andrelohmann.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958062, 0.9.3927 debug, ansible-core 2.21.6). |
| andrewrothstein.bosh | ✅ Clean (rocky, round29958098, 0.9.3927 debug, ansible-core 2.21.6). |
| andrewrothstein.credhub | ✅ Clean (ubuntu, round29958119, 0.9.3927 debug, ansible-core 2.21.6). |
| andrewrothstein.dive | ✅ Clean (ubuntu, round29958033, 0.9.3927 debug, ansible-core 2.21.6). |
| andrewrothstein.grabssh | ✅ Clean (rocky, round29958080, 0.9.3927 debug, ansible-core 2.21.6). |
| anmolnagpal.ansible_role_mount_efs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958051, 0.9.3927 debug, ansible-core 2.21.6). |
| ansible-city.users_and_groups | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958058, 0.9.3927 debug, ansible-core 2.21.6). |
| ansibleguy.sw_zabbix_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958056, 0.9.3927 debug, ansible-core 2.21.6). |
| arolfes.graalvm | ✅ Clean (ubuntu, round29958071, 0.9.3927 debug, ansible-core 2.21.6). |
| baztian.jetbrains_toolbox | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958176, 0.9.3931 debug, ansible-core 2.21.6). |
| bodsch.dnsmasq | ✅ Clean (ubuntu, round29958097, 0.9.3927 debug, ansible-core 2.21.6). |
| brentwg.visual-studio-code | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958089, 0.9.3927 debug, ansible-core 2.21.6). |
| charliemaiors.shinobi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958118, 0.9.3927 debug, ansible-core 2.21.6). |
| cimnine.jitsi_meet | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958099, 0.9.3927 debug, ansible-core 2.21.6). |
| darexsu.elk | ✅ Clean (rocky, round29958042, 0.9.3927 debug, ansible-core 2.21.6). |
| devjatkin.sphinx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958041, 0.9.3927 debug, ansible-core 2.21.6). |
| dockpack.base_common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958030, 0.9.3927 debug, ansible-core 2.21.6). |
| ecadlabs.tezos_node | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958077, 0.9.3927 debug, ansible-core 2.21.6). |
| enix.ucarp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958069, 0.9.3927 debug, ansible-core 2.21.6). |
| escalate.coredns | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958067, 0.9.3927 debug, ansible-core 2.21.6). |
| escalate.traefik | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958047, 0.9.3927 debug, ansible-core 2.21.6). |
| exphost.mysql_content | ✅ Clean (rocky, round29958072, 0.9.3927 debug, ansible-core 2.21.6). |
| fabianmet.sudo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958122, 0.9.3927 debug, ansible-core 2.21.6). |
| fkautz.docker-install | ✅ Clean (rocky, round29958044, 0.9.3927 debug, ansible-core 2.21.6). |
| geometrylabs.polkadot_truth | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958037, 0.9.3927 debug, ansible-core 2.21.6). |
| geometrylabs.polkadot_validator | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958032, 0.9.3927 debug, ansible-core 2.21.6). |
| ggiinnoo.epel_repo | ✅ Clean (ubuntu, round29958085, 0.9.3927 debug, ansible-core 2.21.6). |
| gikeymarcia.neovim | ✅ Clean (rocky, round29958078, 0.9.3927 debug, ansible-core 2.21.6). |
| hpcloud-mon.monasca-agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958091, 0.9.3927 debug, ansible-core 2.21.6). |
| hpcloud-mon.monasca-api | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958115, 0.9.3927 debug, ansible-core 2.21.6). |
| hpcloud-mon.monasca-schema | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958108, 0.9.3927 debug, ansible-core 2.21.6). |
| hpcloud-mon.storm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958081, 0.9.3927 debug, ansible-core 2.21.6). |
| hurricanehrndz.fnm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958029, 0.9.3927 debug, ansible-core 2.21.6). |
| hybridadmin.strongswan | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958105, 0.9.3927 debug, ansible-core 2.21.6). |
| iamenr0s.ansible_role_firewalld | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958092, 0.9.3927 debug, ansible-core 2.21.6). |
| idealista.exiv2-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958086, 0.9.3927 debug, ansible-core 2.21.6). |
| jaredledvina.sensu_go_ansible | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965090, 0.9.4026 debug, ansible-core 2.21.6). |
| kbrebanov.selinux | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958087, 0.9.3927 debug, ansible-core 2.21.6). |
| kravietz.hostapd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958039, 0.9.3927 debug, ansible-core 2.21.6). |
| kyxap1.kafka_exporter | ✅ Clean (rocky, round29958068, 0.9.3927 debug, ansible-core 2.21.6). |
| l3d.etebase | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958093, 0.9.3927 debug, ansible-core 2.21.6). |
| lean_delivery.solr_hybris_config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958028, 0.9.3927 debug, ansible-core 2.21.6). |
| leifmadsen.kibana-4 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958064, 0.9.3927 debug, ansible-core 2.21.6). |
| librato.librato | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958114, 0.9.3927 debug, ansible-core 2.21.6). |
| libyanspider.collectd_ansible_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958117, 0.9.3927 debug, ansible-core 2.21.6). |
| libyanspider.graylog_sidecar_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958106, 0.9.3927 debug, ansible-core 2.21.6). |
| libyanspider.opsview_agent_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958102, 0.9.3927 debug, ansible-core 2.21.6). |
| libyanspider.snmpd_role | ✅ Clean (ubuntu, round29958107, 0.9.3927 debug, ansible-core 2.21.6). |
| libyanspider.suricata_ansible_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958103, 0.9.3927 debug, ansible-core 2.21.6). |
| libyanspider.zabbix_agent_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958096, 0.9.3927 debug, ansible-core 2.21.6). |
| lukapetrovic-git.ubuntu_patch | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958175, 0.9.3931 debug, ansible-core 2.21.6). |
| marcusianlevine.django-container | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958084, 0.9.3927 debug, ansible-core 2.21.6). |
| mikecher.ansible_prometheus_ssl_exporter | ✅ Clean (ubuntu, round29958075, 0.9.3927 debug, ansible-core 2.21.6). |
| mirasrael.pyenv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958061, 0.9.3927 debug, ansible-core 2.21.6). |
| mrlesmithjr.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958104, 0.9.3927 debug, ansible-core 2.21.6). |
| ontic.fonts | ✅ Clean (ubuntu, round29958101, 0.9.3927 debug, ansible-core 2.21.6). |
| opsta.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958053, 0.9.3927 debug, ansible-core 2.21.6). |
| opsta.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958100, 0.9.3927 debug, ansible-core 2.21.6). |
| panchal_yash.percona_xtradb_cluster_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958060, 0.9.3927 debug, ansible-core 2.21.6). |
| paulfantom.rpi_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958110, 0.9.3927 debug, ansible-core 2.21.6). |
| pkorobeinikov.php | ✅ Clean (rocky, round29958036, 0.9.3927 debug, ansible-core 2.21.6). |
| practical-ansible.nginx_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958066, 0.9.3927 debug, ansible-core 2.21.6). |
| raffienficiaud.ansible_atlassian_bambooagent_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958095, 0.9.3927 debug, ansible-core 2.21.6). |
| repleo.aliases | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958094, 0.9.3927 debug, ansible-core 2.21.6). |
| rm-software.python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958063, 0.9.3927 debug, ansible-core 2.21.6). |
| robertdebock.bareos_dir | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958076, 0.9.3927 debug, ansible-core 2.21.6). |
| robertdebock.packer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958121, 0.9.3927 debug, ansible-core 2.21.6). |
| roles-ansible.etebase | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958090, 0.9.3927 debug, ansible-core 2.21.6). |
| ryanolson.nvidia-docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958082, 0.9.3927 debug, ansible-core 2.21.6). |
| ryanrennoir.inah_module | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958088, 0.9.3927 debug, ansible-core 2.21.6). |
| stafwag.package_update | ✅ Clean (rocky, round29958112, 0.9.3927 debug, ansible-core 2.21.6). |
| t2d.ssh_known_hosts | ✅ Clean (ubuntu, round29958031, 0.9.3927 debug, ansible-core 2.21.6). |
| tcosta84.yum | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958057, 0.9.3927 debug, ansible-core 2.21.6). |
| trombik.pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958079, 0.9.3927 debug, ansible-core 2.21.6). |
| vbotka.doctl | ✅ Clean (rocky, round29958050, 0.9.3927 debug, ansible-core 2.21.6). |
| vbotka.linux_postinstall | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958038, 0.9.3927 debug, ansible-core 2.21.6). |
| vitopn.sumocollector | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958059, 0.9.3927 debug, ansible-core 2.21.6). |
| volker-raschek.gitea_runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958113, 0.9.3927 debug, ansible-core 2.21.6). |
| wunzeco.jenkins-extra | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958045, 0.9.3927 debug, ansible-core 2.21.6). |
| ypsman.systemd_mounts | ✅ Clean (ubuntu, round29958073, 0.9.3927 debug, ansible-core 2.21.6). |
| 1davidmichael.ansible-role-nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958219, 0.9.3931 debug, ansible-core 2.21.6). |
| 5KYDEV0P5.skydevops-mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958233, 0.9.3931 debug, ansible-core 2.21.6). |
| ANXS.logwatch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958238, 0.9.3931 debug, ansible-core 2.21.6). |
| ANXS.openssh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958229, 0.9.3931 debug, ansible-core 2.21.6). |
| ElaoInfra.redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958232, 0.9.3931 debug, ansible-core 2.21.6). |
| Mayeu.sensu | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958243, 0.9.3931 debug, ansible-core 2.21.6). |
| adfinis.icinga2_master | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958250, 0.9.3931 debug, ansible-core 2.21.6). |
| adrianjuhl.maven | ✅ Clean (ubuntu, round29958191, 0.9.3931 debug, ansible-core 2.21.6). |
| aminvakil.httpd_initial | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958242, 0.9.3931 debug, ansible-core 2.21.6). |
| amtega.tcpwrappers | ✅ Clean (rocky, round29958182, 0.9.3931 debug, ansible-core 2.21.6). |
| andock-ci.fin | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958364, 0.9.3937 debug, ansible-core 2.21.6). |
| andrelohmann.elasticstack | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958269, 0.9.3931 debug, ansible-core 2.21.6). |
| andrelohmann.vagrant_centos_defaults | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958177, 0.9.3931 debug, ansible-core 2.21.6). |
| andrewrothstein.buf | ✅ Clean (rocky, round29958214, 0.9.3931 debug, ansible-core 2.21.6). |
| andrewrothstein.confd | ✅ Clean (ubuntu, round29958223, 0.9.3931 debug, ansible-core 2.21.6). |
| andrewrothstein.uaa | ✅ Clean (ubuntu, round29958201, 0.9.3931 debug, ansible-core 2.21.6). |
| ansible-lockdown.ubuntu20_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958266, 0.9.3931 debug, ansible-core 2.21.6). |
| apkawa.cron | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958257, 0.9.3931 debug, ansible-core 2.21.6). |
| ayltai.adoptopenjdk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958261, 0.9.3931 debug, ansible-core 2.21.6). |
| bcook254.vaultwarden | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958179, 0.9.3931 debug, ansible-core 2.21.6). |
| c0ntax.wiremock | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958234, 0.9.3931 debug, ansible-core 2.21.6). |
| chris1984.owncloud_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958510, 0.9.3939 debug, ansible-core 2.21.6). |
| coopdevs.nginx_modsec3_crs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958197, 0.9.3931 debug, ansible-core 2.21.6). |
| cypreess.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958260, 0.9.3931 debug, ansible-core 2.21.6). |
| darexsu.molecule | ✅ Clean (ubuntu, round29958185, 0.9.3931 debug, ansible-core 2.21.6). |
| davidalger.php_cachetool | ✅ Clean (rocky, round29958226, 0.9.3931 debug, ansible-core 2.21.6). |
| debops-contrib.apparmor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958235, 0.9.3931 debug, ansible-core 2.21.6). |
| entanet_devops.logging | ✅ Clean (ubuntu, round29958225, 0.9.3931 debug, ansible-core 2.21.6). |
| escalate.cmdline | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958183, 0.9.3931 debug, ansible-core 2.21.6). |
| escalate.smb_mount | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958230, 0.9.3931 debug, ansible-core 2.21.6). |
| ezamriy.local-cl-mirror | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958244, 0.9.3931 debug, ansible-core 2.21.6). |
| f500.php7 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958256, 0.9.3931 debug, ansible-core 2.21.6). |
| finwevi.ansible_sachet | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958199, 0.9.3931 debug, ansible-core 2.21.6). |
| fourforbusiness.dev-lnmp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958239, 0.9.3931 debug, ansible-core 2.21.6). |
| gabops.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958253, 0.9.3931 debug, ansible-core 2.21.6). |
| geerlingguy.fathom | ✅ Clean (rocky, round29958254, 0.9.3931 debug, ansible-core 2.21.6). |
| hadrienpatte.my_shell | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958200, 0.9.3931 debug, ansible-core 2.21.6). |
| hadrienpatte.stepmania | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958509, 0.9.3939 debug, ansible-core 2.21.6). |
| hadrienpatte.subsonic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958224, 0.9.3931 debug, ansible-core 2.21.6). |
| hax0rbana_adam.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964694, 0.9.4021 debug, ansible-core 2.21.6). |
| hmmbug.grafana2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958202, 0.9.3931 debug, ansible-core 2.21.6). |
| hpcloud-mon.monasca-notification | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958194, 0.9.3931 debug, ansible-core 2.21.6). |
| hpcloud-mon.monasca-persister | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958186, 0.9.3931 debug, ansible-core 2.21.6). |
| hpcloud-mon.monasca-thresh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958215, 0.9.3931 debug, ansible-core 2.21.6). |
| idealista.prometheus_redis_exporter-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958259, 0.9.3931 debug, ansible-core 2.21.6). |
| indigo-dc.hadoop | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958267, 0.9.3931 debug, ansible-core 2.21.6). |
| indigo-dc.indigovr | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958237, 0.9.3931 debug, ansible-core 2.21.6). |
| infra_monkey.root_ca | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958258, 0.9.3931 debug, ansible-core 2.21.6). |
| ivansible.backup_base | ✅ Clean (rocky, round29958268, 0.9.3931 debug, ansible-core 2.21.6). |
| javiergayala.security_server_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958245, 0.9.3931 debug, ansible-core 2.21.6). |
| jeremyplichtafc.ansible_hesiod | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958207, 0.9.3931 debug, ansible-core 2.21.6). |
| kbrebanov.kapacitor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958196, 0.9.3931 debug, ansible-core 2.21.6). |
| kilip.ssh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958231, 0.9.3931 debug, ansible-core 2.21.6). |
| kravietz.wpa_supplicant | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958193, 0.9.3931 debug, ansible-core 2.21.6). |
| lifeofguenter.java | ✅ Clean (ubuntu, round29958241, 0.9.3931 debug, ansible-core 2.21.6). |
| lkiesow.apt_autoupdate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958184, 0.9.3931 debug, ansible-core 2.21.6). |
| lmickh.data-disks | ✅ Clean (rocky, round29958192, 0.9.3931 debug, ansible-core 2.21.6). |
| manala.sensu_go | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958251, 0.9.3931 debug, ansible-core 2.21.6). |
| marvel-nccr.aiidalab | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958265, 0.9.3931 debug, ansible-core 2.21.6). |
| matic-insurance.docker-postgres | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958189, 0.9.3931 debug, ansible-core 2.21.6). |
| mazgi.onepassword_cli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958270, 0.9.3931 debug, ansible-core 2.21.6). |
| mglaman.wp-cli | ✅ Clean (rocky, round29958252, 0.9.3931 debug, ansible-core 2.21.6). |
| mila.cvmfs | ✅ Clean (rocky, round29958220, 0.9.3931 debug, ansible-core 2.21.6). |
| mivok.sudo | ✅ Clean (ubuntu, round29958211, 0.9.3931 debug, ansible-core 2.21.6). |
| mk-ansible-roles.saphana-deploy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958262, 0.9.3931 debug, ansible-core 2.21.6). |
| mrLarbi.dns-bind | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958208, 0.9.3931 debug, ansible-core 2.21.6). |
| mrlesmithjr.ansible-openvswitch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958212, 0.9.3931 debug, ansible-core 2.21.6). |
| mrlesmithjr.motd | ✅ Clean (rocky, round29958180, 0.9.3931 debug, ansible-core 2.21.6). |
| mrlesmithjr.openldap | ✅ Clean (rocky, round29958190, 0.9.3931 debug, ansible-core 2.21.6). |
| mrlesmithjr.unbound | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958205, 0.9.3931 debug, ansible-core 2.21.6). |
| mullholland.users | ✅ Clean (ubuntu, round29958255, 0.9.3931 debug, ansible-core 2.21.6). |
| nephelaiio.debian_installer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958221, 0.9.3931 debug, ansible-core 2.21.6). |
| ontic.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958247, 0.9.3931 debug, ansible-core 2.21.6). |
| opsta.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958210, 0.9.3931 debug, ansible-core 2.21.6). |
| opsta.mongodb | ✅ Clean (rocky, round29958248, 0.9.3931 debug, ansible-core 2.21.6). |
| opsta.sonarqube | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958217, 0.9.3931 debug, ansible-core 2.21.6). |
| redbeard28.devtools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958216, 0.9.3931 debug, ansible-core 2.21.6). |
| redbeard28.diagtools | ✅ Clean (ubuntu, round29958209, 0.9.3931 debug, ansible-core 2.21.6). |
| redbeard28.sudo | ✅ Clean (rocky, round29958178, 0.9.3931 debug, ansible-core 2.21.6). |
| redbeard28.terraform | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958195, 0.9.3931 debug, ansible-core 2.21.6). |
| sbaerlocher.redis | ✅ Clean (ubuntu, round29958249, 0.9.3931 debug, ansible-core 2.21.6). |
| steamulo.restic | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959420, 0.9.3949 debug, ansible-core 2.21.6). |
| steinbrueckri.ansible_role_tenable_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958181, 0.9.3931 debug, ansible-core 2.21.6). |
| thulium_drake.k8s | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958222, 0.9.3931 debug, ansible-core 2.21.6). |
| tommarshall.Lynis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958246, 0.9.3931 debug, ansible-core 2.21.6). |
| trombik.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958227, 0.9.3931 debug, ansible-core 2.21.6). |
| vmware.ovftool | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958365, 0.9.3937 debug, ansible-core 2.21.6). |
| webbylab.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958188, 0.9.3931 debug, ansible-core 2.21.6). |
| wunzeco.chronograf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958263, 0.9.3931 debug, ansible-core 2.21.6). |
| wunzeco.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958206, 0.9.3931 debug, ansible-core 2.21.6). |
| wunzeco.postfix | ✅ Clean (rocky, round29958264, 0.9.3931 debug, ansible-core 2.21.6). |
| wunzeco.terraform | ✅ Clean (rocky, round29958198, 0.9.3931 debug, ansible-core 2.21.6). |
| xanmanning.controller | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958236, 0.9.3931 debug, ansible-core 2.21.6). |
| zorlin.haproxy | ✅ Clean (rocky, round29958240, 0.9.3931 debug, ansible-core 2.21.6). |
| 2infinite.yum-update | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958367, 0.9.3937 debug, ansible-core 2.21.6). |
| AerisCloud.consul-service | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958381, 0.9.3937 debug, ansible-core 2.21.6). |
| Akman.ioncube_loader | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960048, 0.9.3954 debug, ansible-core 2.21.6). |
| ElaoInfra.zsh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958399, 0.9.3937 debug, ansible-core 2.21.6). |
| FloeDesignTechnologies.php-cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958383, 0.9.3937 debug, ansible-core 2.21.6). |
| HauptJ.openresty | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958374, 0.9.3937 debug, ansible-core 2.21.6). |
| Maarc.rh-jboss-common | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958369, 0.9.3937 debug, ansible-core 2.21.6). |
| Mohitsharma44.nfs-client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958408, 0.9.3937 debug, ansible-core 2.21.6). |
| OphidiaBigData.ophidia-cluster | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958417, 0.9.3937 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel7_hipaa | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958462, 0.9.3937 debug, ansible-core 2.21.6). |
| RedHatOfficial_rhel8_hipaa | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29959123, 0.9.3945 debug, ansible-core 2.21.6). |
| Stouts.locale | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958377, 0.9.3937 debug, ansible-core 2.21.6). |
| XavierCanadas.firecracker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958439, 0.9.3937 debug, ansible-core 2.21.6). |
| adamsbytes.ovhbastion | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958378, 0.9.3937 debug, ansible-core 2.21.6). |
| adfinis.graphite | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958420, 0.9.3937 debug, ansible-core 2.21.6). |
| alexbarcelo.loki | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958401, 0.9.3937 debug, ansible-core 2.21.6). |
| andrelohmann.beats | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958389, 0.9.3937 debug, ansible-core 2.21.6). |
| andrewrothstein.concourse | ✅ Clean (ubuntu, round29958447, 0.9.3937 debug, ansible-core 2.21.6). |
| andrewrothstein.elasticsearch | ✅ Clean (ubuntu, round29958419, 0.9.3937 debug, ansible-core 2.21.6). |
| andrewrothstein.gcloud | ✅ Clean (ubuntu, round29959124, 0.9.3945 debug, ansible-core 2.21.6). |
| andrewrothstein.kubesec | ✅ Clean (rocky, round29958426, 0.9.3937 debug, ansible-core 2.21.6). |
| angrox.centos-updates | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958435, 0.9.3937 debug, ansible-core 2.21.6). |
| azavea.celery | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958405, 0.9.3937 debug, ansible-core 2.21.6). |
| bassinator.simplehttp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958449, 0.9.3937 debug, ansible-core 2.21.6). |
| chadek.ufw | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958398, 0.9.3937 debug, ansible-core 2.21.6). |
| chubchubsancho.pi_hole | ✅ Clean (rocky, round29958436, 0.9.3937 debug, ansible-core 2.21.6). |
| dottgonzo_ansible_ubuntu_uk8s | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29958459, 0.9.3937 debug, ansible-core 2.21.6). |
| dzangolab.awscli2 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958455, 0.9.3937 debug, ansible-core 2.21.6). |
| escalate.loki | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958366, 0.9.3937 debug, ansible-core 2.21.6). |
| escalate.promtail | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958375, 0.9.3937 debug, ansible-core 2.21.6). |
| esolitos.chrome_headless | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958376, 0.9.3937 debug, ansible-core 2.21.6). |
| ezamriy.toggle-yum-plugin | ✅ Clean (ubuntu, round29958385, 0.9.3937 debug, ansible-core 2.21.6). |
| f500.php | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958461, 0.9.3937 debug, ansible-core 2.21.6). |
| f5devcentral.register_dcd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958456, 0.9.3937 debug, ansible-core 2.21.6). |
| fiaasco.chrony | ✅ Clean (rocky, round29958390, 0.9.3937 debug, ansible-core 2.21.6). |
| fiaasco.locale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958440, 0.9.3937 debug, ansible-core 2.21.6). |
| freehck.docker_registry | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958422, 0.9.3937 debug, ansible-core 2.21.6). |
| gbraad.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958386, 0.9.3937 debug, ansible-core 2.21.6). |
| gbraad.kubernetes-master | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958387, 0.9.3937 debug, ansible-core 2.21.6). |
| gbraad.kubernetes-node | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958428, 0.9.3937 debug, ansible-core 2.21.6). |
| geometrylabs.substrate_connect_envoy_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958379, 0.9.3937 debug, ansible-core 2.21.6). |
| gzm55.require_local_command | ✅ Clean (rocky, round29958412, 0.9.3937 debug, ansible-core 2.21.6). |
| hadrienpatte.base | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958432, 0.9.3937 debug, ansible-core 2.21.6). |
| hadrienpatte.grub | ✅ Clean (ubuntu, round29958425, 0.9.3937 debug, ansible-core 2.21.6). |
| hadrienpatte.sonarr | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958380, 0.9.3937 debug, ansible-core 2.21.6). |
| hpcloud-mon.monasca-keystone | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958392, 0.9.3937 debug, ansible-core 2.21.6). |
| huypn12.azure_devops_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958452, 0.9.3937 debug, ansible-core 2.21.6). |
| japm94.ansible_role_aws_inspector | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958448, 0.9.3937 debug, ansible-core 2.21.6). |
| jebovic.memcache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958396, 0.9.3937 debug, ansible-core 2.21.6). |
| jebovic.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958434, 0.9.3937 debug, ansible-core 2.21.6). |
| jebovic.ufw | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958444, 0.9.3937 debug, ansible-core 2.21.6). |
| jheimbach.apache_envvars | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958414, 0.9.3937 debug, ansible-core 2.21.6). |
| juju4.golang | ✅ Clean (ubuntu, round29958421, 0.9.3937 debug, ansible-core 2.21.6). |
| kaihei777.ansible_role_ipafont | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958393, 0.9.3937 debug, ansible-core 2.21.6). |
| kurron.block-device | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958458, 0.9.3937 debug, ansible-core 2.21.6). |
| lifeofguenter.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958418, 0.9.3937 debug, ansible-core 2.21.6). |
| loelkes.octoprint | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958457, 0.9.3937 debug, ansible-core 2.21.6). |
| marcusianlevine.cifs-mount | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958427, 0.9.3937 debug, ansible-core 2.21.6). |
| marvel-nccr.siesta | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958400, 0.9.3937 debug, ansible-core 2.21.6). |
| marvel-nccr.wannier90 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958438, 0.9.3937 debug, ansible-core 2.21.6). |
| marvel-nccr.yambo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958512, 0.9.3939 debug, ansible-core 2.21.6). |
| matic-insurance.hostname | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958409, 0.9.3937 debug, ansible-core 2.21.6). |
| micko920.role_createservice | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958411, 0.9.3937 debug, ansible-core 2.21.6). |
| micko920.role_java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958429, 0.9.3937 debug, ansible-core 2.21.6). |
| mrlesmithjr.redis | ✅ Clean (ubuntu, round29958441, 0.9.3937 debug, ansible-core 2.21.6). |
| mullholland.repository_rpmfusion | ✅ Clean (ubuntu, round29958391, 0.9.3937 debug, ansible-core 2.21.6). |
| naftulikay.vagrant-docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958407, 0.9.3937 debug, ansible-core 2.21.6). |
| newmen.rvm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958371, 0.9.3937 debug, ansible-core 2.21.6). |
| oasis_roles.jbosseap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958451, 0.9.3937 debug, ansible-core 2.21.6). |
| onaio.courier | ✅ Clean (ubuntu, round29958437, 0.9.3937 debug, ansible-core 2.21.6). |
| opsta.docker_machine | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958442, 0.9.3937 debug, ansible-core 2.21.6). |
| opsta.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958406, 0.9.3937 debug, ansible-core 2.21.6). |
| opsta.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958443, 0.9.3937 debug, ansible-core 2.21.6). |
| opsta.graylog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958388, 0.9.3937 debug, ansible-core 2.21.6). |
| pacifica.ansible_keycloak | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958415, 0.9.3937 debug, ansible-core 2.21.6). |
| rarrais.ros2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958382, 0.9.3937 debug, ansible-core 2.21.6). |
| realloc.tini | ✅ Clean (rocky, round29958430, 0.9.3937 debug, ansible-core 2.21.6). |
| redirectionio.apache_module | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958511, 0.9.3939 debug, ansible-core 2.21.6). |
| repleo.sudo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958450, 0.9.3937 debug, ansible-core 2.21.6). |
| robertdebock.facts | ✅ Clean (rocky, round29958384, 0.9.3937 debug, ansible-core 2.21.6). |
| robertdebock.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958373, 0.9.3937 debug, ansible-core 2.21.6). |
| robertdebock.powertop | ✅ Clean (rocky, round29958410, 0.9.3937 debug, ansible-core 2.21.6). |
| rolehippie.cfssl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958460, 0.9.3937 debug, ansible-core 2.21.6). |
| sakibmoon.fail2ban | ✅ Clean (rocky, round29958368, 0.9.3937 debug, ansible-core 2.21.6). |
| shaneboulden.fapolicyd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958413, 0.9.3937 debug, ansible-core 2.21.6). |
| siw36.ansible_steamcmd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958433, 0.9.3937 debug, ansible-core 2.21.6). |
| softasap.sa-publishing-kindlegen | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958424, 0.9.3937 debug, ansible-core 2.21.6). |
| tmiller02.neofetch | ✅ Clean (ubuntu, round29958423, 0.9.3937 debug, ansible-core 2.21.6). |
| tobias_richter.proxmox | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958416, 0.9.3937 debug, ansible-core 2.21.6). |
| tschifftner.datetime | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958395, 0.9.3937 debug, ansible-core 2.21.6). |
| tschifftner.modman | ✅ Clean (rocky, round29958402, 0.9.3937 debug, ansible-core 2.21.6). |
| usegalaxy_eu.cuda | ✅ Clean (ubuntu, round29958397, 0.9.3937 debug, ansible-core 2.21.6). |
| usegalaxy_eu.nvidia_container | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958454, 0.9.3937 debug, ansible-core 2.21.6). |
| vbotka.ansible_lib | ✅ Clean (ubuntu, round29958453, 0.9.3937 debug, ansible-core 2.21.6). |
| vmichel95.gosec | ✅ Clean (ubuntu, round29958403, 0.9.3937 debug, ansible-core 2.21.6). |
| xanmanning.kubectl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958446, 0.9.3937 debug, ansible-core 2.21.6). |
| zaxos.rkhunter-ansible-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958372, 0.9.3937 debug, ansible-core 2.21.6). |
| 030.ansible_firefox | ✅ Clean (ubuntu, round29958543, 0.9.3939 debug, ansible-core 2.21.6). |
| 6nsh.mysql_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958549, 0.9.3939 debug, ansible-core 2.21.6). |
| AlphaHydrae.multipass | ✅ Clean (ubuntu, round29958581, 0.9.3939 debug, ansible-core 2.21.6). |
| Amygos.nethserver_accounts_provider | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958576, 0.9.3939 debug, ansible-core 2.21.6). |
| Oefenweb.mariadb_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958552, 0.9.3939 debug, ansible-core 2.21.6). |
| Rheinwerk.apache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958522, 0.9.3939 debug, ansible-core 2.21.6). |
| STEAMULO.backupmanager | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958546, 0.9.3939 debug, ansible-core 2.21.6). |
| SimpliField.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958529, 0.9.3939 debug, ansible-core 2.21.6). |
| abednarik.mysqld-exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958587, 0.9.3939 debug, ansible-core 2.21.6). |
| adrianjuhl.jasypt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958574, 0.9.3939 debug, ansible-core 2.21.6). |
| aguamala.ansible_role_facts | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958515, 0.9.3939 debug, ansible-core 2.21.6). |
| aguamala.hostname | ✅ Clean (rocky, round29958602, 0.9.3939 debug, ansible-core 2.21.6). |
| almaops.ct_redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958582, 0.9.3939 debug, ansible-core 2.21.6). |
| alvistack.containernetworking_plugins | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958601, 0.9.3939 debug, ansible-core 2.21.6). |
| amaabca.loggly_tls | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958537, 0.9.3939 debug, ansible-core 2.21.6). |
| amtega.xinetd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958594, 0.9.3939 debug, ansible-core 2.21.6). |
| andrewrothstein.java-build-tools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958520, 0.9.3939 debug, ansible-core 2.21.6). |
| andrewrothstein.step | ✅ Clean (ubuntu, round29958517, 0.9.3939 debug, ansible-core 2.21.6). |
| ayltai.instrumentald | ✅ Clean (ubuntu, round29958545, 0.9.3939 debug, ansible-core 2.21.6). |
| ayltai.wp_cli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958564, 0.9.3939 debug, ansible-core 2.21.6). |
| azavea.mercurial | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958566, 0.9.3939 debug, ansible-core 2.21.6). |
| badsectorlabs.ludus_vulhub | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958558, 0.9.3939 debug, ansible-core 2.21.6). |
| beetboxvm.selenium | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958606, 0.9.3939 debug, ansible-core 2.21.6). |
| calvinbui.ansible_nfs_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958585, 0.9.3939 debug, ansible-core 2.21.6). |
| calvinbui.ansible_traefik | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958577, 0.9.3939 debug, ansible-core 2.21.6). |
| cans.package-install | ✅ Clean (ubuntu, round29958607, 0.9.3939 debug, ansible-core 2.21.6). |
| cdelgehier.XtraDB-Cluster | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958591, 0.9.3939 debug, ansible-core 2.21.6). |
| clouddrove.ansible_role_common | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958557, 0.9.3939 debug, ansible-core 2.21.6). |
| codecap.kubectl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958544, 0.9.3939 debug, ansible-core 2.21.6). |
| davidalger.multi_redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959127, 0.9.3945 debug, ansible-core 2.21.6). |
| dgnest.cloudflare | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958518, 0.9.3939 debug, ansible-core 2.21.6). |
| dmanto.plenv-and-carton | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958525, 0.9.3939 debug, ansible-core 2.21.6). |
| dockpack.base_maven | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958603, 0.9.3939 debug, ansible-core 2.21.6). |
| escalate.remote_backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958555, 0.9.3939 debug, ansible-core 2.21.6). |
| f500.mariadb55 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958553, 0.9.3939 debug, ansible-core 2.21.6). |
| freehck.gitlab_runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958573, 0.9.3939 debug, ansible-core 2.21.6). |
| gbraad.kubernetes-client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958531, 0.9.3939 debug, ansible-core 2.21.6). |
| hferreira23.vim | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958598, 0.9.3939 debug, ansible-core 2.21.6). |
| hpcloud-mon.monasca-ui | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958528, 0.9.3939 debug, ansible-core 2.21.6). |
| iancleary.caddy | ✅ Clean (ubuntu, round29958563, 0.9.3939 debug, ansible-core 2.21.6). |
| idealista.prom2teams_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958519, 0.9.3939 debug, ansible-core 2.21.6). |
| indexyz.cloudinit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958588, 0.9.3939 debug, ansible-core 2.21.6). |
| indigo-dc.htcondor_config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958584, 0.9.3939 debug, ansible-core 2.21.6). |
| j00bar.nginx-container | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958583, 0.9.3939 debug, ansible-core 2.21.6). |
| jahrik.polybar | ✅ Clean (rocky, round29958596, 0.9.3939 debug, ansible-core 2.21.6). |
| juju4.lxd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958538, 0.9.3939 debug, ansible-core 2.21.6). |
| l3d.dotfiles | ✅ Clean (ubuntu, round29958535, 0.9.3939 debug, ansible-core 2.21.6). |
| leanbit.netdata | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958571, 0.9.3939 debug, ansible-core 2.21.6). |
| levonet.sonarqube-scanner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958579, 0.9.3939 debug, ansible-core 2.21.6). |
| marvel-nccr.fleur | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958513, 0.9.3939 debug, ansible-core 2.21.6). |
| mina-alber.wireguard-ansible | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959421, 0.9.3949 debug, ansible-core 2.21.6). |
| mm0.ibm-websphere-mq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958539, 0.9.3939 debug, ansible-core 2.21.6). |
| mrlesmithjr.snort | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958542, 0.9.3939 debug, ansible-core 2.21.6). |
| mullholland.sysctl | ✅ Clean (rocky, round29958600, 0.9.3939 debug, ansible-core 2.21.6). |
| nephelaiio_i3 | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29959126, 0.9.3945 debug, ansible-core 2.21.6). |
| nephelaiio.vim | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965091, 0.9.4026 debug, ansible-core 2.21.6). |
| nkinder.keycloak | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958556, 0.9.3939 debug, ansible-core 2.21.6). |
| noobient.servicecheck | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958562, 0.9.3939 debug, ansible-core 2.21.6). |
| onaio.mailroom | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958532, 0.9.3939 debug, ansible-core 2.21.6). |
| ontic.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958536, 0.9.3939 debug, ansible-core 2.21.6). |
| ops-guru.godaddy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958578, 0.9.3939 debug, ansible-core 2.21.6). |
| opsta.automated_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958523, 0.9.3939 debug, ansible-core 2.21.6). |
| opsta.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958593, 0.9.3939 debug, ansible-core 2.21.6). |
| opsta.pdns_admin | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958521, 0.9.3939 debug, ansible-core 2.21.6). |
| opsta.redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958568, 0.9.3939 debug, ansible-core 2.21.6). |
| revenni.zabbix_agent2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958604, 0.9.3939 debug, ansible-core 2.21.6). |
| robertdebock.bareos_fd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958541, 0.9.3939 debug, ansible-core 2.21.6). |
| robertdebock.cve_2024_3094 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958554, 0.9.3939 debug, ansible-core 2.21.6). |
| robertdebock.umask | ✅ Clean (rocky, round29958608, 0.9.3939 debug, ansible-core 2.21.6). |
| robertdebock.zabbix_proxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958597, 0.9.3939 debug, ansible-core 2.21.6). |
| roles-ansible.i3wm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958572, 0.9.3939 debug, ansible-core 2.21.6). |
| sbaerlocher.yaourt | ✅ Clean (rocky, round29958592, 0.9.3939 debug, ansible-core 2.21.6). |
| sdarwin.nagios | ✅ Clean (ubuntu, round29958551, 0.9.3939 debug, ansible-core 2.21.6). |
| sh0shin.base_freebsd | ✅ Clean (ubuntu, round29958595, 0.9.3939 debug, ansible-core 2.21.6). |
| shhirose.locale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958550, 0.9.3939 debug, ansible-core 2.21.6). |
| shrikeh-ansible-roles.curl | ✅ Clean (rocky, round29958570, 0.9.3939 debug, ansible-core 2.21.6). |
| shrikeh-ansible-roles.papertrail-rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958565, 0.9.3939 debug, ansible-core 2.21.6). |
| softasap.sa-vnc-remote-desktop | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958524, 0.9.3939 debug, ansible-core 2.21.6). |
| soplakanets.hosts | ✅ Clean (rocky, round29958530, 0.9.3939 debug, ansible-core 2.21.6). |
| sscheib.openwrt_extroot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958589, 0.9.3939 debug, ansible-core 2.21.6). |
| stackhpc.monasca-rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958548, 0.9.3939 debug, ansible-core 2.21.6). |
| suzuki-shunsuke.docker-py-centos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958605, 0.9.3939 debug, ansible-core 2.21.6). |
| tehtbl.base_packages | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958540, 0.9.3939 debug, ansible-core 2.21.6). |
| veselahouba.openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958534, 0.9.3939 debug, ansible-core 2.21.6). |
| veselahouba.ufw | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958526, 0.9.3939 debug, ansible-core 2.21.6). |
| waco_org.waco_python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958561, 0.9.3939 debug, ansible-core 2.21.6). |
| warhorse.evilginx2_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958559, 0.9.3939 debug, ansible-core 2.21.6). |
| warhorse.gophish_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958560, 0.9.3939 debug, ansible-core 2.21.6). |
| warhorse.nginx_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958599, 0.9.3939 debug, ansible-core 2.21.6). |
| wayofdev.homebrew | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958527, 0.9.3939 debug, ansible-core 2.21.6). |
| webofmars.xfce4-desktop | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958580, 0.9.3939 debug, ansible-core 2.21.6). |
| wunzeco.nodejs | ✅ Clean (rocky, round29958586, 0.9.3939 debug, ansible-core 2.21.6). |
| wurbanski.jenkins-swarm-agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958575, 0.9.3939 debug, ansible-core 2.21.6). |
| ypsman.docker_compose | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29958547, 0.9.3939 debug, ansible-core 2.21.6). |
| ypsman.nginx_proxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958590, 0.9.3939 debug, ansible-core 2.21.6). |
| zaxos.ntopng-ansible-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29958514, 0.9.3939 debug, ansible-core 2.21.6). |
| 030.ansible_velero | ✅ Clean (rocky, round29959203, 0.9.3945 debug, ansible-core 2.21.6). |
| Amygos.nethserver_install_packages | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959149, 0.9.3945 debug, ansible-core 2.21.6). |
| AustinCloudGuru.codedeploy-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959185, 0.9.3945 debug, ansible-core 2.21.6). |
| City-of-Bloomington.winbind | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959130, 0.9.3945 debug, ansible-core 2.21.6). |
| Lusitaniae.ansible_dnsmasq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959194, 0.9.3945 debug, ansible-core 2.21.6). |
| P4T12ICK.ludus_ar_linux | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959199, 0.9.3945 debug, ansible-core 2.21.6). |
| ScorpionResponse.git | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959187, 0.9.3945 debug, ansible-core 2.21.6). |
| SimpliField.npm | ✅ Clean (ubuntu, round29959206, 0.9.3945 debug, ansible-core 2.21.6). |
| SlingNode.ethereum | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960704, 0.9.3967 debug, ansible-core 2.21.6). |
| Stouts.statsd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959173, 0.9.3945 debug, ansible-core 2.21.6). |
| Temelio.maxmind-geoip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959205, 0.9.3945 debug, ansible-core 2.21.6). |
| Yannik.freepbx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959156, 0.9.3945 debug, ansible-core 2.21.6). |
| aguamala.users | ✅ Clean (ubuntu, round29959148, 0.9.3945 debug, ansible-core 2.21.6). |
| aminvakil.nginx_initial | ✅ Clean (ubuntu, round29959164, 0.9.3945 debug, ansible-core 2.21.6). |
| andrelohmann.apache_php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959147, 0.9.3945 debug, ansible-core 2.21.6). |
| ansible-lockdown.debian11_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959131, 0.9.3945 debug, ansible-core 2.21.6). |
| ansiblebit.awscli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959135, 0.9.3945 debug, ansible-core 2.21.6). |
| apolloclark.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959144, 0.9.3945 debug, ansible-core 2.21.6). |
| armov.trellis-purge-wp-rocket-cache-during-deploy_custom | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959158, 0.9.3945 debug, ansible-core 2.21.6). |
| azavea.spark | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959181, 0.9.3945 debug, ansible-core 2.21.6). |
| bassinator.autoarchive | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959182, 0.9.3945 debug, ansible-core 2.21.6). |
| bradfordwagner.wiz | ✅ Clean (rocky, round29959157, 0.9.3945 debug, ansible-core 2.21.6). |
| call_learning.moodle | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959207, 0.9.3945 debug, ansible-core 2.21.6). |
| centralpayment.repo-ius | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959155, 0.9.3945 debug, ansible-core 2.21.6). |
| cevich.touchstone | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959142, 0.9.3945 debug, ansible-core 2.21.6). |
| cloud3rsio.yumrepo_common | ✅ Clean (rocky, round29959129, 0.9.3945 debug, ansible-core 2.21.6). |
| codeanotherday.multi_redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959193, 0.9.3945 debug, ansible-core 2.21.6). |
| cyberark.conjur-host-identity | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959175, 0.9.3945 debug, ansible-core 2.21.6). |
| cyberitas.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959196, 0.9.3945 debug, ansible-core 2.21.6). |
| dblenkus.postfix-aws | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959186, 0.9.3945 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_ubuntu_uk8s | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959125, 0.9.3945 debug, ansible-core 2.21.6). |
| fourforbusiness.dev-lamp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959162, 0.9.3945 debug, ansible-core 2.21.6). |
| frack113.ludus_caldera_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959177, 0.9.3945 debug, ansible-core 2.21.6). |
| grycap.torque | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959160, 0.9.3945 debug, ansible-core 2.21.6). |
| hax0rbana_adam.firefox_geckodriver | ✅ Clean (ubuntu, round29959200, 0.9.3945 debug, ansible-core 2.21.6). |
| hax0rbana_adam.ruuvibridge | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959190, 0.9.3945 debug, ansible-core 2.21.6). |
| henriklynggaard.pycharm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959132, 0.9.3945 debug, ansible-core 2.21.6). |
| infothrill.datadog_check_nsd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959140, 0.9.3945 debug, ansible-core 2.21.6). |
| inofix.acme-setup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959159, 0.9.3945 debug, ansible-core 2.21.6). |
| jahrik.urxvt | ✅ Clean (ubuntu, round29959180, 0.9.3945 debug, ansible-core 2.21.6). |
| jbertozzi.cis_rhel8 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959121, 0.9.3945 debug, ansible-core 2.21.6). |
| jetune.nexus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959166, 0.9.3945 debug, ansible-core 2.21.6). |
| kurron.jdk | ✅ Clean (ubuntu, round29959192, 0.9.3945 debug, ansible-core 2.21.6). |
| l3d.i3wm | ✅ Clean (ubuntu, round29959422, 0.9.3949 debug, ansible-core 2.21.6). |
| malk.java8-oracle | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959174, 0.9.3945 debug, ansible-core 2.21.6). |
| manala.logentries | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959141, 0.9.3945 debug, ansible-core 2.21.6). |
| martinmicunda.common | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959146, 0.9.3945 debug, ansible-core 2.21.6). |
| marvel-nccr.ansible_prerequisites | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959134, 0.9.3945 debug, ansible-core 2.21.6). |
| mbaran0v.ansible_role_prometheus_redis_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959184, 0.9.3945 debug, ansible-core 2.21.6). |
| mimacom.selfservice | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959197, 0.9.3945 debug, ansible-core 2.21.6). |
| modulusx.ping | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959201, 0.9.3945 debug, ansible-core 2.21.6). |
| mrlesmithjr.isc-dhcp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959161, 0.9.3945 debug, ansible-core 2.21.6). |
| opsta.erlang | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959204, 0.9.3945 debug, ansible-core 2.21.6). |
| opsta.letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959154, 0.9.3945 debug, ansible-core 2.21.6). |
| opsta.rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959136, 0.9.3945 debug, ansible-core 2.21.6). |
| opsta.sensu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959209, 0.9.3945 debug, ansible-core 2.21.6). |
| pacifica.ansible_certinfra | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959139, 0.9.3945 debug, ansible-core 2.21.6). |
| palkan-ansible.aws_cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959198, 0.9.3945 debug, ansible-core 2.21.6). |
| pandemonium1986.k9s | ✅ Clean (rocky, round29959171, 0.9.3945 debug, ansible-core 2.21.6). |
| paulfantom.raspberry | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959195, 0.9.3945 debug, ansible-core 2.21.6). |
| pogosoftware.self_signed_cert | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959167, 0.9.3945 debug, ansible-core 2.21.6). |
| pyguy.hpe_software | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959133, 0.9.3945 debug, ansible-core 2.21.6). |
| robertdebock.azure_cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959150, 0.9.3945 debug, ansible-core 2.21.6). |
| robertdebock.bareos_sd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959163, 0.9.3945 debug, ansible-core 2.21.6). |
| robertdebock.cve_2021_44228 | ✅ Clean (ubuntu, round29959178, 0.9.3945 debug, ansible-core 2.21.6). |
| robertdebock.nomad | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959137, 0.9.3945 debug, ansible-core 2.21.6). |
| rodrigoechaide.insecure_registries_docker_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959179, 0.9.3945 debug, ansible-core 2.21.6). |
| ryanolson.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959169, 0.9.3945 debug, ansible-core 2.21.6). |
| sansible.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959191, 0.9.3945 debug, ansible-core 2.21.6). |
| sh0shin.base_debian | ✅ Clean (ubuntu, round29959168, 0.9.3945 debug, ansible-core 2.21.6). |
| ssachtleben.shopware | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959152, 0.9.3945 debug, ansible-core 2.21.6). |
| sweet-tooth-clojure.clojure-uberjar-webapp-common | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959138, 0.9.3945 debug, ansible-core 2.21.6). |
| thulium_drake.podman | ✅ Clean (ubuntu, round29959172, 0.9.3945 debug, ansible-core 2.21.6). |
| tmiller02.yarn | ✅ Clean (rocky, round29959151, 0.9.3945 debug, ansible-core 2.21.6). |
| tobias_richter.librenms | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959153, 0.9.3945 debug, ansible-core 2.21.6). |
| tobias_richter.librenms_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959208, 0.9.3945 debug, ansible-core 2.21.6). |
| trombik.php_fpm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959143, 0.9.3945 debug, ansible-core 2.21.6). |
| veselahouba.ncdu | ✅ Clean (ubuntu, round29959176, 0.9.3945 debug, ansible-core 2.21.6). |
| veselahouba.sftp | ✅ Clean (ubuntu, round29959202, 0.9.3945 debug, ansible-core 2.21.6). |
| vklysoff.etckeeper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959189, 0.9.3945 debug, ansible-core 2.21.6). |
| webarchitect609.flameshot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959145, 0.9.3945 debug, ansible-core 2.21.6). |
| wunzeco.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959183, 0.9.3945 debug, ansible-core 2.21.6). |
| ypsman.aws_credentials | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959188, 0.9.3945 debug, ansible-core 2.21.6). |
| zhan9san.java | ✅ Clean (ubuntu, round29959170, 0.9.3945 debug, ansible-core 2.21.6). |
| 1it.sudo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959445, 0.9.3949 debug, ansible-core 2.21.6). |
| AerisCloud.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959503, 0.9.3949 debug, ansible-core 2.21.6). |
| AerisCloud.rvm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959496, 0.9.3949 debug, ansible-core 2.21.6). |
| AerisCloud.wkhtmltopdf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959448, 0.9.3949 debug, ansible-core 2.21.6). |
| AsavarTzeth.users | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959467, 0.9.3949 debug, ansible-core 2.21.6). |
| AttestationLegale.apt-sources | ✅ Clean (ubuntu, round29959434, 0.9.3949 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.ansible_jupyterhub_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959428, 0.9.3949 debug, ansible-core 2.21.6). |
| ElaoInfra.git | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959430, 0.9.3949 debug, ansible-core 2.21.6). |
| ElaoInfra.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959493, 0.9.3949 debug, ansible-core 2.21.6). |
| ElaoInfra.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959455, 0.9.3949 debug, ansible-core 2.21.6). |
| ElaoInfra.timezone | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959436, 0.9.3949 debug, ansible-core 2.21.6). |
| Rheinwerk.mysql | ✅ Clean (ubuntu, round29959426, 0.9.3949 debug, ansible-core 2.21.6). |
| RobertoSolis.apache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959479, 0.9.3949 debug, ansible-core 2.21.6). |
| SimpliField.minio | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961308, 0.9.3984 debug, ansible-core 2.21.6). |
| Thulium-Drake.podman | ✅ Clean (rocky, round29960051, 0.9.3954 debug, ansible-core 2.21.6). |
| Yannik.relaymail | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959482, 0.9.3949 debug, ansible-core 2.21.6). |
| abraverm.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959442, 0.9.3949 debug, ansible-core 2.21.6). |
| ageres210784.logrotate | ✅ Clean (rocky, round29959415, 0.9.3949 debug, ansible-core 2.21.6). |
| ajholanda.x2goclient | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959439, 0.9.3949 debug, ansible-core 2.21.6). |
| alvistack.conmon | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959424, 0.9.3949 debug, ansible-core 2.21.6). |
| andrewrothstein.bbr | ✅ Clean (rocky, round29959427, 0.9.3949 debug, ansible-core 2.21.6). |
| andrewrothstein.fluxctl | ✅ Clean (rocky, round29959489, 0.9.3949 debug, ansible-core 2.21.6). |
| andrewrothstein.hub | ✅ Clean (ubuntu, round29959488, 0.9.3949 debug, ansible-core 2.21.6). |
| andrewrothstein.prometheus_installer | ✅ Clean (ubuntu, round29959508, 0.9.3949 debug, ansible-core 2.21.6). |
| andrewrothstein.prometheus_jmx_exporter | ✅ Clean (rocky, round29959469, 0.9.3949 debug, ansible-core 2.21.6). |
| apkawa.nfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959425, 0.9.3949 debug, ansible-core 2.21.6). |
| arolfes.camundamodeler | ✅ Clean (ubuntu, round29959498, 0.9.3949 debug, ansible-core 2.21.6). |
| arruko.metricbeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959435, 0.9.3949 debug, ansible-core 2.21.6). |
| bassinator.tigerjython | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959483, 0.9.3949 debug, ansible-core 2.21.6). |
| baztian.joplin | ✅ Clean (ubuntu, round29959472, 0.9.3949 debug, ansible-core 2.21.6). |
| bennojoy.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959484, 0.9.3949 debug, ansible-core 2.21.6). |
| bingo_soft.rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959474, 0.9.3949 debug, ansible-core 2.21.6). |
| calvinbui.ansible_watchtower | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959418, 0.9.3949 debug, ansible-core 2.21.6). |
| capitanh.oraclexe-ansible-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959460, 0.9.3949 debug, ansible-core 2.21.6). |
| caseraw.ansible_role_ad_membership | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959444, 0.9.3949 debug, ansible-core 2.21.6). |
| ccdc.cpp_cli_dev_tools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959487, 0.9.3949 debug, ansible-core 2.21.6). |
| chris1984.motd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959465, 0.9.3949 debug, ansible-core 2.21.6). |
| davidalger.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959481, 0.9.3949 debug, ansible-core 2.21.6). |
| deimosfr.coreos-ansible | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959447, 0.9.3949 debug, ansible-core 2.21.6). |
| deimosfr.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959494, 0.9.3949 debug, ansible-core 2.21.6). |
| delphix.package-caching-proxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959463, 0.9.3949 debug, ansible-core 2.21.6). |
| dgibbs64.first_contact | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959443, 0.9.3949 debug, ansible-core 2.21.6). |
| dirkcaumueller.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960050, 0.9.3954 debug, ansible-core 2.21.6). |
| ekultails.ansible_role_gpu_driver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959504, 0.9.3949 debug, ansible-core 2.21.6). |
| entercloudsuite.backup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959449, 0.9.3949 debug, ansible-core 2.21.6). |
| escalate.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959419, 0.9.3949 debug, ansible-core 2.21.6). |
| f500.bash | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959477, 0.9.3949 debug, ansible-core 2.21.6). |
| f500.php_cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959432, 0.9.3949 debug, ansible-core 2.21.6). |
| gabops.repo_percona | ✅ Clean (ubuntu, round29959492, 0.9.3949 debug, ansible-core 2.21.6). |
| galexrt.timezone | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959480, 0.9.3949 debug, ansible-core 2.21.6). |
| grofers.rds-alarms | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959453, 0.9.3949 debug, ansible-core 2.21.6). |
| hudecof.zabbix_repo | ✅ Clean (ubuntu, round29960052, 0.9.3954 debug, ansible-core 2.21.6). |
| idiv_biodiversity.systemd_resolved | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959505, 0.9.3949 debug, ansible-core 2.21.6). |
| indigo-dc.cms_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959414, 0.9.3949 debug, ansible-core 2.21.6). |
| iphizic.remna-node | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959461, 0.9.3949 debug, ansible-core 2.21.6). |
| j1ngk3.nfs | ✅ Clean (rocky, round29959471, 0.9.3949 debug, ansible-core 2.21.6). |
| jahrik.i3_gaps | ✅ Clean (ubuntu, round29959450, 0.9.3949 debug, ansible-core 2.21.6). |
| jaytaylor.kafka | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959501, 0.9.3949 debug, ansible-core 2.21.6). |
| jhampson_dbre.home_assistant_supervised | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959429, 0.9.3949 debug, ansible-core 2.21.6). |
| jlund.ufw | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959459, 0.9.3949 debug, ansible-core 2.21.6). |
| kbrebanov.openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959457, 0.9.3949 debug, ansible-core 2.21.6). |
| kbrebanov.timezone | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959416, 0.9.3949 debug, ansible-core 2.21.6). |
| ktosiek.nix | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959433, 0.9.3949 debug, ansible-core 2.21.6). |
| laniakea.galaxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959506, 0.9.3949 debug, ansible-core 2.21.6). |
| laniakea.galaxy_interactive_tools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959456, 0.9.3949 debug, ansible-core 2.21.6). |
| leucos.s3cmd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959464, 0.9.3949 debug, ansible-core 2.21.6). |
| lifeofguenter.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959458, 0.9.3949 debug, ansible-core 2.21.6). |
| lotusnoir.system_motd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959411, 0.9.3949 debug, ansible-core 2.21.6). |
| marvel-nccr.bigdft | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959509, 0.9.3949 debug, ansible-core 2.21.6). |
| mglantz.eda-ha | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959470, 0.9.3949 debug, ansible-core 2.21.6). |
| michaelsjp.ansible_role_firewall | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959507, 0.9.3949 debug, ansible-core 2.21.6). |
| mplachter.flume | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959441, 0.9.3949 debug, ansible-core 2.21.6). |
| mrlesmithjr.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959431, 0.9.3949 debug, ansible-core 2.21.6). |
| mullholland.adguardhome_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959495, 0.9.3949 debug, ansible-core 2.21.6). |
| nephelaiio.rbenv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959438, 0.9.3949 debug, ansible-core 2.21.6). |
| nephelaiio.vagrant | ✅ Clean (ubuntu, round29959468, 0.9.3949 debug, ansible-core 2.21.6). |
| nextpertise.supervisord | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959475, 0.9.3949 debug, ansible-core 2.21.6). |
| nickjj.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959486, 0.9.3949 debug, ansible-core 2.21.6). |
| opsta.gitlab_runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959478, 0.9.3949 debug, ansible-core 2.21.6). |
| opsta.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959476, 0.9.3949 debug, ansible-core 2.21.6). |
| pellepelster.springboot-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959454, 0.9.3949 debug, ansible-core 2.21.6). |
| plumelo.apache | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959500, 0.9.3949 debug, ansible-core 2.21.6). |
| pylabs.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959440, 0.9.3949 debug, ansible-core 2.21.6). |
| robertdebock.awx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959499, 0.9.3949 debug, ansible-core 2.21.6). |
| robertdebock.bareos_console | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959451, 0.9.3949 debug, ansible-core 2.21.6). |
| robertdebock.bareos_webui | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959485, 0.9.3949 debug, ansible-core 2.21.6). |
| robertdebock.diskspace | ✅ Clean (ubuntu, round29959462, 0.9.3949 debug, ansible-core 2.21.6). |
| sansible.prometheus_node_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959490, 0.9.3949 debug, ansible-core 2.21.6). |
| solutionDrive.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959497, 0.9.3949 debug, ansible-core 2.21.6). |
| sorrowless.syslog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959413, 0.9.3949 debug, ansible-core 2.21.6). |
| systemli.munin_node | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959417, 0.9.3949 debug, ansible-core 2.21.6). |
| tobias_richter.rrdtool | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959437, 0.9.3949 debug, ansible-core 2.21.6). |
| uos.smb_backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959412, 0.9.3949 debug, ansible-core 2.21.6). |
| wtanaka.dropbox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29959452, 0.9.3949 debug, ansible-core 2.21.6). |
| ypsman.systemd_cifs_mount | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29959473, 0.9.3949 debug, ansible-core 2.21.6). |
| 0ta2.repo_remi_role | ✅ Clean (rocky, round29960123, 0.9.3954 debug, ansible-core 2.21.6). |
| CoffeeITWorks.ansible_nagios4_server_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960114, 0.9.3954 debug, ansible-core 2.21.6). |
| ElaoInfra.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960101, 0.9.3954 debug, ansible-core 2.21.6). |
| ElaoInfra.gem | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960062, 0.9.3954 debug, ansible-core 2.21.6). |
| Oefenweb.percona_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960072, 0.9.3954 debug, ansible-core 2.21.6). |
| Oefenweb.top | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960089, 0.9.3954 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel10_stig | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960054, 0.9.3954 debug, ansible-core 2.21.6). |
| RobertoSolis.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960098, 0.9.3954 debug, ansible-core 2.21.6). |
| SimpliField.gpg | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960102, 0.9.3954 debug, ansible-core 2.21.6). |
| SimpliField.serverdensity | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960092, 0.9.3954 debug, ansible-core 2.21.6). |
| SoInteractive.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960126, 0.9.3954 debug, ansible-core 2.21.6). |
| Temelio.sftp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960058, 0.9.3954 debug, ansible-core 2.21.6). |
| YasushiKobayashi.direnv | ✅ Clean (rocky, round29960143, 0.9.3954 debug, ansible-core 2.21.6). |
| ZeroDowntime.python_pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960074, 0.9.3954 debug, ansible-core 2.21.6). |
| aboveops.systemd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960059, 0.9.3954 debug, ansible-core 2.21.6). |
| adegtyarev.ansible_role_exim4 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960107, 0.9.3954 debug, ansible-core 2.21.6). |
| andrewrothstein.calico-cni | ✅ Clean (ubuntu, round29960060, 0.9.3954 debug, ansible-core 2.21.6). |
| andrewrothstein.couchdb-replication | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960096, 0.9.3954 debug, ansible-core 2.21.6). |
| andrewrothstein.dcos-deploy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960088, 0.9.3954 debug, ansible-core 2.21.6). |
| andrewrothstein.shellinabox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960128, 0.9.3954 debug, ansible-core 2.21.6). |
| angrox.azure-cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960076, 0.9.3954 debug, ansible-core 2.21.6). |
| bassinator.usbbackup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960055, 0.9.3954 debug, ansible-core 2.21.6). |
| bernardoVale.db2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960057, 0.9.3954 debug, ansible-core 2.21.6). |
| bpiselli.scaleway-mount | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960081, 0.9.3954 debug, ansible-core 2.21.6). |
| bviktor.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960104, 0.9.3954 debug, ansible-core 2.21.6). |
| calvinbui.ansible_mariadb_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960106, 0.9.3954 debug, ansible-core 2.21.6). |
| calvinbui.ansible_mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960077, 0.9.3954 debug, ansible-core 2.21.6). |
| chriswayg.etckeeper | ✅ Clean (rocky, round29960119, 0.9.3954 debug, ansible-core 2.21.6). |
| ckaserer.bashrc | ✅ Clean (ubuntu, round29960068, 0.9.3954 debug, ansible-core 2.21.6). |
| cloudweeb.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960125, 0.9.3954 debug, ansible-core 2.21.6). |
| cowops.debian-sphinxsearch | ✅ Clean (ubuntu, round29960144, 0.9.3954 debug, ansible-core 2.21.6). |
| cyberitas.selinux | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960121, 0.9.3954 debug, ansible-core 2.21.6). |
| cyberitas.timezone_utc | ✅ Clean (rocky, round29960145, 0.9.3954 debug, ansible-core 2.21.6). |
| diademiemi.github_cli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960115, 0.9.3954 debug, ansible-core 2.21.6). |
| elnebuloso.docker-portainer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960061, 0.9.3954 debug, ansible-core 2.21.6). |
| eyebrowkang.meilisearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960129, 0.9.3954 debug, ansible-core 2.21.6). |
| ezamriy.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960131, 0.9.3954 debug, ansible-core 2.21.6). |
| f500.supervisord | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960097, 0.9.3954 debug, ansible-core 2.21.6). |
| fx_adr.trellis_redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960100, 0.9.3954 debug, ansible-core 2.21.6). |
| hadret.unbound | ✅ Clean (ubuntu, round29960078, 0.9.3954 debug, ansible-core 2.21.6). |
| hoplacloud.linux_motd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960134, 0.9.3954 debug, ansible-core 2.21.6). |
| jahrik.conky | ✅ Clean (ubuntu, round29960118, 0.9.3954 debug, ansible-core 2.21.6). |
| janneojala.strongswan | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960127, 0.9.3954 debug, ansible-core 2.21.6). |
| jaredhocutt.syncthing | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960069, 0.9.3954 debug, ansible-core 2.21.6). |
| jebovic.sysdig | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960075, 0.9.3954 debug, ansible-core 2.21.6). |
| jetune.gradle | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960108, 0.9.3954 debug, ansible-core 2.21.6). |
| jhu-sheridan-libraries.postfix-smarthost | ✅ Clean (rocky, round29960083, 0.9.3954 debug, ansible-core 2.21.6). |
| kieranajp.ansible_beanstalkd_exporter | ✅ Clean (ubuntu, round29960090, 0.9.3954 debug, ansible-core 2.21.6). |
| kilip.pass | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960141, 0.9.3954 debug, ansible-core 2.21.6). |
| l3d.avahi_daemon | ✅ Clean (rocky, round29960103, 0.9.3954 debug, ansible-core 2.21.6). |
| labasubagia.gcloud | ✅ Clean (ubuntu, round29960130, 0.9.3954 debug, ansible-core 2.21.6). |
| marvel-nccr.wannier_tools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960136, 0.9.3954 debug, ansible-core 2.21.6). |
| matic-insurance.deep-security-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960133, 0.9.3954 debug, ansible-core 2.21.6). |
| matic-insurance.papertrail | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960080, 0.9.3954 debug, ansible-core 2.21.6). |
| mauromedda.ansible_role_unzip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960082, 0.9.3954 debug, ansible-core 2.21.6). |
| mbaran0v.ansible_role_prometheus_postgres_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960120, 0.9.3954 debug, ansible-core 2.21.6). |
| mrlesmithjr.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960116, 0.9.3954 debug, ansible-core 2.21.6). |
| naftulikay.vagrant-python-dev | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960138, 0.9.3954 debug, ansible-core 2.21.6). |
| opsta.apt_cacher_ng | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960067, 0.9.3954 debug, ansible-core 2.21.6). |
| opsta.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960113, 0.9.3954 debug, ansible-core 2.21.6). |
| opsta.newrelic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960063, 0.9.3954 debug, ansible-core 2.21.6). |
| opsta.php | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960124, 0.9.3954 debug, ansible-core 2.21.6). |
| opsta.replace_vault | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960066, 0.9.3954 debug, ansible-core 2.21.6). |
| oxlorg.nftables | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960070, 0.9.3954 debug, ansible-core 2.21.6). |
| pandemonium1986.ansible | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960142, 0.9.3954 debug, ansible-core 2.21.6). |
| pandemonium1986.helm | ✅ Clean (rocky, round29960071, 0.9.3954 debug, ansible-core 2.21.6). |
| pkorobeinikov.locale | ✅ Clean (rocky, round29960093, 0.9.3954 debug, ansible-core 2.21.6). |
| plumelo.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960073, 0.9.3954 debug, ansible-core 2.21.6). |
| radamanth.mysql-ansible | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960110, 0.9.3954 debug, ansible-core 2.21.6). |
| redbeard28.awscli | ✅ Clean (rocky, round29960139, 0.9.3954 debug, ansible-core 2.21.6). |
| remyma.springboot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960085, 0.9.3954 debug, ansible-core 2.21.6). |
| robertdebock.atom | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960113, 0.9.3956 debug, ansible-core 2.21.6). |
| robertdebock.go | ✅ Clean (rocky, round29960117, 0.9.3954 debug, ansible-core 2.21.6). |
| robertdebock.kernel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960056, 0.9.3954 debug, ansible-core 2.21.6). |
| robertdebock.owncloud | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960105, 0.9.3954 debug, ansible-core 2.21.6). |
| robertdebock.roundcubemail | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960132, 0.9.3954 debug, ansible-core 2.21.6). |
| roles-ansible.avahi_client | ✅ Clean (rocky, round29960087, 0.9.3954 debug, ansible-core 2.21.6). |
| roles-ansible.avahi_daemon | ✅ Clean (ubuntu, round29960084, 0.9.3954 debug, ansible-core 2.21.6). |
| shelleg.epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960122, 0.9.3954 debug, ansible-core 2.21.6). |
| silverlogic.ssh | ✅ Clean (rocky, round29960053, 0.9.3954 debug, ansible-core 2.21.6). |
| skn0tt.docker_app | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960109, 0.9.3954 debug, ansible-core 2.21.6). |
| softasap.sa-container-bootstrap | ❌ Divergent - issue #3031 (ubuntu, round29960154, 0.9.3954 debug, ansible-core 2.21.6). |
| stackhpc.os-config | ✅ Clean (ubuntu, round29960094, 0.9.3954 debug, ansible-core 2.21.6). |
| suzuki-shunsuke.pyenv-virtualenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960095, 0.9.3954 debug, ansible-core 2.21.6). |
| tinyblargon.autofs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960065, 0.9.3954 debug, ansible-core 2.21.6). |
| tobias_richter.rrdcached | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960091, 0.9.3954 debug, ansible-core 2.21.6). |
| trozz.ansible_nebula | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960079, 0.9.3954 debug, ansible-core 2.21.6). |
| tschifftner.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960140, 0.9.3954 debug, ansible-core 2.21.6). |
| ushu.ruby-install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960135, 0.9.3954 debug, ansible-core 2.21.6). |
| vahubert.vmwaretools | ✅ Clean (ubuntu, round29960086, 0.9.3954 debug, ansible-core 2.21.6). |
| veselahouba.bareos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960064, 0.9.3954 debug, ansible-core 2.21.6). |
| veselahouba.xen | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960099, 0.9.3954 debug, ansible-core 2.21.6). |
| webarchitect609.skype | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960114, 0.9.3956 debug, ansible-core 2.21.6). |
| znerol.ssh_kba | ❌ Divergent - issue #3067 (ubuntu, round29960695, 0.9.3971 debug, ansible-core 2.21.6). |
| 0x0i.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960149, 0.9.3956 debug, ansible-core 2.21.6). |
| ANXS.fail2ban | ✅ Clean (ubuntu, round29960135, 0.9.3956 debug, ansible-core 2.21.6). |
| AdopteUnOps.rancher-install-cli | ✅ Clean (rocky, round29960204, 0.9.3956 debug, ansible-core 2.21.6). |
| AerisCloud.devtoolset2 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960203, 0.9.3956 debug, ansible-core 2.21.6). |
| AlbanAndrieu.pagespeed | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960131, 0.9.3956 debug, ansible-core 2.21.6). |
| CiscoUcs.ucs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960134, 0.9.3956 debug, ansible-core 2.21.6). |
| EGI-Foundation.umd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960126, 0.9.3956 debug, ansible-core 2.21.6). |
| ElaoInfra.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960137, 0.9.3956 debug, ansible-core 2.21.6). |
| IbrahimMohammad.mysql_secure_installation | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960182, 0.9.3956 debug, ansible-core 2.21.6). |
| Oefenweb.haveged | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960168, 0.9.3956 debug, ansible-core 2.21.6). |
| Oefenweb.mydumper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960154, 0.9.3956 debug, ansible-core 2.21.6). |
| RedHatOfficial_rhel9_anssi_bp28_enhanced | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29960174, 0.9.3956 debug, ansible-core 2.21.6). |
| RobertoSolis.php-mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960200, 0.9.3956 debug, ansible-core 2.21.6). |
| Stouts.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960151, 0.9.3956 debug, ansible-core 2.21.6). |
| Turgon37.mariadb_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960195, 0.9.3956 debug, ansible-core 2.21.6). |
| ZeroDowntime.selinux_python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960206, 0.9.3956 debug, ansible-core 2.21.6). |
| ahnooie.rdiff-backup-script | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960152, 0.9.3956 debug, ansible-core 2.21.6). |
| alvarobacelar.install_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960179, 0.9.3956 debug, ansible-core 2.21.6). |
| amtega.reboot | ✅ Clean (rocky, round29960136, 0.9.3956 debug, ansible-core 2.21.6). |
| andrelohmann.awscli | ✅ Clean (ubuntu, round29960173, 0.9.3956 debug, ansible-core 2.21.6). |
| andrelohmann.golang | ✅ Clean (ubuntu, round29960133, 0.9.3956 debug, ansible-core 2.21.6). |
| andrelohmann.mailpit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960158, 0.9.3956 debug, ansible-core 2.21.6). |
| andrewrothstein.buildkit | ✅ Clean (rocky, round29960210, 0.9.3956 debug, ansible-core 2.21.6). |
| andrewrothstein.emacs-config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960167, 0.9.3956 debug, ansible-core 2.21.6). |
| andrewrothstein.octant | ✅ Clean (ubuntu, round29960145, 0.9.3956 debug, ansible-core 2.21.6). |
| ansiblebit.httpd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960157, 0.9.3956 debug, ansible-core 2.21.6). |
| apolloclark.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960160, 0.9.3956 debug, ansible-core 2.21.6). |
| apolloclark.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960127, 0.9.3956 debug, ansible-core 2.21.6). |
| aviatrix.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960153, 0.9.3956 debug, ansible-core 2.21.6). |
| azavea.duply | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960175, 0.9.3956 debug, ansible-core 2.21.6). |
| bcoca.oracle_java7 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960165, 0.9.3956 debug, ansible-core 2.21.6). |
| bearandgiraffe.yarn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960181, 0.9.3956 debug, ansible-core 2.21.6). |
| bostjanbozic.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960183, 0.9.3956 debug, ansible-core 2.21.6). |
| buluma.rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960142, 0.9.3956 debug, ansible-core 2.21.6). |
| capitanh.caddy_ansible_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960207, 0.9.3956 debug, ansible-core 2.21.6). |
| chauanhtuandl.pip | ✅ Clean (rocky, round29960164, 0.9.3956 debug, ansible-core 2.21.6). |
| claranet.patroni | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960119, 0.9.3956 debug, ansible-core 2.21.6). |
| clouddrove.ansible_role_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960180, 0.9.3956 debug, ansible-core 2.21.6). |
| creativesoftworks.cis_redhat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960139, 0.9.3956 debug, ansible-core 2.21.6). |
| crushlovely.imagemagick | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960201, 0.9.3956 debug, ansible-core 2.21.6). |
| darexsu.graylog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960199, 0.9.3957 debug, ansible-core 2.21.6). |
| dottgonzo.add_ubuntu_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960170, 0.9.3956 debug, ansible-core 2.21.6). |
| dottgonzo.set_hostname_and_reboot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960184, 0.9.3956 debug, ansible-core 2.21.6). |
| dpredhat_ansible_role_mssql | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29960188, 0.9.3956 debug, ansible-core 2.21.6). |
| entercloudsuite.memcached | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960186, 0.9.3956 debug, ansible-core 2.21.6). |
| fanatid.nvm | ✅ Clean (ubuntu, round29960177, 0.9.3956 debug, ansible-core 2.21.6). |
| freehck.add_repo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960212, 0.9.3956 debug, ansible-core 2.21.6). |
| grycap.kubeventgateway | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960123, 0.9.3956 debug, ansible-core 2.21.6). |
| gtrafimenkov.gitlab-ci-multi-runner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960192, 0.9.3956 debug, ansible-core 2.21.6). |
| hoplacloud.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960121, 0.9.3956 debug, ansible-core 2.21.6). |
| hpcloud-mon.vertica | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960159, 0.9.3956 debug, ansible-core 2.21.6). |
| ifalatik.docker_project_deployment | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960122, 0.9.3956 debug, ansible-core 2.21.6). |
| istvano.kubectx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960194, 0.9.3956 debug, ansible-core 2.21.6). |
| it-praktyk.Reboot-And-Wait | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960208, 0.9.3956 debug, ansible-core 2.21.6). |
| jkglasbrenner.miniconda | ✅ Clean (rocky, round29960202, 0.9.3956 debug, ansible-core 2.21.6). |
| jsmartin.graphite | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960169, 0.9.3956 debug, ansible-core 2.21.6). |
| juju4.tinyproxy | ✅ Clean (ubuntu, round29960193, 0.9.3956 debug, ansible-core 2.21.6). |
| klemens-st.certificates | ✅ Clean (ubuntu, round29960209, 0.9.3956 debug, ansible-core 2.21.6). |
| lanets.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960116, 0.9.3956 debug, ansible-core 2.21.6). |
| laniakea.cvmfs_client_config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960120, 0.9.3956 debug, ansible-core 2.21.6). |
| laniakea.galaxy_ie | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960205, 0.9.3956 debug, ansible-core 2.21.6). |
| lotusnoir.apps_docker | ✅ Clean (ubuntu, round29960199, 0.9.3956 debug, ansible-core 2.21.6). |
| memiah.mail-relay | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960140, 0.9.3956 debug, ansible-core 2.21.6). |
| midonet.midonet-repos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960189, 0.9.3956 debug, ansible-core 2.21.6). |
| mrlesmithjr.ansible_prometheus | ✅ Clean (ubuntu, round29960125, 0.9.3956 debug, ansible-core 2.21.6). |
| mrlesmithjr.ipset | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960156, 0.9.3956 debug, ansible-core 2.21.6). |
| mrlesmithjr.memcached | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960143, 0.9.3956 debug, ansible-core 2.21.6). |
| mrlesmithjr.nginx-load-balancer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960117, 0.9.3956 debug, ansible-core 2.21.6). |
| mrlesmithjr.tcpwrappers | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960146, 0.9.3956 debug, ansible-core 2.21.6). |
| nass600.vundle | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960163, 0.9.3956 debug, ansible-core 2.21.6). |
| nephelaiio.tree | ✅ Clean (rocky, round29960198, 0.9.3956 debug, ansible-core 2.21.6). |
| nginxinc.nginx_controller_install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960176, 0.9.3956 debug, ansible-core 2.21.6). |
| nick_invision.macos_github_actions_runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960185, 0.9.3956 debug, ansible-core 2.21.6). |
| opsta.cephfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960124, 0.9.3956 debug, ansible-core 2.21.6). |
| opstree_devops.linux_armour | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960171, 0.9.3956 debug, ansible-core 2.21.6). |
| pcextreme.repo-epel | ✅ Clean (ubuntu, round29960191, 0.9.3956 debug, ansible-core 2.21.6). |
| pixelart.platformsh-cli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960118, 0.9.3956 debug, ansible-core 2.21.6). |
| racqspace.code_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960130, 0.9.3956 debug, ansible-core 2.21.6). |
| rafael-c-alexandre.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960128, 0.9.3956 debug, ansible-core 2.21.6). |
| rafael-c-alexandre.provision | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960138, 0.9.3956 debug, ansible-core 2.21.6). |
| rafael-c-alexandre.security | ✅ Clean (ubuntu, round29960161, 0.9.3956 debug, ansible-core 2.21.6). |
| rhaamo.snmpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960144, 0.9.3956 debug, ansible-core 2.21.6). |
| rkm.dotnet_core | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960162, 0.9.3956 debug, ansible-core 2.21.6). |
| robertdebock.travis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960132, 0.9.3956 debug, ansible-core 2.21.6). |
| rolehippie.helm | ✅ Clean (rocky, round29960148, 0.9.3956 debug, ansible-core 2.21.6). |
| sansible.prometheus_phpfpm_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960155, 0.9.3956 debug, ansible-core 2.21.6). |
| sh0shin.dma | ✅ Clean (rocky, round29960196, 0.9.3956 debug, ansible-core 2.21.6). |
| solutionDrive.drone | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960178, 0.9.3956 debug, ansible-core 2.21.6). |
| solutionDrive.route53 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960190, 0.9.3956 debug, ansible-core 2.21.6). |
| stafwag.etc_hosts | ✅ Clean (ubuntu, round29960141, 0.9.3956 debug, ansible-core 2.21.6). |
| tinyblargon.smb_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960166, 0.9.3956 debug, ansible-core 2.21.6). |
| trombik.dovecot | ✅ Clean (ubuntu, round29960187, 0.9.3956 debug, ansible-core 2.21.6). |
| trombik.opensearch_dashboards | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960211, 0.9.3956 debug, ansible-core 2.21.6). |
| ultral.ansible_development | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960197, 0.9.3956 debug, ansible-core 2.21.6). |
| veselahouba.diskover | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960147, 0.9.3956 debug, ansible-core 2.21.6). |
| viasite-ansible.apache-vhosts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960172, 0.9.3956 debug, ansible-core 2.21.6). |
| vrischmann.gitrepos | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960150, 0.9.3956 debug, ansible-core 2.21.6). |
| 0x0i.tmux | ✅ Clean (ubuntu, round29960290, 0.9.3957 debug, ansible-core 2.21.6). |
| AdnanHodzic.containerized-wordpress | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960292, 0.9.3957 debug, ansible-core 2.21.6). |
| AdnanHodzic.docker-compose | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960244, 0.9.3957 debug, ansible-core 2.21.6). |
| ElaoInfra.motd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960265, 0.9.3957 debug, ansible-core 2.21.6). |
| Fantomatic.win-ec2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960239, 0.9.3957 debug, ansible-core 2.21.6). |
| RobertoSolis.php | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960206, 0.9.3957 debug, ansible-core 2.21.6). |
| abessifi.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960214, 0.9.3957 debug, ansible-core 2.21.6). |
| adarnimrod.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960297, 0.9.3957 debug, ansible-core 2.21.6). |
| ahelal.concourse | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960200, 0.9.3957 debug, ansible-core 2.21.6). |
| almaops.ct_rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960216, 0.9.3957 debug, ansible-core 2.21.6). |
| alvistack.kata | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960701, 0.9.3967 debug, ansible-core 2.21.6). |
| amine7777.packer | ✅ Clean (ubuntu, round29960238, 0.9.3957 debug, ansible-core 2.21.6). |
| andrewrothstein.conda_env | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960207, 0.9.3957 debug, ansible-core 2.21.6). |
| andrewrothstein_git_build | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29960258, 0.9.3957 debug, ansible-core 2.21.6). |
| andrewrothstein.kafka-broker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960218, 0.9.3957 debug, ansible-core 2.21.6). |
| ansiblebit.git | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960289, 0.9.3957 debug, ansible-core 2.21.6). |
| armov.zabbix_agent2_lit_trellis_custom | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960217, 0.9.3957 debug, ansible-core 2.21.6). |
| bilalcaliskan.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960261, 0.9.3957 debug, ansible-core 2.21.6). |
| chrnie.icinga2 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960266, 0.9.3957 debug, ansible-core 2.21.6). |
| chzerv.log2ram | ✅ Clean (ubuntu, round29960288, 0.9.3957 debug, ansible-core 2.21.6). |
| cloud3rsio.yumrepo_epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960228, 0.9.3957 debug, ansible-core 2.21.6). |
| cloudweeb.backupninja | ✅ Clean (ubuntu, round29960282, 0.9.3957 debug, ansible-core 2.21.6). |
| coglinev3.ansible_common | ✅ Clean (rocky, round29960257, 0.9.3957 debug, ansible-core 2.21.6). |
| darthwade.php-pecl | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960208, 0.9.3957 debug, ansible-core 2.21.6). |
| davidalger.varnish | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960342, 0.9.3962 debug, ansible-core 2.21.6). |
| deimosfr.coreos-container-linux | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960226, 0.9.3957 debug, ansible-core 2.21.6). |
| derjd.docker | ✅ Clean (ubuntu, round29960268, 0.9.3957 debug, ansible-core 2.21.6). |
| dj-wasabi.ossec-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960249, 0.9.3957 debug, ansible-core 2.21.6). |
| dottgonzo.add_ubuntu_production_server_basic_tools | ✅ Clean (ubuntu, round29960234, 0.9.3957 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_add_kvm_vm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960277, 0.9.3957 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_add_ssh_key | ✅ Clean (rocky, round29960241, 0.9.3957 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_create_users | ✅ Clean (rocky, round29960279, 0.9.3957 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_deploy_swarm_stackfiles | ✅ Clean (ubuntu, round29960270, 0.9.3957 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_init_and_join_docker_swarm_cluster | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960295, 0.9.3957 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_login_into_docker_registry | ✅ Clean (rocky, round29960267, 0.9.3957 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_reboot_machine | ✅ Clean (rocky, round29960281, 0.9.3957 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_set_netplan_file | ✅ Clean (rocky, round29960269, 0.9.3957 debug, ansible-core 2.21.6). |
| dottgonzo.set_common_system_settings | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960221, 0.9.3957 debug, ansible-core 2.21.6). |
| dottgonzo.upgrade_system_and_reboot | ✅ Clean (ubuntu, round29960210, 0.9.3957 debug, ansible-core 2.21.6). |
| fesaille.gh | ✅ Clean (ubuntu, round29960284, 0.9.3957 debug, ansible-core 2.21.6). |
| grycap.docker-registry | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960256, 0.9.3957 debug, ansible-core 2.21.6). |
| grycap.singularity_registry | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960205, 0.9.3957 debug, ansible-core 2.21.6). |
| hifis_gitlab_base | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29960204, 0.9.3957 debug, ansible-core 2.21.6). |
| hoplacloud.linux_update | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960237, 0.9.3957 debug, ansible-core 2.21.6). |
| hoplacloud.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960278, 0.9.3957 debug, ansible-core 2.21.6). |
| idealista.kafka_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960263, 0.9.3957 debug, ansible-core 2.21.6). |
| idealista.tomcat_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960240, 0.9.3957 debug, ansible-core 2.21.6). |
| ivansible.nginx_base | ✅ Clean (rocky, round29960283, 0.9.3957 debug, ansible-core 2.21.6). |
| jgoodall.golang | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960280, 0.9.3957 debug, ansible-core 2.21.6). |
| jgrowl.ddclient | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960224, 0.9.3957 debug, ansible-core 2.21.6). |
| justereseau.common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960291, 0.9.3957 debug, ansible-core 2.21.6). |
| kawaz.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960250, 0.9.3957 debug, ansible-core 2.21.6). |
| kevincoakley.package | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960233, 0.9.3957 debug, ansible-core 2.21.6). |
| kireevco.newrelic-java-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960243, 0.9.3957 debug, ansible-core 2.21.6). |
| kostyrev.direnv | ✅ Clean (ubuntu, round29960236, 0.9.3957 debug, ansible-core 2.21.6). |
| ktechmidas.openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960246, 0.9.3957 debug, ansible-core 2.21.6). |
| lchabert.python34 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960294, 0.9.3957 debug, ansible-core 2.21.6). |
| lucab85.ansible_role_bind | ✅ Clean (rocky, round29960273, 0.9.3957 debug, ansible-core 2.21.6). |
| luisarizmendi.ocp_prereq_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960343, 0.9.3962 debug, ansible-core 2.21.6). |
| marcusianlevine.airflow | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960254, 0.9.3957 debug, ansible-core 2.21.6). |
| mariuszczyz.centos_apache | ✅ Clean (rocky, round29960229, 0.9.3957 debug, ansible-core 2.21.6). |
| marvinpinto.oauth2-proxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960285, 0.9.3957 debug, ansible-core 2.21.6). |
| memiah.firewalld | ✅ Clean (rocky, round29960259, 0.9.3957 debug, ansible-core 2.21.6). |
| memiah.mysql-s3-restore | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960272, 0.9.3957 debug, ansible-core 2.21.6). |
| morgangraphics.nvm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960225, 0.9.3957 debug, ansible-core 2.21.6). |
| mrlesmithjr.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960260, 0.9.3957 debug, ansible-core 2.21.6). |
| net2grid.ssh_keypair | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960212, 0.9.3957 debug, ansible-core 2.21.6). |
| oasis_roles.kdump | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960202, 0.9.3957 debug, ansible-core 2.21.6). |
| oktapodia.phpunit | ✅ Clean (ubuntu, round29960248, 0.9.3957 debug, ansible-core 2.21.6). |
| ome.docker_slack_notifier | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960275, 0.9.3957 debug, ansible-core 2.21.6). |
| openmicroscopy.celery-docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960230, 0.9.3957 debug, ansible-core 2.21.6). |
| openmicroscopy.mysql-backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960232, 0.9.3957 debug, ansible-core 2.21.6). |
| pauvos.docker_engine | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960223, 0.9.3957 debug, ansible-core 2.21.6). |
| pitabwire.ansible_role_microceph | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960296, 0.9.3957 debug, ansible-core 2.21.6). |
| rchouinard.mysql-community-repo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960220, 0.9.3957 debug, ansible-core 2.21.6). |
| robertdebock.glusterfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960201, 0.9.3957 debug, ansible-core 2.21.6). |
| robertdebock.minikube | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960245, 0.9.3957 debug, ansible-core 2.21.6). |
| roles-ansible.rustdesk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960247, 0.9.3957 debug, ansible-core 2.21.6). |
| sansible.prometheus_elasticsearch_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960293, 0.9.3957 debug, ansible-core 2.21.6). |
| sansible.prometheus_nginx_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960286, 0.9.3957 debug, ansible-core 2.21.6). |
| sansible.prometheus_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960253, 0.9.3957 debug, ansible-core 2.21.6). |
| scholdan.certbot_dns | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960231, 0.9.3957 debug, ansible-core 2.21.6). |
| shomatan.repo-epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960276, 0.9.3957 debug, ansible-core 2.21.6). |
| slicen.ansible_role_portainer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960255, 0.9.3957 debug, ansible-core 2.21.6). |
| solutionDrive.readthedocs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960287, 0.9.3957 debug, ansible-core 2.21.6). |
| solutionDrive.vault | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960211, 0.9.3957 debug, ansible-core 2.21.6). |
| solutionDrive.zammad | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960203, 0.9.3957 debug, ansible-core 2.21.6). |
| ssachtleben.oxid | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960219, 0.9.3957 debug, ansible-core 2.21.6). |
| stackhpc.mlnx-neo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960262, 0.9.3957 debug, ansible-core 2.21.6). |
| stackhpc.mlnx-ufm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960271, 0.9.3957 debug, ansible-core 2.21.6). |
| suzuki-shunsuke.gcloud-ubuntu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960209, 0.9.3957 debug, ansible-core 2.21.6). |
| tehtbl.common | ✅ Clean (rocky, round29960227, 0.9.3957 debug, ansible-core 2.21.6). |
| thomasjpfan.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960242, 0.9.3957 debug, ansible-core 2.21.6). |
| tobias_richter.apt_packages | ✅ Clean (ubuntu, round29960252, 0.9.3957 debug, ansible-core 2.21.6). |
| tobias_richter.apt_upgrade | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960235, 0.9.3957 debug, ansible-core 2.21.6). |
| tobias_richter.users | ✅ Clean (ubuntu, round29960274, 0.9.3957 debug, ansible-core 2.21.6). |
| tumf.docker-compose | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960264, 0.9.3957 debug, ansible-core 2.21.6). |
| wtanaka.android_sdk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960251, 0.9.3957 debug, ansible-core 2.21.6). |
| wunzeco.nexus | ✅ Clean (ubuntu, round29960222, 0.9.3957 debug, ansible-core 2.21.6). |
| ANXS.utilities | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960406, 0.9.3962 debug, ansible-core 2.21.6). |
| Aisbergg.systemd_resolved | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960390, 0.9.3962 debug, ansible-core 2.21.6). |
| Bessonov.docker-remote-api | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960425, 0.9.3962 debug, ansible-core 2.21.6). |
| HanXHX.nfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960422, 0.9.3962 debug, ansible-core 2.21.6). |
| Islandora-Devops.keymaster | ✅ Clean (ubuntu, round29960439, 0.9.3962 debug, ansible-core 2.21.6). |
| Oefenweb.mailhog | ✅ Clean (ubuntu, round29960389, 0.9.3962 debug, ansible-core 2.21.6). |
| RedHatOfficial.rhel8_anssi_bp28_intermediary | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960437, 0.9.3962 debug, ansible-core 2.21.6). |
| Stouts.memcached | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960436, 0.9.3962 debug, ansible-core 2.21.6). |
| ZeroDowntime.environment | ✅ Clean (ubuntu, round29960365, 0.9.3962 debug, ansible-core 2.21.6). |
| adfinis.icinga2_web | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960421, 0.9.3962 debug, ansible-core 2.21.6). |
| ajholanda.vscode | ✅ Clean (rocky, round29960374, 0.9.3962 debug, ansible-core 2.21.6). |
| alivx.cis_ubuntu_20_04_ansible | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960410, 0.9.3962 debug, ansible-core 2.21.6). |
| amtega.gitlab_cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960411, 0.9.3962 debug, ansible-core 2.21.6). |
| amtega.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960393, 0.9.3962 debug, ansible-core 2.21.6). |
| andrewrothstein.cephadm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960434, 0.9.3962 debug, ansible-core 2.21.6). |
| andrewrothstein.couchdb-lucene | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960414, 0.9.3962 debug, ansible-core 2.21.6). |
| andrewrothstein.docker_buildx | ✅ Clean (ubuntu, round29960349, 0.9.3962 debug, ansible-core 2.21.6). |
| andrewrothstein.stunnel | ✅ Clean (rocky, round29960470, 0.9.3965 debug, ansible-core 2.21.6). |
| ansible-role.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960407, 0.9.3962 debug, ansible-core 2.21.6). |
| apolloclark.crontab | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960364, 0.9.3962 debug, ansible-core 2.21.6). |
| apolloclark.nano_highlighting | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960471, 0.9.3965 debug, ansible-core 2.21.6). |
| arruko.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960377, 0.9.3962 debug, ansible-core 2.21.6). |
| bassinator.scratch_mqtt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960385, 0.9.3962 debug, ansible-core 2.21.6). |
| besmirzanaj.ansible_role_avast_antivirus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960413, 0.9.3962 debug, ansible-core 2.21.6). |
| bradfordwagner.terraform | ✅ Clean (rocky, round29960424, 0.9.3962 debug, ansible-core 2.21.6). |
| bradfordwagner.vault | ✅ Clean (rocky, round29960382, 0.9.3962 debug, ansible-core 2.21.6). |
| bruvv.zsh_antigen | ✅ Clean (ubuntu, round29960423, 0.9.3962 debug, ansible-core 2.21.6). |
| buluma.packer | ✅ Clean (rocky, round29960426, 0.9.3962 debug, ansible-core 2.21.6). |
| calvinbui.ansible_nut | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960367, 0.9.3962 debug, ansible-core 2.21.6). |
| capitanh.oraclejdk-ansible-role | ✅ Clean (ubuntu, round29960359, 0.9.3962 debug, ansible-core 2.21.6). |
| cetic.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960358, 0.9.3962 debug, ansible-core 2.21.6). |
| constrict0r.basik | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960347, 0.9.3962 debug, ansible-core 2.21.6). |
| cyberitas.apache24 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960379, 0.9.3962 debug, ansible-core 2.21.6). |
| cypreess.buildpack-django-app | ✅ Clean (rocky, round29960376, 0.9.3962 debug, ansible-core 2.21.6). |
| cypreess.postgres | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960346, 0.9.3962 debug, ansible-core 2.21.6). |
| daniel-rhoades.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960344, 0.9.3962 debug, ansible-core 2.21.6). |
| dochang.lsbrelease | ✅ Clean (ubuntu, round29960357, 0.9.3962 debug, ansible-core 2.21.6). |
| dottgonzo.add_ubuntu_ansible_extras | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960378, 0.9.3962 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_docker_add_network | ✅ Clean (ubuntu, round29960401, 0.9.3962 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_init_k8s_cluster_with_metallb_and_calico | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960432, 0.9.3962 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_set_disk_mounts | ✅ Clean (ubuntu, round29960409, 0.9.3962 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_set_ubuntu_timezone | ✅ Clean (rocky, round29960416, 0.9.3962 debug, ansible-core 2.21.6). |
| drhelius.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960398, 0.9.3962 debug, ansible-core 2.21.6). |
| eendroroy.pyenv | ✅ Clean (ubuntu, round29960431, 0.9.3962 debug, ansible-core 2.21.6). |
| elan.shibboleth | ✅ Clean (ubuntu, round29960429, 0.9.3962 debug, ansible-core 2.21.6). |
| exphost.named | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960400, 0.9.3962 debug, ansible-core 2.21.6). |
| f500.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960430, 0.9.3962 debug, ansible-core 2.21.6). |
| fcsonline.port-knocking | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960363, 0.9.3962 debug, ansible-core 2.21.6). |
| fiaasco.solr | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960396, 0.9.3962 debug, ansible-core 2.21.6). |
| fubarhouse.python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960402, 0.9.3962 debug, ansible-core 2.21.6). |
| hashbangcode.drush | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960394, 0.9.3962 debug, ansible-core 2.21.6). |
| hxpro.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960405, 0.9.3962 debug, ansible-core 2.21.6). |
| hxpro.selinux | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960356, 0.9.3962 debug, ansible-core 2.21.6). |
| idealista.kafka-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960428, 0.9.3962 debug, ansible-core 2.21.6). |
| ipr-cnrs.debian_security | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960408, 0.9.3962 debug, ansible-core 2.21.6). |
| kentrino.dotfiles | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960419, 0.9.3962 debug, ansible-core 2.21.6). |
| kh-eek.ghostscript | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960403, 0.9.3962 debug, ansible-core 2.21.6). |
| kosalaat.oracle_install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960415, 0.9.3962 debug, ansible-core 2.21.6). |
| kotarella1110.awscli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960404, 0.9.3962 debug, ansible-core 2.21.6). |
| kurron.node-js | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960397, 0.9.3962 debug, ansible-core 2.21.6). |
| locp.odoo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960412, 0.9.3962 debug, ansible-core 2.21.6). |
| marcusianlevine.sbt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960355, 0.9.3962 debug, ansible-core 2.21.6). |
| marvel-nccr.libxc | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960372, 0.9.3962 debug, ansible-core 2.21.6). |
| mimacom.crowd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960360, 0.9.3962 debug, ansible-core 2.21.6). |
| mirasrael.consul | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960370, 0.9.3962 debug, ansible-core 2.21.6). |
| moletti.sysctl | ✅ Clean (ubuntu, round29960433, 0.9.3962 debug, ansible-core 2.21.6). |
| mrlesmithjr.ansible-observium | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960375, 0.9.3962 debug, ansible-core 2.21.6). |
| mrlesmithjr.suricata | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960417, 0.9.3962 debug, ansible-core 2.21.6). |
| nephelaiio.golang | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960380, 0.9.3962 debug, ansible-core 2.21.6). |
| nilsmeyer.debootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960348, 0.9.3962 debug, ansible-core 2.21.6). |
| nwoetzel.java-oracle | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960384, 0.9.3962 debug, ansible-core 2.21.6). |
| opentelekomcloud_infra.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960418, 0.9.3962 debug, ansible-core 2.21.6). |
| opsta.nfs_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960388, 0.9.3962 debug, ansible-core 2.21.6). |
| oussemos.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960351, 0.9.3962 debug, ansible-core 2.21.6). |
| particledecay.asdf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960387, 0.9.3962 debug, ansible-core 2.21.6). |
| poppen.iptables_legacy | ✅ Clean (ubuntu, round29960353, 0.9.3962 debug, ansible-core 2.21.6). |
| pylabs.python3 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960373, 0.9.3962 debug, ansible-core 2.21.6). |
| route1337.manage_cloudflared | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960427, 0.9.3962 debug, ansible-core 2.21.6). |
| sh0shin.doas | ✅ Clean (rocky, round29960352, 0.9.3962 debug, ansible-core 2.21.6). |
| sh0shin.motd | ✅ Clean (rocky, round29960368, 0.9.3962 debug, ansible-core 2.21.6). |
| sh0shin.openssh | ✅ Clean (ubuntu, round29960383, 0.9.3962 debug, ansible-core 2.21.6). |
| sig-ansible.about | ✅ Clean (rocky, round29960362, 0.9.3962 debug, ansible-core 2.21.6). |
| solutionDrive.deployment | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960440, 0.9.3962 debug, ansible-core 2.21.6). |
| solutionDrive.server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960371, 0.9.3962 debug, ansible-core 2.21.6). |
| solutionDrive.server_access | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960391, 0.9.3962 debug, ansible-core 2.21.6). |
| solutionDrive.shell | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960420, 0.9.3962 debug, ansible-core 2.21.6). |
| sweet-tooth-clojure.clojure-uberjar-webapp-app | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960354, 0.9.3962 debug, ansible-core 2.21.6). |
| sweet-tooth-clojure.clojure-uberjar-webapp-nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960381, 0.9.3962 debug, ansible-core 2.21.6). |
| thorian93.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960361, 0.9.3962 debug, ansible-core 2.21.6). |
| thulium_drake.ansible_semaphore | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960597, 0.9.3967 debug, ansible-core 2.21.6). |
| trombik.zabbix_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960435, 0.9.3962 debug, ansible-core 2.21.6). |
| vbotka.freebsd_packages | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960350, 0.9.3962 debug, ansible-core 2.21.6). |
| veselahouba.zammad | ✅ Clean (ubuntu, round29960395, 0.9.3962 debug, ansible-core 2.21.6). |
| weareinteractive.php5 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960345, 0.9.3962 debug, ansible-core 2.21.6). |
| wesmarcum.openssh | ✅ Clean (ubuntu, round29960399, 0.9.3962 debug, ansible-core 2.21.6). |
| wrboyce.snmpd | ✅ Clean (ubuntu, round29960369, 0.9.3962 debug, ansible-core 2.21.6). |
| ziobombo.ansible_shorewall | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960392, 0.9.3962 debug, ansible-core 2.21.6). |
| Amygos.nethserver_vagrant_base_setup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960481, 0.9.3965 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.elastic-stack-install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960474, 0.9.3965 debug, ansible-core 2.21.6). |
| ElaoInfra.apt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960524, 0.9.3965 debug, ansible-core 2.21.6). |
| ElaoInfra.phantomjs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960566, 0.9.3965 debug, ansible-core 2.21.6). |
| ElaoInfra.phpmyadmin | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960558, 0.9.3965 debug, ansible-core 2.21.6). |
| Oefenweb.rstudio | ✅ Clean (ubuntu, round29960541, 0.9.3965 debug, ansible-core 2.21.6). |
| Turgon37_prometheus_exporter | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29960501, 0.9.3965 debug, ansible-core 2.21.6). |
| abelboldu.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960521, 0.9.3965 debug, ansible-core 2.21.6). |
| aboveops.ct_docker_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960545, 0.9.3965 debug, ansible-core 2.21.6). |
| ajholanda.googlechrome | ✅ Clean (rocky, round29960518, 0.9.3965 debug, ansible-core 2.21.6). |
| almaops.pkg_install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960565, 0.9.3965 debug, ansible-core 2.21.6). |
| alvistack.virtualbox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960539, 0.9.3965 debug, ansible-core 2.21.6). |
| amaabca.locale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960520, 0.9.3965 debug, ansible-core 2.21.6). |
| amtega.cobbler | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960503, 0.9.3965 debug, ansible-core 2.21.6). |
| amtega.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960537, 0.9.3965 debug, ansible-core 2.21.6). |
| andock-ci.server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960522, 0.9.3965 debug, ansible-core 2.21.6). |
| andrewrothstein.docker-swarm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960555, 0.9.3965 debug, ansible-core 2.21.6). |
| andrewrothstein.influxdb2 | ✅ Clean (ubuntu, round29960535, 0.9.3965 debug, ansible-core 2.21.6). |
| antmelekhin.jira | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960543, 0.9.3965 debug, ansible-core 2.21.6). |
| apolloclark.aws_cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960551, 0.9.3965 debug, ansible-core 2.21.6). |
| baztian.dev_tools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960559, 0.9.3965 debug, ansible-core 2.21.6). |
| baztian.vscode | ✅ Clean (ubuntu, round29960507, 0.9.3965 debug, ansible-core 2.21.6). |
| binarytemple.java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960544, 0.9.3965 debug, ansible-core 2.21.6). |
| brucellino.bastion | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960557, 0.9.3965 debug, ansible-core 2.21.6). |
| buluma.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960540, 0.9.3965 debug, ansible-core 2.21.6). |
| buluma.htpasswd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960502, 0.9.3965 debug, ansible-core 2.21.6). |
| calvinbui.ansible_unifi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960513, 0.9.3965 debug, ansible-core 2.21.6). |
| carandclassic.inbucket | ✅ Clean (ubuntu, round29960505, 0.9.3965 debug, ansible-core 2.21.6). |
| chilcano.apache-nifi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960499, 0.9.3965 debug, ansible-core 2.21.6). |
| cliffano.droplet-docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960476, 0.9.3965 debug, ansible-core 2.21.6). |
| cliffano.newrelic-unix | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960485, 0.9.3965 debug, ansible-core 2.21.6). |
| clouddrove.ansible_role_docker_jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960493, 0.9.3965 debug, ansible-core 2.21.6). |
| clusterfrak.nginx | ✅ Clean (rocky, round29960512, 0.9.3965 debug, ansible-core 2.21.6). |
| cmprescott.dnsmasq | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960504, 0.9.3965 debug, ansible-core 2.21.6). |
| coglinev3.virtualbox | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960500, 0.9.3965 debug, ansible-core 2.21.6). |
| coopdevs.mailhog_basic_auth_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960529, 0.9.3965 debug, ansible-core 2.21.6). |
| criecm.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960562, 0.9.3965 debug, ansible-core 2.21.6). |
| danbohea.macos-spelling | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960475, 0.9.3965 debug, ansible-core 2.21.6). |
| davidalger.composer | ✅ Clean (ubuntu, round29960531, 0.9.3965 debug, ansible-core 2.21.6). |
| dgibbs64.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960538, 0.9.3965 debug, ansible-core 2.21.6). |
| disaster.lvm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960526, 0.9.3965 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_add_ssh_authorized_key | ✅ Clean (ubuntu, round29960509, 0.9.3965 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_deploy_docker_compose | ✅ Clean (rocky, round29960514, 0.9.3965 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_git_clone_repos | ✅ Clean (ubuntu, round29960473, 0.9.3965 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_mkdirp_with_permissions | ✅ Clean (rocky, round29960480, 0.9.3965 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_set_docker_swarm_node_labels | ✅ Clean (ubuntu, round29960495, 0.9.3965 debug, ansible-core 2.21.6). |
| ecgalaxy.jmeter | ✅ Clean (rocky, round29960490, 0.9.3965 debug, ansible-core 2.21.6). |
| erasme.rbenv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960479, 0.9.3965 debug, ansible-core 2.21.6). |
| fpiesche.raspi_setup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960598, 0.9.3967 debug, ansible-core 2.21.6). |
| fzsys.glusterfs | ✅ Clean (rocky, round29960530, 0.9.3965 debug, ansible-core 2.21.6). |
| gavika.easy_rsa | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960548, 0.9.3965 debug, ansible-core 2.21.6). |
| idealista.vips_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960525, 0.9.3965 debug, ansible-core 2.21.6). |
| ihmels.rpmfusion_repo | ✅ Clean (rocky, round29960486, 0.9.3965 debug, ansible-core 2.21.6). |
| inofix.yapkg | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960542, 0.9.3965 debug, ansible-core 2.21.6). |
| iphizic.remna-server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960532, 0.9.3965 debug, ansible-core 2.21.6). |
| jaredzieche.sshuttle | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960478, 0.9.3965 debug, ansible-core 2.21.6). |
| johnpion.pve | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960516, 0.9.3965 debug, ansible-core 2.21.6). |
| juju4.dnscryptproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960510, 0.9.3965 debug, ansible-core 2.21.6). |
| kentrino.peco | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960477, 0.9.3965 debug, ansible-core 2.21.6). |
| kun432.build-essential | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960563, 0.9.3965 debug, ansible-core 2.21.6). |
| lifeofguenter.unifi_controller | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960496, 0.9.3965 debug, ansible-core 2.21.6). |
| marvinpinto.docker-nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960556, 0.9.3965 debug, ansible-core 2.21.6). |
| matic-insurance.rails-container | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960534, 0.9.3965 debug, ansible-core 2.21.6). |
| mbaran0v.ansible_role_pgbouncer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960484, 0.9.3965 debug, ansible-core 2.21.6). |
| mdklatt.python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960487, 0.9.3965 debug, ansible-core 2.21.6). |
| melvin_suter.firewalld | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960515, 0.9.3965 debug, ansible-core 2.21.6). |
| mrlesmithjr.k8s | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960506, 0.9.3965 debug, ansible-core 2.21.6). |
| mrlesmithjr.rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960494, 0.9.3965 debug, ansible-core 2.21.6). |
| oasis_roles.timezone | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960554, 0.9.3965 debug, ansible-core 2.21.6). |
| ohing504.swarmpit | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960553, 0.9.3965 debug, ansible-core 2.21.6). |
| ontic.magento | ✅ Clean (rocky, round29960482, 0.9.3965 debug, ansible-core 2.21.6). |
| opentelekomcloud_infra.kapacitor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960528, 0.9.3965 debug, ansible-core 2.21.6). |
| painless_software | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29960523, 0.9.3965 debug, ansible-core 2.21.6). |
| pludoni.wkhtmltox | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960564, 0.9.3965 debug, ansible-core 2.21.6). |
| pylabs.letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960549, 0.9.3965 debug, ansible-core 2.21.6). |
| robertdebock.etherpad | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960511, 0.9.3965 debug, ansible-core 2.21.6). |
| robertdebock.harbor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960536, 0.9.3965 debug, ansible-core 2.21.6). |
| rolehippie.auditbeat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960489, 0.9.3965 debug, ansible-core 2.21.6). |
| rolehippie.sanoid | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960492, 0.9.3965 debug, ansible-core 2.21.6). |
| rubyisbeautiful.proxy-common | ✅ Clean (ubuntu, round29960497, 0.9.3965 debug, ansible-core 2.21.6). |
| sansible.prometheus_mqtt_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960546, 0.9.3965 debug, ansible-core 2.21.6). |
| serverbee.strongswan | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960491, 0.9.3965 debug, ansible-core 2.21.6). |
| sh0shin.prerequisite | ✅ Clean (rocky, round29960552, 0.9.3965 debug, ansible-core 2.21.6). |
| shelleg.aws_cli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960547, 0.9.3965 debug, ansible-core 2.21.6). |
| solutionDrive.packages | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960472, 0.9.3965 debug, ansible-core 2.21.6). |
| solval.kubeadm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960508, 0.9.3965 debug, ansible-core 2.21.6). |
| sweet-tooth-clojure.clojure-uberjar-webapp-datomic-free | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960483, 0.9.3965 debug, ansible-core 2.21.6). |
| sys_fs.apache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960550, 0.9.3965 debug, ansible-core 2.21.6). |
| sys_fs.php_fpm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960488, 0.9.3965 debug, ansible-core 2.21.6). |
| tenequm.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960517, 0.9.3965 debug, ansible-core 2.21.6). |
| thorian93.repos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960527, 0.9.3965 debug, ansible-core 2.21.6). |
| tinyblargon.systemd | ✅ Clean (ubuntu, round29960519, 0.9.3965 debug, ansible-core 2.21.6). |
| trombik.e2guardian | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960561, 0.9.3965 debug, ansible-core 2.21.6). |
| trombik.zabbix_frontend | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960560, 0.9.3965 debug, ansible-core 2.21.6). |
| ypid.copy | ✅ Clean (rocky, round29960498, 0.9.3965 debug, ansible-core 2.21.6). |
| AdnanHodzic.python-ubuntu-bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960697, 0.9.3971 debug, ansible-core 2.21.6). |
| AdnanHodzic.system-upgrade | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960681, 0.9.3967 debug, ansible-core 2.21.6). |
| AerisCloud.rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960694, 0.9.3967 debug, ansible-core 2.21.6). |
| AgePartnership.reboot | ✅ Clean (rocky, round29960654, 0.9.3967 debug, ansible-core 2.21.6). |
| AlbanAndrieu.xvbf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960674, 0.9.3967 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.tls-cert | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960633, 0.9.3967 debug, ansible-core 2.21.6). |
| DecibelInsight.python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960655, 0.9.3967 debug, ansible-core 2.21.6). |
| ElaoInfra.env | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960629, 0.9.3967 debug, ansible-core 2.21.6). |
| ElaoInfra.make | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960653, 0.9.3967 debug, ansible-core 2.21.6). |
| ElaoInfra.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960611, 0.9.3967 debug, ansible-core 2.21.6). |
| ElaoInfra.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960602, 0.9.3967 debug, ansible-core 2.21.6). |
| ElaoInfra.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960604, 0.9.3967 debug, ansible-core 2.21.6). |
| ElaoInfra.ssh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960691, 0.9.3967 debug, ansible-core 2.21.6). |
| HomeSecExplorer.cloudflared | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960672, 0.9.3967 debug, ansible-core 2.21.6). |
| HomeSecExplorer.pihole | ✅ Clean (ubuntu, round29960601, 0.9.3967 debug, ansible-core 2.21.6). |
| OldCrowEW.hashicorp_repo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960639, 0.9.3967 debug, ansible-core 2.21.6). |
| SimpliField.spectre-meltdown-checker | ✅ Clean (ubuntu, round29960605, 0.9.3967 debug, ansible-core 2.21.6). |
| SoInteractive.system | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960627, 0.9.3967 debug, ansible-core 2.21.6). |
| SoInteractive.users | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960626, 0.9.3967 debug, ansible-core 2.21.6). |
| Turgon37.apt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960645, 0.9.3967 debug, ansible-core 2.21.6). |
| aboveops.remove_file | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960606, 0.9.3967 debug, ansible-core 2.21.6). |
| aboveops.template | ✅ Clean (ubuntu, round29960617, 0.9.3967 debug, ansible-core 2.21.6). |
| ahuffman.satellite6_manage_content_views | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960610, 0.9.3967 debug, ansible-core 2.21.6). |
| alvistack.cni_plugins | ✅ Clean (ubuntu, round29960615, 0.9.3967 debug, ansible-core 2.21.6). |
| amtega.selinux | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960643, 0.9.3967 debug, ansible-core 2.21.6). |
| andrewrothstein.cosign | ✅ Clean (ubuntu, round29960673, 0.9.3967 debug, ansible-core 2.21.6). |
| andrewrothstein.eksctl | ✅ Clean (rocky, round29960680, 0.9.3967 debug, ansible-core 2.21.6). |
| andrewrothstein.netdata | ✅ Clean (ubuntu, round29960651, 0.9.3967 debug, ansible-core 2.21.6). |
| andrewrothstein.nss_pam_ldap | ✅ Clean (rocky, round29960668, 0.9.3967 debug, ansible-core 2.21.6). |
| andrewrothstein.sshd-supervisord | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960664, 0.9.3967 debug, ansible-core 2.21.6). |
| andrewrothstein.ssl-key | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960603, 0.9.3967 debug, ansible-core 2.21.6). |
| azmelanar.sysctl | ✅ Clean (ubuntu, round29960625, 0.9.3967 debug, ansible-core 2.21.6). |
| baztian.keepass | ✅ Clean (ubuntu, round29960999, 0.9.3975 debug, ansible-core 2.21.6). |
| bodsch.icingadb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961310, 0.9.3984 debug, ansible-core 2.21.6). |
| bodsch.pacman | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960670, 0.9.3967 debug, ansible-core 2.21.6). |
| buluma.ara_api | ✅ Clean (rocky, round29960682, 0.9.3967 debug, ansible-core 2.21.6). |
| buluma.github_users | ✅ Clean (rocky, round29960622, 0.9.3967 debug, ansible-core 2.21.6). |
| chouseknecht.minishift | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960631, 0.9.3967 debug, ansible-core 2.21.6). |
| dockpack.base_postgres | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960669, 0.9.3967 debug, ansible-core 2.21.6). |
| dotstrap.fzf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960661, 0.9.3967 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_install_ubuntu_k8s_binaries | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960650, 0.9.3967 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_reset_microk8s | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960675, 0.9.3967 debug, ansible-core 2.21.6). |
| dottgonzo.remove_system_swap | ✅ Clean (ubuntu, round29960649, 0.9.3967 debug, ansible-core 2.21.6). |
| ggiinnoo.cron | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960671, 0.9.3967 debug, ansible-core 2.21.6). |
| gi-yt.docker_compose_declarative | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960646, 0.9.3967 debug, ansible-core 2.21.6). |
| gzm55.smart_ssh_pipelining | ❌ Divergent - issue #3129 (rocky, round29963626, 0.9.4001 debug, ansible-core 2.21.6). |
| hax0rbana_adam.ruuvi-go-gateway | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960624, 0.9.3967 debug, ansible-core 2.21.6). |
| hudecof.zabbix_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960607, 0.9.3967 debug, ansible-core 2.21.6). |
| hurricanehrndz.nvim | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960665, 0.9.3967 debug, ansible-core 2.21.6). |
| idealista.prometheus_haproxy_exporter_role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960630, 0.9.3967 debug, ansible-core 2.21.6). |
| infra_monkey.freeipa_backup | ✅ Clean (rocky, round29960608, 0.9.3967 debug, ansible-core 2.21.6). |
| infra_monkey.webhook_notify | ✅ Clean (ubuntu, round29960667, 0.9.3967 debug, ansible-core 2.21.6). |
| jimeh.adguardhome | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960677, 0.9.3967 debug, ansible-core 2.21.6). |
| jtyr.resolv_conf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960652, 0.9.3967 debug, ansible-core 2.21.6). |
| juju4.ipsumdump | ✅ Clean (rocky, round29960628, 0.9.3967 debug, ansible-core 2.21.6). |
| kosssi.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960620, 0.9.3967 debug, ansible-core 2.21.6). |
| kso512.checkmk_agent | ✅ Clean (ubuntu, round29960623, 0.9.3967 debug, ansible-core 2.21.6). |
| kurron.time | ✅ Clean (rocky, round29960662, 0.9.3967 debug, ansible-core 2.21.6). |
| laniakea.luks_encryption | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960621, 0.9.3967 debug, ansible-core 2.21.6). |
| mauromedda.ansible_role_terraform | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960676, 0.9.3967 debug, ansible-core 2.21.6). |
| mitre.mongo-stig | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960679, 0.9.3967 debug, ansible-core 2.21.6). |
| mivek.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960698, 0.9.3971 debug, ansible-core 2.21.6). |
| mrlesmithjr.manage-ssh-keys | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960685, 0.9.3967 debug, ansible-core 2.21.6). |
| nginxinc.nginx_unit | ✅ Clean (ubuntu, round29960619, 0.9.3967 debug, ansible-core 2.21.6). |
| ofersadan85.ofersadan | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960678, 0.9.3967 debug, ansible-core 2.21.6). |
| opichon.docker_traefik | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960634, 0.9.3967 debug, ansible-core 2.21.6). |
| opsta.ansible_trendmicro_ds | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960635, 0.9.3967 debug, ansible-core 2.21.6). |
| opsta.kafka | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960684, 0.9.3967 debug, ansible-core 2.21.6). |
| opsta.memcached | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960666, 0.9.3967 debug, ansible-core 2.21.6). |
| pandemonium1986.stern | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960637, 0.9.3967 debug, ansible-core 2.21.6). |
| paulfantom.kiosk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960687, 0.9.3967 debug, ansible-core 2.21.6). |
| pddg.anyenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960692, 0.9.3967 debug, ansible-core 2.21.6). |
| pgvillage.rustfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960609, 0.9.3967 debug, ansible-core 2.21.6). |
| phansible.sqlite | ✅ Clean (rocky, round29960636, 0.9.3967 debug, ansible-core 2.21.6). |
| philnewm.local_users | ✅ Clean (rocky, round29960640, 0.9.3967 debug, ansible-core 2.21.6). |
| pinkeen.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960613, 0.9.3967 debug, ansible-core 2.21.6). |
| plopoyop.stalwart | ❌ Divergent (rocky, round29960612, 0.9.3967 debug, ansible-core 2.21.6). |
| poppen.docker_tls | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960659, 0.9.3967 debug, ansible-core 2.21.6). |
| portworx.portworx-defaults | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960686, 0.9.3967 debug, ansible-core 2.21.6). |
| practical-ansible.nginx_redirect | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960647, 0.9.3967 debug, ansible-core 2.21.6). |
| ragingbal.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960693, 0.9.3967 debug, ansible-core 2.21.6). |
| respawner.netbox | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960690, 0.9.3967 debug, ansible-core 2.21.6). |
| rgibert.single_binary_service | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960641, 0.9.3967 debug, ansible-core 2.21.6). |
| sansible.prometheus_cloudwatch_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960656, 0.9.3967 debug, ansible-core 2.21.6). |
| silverlogic.acl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960600, 0.9.3967 debug, ansible-core 2.21.6). |
| silverlogic.ulimit | ✅ Clean (ubuntu, round29960663, 0.9.3967 debug, ansible-core 2.21.6). |
| silviuvulcan.activemq | ✅ Clean (rocky, round29960648, 0.9.3967 debug, ansible-core 2.21.6). |
| snieking.keystore_truststore | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960599, 0.9.3967 debug, ansible-core 2.21.6). |
| tgagor.spotify | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960683, 0.9.3967 debug, ansible-core 2.21.6). |
| thulium_drake.request_tracker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960632, 0.9.3967 debug, ansible-core 2.21.6). |
| totaldebug.hassio | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960618, 0.9.3967 debug, ansible-core 2.21.6). |
| trombik.hostname | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960689, 0.9.3967 debug, ansible-core 2.21.6). |
| veselahouba.patroni | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960644, 0.9.3967 debug, ansible-core 2.21.6). |
| victorock.tower_setup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960642, 0.9.3967 debug, ansible-core 2.21.6). |
| yurihs.borg_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960688, 0.9.3967 debug, ansible-core 2.21.6). |
| zaxos.guacamole-ansible-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960658, 0.9.3967 debug, ansible-core 2.21.6). |
| 0x0i.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960783, 0.9.3971 debug, ansible-core 2.21.6). |
| Aplyca.MySQL | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960712, 0.9.3971 debug, ansible-core 2.21.6). |
| City-of-Bloomington.linux | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960768, 0.9.3971 debug, ansible-core 2.21.6). |
| CoffeeITWorks.ansible_nagios4_checkmk_livestatus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960784, 0.9.3971 debug, ansible-core 2.21.6). |
| ElaoInfra.curl | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960717, 0.9.3971 debug, ansible-core 2.21.6). |
| ElaoInfra.files | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960705, 0.9.3971 debug, ansible-core 2.21.6). |
| ElaoInfra.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960737, 0.9.3971 debug, ansible-core 2.21.6). |
| ElaoInfra.pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960735, 0.9.3971 debug, ansible-core 2.21.6). |
| L-P.acmetool | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960748, 0.9.3971 debug, ansible-core 2.21.6). |
| NocteDefensor.ludus_tailscale | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960769, 0.9.3971 debug, ansible-core 2.21.6). |
| Tronde.ansible_role_rhel_patchmanagement | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960776, 0.9.3971 debug, ansible-core 2.21.6). |
| Turgon37.cron | ✅ Clean (ubuntu, round29960719, 0.9.3971 debug, ansible-core 2.21.6). |
| acandid.mariadb_apache_wordpress | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960791, 0.9.3971 debug, ansible-core 2.21.6). |
| acropia.httpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960792, 0.9.3971 debug, ansible-core 2.21.6). |
| adarnimrod.php5 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960744, 0.9.3971 debug, ansible-core 2.21.6). |
| adrianjuhl.lss | ✅ Clean (rocky, round29960750, 0.9.3971 debug, ansible-core 2.21.6). |
| alexanderjardim.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960869, 0.9.3972 debug, ansible-core 2.21.6). |
| almaops.ct_docker_registry | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960736, 0.9.3971 debug, ansible-core 2.21.6). |
| almaops.ct_mysqld_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960728, 0.9.3971 debug, ansible-core 2.21.6). |
| almaops.pip_install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960779, 0.9.3971 debug, ansible-core 2.21.6). |
| amtega.check_mk_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960703, 0.9.3971 debug, ansible-core 2.21.6). |
| andrewrothstein.couchdb-backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960775, 0.9.3971 debug, ansible-core 2.21.6). |
| andrewrothstein.haveged | ✅ Clean (rocky, round29960730, 0.9.3971 debug, ansible-core 2.21.6). |
| ansible-lockdown.ubuntu18_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960788, 0.9.3971 debug, ansible-core 2.21.6). |
| ansiblebit.virtualenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960742, 0.9.3971 debug, ansible-core 2.21.6). |
| badsectorlabs.ludus_bloodhound_ce | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960726, 0.9.3971 debug, ansible-core 2.21.6). |
| bassinator.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960711, 0.9.3971 debug, ansible-core 2.21.6). |
| bmeme.mule | ✅ Clean (rocky, round29960734, 0.9.3971 debug, ansible-core 2.21.6). |
| cchurch.win-ec2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960758, 0.9.3971 debug, ansible-core 2.21.6). |
| clayman74.docker | ✅ Clean (rocky, round29960716, 0.9.3971 debug, ansible-core 2.21.6). |
| cloudweeb.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960778, 0.9.3971 debug, ansible-core 2.21.6). |
| cristian04.ansible-role-credstash-store | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960794, 0.9.3971 debug, ansible-core 2.21.6). |
| croissant.git | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960723, 0.9.3971 debug, ansible-core 2.21.6). |
| cyberitas.common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960770, 0.9.3971 debug, ansible-core 2.21.6). |
| cyberitas.php72_remi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960780, 0.9.3971 debug, ansible-core 2.21.6). |
| danielmschmidt.ansible_docker_systemd_traefik_service | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960777, 0.9.3971 debug, ansible-core 2.21.6). |
| darexsu.lemp | ✅ Clean (ubuntu, round29960725, 0.9.3971 debug, ansible-core 2.21.6). |
| davidalger.selinux | ✅ Clean (rocky, round29960782, 0.9.3971 debug, ansible-core 2.21.6). |
| deimosfr.coreos-kubernetes | ✅ Clean (ubuntu, round29960793, 0.9.3971 debug, ansible-core 2.21.6). |
| dfarrell07.opendaylight | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960713, 0.9.3971 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_reset_k8s | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960720, 0.9.3971 debug, ansible-core 2.21.6). |
| eNiXHosting.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960721, 0.9.3971 debug, ansible-core 2.21.6). |
| ecchong.microsoft_packages | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960790, 0.9.3971 debug, ansible-core 2.21.6). |
| egis_kevin.java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960702, 0.9.3971 debug, ansible-core 2.21.6). |
| enricorufnak.composer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960745, 0.9.3971 debug, ansible-core 2.21.6). |
| exphost.ssl_generator | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960743, 0.9.3971 debug, ansible-core 2.21.6). |
| f500.memcached | ✅ Clean (ubuntu, round29960759, 0.9.3971 debug, ansible-core 2.21.6). |
| fcastello.raspberrypi_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960789, 0.9.3971 debug, ansible-core 2.21.6). |
| gavika.aws_cloudwatchagent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960709, 0.9.3971 debug, ansible-core 2.21.6). |
| githubixx.cilium_kubernetes | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960739, 0.9.3971 debug, ansible-core 2.21.6). |
| hoplacloud.proftpd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960781, 0.9.3971 debug, ansible-core 2.21.6). |
| idealista.grafana_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960767, 0.9.3971 debug, ansible-core 2.21.6). |
| jeffbr13.ipfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960715, 0.9.3971 debug, ansible-core 2.21.6). |
| joenyland.wireguard | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960707, 0.9.3971 debug, ansible-core 2.21.6). |
| jsecchiero.cowsay | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960764, 0.9.3971 debug, ansible-core 2.21.6). |
| kaos2oak.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960710, 0.9.3971 debug, ansible-core 2.21.6). |
| kbrebanov.dkms | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960706, 0.9.3971 debug, ansible-core 2.21.6). |
| kbrebanov.epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960747, 0.9.3971 debug, ansible-core 2.21.6). |
| kompasmedia.networking | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960701, 0.9.3971 debug, ansible-core 2.21.6). |
| lean_delivery.endeca_toolsandframeworks | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960774, 0.9.3971 debug, ansible-core 2.21.6). |
| lotusnoir.repo-epel | ✅ Clean (ubuntu, round29960757, 0.9.3971 debug, ansible-core 2.21.6). |
| martineg.spacewalk-client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960761, 0.9.3971 debug, ansible-core 2.21.6). |
| mats116.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960760, 0.9.3971 debug, ansible-core 2.21.6). |
| mauromedda.ansible_role_tar | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960771, 0.9.3971 debug, ansible-core 2.21.6). |
| melvin_suter.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960732, 0.9.3971 debug, ansible-core 2.21.6). |
| melvin_suter.web_stack_deployment | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960773, 0.9.3971 debug, ansible-core 2.21.6). |
| mlabouardy.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960746, 0.9.3971 debug, ansible-core 2.21.6). |
| mrlesmithjr.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960741, 0.9.3971 debug, ansible-core 2.21.6). |
| nansencenter.django | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960765, 0.9.3971 debug, ansible-core 2.21.6). |
| narbutas_ansible_python37_centos7 | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29960772, 0.9.3971 debug, ansible-core 2.21.6). |
| nephelaiio.foreman_repo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960714, 0.9.3971 debug, ansible-core 2.21.6). |
| nickjj.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960754, 0.9.3971 debug, ansible-core 2.21.6). |
| noobient.setfcontext | ✅ Clean (ubuntu, round29960729, 0.9.3971 debug, ansible-core 2.21.6). |
| notmycloud.systemd_unit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960766, 0.9.3971 debug, ansible-core 2.21.6). |
| opsta.uchiwa | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960727, 0.9.3971 debug, ansible-core 2.21.6). |
| opsta.zookeeper | ✅ Clean (ubuntu, round29960749, 0.9.3971 debug, ansible-core 2.21.6). |
| overipio.splunk-universalforwarder | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960786, 0.9.3971 debug, ansible-core 2.21.6). |
| puller23.ownca | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960740, 0.9.3971 debug, ansible-core 2.21.6). |
| pylabs.letsencrypt_auth | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960731, 0.9.3971 debug, ansible-core 2.21.6). |
| robertdebock.cntlm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960738, 0.9.3971 debug, ansible-core 2.21.6). |
| robertdebock.dsvpn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960752, 0.9.3971 debug, ansible-core 2.21.6). |
| robertdebock.gotop | ✅ Clean (ubuntu, round29960763, 0.9.3971 debug, ansible-core 2.21.6). |
| robertdebock.snort | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960787, 0.9.3971 debug, ansible-core 2.21.6). |
| robertdebock.subversion | ✅ Clean (ubuntu, round29960753, 0.9.3971 debug, ansible-core 2.21.6). |
| romaincabassot.ansible-ocsinventory-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960722, 0.9.3971 debug, ansible-core 2.21.6). |
| scathatheworm.net-snmp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960785, 0.9.3971 debug, ansible-core 2.21.6). |
| sh0shin.ntp | ✅ Clean (rocky, round29960708, 0.9.3971 debug, ansible-core 2.21.6). |
| stancel.add-job-to-bareos-director | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960704, 0.9.3971 debug, ansible-core 2.21.6). |
| stuvusIT.systemd-journald | ✅ Clean (rocky, round29960756, 0.9.3971 debug, ansible-core 2.21.6). |
| tecnativa.ansible_test_playground | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960755, 0.9.3971 debug, ansible-core 2.21.6). |
| vahubert.squid | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960718, 0.9.3971 debug, ansible-core 2.21.6). |
| vaibhavpage.ansible_proxify | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960762, 0.9.3971 debug, ansible-core 2.21.6). |
| vbotka.linux_lib | ✅ Clean (rocky, round29960724, 0.9.3971 debug, ansible-core 2.21.6). |
| wrboyce.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960733, 0.9.3971 debug, ansible-core 2.21.6). |
| 10forge.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960936, 0.9.3972 debug, ansible-core 2.21.6). |
| AdopteUnOps.mysql-docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960956, 0.9.3972 debug, ansible-core 2.21.6). |
| ChristopherDavenport.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960913, 0.9.3972 debug, ansible-core 2.21.6). |
| Dalee.bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960864, 0.9.3972 debug, ansible-core 2.21.6). |
| ElaoInfra.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960923, 0.9.3972 debug, ansible-core 2.21.6). |
| ElaoInfra.logio | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960922, 0.9.3972 debug, ansible-core 2.21.6). |
| ElaoInfra.phppgadmin | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960895, 0.9.3972 debug, ansible-core 2.21.6). |
| ElaoInfra.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960947, 0.9.3972 debug, ansible-core 2.21.6). |
| ElaoInfra.python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960883, 0.9.3972 debug, ansible-core 2.21.6). |
| Maarc.rh-jboss-eap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960882, 0.9.3972 debug, ansible-core 2.21.6). |
| Oefenweb.nagios_client | ✅ Clean (ubuntu, round29960919, 0.9.3972 debug, ansible-core 2.21.6). |
| Oefenweb.virtualbox | ✅ Clean (ubuntu, round29960863, 0.9.3972 debug, ansible-core 2.21.6). |
| SoInteractive.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960957, 0.9.3972 debug, ansible-core 2.21.6). |
| SphericalElephant.shorewall | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960872, 0.9.3972 debug, ansible-core 2.21.6). |
| WeslleyMiler.balancer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960890, 0.9.3972 debug, ansible-core 2.21.6). |
| acandid.nginx | ✅ Clean (ubuntu, round29960921, 0.9.3972 debug, ansible-core 2.21.6). |
| ahuffman.hosts | ✅ Clean (rocky, round29960874, 0.9.3972 debug, ansible-core 2.21.6). |
| alvistack.chrome | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960877, 0.9.3972 debug, ansible-core 2.21.6). |
| andrelohmann.gitlab_docker_runner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960884, 0.9.3972 debug, ansible-core 2.21.6). |
| andrewrothstein.influxdb | ✅ Clean (rocky, round29960902, 0.9.3972 debug, ansible-core 2.21.6). |
| andrewrothstein.logstash | ✅ Clean (ubuntu, round29960945, 0.9.3972 debug, ansible-core 2.21.6). |
| andrewrothstein.packer_plugin | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960873, 0.9.3972 debug, ansible-core 2.21.6). |
| antmelekhin.docker | ✅ Clean (ubuntu, round29960943, 0.9.3972 debug, ansible-core 2.21.6). |
| baztian.js | ❌ Divergent - issue #3126 (ubuntu, round29963627, 0.9.4001 debug, ansible-core 2.21.6). |
| brucellino.cvmfs_client_2-2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960944, 0.9.3972 debug, ansible-core 2.21.6). |
| brucellino.fgapi-db | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960952, 0.9.3972 debug, ansible-core 2.21.6). |
| brucellino.ui | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960953, 0.9.3972 debug, ansible-core 2.21.6). |
| calvinbui.ansible_java | ✅ Clean (ubuntu, round29960931, 0.9.3972 debug, ansible-core 2.21.6). |
| charliemaiors.rclone_ansible | ✅ Clean (ubuntu, round29960941, 0.9.3972 debug, ansible-core 2.21.6). |
| codeyourinfra.docker_compose | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960896, 0.9.3972 debug, ansible-core 2.21.6). |
| cognifloyd.grub-config | ✅ Clean (rocky, round29960916, 0.9.3972 debug, ansible-core 2.21.6). |
| crivetimihai.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960959, 0.9.3972 debug, ansible-core 2.21.6). |
| diodonfrost.haproxy | ✅ Clean (rocky, round29960910, 0.9.3972 debug, ansible-core 2.21.6). |
| dockpack.base_boost | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960912, 0.9.3972 debug, ansible-core 2.21.6). |
| eddyh85.linux_domain_mgmt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960885, 0.9.3972 debug, ansible-core 2.21.6). |
| enalean.Tuleap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960908, 0.9.3972 debug, ansible-core 2.21.6). |
| exphost.resolv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960948, 0.9.3972 debug, ansible-core 2.21.6). |
| f500.ufw_rules | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960878, 0.9.3972 debug, ansible-core 2.21.6). |
| freehck.redis_standalone | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960911, 0.9.3972 debug, ansible-core 2.21.6). |
| githubixx.cni | ✅ Clean (rocky, round29960950, 0.9.3972 debug, ansible-core 2.21.6). |
| govcloud.ad | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960918, 0.9.3972 debug, ansible-core 2.21.6). |
| gzm55.local_ansible_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960893, 0.9.3972 debug, ansible-core 2.21.6). |
| haghighi_ahmad.bootstrap | ✅ Clean (rocky, round29960938, 0.9.3972 debug, ansible-core 2.21.6). |
| hoplacloud.linuxbase | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960894, 0.9.3972 debug, ansible-core 2.21.6). |
| iancleary.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960925, 0.9.3972 debug, ansible-core 2.21.6). |
| indigo-dc.kubernetes | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960942, 0.9.3972 debug, ansible-core 2.21.6). |
| issmirnov.dotfiles | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960914, 0.9.3972 debug, ansible-core 2.21.6). |
| itnok.install_nvm_ubuntu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960920, 0.9.3972 debug, ansible-core 2.21.6). |
| joenyland.updates | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960939, 0.9.3972 debug, ansible-core 2.21.6). |
| jonaspammer.checkmk_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961002, 0.9.3975 debug, ansible-core 2.21.6). |
| kaos2oak.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960951, 0.9.3972 debug, ansible-core 2.21.6). |
| krzysztof-magosa.strongswan | ✅ Clean (ubuntu, round29960889, 0.9.3972 debug, ansible-core 2.21.6). |
| kyleabenson.mssql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960892, 0.9.3972 debug, ansible-core 2.21.6). |
| l3d.iperf | ✅ Clean (rocky, round29960906, 0.9.3972 debug, ansible-core 2.21.6). |
| lchabert.uwsgi-systemd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960937, 0.9.3972 debug, ansible-core 2.21.6). |
| luisico.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960907, 0.9.3972 debug, ansible-core 2.21.6). |
| luisico.gitlab-ci-runner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960886, 0.9.3972 debug, ansible-core 2.21.6). |
| marcusianlevine.odbc-container | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960897, 0.9.3972 debug, ansible-core 2.21.6). |
| martinmicunda.gulp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960880, 0.9.3972 debug, ansible-core 2.21.6). |
| martinmicunda.ionic | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960871, 0.9.3972 debug, ansible-core 2.21.6). |
| marvel-nccr.ubuntu_desktop | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960862, 0.9.3972 debug, ansible-core 2.21.6). |
| matisku.teamcity-server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960901, 0.9.3972 debug, ansible-core 2.21.6). |
| mauromedda.ansible_role_epel | ✅ Clean (rocky, round29960876, 0.9.3972 debug, ansible-core 2.21.6). |
| melvin_suter.motd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960917, 0.9.3972 debug, ansible-core 2.21.6). |
| memiah.fail2ban-wordpress | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960949, 0.9.3972 debug, ansible-core 2.21.6). |
| micafer.hadoop | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960915, 0.9.3972 debug, ansible-core 2.21.6). |
| mireiawen.solarwinds_papertrail | ✅ Clean (rocky, round29960888, 0.9.3972 debug, ansible-core 2.21.6). |
| mkubenka.epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960927, 0.9.3972 debug, ansible-core 2.21.6). |
| mrlesmithjr.gitlab-runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960929, 0.9.3972 debug, ansible-core 2.21.6). |
| mrlesmithjr.logrotate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960900, 0.9.3972 debug, ansible-core 2.21.6). |
| nickjj.user | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960865, 0.9.3972 debug, ansible-core 2.21.6). |
| notmycloud.proxmox_backup_client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960930, 0.9.3972 debug, ansible-core 2.21.6). |
| ollylawrence.ansible-ncbtg | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960870, 0.9.3972 debug, ansible-core 2.21.6). |
| opichon.docker_phpmyadmin | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960898, 0.9.3972 debug, ansible-core 2.21.6). |
| oxlorg.zabbix | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960887, 0.9.3972 debug, ansible-core 2.21.6). |
| pandemonium1986.kubectx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960879, 0.9.3972 debug, ansible-core 2.21.6). |
| petzah.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960928, 0.9.3972 debug, ansible-core 2.21.6). |
| php-coder.oraclejdk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960899, 0.9.3972 debug, ansible-core 2.21.6). |
| phrosenberg.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960881, 0.9.3972 debug, ansible-core 2.21.6). |
| practical-ansible.nginx_static | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960904, 0.9.3972 debug, ansible-core 2.21.6). |
| pylabs.uwsgi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960891, 0.9.3972 debug, ansible-core 2.21.6). |
| robertdebock.earlyoom | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960946, 0.9.3972 debug, ansible-core 2.21.6). |
| rofrantz.duckdns | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960875, 0.9.3972 debug, ansible-core 2.21.6). |
| silverlogic.pgbouncer | ✅ Clean (ubuntu, round29960909, 0.9.3972 debug, ansible-core 2.21.6). |
| socketwench.users-and-groups | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960926, 0.9.3972 debug, ansible-core 2.21.6). |
| solutionDrive.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960960, 0.9.3972 debug, ansible-core 2.21.6). |
| tartansandal.awslogs-setup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960954, 0.9.3972 debug, ansible-core 2.21.6). |
| tehtbl.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960940, 0.9.3972 debug, ansible-core 2.21.6). |
| terkea.beats | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960958, 0.9.3972 debug, ansible-core 2.21.6). |
| thomo.logwatch | ✅ Clean (rocky, round29960932, 0.9.3972 debug, ansible-core 2.21.6). |
| thystips.pbis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960933, 0.9.3972 debug, ansible-core 2.21.6). |
| treykee.unifi_network_application | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29960924, 0.9.3972 debug, ansible-core 2.21.6). |
| uchida.nvidia-docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960905, 0.9.3972 debug, ansible-core 2.21.6). |
| viniciusfs.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960955, 0.9.3972 debug, ansible-core 2.21.6). |
| wtanaka.teamviewer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29960935, 0.9.3972 debug, ansible-core 2.21.6). |
| AerisCloud.collectd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961073, 0.9.3975 debug, ansible-core 2.21.6). |
| Aplyca.Apache | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961015, 0.9.3975 debug, ansible-core 2.21.6). |
| Aplyca.NodeJS | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961069, 0.9.3975 debug, ansible-core 2.21.6). |
| Azulinho.azulinho-yum-repo-rpmforge | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961028, 0.9.3975 debug, ansible-core 2.21.6). |
| ChristopherDavenport.groovy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961007, 0.9.3975 debug, ansible-core 2.21.6). |
| CoffeeITWorks.ansible_burp2_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961085, 0.9.3975 debug, ansible-core 2.21.6). |
| ElaoInfra.opcache-dashboard | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961050, 0.9.3975 debug, ansible-core 2.21.6). |
| ElaoInfra.phpredisadmin | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961065, 0.9.3975 debug, ansible-core 2.21.6). |
| FrogyYen.centos7-wordpress | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961064, 0.9.3975 debug, ansible-core 2.21.6). |
| HauptJ.ansible-role-updates | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961089, 0.9.3975 debug, ansible-core 2.21.6). |
| JelleBrouwer02.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961046, 0.9.3975 debug, ansible-core 2.21.6). |
| Lusitaniae.clamav | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961086, 0.9.3975 debug, ansible-core 2.21.6). |
| Nainterceptor.common | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961011, 0.9.3975 debug, ansible-core 2.21.6). |
| NimbleStorage.Ansinimble | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961034, 0.9.3975 debug, ansible-core 2.21.6). |
| ThorstenS-linux.packer-io | ✅ Clean (ubuntu, round29961057, 0.9.3975 debug, ansible-core 2.21.6). |
| YasuhiroABE.myfavorite-setting | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961054, 0.9.3975 debug, ansible-core 2.21.6). |
| adarnimrod.collectd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961024, 0.9.3975 debug, ansible-core 2.21.6). |
| alexanderjardim.oracle_jdk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961035, 0.9.3975 debug, ansible-core 2.21.6). |
| almaops.ct_postgres | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961056, 0.9.3975 debug, ansible-core 2.21.6). |
| almart.nginx_docker | ✅ Clean (ubuntu, round29961055, 0.9.3975 debug, ansible-core 2.21.6). |
| amaabca.deb-verify | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961026, 0.9.3975 debug, ansible-core 2.21.6). |
| amtega.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961030, 0.9.3975 debug, ansible-core 2.21.6). |
| amtega.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964893, 0.9.4025 debug, ansible-core 2.21.6). |
| andrewrothstein.cassandra-cluster | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961079, 0.9.3975 debug, ansible-core 2.21.6). |
| andrewrothstein.duckdb | ✅ Clean (rocky, round29961020, 0.9.3975 debug, ansible-core 2.21.6). |
| andrewrothstein.kubernetes-cluster | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961053, 0.9.3975 debug, ansible-core 2.21.6). |
| ansible.django-gulp-nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961037, 0.9.3975 debug, ansible-core 2.21.6). |
| armov.trellis-purge-cloudflare-cache | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961031, 0.9.3975 debug, ansible-core 2.21.6). |
| beetboxvm.phantomjs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961051, 0.9.3975 debug, ansible-core 2.21.6). |
| binarytemple.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961059, 0.9.3975 debug, ansible-core 2.21.6). |
| bplower.factorio | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961044, 0.9.3975 debug, ansible-core 2.21.6). |
| brgalloway.phpipam_api | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961084, 0.9.3975 debug, ansible-core 2.21.6). |
| buluma.squid | ✅ Clean (rocky, round29961008, 0.9.3975 debug, ansible-core 2.21.6). |
| calvinbui.ansible_haproxy_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961032, 0.9.3975 debug, ansible-core 2.21.6). |
| cloudkrafter.nexus3_config_api | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961066, 0.9.3975 debug, ansible-core 2.21.6). |
| daixijun.epel | ✅ Clean (ubuntu, round29961017, 0.9.3975 debug, ansible-core 2.21.6). |
| damianlewis.moodle | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961092, 0.9.3975 debug, ansible-core 2.21.6). |
| deimosfr.consul-template | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961029, 0.9.3975 debug, ansible-core 2.21.6). |
| easypath.generate-tls-certs | ✅ Clean (rocky, round29961042, 0.9.3975 debug, ansible-core 2.21.6). |
| ecadlabs.tezos_baker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961004, 0.9.3975 debug, ansible-core 2.21.6). |
| elan.opencast_certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961022, 0.9.3975 debug, ansible-core 2.21.6). |
| ergonlogic.aegir | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961045, 0.9.3975 debug, ansible-core 2.21.6). |
| ericmdev.libselinux-python | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961063, 0.9.3975 debug, ansible-core 2.21.6). |
| exphost.files_copier | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961025, 0.9.3975 debug, ansible-core 2.21.6). |
| gcoop-libre.apache | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961067, 0.9.3975 debug, ansible-core 2.21.6). |
| giovtorres.collectd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961083, 0.9.3975 debug, ansible-core 2.21.6). |
| hax0rbana-adam.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961091, 0.9.3975 debug, ansible-core 2.21.6). |
| hyperfoil.hyperfoil_setup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961076, 0.9.3975 debug, ansible-core 2.21.6). |
| indexima_team.ansible_indexima_install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961313, 0.9.3984 debug, ansible-core 2.21.6). |
| infra_monkey.postgresql_backup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961070, 0.9.3975 debug, ansible-core 2.21.6). |
| infrastructr.rancher_master | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961033, 0.9.3975 debug, ansible-core 2.21.6). |
| jetune.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961014, 0.9.3975 debug, ansible-core 2.21.6). |
| joenyland.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961038, 0.9.3975 debug, ansible-core 2.21.6). |
| jpnewman.elk-kibana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961018, 0.9.3975 debug, ansible-core 2.21.6). |
| jskswamy.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961016, 0.9.3975 debug, ansible-core 2.21.6). |
| kbrebanov.hostname | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961019, 0.9.3975 debug, ansible-core 2.21.6). |
| ksingh7.cosbench | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961077, 0.9.3975 debug, ansible-core 2.21.6). |
| kso512.install_check_mk_agent | ✅ Clean (rocky, round29961048, 0.9.3975 debug, ansible-core 2.21.6). |
| ktibi.ansible_role_postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961071, 0.9.3975 debug, ansible-core 2.21.6). |
| kyl191.letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961040, 0.9.3975 debug, ansible-core 2.21.6). |
| laniakea.galaxy_tools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961161, 0.9.3980 debug, ansible-core 2.21.6). |
| lciolecki.cron | ✅ Clean (ubuntu, round29961021, 0.9.3975 debug, ansible-core 2.21.6). |
| lucab85.ansible_role_log4shell | ✅ Clean (rocky, round29961052, 0.9.3975 debug, ansible-core 2.21.6). |
| mauromedda.ansible_role_terragrunt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961087, 0.9.3975 debug, ansible-core 2.21.6). |
| mbach04.nutanix_vm_provisioner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961006, 0.9.3975 debug, ansible-core 2.21.6). |
| mcgrof.create_partition | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961027, 0.9.3975 debug, ansible-core 2.21.6). |
| moletti.locale | ✅ Clean (ubuntu, round29961061, 0.9.3975 debug, ansible-core 2.21.6). |
| moletti.timezone | ✅ Clean (ubuntu, round29961039, 0.9.3975 debug, ansible-core 2.21.6). |
| mrlesmithjr.bind | ✅ Clean (ubuntu, round29961075, 0.9.3975 debug, ansible-core 2.21.6). |
| mrlesmithjr.network-tweaks | ✅ Clean (rocky, round29961010, 0.9.3975 debug, ansible-core 2.21.6). |
| mrlesmithjr.nginx | ✅ Clean (rocky, round29961072, 0.9.3975 debug, ansible-core 2.21.6). |
| noobient.file_changed | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961058, 0.9.3975 debug, ansible-core 2.21.6). |
| onksingh.ansible_role_java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961036, 0.9.3975 debug, ansible-core 2.21.6). |
| pgporada.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961060, 0.9.3975 debug, ansible-core 2.21.6). |
| piwi3910.ansible_role_monit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961094, 0.9.3975 debug, ansible-core 2.21.6). |
| robdyke.ant | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961090, 0.9.3975 debug, ansible-core 2.21.6). |
| robertdebock.mate | ✅ Clean (ubuntu, round29961093, 0.9.3975 debug, ansible-core 2.21.6). |
| rolehippie.fzf | ✅ Clean (rocky, round29961074, 0.9.3975 debug, ansible-core 2.21.6). |
| sgaunet.glab | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961005, 0.9.3975 debug, ansible-core 2.21.6). |
| shomatan.vsftpd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961047, 0.9.3975 debug, ansible-core 2.21.6). |
| softasap.sa-include | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961041, 0.9.3975 debug, ansible-core 2.21.6). |
| solutionDrive.elasticimport | ✅ Clean (ubuntu, round29961009, 0.9.3975 debug, ansible-core 2.21.6). |
| stackhpc.monasca_default_alarms | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961043, 0.9.3975 debug, ansible-core 2.21.6). |
| thydel.version-ansible | ✅ Clean (ubuntu, round29961003, 0.9.3975 debug, ansible-core 2.21.6). |
| toopy.lxc-dev | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961062, 0.9.3975 debug, ansible-core 2.21.6). |
| trombik.bundler | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961013, 0.9.3975 debug, ansible-core 2.21.6). |
| tschifftner.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961078, 0.9.3975 debug, ansible-core 2.21.6). |
| vaibhavpage.ansible_pkg_upgrade | ✅ Clean (rocky, round29961088, 0.9.3975 debug, ansible-core 2.21.6). |
| vbotka.apache | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961081, 0.9.3975 debug, ansible-core 2.21.6). |
| veselahouba.autopostgresqlbackup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961080, 0.9.3975 debug, ansible-core 2.21.6). |
| vonmecheln.vivaldi | ✅ Clean (rocky, round29961082, 0.9.3975 debug, ansible-core 2.21.6). |
| wtanaka.zsh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961023, 0.9.3975 debug, ansible-core 2.21.6). |
| 0utsider.ansible_zabbix_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961194, 0.9.3980 debug, ansible-core 2.21.6). |
| AdopteUnOps.rancher-add-host | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961217, 0.9.3980 debug, ansible-core 2.21.6). |
| AerisCloud.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961190, 0.9.3980 debug, ansible-core 2.21.6). |
| AerisCloud.redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961224, 0.9.3980 debug, ansible-core 2.21.6). |
| HadrienPatte.systemd-timers | ✅ Clean (ubuntu, round29961243, 0.9.3980 debug, ansible-core 2.21.6). |
| Jooho.image-resize | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961173, 0.9.3980 debug, ansible-core 2.21.6). |
| MindPointGroup_windows22_stig | ❌ Galaxy install failed (ubuntu, round29961240, 0.9.3980 debug, ansible-core 2.21.6). |
| SoInteractive.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961253, 0.9.3980 debug, ansible-core 2.21.6). |
| Stouts.resources | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961184, 0.9.3980 debug, ansible-core 2.21.6). |
| ZeroDowntime.rsyslog | ⚠ only INJECT_FACTS_AS_VARS deprecation warnings differ (rocky, round29961200, 0.9.3980 debug, ansible-core 2.21.6). |
| aboveops.ct_grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961193, 0.9.3980 debug, ansible-core 2.21.6). |
| almaops.ct_keycloak | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961245, 0.9.3980 debug, ansible-core 2.21.6). |
| almaops.ct_mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961164, 0.9.3980 debug, ansible-core 2.21.6). |
| almaops.mysqld | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961223, 0.9.3980 debug, ansible-core 2.21.6). |
| almart.cobaltstrike_docker | ✅ Clean (ubuntu, round29961181, 0.9.3980 debug, ansible-core 2.21.6). |
| almart.neo4j_docker | ✅ Clean (ubuntu, round29961199, 0.9.3980 debug, ansible-core 2.21.6). |
| almart.swag_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961207, 0.9.3980 debug, ansible-core 2.21.6). |
| andrewrothstein.filezilla | ✅ Clean (ubuntu, round29961175, 0.9.3980 debug, ansible-core 2.21.6). |
| andrewrothstein.nats_server | ✅ Clean (ubuntu, round29961251, 0.9.3980 debug, ansible-core 2.21.6). |
| ansible-lockdown.suse15_cis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961225, 0.9.3980 debug, ansible-core 2.21.6). |
| apolloclark.kafka | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961226, 0.9.3980 debug, ansible-core 2.21.6). |
| appleboy.drone | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961167, 0.9.3980 debug, ansible-core 2.21.6). |
| arikkert.postfix_nullclient | ✅ Clean (rocky, round29961218, 0.9.3980 debug, ansible-core 2.21.6). |
| azavea.opentripplanner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961252, 0.9.3980 debug, ansible-core 2.21.6). |
| baztian.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961220, 0.9.3980 debug, ansible-core 2.21.6). |
| buluma.clamav | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961208, 0.9.3980 debug, ansible-core 2.21.6). |
| calvinbui.ansible_git | ✅ Clean (ubuntu, round29961227, 0.9.3980 debug, ansible-core 2.21.6). |
| calvinbui.ansible_nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961244, 0.9.3980 debug, ansible-core 2.21.6). |
| christophermancini.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961209, 0.9.3980 debug, ansible-core 2.21.6). |
| ckaserer.desktop | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961205, 0.9.3980 debug, ansible-core 2.21.6). |
| ckaserer.keymap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961179, 0.9.3980 debug, ansible-core 2.21.6). |
| ckaserer.remote_desktop | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961196, 0.9.3980 debug, ansible-core 2.21.6). |
| ckaserer.timezone | ✅ Clean (ubuntu, round29961185, 0.9.3980 debug, ansible-core 2.21.6). |
| cloud3rsio.journald | ✅ Clean (rocky, round29961206, 0.9.3980 debug, ansible-core 2.21.6). |
| clusterfrak.bind | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961241, 0.9.3980 debug, ansible-core 2.21.6). |
| coaxial.backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961239, 0.9.3980 debug, ansible-core 2.21.6). |
| crivetimihai.users | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961204, 0.9.3980 debug, ansible-core 2.21.6). |
| darthwade.wordpress-apache | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961187, 0.9.3980 debug, ansible-core 2.21.6). |
| davidalger.magento_logrotate | ✅ Clean (rocky, round29961216, 0.9.3980 debug, ansible-core 2.21.6). |
| diodonfrost.jetbrains_toolbox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961219, 0.9.3980 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_k8s_add_simple_proxied_app | ✅ Clean (ubuntu, round29961211, 0.9.3980 debug, ansible-core 2.21.6). |
| dottgonzo.ansible_role_setup_kubernetes_docker_registries | ✅ Clean (rocky, round29961176, 0.9.3980 debug, ansible-core 2.21.6). |
| filiptepper.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961183, 0.9.3980 debug, ansible-core 2.21.6). |
| ggiinnoo.users | ✅ Clean (ubuntu, round29961235, 0.9.3980 debug, ansible-core 2.21.6). |
| grycap.openvpn | ❌ Divergent - issue #3101 (rocky, round29961316, 0.9.3984 debug, ansible-core 2.21.6). |
| honatas.postgresql_dev | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961254, 0.9.3980 debug, ansible-core 2.21.6). |
| hudecof.ssh | ✅ Clean (ubuntu, round29961315, 0.9.3984 debug, ansible-core 2.21.6). |
| idealista.vips-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961247, 0.9.3980 debug, ansible-core 2.21.6). |
| infra_monkey.etcd_backup | ✅ Clean (rocky, round29961246, 0.9.3980 debug, ansible-core 2.21.6). |
| issmirnov.compile_zsh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961317, 0.9.3984 debug, ansible-core 2.21.6). |
| jamesdbloom.install-docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961238, 0.9.3980 debug, ansible-core 2.21.6). |
| joenyland.plexmediaserver | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961168, 0.9.3980 debug, ansible-core 2.21.6). |
| joenyland.zfs | ✅ Clean (ubuntu, round29961195, 0.9.3980 debug, ansible-core 2.21.6). |
| kevincoakley_zeppelin | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29961237, 0.9.3980 debug, ansible-core 2.21.6). |
| lerwys.epics | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961197, 0.9.3980 debug, ansible-core 2.21.6). |
| lgaggini.ansible_dovecot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961166, 0.9.3980 debug, ansible-core 2.21.6). |
| lotusnoir.apps_wazuh_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961215, 0.9.3980 debug, ansible-core 2.21.6). |
| markosamuli.hyper | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961169, 0.9.3980 debug, ansible-core 2.21.6). |
| mats116.mariadb-server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961203, 0.9.3980 debug, ansible-core 2.21.6). |
| memiah.ssh-config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961212, 0.9.3980 debug, ansible-core 2.21.6). |
| micko920.role_locale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961180, 0.9.3980 debug, ansible-core 2.21.6). |
| mikysal78.ninux_common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961170, 0.9.3980 debug, ansible-core 2.21.6). |
| mk-ansible-roles.saphana-preconfigure | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961222, 0.9.3980 debug, ansible-core 2.21.6). |
| mpataki.homeassistant | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961191, 0.9.3980 debug, ansible-core 2.21.6). |
| mrlesmithjr.opennms | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961201, 0.9.3980 debug, ansible-core 2.21.6). |
| mrlesmithjr.sshd | ✅ Clean (rocky, round29961202, 0.9.3980 debug, ansible-core 2.21.6). |
| nkakouros.nextcloud | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961163, 0.9.3980 debug, ansible-core 2.21.6). |
| outwire.podman_compose | ✅ Clean (rocky, round29961250, 0.9.3980 debug, ansible-core 2.21.6). |
| papanito.crowdsec | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961248, 0.9.3980 debug, ansible-core 2.21.6). |
| pluggero.app_compose | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961314, 0.9.3984 debug, ansible-core 2.21.6). |
| pylabs.percona | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961232, 0.9.3980 debug, ansible-core 2.21.6). |
| rbrightling.shadow_utils | ✅ Clean (ubuntu, round29961165, 0.9.3980 debug, ansible-core 2.21.6). |
| robertdebock.sosreport | ✅ Clean (rocky, round29961242, 0.9.3980 debug, ansible-core 2.21.6). |
| robertdebock.unbound | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961192, 0.9.3980 debug, ansible-core 2.21.6). |
| sh0shin.shell_users | ✅ Clean (ubuntu, round29961229, 0.9.3980 debug, ansible-core 2.21.6). |
| shrikeh-ansible-roles.haveged | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961213, 0.9.3980 debug, ansible-core 2.21.6). |
| simplyvanilla.promtail | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961178, 0.9.3980 debug, ansible-core 2.21.6). |
| stackhpc.cluster-infra | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961233, 0.9.3980 debug, ansible-core 2.21.6). |
| stafwag.delegated_vm_install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961182, 0.9.3980 debug, ansible-core 2.21.6). |
| stuvusIT.unifi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961172, 0.9.3980 debug, ansible-core 2.21.6). |
| techdad.repo-percona | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961189, 0.9.3980 debug, ansible-core 2.21.6). |
| tehtbl.ufw | ✅ Clean (ubuntu, round29961221, 0.9.3980 debug, ansible-core 2.21.6). |
| tobias_richter.python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961236, 0.9.3980 debug, ansible-core 2.21.6). |
| trombik.opensmtpd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961171, 0.9.3980 debug, ansible-core 2.21.6). |
| tschifftner.composer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961249, 0.9.3980 debug, ansible-core 2.21.6). |
| udelarinterior.proxmox_create_kvm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961186, 0.9.3980 debug, ansible-core 2.21.6). |
| veselahouba.crowdsec | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961188, 0.9.3980 debug, ansible-core 2.21.6). |
| wtanaka.maven | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961174, 0.9.3980 debug, ansible-core 2.21.6). |
| wtanaka.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961231, 0.9.3980 debug, ansible-core 2.21.6). |
| wtanaka.rsync | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961234, 0.9.3980 debug, ansible-core 2.21.6). |
| xanmanning.virtualbox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961177, 0.9.3980 debug, ansible-core 2.21.6). |
| zbrox.https_reverse_proxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961228, 0.9.3980 debug, ansible-core 2.21.6). |
| 0ta2.git_role | ✅ Clean (ubuntu, round29961395, 0.9.3984 debug, ansible-core 2.21.6). |
| AerisCloud.dotdeb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961335, 0.9.3984 debug, ansible-core 2.21.6). |
| CyVerse-Ansible.ansible_k8s_apply | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961373, 0.9.3984 debug, ansible-core 2.21.6). |
| Dell-Networking.dellos_uplink | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961381, 0.9.3984 debug, ansible-core 2.21.6). |
| HashNuke.elixir-stack | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961330, 0.9.3984 debug, ansible-core 2.21.6). |
| HomeSecExplorer.sshaudit | ✅ Clean (ubuntu, round29963629, 0.9.4001 debug, ansible-core 2.21.6). |
| Oefenweb.phpstorm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961367, 0.9.3984 debug, ansible-core 2.21.6). |
| Turgon37.docker_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961385, 0.9.3984 debug, ansible-core 2.21.6). |
| agios.nginx-unicorn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961328, 0.9.3984 debug, ansible-core 2.21.6). |
| alemuro.mosquitto | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961366, 0.9.3984 debug, ansible-core 2.21.6). |
| almart.evilginx2_docker | ✅ Clean (ubuntu, round29961377, 0.9.3984 debug, ansible-core 2.21.6). |
| almart.gophish_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961364, 0.9.3984 debug, ansible-core 2.21.6). |
| amaabca.ansible-newrelic-inode-plugin | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961339, 0.9.3984 debug, ansible-core 2.21.6). |
| andrelohmann.gitlab | ❌ Divergent - issue #3099 (ubuntu, round29961403, 0.9.3984 debug, ansible-core 2.21.6). |
| artkrz.traefik | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961356, 0.9.3984 debug, ansible-core 2.21.6). |
| baztian.aws | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961363, 0.9.3984 debug, ansible-core 2.21.6). |
| bbaassssiiee.nginx_ssl | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961347, 0.9.3984 debug, ansible-core 2.21.6). |
| bearandgiraffe.heroku-cli | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961386, 0.9.3984 debug, ansible-core 2.21.6). |
| beetboxvm.drupal | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961354, 0.9.3984 debug, ansible-core 2.21.6). |
| benthomasson.hello_role2 | ✅ Clean (rocky, round29961336, 0.9.3984 debug, ansible-core 2.21.6). |
| christiangda.amazon_inspector_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961399, 0.9.3984 debug, ansible-core 2.21.6). |
| cloud3rsio.common_packages | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961327, 0.9.3984 debug, ansible-core 2.21.6). |
| cloud3rsio.hostname | ✅ Clean (rocky, round29961396, 0.9.3984 debug, ansible-core 2.21.6). |
| cloud3rsio.kernel_params | ✅ Clean (rocky, round29961374, 0.9.3984 debug, ansible-core 2.21.6). |
| cloud3rsio.swapfile | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961397, 0.9.3984 debug, ansible-core 2.21.6). |
| cloud3rsio.time | ✅ Clean (rocky, round29961346, 0.9.3984 debug, ansible-core 2.21.6). |
| cloud3rsio.update_all_packages | ✅ Clean (rocky, round29961338, 0.9.3984 debug, ansible-core 2.21.6). |
| clouddrove.ansible_role_slack_ssh_notifier | ✅ Clean (ubuntu, round29961383, 0.9.3984 debug, ansible-core 2.21.6). |
| davidalger.stackdriver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961389, 0.9.3984 debug, ansible-core 2.21.6). |
| dgibbs64.mdatp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961390, 0.9.3984 debug, ansible-core 2.21.6). |
| egdoc.google_chrome | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961360, 0.9.3984 debug, ansible-core 2.21.6). |
| esolitos.resolv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961340, 0.9.3984 debug, ansible-core 2.21.6). |
| filiptepper.confluent-platform | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961358, 0.9.3984 debug, ansible-core 2.21.6). |
| filiptepper.openresty | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961324, 0.9.3984 debug, ansible-core 2.21.6). |
| freehck.pip_install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961344, 0.9.3984 debug, ansible-core 2.21.6). |
| gregswift.ipaserver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961379, 0.9.3984 debug, ansible-core 2.21.6). |
| grycap.sage_edc | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961319, 0.9.3984 debug, ansible-core 2.21.6). |
| hannseman.raspbian | ❌ Divergent - issue #3103 (ubuntu, round29961329, 0.9.3984 debug, ansible-core 2.21.6). |
| hax0rbana_adam.nginx | ✅ Clean (ubuntu, round29961321, 0.9.3984 debug, ansible-core 2.21.6). |
| hengamer03.ansible-colorprompt | ✅ Clean (rocky, round29961384, 0.9.3984 debug, ansible-core 2.21.6). |
| hoplacloud.letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961391, 0.9.3984 debug, ansible-core 2.21.6). |
| hyperized.package | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961320, 0.9.3984 debug, ansible-core 2.21.6). |
| iambryancs.repo-webtatic | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961375, 0.9.3984 debug, ansible-core 2.21.6). |
| iancleary.tailscale | ✅ Clean (ubuntu, round29961365, 0.9.3984 debug, ansible-core 2.21.6). |
| idealista.prometheus_alertmanager-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961378, 0.9.3984 debug, ansible-core 2.21.6). |
| igobranco.ansible_docker_deploy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961341, 0.9.3984 debug, ansible-core 2.21.6). |
| infOpen.mysql-server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961362, 0.9.3984 debug, ansible-core 2.21.6). |
| jskswamy.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961325, 0.9.3984 debug, ansible-core 2.21.6). |
| jumperfly.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961345, 0.9.3984 debug, ansible-core 2.21.6). |
| jverdeyen.Deployer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961393, 0.9.3984 debug, ansible-core 2.21.6). |
| kfieldho.cmake | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961349, 0.9.3984 debug, ansible-core 2.21.6). |
| kinglouie.macos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961405, 0.9.3984 debug, ansible-core 2.21.6). |
| libyanspiderllc.monarx_agent | ✅ Clean (rocky, round29961388, 0.9.3984 debug, ansible-core 2.21.6). |
| lifeofguenter.unifi_video | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961337, 0.9.3984 debug, ansible-core 2.21.6). |
| likg.yum-repo-epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961333, 0.9.3984 debug, ansible-core 2.21.6). |
| lukapetrovic-git.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961368, 0.9.3984 debug, ansible-core 2.21.6). |
| mcgrof.devconfig | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961376, 0.9.3984 debug, ansible-core 2.21.6). |
| metno.rsyslog | ✅ Clean (rocky, round29961348, 0.9.3984 debug, ansible-core 2.21.6). |
| migibert.vault | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961318, 0.9.3984 debug, ansible-core 2.21.6). |
| mkanoor.catalog_receptor_installer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961406, 0.9.3984 debug, ansible-core 2.21.6). |
| mrlesmithjr.ansible-hashi-vault | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961382, 0.9.3984 debug, ansible-core 2.21.6). |
| mrlesmithjr.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961392, 0.9.3984 debug, ansible-core 2.21.6). |
| mrlesmithjr.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961387, 0.9.3984 debug, ansible-core 2.21.6). |
| mrlesmithjr.openjdk | ✅ Clean (rocky, round29961398, 0.9.3984 debug, ansible-core 2.21.6). |
| mrlesmithjr.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961404, 0.9.3984 debug, ansible-core 2.21.6). |
| mrlesmithjr.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961355, 0.9.3984 debug, ansible-core 2.21.6). |
| oasis_roles.upload_files | ✅ Clean (rocky, round29961334, 0.9.3984 debug, ansible-core 2.21.6). |
| orcasgit.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961401, 0.9.3984 debug, ansible-core 2.21.6). |
| osxc.common-env | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961372, 0.9.3984 debug, ansible-core 2.21.6). |
| pogosoftware.lvm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961361, 0.9.3984 debug, ansible-core 2.21.6). |
| radek_sprta.sanoid | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961353, 0.9.3984 debug, ansible-core 2.21.6). |
| redbeard28.bashaliases | ✅ Clean (ubuntu, round29961351, 0.9.3984 debug, ansible-core 2.21.6). |
| robertdebock.memcached | ✅ Clean (rocky, round29961352, 0.9.3984 debug, ansible-core 2.21.6). |
| sansible.kong | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961371, 0.9.3984 debug, ansible-core 2.21.6). |
| sh0shin.sudo | ✅ Clean (rocky, round29961350, 0.9.3984 debug, ansible-core 2.21.6). |
| shomatan.firewalld | ✅ Clean (rocky, round29961394, 0.9.3984 debug, ansible-core 2.21.6). |
| sorrowless.git | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961326, 0.9.3984 debug, ansible-core 2.21.6). |
| spitfast.rbenv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961357, 0.9.3984 debug, ansible-core 2.21.6). |
| tobias_richter.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961359, 0.9.3984 debug, ansible-core 2.21.6). |
| trombik.fluentd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961380, 0.9.3984 debug, ansible-core 2.21.6). |
| veselahouba.elk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961402, 0.9.3984 debug, ansible-core 2.21.6). |
| viniciusfs.vagrant | ❌ Divergent - issue #3104 (ubuntu, round29961369, 0.9.3984 debug, ansible-core 2.21.6). |
| webofmars.users | ✅ Clean (rocky, round29961342, 0.9.3984 debug, ansible-core 2.21.6). |
| whiskerlabs.ssh-config | ✅ Clean (rocky, round29961322, 0.9.3984 debug, ansible-core 2.21.6). |
| wtanaka.android_studio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961343, 0.9.3984 debug, ansible-core 2.21.6). |
| yaegashi.rundeckres | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961400, 0.9.3984 debug, ansible-core 2.21.6). |
| yogeshraheja.docker-test | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961332, 0.9.3984 debug, ansible-core 2.21.6). |
| zaiste.essentials | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29961370, 0.9.3984 debug, ansible-core 2.21.6). |
| znerol.certhub | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29961323, 0.9.3984 debug, ansible-core 2.21.6). |
| AdopteUnOps.rancher-install-master | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963702, 0.9.4001 debug, ansible-core 2.21.6). |
| Aplyca.PHP | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964382, 0.9.4016 debug, ansible-core 2.21.6). |
| ChristopherDavenport.ellucian-tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963707, 0.9.4001 debug, ansible-core 2.21.6). |
| FloeDesignTechnologies.drush | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963677, 0.9.4001 debug, ansible-core 2.21.6). |
| SoInteractive.java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963680, 0.9.4001 debug, ansible-core 2.21.6). |
| Weihrauch.cloudwatch-monitoring | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963634, 0.9.4001 debug, ansible-core 2.21.6). |
| acandid.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963690, 0.9.4001 debug, ansible-core 2.21.6). |
| acandid.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963670, 0.9.4001 debug, ansible-core 2.21.6). |
| advertine.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963683, 0.9.4001 debug, ansible-core 2.21.6). |
| akirak.coreos-python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963696, 0.9.4001 debug, ansible-core 2.21.6). |
| alahiff.nfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963711, 0.9.4001 debug, ansible-core 2.21.6). |
| andrewrothstein.kibana | ✅ Clean (rocky, round29963686, 0.9.4001 debug, ansible-core 2.21.6). |
| andrewrothstein.sshkey | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963655, 0.9.4001 debug, ansible-core 2.21.6). |
| apolloclark.zookeeper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963644, 0.9.4001 debug, ansible-core 2.21.6). |
| baztian.git | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963694, 0.9.4001 debug, ansible-core 2.21.6). |
| beetboxvm.beetbox-backdrop | ✅ Clean (rocky, round29963632, 0.9.4001 debug, ansible-core 2.21.6). |
| beetboxvm.beetbox-kohana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963639, 0.9.4001 debug, ansible-core 2.21.6). |
| beetboxvm.beetbox-silverstripe | ✅ Clean (rocky, round29963638, 0.9.4001 debug, ansible-core 2.21.6). |
| beetboxvm.beetbox-slim | ✅ Clean (ubuntu, round29963637, 0.9.4001 debug, ansible-core 2.21.6). |
| bennojoy.kerberos_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963679, 0.9.4001 debug, ansible-core 2.21.6). |
| chauanhtuandl.repo_epel | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963724, 0.9.4001 debug, ansible-core 2.21.6). |
| cloud3rsio.httpd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963687, 0.9.4001 debug, ansible-core 2.21.6). |
| cnstechnicalgroup.sqlserver-client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963705, 0.9.4001 debug, ansible-core 2.21.6). |
| coadunate.devtools | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963708, 0.9.4001 debug, ansible-core 2.21.6). |
| colstrom.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963651, 0.9.4001 debug, ansible-core 2.21.6). |
| cyberitas.memcached | ✅ Clean (rocky, round29963698, 0.9.4001 debug, ansible-core 2.21.6). |
| danielsreichenbach.lldap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963636, 0.9.4001 debug, ansible-core 2.21.6). |
| debops-contrib.btrfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964380, 0.9.4016 debug, ansible-core 2.21.6). |
| dincho.php-fpm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964381, 0.9.4016 debug, ansible-core 2.21.6). |
| eddyhub.restic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963716, 0.9.4001 debug, ansible-core 2.21.6). |
| freehck.k8s_base | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963703, 0.9.4001 debug, ansible-core 2.21.6). |
| freehck.k8s_init | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963720, 0.9.4001 debug, ansible-core 2.21.6). |
| gavika.openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963653, 0.9.4001 debug, ansible-core 2.21.6). |
| hax0rbana_adam.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963719, 0.9.4001 debug, ansible-core 2.21.6). |
| hax0rbana_adam.lnbits | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963645, 0.9.4001 debug, ansible-core 2.21.6). |
| hudecof.atlassian_jira | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963714, 0.9.4001 debug, ansible-core 2.21.6). |
| hxpro.bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963717, 0.9.4001 debug, ansible-core 2.21.6). |
| idealista.grafana-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963631, 0.9.4001 debug, ansible-core 2.21.6). |
| istvano.k9s | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963664, 0.9.4001 debug, ansible-core 2.21.6). |
| istvano.kail | ✅ Clean (ubuntu, round29963665, 0.9.4001 debug, ansible-core 2.21.6). |
| j0lly.ssh-keys | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963652, 0.9.4001 debug, ansible-core 2.21.6). |
| jakoblichterfeld.winehq | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963666, 0.9.4001 debug, ansible-core 2.21.6). |
| joenyland.sanoid | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963688, 0.9.4001 debug, ansible-core 2.21.6). |
| joenyland.ssh | ✅ Clean (ubuntu, round29963689, 0.9.4001 debug, ansible-core 2.21.6). |
| juju4.macos_apps_install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963672, 0.9.4001 debug, ansible-core 2.21.6). |
| jumperfly.cfssl | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963701, 0.9.4001 debug, ansible-core 2.21.6). |
| kbrebanov.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963681, 0.9.4001 debug, ansible-core 2.21.6). |
| kravietz.ipsec | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963699, 0.9.4001 debug, ansible-core 2.21.6). |
| kurron.docker-host | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963718, 0.9.4001 debug, ansible-core 2.21.6). |
| l3d.amdgpu_firmware | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963713, 0.9.4001 debug, ansible-core 2.21.6). |
| l3d.auth | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963643, 0.9.4001 debug, ansible-core 2.21.6). |
| lean_delivery.atg_platform | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963682, 0.9.4001 debug, ansible-core 2.21.6). |
| lotusnoir.apps_elasticsearch_exporter | ✅ Clean (rocky, round29963640, 0.9.4001 debug, ansible-core 2.21.6). |
| lotusnoir.apps_postfix_exporter | ✅ Clean (ubuntu, round29963693, 0.9.4001 debug, ansible-core 2.21.6). |
| marcusburghardt.ansible_role_openscap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963712, 0.9.4001 debug, ansible-core 2.21.6). |
| markwilde.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963658, 0.9.4001 debug, ansible-core 2.21.6). |
| matic-insurance.nginx_container | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963668, 0.9.4001 debug, ansible-core 2.21.6). |
| mcgrof.kdevops_vagrant | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963691, 0.9.4001 debug, ansible-core 2.21.6). |
| mcgrof.update_ssh_config_vagrant | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963723, 0.9.4001 debug, ansible-core 2.21.6). |
| mina_maher.ansible_wordpress_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963709, 0.9.4001 debug, ansible-core 2.21.6). |
| mklettner.graylog_collector | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963704, 0.9.4001 debug, ansible-core 2.21.6). |
| mmcnl.etckeeper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963692, 0.9.4001 debug, ansible-core 2.21.6). |
| mplachter.kafka-manager | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963722, 0.9.4001 debug, ansible-core 2.21.6). |
| mrlesmithjr.gitlab-ce | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963660, 0.9.4001 debug, ansible-core 2.21.6). |
| nover.ohmyzsh | ✅ Clean (ubuntu, round29963671, 0.9.4001 debug, ansible-core 2.21.6). |
| nowait-tools.pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963685, 0.9.4001 debug, ansible-core 2.21.6). |
| opichon.mysql-backup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963684, 0.9.4001 debug, ansible-core 2.21.6). |
| pinkeen.gearmand | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963661, 0.9.4001 debug, ansible-core 2.21.6). |
| redbeard28.azurecli | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963663, 0.9.4001 debug, ansible-core 2.21.6). |
| redhat-cop.jcliff | ✅ Clean (rocky, round29963700, 0.9.4001 debug, ansible-core 2.21.6). |
| ricardoklein.ansible_zabbix_agent | ✅ Clean (rocky, round29963676, 0.9.4001 debug, ansible-core 2.21.6). |
| robertdebock.ad_auth | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963674, 0.9.4001 debug, ansible-core 2.21.6). |
| robertdebock.openbao_repository | ✅ Clean (ubuntu, round29963667, 0.9.4001 debug, ansible-core 2.21.6). |
| roles-ansible.amdgpu_firmware | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963630, 0.9.4001 debug, ansible-core 2.21.6). |
| samdoran.mosquitto | ✅ Clean (ubuntu, round29963659, 0.9.4001 debug, ansible-core 2.21.6). |
| sansible.prom2teams | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963641, 0.9.4001 debug, ansible-core 2.21.6). |
| secfigo.inspec | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963662, 0.9.4001 debug, ansible-core 2.21.6). |
| socketwench.pantheon_terminus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963706, 0.9.4001 debug, ansible-core 2.21.6). |
| sorrowless.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963642, 0.9.4001 debug, ansible-core 2.21.6). |
| sysco-middleware.oracle-weblogic | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963675, 0.9.4001 debug, ansible-core 2.21.6). |
| systemli.spamassasin | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963678, 0.9.4001 debug, ansible-core 2.21.6). |
| teknipc.mercure | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963710, 0.9.4001 debug, ansible-core 2.21.6). |
| tobias_richter.apt_cacher_ng | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963669, 0.9.4001 debug, ansible-core 2.21.6). |
| toke.tor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963695, 0.9.4001 debug, ansible-core 2.21.6). |
| triplepoint.self_signed_certificates | ✅ Clean (rocky, round29963656, 0.9.4001 debug, ansible-core 2.21.6). |
| trombik.argus_clients | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963721, 0.9.4001 debug, ansible-core 2.21.6). |
| vahubert.apache | ✅ Clean (rocky, round29963646, 0.9.4001 debug, ansible-core 2.21.6). |
| vdzhorov.wkhtmltopdf | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963715, 0.9.4001 debug, ansible-core 2.21.6). |
| veselahouba.openssl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29963648, 0.9.4001 debug, ansible-core 2.21.6). |
| wasilak.centos-hashiui | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963649, 0.9.4001 debug, ansible-core 2.21.6). |
| webarchitect609.yandex_disk_cli | ✅ Clean (ubuntu, round29963657, 0.9.4001 debug, ansible-core 2.21.6). |
| wtanaka.autofs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963647, 0.9.4001 debug, ansible-core 2.21.6). |
| wtanaka.git | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963697, 0.9.4001 debug, ansible-core 2.21.6). |
| wtanaka.python_dev | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963633, 0.9.4001 debug, ansible-core 2.21.6). |
| wunzeco.sonarqube-docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29963673, 0.9.4001 debug, ansible-core 2.21.6). |
| 030.ansible_mongodb_org_shell | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964460, 0.9.4016 debug, ansible-core 2.21.6). |
| 0x0i.openssh | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964404, 0.9.4016 debug, ansible-core 2.21.6). |
| 1mr.ntp | ✅ Clean (ubuntu, round29964396, 0.9.4016 debug, ansible-core 2.21.6). |
| Aplyca.LAMP | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964474, 0.9.4016 debug, ansible-core 2.21.6). |
| GR360RY.htpc-common | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964466, 0.9.4016 debug, ansible-core 2.21.6). |
| a1max1.spadeDocker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964468, 0.9.4016 debug, ansible-core 2.21.6). |
| adarnimrod.php7 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964451, 0.9.4016 debug, ansible-core 2.21.6). |
| agmalpartida.dotfiles | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964430, 0.9.4016 debug, ansible-core 2.21.6). |
| alexey-medvedchikov.pgpool2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964449, 0.9.4016 debug, ansible-core 2.21.6). |
| andrewrothstein.atom | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964427, 0.9.4016 debug, ansible-core 2.21.6). |
| andrewrothstein.collectd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964420, 0.9.4016 debug, ansible-core 2.21.6). |
| andrewrothstein.orientdb | ✅ Clean (rocky, round29964473, 0.9.4016 debug, ansible-core 2.21.6). |
| autechgemz.systemd_timesyncd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964458, 0.9.4016 debug, ansible-core 2.21.6). |
| azavea.pcp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964387, 0.9.4016 debug, ansible-core 2.21.6). |
| baztian.other_installs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964457, 0.9.4016 debug, ansible-core 2.21.6). |
| bbaassssiiee.postgres_ssl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964397, 0.9.4016 debug, ansible-core 2.21.6). |
| bearandgiraffe.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964402, 0.9.4016 debug, ansible-core 2.21.6). |
| capitanh.common-ansible-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964442, 0.9.4016 debug, ansible-core 2.21.6). |
| chris-short.ansible-role-papertrail | ✅ Clean (rocky, round29964437, 0.9.4016 debug, ansible-core 2.21.6). |
| cyberitas.imagemagick | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964435, 0.9.4016 debug, ansible-core 2.21.6). |
| damianlewis.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964423, 0.9.4016 debug, ansible-core 2.21.6). |
| darexsu.gitlab | ✅ Clean (ubuntu, round29964424, 0.9.4016 debug, ansible-core 2.21.6). |
| davidmnoriega.yum-plugin-priorities | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964459, 0.9.4016 debug, ansible-core 2.21.6). |
| devops.chrony | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964436, 0.9.4016 debug, ansible-core 2.21.6). |
| diodonfrost.glab | ✅ Clean (rocky, round29964383, 0.9.4016 debug, ansible-core 2.21.6). |
| dockpack.base_gcc | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964438, 0.9.4016 debug, ansible-core 2.21.6). |
| entanet_devops.ansible_role_netbox | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964470, 0.9.4016 debug, ansible-core 2.21.6). |
| f5devcentral.bigiq_create_ve | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964407, 0.9.4016 debug, ansible-core 2.21.6). |
| flymia.ansible_speedtest_go | ✅ Clean (ubuntu, round29964384, 0.9.4016 debug, ansible-core 2.21.6). |
| fouadsemaan.azurecli | ✅ Clean (rocky, round29964429, 0.9.4016 debug, ansible-core 2.21.6). |
| gabops.influxdata_repo | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964439, 0.9.4016 debug, ansible-core 2.21.6). |
| gliech.lxd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964390, 0.9.4016 debug, ansible-core 2.21.6). |
| grycap.kubeoscarui | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964433, 0.9.4016 debug, ansible-core 2.21.6). |
| hax0rbana_adam.mosquitto | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964470, 0.9.4018 debug, ansible-core 2.21.6). |
| hax0rbana_adam.packer | ✅ Clean (rocky, round29964425, 0.9.4016 debug, ansible-core 2.21.6). |
| honatas.openjdk_ppa | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964445, 0.9.4016 debug, ansible-core 2.21.6). |
| hudecof.banners | ✅ Clean (ubuntu, round29964408, 0.9.4016 debug, ansible-core 2.21.6). |
| idealista.prom2teams-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964388, 0.9.4016 debug, ansible-core 2.21.6). |
| issmirnov.zap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964419, 0.9.4016 debug, ansible-core 2.21.6). |
| l3d.mailserver_preperation | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964385, 0.9.4016 debug, ansible-core 2.21.6). |
| l3d.prometheus_libvirt_exporter | ✅ Clean (rocky, round29964415, 0.9.4016 debug, ansible-core 2.21.6). |
| l3d.restic_archiver | ✅ Clean (ubuntu, round29964416, 0.9.4016 debug, ansible-core 2.21.6). |
| lchabert.lsyncd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964389, 0.9.4016 debug, ansible-core 2.21.6). |
| lean_delivery.oracle_instant_client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964444, 0.9.4016 debug, ansible-core 2.21.6). |
| luisico.webapp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964406, 0.9.4016 debug, ansible-core 2.21.6). |
| manala.dnsmasq | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964409, 0.9.4016 debug, ansible-core 2.21.6). |
| marvel-nccr.abinit | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964448, 0.9.4016 debug, ansible-core 2.21.6). |
| marvel-nccr.aiidalab_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964413, 0.9.4016 debug, ansible-core 2.21.6). |
| mjcramer.system | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964411, 0.9.4016 debug, ansible-core 2.21.6). |
| mplachter.aerospike | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964443, 0.9.4016 debug, ansible-core 2.21.6). |
| mrlesmithjr.ansible-control-machine | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964455, 0.9.4016 debug, ansible-core 2.21.6). |
| mrlesmithjr.conntrackd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964467, 0.9.4016 debug, ansible-core 2.21.6). |
| mrlesmithjr.consul | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964400, 0.9.4016 debug, ansible-core 2.21.6). |
| mrlesmithjr.drbd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964440, 0.9.4016 debug, ansible-core 2.21.6). |
| mrlesmithjr.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964465, 0.9.4016 debug, ansible-core 2.21.6). |
| mrlesmithjr.graphite | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964395, 0.9.4016 debug, ansible-core 2.21.6). |
| mrlesmithjr.hashicorp-toolbox | ✅ Clean (ubuntu, round29964452, 0.9.4016 debug, ansible-core 2.21.6). |
| mrlesmithjr.iptables | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964403, 0.9.4016 debug, ansible-core 2.21.6). |
| mrlesmithjr.iscsitarget | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964462, 0.9.4016 debug, ansible-core 2.21.6). |
| mrlesmithjr.open-iscsi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964401, 0.9.4016 debug, ansible-core 2.21.6). |
| nimeshjm.fail2ban | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964414, 0.9.4016 debug, ansible-core 2.21.6). |
| opentelekomcloud_infra.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964447, 0.9.4016 debug, ansible-core 2.21.6). |
| palkan-ansible.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964434, 0.9.4016 debug, ansible-core 2.21.6). |
| pandemonium1986.os_requirements | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964463, 0.9.4016 debug, ansible-core 2.21.6). |
| pgkehle.restart | ✅ Clean (ubuntu, round29964454, 0.9.4016 debug, ansible-core 2.21.6). |
| redbeard28.pyazuremodules | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964399, 0.9.4016 debug, ansible-core 2.21.6). |
| reynn.jenkins-swarm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964417, 0.9.4016 debug, ansible-core 2.21.6). |
| robertdebock.bios_update | ✅ Clean (rocky, round29964461, 0.9.4016 debug, ansible-core 2.21.6). |
| robertdebock.cve_2018_19788 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964426, 0.9.4016 debug, ansible-core 2.21.6). |
| robertdebock.debug | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964446, 0.9.4016 debug, ansible-core 2.21.6). |
| robertdebock.restore | ✅ Clean (ubuntu, round29964456, 0.9.4016 debug, ansible-core 2.21.6). |
| roquie.ansible-ntpdate | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964391, 0.9.4016 debug, ansible-core 2.21.6). |
| securenetwrk.gold_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964398, 0.9.4016 debug, ansible-core 2.21.6). |
| silviuvulcan.graylogsidecar | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964475, 0.9.4016 debug, ansible-core 2.21.6). |
| silviuvulcan.kibana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964432, 0.9.4016 debug, ansible-core 2.21.6). |
| sparkklabs.duply | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964471, 0.9.4016 debug, ansible-core 2.21.6). |
| spk83.jupyter-r-deps | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964410, 0.9.4016 debug, ansible-core 2.21.6). |
| tconstans.apache_formation | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964477, 0.9.4016 debug, ansible-core 2.21.6). |
| thbe.baseline | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964394, 0.9.4016 debug, ansible-core 2.21.6). |
| timorunge.custom_nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964422, 0.9.4016 debug, ansible-core 2.21.6). |
| tjarrett.drush | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964450, 0.9.4016 debug, ansible-core 2.21.6). |
| tobias_richter.debian_unstable | ✅ Clean (ubuntu, round29964428, 0.9.4016 debug, ansible-core 2.21.6). |
| triplepoint.home_assistant | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964476, 0.9.4016 debug, ansible-core 2.21.6). |
| tschifftner.automysqlbackup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964469, 0.9.4016 debug, ansible-core 2.21.6). |
| ucalgary.docker-host | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964464, 0.9.4016 debug, ansible-core 2.21.6). |
| udelarinterior.matrix_synapse | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964412, 0.9.4016 debug, ansible-core 2.21.6). |
| vmulasmob.rhel7_cis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964421, 0.9.4016 debug, ansible-core 2.21.6). |
| wangsha.docker-generic-image | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964472, 0.9.4016 debug, ansible-core 2.21.6). |
| weareinteractive.ansible-users | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964405, 0.9.4016 debug, ansible-core 2.21.6). |
| woodendoors.ansible_adguard_home | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964386, 0.9.4016 debug, ansible-core 2.21.6). |
| wtanaka.make | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964392, 0.9.4016 debug, ansible-core 2.21.6). |
| wtanaka.vagrant | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964431, 0.9.4016 debug, ansible-core 2.21.6). |
| wtanaka.virtualenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964453, 0.9.4016 debug, ansible-core 2.21.6). |
| xanmanning.vscode | ✅ Clean (rocky, round29964393, 0.9.4016 debug, ansible-core 2.21.6). |
| zorlin.rust | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964441, 0.9.4016 debug, ansible-core 2.21.6). |
| 030.ansible_ssr | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964555, 0.9.4018 debug, ansible-core 2.21.6). |
| 5003.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964567, 0.9.4018 debug, ansible-core 2.21.6). |
| 9brandon2.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964549, 0.9.4018 debug, ansible-core 2.21.6). |
| ANXS.generic-directories | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964538, 0.9.4018 debug, ansible-core 2.21.6). |
| AdopteUnOps.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964554, 0.9.4018 debug, ansible-core 2.21.6). |
| AerisCloud.vault | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964508, 0.9.4018 debug, ansible-core 2.21.6). |
| AlbanAndrieu.selenium | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964501, 0.9.4018 debug, ansible-core 2.21.6). |
| Duologic.packagecloud | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964509, 0.9.4018 debug, ansible-core 2.21.6). |
| EGI-Foundation.cmd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964492, 0.9.4018 debug, ansible-core 2.21.6). |
| P4T12ICK.ar_kali | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964540, 0.9.4018 debug, ansible-core 2.21.6). |
| ROCK5GmbH.dbserver | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964566, 0.9.4018 debug, ansible-core 2.21.6). |
| Temelio.collectd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964562, 0.9.4018 debug, ansible-core 2.21.6). |
| Yannik.php | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964493, 0.9.4018 debug, ansible-core 2.21.6). |
| abaez.common | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964517, 0.9.4018 debug, ansible-core 2.21.6). |
| adriagalin.screen | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964497, 0.9.4018 debug, ansible-core 2.21.6). |
| agmalpartida.cron | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964550, 0.9.4018 debug, ansible-core 2.21.6). |
| aguamala.reboot-and-wait-for | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964553, 0.9.4018 debug, ansible-core 2.21.6). |
| amine7777.minikube | ✅ Clean (ubuntu, round29964485, 0.9.4018 debug, ansible-core 2.21.6). |
| andrewrothstein.dnsmasq_configure | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964477, 0.9.4018 debug, ansible-core 2.21.6). |
| andrewrothstein.dotnet_deps | ✅ Clean (ubuntu, round29964505, 0.9.4018 debug, ansible-core 2.21.6). |
| andrewrothstein.iperf | ✅ Clean (ubuntu, round29964527, 0.9.4018 debug, ansible-core 2.21.6). |
| anon8675309.ansible_grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964568, 0.9.4018 debug, ansible-core 2.21.6). |
| apkawa.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964489, 0.9.4018 debug, ansible-core 2.21.6). |
| bendews.cloudflared | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964529, 0.9.4018 debug, ansible-core 2.21.6). |
| bertvv.collectd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964487, 0.9.4018 debug, ansible-core 2.21.6). |
| calvinbui.ansible_collabora_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964483, 0.9.4018 debug, ansible-core 2.21.6). |
| cavemandaveman.nifi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964561, 0.9.4018 debug, ansible-core 2.21.6). |
| chaosmail.nodejs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964504, 0.9.4018 debug, ansible-core 2.21.6). |
| claranet.memcached | ✅ Clean (rocky, round29964560, 0.9.4018 debug, ansible-core 2.21.6). |
| cmacrae.gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964484, 0.9.4018 debug, ansible-core 2.21.6). |
| crivetimihai.vsftpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964474, 0.9.4018 debug, ansible-core 2.21.6). |
| cyberitas.ius_repository | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964519, 0.9.4018 debug, ansible-core 2.21.6). |
| cyberitas.node10 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964541, 0.9.4018 debug, ansible-core 2.21.6). |
| daixijun.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964587, 0.9.4021 debug, ansible-core 2.21.6). |
| danmilon.watchdog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964472, 0.9.4018 debug, ansible-core 2.21.6). |
| diodonfrost.sops | ✅ Clean (rocky, round29964530, 0.9.4018 debug, ansible-core 2.21.6). |
| dockpack.base_python | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964498, 0.9.4018 debug, ansible-core 2.21.6). |
| edmondscommerce.user | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964563, 0.9.4018 debug, ansible-core 2.21.6). |
| entanet_devops.ansible_role_supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964524, 0.9.4018 debug, ansible-core 2.21.6). |
| fouadsemaan.spark | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964551, 0.9.4018 debug, ansible-core 2.21.6). |
| freehck.k8s | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964481, 0.9.4018 debug, ansible-core 2.21.6). |
| githubixx.longhorn_kubernetes | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964482, 0.9.4018 debug, ansible-core 2.21.6). |
| gnavalesi.ansible_elastic_apm_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964515, 0.9.4018 debug, ansible-core 2.21.6). |
| gregorydulin.ansible_role_openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964507, 0.9.4018 debug, ansible-core 2.21.6). |
| guidugli.samba | ✅ Clean (ubuntu, round29964586, 0.9.4021 debug, ansible-core 2.21.6). |
| haghighi_ahmad.tor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964522, 0.9.4018 debug, ansible-core 2.21.6). |
| hax0rbana_adam.git_website | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964518, 0.9.4018 debug, ansible-core 2.21.6). |
| hyperfoil.hyperfoil_shutdown | ⚠ only INJECT_FACTS_AS_VARS deprecation warnings differ (rocky, round29964500, 0.9.4018 debug, ansible-core 2.21.6). |
| hyperfoil.hyperfoil_test | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964488, 0.9.4018 debug, ansible-core 2.21.6). |
| infOpen.vagrant | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964536, 0.9.4018 debug, ansible-core 2.21.6). |
| insight_w3f.polkadot_base | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964539, 0.9.4018 debug, ansible-core 2.21.6). |
| jaredhocutt.rpmfusion | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964534, 0.9.4018 debug, ansible-core 2.21.6). |
| jeffhung.java-se | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964503, 0.9.4018 debug, ansible-core 2.21.6). |
| jgoodall.zeromq | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964542, 0.9.4018 debug, ansible-core 2.21.6). |
| joenyland.vim | ✅ Clean (ubuntu, round29964547, 0.9.4018 debug, ansible-core 2.21.6). |
| jpnewman.artifactory | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964506, 0.9.4018 debug, ansible-core 2.21.6). |
| kovarus.networkbackup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964510, 0.9.4018 debug, ansible-core 2.21.6). |
| leucos.blue-green | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964556, 0.9.4018 debug, ansible-core 2.21.6). |
| lukaspustina.motd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964543, 0.9.4018 debug, ansible-core 2.21.6). |
| mcgrof.install_vagrant | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964475, 0.9.4018 debug, ansible-core 2.21.6). |
| mcgrof.libvirt_user | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964532, 0.9.4018 debug, ansible-core 2.21.6). |
| micko920.role_caddy_config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964476, 0.9.4018 debug, ansible-core 2.21.6). |
| mivok.hosts | ⚠ only INJECT_FACTS_AS_VARS deprecation warnings differ (rocky, round29964502, 0.9.4018 debug, ansible-core 2.21.6). |
| mrlesmithjr.ansible_letsencrypt | ✅ Clean (ubuntu, round29964495, 0.9.4018 debug, ansible-core 2.21.6). |
| mrlesmithjr.isc-dhcp-relay | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964557, 0.9.4018 debug, ansible-core 2.21.6). |
| nerab_ruby | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29964473, 0.9.4018 debug, ansible-core 2.21.6). |
| net2grid.389-ds | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964545, 0.9.4018 debug, ansible-core 2.21.6). |
| net2grid.openldap_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964486, 0.9.4018 debug, ansible-core 2.21.6). |
| noobient.desktopcheck | ✅ Clean (rocky, round29964548, 0.9.4018 debug, ansible-core 2.21.6). |
| opichon.docker_mailhog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964528, 0.9.4018 debug, ansible-core 2.21.6). |
| pescobar.java_openjdk | ✅ Clean (ubuntu, round29964521, 0.9.4018 debug, ansible-core 2.21.6). |
| pinkeen.interactive-users | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964479, 0.9.4018 debug, ansible-core 2.21.6). |
| pinkeen.sudo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964533, 0.9.4018 debug, ansible-core 2.21.6). |
| pixelart.phpstorm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964478, 0.9.4018 debug, ansible-core 2.21.6). |
| professormanhattan.cloudflared | ✅ Clean (ubuntu, round29964511, 0.9.4018 debug, ansible-core 2.21.6). |
| rooprob.loopdev | ✅ Clean (rocky, round29964546, 0.9.4018 debug, ansible-core 2.21.6). |
| rsicart.smtpdebuggingserver | ✅ Clean (rocky, round29964516, 0.9.4018 debug, ansible-core 2.21.6). |
| ryezone_labs.ssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964494, 0.9.4018 debug, ansible-core 2.21.6). |
| sansible.consul | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964531, 0.9.4018 debug, ansible-core 2.21.6). |
| sansible.prometheus_alertmanager | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964514, 0.9.4018 debug, ansible-core 2.21.6). |
| sematext.spm-monitor-install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964564, 0.9.4018 debug, ansible-core 2.21.6). |
| shomatan.l2tp-ipsec-server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964491, 0.9.4018 debug, ansible-core 2.21.6). |
| silviuvulcan.filebeat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964490, 0.9.4018 debug, ansible-core 2.21.6). |
| sparkklabs.dotdocker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964525, 0.9.4018 debug, ansible-core 2.21.6). |
| sparkklabs.server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964471, 0.9.4018 debug, ansible-core 2.21.6). |
| supertarto.openjdk | ✅ Clean (ubuntu, round29964565, 0.9.4018 debug, ansible-core 2.21.6). |
| tenequm.php | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964523, 0.9.4018 debug, ansible-core 2.21.6). |
| thbe.security | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964559, 0.9.4018 debug, ansible-core 2.21.6). |
| triplepoint.mosquitto | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964520, 0.9.4018 debug, ansible-core 2.21.6). |
| trombik.cyrus_sasl | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964499, 0.9.4018 debug, ansible-core 2.21.6). |
| veselahouba.rsyslog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964512, 0.9.4018 debug, ansible-core 2.21.6). |
| vicenteg.mysql_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964537, 0.9.4018 debug, ansible-core 2.21.6). |
| warhorse.swag_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964544, 0.9.4018 debug, ansible-core 2.21.6). |
| wtanaka.keepassx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964513, 0.9.4018 debug, ansible-core 2.21.6). |
| wtanaka.openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964496, 0.9.4018 debug, ansible-core 2.21.6). |
| wtanaka.wireshark | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964558, 0.9.4018 debug, ansible-core 2.21.6). |
| xanmanning.awscli | ✅ Clean (ubuntu, round29964535, 0.9.4018 debug, ansible-core 2.21.6). |
| zaxos.swapfile-ansible-role | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964526, 0.9.4018 debug, ansible-core 2.21.6). |
| 00willo.sublimetext-3 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964611, 0.9.4021 debug, ansible-core 2.21.6). |
| 030.ansible_eksctl | ✅ Clean (rocky, round29964645, 0.9.4021 debug, ansible-core 2.21.6). |
| 0ta2.bash_completion_role | ✅ Clean (ubuntu, round29964678, 0.9.4021 debug, ansible-core 2.21.6). |
| 0x0i.journald | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964610, 0.9.4021 debug, ansible-core 2.21.6). |
| AerisCloud.dnsmasq-template | ✅ Clean (rocky, round29964663, 0.9.4021 debug, ansible-core 2.21.6). |
| AerisCloud.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964596, 0.9.4021 debug, ansible-core 2.21.6). |
| Benaud12.docker-pi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964641, 0.9.4021 debug, ansible-core 2.21.6). |
| ChristopherDavenport.cacerts-import | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964639, 0.9.4021 debug, ansible-core 2.21.6). |
| Yannik.asterisk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964675, 0.9.4021 debug, ansible-core 2.21.6). |
| aadl.docker-nginx-alpine | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964647, 0.9.4021 debug, ansible-core 2.21.6). |
| abelboldu.cassandra | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964621, 0.9.4021 debug, ansible-core 2.21.6). |
| aboveops.ct_postgres_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964626, 0.9.4021 debug, ansible-core 2.21.6). |
| achaussier.openjdk-jdk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964655, 0.9.4021 debug, ansible-core 2.21.6). |
| adarnimrod.python27 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964609, 0.9.4021 debug, ansible-core 2.21.6). |
| aem_design.aem_package | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964636, 0.9.4021 debug, ansible-core 2.21.6). |
| ahuffman.api | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964595, 0.9.4021 debug, ansible-core 2.21.6). |
| ahuffman.k8s-master | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964674, 0.9.4021 debug, ansible-core 2.21.6). |
| alvistack.httpd | ✅ Clean (rocky, round29964599, 0.9.4021 debug, ansible-core 2.21.6). |
| amtega.vmware_provisioner | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964665, 0.9.4021 debug, ansible-core 2.21.6). |
| amtega.xinetd_service | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964637, 0.9.4021 debug, ansible-core 2.21.6). |
| andock-ci.tag | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964625, 0.9.4021 debug, ansible-core 2.21.6). |
| andrelohmann.azurecli | ✅ Clean (ubuntu, round29964598, 0.9.4021 debug, ansible-core 2.21.6). |
| andrewrothstein.docuum | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964638, 0.9.4021 debug, ansible-core 2.21.6). |
| andrewrothstein.pithos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964588, 0.9.4021 debug, ansible-core 2.21.6). |
| andrewrothstein.vault-consul-cluster | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964679, 0.9.4021 debug, ansible-core 2.21.6). |
| ayltai.vscode_mac | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964632, 0.9.4021 debug, ansible-core 2.21.6). |
| baztian.apt_upgrade | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964623, 0.9.4021 debug, ansible-core 2.21.6). |
| bl0m1.unattended_upgrades | ✅ Clean (rocky, round29964597, 0.9.4021 debug, ansible-core 2.21.6). |
| blalop.docker_arm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964658, 0.9.4021 debug, ansible-core 2.21.6). |
| bradfordwagner.github-runner | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964662, 0.9.4021 debug, ansible-core 2.21.6). |
| buluma.kubernetes | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964654, 0.9.4021 debug, ansible-core 2.21.6). |
| calvinbui.ansible_htpasswd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964613, 0.9.4021 debug, ansible-core 2.21.6). |
| calvinbui.ansible_sonarr_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964682, 0.9.4021 debug, ansible-core 2.21.6). |
| chadek.netdata | ✅ Clean (ubuntu, round29964666, 0.9.4021 debug, ansible-core 2.21.6). |
| chrissam.pmm-server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964643, 0.9.4021 debug, ansible-core 2.21.6). |
| clouddrove.ansible_role_docker_pritunl | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964664, 0.9.4021 debug, ansible-core 2.21.6). |
| cmacrae.sonarr | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964630, 0.9.4021 debug, ansible-core 2.21.6). |
| cnstechnicalgroup.sqlserver-server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964612, 0.9.4021 debug, ansible-core 2.21.6). |
| cypreess.buildpack-node-app | ✅ Clean (rocky, round29964601, 0.9.4021 debug, ansible-core 2.21.6). |
| daixijun.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964668, 0.9.4021 debug, ansible-core 2.21.6). |
| dincho.remote-syslog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964628, 0.9.4021 debug, ansible-core 2.21.6). |
| dougbtv.install-asterisk | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964614, 0.9.4021 debug, ansible-core 2.21.6). |
| f500.php8 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964629, 0.9.4021 debug, ansible-core 2.21.6). |
| freehck.helm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964642, 0.9.4021 debug, ansible-core 2.21.6). |
| freehck.k8s_join | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964685, 0.9.4021 debug, ansible-core 2.21.6). |
| freehck.script_psql_backup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964600, 0.9.4021 debug, ansible-core 2.21.6). |
| gantsign.dockbarx-launcher | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964681, 0.9.4021 debug, ansible-core 2.21.6). |
| geerlingguy.repo-puias | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964648, 0.9.4021 debug, ansible-core 2.21.6). |
| hudecof.box_info | ✅ Clean (rocky, round29964593, 0.9.4021 debug, ansible-core 2.21.6). |
| infothrill.monitorix | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964606, 0.9.4021 debug, ansible-core 2.21.6). |
| joenyland.abcde | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964589, 0.9.4021 debug, ansible-core 2.21.6). |
| joenyland.homeshick | ✅ Clean (rocky, round29964669, 0.9.4021 debug, ansible-core 2.21.6). |
| joenyland.nfs_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964659, 0.9.4021 debug, ansible-core 2.21.6). |
| joenyland.root_user | ✅ Clean (rocky, round29964667, 0.9.4021 debug, ansible-core 2.21.6). |
| joenyland.samba | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964619, 0.9.4021 debug, ansible-core 2.21.6). |
| jtyr.aide | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964657, 0.9.4021 debug, ansible-core 2.21.6). |
| jumperfly.ca | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964627, 0.9.4021 debug, ansible-core 2.21.6). |
| lifeofguenter.sonarr | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964660, 0.9.4021 debug, ansible-core 2.21.6). |
| lpi-code.metatrader | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964602, 0.9.4021 debug, ansible-core 2.21.6). |
| lucab85.ansible_role_motd | ✅ Clean (rocky, round29964615, 0.9.4021 debug, ansible-core 2.21.6). |
| lukaspustina.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964608, 0.9.4021 debug, ansible-core 2.21.6). |
| mats116.java8 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964590, 0.9.4021 debug, ansible-core 2.21.6). |
| mauromedda.ansible_role_pip | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964634, 0.9.4021 debug, ansible-core 2.21.6). |
| mcgrof.bootlinux | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964656, 0.9.4022 debug, ansible-core 2.21.6). |
| micko920.role_build | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964631, 0.9.4021 debug, ansible-core 2.21.6). |
| micko920.role_liferay_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964640, 0.9.4021 debug, ansible-core 2.21.6). |
| mrlesmithjr.influxdb-relay | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964603, 0.9.4021 debug, ansible-core 2.21.6). |
| mrlesmithjr.kafka | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964618, 0.9.4021 debug, ansible-core 2.21.6). |
| mullholland.timezone | ✅ Clean (rocky, round29964661, 0.9.4021 debug, ansible-core 2.21.6). |
| nick_invision.required | ✅ Clean (ubuntu, round29964622, 0.9.4021 debug, ansible-core 2.21.6). |
| niklaszerozero.ocsinventory_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964620, 0.9.4021 debug, ansible-core 2.21.6). |
| officel.etckeeper | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964605, 0.9.4021 debug, ansible-core 2.21.6). |
| officel.yum-repos | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964635, 0.9.4021 debug, ansible-core 2.21.6). |
| osxc.homebrew | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964617, 0.9.4021 debug, ansible-core 2.21.6). |
| pinkeen.time | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964650, 0.9.4021 debug, ansible-core 2.21.6). |
| piwi3910.vmware_loginsight | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964671, 0.9.4021 debug, ansible-core 2.21.6). |
| pogosoftware.etcd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964672, 0.9.4021 debug, ansible-core 2.21.6). |
| ppouliot.ansible_bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964591, 0.9.4021 debug, ansible-core 2.21.6). |
| queeno.uchiwa | ❌ Divergent - issue #3174 (rocky, round29964791, 0.9.4025 debug, ansible-core 2.21.6). |
| richardskumat.ansible_role_samba | ✅ Clean (rocky, round29964651, 0.9.4021 debug, ansible-core 2.21.6). |
| robertdebock.f5_ltm | ✅ Clean (ubuntu, round29964624, 0.9.4021 debug, ansible-core 2.21.6). |
| robertdebock.libvirt | ✅ Clean (ubuntu, round29964684, 0.9.4021 debug, ansible-core 2.21.6). |
| robertdebock.revealmd | ✅ Clean (ubuntu, round29964670, 0.9.4021 debug, ansible-core 2.21.6). |
| softasap.sa-secure-audit-rkhunter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964592, 0.9.4021 debug, ansible-core 2.21.6). |
| stackhpc.os_monasca_monitor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964673, 0.9.4021 debug, ansible-core 2.21.6). |
| sthdev.update_packages | ✅ Clean (rocky, round29964607, 0.9.4021 debug, ansible-core 2.21.6). |
| systemli.prosody | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964633, 0.9.4021 debug, ansible-core 2.21.6). |
| tehtbl.tmux | ✅ Clean (ubuntu, round29964644, 0.9.4021 debug, ansible-core 2.21.6). |
| tobias_richter.netdata | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964616, 0.9.4021 debug, ansible-core 2.21.6). |
| tobias_richter.proxmox_backup | ✅ Clean (ubuntu, round29964680, 0.9.4021 debug, ansible-core 2.21.6). |
| tumf.docker-machine | ✅ Clean (rocky, round29964683, 0.9.4021 debug, ansible-core 2.21.6). |
| vcabourdin.terminator | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964649, 0.9.4021 debug, ansible-core 2.21.6). |
| voidquark.node_exporter | ✅ Clean (rocky, round29964677, 0.9.4021 debug, ansible-core 2.21.6). |
| wangsha.ansible_role_lynis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964646, 0.9.4021 debug, ansible-core 2.21.6). |
| weareinteractive.redis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964676, 0.9.4021 debug, ansible-core 2.21.6). |
| xiaopal.npc_setup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964653, 0.9.4021 debug, ansible-core 2.21.6). |
| zorlin.etcd_cluster | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964594, 0.9.4021 debug, ansible-core 2.21.6). |
| zorlin.patroni | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964656, 0.9.4021 debug, ansible-core 2.21.6). |
| 1mr.motd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964694, 0.9.4022 debug, ansible-core 2.21.6). |
| AerisCloud.firewall | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964746, 0.9.4022 debug, ansible-core 2.21.6). |
| AlexisLessard.docker-prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964711, 0.9.4022 debug, ansible-core 2.21.6). |
| AlphaHydrae.vim | ✅ Clean (ubuntu, round29964701, 0.9.4022 debug, ansible-core 2.21.6). |
| Azulinho.azulinho-yum-repo-epel | ✅ Clean (ubuntu, round29964725, 0.9.4022 debug, ansible-core 2.21.6). |
| ChristopherDavenport.ellucian-wgetrc | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964704, 0.9.4022 debug, ansible-core 2.21.6). |
| EDITD.supervisor_task | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964735, 0.9.4022 debug, ansible-core 2.21.6). |
| HomeSecExplorer.gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964983, 0.9.4026 debug, ansible-core 2.21.6). |
| LasLabs.linux-active-directory | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964722, 0.9.4022 debug, ansible-core 2.21.6). |
| Oefenweb.vagrant | ✅ Clean (ubuntu, round29964695, 0.9.4022 debug, ansible-core 2.21.6). |
| Xenion1987.fastfetch | ✅ Clean (ubuntu, round29964717, 0.9.4022 debug, ansible-core 2.21.6). |
| acandid.apache_tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964732, 0.9.4022 debug, ansible-core 2.21.6). |
| akkerman.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964671, 0.9.4022 debug, ansible-core 2.21.6). |
| almaops.vars | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964728, 0.9.4022 debug, ansible-core 2.21.6). |
| amarao.get-external-ip-via-dyndns | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964693, 0.9.4022 debug, ansible-core 2.21.6). |
| andrelohmann.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964660, 0.9.4022 debug, ansible-core 2.21.6). |
| andrewrothstein.age | ✅ Clean (ubuntu, round29964673, 0.9.4022 debug, ansible-core 2.21.6). |
| andrewrothstein.dotnet-runtime | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964748, 0.9.4022 debug, ansible-core 2.21.6). |
| ansible-city.swap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964745, 0.9.4022 debug, ansible-core 2.21.6). |
| arikkert.nrpe_check_podman | ✅ Clean (rocky, round29965089, 0.9.4026 debug, ansible-core 2.21.6). |
| bennojoy.kerberos_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964684, 0.9.4022 debug, ansible-core 2.21.6). |
| bilalcaliskan.kafka | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964709, 0.9.4022 debug, ansible-core 2.21.6). |
| binbash_inc.ansible_role_common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964662, 0.9.4022 debug, ansible-core 2.21.6). |
| buluma.envoy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964686, 0.9.4022 debug, ansible-core 2.21.6). |
| calvinbui.ansible_confluence_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964741, 0.9.4022 debug, ansible-core 2.21.6). |
| calvinbui.ansible_couchpotato_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964707, 0.9.4022 debug, ansible-core 2.21.6). |
| calvinbui.ansible_jdownloader_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964702, 0.9.4022 debug, ansible-core 2.21.6). |
| calvinbui.ansible_nzbget_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964692, 0.9.4022 debug, ansible-core 2.21.6). |
| calvinbui.ansible_qbittorrent_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964672, 0.9.4022 debug, ansible-core 2.21.6). |
| chasinglogic.ansible_users | ✅ Clean (rocky, round29964730, 0.9.4022 debug, ansible-core 2.21.6). |
| clouddrove.ansible_role_docker_caddy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964690, 0.9.4022 debug, ansible-core 2.21.6). |
| cyberitas.mariadb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964663, 0.9.4022 debug, ansible-core 2.21.6). |
| cyberitas.sqlserver | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964668, 0.9.4022 debug, ansible-core 2.21.6). |
| derbunman.debuild | ✅ Clean (ubuntu, round29964749, 0.9.4022 debug, ansible-core 2.21.6). |
| djonasson.xdg_bds | ✅ Clean (ubuntu, round29964739, 0.9.4022 debug, ansible-core 2.21.6). |
| dodas.kubecreate | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964685, 0.9.4022 debug, ansible-core 2.21.6). |
| drkhsh.journald_upload | ✅ Clean (ubuntu, round29964661, 0.9.4022 debug, ansible-core 2.21.6). |
| dzangolab.apt_update_packages | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964666, 0.9.4022 debug, ansible-core 2.21.6). |
| f500.php_xdebug | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964687, 0.9.4022 debug, ansible-core 2.21.6). |
| freehck.k8s_calico | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964681, 0.9.4022 debug, ansible-core 2.21.6). |
| freehck.sleep | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964678, 0.9.4022 debug, ansible-core 2.21.6). |
| gano2018.ansible_os_init | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964658, 0.9.4022 debug, ansible-core 2.21.6). |
| gokev.motd-splash | ✅ Clean (rocky, round29964676, 0.9.4022 debug, ansible-core 2.21.6). |
| grycap.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964719, 0.9.4022 debug, ansible-core 2.21.6). |
| guidugli.user | ✅ Clean (rocky, round29964740, 0.9.4022 debug, ansible-core 2.21.6). |
| gzm55.reachable | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964674, 0.9.4022 debug, ansible-core 2.21.6). |
| hax0rbana_adam.minecraft_bedrock_edition | ✅ Clean (ubuntu, round29964689, 0.9.4022 debug, ansible-core 2.21.6). |
| hedii.youtube-dl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964795, 0.9.4025 debug, ansible-core 2.21.6). |
| hudecof.users | ✅ Clean (ubuntu, round29964667, 0.9.4022 debug, ansible-core 2.21.6). |
| indigo-dc.ams_config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964744, 0.9.4022 debug, ansible-core 2.21.6). |
| javicv.create_user | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964680, 0.9.4022 debug, ansible-core 2.21.6). |
| javicv.update_system | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964679, 0.9.4022 debug, ansible-core 2.21.6). |
| jdauphant.ssh-config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964683, 0.9.4022 debug, ansible-core 2.21.6). |
| jebovic.ohmyzsh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964688, 0.9.4022 debug, ansible-core 2.21.6). |
| jetune.maven | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964752, 0.9.4022 debug, ansible-core 2.21.6). |
| joenyland.off_site_backup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964710, 0.9.4022 debug, ansible-core 2.21.6). |
| joenyland.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964712, 0.9.4022 debug, ansible-core 2.21.6). |
| joenyland.sudo | ✅ Clean (ubuntu, round29964669, 0.9.4022 debug, ansible-core 2.21.6). |
| jonathanio.java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964682, 0.9.4022 debug, ansible-core 2.21.6). |
| jstet.initial_server_setup | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964665, 0.9.4022 debug, ansible-core 2.21.6). |
| juju4.firefox_config | ✅ Clean (ubuntu, round29964721, 0.9.4022 debug, ansible-core 2.21.6). |
| justin_p.gophish | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964731, 0.9.4022 debug, ansible-core 2.21.6). |
| kbrebanov.vault | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964659, 0.9.4022 debug, ansible-core 2.21.6). |
| ksiig.plexmediaserver | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964715, 0.9.4022 debug, ansible-core 2.21.6). |
| lean_delivery.gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964713, 0.9.4022 debug, ansible-core 2.21.6). |
| leonkura.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964664, 0.9.4022 debug, ansible-core 2.21.6). |
| likg.repo-icinga | ✅ Clean (rocky, round29964700, 0.9.4022 debug, ansible-core 2.21.6). |
| locationlabs.el-network | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964734, 0.9.4022 debug, ansible-core 2.21.6). |
| lucasmaurice.elk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964708, 0.9.4022 debug, ansible-core 2.21.6). |
| lukaspustina.iptables | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964742, 0.9.4022 debug, ansible-core 2.21.6). |
| mcgrof.install_vagrant_boxes | ✅ Clean (rocky, round29964716, 0.9.4022 debug, ansible-core 2.21.6). |
| mwmahlberg.sssh | ✅ Clean (ubuntu, round29964705, 0.9.4022 debug, ansible-core 2.21.6). |
| ndench.fakes3 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964696, 0.9.4022 debug, ansible-core 2.21.6). |
| nfaction.ansible_bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964698, 0.9.4022 debug, ansible-core 2.21.6). |
| nfaction.ansible_x0_vnc | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964714, 0.9.4022 debug, ansible-core 2.21.6). |
| notmycloud.podman_systemd | ❌ Divergent - issue #3174 (ubuntu, round29964792, 0.9.4025 debug, ansible-core 2.21.6). |
| ontic.php | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964750, 0.9.4022 debug, ansible-core 2.21.6). |
| opstree_devops.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964670, 0.9.4022 debug, ansible-core 2.21.6). |
| pinkeen.elasticsearch | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964718, 0.9.4022 debug, ansible-core 2.21.6). |
| pinkeen.nginx | ✅ Clean (rocky, round29964720, 0.9.4022 debug, ansible-core 2.21.6). |
| rahul0705.apache | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964733, 0.9.4022 debug, ansible-core 2.21.6). |
| robertdebock.stratis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964703, 0.9.4022 debug, ansible-core 2.21.6). |
| robertdebock.virtualbox | ✅ Clean (rocky, round29964789, 0.9.4025 debug, ansible-core 2.21.6). |
| s2ansible.deluser | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964677, 0.9.4022 debug, ansible-core 2.21.6). |
| s2ansible.postfix | ✅ Clean (rocky, round29964754, 0.9.4022 debug, ansible-core 2.21.6). |
| s2ansible.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964753, 0.9.4022 debug, ansible-core 2.21.6). |
| sardpost.java8 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964737, 0.9.4022 debug, ansible-core 2.21.6). |
| smartgic.mycroft | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964727, 0.9.4022 debug, ansible-core 2.21.6). |
| sukhorukovmv.adduser | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964751, 0.9.4022 debug, ansible-core 2.21.6). |
| tschifftner.munin | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964706, 0.9.4022 debug, ansible-core 2.21.6). |
| tschifftner.php5-fpm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964675, 0.9.4022 debug, ansible-core 2.21.6). |
| tschifftner.yarn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964723, 0.9.4022 debug, ansible-core 2.21.6). |
| vicenteg.mapr_python | ✅ Clean (rocky, round29964736, 0.9.4022 debug, ansible-core 2.21.6). |
| webbylab.exim4-sender | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964724, 0.9.4022 debug, ansible-core 2.21.6). |
| wilmardo.plexupdate | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964691, 0.9.4022 debug, ansible-core 2.21.6). |
| wladosnull.ssita_geocitizen_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964699, 0.9.4022 debug, ansible-core 2.21.6). |
| wtanaka.protobuf-compiler | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964729, 0.9.4022 debug, ansible-core 2.21.6). |
| yauh.lamp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964726, 0.9.4022 debug, ansible-core 2.21.6). |
| AdopteUnOps.rancher-install-stack | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964878, 0.9.4025 debug, ansible-core 2.21.6). |
| GoContainer.docker-local-persist | ✅ Clean (ubuntu, round29964876, 0.9.4025 debug, ansible-core 2.21.6). |
| HanXHX.dotdeb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964843, 0.9.4025 debug, ansible-core 2.21.6). |
| ItinerisLtd.trellis_install_wp_cli_via_composer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964813, 0.9.4025 debug, ansible-core 2.21.6). |
| MWojtowicz.semodule | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964883, 0.9.4025 debug, ansible-core 2.21.6). |
| OT-OSM.prometheus_exporters | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964811, 0.9.4025 debug, ansible-core 2.21.6). |
| Open-Future-Belgium.Zabbix-Agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964833, 0.9.4025 debug, ansible-core 2.21.6). |
| acandid.apache | ✅ Clean (rocky, round29964817, 0.9.4025 debug, ansible-core 2.21.6). |
| adrianjuhl.yq | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964854, 0.9.4025 debug, ansible-core 2.21.6). |
| amtega.sysctl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964985, 0.9.4026 debug, ansible-core 2.21.6). |
| andrelohmann.prometheus_node_exporter | ✅ Clean (ubuntu, round29964860, 0.9.4025 debug, ansible-core 2.21.6). |
| andrewrothstein.dcb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964851, 0.9.4025 debug, ansible-core 2.21.6). |
| andrewrothstein.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964884, 0.9.4025 debug, ansible-core 2.21.6). |
| appian.macos-power | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964798, 0.9.4025 debug, ansible-core 2.21.6). |
| aries1980.k9s | ✅ Clean (rocky, round29964875, 0.9.4025 debug, ansible-core 2.21.6). |
| arikkert.nrpe | ✅ Clean (rocky, round29964853, 0.9.4025 debug, ansible-core 2.21.6). |
| arnobirchler.create-account | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964800, 0.9.4025 debug, ansible-core 2.21.6). |
| ayltai.macos_appstore | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964844, 0.9.4025 debug, ansible-core 2.21.6). |
| azavea.virtualenv | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964803, 0.9.4025 debug, ansible-core 2.21.6). |
| badsectorlabs.ludus_xz_backdoor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964819, 0.9.4025 debug, ansible-core 2.21.6). |
| bassinator.net_sync | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964847, 0.9.4025 debug, ansible-core 2.21.6). |
| bodsch.dhcpd | ❌ Divergent - issue #3176 (ubuntu, round29964984, 0.9.4026 debug, ansible-core 2.21.6). |
| brianhartsock.prezto | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964823, 0.9.4025 debug, ansible-core 2.21.6). |
| brisho.sSMTP | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964815, 0.9.4025 debug, ansible-core 2.21.6). |
| buluma.kubectl | ✅ Clean (ubuntu, round29964868, 0.9.4025 debug, ansible-core 2.21.6). |
| calvinbui.ansible_nextcloud_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964804, 0.9.4025 debug, ansible-core 2.21.6). |
| calvinbui.ansible_organizr_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964805, 0.9.4025 debug, ansible-core 2.21.6). |
| calvinbui.ansible_postgres_docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964839, 0.9.4025 debug, ansible-core 2.21.6). |
| cevich.subscribed | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964838, 0.9.4025 debug, ansible-core 2.21.6). |
| chauanhtuandl.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964816, 0.9.4025 debug, ansible-core 2.21.6). |
| clearlinux.ciao-common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964835, 0.9.4025 debug, ansible-core 2.21.6). |
| cloud3rsio.yumrepo_remi | ✅ Clean (rocky, round29964837, 0.9.4025 debug, ansible-core 2.21.6). |
| cvicens.ansible_openshift_sonarqube | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964862, 0.9.4025 debug, ansible-core 2.21.6). |
| danielpieper.tilt | ✅ Clean (ubuntu, round29964830, 0.9.4025 debug, ansible-core 2.21.6). |
| diadzine.ansible-role-yum-cron | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964818, 0.9.4025 debug, ansible-core 2.21.6). |
| dockpack.base_tailscale | ✅ Clean (rocky, round29964859, 0.9.4025 debug, ansible-core 2.21.6). |
| elan.opencast_postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964869, 0.9.4025 debug, ansible-core 2.21.6). |
| enr0s.ansible_role_docker | ⚠ only INJECT_FACTS_AS_VARS deprecation warnings differ (ubuntu, round29964828, 0.9.4025 debug, ansible-core 2.21.6). |
| erozario.zabbix-agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964846, 0.9.4025 debug, ansible-core 2.21.6). |
| evogalaxy.java8 | ⚠ only INJECT_FACTS_AS_VARS deprecation warnings differ (rocky, round29964881, 0.9.4025 debug, ansible-core 2.21.6). |
| ezamriy.mongodb_org_repo | ✅ Clean (rocky, round29964799, 0.9.4025 debug, ansible-core 2.21.6). |
| f500.php_extensions | ✅ Clean (rocky, round29964827, 0.9.4025 debug, ansible-core 2.21.6). |
| freehck.k8s_app | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964831, 0.9.4025 debug, ansible-core 2.21.6). |
| gepardec.basics | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964874, 0.9.4025 debug, ansible-core 2.21.6). |
| grycap.influxdb | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964841, 0.9.4025 debug, ansible-core 2.21.6). |
| gwerlas.crew | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964857, 0.9.4025 debug, ansible-core 2.21.6). |
| haghighi_ahmad.reboot | ✅ Clean (rocky, round29964873, 0.9.4025 debug, ansible-core 2.21.6). |
| hax0rbana_adam.apt_repo | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964812, 0.9.4025 debug, ansible-core 2.21.6). |
| idealista.vector_role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964826, 0.9.4025 debug, ansible-core 2.21.6). |
| idealista.wildfly-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964880, 0.9.4025 debug, ansible-core 2.21.6). |
| indigo-dc.spark-mesos | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964887, 0.9.4025 debug, ansible-core 2.21.6). |
| infOpen.php-apcu | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964886, 0.9.4025 debug, ansible-core 2.21.6). |
| infOpen.vsftpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964867, 0.9.4025 debug, ansible-core 2.21.6). |
| infothrill.cherrymusic | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964987, 0.9.4026 debug, ansible-core 2.21.6). |
| ivansible.lin_rclone | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964820, 0.9.4025 debug, ansible-core 2.21.6). |
| jtprogru.systemd_mounts | ✅ Clean (rocky, round29964863, 0.9.4025 debug, ansible-core 2.21.6). |
| jumperfly.kubelet | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964877, 0.9.4025 debug, ansible-core 2.21.6). |
| jumperfly.ssl_cert | ❌ Divergent (ubuntu, round29964986, 0.9.4026 debug, ansible-core 2.21.6). |
| kbrebanov.golang | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964824, 0.9.4025 debug, ansible-core 2.21.6). |
| kso512.mpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964879, 0.9.4025 debug, ansible-core 2.21.6). |
| lean_delivery.solr_cloud | ⚠ only INJECT_FACTS_AS_VARS deprecation warnings differ (rocky, round29964809, 0.9.4025 debug, ansible-core 2.21.6). |
| lukapetrovic-git.longhorn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964834, 0.9.4025 debug, ansible-core 2.21.6). |
| lukaspustina.bosun_agent | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964810, 0.9.4025 debug, ansible-core 2.21.6). |
| lukaspustina.unix_users | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964871, 0.9.4025 debug, ansible-core 2.21.6). |
| mbaran0v.ansible_role_alertmanager_bot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964836, 0.9.4025 debug, ansible-core 2.21.6). |
| micko920.role_shinyproxy_config | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964861, 0.9.4025 debug, ansible-core 2.21.6). |
| migibert.orientdb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964850, 0.9.4025 debug, ansible-core 2.21.6). |
| naftulikay.google-cloud-sdk | ✅ Clean (rocky, round29964829, 0.9.4025 debug, ansible-core 2.21.6). |
| nephelaiio.i3 | ✅ Clean (ubuntu, round29964790, 0.9.4025 debug, ansible-core 2.21.6). |
| noobient.java | ✅ Clean (rocky, round29964821, 0.9.4025 debug, ansible-core 2.21.6). |
| notmycloud.yaml2ini | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964870, 0.9.4025 debug, ansible-core 2.21.6). |
| oasis_roles.prepare_ceph_adm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964852, 0.9.4025 debug, ansible-core 2.21.6). |
| panchal_yash.percona_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964822, 0.9.4025 debug, ansible-core 2.21.6). |
| philnewm.vbox_guest | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964885, 0.9.4025 debug, ansible-core 2.21.6). |
| pinkeen.firewalld | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964872, 0.9.4025 debug, ansible-core 2.21.6). |
| pinkeen.supervisord | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964864, 0.9.4025 debug, ansible-core 2.21.6). |
| pinkeen.user-cronjobs | ✅ Clean (rocky, round29964845, 0.9.4025 debug, ansible-core 2.21.6). |
| pmbauer.tarsnap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964808, 0.9.4025 debug, ansible-core 2.21.6). |
| pokerops.mongodb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964840, 0.9.4025 debug, ansible-core 2.21.6). |
| robertdebock.irslackd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964848, 0.9.4025 debug, ansible-core 2.21.6). |
| robertdebock.node_red | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964882, 0.9.4025 debug, ansible-core 2.21.6). |
| rolehippie.duply | ✅ Clean (ubuntu, round29964806, 0.9.4025 debug, ansible-core 2.21.6). |
| ryezone_labs.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964855, 0.9.4025 debug, ansible-core 2.21.6). |
| s2ansible.rootpasswd | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964814, 0.9.4025 debug, ansible-core 2.21.6). |
| s2ansible.yumrepo_zabbix | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964865, 0.9.4025 debug, ansible-core 2.21.6). |
| s2ansible.zabbix_agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964825, 0.9.4025 debug, ansible-core 2.21.6). |
| sorrowless.prometheus_blackbox_exporter | ✅ Clean (rocky, round29964849, 0.9.4025 debug, ansible-core 2.21.6). |
| sysco-middleware.oracle-database | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964797, 0.9.4025 debug, ansible-core 2.21.6). |
| teampants.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964796, 0.9.4025 debug, ansible-core 2.21.6). |
| tehtbl.swap | ✅ Clean (ubuntu, round29964802, 0.9.4025 debug, ansible-core 2.21.6). |
| udelarinterior.nfs_server | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964856, 0.9.4025 debug, ansible-core 2.21.6). |
| vbotka.freebsd_mailserver | ⚠ only a community module krikri does not track differs (ubuntu, round29964866, 0.9.4025 debug, ansible-core 2.21.6). |
| zaxos.glusterfs-ansible-role | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964832, 0.9.4025 debug, ansible-core 2.21.6). |
| 1mr.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965080, 0.9.4026 debug, ansible-core 2.21.6). |
| 5KYDEV0P5.skydevops-java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964997, 0.9.4026 debug, ansible-core 2.21.6). |
| AerisCloud.glusterfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965014, 0.9.4026 debug, ansible-core 2.21.6). |
| AerisCloud.p7zip | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965003, 0.9.4026 debug, ansible-core 2.21.6). |
| Akman.memcached | ✅ Clean (ubuntu, round29965074, 0.9.4026 debug, ansible-core 2.21.6). |
| Akman.timezone | ✅ Clean (rocky, round29965013, 0.9.4026 debug, ansible-core 2.21.6). |
| Akrog.storage | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965044, 0.9.4026 debug, ansible-core 2.21.6). |
| EGI-Foundation.voms-client | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965049, 0.9.4026 debug, ansible-core 2.21.6). |
| HanXHX.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965005, 0.9.4026 debug, ansible-core 2.21.6). |
| Jooho.openshift-custom-login-page | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965072, 0.9.4026 debug, ansible-core 2.21.6). |
| Maarc.rh-jboss-web-server-tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965034, 0.9.4026 debug, ansible-core 2.21.6). |
| Stouts.ntp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965028, 0.9.4026 debug, ansible-core 2.21.6). |
| acandid.haproxy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965007, 0.9.4026 debug, ansible-core 2.21.6). |
| adellam.389ds_replication | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965042, 0.9.4026 debug, ansible-core 2.21.6). |
| adrianjuhl.skeleton | ✅ Clean (ubuntu, round29965020, 0.9.4026 debug, ansible-core 2.21.6). |
| amritanshu_pandey.pihole_dns_ansible | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965047, 0.9.4026 debug, ansible-core 2.21.6). |
| amtega.cron | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965022, 0.9.4026 debug, ansible-core 2.21.6). |
| andrewrothstein.flask | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964989, 0.9.4026 debug, ansible-core 2.21.6). |
| antonchernik.atlassian-jira | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965039, 0.9.4026 debug, ansible-core 2.21.6). |
| arillso.fqdn | ✅ Clean (ubuntu, round29965062, 0.9.4026 debug, ansible-core 2.21.6). |
| artem_shestakov.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965045, 0.9.4026 debug, ansible-core 2.21.6). |
| aruhier.ansible_role_tlp | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965053, 0.9.4026 debug, ansible-core 2.21.6). |
| bersace.dockerdns | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965076, 0.9.4026 debug, ansible-core 2.21.6). |
| blaet.openvpn | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965006, 0.9.4026 debug, ansible-core 2.21.6). |
| buluma.autofs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964996, 0.9.4026 debug, ansible-core 2.21.6). |
| cesnet.sendmail | ✅ Clean (ubuntu, round29965046, 0.9.4026 debug, ansible-core 2.21.6). |
| chauanhtuandl.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965054, 0.9.4026 debug, ansible-core 2.21.6). |
| cloudweeb.librenms | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965070, 0.9.4026 debug, ansible-core 2.21.6). |
| cloudweeb.nginx_exporter | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965063, 0.9.4026 debug, ansible-core 2.21.6). |
| codeyourinfra.oracle_java8 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965031, 0.9.4026 debug, ansible-core 2.21.6). |
| codingbunch.docker-registry | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965019, 0.9.4026 debug, ansible-core 2.21.6). |
| constrict0r.desktop | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964992, 0.9.4026 debug, ansible-core 2.21.6). |
| constrict0r.iso | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965050, 0.9.4026 debug, ansible-core 2.21.6). |
| cyberitas.php73_remi | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965077, 0.9.4026 debug, ansible-core 2.21.6). |
| danvaida.letsencrypt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965026, 0.9.4026 debug, ansible-core 2.21.6). |
| davidalger.rabbitmq | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965025, 0.9.4026 debug, ansible-core 2.21.6). |
| dilerous.vxflex_mdminstall_all | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965067, 0.9.4026 debug, ansible-core 2.21.6). |
| e1mo.privatebin | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964995, 0.9.4026 debug, ansible-core 2.21.6). |
| ebesson.k3s | ✅ Clean (rocky, round29965043, 0.9.4026 debug, ansible-core 2.21.6). |
| ecaepp.ansible_role_nginx | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965038, 0.9.4026 debug, ansible-core 2.21.6). |
| gano2018.ansible_git | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965015, 0.9.4026 debug, ansible-core 2.21.6). |
| gpe_mw_ansible.3scale_multitenant | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965058, 0.9.4026 debug, ansible-core 2.21.6). |
| grycap.monasca | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965060, 0.9.4026 debug, ansible-core 2.21.6). |
| grycap.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965059, 0.9.4026 debug, ansible-core 2.21.6). |
| hax0rbana_adam.bind9 | ✅ Clean (ubuntu, round29965024, 0.9.4026 debug, ansible-core 2.21.6). |
| hax0rbana_adam.djbdns | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964990, 0.9.4026 debug, ansible-core 2.21.6). |
| hax0rbana_adam.dotnetcore_sdk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965037, 0.9.4026 debug, ansible-core 2.21.6). |
| ihrwein.syslog-ng | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965056, 0.9.4026 debug, ansible-core 2.21.6). |
| iknite.spotify | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965052, 0.9.4026 debug, ansible-core 2.21.6). |
| infamousjoeg.provisioning | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965064, 0.9.4026 debug, ansible-core 2.21.6). |
| jumperfly.root_ca | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965011, 0.9.4026 debug, ansible-core 2.21.6). |
| kbrebanov.apparmor | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965041, 0.9.4026 debug, ansible-core 2.21.6). |
| kbrebanov.kernel_headers | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965051, 0.9.4026 debug, ansible-core 2.21.6). |
| kreinhub.docker_compose_install | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965023, 0.9.4026 debug, ansible-core 2.21.6). |
| kurron.hashicorp | ✅ Clean (ubuntu, round29965066, 0.9.4026 debug, ansible-core 2.21.6). |
| lean_delivery.solr_cluster | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965081, 0.9.4026 debug, ansible-core 2.21.6). |
| lifeofguenter.unbound | ✅ Clean (ubuntu, round29965048, 0.9.4026 debug, ansible-core 2.21.6). |
| lobsterdore.ansible-pdm-mailserver | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965057, 0.9.4026 debug, ansible-core 2.21.6). |
| mablanco.lynis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964994, 0.9.4026 debug, ansible-core 2.21.6). |
| mcgrof.install_terraform | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965021, 0.9.4026 debug, ansible-core 2.21.6). |
| memiah.centos_security_updates | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965032, 0.9.4026 debug, ansible-core 2.21.6). |
| mhalano.skypeforlinux | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964993, 0.9.4026 debug, ansible-core 2.21.6). |
| mrlesmithjr.maas | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965018, 0.9.4026 debug, ansible-core 2.21.6). |
| mullholland.nginx | ✅ Clean (rocky, round29965035, 0.9.4026 debug, ansible-core 2.21.6). |
| mullholland.proxmox_pve | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965036, 0.9.4026 debug, ansible-core 2.21.6). |
| net2grid.composer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965078, 0.9.4026 debug, ansible-core 2.21.6). |
| net2grid.openldap_config | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965010, 0.9.4026 debug, ansible-core 2.21.6). |
| net2grid.packages | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965016, 0.9.4026 debug, ansible-core 2.21.6). |
| officel.yum-default | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965001, 0.9.4026 debug, ansible-core 2.21.6). |
| philnewm.ulauncher | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965075, 0.9.4026 debug, ansible-core 2.21.6). |
| pinkeen.deploy | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965033, 0.9.4026 debug, ansible-core 2.21.6). |
| ppouliot.network_appliance_bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965002, 0.9.4026 debug, ansible-core 2.21.6). |
| ramsailopal.cac_lynis | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965040, 0.9.4026 debug, ansible-core 2.21.6). |
| rnodec.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964988, 0.9.4026 debug, ansible-core 2.21.6). |
| robertdebock.forensics | ✅ Clean (rocky, round29965017, 0.9.4026 debug, ansible-core 2.21.6). |
| sansible.jenkins_server | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965027, 0.9.4026 debug, ansible-core 2.21.6). |
| softasap.sa-nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965079, 0.9.4026 debug, ansible-core 2.21.6). |
| softasap.sa-tarsnap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965000, 0.9.4026 debug, ansible-core 2.21.6). |
| souenzzo.pathogit | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965009, 0.9.4026 debug, ansible-core 2.21.6). |
| stackhpc.os-manila-mount | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965029, 0.9.4026 debug, ansible-core 2.21.6). |
| thulium_drake.journald | ✅ Clean (ubuntu, round29965004, 0.9.4026 debug, ansible-core 2.21.6). |
| tjtoml.mattermost | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965073, 0.9.4026 debug, ansible-core 2.21.6). |
| triplepoint.gateway_routing_and_nat | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965065, 0.9.4026 debug, ansible-core 2.21.6). |
| triplepoint.secure_emailer | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964999, 0.9.4026 debug, ansible-core 2.21.6). |
| trombik.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965012, 0.9.4026 debug, ansible-core 2.21.6). |
| tschifftner.munin_node | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965068, 0.9.4026 debug, ansible-core 2.21.6). |
| tychobrouwer.nordvpn | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29964991, 0.9.4026 debug, ansible-core 2.21.6). |
| vantaworks.tomcat | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29965030, 0.9.4026 debug, ansible-core 2.21.6). |
| victorock.tower_config | ✅ Clean (rocky, round29965071, 0.9.4026 debug, ansible-core 2.21.6). |
| votum.magento2 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965069, 0.9.4026 debug, ansible-core 2.21.6). |
| weareinteractive.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965061, 0.9.4026 debug, ansible-core 2.21.6). |
| wesmarcum.sudo | ✅ Clean (ubuntu, round29965008, 0.9.4026 debug, ansible-core 2.21.6). |
| wtanaka.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29965055, 0.9.4026 debug, ansible-core 2.21.6). |
| wtanaka.tor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29964998, 0.9.4026 debug, ansible-core 2.21.6). |
