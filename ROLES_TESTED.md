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
| Oefenweb.swapfile | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933567, 0.9.3271 debug, ansible-core 2.21.6). |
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
| arillso.hosts | ❌ Divergent - issue #2063 (ubuntu, round29933512, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.motd | ❌ Divergent (ubuntu, round29933532, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.network | ✅ Clean (ubuntu, round29933554, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.ntp | ✅ Clean (ubuntu, round29933538, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.postfix | ✅ Clean (ubuntu, round29933522, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.repositories | ✅ Clean (rocky, round29933557, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.sshd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933537, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.sudoers | ✅ Clean (rocky, round29933527, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.traefik | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933575, 0.9.3271 debug, ansible-core 2.21.6). |
| arillso.users | ✅ Clean (ubuntu, round29933540, 0.9.3271 debug, ansible-core 2.21.6). |
| artis3n.tailscale | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933508, 0.9.3271 debug, ansible-core 2.21.6). |
| bertvv.bind | ❌ Divergent - issue #2064 (rocky, round29933565, 0.9.3271 debug, ansible-core 2.21.6). |
| brianshumate.consul | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933573, 0.9.3271 debug, ansible-core 2.21.6). |
| buluma.ca_certificates | ✅ Clean (rocky, round29933509, 0.9.3271 debug, ansible-core 2.21.6). |
| buluma.cron | ✅ Clean (ubuntu, round29933548, 0.9.3271 debug, ansible-core 2.21.6). |
| buluma.httpd | ❌ Divergent - issue #2065 (rocky, round29933561, 0.9.3271 debug, ansible-core 2.21.6). |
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
| dj-wasabi.telegraf | ❌ Divergent - issue #2066 (ubuntu, round29933506, 0.9.3271 debug, ansible-core 2.21.6). |
| dubzland.networking | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933582, 0.9.3271 debug, ansible-core 2.21.6). |
| evrardjp.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933484, 0.9.3271 debug, ansible-core 2.21.6). |
| gantsign.golang | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933552, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.apache | ✅ Clean (rocky, round29933577, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.apache-php-fpm | ✅ Clean (rocky, round29933525, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933478, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.clamav | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933521, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.daemonize | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933571, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.elasticsearch | ✅ Clean (ubuntu, round29933492, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.firewall | ✅ Clean (ubuntu, round29933488, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.git | ✅ Clean (ubuntu, round29933578, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.gitlab | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933533, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.glusterfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933486, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.helm | ✅ Clean (ubuntu, round29933530, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.htpasswd | ✅ Clean (ubuntu, round29933568, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.kibana | ✅ Clean (rocky, round29933493, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.mailhog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933526, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.nginx | ✅ Clean (ubuntu, round29933576, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.node_exporter | ✅ Clean (ubuntu, round29933498, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.redis | ✅ Clean (ubuntu, round29933580, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.ruby | ✅ Clean (rocky, round29933519, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.security | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933579, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933524, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.swap | ✅ Clean (rocky, round29933487, 0.9.3271 debug, ansible-core 2.21.6). |
| geerlingguy.varnish | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933535, 0.9.3271 debug, ansible-core 2.21.6). |
| giovtorres.epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933520, 0.9.3271 debug, ansible-core 2.21.6). |
| hifis.unattended_upgrades | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933503, 0.9.3271 debug, ansible-core 2.21.6). |
| idealista.prometheus_jmx_exporter_role | ✅ Clean (rocky, round29933529, 0.9.3271 debug, ansible-core 2.21.6). |
| igor_nikiforov.journald | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933499, 0.9.3271 debug, ansible-core 2.21.6). |
| igor_nikiforov.sysctl | ✅ Clean (rocky, round29933501, 0.9.3271 debug, ansible-core 2.21.6). |
| inovia-team.phantomjs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933584, 0.9.3271 debug, ansible-core 2.21.6). |
| itigoag.packages | ❌ Divergent - issue #2065 (rocky, round29933547, 0.9.3271 debug, ansible-core 2.21.6). |
| jdauphant.nginx | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933515, 0.9.3271 debug, ansible-core 2.21.6). |
| jtyr.motd | ✅ Clean (rocky, round29933553, 0.9.3271 debug, ansible-core 2.21.6). |
| juju4.gift | ❌ Divergent - issue #2067 (ubuntu, round29933583, 0.9.3271 debug, ansible-core 2.21.6). |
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
| sbaerlocher.qemu-guest-agent | ❌ Divergent - issue #2068 (rocky, round29933541, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.snmp | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933528, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933559, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.update_management | ✅ Clean (ubuntu, round29933534, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.veeam-agent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933551, 0.9.3271 debug, ansible-core 2.21.6). |
| sbaerlocher.wp-cli | ✅ Clean (ubuntu, round29933536, 0.9.3271 debug, ansible-core 2.21.6). |
| sensu.sensu | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933490, 0.9.3271 debug, ansible-core 2.21.6). |
| stackhpc.libvirt-host | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29933549, 0.9.3271 debug, ansible-core 2.21.6). |
| stackhpc.libvirt-vm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29933542, 0.9.3271 debug, ansible-core 2.21.6). |
| willshersystems.sshd | ✅ Clean (rocky, round29933511, 0.9.3271 debug, ansible-core 2.21.6). |
| xanmanning.k3s | ✅ Clean (rocky, round29933485, 0.9.3271 debug, ansible-core 2.21.6). |
