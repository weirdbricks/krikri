# Roles Tested

Roles the automated loop has run as real-host `krikri-playbook` vs
`ansible-playbook` rounds, with each role's **current** status. A role's row
is rewritten when it is re-run.

The 2026-11-28 reset cleared this table so the Galaxy draw starts again at
the top of the download ranking, since the roles tested so far (about
14,000) put the draw deep into the long tail. The previous table, every
round before the reset, is kept beside this file in
`ROLES_TESTED.full-2026-11-28.md`.

## Per-role status

| Role | Status |
| --- | --- |
| Anthony25.kubernetes-ampache | ❌ Divergent - issue #1984 (ubuntu, round29931659, 0.9.3234 debug, ansible-core 2.21.6). |
| CoffeeITWorks.ansible_role_nagios | ❌ Divergent - issue #1985 (ubuntu, round29931669, 0.9.3234 debug, ansible-core 2.21.6). |
| GR360RY.couchpotato | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931607, 0.9.3234 debug, ansible-core 2.21.6). |
| Mallear.supervisord-aws-linux | ✅ Clean (rocky, round29931612, 0.9.3234 debug, ansible-core 2.21.6). |
| Oefenweb.memcached | ✅ Clean (ubuntu, round29931714, 0.9.3234 debug, ansible-core 2.21.6). |
| SphericalElephant.common | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931702, 0.9.3234 debug, ansible-core 2.21.6). |
| Temelio.exim4 | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931688, 0.9.3234 debug, ansible-core 2.21.6). |
| Temelio.iptables_persistent | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931700, 0.9.3234 debug, ansible-core 2.21.6). |
| Temelio.php_fpm | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931701, 0.9.3234 debug, ansible-core 2.21.6). |
| Temelio.uwsgi | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931667, 0.9.3234 debug, ansible-core 2.21.6). |
| YasuhiroABE.homegw-openntpd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931666, 0.9.3234 debug, ansible-core 2.21.6). |
| andrelohmann.easy_rsa | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931610, 0.9.3234 debug, ansible-core 2.21.6). |
| andrewrothstein.ignite | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931648, 0.9.3234 debug, ansible-core 2.21.6). |
| andrewrothstein.ssh-user-keygen | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931615, 0.9.3234 debug, ansible-core 2.21.6). |
| ansible-lab.users | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931661, 0.9.3234 debug, ansible-core 2.21.6). |
| antmelekhin.openssh | ✅ Clean (ubuntu, round29931699, 0.9.3234 debug, ansible-core 2.21.6). |
| arthurfelipems.adduser_gitkeys | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931657, 0.9.3234 debug, ansible-core 2.21.6). |
| axmac.axmac_apache | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931638, 0.9.3234 debug, ansible-core 2.21.6). |
| binarycode.openstack-swift-controller | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931622, 0.9.3234 debug, ansible-core 2.21.6). |
| budimanjojo.duo_ssh | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931632, 0.9.3234 debug, ansible-core 2.21.6). |
| budimanjojo.update | ✅ Clean (rocky, round29931640, 0.9.3234 debug, ansible-core 2.21.6). |
| clouddrove.ansible_role_docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931713, 0.9.3234 debug, ansible-core 2.21.6). |
| cloudify.hostname | ✅ Clean (ubuntu, round29931647, 0.9.3234 debug, ansible-core 2.21.6). |
| cornfeedhobo_openvpn | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29931620, 0.9.3234 debug, ansible-core 2.21.6). |
| cowops.debian-supervisor | ✅ Clean (ubuntu, round29931671, 0.9.3234 debug, ansible-core 2.21.6). |
| crivetimihai.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931690, 0.9.3234 debug, ansible-core 2.21.6). |
| d3atiq.net_tools_networking | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931658, 0.9.3234 debug, ansible-core 2.21.6). |
| derjd.openstack_wrapper | ❌ Divergent - issue #1986 (rocky, round29931656, 0.9.3234 debug, ansible-core 2.21.6). |
| devops.memcached | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931645, 0.9.3234 debug, ansible-core 2.21.6). |
| devsoul.psysh | ✅ Clean (ubuntu, round29931637, 0.9.3234 debug, ansible-core 2.21.6). |
| dockpack.gpg_agent | ✅ Clean (rocky, round29931646, 0.9.3234 debug, ansible-core 2.21.6). |
| dubzland.plex | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931623, 0.9.3234 debug, ansible-core 2.21.6). |
| dwagelaar.coreos_bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931611, 0.9.3234 debug, ansible-core 2.21.6). |
| edunham.xcode | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931628, 0.9.3234 debug, ansible-core 2.21.6). |
| edwardtheharris.alpha | ✅ Clean (rocky, round29931678, 0.9.3234 debug, ansible-core 2.21.6). |
| edwardtheharris.linode | ✅ Clean (ubuntu, round29931625, 0.9.3234 debug, ansible-core 2.21.6). |
| emcstack.bonding | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931629, 0.9.3234 debug, ansible-core 2.21.6). |
| firehed.self-signed-ssl | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931704, 0.9.3234 debug, ansible-core 2.21.6). |
| franlr.issue | ✅ Clean (ubuntu, round29931617, 0.9.3234 debug, ansible-core 2.21.6). |
| freedomofpress.riemann | ❌ Divergent - issue #1987 (ubuntu, round29931639, 0.9.3234 debug, ansible-core 2.21.6). |
| geerlingguy.apache | ✅ Clean (rocky, round29931868, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.git | ✅ Clean (ubuntu, round29931869, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931711, 0.9.3234 debug, ansible-core 2.21.6). |
| geerlingguy.nginx | ✅ Clean (ubuntu, round29931867, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.redis | ✅ Clean (ubuntu, round29931871, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.security | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931870, 0.9.3243 debug, ansible-core 2.21.6). |
| genadipost.epel_repositories | ✅ Clean (ubuntu, round29931633, 0.9.3234 debug, ansible-core 2.21.6). |
| genialis.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931624, 0.9.3234 debug, ansible-core 2.21.6). |
| grdavies.nutanix_role_prism_init_api | ✅ Clean (rocky, round29931616, 0.9.3234 debug, ansible-core 2.21.6). |
| grokon.adduser | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931654, 0.9.3234 debug, ansible-core 2.21.6). |
| groks.repo-extra | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931649, 0.9.3234 debug, ansible-core 2.21.6). |
| grzegorzfranus_fail2ban | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29931652, 0.9.3234 debug, ansible-core 2.21.6). |
| honomoa.apt | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931636, 0.9.3234 debug, ansible-core 2.21.6). |
| indigo-dc.ambertools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931605, 0.9.3234 debug, ansible-core 2.21.6). |
| jbronn.ansible-ssh-hardening | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931651, 0.9.3234 debug, ansible-core 2.21.6). |
| jellevandehaterd.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931685, 0.9.3234 debug, ansible-core 2.21.6). |
| jm1.common | ✅ Clean (rocky, round29931662, 0.9.3234 debug, ansible-core 2.21.6). |
| jrgoldfinemiddleton.vim | ✅ Clean (rocky, round29931680, 0.9.3234 debug, ansible-core 2.21.6). |
| jtyr.ansible_rpmbuild | ❌ Divergent - issue #1988 (rocky, round29931608, 0.9.3234 debug, ansible-core 2.21.6). |
| jtyr.bacula_console | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931679, 0.9.3234 debug, ansible-core 2.21.6). |
| kleinstuff.centos_base | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931627, 0.9.3234 debug, ansible-core 2.21.6). |
| koalakangaroo.redhat-insights-client | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931677, 0.9.3234 debug, ansible-core 2.21.6). |
| kuon.postgresql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931650, 0.9.3234 debug, ansible-core 2.21.6). |
| laxathom.sourceguardian | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931613, 0.9.3234 debug, ansible-core 2.21.6). |
| melhindi.intel_sgx_sdk | ❌ Divergent - issue #1985 (rocky, round29931670, 0.9.3234 debug, ansible-core 2.21.6). |
| mireiawen.mosh | ✅ Clean (ubuntu, round29931655, 0.9.3234 debug, ansible-core 2.21.6). |
| mivek.fail2ban_exporter | ✅ Clean (ubuntu, round29931609, 0.9.3234 debug, ansible-core 2.21.6). |
| mojeda101_ludus_kali_setup | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29931653, 0.9.3234 debug, ansible-core 2.21.6). |
| mtze.rke2 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931689, 0.9.3234 debug, ansible-core 2.21.6). |
| notmycloud.ssh_keyscan | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931686, 0.9.3234 debug, ansible-core 2.21.6). |
| pavlozt.certbot_cloudflare | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931660, 0.9.3234 debug, ansible-core 2.21.6). |
| pcm32.ansible_role_supervisor | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931681, 0.9.3234 debug, ansible-core 2.21.6). |
| pescobar.tomcat | ✅ Clean (rocky, round29931664, 0.9.3234 debug, ansible-core 2.21.6). |
| philippwaller.qemu_guest_agent | ✅ Clean (rocky, round29931668, 0.9.3234 debug, ansible-core 2.21.6). |
| philnewm_system_packages | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29931606, 0.9.3234 debug, ansible-core 2.21.6). |
| pierky.arouteserver | ❌ Divergent - issue #1989 (rocky, round29931684, 0.9.3234 debug, ansible-core 2.21.6). |
| pozgo.centos-kernel-update | ❌ Divergent - issue #1985 (rocky, round29931694, 0.9.3234 debug, ansible-core 2.21.6). |
| ptavares.ansible_role_terragrunt | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931691, 0.9.3234 debug, ansible-core 2.21.6). |
| pylabs.netbox | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931674, 0.9.3234 debug, ansible-core 2.21.6). |
| raguilera82.java | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931683, 0.9.3234 debug, ansible-core 2.21.6). |
| rgibert.dosbox_gog | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931626, 0.9.3234 debug, ansible-core 2.21.6). |
| rolehippie.checkmk | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931630, 0.9.3234 debug, ansible-core 2.21.6). |
| rpcpool.solana_rpc_haproxy | ❌ Divergent - issue #1985 (ubuntu, round29931712, 0.9.3234 debug, ansible-core 2.21.6). |
| securCom.repo_scl | ✅ Clean (rocky, round29931672, 0.9.3234 debug, ansible-core 2.21.6). |
| seljuke.kafka | ✅ Clean (ubuntu, round29931673, 0.9.3234 debug, ansible-core 2.21.6). |
| sfromm.collectd | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931676, 0.9.3234 debug, ansible-core 2.21.6). |
| sfromm.logstash | ❌ Divergent - issue #1990 (ubuntu, round29931675, 0.9.3234 debug, ansible-core 2.21.6). |
| shelleg.cratedb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931663, 0.9.3234 debug, ansible-core 2.21.6). |
| shelleg.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931618, 0.9.3234 debug, ansible-core 2.21.6). |
| shrikeh.server-density-monitoring | ✅ Clean (rocky, round29931696, 0.9.3234 debug, ansible-core 2.21.6). |
| sigio.lynis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931614, 0.9.3234 debug, ansible-core 2.21.6). |
| sparknsh.sysctl | ✅ Clean (rocky, round29931634, 0.9.3234 debug, ansible-core 2.21.6). |
| sysco-middleware.oracle-soa | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931641, 0.9.3234 debug, ansible-core 2.21.6). |
| thydel.patch | ✅ Clean (ubuntu, round29931665, 0.9.3234 debug, ansible-core 2.21.6). |
| timstaley.comet | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931682, 0.9.3234 debug, ansible-core 2.21.6). |
| timstaley.voeventdb | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931703, 0.9.3234 debug, ansible-core 2.21.6). |
| tosin2013_kvm_cloud_init_vm | ❌ BLOCKED: (ubuntu, round29931643, 0.9.3234 debug, ansible-core 2.21.6). |
| trombik.dbus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931635, 0.9.3234 debug, ansible-core 2.21.6). |
| troykinsella.go | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931644, 0.9.3234 debug, ansible-core 2.21.6). |
| troykinsella.me | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931698, 0.9.3234 debug, ansible-core 2.21.6). |
| tyoshii.phalcon | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931695, 0.9.3234 debug, ansible-core 2.21.6). |
| ucsblibrary.fits | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931693, 0.9.3234 debug, ansible-core 2.21.6). |
| ucsdlib.epel | ✅ Clean (ubuntu, round29931631, 0.9.3234 debug, ansible-core 2.21.6). |
| vahubert.logstash | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931692, 0.9.3234 debug, ansible-core 2.21.6). |
| vccabral.scl-repos | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931697, 0.9.3234 debug, ansible-core 2.21.6). |
| veerendra2.prepare_dev_setup | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931642, 0.9.3234 debug, ansible-core 2.21.6). |
| wosg-virtualenv_packer-debian | ❌ BLOCKED: (ubuntu, round29931687, 0.9.3234 debug, ansible-core 2.21.6). |
| ykhrustalev.basenode | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931621, 0.9.3234 debug, ansible-core 2.21.6). |
| ypid.dm | ❌ Divergent - issue #1991 (ubuntu, round29931710, 0.9.3234 debug, ansible-core 2.21.6). |
| yurihs.mariadb_backup | ❌ Divergent - issue #1992 (ubuntu, round29931619, 0.9.3234 debug, ansible-core 2.21.6). |
| 0x0i.systemd | ✅ Clean (rocky, round29931772, 0.9.3243 debug, ansible-core 2.21.6). |
| DavidWittman.redis | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931842, 0.9.3243 debug, ansible-core 2.21.6). |
| Stouts.limits | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931794, 0.9.3243 debug, ansible-core 2.21.6). |
| UnderGreen.prometheus-exporters-common | ✅ Clean (ubuntu, round29931833, 0.9.3243 debug, ansible-core 2.21.6). |
| ahuffman.resolv | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931823, 0.9.3243 debug, ansible-core 2.21.6). |
| ajsalminen.hosts | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931776, 0.9.3243 debug, ansible-core 2.21.6). |
| anarcher.docker | ❌ Divergent - issue #1993 (rocky, round29931875, 0.9.3243 debug, ansible-core 2.21.6). |
| andrewrothstein.kubectl | ✅ Clean (ubuntu, round29931781, 0.9.3243 debug, ansible-core 2.21.6). |
| andrewrothstein.unarchive-deps | ✅ Clean (ubuntu, round29931811, 0.9.3243 debug, ansible-core 2.21.6). |
| ansible-ThoTeam.nexus3-oss | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931837, 0.9.3243 debug, ansible-core 2.21.6). |
| ansiblebit.oracle-java | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931800, 0.9.3243 debug, ansible-core 2.21.6). |
| ansistrano.deploy | ✅ Clean (rocky, round29931798, 0.9.3243 debug, ansible-core 2.21.6). |
| ansistrano.rollback | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931808, 0.9.3243 debug, ansible-core 2.21.6). |
| arillso.ca_certificates | ✅ Clean (ubuntu, round29931855, 0.9.3243 debug, ansible-core 2.21.6). |
| arillso.hosts | ❌ Divergent - issue #1994 (rocky, round29931854, 0.9.3243 debug, ansible-core 2.21.6). |
| arillso.logrotate | ❌ Divergent - issue #1993 (rocky, round29931828, 0.9.3243 debug, ansible-core 2.21.6). |
| arillso.postfix | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931864, 0.9.3243 debug, ansible-core 2.21.6). |
| artis3n.tailscale | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931850, 0.9.3243 debug, ansible-core 2.21.6). |
| bilalcaliskan.redis_exporter | ✅ Clean (rocky, round29931874, 0.9.3243 debug, ansible-core 2.21.6). |
| buluma.bootstrap | ✅ Clean (rocky, round29931782, 0.9.3243 debug, ansible-core 2.21.6). |
| buluma.buildtools | ✅ Clean (ubuntu, round29931827, 0.9.3243 debug, ansible-core 2.21.6). |
| buluma.ca_certificates | ✅ Clean (ubuntu, round29931851, 0.9.3243 debug, ansible-core 2.21.6). |
| buluma.core_dependencies | ✅ Clean (rocky, round29931820, 0.9.3243 debug, ansible-core 2.21.6). |
| buluma.epel | ✅ Clean (rocky, round29931806, 0.9.3243 debug, ansible-core 2.21.6). |
| buluma.python_pip | ✅ Clean (rocky, round29931836, 0.9.3243 debug, ansible-core 2.21.6). |
| cloudalchemy.alertmanager | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931810, 0.9.3243 debug, ansible-core 2.21.6). |
| cloudalchemy.blackbox-exporter | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931865, 0.9.3243 debug, ansible-core 2.21.6). |
| cloudalchemy.grafana | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931804, 0.9.3243 debug, ansible-core 2.21.6). |
| cloudalchemy.node_exporter | ❌ Divergent - issue #1995 (ubuntu, round29931795, 0.9.3243 debug, ansible-core 2.21.6). |
| cloudalchemy.prometheus | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931809, 0.9.3243 debug, ansible-core 2.21.6). |
| datadog.datadog | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931769, 0.9.3243 debug, ansible-core 2.21.6). |
| defunctzombie.coreos-bootstrap | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931860, 0.9.3243 debug, ansible-core 2.21.6). |
| dev-sec.os-hardening | ❌ Divergent - issue #1996 (rocky, round29931792, 0.9.3243 debug, ansible-core 2.21.6). |
| dev-sec.ssh-hardening | ❌ Divergent - issue #1997 (rocky, round29931790, 0.9.3243 debug, ansible-core 2.21.6). |
| dj-wasabi.telegraf | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931848, 0.9.3243 debug, ansible-core 2.21.6). |
| elliotweiser.osx-command-line-tools | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931813, 0.9.3243 debug, ansible-core 2.21.6). |
| evrardjp.keepalived | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931815, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.ansible | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931831, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.certbot | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931802, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.clamav | ✅ Clean (ubuntu, round29931863, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.composer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931773, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.docker | ✅ Clean (ubuntu, round29931767, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.drush | ✅ Clean (ubuntu, round29931779, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.elasticsearch | ✅ Clean (rocky, round29931834, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.filebeat | ✅ Clean (ubuntu, round29931801, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.firewall | ✅ Clean (rocky, round29931822, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.glusterfs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931819, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.java | ✅ Clean (rocky, round29931768, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.kibana | ✅ Clean (ubuntu, round29931835, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.memcached | ✅ Clean (ubuntu, round29931777, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.mysql | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931784, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.nfs | ✅ Clean (rocky, round29931774, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.node_exporter | ❌ Divergent - issue #1998 (rocky, round29931840, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.nodejs | ✅ Clean (ubuntu, round29931791, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.ntp | ✅ Clean (rocky, round29931780, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.php | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931771, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.php-versions | ❌ Divergent - issue #1999 (rocky, round29931824, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.php-xdebug | ✅ Clean (rocky, round29931778, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.pip | ✅ Clean (rocky, round29931770, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.postgresql | ✅ Clean (ubuntu, round29931789, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.repo-epel | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931785, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.repo-remi | ✅ Clean (rocky, round29931830, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.ruby | ✅ Clean (ubuntu, round29931861, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.supervisor | ✅ Clean (rocky, round29931866, 0.9.3243 debug, ansible-core 2.21.6). |
| geerlingguy.swap | ✅ Clean (ubuntu, round29931821, 0.9.3243 debug, ansible-core 2.21.6). |
| genadipost.foreman_repositories | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931872, 0.9.3243 debug, ansible-core 2.21.6). |
| giovtorres.epel | ✅ Clean (rocky, round29931862, 0.9.3243 debug, ansible-core 2.21.6). |
| gkarthiks.ansible_drill | ❌ Divergent - issue #2000 (ubuntu, round29931873, 0.9.3243 debug, ansible-core 2.21.6). |
| hifis.unattended_upgrades | ✅ Clean (ubuntu, round29931845, 0.9.3243 debug, ansible-core 2.21.6). |
| igor_nikiforov.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931793, 0.9.3243 debug, ansible-core 2.21.6). |
| igor_nikiforov.etcd | ❌ Divergent - issue #2001 (rocky, round29931816, 0.9.3243 debug, ansible-core 2.21.6). |
| igor_nikiforov.journald | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931841, 0.9.3243 debug, ansible-core 2.21.6). |
| igor_nikiforov.sysctl | ✅ Clean (ubuntu, round29931843, 0.9.3243 debug, ansible-core 2.21.6). |
| jdauphant.nginx | ✅ Clean (ubuntu, round29931857, 0.9.3243 debug, ansible-core 2.21.6). |
| jdauphant.ssl-certs | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931797, 0.9.3243 debug, ansible-core 2.21.6). |
| jnv.unattended-upgrades | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931799, 0.9.3243 debug, ansible-core 2.21.6). |
| jpnewman.elk-logstash-indexer | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931876, 0.9.3243 debug, ansible-core 2.21.6). |
| krzysztof-magosa.docker | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931805, 0.9.3243 debug, ansible-core 2.21.6). |
| kyl191_openvpn | ❌ TIMED_OUT_OR_CRASHED (ubuntu, round29931844, 0.9.3243 debug, ansible-core 2.21.6). |
| lablabs.rke2 | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931839, 0.9.3243 debug, ansible-core 2.21.6). |
| lean_delivery.java | ❌ Divergent - issue #2002 (rocky, round29931858, 0.9.3243 debug, ansible-core 2.21.6). |
| mbaran0v.ansible_role_prometheus_nginxlog_exporter | ❌ Divergent - issue #2003 (rocky, round29931786, 0.9.3243 debug, ansible-core 2.21.6). |
| mbocquet.tmpfs | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931814, 0.9.3243 debug, ansible-core 2.21.6). |
| mrlesmithjr.kvm | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931826, 0.9.3243 debug, ansible-core 2.21.6). |
| mrlesmithjr.netplan | ✅ Clean (ubuntu, round29931829, 0.9.3243 debug, ansible-core 2.21.6). |
| newrelic.newrelic-infra | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931812, 0.9.3243 debug, ansible-core 2.21.6). |
| newrelic.newrelic_install | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931849, 0.9.3243 debug, ansible-core 2.21.6). |
| nginxinc.nginx | ✅ Clean (ubuntu, round29931787, 0.9.3243 debug, ansible-core 2.21.6). |
| nginxinc.nginx_config | ✅ Clean (ubuntu, round29931803, 0.9.3243 debug, ansible-core 2.21.6). |
| nickhammond.logrotate | ✅ Clean (rocky, round29931796, 0.9.3243 debug, ansible-core 2.21.6). |
| nickjj.docker | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931852, 0.9.3243 debug, ansible-core 2.21.6). |
| patrickjahns.promtail | ✅ Clean (ubuntu, round29931859, 0.9.3243 debug, ansible-core 2.21.6). |
| riemers.gitlab-runner | ✅ Clean (ubuntu, round29931817, 0.9.3243 debug, ansible-core 2.21.6). |
| robertdebock.bootstrap | ✅ Clean (rocky, round29931788, 0.9.3243 debug, ansible-core 2.21.6). |
| robertdebock.buildtools | ✅ Clean (ubuntu, round29931847, 0.9.3243 debug, ansible-core 2.21.6). |
| robertdebock.core_dependencies | ✅ Clean (rocky, round29931838, 0.9.3243 debug, ansible-core 2.21.6). |
| robertdebock.epel | ✅ Clean (ubuntu, round29931825, 0.9.3243 debug, ansible-core 2.21.6). |
| robertdebock.python_pip | ✅ Clean (rocky, round29931856, 0.9.3243 debug, ansible-core 2.21.6). |
| rvm.ruby | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931846, 0.9.3243 debug, ansible-core 2.21.6). |
| sensu.sensu | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931832, 0.9.3243 debug, ansible-core 2.21.6). |
| singleplatform-eng.users | ✅ Clean (ubuntu, round29931775, 0.9.3243 debug, ansible-core 2.21.6). |
| wezhai.minio | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931783, 0.9.3243 debug, ansible-core 2.21.6). |
| willshersystems.sshd | ❌ Divergent - issue #2004 (ubuntu, round29931853, 0.9.3243 debug, ansible-core 2.21.6). |
| xanmanning.k3s | ✅ Clean (rocky, round29931818, 0.9.3243 debug, ansible-core 2.21.6). |
| yatesr.timezone | ✅ Clean (ubuntu, round29931807, 0.9.3243 debug, ansible-core 2.21.6). |
