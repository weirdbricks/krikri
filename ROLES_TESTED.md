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
| geerlingguy.apache | ✅ Clean (rocky, round29931706, 0.9.3234 debug, ansible-core 2.21.6). |
| geerlingguy.git | ✅ Clean (ubuntu, round29931707, 0.9.3234 debug, ansible-core 2.21.6). |
| geerlingguy.jenkins | ⚠ both engines fail identically (broken role/host), byte-identical (ubuntu, round29931711, 0.9.3234 debug, ansible-core 2.21.6). |
| geerlingguy.nginx | ✅ Clean (ubuntu, round29931705, 0.9.3234 debug, ansible-core 2.21.6). |
| geerlingguy.redis | ✅ Clean (ubuntu, round29931709, 0.9.3234 debug, ansible-core 2.21.6). |
| geerlingguy.security | ⚠ both engines fail identically (broken role/host), byte-identical (rocky, round29931708, 0.9.3234 debug, ansible-core 2.21.6). |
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
