# Crinja differential-harness divergence report

Total distinct expressions compared: 3833


## A_crinja_syntax_error_python_ok (0)


## B_crinja_error_python_ok_no_undefined (0)


## C_value_mismatch_no_undefined (7)

- kind=condition `bind_exporter_web_listen_address is iterable and
      bind_exporter_web_listen_address is not mapping and
      bind_exporter_web_listen_address is not string`
  - python: `'TRUE'`
  - crinja: `'FALSE'`
- kind=condition `flag_value is sequence`
  - python: `'TRUE'`
  - crinja: `'FALSE'`
- kind=condition `nvidia_gpu_exporter_web_listen_address is iterable and
      nvidia_gpu_exporter_web_listen_address is not mapping and
      nvidia_gpu_exporter_web_listen_address is not string`
  - python: `'TRUE'`
  - crinja: `'FALSE'`
- kind=output `[x] | reject('equalto', '0.0.0.0:9100') | list`
  - python: `'[Undefined]'`
  - crinja: `'[]'`
- kind=output `[x] | reject('match', '.+:\\\\d+$')`
  - python: `'<generator object select_or_reject at 0x7fed5c8a7ac0>'`
  - crinja: `'[]'`
- kind=output `nfs_exports | map('split') | map('first') | unique`
  - python: `'<generator object sync_do_unique at 0x7fed5c670d00>'`
  - crinja: `'[]'`
- kind=output `sshd_settings_rhel7 | selectattr('enabled')`
  - python: `'<generator object select_or_reject at 0x7fed5c8a70a0>'`
  - crinja: `'[]'`

## D_python_error_crinja_ok (201)

- kind=condition `(mysql_cli_version is version('8.0.34', '>=') and mysql_daemon == 'mysql')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'TRUE'`
- kind=condition `(prometheus_version is version('2.24.0', '>=')) and (prometheus_web_config.values() | map('length') | select('gt', 0) | list is any)`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `(vault_enterprise | bool) and vault_reporting_non_default`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `(vault_listener_localhost_enable | bool)`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `alertmanager_version is version('0.25.0', '>=') and
      alertmanager_web_listen_address is iterable and
      alertmanager_web_listen_address is not mapping and
      alertmanager_web_listen_address is not string`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'TRUE'`
- kind=condition `blackbox_exporter_version is version('0.23.0', '>=') and
      blackbox_exporter_web_listen_address is iterable and
      blackbox_exporter_web_listen_address is not mapping and
      blackbox_exporter_web_listen_address is not string`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'TRUE'`
- kind=condition `chrony_exporter_version is version('0.5.0', '>=') and
      chrony_exporter_web_listen_address is iterable and
      chrony_exporter_web_listen_address is not mapping and
      chrony_exporter_web_listen_address is not string`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'TRUE'`
- kind=condition `config_key | regex_search('^k3s_')`
  - python: TemplateRuntimeError: "No filter named 'regex_search' found."
  - crinja: `'FALSE'`
- kind=condition `fail2ban_version is version('0.11.1', '>=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `haproxy_version is version('1.4', '<=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `mongodb_exporter_collectors | type_debug == "list"`
  - python: TemplateRuntimeError: "No filter named 'type_debug' found."
  - crinja: `'FALSE'`
- kind=condition `mysql_cli_version is version('5.6', '>=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `mysqld_exporter_version is version('0.15.0', '>=') and
      mysqld_exporter_web_listen_address is iterable and
      mysqld_exporter_web_listen_address is not mapping and
      mysqld_exporter_web_listen_address is not string`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'TRUE'`
- kind=condition `node_exporter_version is version('1.5.0', '>=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `node_exporter_version is version('1.5.0', '>=') and
      node_exporter_web_listen_address is iterable and
      node_exporter_web_listen_address is not mapping and
      node_exporter_web_listen_address is not string`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'TRUE'`
- kind=condition `not (vault_tls_disable | bool) and vault_tls_client_ca_file != ""`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'TRUE'`
- kind=condition `postgres_exporter_version is version('0.15.0', '>=') and
      postgres_exporter_web_listen_address is iterable and
      postgres_exporter_web_listen_address is not mapping and
      postgres_exporter_web_listen_address is not string`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'TRUE'`
- kind=condition `process_exporter_recheck_time_limit != "0" and process_exporter_version is version('0.8.0', '>=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `prometheus_version is version('2.24.0', '>=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `prometheus_version is version('2.43.0', '>=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `prometheus_version is version('2.7.0', '>=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `prometheus_version is version('3.0.0', '>=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `pushgateway_version is version('1.5.0', '>=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `pushgateway_version is version('1.5.0', '>=') and
      pushgateway_web_listen_address is iterable and
      pushgateway_web_listen_address is not mapping and
      pushgateway_web_listen_address is not string`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'TRUE'`
- kind=condition `python_version is version('3', '<')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `rabbitmq_version is version('3.12.10', '>=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `security_lock_session | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `security_lock_session_when_inactive | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `security_ntp_bind_local_interfaces_only | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `security_ntp_sync_rtc | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `security_pwquality_apply_rules | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `security_rhel7_audit_account_access | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `security_rhel7_audit_account_actions | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `security_rhel7_audit_insmod | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `security_rhel7_audit_modprobe | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `security_rhel7_audit_rmmod | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `security_rhel7_audit_sudo_config_changes | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `smokeping_prober_version is version('0.7.0', '>=') and
      smokeping_prober_web_listen_address is iterable and
      smokeping_prober_web_listen_address is not mapping and
      smokeping_prober_web_listen_address is not string`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'TRUE'`
- kind=condition `snmp_exporter_version is version('0.21.0', '>=') and
      snmp_exporter_web_listen_address is iterable and
      snmp_exporter_web_listen_address is not mapping and
      snmp_exporter_web_listen_address is not string`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'TRUE'`
- kind=condition `systemd_exporter_version is version('0.5.0', '>=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `varnish_version is version('4.0', '>=')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `varnish_version is version('4.1', '<')`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'FALSE'`
- kind=condition `vault_configure_enterprise_license | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `vault_dynamodb_ha_enabled | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `vault_enable_log | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `vault_enterprise_hsm | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `vault_entropy_seal | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `vault_gkms | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `vault_ocikms | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `vault_telemetry_enabled | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `vault_tls_gossip | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=condition `vault_transit_tls_skip_verify | bool`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'FALSE'`
- kind=for_block `{%     for k,v in options|dictsort %}
    --collect.{{ name }}.{{ k }}={{ v | quote }} \
{%     endfor -%}`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: `''`
- kind=for_block `{%     for k,v in options|dictsort %}
    --collector.{{ name }}.{{ k }}={{ v | quote }} \
{%     endfor -%}`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: `''`
- kind=for_block `{% for attr in machine %}
      {{ attr }} = {{ machine[attr] | to_json }}
{% endfor %}`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: `''`
- kind=for_block `{% for attr in service %}
      {{ attr }} = {{ service[attr] | to_json }}
{% endfor %}`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: `''`
- kind=for_block `{% for collector in mysqld_exporter_enabled_collectors -%}
{%   if not collector is mapping %}
    --collect.{{ collector }} \
{%   else -%}
{%     set name, options = (collector.items()|list)[0] -%}
    --collect.{{ name }} \
{%     for k,v in options|dictsort %}
    --collect.{{ name }}.{{ k }}={{ v | quote }} \
{%     endfor -%}
{%   endif -%}
{% endfor -%}`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: `''`
- kind=for_block `{% for collector in postgres_exporter_enabled_collectors -%}
{%   if not collector is mapping %}
    --collector.{{ collector }} \
{%   else -%}
{%     set name, options = (collector.items()|list)[0] -%}
    --collector.{{ name }} \
{%     for k,v in options|dictsort %}
    --collector.{{ name }}.{{ k }}={{ v | quote }} \
{%     endfor -%}
{%   endif -%}
{% endfor -%}`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: `''`
- kind=for_block `{% for gitlab_runner in filled_runners %}
[[runners]]
  name = {{ gitlab_runner.name | tojson }}
  limit = {{ gitlab_runner.concurrent_specific | default(0) }}
{% if gitlab_runner.request_concurrency is defined %}
  request_concurrency = {{ gitlab_runner.request_concurrency | tojson }}
{% endif %}
  url = {{ gitlab_runner.url | default(gitlab_runner_coordinator_url) | tojson }}
{% if gitlab_runner.clone_url is defined %}
  clone_url = {{ gitlab_runner.clone_url | tojson }}
{% endif %}
  environment = {{ gitlab_runner.env_vars | default([]) | tojson }}
{% if gitlab_runner.pre_get_sources_script is defined %}
  pre_get_sources_script = {{ gitlab_runner.pre_get_sources_script | tojson }}
{% endif %}
{% if gitlab_runner.post_get_sources_script is defined %}
  post_get_sources_script = {{ gitlab_runner.post_get_sources_script | tojson }}
{% endif %}
{% if gitlab_runner.pre_build_script is defined %}
  pre_build_script  = {{ gitlab_runner.pre_build_script | tojson }}
{% endif %}
{% if gitlab_runner.tls_ca_file is defined %}
  tls-ca-file  = {{ gitlab_runner.tls_ca_file | tojson }}
{% endif %}
{% if gitlab_runner.tls_cert_file is defined %}
    tls-cert-file = {{ gitlab_runner.tls_cert_file | default([]) | tojson }}
{% endif %}
{% if gitlab_runner.tls_key_file is defined %}
    tls-key-file = {{ gitlab_runner.tls_key_file | default([]) | tojson }}
{% endif %}
{% if gitlab_runner.post_build_script is defined %}
  post_build_script   = {{ gitlab_runner.post_build_script | tojson }}
{% endif %}
  executor = {{ gitlab_runner.executor | default("shell") | tojson }}
{% if gitlab_runner.builds_dir is defined %}
  builds_dir = {{ gitlab_runner.builds_dir | default("") | tojson }}
{% endif %}
{% if gitlab_runner.cache_dir is defined %}
  cache_dir = {{ gitlab_runner.cache_dir | default("") | tojson }}
{% endif %}
{% if gitlab_runner.shell is defined %}
  shell   = {{ gitlab_runner.shell | default("") | tojson }}
{% endif %}
  output_limit = {{ gitlab_runner.output_limit | default(4096) }}
  id = {{ gitlab_runner.id }}
  token = {{ gitlab_runner.token | tojson }}
  token_obtained_at = {{ gitlab_runner.token_obtained_at }}
  token_expires_at = {{gitlab_runner.token_expires_at | default("0001-01-01T00:00:00Z") }}
{#### [runners.docker] section ####}
{% if gitlab_runner.executor == "docker" or gitlab_runner.executor == "docker+machine" %}
  [runners.docker]
    image = {{ gitlab_runner.docker_image | default("") | tojson }}
{% if gitlab_runner.docker_helper_image is defined %}
    helper_image = {{ gitlab_runner.docker_helper_image | default("") | tojson }}
{% endif %}
{% if gitlab_runner.docker_privileged is defined %}
    privileged = {{ gitlab_runner.docker_privileged | default(false) | lower }}
{% endif %}
{% if gitlab_runner.docker_wait_for_services_timeout is defined %}
    wait_for_services_timeout = {{ gitlab_runner.docker_wait_for_services_timeout | default(30) }}
{% endif %}
{% if gitlab_runner.docker_tls_verify is defined %}
    tls_verify = {{ gitlab_runner.docker_tls_verify | default(false) | lower }}
{% endif %}
{% if gitlab_runner.docker_shm_size is defined %}
    shm_size = {{ gitlab_runner.docker_shm_size | default(false) | lower }}
{% endif %}
{% if gitlab_runner.docker_disable_cache is defined %}
    disable_cache = {{ gitlab_runner.docker_disable_cache | default(false) | lower }}
{% endif %}
{% if gitlab_runner.docker_dns is defined %}
    dns = {{ gitlab_runner.docker_dns | default(false) | tojson }}
{% endif %}
{% if gitlab_runner.docker_dns_search is defined %}
    dns_search = {{ gitlab_runner.docker_dns_search | default(false) | tojson }}
{% endif %}
{% if gitlab_runner.docker_pull_policy is defined %}
    pull_policy = {{ gitlab_runner.docker_pull_policy | default([]) | tojson }}
{% endif %}
{% if gitlab_runner.docker_allowed_pull_policies is defined %}
    allowed_pull_policies = {{ gitlab_runner.docker_allowed_pull_policies | default([]) | tojson }}
{% endif %}
{% if gitlab_runner.docker_volumes is defined %}
    volumes = {{ gitlab_runner.docker_volumes | default([]) | tojson }}
{% endif %}
{% if gitlab_runner.docker_devices is defined %}
    devices = {{ gitlab_runner.docker_devices | default([]) | tojson }}
{% endif %}
{% if gitlab_runner.docker_network_mode is defined %}
    network_mode = {{ gitlab_runner.docker_network_mode | default("bridge") | tojson }}
{% endif %}
{% if gitlab_runner.docker_hostname is defined %}
    hostname = {{ gitlab_runner.docker_hostname | default("") | tojson }}
{% endif %}
{% if gitlab_runner.docker_disable_entrypoint_overwrite is defined %}
    disable_entrypoint_overwrite = {{ gitlab_runner.docker_disable_entrypoint_overwrite | default(false) | tojson }}
{% endif %}
{% if gitlab_runner.docker_oom_kill_disable is defined %}
    oom_kill_disable = {{ gitlab_runner.docker_oom_kill_disable | default(false) | tojson }}
{% endif %}
{% if gitlab_runner.docker_security_opt is defined %}
    security_opt = {{ gitlab_runner.docker_security_opt | tojson }}
{% endif %}
{% if gitlab_runner.extra_configs is defined %}
{% if 'runners.docker' in gitlab_runner.extra_configs %}
{% for key, value in gitlab_runner.extra_configs['runners.docker'].items() %}
    {{ key }} = {{ value | tojson }}
{% endfor %}
{% endif %}
{#### [runners.docker.sysctls] section ####}
{% if 'runners.docker.sysctls' in gitlab_runner.extra_configs %}
    [runners.docker.sysctls]
{% for key, value in gitlab_runner.extra_configs['runners.docker.sysctls'].items() %}
      "{{ key }}" = {{ value | tojson }}
{% endfor %}
{% endif %}
{#### [runners.docker.container_labels] section ####}
{% if 'runners.docker.container_labels' in gitlab_runner.extra_configs %}
    [runners.docker.container_labels]
{% for key, value in gitlab_runner.extra_configs['runners.docker.container_labels'].items() %}
      "{{ key }}" = {{ value | tojson }}
{% endfor %}
{% endif %}
{% endif %}
{#### [[runners.docker.services]] section ####}
{% if gitlab_runner.docker_services is defined %}
{% for service in gitlab_runner.docker_services %}
    [[runners.docker.services]]
{% for attr in service %}
      {{ attr }} = {{ service[attr] | to_json }}
{% endfor %}
{% endfor %}
{% endif %}
{% endif %}
{#### [runners.docker.services_devices] section ####}
{% if gitlab_runner.docker_services_devices is defined %}
    [runners.docker.services_devices]
{% for key, value in gitlab_runner.docker_services_devices.items() %}
      "{{ key }}" = {{ value | tojson }}
{% endfor %}
{% endif %}
{#### [runners.ssh] section #####}
{% if gitlab_runner.executor == "ssh" %}
  [runners.ssh]
{% if gitlab_runner.ssh_host is defined %}
    host = {{ gitlab_runner.ssh_host | default("") | tojson }}
{% endif %}
{% if gitlab_runner.ssh_user is defined %}
    user = {{ gitlab_runner.ssh_user | default("") | tojson }}
{% endif %}
{% if gitlab_runner.ssh_port is defined %}
    port = {{ gitlab_runner.ssh_port | default("") | tojson }}
{% endif %}
{% if gitlab_runner.ssh_password is defined %}
    password = {{ gitlab_runner.ssh_password | default("") | tojson }}
{% endif %}
{% if gitlab_runner.ssh_identity_file is defined %}
    identity_file = {{ gitlab_runner.ssh_identity_file | default("") | tojson }}
{% endif %}
{% endif %}
{#### [runners.virtualbox] section #####}
{% if gitlab_runner.executor == "virtualbox" %}
  [runners.virtualbox]
{% if gitlab_runner.virtualbox_base_name is defined %}
    base_name = {{ gitlab_runner.virtualbox_base_name | default("") | tojson }}
{% endif %}
{% if gitlab_runner.virtualbox_base_snapshot is defined %}
    base_snapshot = {{ gitlab_runner.virtualbox_base_snapshot | tojson }}
{% endif %}
{% if gitlab_runner.virtualbox_base_folder is defined %}
    base_folder = {{ gitlab_runner.virtualbox_base_folder | tojson }}
{% endif %}
{% if gitlab_runner.virtualbox_disable_snapshots is defined %}
    disable_snapshots = {{ gitlab_runner.virtualbox_disable_snapshots | default(false) | lower }}
{% endif %}
{% endif %}
{#### [runners.custom_build_dir] section #####}
{% if gitlab_runner.custom_build_dir_enabled is defined %}
  [runners.custom_build_dir]
    enabled = {{ gitlab_runner.custom_build_dir_enabled | default(false) | lower }}
{% endif %}
{#### [runners.cache] section ####}
  [runners.cache]
{% if gitlab_runner.cache_type is defined %}
    Type = {{ gitlab_runner.cache_type | default("") | to_json }}
{% endif %}
{% if gitlab_runner.cache_path is defined %}
    Path = {{ gitlab_runner.cache_path | default("") | to_json }}
{% endif %}
{% if gitlab_runner.cache_shared is defined %}
    Shared = {{ gitlab_runner.cache_shared | default("") | lower }}
{% endif %}
{#### [runners.cache.s3] section ####}
{% if gitlab_runner.cache_s3_bucket_name is defined %}
    [runners.cache.s3]
      BucketName = {{ gitlab_runner.cache_s3_bucket_name | default("") | tojson }}
{% if gitlab_runner.cache_s3_server_address is defined %}
      ServerAddress = {{ gitlab_runner.cache_s3_server_address | default("") | tojson }}
{% endif %}
{% if gitlab_runner.cache_s3_access_key is defined %}
      AccessKey = {{ gitlab_runner.cache_s3_access_key | default("") | tojson }}
{% endif %}
{% if gitlab_runner.cache_s3_secret_key is defined %}
      SecretKey = {{ gitlab_runner.cache_s3_secret_key | default("") | tojson }}
{% endif %}
{% if gitlab_runner.cache_s3_bucket_location is defined %}
      BucketLocation = {{ gitlab_runner.cache_s3_bucket_location | default("") | tojson }}
{% endif %}
{% if gitlab_runner.cache_s3_insecure %}
      Insecure = {{ gitlab_runner.cache_s3_insecure | default("") | lower }}
{% endif %}
{% endif %}
{#### [runners.cache.gcs] section ####}
{% if gitlab_runner.cache_gcs_bucket_name is defined %}
    [runners.cache.gcs]
      BucketName = {{ gitlab_runner.cache_gcs_bucket_name | default("") | tojson }}
{% if gitlab_runner.cache_gcs_credentials_file is defined %}
      CredentialsFile = {{ gitlab_runner.cache_gcs_credentials_file | default("") | tojson }}
{% endif %}
{% if gitlab_runner.cache_gcs_access_id is defined %}
      AccessID = {{ gitlab_runner.cache_gcs_access_id | default("") | tojson }}
{% endif %}
{% if gitlab_runner.cache_gcs_private_key is defined %}
      PrivateKey = {{ gitlab_runner.cache_gcs_private_key | default("") | tojson }}
{% endif %}
{% endif %}
{#### [runners.cache.azure] section ####}
{% if gitlab_runner.cache_azure_account_name is defined %}
    [runners.cache.azure]
      AccountName = {{ gitlab_runner.cache_azure_account_name | default("") | tojson }}
{% if gitlab_runner.cache_azure_account_key is defined %}
      AccountKey = {{ gitlab_runner.cache_azure_account_key | default("") | tojson }}
{% endif %}
{% if gitlab_runner.cache_azure_container_name is defined %}
      ContainerName = {{ gitlab_runner.cache_azure_container_name | default("") | to_json }}
{% endif %}
{% if gitlab_runner.cache_azure_storage_domain is defined %}
      StorageDomain = {{ gitlab_runner.cache_azure_storage_domain | default("") | to_json }}
{% endif %}
{% endif %}
{% if gitlab_runner.feature_flags is defined %}
  [runners.feature_flags]
{% for flag in gitlab_runner.feature_flags %}
    {{ flag }} = true
{% endfor %}
{% endif %}
{#### [runners.machine] section ####}
{% if gitlab_runner.machine_MachineOptions is defined %}
  [runners.machine]
    MachineOptions = {{ gitlab_runner.machine_MachineOptions | default("") | tojson }}
{% if gitlab_runner.machine_MaxGrowthRate is defined %}
    MaxGrowthRate = {{ gitlab_runner.machine_MaxGrowthRate | default("") | tojson }}
{% endif %}
{% if gitlab_runner.machine_IdleCount is defined %}
    IdleCount = {{ gitlab_runner.machine_IdleCount | default("") | tojson }}
{% endif %}
{% if gitlab_runner.machine_IdleScaleFactor is defined %}
    IdleScaleFactor = {{ gitlab_runner.machine_IdleScaleFactor | default("") | tojson }}
{% endif %}
{% if gitlab_runner.machine_IdleCountMin is defined %}
    IdleCountMin = {{ gitlab_runner.machine_IdleCountMin | default("") | tojson }}
{% endif %}
{% if gitlab_runner.machine_IdleTime is defined %}
    IdleTime = {{ gitlab_runner.machine_IdleTime | default("") | tojson }}
{% endif %}
{% if gitlab_runner.machine_MaxBuilds is defined %}
    MaxBuilds = {{ gitlab_runner.machine_MaxBuilds | default("") | tojson }}
{% endif %}
{% if gitlab_runner.machine_MachineName is defined %}
      MachineName = {{ gitlab_runner.machine_MachineName | default("") | tojson }}
{% endif %}
{% if gitlab_runner.machine_MachineDriver is defined %}
      MachineDriver = {{ gitlab_runner.machine_MachineDriver | default("") | tojson }}
{% endif %}
{% endif %}
{#### [runners.autoscaler] section ####}
{% if gitlab_runner.machine_autoscaling is defined %}
  [runners.autoscaler]
    plugin = "{{ gitlab_runner.autoscaler.plugin }}" # for >= 16.11, ensure you run `gitlab-runner fleeting install` to automatically install the plugin
    capacity_per_instance = {{ gitlab_runner.autoscaler.capacity_per_instance }}
    max_use_count = {{ gitlab_runner.autoscaler.max_use_count }}
    max_instances = {{ gitlab_runner.autoscaler.max_instances }}
    [runners.autoscaler.plugin_config]
{% if gitlab_runner.autoscaler.plugin_config.name is defined %}
      name = "{{ gitlab_runner.autoscaler.plugin_config.name }}"
{% endif %}
{% if gitlab_runner.autoscaler.plugin_config.profile is defined %}
      profile = "{{ gitlab_runner.autoscaler.plugin_config.profile }}"
{% endif %}
{% if gitlab_runner.autoscaler.plugin_config.config_file is defined %}
      config_file = "{{ gitlab_runner.autoscaler.plugin_config.config_file }}"
{% endif %}
{% if gitlab_runner.autoscaler.plugin_config.credentials_file is defined %}
      credentials_file = "{{ gitlab_runner.autoscaler.plugin_config.credentials_file }}"
{% endif %}
{% if gitlab_runner.autoscaler.plugin_config.subscription_id is defined %}
      subscription_id = "{{ gitlab_runner.autoscaler.plugin_config.subscription_id }}"
{% endif %}
{% if gitlab_runner.autoscaler.plugin_config.resource_group_name is defined %}
      resource_group_name = "{{ gitlab_runner.autoscaler.plugin_config.resource_group_name }}"
{% endif %}
{% if gitlab_runner.autoscaler.plugin_config.project is defined %}
      project = "{{ gitlab_runner.autoscaler.plugin_config.project }}"
{% endif %}
{% if gitlab_runner.autoscaler.plugin_config.zone is defined %}
      zone = "{{ gitlab_runner.autoscaler.plugin_config.zone }}"
{% endif %}
{% if gitlab_runner.autoscaler.plugin_config.endpoint is defined %}
      endpoint = "{{ gitlab_runner.autoscaler.plugin_config.endpoint }}"
{% endif %}
    [runners.autoscaler.connector_config]
{% for key, value in gitlab_runner.autoscaler.connector_config.items() %}
      {{ key }} = {{ '"' ~ value ~ '"' if value is string else value | lower if value is boolean else value }}
{% endfor %}

{% for policy in gitlab_runner.autoscaler.policies %}
    [[runners.autoscaler.policy]]
    {% for key, value in policy.items() %}
      {{ key }} = {{ '"' ~ value ~ '"' if value is string else value | lower if value is boolean else value }}
    {% endfor %}
{% endfor %}
{% endif %}
{#### [[runners.machine.autoscaling]] section ####}
{% if gitlab_runner.machine_autoscaling is defined %}
{% for machine in gitlab_runner.machine_autoscaling %}
    [[runners.machine.autoscaling]]
{% for attr in machine %}
      {{ attr }} = {{ machine[attr] | to_json }}
{% endfor %}
{% endfor %}
{% endif %}

{% endfor %}`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: `''`
- kind=for_block `{% for l in vault_tcp_listeners %}
listener "tcp" {
  address = "{{ l.vault_address }}:{{ l.vault_port }}"
  cluster_address = "{{ l.vault_cluster_address }}"
  {% if (l.vault_proxy_protocol_behavior is defined and l.vault_proxy_protocol_behavior) -%}
  proxy_protocol_behavior = "{{ l.vault_proxy_protocol_behavior }}"
  {% if (l.vault_proxy_protocol_authorized_addrs is defined) -%}
  proxy_protocol_authorized_addrs = "{{ l.vault_proxy_protocol_authorized_addrs }}"
  {% endif -%}
  {% endif -%}
  {% if not (l.vault_tls_disable | bool) -%}
  {% if (l.vault_tls_client_ca_file is defined) and l.vault_tls_client_ca_file != "" -%}
  tls_client_ca_file="{{ l.vault_tls_certs_path }}/{{ l.vault_tls_client_ca_file }}"
  {% endif -%}
  tls_cert_file = "{{ l.vault_tls_certs_path }}/{{ l.vault_tls_cert_file }}"
  tls_key_file = "{{ l.vault_tls_private_path }}/{{ l.vault_tls_key_file }}"
  tls_min_version  = "{{ l.vault_tls_min_version }}"
  {% if vault_tls_cipher_suites is defined and vault_tls_cipher_suites -%}
  tls_cipher_suites = "{{ l.vault_tls_cipher_suites}}"
  {% endif -%}
  {% if (l.vault_tls_require_and_verify_client_cert | bool) -%}
  tls_require_and_verify_client_cert = {{ l.vault_tls_require_and_verify_client_cert | bool | lower}}
  {% endif -%}
  {% if (l.vault_tls_disable_client_certs | bool) -%}
  tls_disable_client_certs = {{ l.vault_tls_disable_client_certs | bool | lower}}
  {% endif -%}
  {% endif -%}
  tls_disable = {{ l.vault_tls_disable | bool | lower }}
  {% if (l.vault_x_forwarded_for_authorized_addrs is defined and l.vault_x_forwarded_for_authorized_addrs) -%}
  x_forwarded_for_authorized_addrs = "{{ l.vault_x_forwarded_for_authorized_addrs }}"
  {% if (l.vault_x_forwarded_for_hop_skips is defined) -%}
  x_forwarded_for_hop_skips = "{{ l.vault_x_forwarded_for_hop_skips }}"
  {% endif -%}
  {% if (l.vault_x_forwarded_for_reject_not_authorized is defined) -%}
  x_forwarded_for_reject_not_authorized = {{ l.vault_x_forwarded_for_reject_not_authorized | bool | lower }}
  {% endif -%}
  {% if (l.vault_x_forwarded_for_reject_not_present is defined) -%}
  x_forwarded_for_reject_not_present = {{ l.vault_x_forwarded_for_reject_not_present | bool | lower }}
  {% endif -%}
  {% endif -%}
  {% if (l.vault_unauthenticated_metrics_access | default(vault_unauthenticated_metrics_access) | bool) -%}
  telemetry {
    unauthenticated_metrics_access = "true"
  }
  {% endif %}
}
{% endfor %}`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `''`
- kind=for_block `{% for service in fail2ban_services %}
[{{ service.name }}]
enabled = {{ service.enabled | default(true) | bool | to_json }}
{% for option, value in service.items() | sort %}
{% if option not in ['name', 'enabled'] %}
{{ option }} = {{ value }}
{% endif %}
{% endfor %}

{% endfor %}`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: `''`
- kind=output `'-stable' if (jenkins_prefer_lts | bool) else ''`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `''`
- kind=output `'0.0.0.0:9100' is match('.+:\\d+$')`
  - python: TemplateAssertionError: "No test named 'match'."
  - crinja: `'True'`
- kind=output `'AlicePass123!' | password_hash('sha512')`
  - python: TemplateAssertionError: "No filter named 'password_hash'."
  - crinja: `'$6$6b3907e4bbdccc62$NSCUL.ih3tXNf.vkmnagIGXVSI1/RobMqnOYmGR1wFaXHPNdrg2VnKpz9l.3g1XgNmNbpGTQT96jD3CGb9dWa/'`
- kind=output `'a' if python_version is version('3', '<') else 'b'`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'b'`
- kind=output `'libselinux-python' if ansible_python_version is version('3', '<') else 'python3-libselinux'`
  - python: TemplateRuntimeError: "No test named 'version' found."
  - crinja: `'python3-libselinux'`
- kind=output `'present' if docker_add_repo | bool else 'absent'`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'absent'`
- kind=output `'vault' ~ ('-enterprise' if not (vault_enterprise | bool) else '')`
  - python: TemplateRuntimeError: "No filter named 'bool' found."
  - crinja: `'vault-enterprise'`
- kind=output `( prometheus_web_external_url + '/metrics' ) | regex_replace('^(.*://)?(.*?)/')`
  - python: TemplateAssertionError: "No filter named 'regex_replace'."
  - crinja: `'metrics'`
- kind=output `([x] | reject('match', '.+:\\\\d+$') | list) | length`
  - python: TemplateRuntimeError: "No test named 'match'."
  - crinja: `'1'`
- kind=output `(ansible_machine == 'arm64') | ternary('arm64', 'amd64')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'amd64'`
- kind=output `(apache_listen_ip == '*') | ternary('', apache_listen_ip + ':')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `':'`
- kind=output `(fail2ban_backend == 'systemd') | ternary('python' + (ansible_python_version is version('3', '>=') | ternary('3', '')) + '-systemd', '')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `''`
- kind=output `(grafana_version != 'latest') | ternary('-' ~ grafana_version, '')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'-'`
- kind=output `(grafana_version != 'latest') | ternary('=' ~ grafana_version, '')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'='`
- kind=output `(grafana_version == 'latest') | ternary('latest', 'present')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'present'`
- kind=output `(k3s_control_node is defined and k3s_control_node)
  | ternary((k3s_server | default({})) | combine(k3s_agent | default({})),
      (k3s_agent | default({})),
      (k3s_server | default({})) | combine(k3s_agent | default({})))`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'{}'`
- kind=output `(mysql_daemon == 'mariadb') | ternary('VIA unix_socket', 'WITH auth_socket')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'WITH auth_socket'`
- kind=output `(mysql_daemon == 'mariadb') | ternary('VIA', 'WITH')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'WITH'`
- kind=output `(node_exporter_gid is defined) | ternary('node_exporter', omit)`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `''`
- kind=output `(postgresql_auth_method == 'scram-sha-256') | ternary('-c password_encryption=scram-sha-256', '')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `''`
- kind=output `(prometheus_web_external_url + '/metrics') | regex_replace('^(.*://)?(.*?)/')`
  - python: TemplateAssertionError: "No filter named 'regex_replace'."
  - crinja: `'metrics'`
- kind=output `(security_contrib_enabled | bool) and (security_contrib_disable_ipv6 | bool)`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `(security_sshd_dynamic_banner_disable | bool) | ternary("# \2", "\2")`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'\\2'`
- kind=output `(security_sshd_dynamic_banner_disable | bool) | ternary('yes', 'no')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'no'`
- kind=output `(security_sshd_permit_root_login | bool) | ternary('yes', 'no')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'no'`
- kind=output `(vault_address == '0.0.0.0') | ternary('127.0.0.1', vault_address)`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `''`
- kind=output `(vault_plugin_acme_install == 'local') | ternary('localhost', inventory_hostname)`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `''`
- kind=output `(vault_plugin_acme_install == 'local') | ternary(omit, vault_group)`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `''`
- kind=output `(vault_plugin_acme_install == 'local') | ternary(omit, vault_user)`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `''`
- kind=output `(vault_plugin_acme_install == 'local') | ternary(vault_plugins_src_dir_local, vault_plugins_src_dir_remote)`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `''`
- kind=output `['0.0.0.0:9100'] | flatten | reject('match', '.+:\\d+$') | list | length`
  - python: TemplateAssertionError: "No filter named 'flatten'."
  - crinja: `'0'`
- kind=output `['0.0.0.0:9100'] | reject('match', '.+:\\\\d+$') | list`
  - python: TemplateRuntimeError: "No test named 'match'."
  - crinja: `"['0.0.0.0:9100']"`
- kind=output `['0.0.0.0:9100'] | reject('match', '.+:\\d+$') | list`
  - python: TemplateRuntimeError: "No test named 'match'."
  - crinja: `'[]'`
- kind=output `['0.0.0.0:9100'] | select('match', '.+:\\d+$') | list`
  - python: TemplateRuntimeError: "No test named 'match'."
  - crinja: `"['0.0.0.0:9100']"`
- kind=output `[':9100'] | flatten | reject('match', '.+:\\d+$') | list | length`
  - python: TemplateAssertionError: "No filter named 'flatten'."
  - crinja: `'1'`
- kind=output `[_common_web_listen_address] | flatten | reject('match', '.+:\\d+$') | list | length`
  - python: TemplateAssertionError: "No filter named 'flatten'."
  - crinja: `'1'`
- kind=output `[x] | flatten | reject('match', '.+:\\\\d+$') | list | length`
  - python: TemplateAssertionError: "No filter named 'flatten'."
  - crinja: `'1'`
- kind=output `[x] | map('type_debug') | list`
  - python: TemplateRuntimeError: "No filter named 'type_debug'."
  - crinja: `"['str']"`
- kind=output `[x] | reject('match', '.+:\\\\d+$') | list`
  - python: TemplateRuntimeError: "No test named 'match'."
  - crinja: `'[]'`
- kind=output `[x] | reject('match', '.+:\\\\d+$') | list | length`
  - python: TemplateRuntimeError: "No test named 'match'."
  - crinja: `'1'`
- kind=output `[x] | reject('match', '.+:\\d+$') | list`
  - python: TemplateRuntimeError: "No test named 'match'."
  - crinja: `'[]'`
- kind=output `_common_http_server_config | to_nice_yaml | indent(2, true)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'  --- ""'`
- kind=output `_common_tls_server_config | to_nice_yaml | indent(2, true)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'  --- ""'`
- kind=output `_dashboards_present_list | difference( _dashboards_copied_list )`
  - python: TemplateAssertionError: "No filter named 'difference'."
  - crinja: `'[]'`
- kind=output `alertmanager_http_config | to_nice_yaml(indent=2) | indent(4, False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `alertmanager_inhibit_rules | to_nice_yaml(indent=2)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `alertmanager_receivers | to_nice_yaml(indent=2)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `alertmanager_route | to_nice_yaml(indent=2) | indent(2, False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `alertmanager_time_intervals | to_nice_yaml(indent=2)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `ansible_fips  | ternary('scram-sha-256', 'md5')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'md5'`
- kind=output `ansible_managed | comment`
  - python: TemplateAssertionError: "No filter named 'comment'."
  - crinja: `'#\n#\n#'`
- kind=output `ansible_managed | comment('cblock')`
  - python: TemplateAssertionError: "No filter named 'comment'."
  - crinja: `'#\n#\n#'`
- kind=output `ansible_managed | comment(decoration='; ')`
  - python: TemplateAssertionError: "No filter named 'comment'."
  - crinja: `';\n;\n;'`
- kind=output `ansible_parent_role_names | first | regex_replace(ansible_collection_name ~ '.', '')`
  - python: TemplateAssertionError: "No filter named 'regex_replace'."
  - crinja: `''`
- kind=output `ansible_play_hosts | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: `'""'`
- kind=output `blackbox_exporter_configuration_modules | to_nice_yaml(indent=2) | indent(2,False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `booted_with_efi | ternary(grub_conf_file_efi, grub_conf_file)`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `''`
- kind=output `fail2ban_bantime_increment | bool | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: `'false'`
- kind=output `fail2ban_bantime_overalljails | bool | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: `'false'`
- kind=output `gitlab_runner_config_file | dirname`
  - python: TemplateAssertionError: "No filter named 'dirname'."
  - crinja: `'.'`
- kind=output `gitlab_runner_listen_address | tojson`
  - python: TypeError: 'Object of type Undefined is not JSON serializable'
  - crinja: `'null'`
- kind=output `gitlab_runner_show_config_diff | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `grafana_alert_notifications | to_nice_yaml`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `grafana_datasources | to_nice_yaml`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `grafana_yum_repo_template | basename | regex_replace('\\.j2$', '')`
  - python: TemplateAssertionError: "No filter named 'regex_replace'."
  - crinja: `''`
- kind=output `home_file | basename`
  - python: TemplateAssertionError: "No filter named 'basename'."
  - crinja: `''`
- kind=output `ipmi_exporter_modules | to_nice_yaml | indent(2, true)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'  --- ""'`
- kind=output `item | basename`
  - python: TemplateAssertionError: "No filter named 'basename'."
  - crinja: `''`
- kind=output `item | basename | replace('.j2', '')`
  - python: TemplateAssertionError: "No filter named 'basename'."
  - crinja: `''`
- kind=output `item | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: `'""'`
- kind=output `k3s_config_file | dirname`
  - python: TemplateAssertionError: "No filter named 'dirname'."
  - crinja: `'.'`
- kind=output `k3s_registries | to_nice_yaml(indent=2)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `k3s_runtime_config | to_nice_yaml(indent=2)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `k3s_token_location | dirname`
  - python: TemplateAssertionError: "No filter named 'dirname'."
  - crinja: `'.'`
- kind=output `line | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: `'""'`
- kind=output `mysql_log_error | dirname`
  - python: TemplateAssertionError: "No filter named 'dirname'."
  - crinja: `'.'`
- kind=output `nodejs_version | regex_replace('x', '')`
  - python: TemplateAssertionError: "No filter named 'regex_replace'."
  - crinja: `''`
- kind=output `noop_result is skipped`
  - python: TemplateAssertionError: "No test named 'skipped'."
  - crinja: `'False'`
- kind=output `ntp_config_file | basename`
  - python: TemplateAssertionError: "No filter named 'basename'."
  - crinja: `''`
- kind=output `php_conf_paths | flatten`
  - python: TemplateAssertionError: "No filter named 'flatten'."
  - crinja: `'[]'`
- kind=output `php_extension_conf_paths | flatten`
  - python: TemplateAssertionError: "No filter named 'flatten'."
  - crinja: `'[]'`
- kind=output `php_fpm_pool_conf_path | dirname`
  - python: TemplateAssertionError: "No filter named 'dirname'."
  - crinja: `'.'`
- kind=output `prometheus_alert_relabel_configs | to_nice_yaml(indent=2,sort_keys=False) | indent(2,False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `prometheus_alert_rules | to_nice_yaml(indent=2,sort_keys=False) | indent(2,False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `prometheus_alertmanager_config | to_nice_yaml(indent=2,sort_keys=False) | indent(2,False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `prometheus_external_labels | to_nice_yaml(indent=2,sort_keys=False) | indent(4, False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `prometheus_global | to_nice_yaml(indent=2,sort_keys=False) | indent(2, False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `prometheus_remote_read | to_nice_yaml(indent=2,sort_keys=False) | indent(2, False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `prometheus_remote_write | to_nice_yaml(indent=2,sort_keys=False) | indent(2, False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `prometheus_scrape_configs | selectattr('file_sd_configs', 'defined') | map(attribute='file_sd_configs') |
                    flatten | map(attribute='files') | flatten`
  - python: TemplateAssertionError: "No filter named 'flatten'."
  - crinja: `'[]'`
- kind=output `prometheus_scrape_configs | to_nice_yaml(indent=2,sort_keys=False) | indent(2,False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `prometheus_web_config | to_nice_yaml(indent=2,sort_keys=False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `redis_conf_path | dirname`
  - python: TemplateAssertionError: "No filter named 'dirname'."
  - crinja: `'.'`
- kind=output `redis_exporter_passwords | to_json(indent=2, sort_keys=True)`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: `'""'`
- kind=output `registered_gitlab_runner_names | difference(local_gitlab_executor_names)`
  - python: TemplateAssertionError: "No filter named 'difference'."
  - crinja: `'[]'`
- kind=output `security_disallow_echoes_broadcast_address | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_disallow_icmp_redirects | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_disallow_ip_forwarding | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_disallow_source_routed_packet_forward_ipv4 | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_disallow_source_routed_packet_forward_ipv6 | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_enable_aslr | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_enable_gpgcheck_packages | bool | ternary('1', 0)`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'0'`
- kind=output `security_enable_gpgcheck_packages_local | bool | ternary('1', 0)`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'0'`
- kind=output `security_enable_gpgcheck_repo | bool | ternary('1', 0)`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'0'`
- kind=output `security_enable_graphical_login_message | bool | ternary('true', 'false')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'false'`
- kind=output `security_pam_faillock_deny_root | bool | ternary('even_deny_root','')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `''`
- kind=output `security_shadow_utils_create_home | bool | ternary('yes', 'no')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'no'`
- kind=output `security_sshd_disable_gssapi_auth | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_sshd_disable_kerberos_auth | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_sshd_disallow_empty_password | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_sshd_disallow_environment_override | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_sshd_disallow_host_based_auth | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_sshd_disallow_known_hosts_auth | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_sshd_disallow_rhosts_auth | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_sshd_enable_privilege_separation | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_sshd_enable_strict_modes | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_sshd_enable_x11_forwarding | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `security_sshd_print_last_log | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `service_default_enabled | default(true) | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'True'`
- kind=output `smokeping_prober_targets | to_nice_yaml(indent=2,sort_keys=False) | indent(2, False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: `'--- ""'`
- kind=output `validate_certs_during_api_reachable_check | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`
- kind=output `value | tojson`
  - python: TypeError: 'Object of type Undefined is not JSON serializable'
  - crinja: `'null'`
- kind=output `vault_backup_config | default('false') | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'false'`
- kind=output `vault_disable_mlock | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'false'`
- kind=output `vault_gcs_credentials_src_file | basename`
  - python: TemplateAssertionError: "No filter named 'basename'."
  - crinja: `''`
- kind=output `vault_gcs_ha_enabled | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'false'`
- kind=output `vault_harden_file_perms | ternary('0400', '0600')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'0600'`
- kind=output `vault_harden_file_perms | ternary('0400', '0644')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'0644'`
- kind=output `vault_harden_file_perms | ternary('0444', '0644')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'0644'`
- kind=output `vault_harden_file_perms | ternary('0500', '0700')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'0700'`
- kind=output `vault_harden_file_perms | ternary('0550', '0750')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'0750'`
- kind=output `vault_harden_file_perms | ternary('0555', '0755')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'0755'`
- kind=output `vault_mysql_ha_enabled | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'false'`
- kind=output `vault_reporting_disable_product_usage_reporting | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'false'`
- kind=output `vault_reporting_license_development_cluster | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'false'`
- kind=output `vault_reporting_license_enabled | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'false'`
- kind=output `vault_telemetry_disable_hostname | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'false'`
- kind=output `vault_tls_disable | ternary('http', 'https')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: `'https'`
- kind=output `vault_ui | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'false'`
- kind=output `wireguard_interface_restart | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: `'False'`

## B2_crinja_error_python_ok_undefined_present (0)


## C2_value_mismatch_undefined_present (0)


## E_both_error_different_type (1369)

- kind=condition `"https" in item.backend_url`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:18 .. 1:34\n\n 1 | {% if "https" in item.backend_url %}TRUE{% else %}FALSE{% endif %}\n X |                  ^~~~~~~~~~~~~~~~\n'
- kind=condition `'runners.docker' in gitlab_runner.extra_configs`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:27 .. 1:54\n\n 1 | {% if 'runners.docker' in gitlab_runner.extra_configs %}TRUE{% else %}FALSE{% endif %}\n X |                           ^~~~~~~~~~~~~~~~"
- kind=condition `'runners.docker.container_labels' in gitlab_runner.extra_configs`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:44 .. 1:71\n\n 1 | {% if 'runners.docker.container_labels' in gitlab_runner.extra_configs %}TRUE{% else %}FALSE{% endif %}\n X |                          "
- kind=condition `'runners.docker.sysctls' in gitlab_runner.extra_configs`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:35 .. 1:62\n\n 1 | {% if 'runners.docker.sysctls' in gitlab_runner.extra_configs %}TRUE{% else %}FALSE{% endif %}\n X |                                   "
- kind=condition `(
         hostvars[host].wireguard_dc is defined and
         wireguard_dc is defined and
         wireguard_dc['name'] != hostvars[host].wireguard_dc['name']
       )`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:2:10 .. 2:23\n\n 1 | {% if (\n 2 |          hostvars[host].wireguard_dc is defined and\n X |          ^~~~~~~~~~~~~\n 3 |          wireguard_dc is defined and\n 4 |'
- kind=condition `( item.backend_url is defined ) or ( item.remote is defined )`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:9 .. 1:26\n\n 1 | {% if ( item.backend_url is defined ) or ( item.remote is defined ) %}TRUE{% else %}FALSE{% endif %}\n X |         ^~~~~~~~~~~~~~~~~\n'
- kind=condition `(ansible_facts.packages.systemd | first).version is version('231', '>=')`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:8 .. 1:30\n\n 1 | {% if (ansible_facts.packages.systemd | first).version is version('231', '>=') %}TRUE{% else %}FALSE{% endif %}\n X |        ^~~~~~~~~~~"
- kind=condition `(ansible_facts.packages.systemd | first).version is version('232', '>=')`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:8 .. 1:30\n\n 1 | {% if (ansible_facts.packages.systemd | first).version is version('232', '>=') %}TRUE{% else %}FALSE{% endif %}\n X |        ^~~~~~~~~~~"
- kind=condition `(ansible_facts.packages.systemd | first).version is version('239', '>=')`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:8 .. 1:30\n\n 1 | {% if (ansible_facts.packages.systemd | first).version is version('239', '>=') %}TRUE{% else %}FALSE{% endif %}\n X |        ^~~~~~~~~~~"
- kind=condition `(ansible_facts['pkg_mgr'] == 'apt')`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:8 .. 1:31\n\n 1 | {% if (ansible_facts['pkg_mgr'] == 'apt') %}TRUE{% else %}FALSE{% endif %}\n X |        ^~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=condition `(hostvars[host].wireguard_dc is defined and wireguard_dc is defined and wireguard_dc['name'] != hostvars[host].wireguard_dc['name'])`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: "hostvars is undefined.\ntemplate: <string>:1:8 .. 1:21\n\n 1 | {% if (hostvars[host].wireguard_dc is defined and wireguard_dc is defined and wireguard_dc['name'] != hostvars[host].wireguard_dc['name']) %"
- kind=condition `(l.vault_proxy_protocol_authorized_addrs is defined)`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:8 .. 1:48\n\n 1 | {% if (l.vault_proxy_protocol_authorized_addrs is defined) %}TRUE{% else %}FALSE{% endif %}\n X |        ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `(l.vault_proxy_protocol_behavior is defined and l.vault_proxy_protocol_behavior)`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:8 .. 1:40\n\n 1 | {% if (l.vault_proxy_protocol_behavior is defined and l.vault_proxy_protocol_behavior) %}TRUE{% else %}FALSE{% endif %}\n X |        ^~~~~~~~~~~~~~~'
- kind=condition `(l.vault_tls_client_ca_file is defined) and l.vault_tls_client_ca_file != ""`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:8 .. 1:35\n\n 1 | {% if (l.vault_tls_client_ca_file is defined) and l.vault_tls_client_ca_file != "" %}TRUE{% else %}FALSE{% endif %}\n X |        ^~~~~~~~~~~~~~~~~~~'
- kind=condition `(l.vault_tls_disable_client_certs | bool)`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:8 .. 1:41\n\n 1 | {% if (l.vault_tls_disable_client_certs | bool) %}TRUE{% else %}FALSE{% endif %}\n X |        ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `(l.vault_tls_require_and_verify_client_cert | bool)`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:8 .. 1:51\n\n 1 | {% if (l.vault_tls_require_and_verify_client_cert | bool) %}TRUE{% else %}FALSE{% endif %}\n X |        ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `(l.vault_unauthenticated_metrics_access | default(vault_unauthenticated_metrics_access) | bool)`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:8 .. 1:47\n\n 1 | {% if (l.vault_unauthenticated_metrics_access | default(vault_unauthenticated_metrics_access) | bool) %}TRUE{% else %}FALSE{% endif %}\n X |        '
- kind=condition `(l.vault_x_forwarded_for_authorized_addrs is defined and l.vault_x_forwarded_for_authorized_addrs)`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:8 .. 1:49\n\n 1 | {% if (l.vault_x_forwarded_for_authorized_addrs is defined and l.vault_x_forwarded_for_authorized_addrs) %}TRUE{% else %}FALSE{% endif %}\n X |     '
- kind=condition `(l.vault_x_forwarded_for_hop_skips is defined)`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:8 .. 1:42\n\n 1 | {% if (l.vault_x_forwarded_for_hop_skips is defined) %}TRUE{% else %}FALSE{% endif %}\n X |        ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `(l.vault_x_forwarded_for_reject_not_authorized is defined)`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:8 .. 1:54\n\n 1 | {% if (l.vault_x_forwarded_for_reject_not_authorized is defined) %}TRUE{% else %}FALSE{% endif %}\n X |        ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `(l.vault_x_forwarded_for_reject_not_present is defined)`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:8 .. 1:51\n\n 1 | {% if (l.vault_x_forwarded_for_reject_not_present is defined) %}TRUE{% else %}FALSE{% endif %}\n X |        ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `(wg_addr | ansible.utils.ipv4)`
  - python: TemplateRuntimeError: "No filter named 'ansible.utils.ipv4' found."
  - crinja: Crinja::TemplateSyntaxError: 'Unexpected POINT\ntemplate: <string>:1:25 .. 1:26\n\n 1 | {% if (wg_addr | ansible.utils.ipv4) %}TRUE{% else %}FALSE{% endif %}\n X |                         ^\n'
- kind=condition `(wg_addr | ansible.utils.ipv6)`
  - python: TemplateRuntimeError: "No filter named 'ansible.utils.ipv6' found."
  - crinja: Crinja::TemplateSyntaxError: 'Unexpected POINT\ntemplate: <string>:1:25 .. 1:26\n\n 1 | {% if (wg_addr | ansible.utils.ipv6) %}TRUE{% else %}FALSE{% endif %}\n X |                         ^\n'
- kind=condition `alertmanager_version is version_compare('0.13.0', '>=')`
  - python: TemplateRuntimeError: "No test named 'version_compare' found."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no test with name "version_compare" registered\ntemplate: <string>:1:7 .. 1:62\n\n 1 | {% if alertmanager_version is version_compare(\'0.13.0\', \'>=\') %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~'
- kind=condition `alertmanager_version is version_compare('0.15.0', '<')`
  - python: TemplateRuntimeError: "No test named 'version_compare' found."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no test with name "version_compare" registered\ntemplate: <string>:1:7 .. 1:61\n\n 1 | {% if alertmanager_version is version_compare(\'0.15.0\', \'<\') %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~'
- kind=condition `alertmanager_web_config.values() | map('length') | select('gt', 0) | list is any`
  - python: UndefinedError: "'alertmanager_web_config' is undefined"
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no test with name "any" registered\ntemplate: <string>:1:7 .. 1:87\n\n 1 | {% if alertmanager_web_config.values() | map(\'length\') | select(\'gt\', 0) | list is any %}TRUE{% else %}FALSE{% endif %}\n X |    '
- kind=condition `ansible_facts.distribution_version is match('15\\.4')`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:7 .. 1:42\n\n 1 | {% if ansible_facts.distribution_version is match('15\\\\.4') %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=condition `ansible_facts.distribution_version is match('15\\.5')`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:7 .. 1:42\n\n 1 | {% if ansible_facts.distribution_version is match('15\\\\.5') %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=condition `ansible_facts.distribution_version is match('15\\.6')`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:7 .. 1:42\n\n 1 | {% if ansible_facts.distribution_version is match('15\\\\.6') %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=condition `ansible_facts.os_family == 'Debian'`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if ansible_facts.os_family == 'Debian' %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=condition `ansible_facts.os_family == 'Debian' and ansible_facts.distribution_major_version | int >= 12`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if ansible_facts.os_family == 'Debian' and ansible_facts.distribution_major_version | int >= 12 %}TRUE{% else %}FALSE{% endif %}\n X "
- kind=condition `ansible_facts.service_mgr == 'openrc'`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:7 .. 1:33\n\n 1 | {% if ansible_facts.service_mgr == 'openrc' %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=condition `ansible_facts.service_mgr == 'systemd'`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:7 .. 1:33\n\n 1 | {% if ansible_facts.service_mgr == 'systemd' %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=condition `ansible_facts.service_mgr == 'upstart'`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:7 .. 1:33\n\n 1 | {% if ansible_facts.service_mgr == 'upstart' %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=condition `ansible_facts.system == "Linux" and (
        (mysql_cli_version is version('8.4', '>=') and mysql_daemon == 'mysql') or
        (mysql_cli_version is version('10.4', '>=') and mysql_daemon == 'mariadb')
      )`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_facts is undefined.\ntemplate: <string>:1:7 .. 1:28\n\n 1 | {% if ansible_facts.system == "Linux" and (\n X |       ^~~~~~~~~~~~~~~~~~~~~\n 2 |         (mysql_cli_version is version(\'8.4\', \'>=\') an'
- kind=condition `ansible_facts['os_family'] == 'Darwin'`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:7 .. 1:32\n\n 1 | {% if ansible_facts['os_family'] == 'Darwin' %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=condition `apache_ignore_missing_ssl_certificate or apache_ssl_certificates.results[loop.index0].stat.exists`
  - python: UndefinedError: "'apache_ssl_certificates' is undefined"
  - crinja: Crinja::UndefinedError: 'apache_ssl_certificates is undefined.\ntemplate: <string>:1:48 .. 1:79\n\n 1 | {% if apache_ignore_missing_ssl_certificate or apache_ssl_certificates.results[loop.index0].stat.exists %}TRUE{% else %}FALS'
- kind=condition `audited_command['arch_specific']`
  - python: UndefinedError: "'audited_command' is undefined"
  - crinja: Crinja::UndefinedError: "audited_command is undefined.\ntemplate: <string>:1:7 .. 1:39\n\n 1 | {% if audited_command['arch_specific'] %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=condition `db.replicate|default(1)`
  - python: UndefinedError: "'db' is undefined"
  - crinja: Crinja::UndefinedError: 'db is undefined.\ntemplate: <string>:1:7 .. 1:19\n\n 1 | {% if db.replicate|default(1) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.autoscaler.plugin_config.config_file is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.autoscaler.plugin_config.config_file is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.autoscaler.plugin_config.credentials_file is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.autoscaler.plugin_config.credentials_file is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.autoscaler.plugin_config.endpoint is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.autoscaler.plugin_config.endpoint is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.autoscaler.plugin_config.name is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.autoscaler.plugin_config.name is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.autoscaler.plugin_config.profile is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.autoscaler.plugin_config.profile is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.autoscaler.plugin_config.project is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.autoscaler.plugin_config.project is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.autoscaler.plugin_config.resource_group_name is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.autoscaler.plugin_config.resource_group_name is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.autoscaler.plugin_config.subscription_id is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.autoscaler.plugin_config.subscription_id is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.autoscaler.plugin_config.zone is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.autoscaler.plugin_config.zone is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.builds_dir is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:32\n\n 1 | {% if gitlab_runner.builds_dir is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.builds_dir | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:32\n\n 1 | {% if gitlab_runner.builds_dir | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_azure_account_key is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:45\n\n 1 | {% if gitlab_runner.cache_azure_account_key is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.cache_azure_account_name is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:46\n\n 1 | {% if gitlab_runner.cache_azure_account_name is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.cache_azure_container_name is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:48\n\n 1 | {% if gitlab_runner.cache_azure_container_name is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.cache_azure_storage_domain is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:48\n\n 1 | {% if gitlab_runner.cache_azure_storage_domain is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.cache_dir is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.cache_dir is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_dir | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.cache_dir | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_gcs_access_id is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:41\n\n 1 | {% if gitlab_runner.cache_gcs_access_id is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_gcs_bucket_name is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:43\n\n 1 | {% if gitlab_runner.cache_gcs_bucket_name is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_gcs_credentials_file is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:48\n\n 1 | {% if gitlab_runner.cache_gcs_credentials_file is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.cache_gcs_private_key is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:43\n\n 1 | {% if gitlab_runner.cache_gcs_private_key is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_path is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:32\n\n 1 | {% if gitlab_runner.cache_path is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_s3_access_key is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:41\n\n 1 | {% if gitlab_runner.cache_s3_access_key is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_s3_bucket_location is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:46\n\n 1 | {% if gitlab_runner.cache_s3_bucket_location is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.cache_s3_bucket_name is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:42\n\n 1 | {% if gitlab_runner.cache_s3_bucket_name is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_s3_insecure`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:38\n\n 1 | {% if gitlab_runner.cache_s3_insecure %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_s3_insecure | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:39\n\n 1 | {% if gitlab_runner.cache_s3_insecure | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_s3_secret_key is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:41\n\n 1 | {% if gitlab_runner.cache_s3_secret_key is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_s3_server_address is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:45\n\n 1 | {% if gitlab_runner.cache_s3_server_address is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.cache_shared is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:34\n\n 1 | {% if gitlab_runner.cache_shared is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_shared | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:34\n\n 1 | {% if gitlab_runner.cache_shared | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.cache_type is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:32\n\n 1 | {% if gitlab_runner.cache_type is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.clone_url is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.clone_url is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.clone_url | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.clone_url | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.custom_build_dir_enabled is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:46\n\n 1 | {% if gitlab_runner.custom_build_dir_enabled is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.custom_build_dir_enabled | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:46\n\n 1 | {% if gitlab_runner.custom_build_dir_enabled | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.docker_allowed_pull_policies is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:50\n\n 1 | {% if gitlab_runner.docker_allowed_pull_policies is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.docker_devices is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:36\n\n 1 | {% if gitlab_runner.docker_devices is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_disable_cache is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:42\n\n 1 | {% if gitlab_runner.docker_disable_cache is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_disable_cache | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:42\n\n 1 | {% if gitlab_runner.docker_disable_cache | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.docker_disable_entrypoint_overwrite is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:57\n\n 1 | {% if gitlab_runner.docker_disable_entrypoint_overwrite is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.docker_dns is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:32\n\n 1 | {% if gitlab_runner.docker_dns is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_dns | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:32\n\n 1 | {% if gitlab_runner.docker_dns | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_dns_search is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:39\n\n 1 | {% if gitlab_runner.docker_dns_search is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_dns_search | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:39\n\n 1 | {% if gitlab_runner.docker_dns_search | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_helper_image is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:41\n\n 1 | {% if gitlab_runner.docker_helper_image is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_hostname is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:37\n\n 1 | {% if gitlab_runner.docker_hostname is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_network_mode is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:41\n\n 1 | {% if gitlab_runner.docker_network_mode is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_oom_kill_disable is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:45\n\n 1 | {% if gitlab_runner.docker_oom_kill_disable is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.docker_oom_kill_disable | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:45\n\n 1 | {% if gitlab_runner.docker_oom_kill_disable | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.docker_privileged is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:39\n\n 1 | {% if gitlab_runner.docker_privileged is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_privileged | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:39\n\n 1 | {% if gitlab_runner.docker_privileged | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_pull_policy is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:40\n\n 1 | {% if gitlab_runner.docker_pull_policy is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_security_opt is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:41\n\n 1 | {% if gitlab_runner.docker_security_opt is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_services is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:37\n\n 1 | {% if gitlab_runner.docker_services is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_services_devices is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:45\n\n 1 | {% if gitlab_runner.docker_services_devices is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.docker_shm_size is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:37\n\n 1 | {% if gitlab_runner.docker_shm_size is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_tls_verify is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:39\n\n 1 | {% if gitlab_runner.docker_tls_verify is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_tlsverify is defined and gitlab_runner.docker_tlsverify`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:38\n\n 1 | {% if gitlab_runner.docker_tlsverify is defined and gitlab_runner.docker_tlsverify %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~'
- kind=condition `gitlab_runner.docker_volumes is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:36\n\n 1 | {% if gitlab_runner.docker_volumes is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.docker_wait_for_services_timeout is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:54\n\n 1 | {% if gitlab_runner.docker_wait_for_services_timeout is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.docker_wait_for_services_timeout | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:54\n\n 1 | {% if gitlab_runner.docker_wait_for_services_timeout | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.executor == "docker" or gitlab_runner.executor == "docker+machine"`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:30\n\n 1 | {% if gitlab_runner.executor == "docker" or gitlab_runner.executor == "docker+machine" %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~'
- kind=condition `gitlab_runner.executor == "ssh"`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:30\n\n 1 | {% if gitlab_runner.executor == "ssh" %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.executor == "virtualbox"`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:30\n\n 1 | {% if gitlab_runner.executor == "virtualbox" %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.executor == "virtualbox" and gitlab_runner.virtualbox_base_name`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:30\n\n 1 | {% if gitlab_runner.executor == "virtualbox" and gitlab_runner.virtualbox_base_name %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~'
- kind=condition `gitlab_runner.extra_configs is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:35\n\n 1 | {% if gitlab_runner.extra_configs is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.extra_registration_option is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:47\n\n 1 | {% if gitlab_runner.extra_registration_option is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.feature_flags is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:35\n\n 1 | {% if gitlab_runner.feature_flags is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.machine_IdleCount is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:39\n\n 1 | {% if gitlab_runner.machine_IdleCount is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.machine_IdleCountMin is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:42\n\n 1 | {% if gitlab_runner.machine_IdleCountMin is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.machine_IdleScaleFactor is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:45\n\n 1 | {% if gitlab_runner.machine_IdleScaleFactor is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.machine_IdleTime is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:38\n\n 1 | {% if gitlab_runner.machine_IdleTime is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.machine_MachineDriver is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:43\n\n 1 | {% if gitlab_runner.machine_MachineDriver is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.machine_MachineName is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:41\n\n 1 | {% if gitlab_runner.machine_MachineName is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.machine_MachineOptions is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:44\n\n 1 | {% if gitlab_runner.machine_MachineOptions is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.machine_MaxBuilds is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:39\n\n 1 | {% if gitlab_runner.machine_MaxBuilds is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.machine_MaxGrowthRate is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:43\n\n 1 | {% if gitlab_runner.machine_MaxGrowthRate is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.machine_autoscaling is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:41\n\n 1 | {% if gitlab_runner.machine_autoscaling is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.post_build_script is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:39\n\n 1 | {% if gitlab_runner.post_build_script is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.post_get_sources_script is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:45\n\n 1 | {% if gitlab_runner.post_get_sources_script is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.pre_build_script is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:38\n\n 1 | {% if gitlab_runner.pre_build_script is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.pre_get_sources_script is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:44\n\n 1 | {% if gitlab_runner.pre_get_sources_script is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.protected | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if gitlab_runner.protected | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.request_concurrency is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:41\n\n 1 | {% if gitlab_runner.request_concurrency is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.shell is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:27\n\n 1 | {% if gitlab_runner.shell is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.ssh_disable_strict_host_key_checking is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:58\n\n 1 | {% if gitlab_runner.ssh_disable_strict_host_key_checking is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.ssh_host is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:30\n\n 1 | {% if gitlab_runner.ssh_host is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.ssh_identity_file is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:39\n\n 1 | {% if gitlab_runner.ssh_identity_file is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.ssh_password is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:34\n\n 1 | {% if gitlab_runner.ssh_password is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.ssh_port is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:30\n\n 1 | {% if gitlab_runner.ssh_port is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.ssh_user is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:30\n\n 1 | {% if gitlab_runner.ssh_user is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.tls_ca_file is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:33\n\n 1 | {% if gitlab_runner.tls_ca_file is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.tls_ca_file | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:33\n\n 1 | {% if gitlab_runner.tls_ca_file | default(false) %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.tls_cert_file is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:35\n\n 1 | {% if gitlab_runner.tls_cert_file is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.tls_key_file is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:34\n\n 1 | {% if gitlab_runner.tls_key_file is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.virtualbox_base_folder is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:44\n\n 1 | {% if gitlab_runner.virtualbox_base_folder is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.virtualbox_base_name is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:42\n\n 1 | {% if gitlab_runner.virtualbox_base_name is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `gitlab_runner.virtualbox_base_snapshot is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:46\n\n 1 | {% if gitlab_runner.virtualbox_base_snapshot is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner.virtualbox_disable_snapshots is defined`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:7 .. 1:50\n\n 1 | {% if gitlab_runner.virtualbox_disable_snapshots is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `gitlab_runner_session_server.advertise_address | length > 0`
  - python: UndefinedError: "'gitlab_runner_session_server' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner_session_server is undefined.\ntemplate: <string>:1:7 .. 1:54\n\n 1 | {% if gitlab_runner_session_server.advertise_address | length > 0 %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~'
- kind=condition `gitlab_runner_session_server.listen_address | length > 0`
  - python: UndefinedError: "'gitlab_runner_session_server' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner_session_server is undefined.\ntemplate: <string>:1:7 .. 1:51\n\n 1 | {% if gitlab_runner_session_server.listen_address | length > 0 %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~'
- kind=condition `gitlab_runner_session_server.session_timeout is defined  and gitlab_runner_session_server.session_timeout > 0`
  - python: UndefinedError: "'gitlab_runner_session_server' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner_session_server is undefined.\ntemplate: <string>:1:7 .. 1:52\n\n 1 | {% if gitlab_runner_session_server.session_timeout is defined  and gitlab_runner_session_server.session_timeout > 0 %}TR'
- kind=condition `grafana_analytics.google_analytics_ua_id is defined and grafana_analytics.google_analytics_ua_id != ''`
  - python: UndefinedError: "'grafana_analytics' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_analytics is undefined.\ntemplate: <string>:1:7 .. 1:48\n\n 1 | {% if grafana_analytics.google_analytics_ua_id is defined and grafana_analytics.google_analytics_ua_id != '' %}TRUE{% else %}FALSE{"
- kind=condition `grafana_metrics.basic_auth_password is defined`
  - python: UndefinedError: "'grafana_metrics' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_metrics is undefined.\ntemplate: <string>:1:7 .. 1:43\n\n 1 | {% if grafana_metrics.basic_auth_password is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `grafana_metrics.basic_auth_username is defined`
  - python: UndefinedError: "'grafana_metrics' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_metrics is undefined.\ntemplate: <string>:1:7 .. 1:43\n\n 1 | {% if grafana_metrics.basic_auth_username is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `grafana_metrics.graphite is defined`
  - python: UndefinedError: "'grafana_metrics' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_metrics is undefined.\ntemplate: <string>:1:7 .. 1:32\n\n 1 | {% if grafana_metrics.graphite is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `grafana_server.protocol is undefined or grafana_server.protocol in ['http', 'https']`
  - python: UndefinedError: "'grafana_server' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_server is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if grafana_server.protocol is undefined or grafana_server.protocol in ['http', 'https'] %}TRUE{% else %}FALSE{% endif %}\n X |      "
- kind=condition `group.sudo_options is iterable and group.sudo_options is not string`
  - python: UndefinedError: "'group' is undefined"
  - crinja: Crinja::UndefinedError: 'group is undefined.\ntemplate: <string>:1:7 .. 1:26\n\n 1 | {% if group.sudo_options is iterable and group.sudo_options is not string %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~\n'
- kind=condition `hostvars[host].k3s_runtime_config is defined`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:7 .. 1:20\n\n 1 | {% if hostvars[host].k3s_runtime_config is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~\n'
- kind=condition `hostvars[host].wireguard_allowed_ips is defined`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:7 .. 1:20\n\n 1 | {% if hostvars[host].wireguard_allowed_ips is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~\n'
- kind=condition `hostvars[host].wireguard_endpoint is defined and hostvars[host].wireguard_endpoint != ""`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:7 .. 1:20\n\n 1 | {% if hostvars[host].wireguard_endpoint is defined and hostvars[host].wireguard_endpoint != "" %}TRUE{% else %}FALSE{% endif %}\n X |       ^'
- kind=condition `hostvars[host].wireguard_endpoint is defined and hostvars[host].wireguard_endpoint == ""`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:7 .. 1:20\n\n 1 | {% if hostvars[host].wireguard_endpoint is defined and hostvars[host].wireguard_endpoint == "" %}TRUE{% else %}FALSE{% endif %}\n X |       ^'
- kind=condition `hostvars[host].wireguard_persistent_keepalive is defined and (hostvars[host].wireguard_endpoint is not defined or hostvars[host].wireguard_endpoint != "")`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:7 .. 1:20\n\n 1 | {% if hostvars[host].wireguard_persistent_keepalive is defined and (hostvars[host].wireguard_endpoint is not defined or hostvars[host].wireg'
- kind=condition `hostvars[host].wireguard_persistent_keepalive is defined and hostvars[host].wireguard_endpoint is defined and hostvars[host].wireguard_endpoint != ""`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:7 .. 1:20\n\n 1 | {% if hostvars[host].wireguard_persistent_keepalive is defined and hostvars[host].wireguard_endpoint is defined and hostvars[host].wireguard'
- kind=condition `hostvars[host].wireguard_port is defined`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:7 .. 1:20\n\n 1 | {% if hostvars[host].wireguard_port is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~\n'
- kind=condition `hostvars[host].wireguard_preshared_key is defined`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:7 .. 1:20\n\n 1 | {% if hostvars[host].wireguard_preshared_key is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~\n'
- kind=condition `item.access_log is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:23\n\n 1 | {% if item.access_log is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~\n'
- kind=condition `item.allow_override is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:27\n\n 1 | {% if item.allow_override is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `item.append is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:19\n\n 1 | {% if item.append is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~\n'
- kind=condition `item.auth is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:17\n\n 1 | {% if item.auth is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~\n'
- kind=condition `item.backend_url is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:24\n\n 1 | {% if item.backend_url is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~\n'
- kind=condition `item.custom_log is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:23\n\n 1 | {% if item.custom_log is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~\n'
- kind=condition `item.directories is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:24\n\n 1 | {% if item.directories is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~\n'
- kind=condition `item.document is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:21\n\n 1 | {% if item.document is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~\n'
- kind=condition `item.documentroot is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:25\n\n 1 | {% if item.documentroot is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~\n'
- kind=condition `item.error_log is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:22\n\n 1 | {% if item.error_log is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~\n'
- kind=condition `item.error_page is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:23\n\n 1 | {% if item.error_page is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~\n'
- kind=condition `item.extra_parameters is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:29\n\n 1 | {% if item.extra_parameters is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `item.locations is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:22\n\n 1 | {% if item.locations is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~\n'
- kind=condition `item.options is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:20\n\n 1 | {% if item.options is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~\n'
- kind=condition `item.pool_pm_status_path|length`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:31\n\n 1 | {% if item.pool_pm_status_path|length %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `item.proxy_preserve_host is defined and item.proxy_preserve_host is sameas false`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:32\n\n 1 | {% if item.proxy_preserve_host is defined and item.proxy_preserve_host is sameas false %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~'
- kind=condition `item.proxy_preserve_host is defined and item.proxy_preserve_host is sameas true`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:32\n\n 1 | {% if item.proxy_preserve_host is defined and item.proxy_preserve_host is sameas true %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~'
- kind=condition `item.proxy_requests is defined and item.proxy_requests is sameas false`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:27\n\n 1 | {% if item.proxy_requests is defined and item.proxy_requests is sameas false %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `item.proxy_requests is defined and item.proxy_requests is sameas true`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:27\n\n 1 | {% if item.proxy_requests is defined and item.proxy_requests is sameas true %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `item.redirect_to_https is defined and item.redirect_to_https`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:30\n\n 1 | {% if item.redirect_to_https is defined and item.redirect_to_https %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `item.remote is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:19\n\n 1 | {% if item.remote is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~\n'
- kind=condition `item.require is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:20\n\n 1 | {% if item.require is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~\n'
- kind=condition `item.return is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:19\n\n 1 | {% if item.return is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~\n'
- kind=condition `item.root is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:17\n\n 1 | {% if item.root is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~\n'
- kind=condition `item.rules is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:18\n\n 1 | {% if item.rules is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~\n'
- kind=condition `item.server_name is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:24\n\n 1 | {% if item.server_name is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~\n'
- kind=condition `item.server_name_redirect is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:33\n\n 1 | {% if item.server_name_redirect is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `item.serveralias is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:24\n\n 1 | {% if item.serveralias is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~\n'
- kind=condition `item.setenv is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:19\n\n 1 | {% if item.setenv is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~\n'
- kind=condition `item.ssl is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:16\n\n 1 | {% if item.ssl is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~\n'
- kind=condition `item.ssl_certificate_file is defined`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:7 .. 1:33\n\n 1 | {% if item.ssl_certificate_file is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `loop.first`
  - python: UndefinedError: "'loop' is undefined"
  - crinja: Crinja::UndefinedError: 'loop is undefined.\ntemplate: <string>:1:7 .. 1:17\n\n 1 | {% if loop.first %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~\n'
- kind=condition `mongodb_exporter_collstats_limit > 0`
  - python: UndefinedError: "'mongodb_exporter_collstats_limit' is undefined"
  - crinja: Crinja::TypeError: 'cannot compare Crinja::Undefined with Int64\ntemplate: <string>:1:7 .. 1:43\n\n 1 | {% if mongodb_exporter_collstats_limit > 0 %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=condition `node_exporter_textfile_dir.startswith('/home')`
  - python: UndefinedError: "'node_exporter_textfile_dir' is undefined"
  - crinja: Crinja::UndefinedError: "node_exporter_textfile_dir is undefined.\ntemplate: <string>:1:7 .. 1:44\n\n 1 | {% if node_exporter_textfile_dir.startswith('/home') %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=condition `not (l.vault_tls_disable | bool)`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:12 .. 1:32\n\n 1 | {% if not (l.vault_tls_disable | bool) %}TRUE{% else %}FALSE{% endif %}\n X |            ^~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `not check.stat.exists`
  - python: UndefinedError: "'check' is undefined"
  - crinja: Crinja::UndefinedError: 'check is undefined.\ntemplate: <string>:1:11 .. 1:21\n\n 1 | {% if not check.stat.exists %}TRUE{% else %}FALSE{% endif %}\n X |           ^~~~~~~~~~\n'
- kind=condition `not loop.last`
  - python: UndefinedError: "'loop' is undefined"
  - crinja: Crinja::UndefinedError: 'loop is undefined.\ntemplate: <string>:1:11 .. 1:20\n\n 1 | {% if not loop.last %}TRUE{% else %}FALSE{% endif %}\n X |           ^~~~~~~~~\n'
- kind=condition `package.documentation is defined`
  - python: UndefinedError: "'package' is undefined"
  - crinja: Crinja::UndefinedError: 'package is undefined.\ntemplate: <string>:1:7 .. 1:29\n\n 1 | {% if package.documentation is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `rule.value is defined and rule.enabled | bool`
  - python: UndefinedError: "'rule' is undefined"
  - crinja: Crinja::UndefinedError: 'rule is undefined.\ntemplate: <string>:1:7 .. 1:18\n\n 1 | {% if rule.value is defined and rule.enabled | bool %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~\n'
- kind=condition `systemd_version.stdout is version('230', '>=')`
  - python: UndefinedError: "'systemd_version' is undefined"
  - crinja: Crinja::UndefinedError: "systemd_version is undefined.\ntemplate: <string>:1:7 .. 1:30\n\n 1 | {% if systemd_version.stdout is version('230', '>=') %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=condition `upstream.keepalive is defined`
  - python: UndefinedError: "'upstream' is undefined"
  - crinja: Crinja::UndefinedError: 'upstream is undefined.\ntemplate: <string>:1:7 .. 1:26\n\n 1 | {% if upstream.keepalive is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~\n'
- kind=condition `upstream.strategy is defined`
  - python: UndefinedError: "'upstream' is undefined"
  - crinja: Crinja::UndefinedError: 'upstream is undefined.\ntemplate: <string>:1:7 .. 1:25\n\n 1 | {% if upstream.strategy is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~\n'
- kind=condition `user.cron_allow`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:7 .. 1:22\n\n 1 | {% if user.cron_allow %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~\n'
- kind=condition `user.cron_allow is defined`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:7 .. 1:23\n\n 1 | {% if user.cron_allow is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~\n'
- kind=condition `user.sudo_options is iterable and user.sudo_options is not string`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:7 .. 1:25\n\n 1 | {% if user.sudo_options is iterable and user.sudo_options is not string %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~\n'
- kind=condition `vars['security_rhel7_audit_' + command_sanitized ] | bool and (audited_command['distro'] | default(ansible_facts['os_family'] | lower) == ansible_facts['os_family'] | lower)`
  - python: UndefinedError: "'command_sanitized' is undefined"
  - crinja: Crinja::UndefinedError: "vars is undefined.\ntemplate: <string>:1:7 .. 1:56\n\n 1 | {% if vars['security_rhel7_audit_' + command_sanitized ] | bool and (audited_command['distro'] | default(ansible_facts['os_family'] | lower) == "
- kind=condition `vhost.certificate_chain_file is defined`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:7 .. 1:36\n\n 1 | {% if vhost.certificate_chain_file is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `vhost.documentroot is defined`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:7 .. 1:26\n\n 1 | {% if vhost.documentroot is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~\n'
- kind=condition `vhost.extra_parameters is defined`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:7 .. 1:30\n\n 1 | {% if vhost.extra_parameters is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=condition `vhost.serveradmin is defined`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:7 .. 1:25\n\n 1 | {% if vhost.serveradmin is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~\n'
- kind=condition `vhost.serveralias is defined`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:7 .. 1:25\n\n 1 | {% if vhost.serveralias is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~\n'
- kind=condition `wireguard_unmanaged_peers[peer].allowed_ips is defined`
  - python: UndefinedError: "'wireguard_unmanaged_peers' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard_unmanaged_peers is undefined.\ntemplate: <string>:1:7 .. 1:37\n\n 1 | {% if wireguard_unmanaged_peers[peer].allowed_ips is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~'
- kind=condition `wireguard_unmanaged_peers[peer].endpoint is defined`
  - python: UndefinedError: "'wireguard_unmanaged_peers' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard_unmanaged_peers is undefined.\ntemplate: <string>:1:7 .. 1:37\n\n 1 | {% if wireguard_unmanaged_peers[peer].endpoint is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~~~~~~'
- kind=condition `wireguard_unmanaged_peers[peer].persistent_keepalive is defined`
  - python: UndefinedError: "'wireguard_unmanaged_peers' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard_unmanaged_peers is undefined.\ntemplate: <string>:1:7 .. 1:37\n\n 1 | {% if wireguard_unmanaged_peers[peer].persistent_keepalive is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~'
- kind=condition `wireguard_unmanaged_peers[peer].preshared_key is defined`
  - python: UndefinedError: "'wireguard_unmanaged_peers' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard_unmanaged_peers is undefined.\ntemplate: <string>:1:7 .. 1:37\n\n 1 | {% if wireguard_unmanaged_peers[peer].preshared_key is defined %}TRUE{% else %}FALSE{% endif %}\n X |       ^~~~~~~~~~~~~~~~'
- kind=for_block `{%         for wg_addr in hostvars[host].wireguard_addresses %}
{%           if (wg_addr | ansible.utils.ipv4) %}
            - {{ wg_addr.split('/')[0] }}/32
{%           elif (wg_addr | ansible.utils.ipv6) %}
            - {{ wg_addr.split('/')[0] }}/128
{%           endif %}
{%         endfor %}`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:27 .. 1:40\n\n 1 | {%         for wg_addr in hostvars[host].wireguard_addresses %}\n X |                           ^~~~~~~~~~~~~\n 2 | {%           if (wg_addr '
- kind=for_block `{%      for k, v in options.items() %}
{{ k }} = {{ v }}
{%      endfor %}`
  - python: UndefinedError: "'options' is undefined"
  - crinja: Crinja::UndefinedError: 'options is undefined.\ntemplate: <string>:1:21 .. 1:34\n\n 1 | {%      for k, v in options.items() %}\n X |                     ^~~~~~~~~~~~~\n 2 | {{ k }} = {{ v }}\n 3 | {%      endfor %}\n'
- kind=for_block `{%      for wg_addr in hostvars[host].wireguard_addresses %}
{%        if (wg_addr | ansible.utils.ipv4) %}
AllowedIPs = {{ wg_addr.split('/')[0] }}/32
{%        elif (wg_addr | ansible.utils.ipv6) %}
AllowedIPs = {{ wg_addr.split('/')[0] }}/128
{%        endif %}
{%      endfor %}`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:24 .. 1:37\n\n 1 | {%      for wg_addr in hostvars[host].wireguard_addresses %}\n X |                        ^~~~~~~~~~~~~\n 2 | {%        if (wg_addr | ansible'
- kind=for_block `{%     for k,v in group.items() %}
{%   if v in [True, False] %}
{{ k }} = {{ 'true' if v else 'false' }}
{%   else %}
{{ k }} = "{{ v }}"
{%   endif %}
{%     endfor %}`
  - python: UndefinedError: "'group' is undefined"
  - crinja: Crinja::UndefinedError: "group is undefined.\ntemplate: <string>:1:19 .. 1:30\n\n 1 | {%     for k,v in group.items() %}\n X |                   ^~~~~~~~~~~\n 2 | {%   if v in [True, False] %}\n 3 | {{ k }} = {{ 'true' if v else 'f"
- kind=for_block `{%   for group in org.groups %}
[[servers.group_mappings]]
org_id = {{ org.id }}
{%     for k,v in group.items() %}
{%   if v in [True, False] %}
{{ k }} = {{ 'true' if v else 'false' }}
{%   else %}
{{ k }} = "{{ v }}"
{%   endif %}
{%     endfor %}

{%   endfor %}`
  - python: UndefinedError: "'org' is undefined"
  - crinja: Crinja::UndefinedError: 'org is undefined.\ntemplate: <string>:1:19 .. 1:29\n\n  1 | {%   for group in org.groups %}\n  X |                   ^~~~~~~~~~\n  2 | [[servers.group_mappings]]\n  3 | org_id = {{ org.id }}\n'
- kind=for_block `{%   for k,v in grafana_alerting.items() %}
{%     if k != 'enabled' %}
{{ k }} = {{ v }}
{%     endif %}
{%   endfor %}`
  - python: UndefinedError: "'grafana_alerting' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_alerting is undefined.\ntemplate: <string>:1:17 .. 1:39\n\n 1 | {%   for k,v in grafana_alerting.items() %}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~\n 2 | {%     if k != 'enabled' %}\n 3 | {{ k "
- kind=for_block `{%   for k,v in grafana_image_storage.items() %}
{%     if k != 'provider' %}
{{ k }} = {{ v }}
{%     endif %}
{%   endfor %}`
  - python: UndefinedError: "'grafana_image_storage' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_image_storage is undefined.\ntemplate: <string>:1:17 .. 1:44\n\n 1 | {%   for k,v in grafana_image_storage.items() %}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 | {%     if k != 'provide"
- kind=for_block `{%   for k,v in grafana_panels.items() %}
{{ k }} = {{ v }}
{%   endfor %}`
  - python: UndefinedError: "'grafana_panels' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_panels is undefined.\ntemplate: <string>:1:17 .. 1:37\n\n 1 | {%   for k,v in grafana_panels.items() %}\n X |                 ^~~~~~~~~~~~~~~~~~~~\n 2 | {{ k }} = {{ v }}\n 3 | {%   endfor %}\n'
- kind=for_block `{%   for k,v in grafana_session.items() %}
{{ k }} = {{ v }}
{%   endfor %}`
  - python: UndefinedError: "'grafana_session' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_session is undefined.\ntemplate: <string>:1:17 .. 1:38\n\n 1 | {%   for k,v in grafana_session.items() %}\n X |                 ^~~~~~~~~~~~~~~~~~~~~\n 2 | {{ k }} = {{ v }}\n 3 | {%   endfor %}\n'
- kind=for_block `{%   for k,v in grafana_smtp.items() %}
{%     if k == 'enabled' %}{% endif %}
{%     if k == 'password' %}
{{ k }} = """{{ v }}"""
{%     else %}
{{ k }} = {{ v }}
{%     endif %}
{%   endfor %}`
  - python: UndefinedError: "'grafana_smtp' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_smtp is undefined.\ntemplate: <string>:1:17 .. 1:35\n\n 1 | {%   for k,v in grafana_smtp.items() %}\n X |                 ^~~~~~~~~~~~~~~~~~\n 2 | {%     if k == 'enabled' %}{% endif %}\n 3 | {%    "
- kind=for_block `{%   for k,v in grafana_snapshots.items() %}
{{ k }} = {{ v }}
{%   endfor %}`
  - python: UndefinedError: "'grafana_snapshots' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_snapshots is undefined.\ntemplate: <string>:1:17 .. 1:40\n\n 1 | {%   for k,v in grafana_snapshots.items() %}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~\n 2 | {{ k }} = {{ v }}\n 3 | {%   endfor '
- kind=for_block `{%   for k,v in grafana_tracing.items() %}
{{ k }} = {{ v }}
{%   endfor %}`
  - python: UndefinedError: "'grafana_tracing' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_tracing is undefined.\ntemplate: <string>:1:17 .. 1:38\n\n 1 | {%   for k,v in grafana_tracing.items() %}\n X |                 ^~~~~~~~~~~~~~~~~~~~~\n 2 | {{ k }} = {{ v }}\n 3 | {%   endfor %}\n'
- kind=for_block `{%   for k,v in grafana_users.items() %}
{{ k }} = {{ v }}
{%   endfor %}`
  - python: UndefinedError: "'grafana_users' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_users is undefined.\ntemplate: <string>:1:17 .. 1:36\n\n 1 | {%   for k,v in grafana_users.items() %}\n X |                 ^~~~~~~~~~~~~~~~~~~\n 2 | {{ k }} = {{ v }}\n 3 | {%   endfor %}\n'
- kind=for_block `{%   for peer in wireguard_unmanaged_peers.keys() %}
        - # Name = {{ peer }}
          keys:
            public: {{ wireguard_unmanaged_peers[peer].public_key }}
{%     if wireguard_unmanaged_peers[peer].preshared_key is defined %}
            shared: {{ wireguard_unmanaged_peers[peer].preshared_key }}
{%     endif %}
{%     if wireguard_unmanaged_peers[peer].allowed_ips is defined %}
          allowed-ips:
            - {{ wireguard_unmanaged_peers[peer].allowed_ips }}
{%     endif %}
{%     if wireguard_unmanaged_peers[peer].endpoint is defined %}
          endpoint: {{ wireguard_unmanaged_peers[peer].endpoint }}
{%     endif %}
{%     if wireguard_unmanaged_peers[peer].persistent_keepalive is defined %}
          keepalive: {{ wireguard_unmanaged_peers[peer].persistent_keepalive }}
{%     endif %}
{%   endfor %}`
  - python: UndefinedError: "'wireguard_unmanaged_peers' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard_unmanaged_peers is undefined.\ntemplate: <string>:1:18 .. 1:48\n\n  1 | {%   for peer in wireguard_unmanaged_peers.keys() %}\n  X |                  ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n  2 |         '
- kind=for_block `{%  for section, options in grafana_auth.items() %}
{%    if options is mapping %}
[auth.{{ section }}]
{%      if "enabled" not in options %}
enabled = True
{%      endif %}
{%      for k, v in options.items() %}
{{ k }} = {{ v }}
{%      endfor %}
{%    else %}
{{ section }} = {{ options }}
{%    endif %}
{%  endfor %}`
  - python: UndefinedError: "'grafana_auth' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_auth is undefined.\ntemplate: <string>:1:29 .. 1:47\n\n  1 | {%  for section, options in grafana_auth.items() %}\n  X |                             ^~~~~~~~~~~~~~~~~~\n  2 | {%    if options is map'
- kind=for_block `{% for _vault_variable_name, _vault_variable_value in vault_additional_environment_variables.items() -%}
Environment={{ _vault_variable_name }}={{ _vault_variable_value }}
{% endfor -%}`
  - python: UndefinedError: "'vault_additional_environment_variables' is undefined"
  - crinja: Crinja::UndefinedError: 'vault_additional_environment_variables is undefined.\ntemplate: <string>:1:55 .. 1:99\n\n 1 | {% for _vault_variable_name, _vault_variable_value in vault_additional_environment_variables.items() -%}\n X |'
- kind=for_block `{% for backend, value in varnish_backends.items() | list %}
backend {{ backend }} {
  .host = "{{ value.host }}";
  .port = "{{ value.port }}";
}
{% endfor %}`
  - python: UndefinedError: "'varnish_backends' is undefined"
  - crinja: Crinja::UndefinedError: 'varnish_backends is undefined.\ntemplate: <string>:1:26 .. 1:48\n\n 1 | {% for backend, value in varnish_backends.items() | list %}\n X |                          ^~~~~~~~~~~~~~~~~~~~~~\n 2 | backend {{ ba'
- kind=for_block `{% for check in home_directory_checks.results %}
      {% if not check.stat.exists %}
      {{ check.item.name }} ({{ check.item.dir }} does not exist)
      {% endif %}
      {% endfor %}`
  - python: UndefinedError: "'home_directory_checks' is undefined"
  - crinja: Crinja::UndefinedError: 'home_directory_checks is undefined.\ntemplate: <string>:1:17 .. 1:46\n\n 1 | {% for check in home_directory_checks.results %}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |       {% if not check'
- kind=for_block `{% for config_key in hostvars[host] %}
      {% if config_key | regex_search('^k3s_') %}
      {{ config_key }}: {{ hostvars[host][config_key] | to_json }}
      {% endif %}
      {% endfor %}`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: "hostvars is undefined.\ntemplate: <string>:1:22 .. 1:36\n\n 1 | {% for config_key in hostvars[host] %}\n X |                      ^~~~~~~~~~~~~~\n 2 |       {% if config_key | regex_search('^k3s_') %}\n 3 |"
- kind=for_block `{% for device in gitlab_runner.docker_devices | default([]) %}
      --docker-devices "{{ device }}"
      {% endfor %}`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:18 .. 1:47\n\n 1 | {% for device in gitlab_runner.docker_devices | default([]) %}\n X |                  ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |       --docker'
- kind=for_block `{% for device in unlabeled_devices.stdout_lines %}
      {{ device }}
      {% endfor %}`
  - python: UndefinedError: "'unlabeled_devices' is undefined"
  - crinja: Crinja::UndefinedError: 'unlabeled_devices is undefined.\ntemplate: <string>:1:18 .. 1:48\n\n 1 | {% for device in unlabeled_devices.stdout_lines %}\n X |                  ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |       {{ device }}\n 3'
- kind=for_block `{% for directory in item.directories %}
   <Directory "{{ directory.path }}">
     Options {% for option in directory.options %}{{ option }}{% if not loop.last %} {% endif %}{% endfor %}

     AllowOverride {{ directory.allow_override }}
     Require {{ directory.require }}
   </Directory>
{% endfor %}`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:21 .. 1:37\n\n 1 | {% for directory in item.directories %}\n X |                     ^~~~~~~~~~~~~~~~\n 2 |    <Directory "{{ directory.path }}">\n 3 |      Options '
- kind=for_block `{% for env in item.setenv %}
   SetEnv {{ env.name }} {{ env.value | default("") }}
{% endfor %}`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:15 .. 1:26\n\n 1 | {% for env in item.setenv %}\n X |               ^~~~~~~~~~~\n 2 |    SetEnv {{ env.name }} {{ env.value | default("") }}\n 3 | {% endfor %}\n'
- kind=for_block `{% for env_var in gitlab_runner.env_vars | default([]) %}
      --env '{{ env_var }}'
      {% endfor %}`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:19 .. 1:42\n\n 1 | {% for env_var in gitlab_runner.env_vars | default([]) %}\n X |                   ^~~~~~~~~~~~~~~~~~~~~~~\n 2 |       --env '{{ env_var "
- kind=for_block `{% for filename in invalid_checksum_files.stdout_lines %}
        {{ filename }}
      {% endfor %}`
  - python: UndefinedError: "'invalid_checksum_files' is undefined"
  - crinja: Crinja::UndefinedError: 'invalid_checksum_files is undefined.\ntemplate: <string>:1:20 .. 1:55\n\n 1 | {% for filename in invalid_checksum_files.stdout_lines %}\n X |                    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |   '
- kind=for_block `{% for flag in gitlab_runner.feature_flags %}
    {{ flag }} = true
{% endfor %}`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:16 .. 1:43\n\n 1 | {% for flag in gitlab_runner.feature_flags %}\n X |                ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |     {{ flag }} = true\n 3 | {% endfo'
- kind=for_block `{% for flag, flag_value in alertmanager_config_flags_extra.items() %} \
  {{ pre }}-{{ flag }}={{ flag_value }}{% endfor %}`
  - python: UndefinedError: "'alertmanager_config_flags_extra' is undefined"
  - crinja: Crinja::UndefinedError: 'alertmanager_config_flags_extra is undefined.\ntemplate: <string>:1:28 .. 1:65\n\n 1 | {% for flag, flag_value in alertmanager_config_flags_extra.items() %} \\\n X |                            ^~~~~~~~~~~~'
- kind=for_block `{% for flag, flag_value in blackbox_exporter_cli_flags.items() -%}
  --{{ flag }}={{ flag_value }} \
  {% endfor -%}`
  - python: UndefinedError: "'blackbox_exporter_cli_flags' is undefined"
  - crinja: Crinja::UndefinedError: 'blackbox_exporter_cli_flags is undefined.\ntemplate: <string>:1:28 .. 1:61\n\n 1 | {% for flag, flag_value in blackbox_exporter_cli_flags.items() -%}\n X |                            ^~~~~~~~~~~~~~~~~~~~~'
- kind=for_block `{% for flag, flag_value in prometheus_config_flags_extra.items() %}
{% if not flag_value %}
  --{{ flag }} \
{% elif flag_value is string %}
  --{{ flag }}={{ flag_value }} \
{% elif flag_value is sequence %}
{% for flag_value_item in flag_value %}
  --{{ flag }}={{ flag_value_item }} \
{% endfor %}
{% endif %}
{% endfor %}`
  - python: UndefinedError: "'prometheus_config_flags_extra' is undefined"
  - crinja: Crinja::UndefinedError: 'prometheus_config_flags_extra is undefined.\ntemplate: <string>:1:28 .. 1:63\n\n  1 | {% for flag, flag_value in prometheus_config_flags_extra.items() %}\n  X |                            ^~~~~~~~~~~~~~~~'
- kind=for_block `{% for k, v in _common_basic_auth_users.items() %}
  {{ k }}: {{ v | string | password_hash('bcrypt', ('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890' | shuffle(seed=inventory_hostname) | join)[:22], rounds=9) }}
{% endfor %}`
  - python: TemplateAssertionError: "No filter named 'password_hash'."
  - crinja: Crinja::UndefinedError: '_common_basic_auth_users is undefined.\ntemplate: <string>:1:16 .. 1:46\n\n 1 | {% for k, v in _common_basic_auth_users.items() %}\n X |                ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |   {{ k }}: {{ v '
- kind=for_block `{% for k,v in grafana_database.items() %}
{%   if k == 'password' %}
{{ k }} = """{{ v }}"""
{%   else %}
{{ k }} = {{ v }}
{%   endif %}
{% endfor %}`
  - python: UndefinedError: "'grafana_database' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_database is undefined.\ntemplate: <string>:1:15 .. 1:37\n\n 1 | {% for k,v in grafana_database.items() %}\n X |               ^~~~~~~~~~~~~~~~~~~~~~\n 2 | {%   if k == 'password' %}\n 3 | {{ k }} = "
- kind=for_block `{% for k,v in grafana_ldap.servers.attributes.items() %}
{{ k }} = {{ v | to_nice_json }}
{% endfor %}`
  - python: TemplateAssertionError: "No filter named 'to_nice_json'."
  - crinja: Crinja::UndefinedError: 'grafana_ldap is undefined.\ntemplate: <string>:1:15 .. 1:35\n\n 1 | {% for k,v in grafana_ldap.servers.attributes.items() %}\n X |               ^~~~~~~~~~~~~~~~~~~~\n 2 | {{ k }} = {{ v | to_nice_json }}\n'
- kind=for_block `{% for k,v in grafana_ldap.servers.items() if k != 'attributes' %}
{%   if k == 'port' %}
{{ k }} = {{ v | int }}
{%   elif v in [True, False] %}
{{ k }} = {{ 'true' if v else 'false' }}
{%   else %}
{{ k }} = {{ v | to_nice_json }}
{%   endif %}
{% endfor %}`
  - python: UndefinedError: "'grafana_ldap' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_ldap is undefined.\ntemplate: <string>:1:15 .. 1:35\n\n 1 | {% for k,v in grafana_ldap.servers.items() if k != 'attributes' %}\n X |               ^~~~~~~~~~~~~~~~~~~~\n 2 | {%   if k == 'port' %}\n"
- kind=for_block `{% for k,v in grafana_remote_cache.items() %}
{{ k }} = {{ v }}
{% endfor %}`
  - python: UndefinedError: "'grafana_remote_cache' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_remote_cache is undefined.\ntemplate: <string>:1:15 .. 1:41\n\n 1 | {% for k,v in grafana_remote_cache.items() %}\n X |               ^~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 | {{ k }} = {{ v }}\n 3 | {% endf'
- kind=for_block `{% for k,v in grafana_security.items() %}
{{ k }} = {{ v }}
{% endfor %}`
  - python: UndefinedError: "'grafana_security' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_security is undefined.\ntemplate: <string>:1:15 .. 1:37\n\n 1 | {% for k,v in grafana_security.items() %}\n X |               ^~~~~~~~~~~~~~~~~~~~~~\n 2 | {{ k }} = {{ v }}\n 3 | {% endfor %}\n'
- kind=for_block `{% for k,v in grafana_server.items() %}
{%   if not k in ['http_addr', 'http_port', 'domain', 'root_url'] %}
{{ k }} = {{ v }}
{%   endif %}
{% endfor %}`
  - python: UndefinedError: "'grafana_server' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_server is undefined.\ntemplate: <string>:1:15 .. 1:35\n\n 1 | {% for k,v in grafana_server.items() %}\n X |               ^~~~~~~~~~~~~~~~~~~~\n 2 | {%   if not k in ['http_addr', 'http_port', 'dom"
- kind=for_block `{% for key, value in alertmanager_smtp.items() %}
  smtp_{{ key }}: {{ value | quote }}
{% endfor %}`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::UndefinedError: 'alertmanager_smtp is undefined.\ntemplate: <string>:1:22 .. 1:45\n\n 1 | {% for key, value in alertmanager_smtp.items() %}\n X |                      ^~~~~~~~~~~~~~~~~~~~~~~\n 2 |   smtp_{{ key }}: {{ valu'
- kind=for_block `{% for key, value in gitlab_runner.autoscaler.connector_config.items() %}
      {{ key }} = {{ '"' ~ value ~ '"' if value is string else value | lower if value is boolean else value }}
    {% endfor %}`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:22 .. 1:46\n\n 1 | {% for key, value in gitlab_runner.autoscaler.connector_config.items() %}\n X |                      ^~~~~~~~~~~~~~~~~~~~~~~~\n 2 |     '
- kind=for_block `{% for key, value in gitlab_runner.autoscaler.connector_config.items() %}
      {{ key }} = {{ '"' ~ value ~ '"' if value is string else value | lower if value is boolean else value }}
{% endfor %}`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:22 .. 1:46\n\n 1 | {% for key, value in gitlab_runner.autoscaler.connector_config.items() %}\n X |                      ^~~~~~~~~~~~~~~~~~~~~~~~\n 2 |     '
- kind=for_block `{% for key, value in gitlab_runner.docker_services_devices.items() %}
      "{{ key }}" = {{ value | tojson }}
{% endfor %}`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:22 .. 1:59\n\n 1 | {% for key, value in gitlab_runner.docker_services_devices.items() %}\n X |                      ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=for_block `{% for key, value in gitlab_runner.extra_configs['runners.docker'].items() %}
    {{ key }} = {{ value | tojson }}
{% endfor %}`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:22 .. 1:49\n\n 1 | {% for key, value in gitlab_runner.extra_configs['runners.docker'].items() %}\n X |                      ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2"
- kind=for_block `{% for key, value in gitlab_runner.extra_configs['runners.docker.container_labels'].items() %}
      "{{ key }}" = {{ value | tojson }}
{% endfor %}`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:22 .. 1:49\n\n 1 | {% for key, value in gitlab_runner.extra_configs['runners.docker.container_labels'].items() %}\n X |                      ^~~~~~~~~~~~~"
- kind=for_block `{% for key, value in gitlab_runner.extra_configs['runners.docker.sysctls'].items() %}
      "{{ key }}" = {{ value | tojson }}
{% endfor %}`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:22 .. 1:49\n\n 1 | {% for key, value in gitlab_runner.extra_configs['runners.docker.sysctls'].items() %}\n X |                      ^~~~~~~~~~~~~~~~~~~~~~"
- kind=for_block `{% for key, value in policy.items() %}
      {{ key }} = {{ '"' ~ value ~ '"' if value is string else value | lower if value is boolean else value }}
    {% endfor %}`
  - python: UndefinedError: "'policy' is undefined"
  - crinja: Crinja::UndefinedError: 'policy is undefined.\ntemplate: <string>:1:22 .. 1:34\n\n 1 | {% for key, value in policy.items() %}\n X |                      ^~~~~~~~~~~~\n 2 |       {{ key }} = {{ \'"\' ~ value ~ \'"\' if value is string '
- kind=for_block `{% for location in item.locations %}
   <Location {{ location.location }}>
     ProxyPass {{ location.backend_url }}
     ProxyPassReverse {{ location.backend_url }}
   </Location>
{% endfor %}`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:20 .. 1:34\n\n 1 | {% for location in item.locations %}\n X |                    ^~~~~~~~~~~~~~\n 2 |    <Location {{ location.location }}>\n 3 |      ProxyPass {{ l'
- kind=for_block `{% for m in ansible_facts['mounts'] if m.mount.startswith('/home') %}
{%   set ns.protect_home = 'read-only' %}
{% endfor %}`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:13 .. 1:37\n\n 1 | {% for m in ansible_facts['mounts'] if m.mount.startswith('/home') %}\n X |             ^~~~~~~~~~~~~~~~~~~~~~~~\n 2 | {%   set ns.prote"
- kind=for_block `{% for m in ansible_facts['mounts'] if m.mount.startswith('/home') %}
{%   set protect_home = 'read-only' %}
{% endfor %}`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:13 .. 1:37\n\n 1 | {% for m in ansible_facts['mounts'] if m.mount.startswith('/home') %}\n X |             ^~~~~~~~~~~~~~~~~~~~~~~~\n 2 | {%   set protect_"
- kind=for_block `{% for machine in gitlab_runner.machine_autoscaling %}
    [[runners.machine.autoscaling]]
{% for attr in machine %}
      {{ attr }} = {{ machine[attr] | to_json }}
{% endfor %}
{% endfor %}`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:19 .. 1:52\n\n 1 | {% for machine in gitlab_runner.machine_autoscaling %}\n X |                   ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |     [[runners.mac'
- kind=for_block `{% for option in directory.options %}{{ option }}{% if not loop.last %} {% endif %}{% endfor %}`
  - python: UndefinedError: "'directory' is undefined"
  - crinja: Crinja::UndefinedError: 'directory is undefined.\ntemplate: <string>:1:18 .. 1:35\n\n 1 | {% for option in directory.options %}{{ option }}{% if not loop.last %} {% endif %}{% endfor %}\n X |                  ^~~~~~~~~~~~~~~~~\n'
- kind=for_block `{% for option in item.options %}{{ option }}{% if not loop.last %} {% endif %}{% endfor %}`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:18 .. 1:30\n\n 1 | {% for option in item.options %}{{ option }}{% if not loop.last %} {% endif %}{% endfor %}\n X |                  ^~~~~~~~~~~~\n'
- kind=for_block `{% for option, value in (alertmanager_cluster.items() | sort) %}
{%   if option == "peers" %}
{%     for peer in value %}
  {{ pre }}-{{ cluster_flag }}.peer={{ peer }} \
{%     endfor %}
{%   else %}
  {{ pre }}-{{ cluster_flag }}.{{ option }}={{ value }} \
{%   endif %}
{% endfor %}`
  - python: UndefinedError: "'alertmanager_cluster' is undefined"
  - crinja: Crinja::UndefinedError: 'alertmanager_cluster is undefined.\ntemplate: <string>:1:26 .. 1:52\n\n 1 | {% for option, value in (alertmanager_cluster.items() | sort) %}\n X |                          ^~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 | '
- kind=for_block `{% for option, value in service.items() | sort %}
{% if option not in ['name', 'enabled'] %}
{{ option }} = {{ value }}
{% endif %}
{% endfor %}`
  - python: UndefinedError: "'service' is undefined"
  - crinja: Crinja::UndefinedError: "service is undefined.\ntemplate: <string>:1:25 .. 1:38\n\n 1 | {% for option, value in service.items() | sort %}\n X |                         ^~~~~~~~~~~~~\n 2 | {% if option not in ['name', 'enabled'] %}"
- kind=for_block `{% for org in grafana_ldap.group_mappings %}
{%   if 'name' in org %}
# {{ org.name }}
{%   endif %}
{%   for group in org.groups %}
[[servers.group_mappings]]
org_id = {{ org.id }}
{%     for k,v in group.items() %}
{%   if v in [True, False] %}
{{ k }} = {{ 'true' if v else 'false' }}
{%   else %}
{{ k }} = "{{ v }}"
{%   endif %}
{%     endfor %}

{%   endfor %}
{% endfor %}`
  - python: UndefinedError: "'grafana_ldap' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_ldap is undefined.\ntemplate: <string>:1:15 .. 1:42\n\n  1 | {% for org in grafana_ldap.group_mappings %}\n  X |               ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n  2 | {%   if 'name' in org %}\n  3 | # {{"
- kind=for_block `{% for peer in wireguard_unmanaged_peers.keys() %}
[Peer]
# Name = {{ peer }}
PublicKey = {{ wireguard_unmanaged_peers[peer].public_key }}
{%     if wireguard_unmanaged_peers[peer].preshared_key is defined %}
PresharedKey = {{ wireguard_unmanaged_peers[peer].preshared_key }}
{%     endif %}
{%     if wireguard_unmanaged_peers[peer].allowed_ips is defined %}
AllowedIPs = {{ wireguard_unmanaged_peers[peer].allowed_ips }}
{%     endif %}
{%     if wireguard_unmanaged_peers[peer].endpoint is defined %}
Endpoint = {{ wireguard_unmanaged_peers[peer].endpoint }}
{%     endif %}
{%     if wireguard_unmanaged_peers[peer].persistent_keepalive is defined %}
PersistentKeepalive = {{ wireguard_unmanaged_peers[peer].persistent_keepalive }}
{%     endif %}
{%   endfor %}`
  - python: UndefinedError: "'wireguard_unmanaged_peers' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard_unmanaged_peers is undefined.\ntemplate: <string>:1:16 .. 1:46\n\n  1 | {% for peer in wireguard_unmanaged_peers.keys() %}\n  X |                ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n  2 | [Peer]\n  3 |'
- kind=for_block `{% for policy in ([gitlab_runner.get('docker_pull_policy', [])]) | flatten %}
      --docker-pull-policy "{{ policy }}"
      {% endfor %}`
  - python: TemplateAssertionError: "No filter named 'flatten'."
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:20 .. 1:37\n\n 1 | {% for policy in ([gitlab_runner.get('docker_pull_policy', [])]) | flatten %}\n X |                    ^~~~~~~~~~~~~~~~~\n 2 |       --d"
- kind=for_block `{% for policy in gitlab_runner.autoscaler.policies %}
    [[runners.autoscaler.policy]]
    {% for key, value in policy.items() %}
      {{ key }} = {{ '"' ~ value ~ '"' if value is string else value | lower if value is boolean else value }}
    {% endfor %}
{% endfor %}`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:18 .. 1:42\n\n 1 | {% for policy in gitlab_runner.autoscaler.policies %}\n X |                  ^~~~~~~~~~~~~~~~~~~~~~~~\n 2 |     [[runners.autoscaler.pol'
- kind=for_block `{% for policy in gitlab_runner.docker_allowed_pull_policies | default([]) %}
      --docker-allowed-pull-policies "{{ policy }}"
      {% endfor %}`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:18 .. 1:61\n\n 1 | {% for policy in gitlab_runner.docker_allowed_pull_policies | default([]) %}\n X |                  ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=for_block `{% for raft_peer in vault_raft_cluster_members | from_yaml | rejectattr('peer', 'equalto', inventory_hostname) %}
    {% if not (vault_tls_disable | bool) and vault_tls_client_ca_file != "" %}
  retry_join {
    leader_api_addr = "{{ raft_peer.api_addr }}"
    {% if vault_raft_leader_tls_servername is defined %}
    leader_tls_servername = "{{ vault_raft_leader_tls_servername }}"
    {% endif %}
    leader_ca_cert_file = "{{ vault_backend_tls_certs_path }}/{{ vault_backend_tls_ca_file }}"
    leader_client_cert_file = "{{ vault_backend_tls_certs_path }}/{{ vault_backend_tls_cert_file }}"
    leader_client_key_file = "{{ vault_backend_tls_private_path }}/{{ vault_backend_tls_key_file }}"
  }
    {% else %}
  retry_join {
    leader_api_addr =  "{{ raft_peer.api_addr }}"
  }
    {% endif %}
  {% endfor %}`
  - python: TemplateAssertionError: "No filter named 'from_yaml'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "from_yaml" registered\ntemplate: <string>:1:21 .. 1:60\n\n  1 | {% for raft_peer in vault_raft_cluster_members | from_yaml | rejectattr(\'peer\', \'equalto\', inventory_hostname) %}\n  X '
- kind=for_block `{% for section_header, stig_id_list in stig_dict.items() %}

{% if toc_type == 'tag' %}
{% set section_title = section_header + " (" + stig_id_list | length | string + " controls)" %}
{% else %}
{% set section_title = section_header | title + " (" + stig_id_list | length | string + " controls)" %}
{% endif %}
.. _{{ toc_type | replace(' ', '-') }}-{{ section_header | replace(' ', '-') }}:

{{ section_title }}
{{ "=" * section_title | length }}

{% for stig_id in stig_id_list | sort %}

{% include "template_doc_rhel7.j2" %}

{% if not loop.last %}
----
{% endif %}

{% endfor %}
{% endfor %}`
  - python: UndefinedError: "'stig_dict' is undefined"
  - crinja: Crinja::UndefinedError: 'stig_dict is undefined.\ntemplate: <string>:1:40 .. 1:55\n\n  1 | {% for section_header, stig_id_list in stig_dict.items() %}\n  X |                                        ^~~~~~~~~~~~~~~\n  2 | \n  3 | {% '
- kind=for_block `{% for section_header, stig_id_list in stig_dict.items() %}
STIG requirements
-----------------

All of the tasks for these STIG requirements are included in
``tasks/rhel7stig/{{ section_header }}.yml``.

{% for stig_id in stig_id_list | sort %}

{% set rule = all_deployer_notes[stig_id] %}
{{ rule['id'] }}
{{ "~" * rule['id'] | length }}

* **Summary**: {{ rule['title'] | replace("\n", " ") | indent(2, False) }}
* **Severity:** {{ rule['severity'] | title }}
* **Implementation Status:** {{ rule['deployer_notes']['status'] | title }}

Deployer/Auditor notes
^^^^^^^^^^^^^^^^^^^^^^

{{ rule['deployer_notes']['content'] }}


{% if not loop.last %}
----
{% endif %}

{% endfor %}
{% endfor %}`
  - python: UndefinedError: "'stig_dict' is undefined"
  - crinja: Crinja::UndefinedError: 'stig_dict is undefined.\ntemplate: <string>:1:40 .. 1:55\n\n  1 | {% for section_header, stig_id_list in stig_dict.items() %}\n  X |                                        ^~~~~~~~~~~~~~~\n  2 | STIG requi'
- kind=for_block `{% for server in groups[vault_raft_group_name] %}
    {
      "peer": "{{ server }}",
      "api_addr": "{{ hostvars[server]['vault_api_addr'] |
      default(vault_protocol + '://' +
      hostvars[server]['ansible_' + hostvars[server]['ansible_default_ipv4']['interface']]['ipv4']['address'] + ':' + (vault_port|string)) }}"
    },
  {% endfor %}`
  - python: UndefinedError: "'groups' is undefined"
  - crinja: Crinja::UndefinedError: 'groups is undefined.\ntemplate: <string>:1:18 .. 1:47\n\n 1 | {% for server in groups[vault_raft_group_name] %}\n X |                  ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |     {\n 3 |       "peer": "{{ serve'
- kind=for_block `{% for server in upstream.servers %}
        server {{ server }};
{% endfor %}`
  - python: UndefinedError: "'upstream' is undefined"
  - crinja: Crinja::UndefinedError: 'upstream is undefined.\ntemplate: <string>:1:18 .. 1:34\n\n 1 | {% for server in upstream.servers %}\n X |                  ^~~~~~~~~~~~~~~~\n 2 |         server {{ server }};\n 3 | {% endfor %}\n'
- kind=for_block `{% for service in gitlab_runner.docker_services %}
    [[runners.docker.services]]
{% for attr in service %}
      {{ attr }} = {{ service[attr] | to_json }}
{% endfor %}
{% endfor %}`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:19 .. 1:48\n\n 1 | {% for service in gitlab_runner.docker_services %}\n X |                   ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |     [[runners.docker.serv'
- kind=for_block `{% for sudo_option in group.sudo_options %}
%{{ group.name }} {{ sudo_option }}
{% endfor %}`
  - python: UndefinedError: "'group' is undefined"
  - crinja: Crinja::UndefinedError: 'group is undefined.\ntemplate: <string>:1:23 .. 1:41\n\n 1 | {% for sudo_option in group.sudo_options %}\n X |                       ^~~~~~~~~~~~~~~~~~\n 2 | %{{ group.name }} {{ sudo_option }}\n 3 | {% end'
- kind=for_block `{% for sudo_option in user.sudo_options %}
{{ user.name }} {{ sudo_option }}
{% endfor %}`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:23 .. 1:40\n\n 1 | {% for sudo_option in user.sudo_options %}\n X |                       ^~~~~~~~~~~~~~~~~\n 2 | {{ user.name }} {{ sudo_option }}\n 3 | {% endfor %'
- kind=for_block `{% for value in item.aliases|default([]) %} {{ value }}{% endfor %}`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:17 .. 1:29\n\n 1 | {% for value in item.aliases|default([]) %} {{ value }}{% endfor %}\n X |                 ^~~~~~~~~~~~\n'
- kind=for_block `{% for value in item.redirects|default([]) %}
server {
  server_name {{ value }};
  listen {{ item.ip|default('*') }}:{{item.port|default(80)}};
  {% if item.ssl is defined %}
  listen {{ item.ip|default('*') }}:{{item.ssl.port|default(443)}} ssl;
  {% endif %}

  {% if item.ssl is defined %}
  # --- ssl -------------------------------------------------------------------

  include rules/ssl.conf;

  ssl_certificate {{ item.ssl.cert_path|default(openssl_certs_path) }}/{{ item.ssl.cert_name|default('server.crt') }};
  ssl_certificate_key {{ item.ssl.key_path|default(openssl_keys_path) }}/{{ item.ssl.key_name|default('server.key') }};
  {% endif %}

  # --- redirects --------------------------------------------------------------

  rewrite ^/(.*)$ $scheme://{{ item.name }}/$1 permanent;
}
{% endfor %}`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:17 .. 1:31\n\n  1 | {% for value in item.redirects|default([]) %}\n  X |                 ^~~~~~~~~~~~~~\n  2 | server {\n  3 |   server_name {{ value }};\n'
- kind=for_block `{% for value in item.rules %}
  include rules/{{ value }}.conf;
  {% endfor %}`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:17 .. 1:27\n\n 1 | {% for value in item.rules %}\n X |                 ^~~~~~~~~~\n 2 |   include rules/{{ value }}.conf;\n 3 |   {% endfor %}\n'
- kind=for_block `{% for vhost, value in varnish_vhosts.items() | list if varnish_vhosts is defined %}
  {% if loop.first %}
  if (req.http.host == "{{ vhost }}" || req.http.host == "www.{{ vhost }}") {
  {% else %}
  elseif (req.http.host == "{{ vhost }}" || req.http.host == "www.{{ vhost }}") {
  {% endif %}
    set req.backend_hint = {{ value.backend }};
  }
{% endfor %}`
  - python: UndefinedError: "'varnish_vhosts' is undefined"
  - crinja: Crinja::UndefinedError: 'varnish_vhosts is undefined.\ntemplate: <string>:1:24 .. 1:44\n\n 1 | {% for vhost, value in varnish_vhosts.items() | list if varnish_vhosts is defined %}\n X |                        ^~~~~~~~~~~~~~~~~~~~'
- kind=for_block `{% for volume in gitlab_runner.docker_volumes | default([]) %}
      --docker-volumes "{{ volume }}"
      {% endfor %}`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:18 .. 1:47\n\n 1 | {% for volume in gitlab_runner.docker_volumes | default([]) %}\n X |                  ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |       --docker'
- kind=output `!contains(github.event_name, 'pull_request')`
  - python: TemplateSyntaxError: "unexpected char '!' at 3"
  - crinja: Crinja::TemplateSyntaxError: "Invalid operator `!`\ntemplate: <string>:1:4 .. 1:4\n\n 1 | {{ !contains(github.event_name, 'pull_request') }}\n X |    ^\n"
- kind=output `"  " * (section.split(".") | length - 1)`
  - python: UndefinedError: "'section' is undefined"
  - crinja: Crinja::UndefinedError: 'section is undefined.\ntemplate: <string>:1:12 .. 1:25\n\n 1 | {{ "  " * (section.split(".") | length - 1) }}\n X |            ^~~~~~~~~~~~~\n'
- kind=output `"  " * (section.split(".") | length)`
  - python: UndefinedError: "'section' is undefined"
  - crinja: Crinja::UndefinedError: 'section is undefined.\ntemplate: <string>:1:12 .. 1:25\n\n 1 | {{ "  " * (section.split(".") | length) }}\n X |            ^~~~~~~~~~~~~\n'
- kind=output `" \\" if not loop.last else ""`
  - python: UndefinedError: "'loop' is undefined"
  - crinja: Crinja::UndefinedError: 'loop is undefined.\ntemplate: <string>:1:17 .. 1:27\n\n 1 | {{ " \\\\" if not loop.last else "" }}\n X |                 ^~~~~~~~~~\n'
- kind=output `"~" * rule['id'] | length`
  - python: UndefinedError: "'rule' is undefined"
  - crinja: Crinja::UndefinedError: 'rule is undefined.\ntemplate: <string>:1:10 .. 1:19\n\n 1 | {{ "~" * rule[\'id\'] | length }}\n X |          ^~~~~~~~~\n'
- kind=output `$labels.device`
  - python: TemplateSyntaxError: "unexpected char '$' at 3"
  - crinja: Crinja::TemplateSyntaxError: 'Not implemented expression value `$`\ntemplate: <string>:1:4 .. 1:4\n\n 1 | {{ $labels.device }}\n X |    ^\n'
- kind=output `$labels.instance`
  - python: TemplateSyntaxError: "unexpected char '$' at 3"
  - crinja: Crinja::TemplateSyntaxError: 'Not implemented expression value `$`\ntemplate: <string>:1:4 .. 1:4\n\n 1 | {{ $labels.instance }}\n X |    ^\n'
- kind=output `$labels.job`
  - python: TemplateSyntaxError: "unexpected char '$' at 3"
  - crinja: Crinja::TemplateSyntaxError: 'Not implemented expression value `$`\ntemplate: <string>:1:4 .. 1:4\n\n 1 | {{ $labels.job }}\n X |    ^\n'
- kind=output `$value | humanizePercentage`
  - python: TemplateSyntaxError: "unexpected char '$' at 3"
  - crinja: Crinja::TemplateSyntaxError: 'Not implemented expression value `$`\ntemplate: <string>:1:4 .. 1:4\n\n 1 | {{ $value | humanizePercentage }}\n X |    ^\n'
- kind=output `'absent' if (gitlab_runner.executor | default('shell')) == 'shell' else 'present'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:40\n\n 1 | {{ 'absent' if (gitlab_runner.executor | default('shell')) == 'shell' else 'present' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'fedora' if ansible_facts.distribution == 'Fedora' else 'rhel' if ansible_facts.distribution == 'RedHat' else 'centos'`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:16 .. 1:43\n\n 1 | {{ 'fedora' if ansible_facts.distribution == 'Fedora' else 'rhel' if ansible_facts.distribution == 'RedHat' else 'centos' }}\n X |     "
- kind=output `'libselinux-python' if ansible_python['version']['major'] < 3 else 'python3-libselinux'`
  - python: UndefinedError: "'ansible_python' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_python is undefined.\ntemplate: <string>:1:27 .. 1:51\n\n 1 | {{ 'libselinux-python' if ansible_python['version']['major'] < 3 else 'python3-libselinux' }}\n X |                           ^~~~~~~~"
- kind=output `'pip3' if pip_package.startswith('python3') else 'pip'`
  - python: UndefinedError: "'pip_package' is undefined"
  - crinja: Crinja::UndefinedError: "pip_package is undefined.\ntemplate: <string>:1:14 .. 1:36\n\n 1 | {{ 'pip3' if pip_package.startswith('python3') else 'pip' }}\n X |              ^~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.autoscaler is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:42\n\n 1 | {{ 'present' if gitlab_runner.autoscaler is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.builds_dir is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:42\n\n 1 | {{ 'present' if gitlab_runner.builds_dir is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.cache_azure_account_key is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:55\n\n 1 | {{ 'present' if gitlab_runner.cache_azure_account_key is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.cache_azure_account_name is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:56\n\n 1 | {{ 'present' if gitlab_runner.cache_azure_account_name is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.cache_azure_container_name is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:58\n\n 1 | {{ 'present' if gitlab_runner.cache_azure_container_name is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.cache_azure_storage_domain is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:58\n\n 1 | {{ 'present' if gitlab_runner.cache_azure_storage_domain is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.cache_dir is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:41\n\n 1 | {{ 'present' if gitlab_runner.cache_dir is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.cache_gcs_access_id is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:51\n\n 1 | {{ 'present' if gitlab_runner.cache_gcs_access_id is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.cache_gcs_bucket_name is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:53\n\n 1 | {{ 'present' if gitlab_runner.cache_gcs_bucket_name is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.cache_gcs_credentials_file is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:58\n\n 1 | {{ 'present' if gitlab_runner.cache_gcs_credentials_file is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.cache_gcs_private_key is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:53\n\n 1 | {{ 'present' if gitlab_runner.cache_gcs_private_key is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.cache_path is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:42\n\n 1 | {{ 'present' if gitlab_runner.cache_path is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.cache_s3_access_key is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:51\n\n 1 | {{ 'present' if gitlab_runner.cache_s3_access_key is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.cache_s3_bucket_location is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:56\n\n 1 | {{ 'present' if gitlab_runner.cache_s3_bucket_location is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.cache_s3_bucket_name is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:52\n\n 1 | {{ 'present' if gitlab_runner.cache_s3_bucket_name is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.cache_s3_insecure is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:49\n\n 1 | {{ 'present' if gitlab_runner.cache_s3_insecure is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.cache_s3_secret_key is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:51\n\n 1 | {{ 'present' if gitlab_runner.cache_s3_secret_key is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.cache_s3_server_address is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:55\n\n 1 | {{ 'present' if gitlab_runner.cache_s3_server_address is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.cache_shared is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:44\n\n 1 | {{ 'present' if gitlab_runner.cache_shared is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.cache_type is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:42\n\n 1 | {{ 'present' if gitlab_runner.cache_type is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.custom_build_dir_enabled is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:56\n\n 1 | {{ 'present' if gitlab_runner.custom_build_dir_enabled is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.docker_allowed_pull_policies is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:60\n\n 1 | {{ 'present' if gitlab_runner.docker_allowed_pull_policies is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.docker_devices is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:46\n\n 1 | {{ 'present' if gitlab_runner.docker_devices is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_disable_cache is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:52\n\n 1 | {{ 'present' if gitlab_runner.docker_disable_cache is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.docker_dns is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:42\n\n 1 | {{ 'present' if gitlab_runner.docker_dns is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_dns_search is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:49\n\n 1 | {{ 'present' if gitlab_runner.docker_dns_search is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_helper_image is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:51\n\n 1 | {{ 'present' if gitlab_runner.docker_helper_image is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_hostname is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:47\n\n 1 | {{ 'present' if gitlab_runner.docker_hostname is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_image is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:44\n\n 1 | {{ 'present' if gitlab_runner.docker_image is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_network_mode is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:51\n\n 1 | {{ 'present' if gitlab_runner.docker_network_mode is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_privileged is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:49\n\n 1 | {{ 'present' if gitlab_runner.docker_privileged is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_pull_policy is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:50\n\n 1 | {{ 'present' if gitlab_runner.docker_pull_policy is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_services is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:47\n\n 1 | {{ 'present' if gitlab_runner.docker_services is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_services_devices is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:55\n\n 1 | {{ 'present' if gitlab_runner.docker_services_devices is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.docker_shm_size is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:47\n\n 1 | {{ 'present' if gitlab_runner.docker_shm_size is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_tlsverify is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:48\n\n 1 | {{ 'present' if gitlab_runner.docker_tlsverify is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_volumes is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:46\n\n 1 | {{ 'present' if gitlab_runner.docker_volumes is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.docker_wait_for_services_timeout is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:64\n\n 1 | {{ 'present' if gitlab_runner.docker_wait_for_services_timeout is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.feature_flags is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:45\n\n 1 | {{ 'present' if gitlab_runner.feature_flags is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.machine_IdleCount is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:49\n\n 1 | {{ 'present' if gitlab_runner.machine_IdleCount is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.machine_IdleCountMin is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:52\n\n 1 | {{ 'present' if gitlab_runner.machine_IdleCountMin is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.machine_IdleScaleFactor is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:55\n\n 1 | {{ 'present' if gitlab_runner.machine_IdleScaleFactor is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.machine_IdleTime is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:48\n\n 1 | {{ 'present' if gitlab_runner.machine_IdleTime is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.machine_MachineDriver is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:53\n\n 1 | {{ 'present' if gitlab_runner.machine_MachineDriver is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.machine_MachineName is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:51\n\n 1 | {{ 'present' if gitlab_runner.machine_MachineName is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.machine_MachineOptions is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:54\n\n 1 | {{ 'present' if gitlab_runner.machine_MachineOptions is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.machine_MaxBuilds is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:49\n\n 1 | {{ 'present' if gitlab_runner.machine_MaxBuilds is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.machine_MaxGrowthRate is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:53\n\n 1 | {{ 'present' if gitlab_runner.machine_MaxGrowthRate is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.machine_autoscaling is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:51\n\n 1 | {{ 'present' if gitlab_runner.machine_autoscaling is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.shell is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:37\n\n 1 | {{ 'present' if gitlab_runner.shell is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.ssh_host is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:40\n\n 1 | {{ 'present' if gitlab_runner.ssh_host is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.ssh_identity_file is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:49\n\n 1 | {{ 'present' if gitlab_runner.ssh_identity_file is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.ssh_password is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:44\n\n 1 | {{ 'present' if gitlab_runner.ssh_password is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.ssh_port is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:40\n\n 1 | {{ 'present' if gitlab_runner.ssh_port is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.ssh_user is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:40\n\n 1 | {{ 'present' if gitlab_runner.ssh_user is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.tls_cert_file is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:45\n\n 1 | {{ 'present' if gitlab_runner.tls_cert_file is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.tls_key_file is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:44\n\n 1 | {{ 'present' if gitlab_runner.tls_key_file is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'present' if gitlab_runner.virtualbox_base_folder is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:54\n\n 1 | {{ 'present' if gitlab_runner.virtualbox_base_folder is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.virtualbox_base_name is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:52\n\n 1 | {{ 'present' if gitlab_runner.virtualbox_base_name is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.virtualbox_base_snapshot is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:56\n\n 1 | {{ 'present' if gitlab_runner.virtualbox_base_snapshot is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if gitlab_runner.virtualbox_disable_snapshots is defined else 'absent'`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:17 .. 1:60\n\n 1 | {{ 'present' if gitlab_runner.virtualbox_disable_snapshots is defined else 'absent' }}\n X |                 ^~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'present' if item.version is defined else jenkins_plugins_state`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:17 .. 1:30\n\n 1 | {{ 'present' if item.version is defined else jenkins_plugins_state }}\n X |                 ^~~~~~~~~~~~~\n"
- kind=output `'root' if ansible_facts['os_family'] != 'Darwin' else 'wheel'`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:14 .. 1:39\n\n 1 | {{ 'root' if ansible_facts['os_family'] != 'Darwin' else 'wheel' }}\n X |              ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'syncconf:' in wireguard__register_subcommands.stdout`
  - python: UndefinedError: "'wireguard__register_subcommands' is undefined"
  - crinja: Crinja::UndefinedError: "wireguard__register_subcommands is undefined.\ntemplate: <string>:1:19 .. 1:57\n\n 1 | {{ 'syncconf:' in wireguard__register_subcommands.stdout }}\n X |                   ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `'true' if grafana_ldap.verbose_logging else 'false'`
  - python: UndefinedError: "'grafana_ldap' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_ldap is undefined.\ntemplate: <string>:1:14 .. 1:43\n\n 1 | {{ 'true' if grafana_ldap.verbose_logging else 'false' }}\n X |              ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `'ubuntu' if ansible_facts.distribution in ['Pop!_OS', 'Linux Mint'] else ansible_facts.distribution`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:16 .. 1:43\n\n 1 | {{ 'ubuntu' if ansible_facts.distribution in ['Pop!_OS', 'Linux Mint'] else ansible_facts.distribution }}\n X |                ^~~~~~~~"
- kind=output `'x' -`
  - python: TemplateSyntaxError: "unexpected 'end of print statement'"
  - crinja: Crinja::TemplateSyntaxError: "Unexpected EXPR_END\ntemplate: <string>:1:10 .. 1:13\n\n 1 | {{ 'x' - }}\n X |          ^~~\n"
- kind=output `'x'-`
  - python: TemplateSyntaxError: "unexpected 'end of print statement'"
  - crinja: Crinja::TemplateSyntaxError: "Unexpected EXPR_END\ntemplate: <string>:1:9 .. 1:12\n\n 1 | {{ 'x'- }}\n X |         ^~~\n"
- kind=output `('//' ~ alertmanager_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:54 .. 1:55\n\n 1 | {{ ('//' ~ alertmanager_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                      ^\n"
- kind=output `('//' ~ apache_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:57 .. 1:58\n\n 1 | {{ ('//' ~ apache_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                        "
- kind=output `('//' ~ bind_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:55 .. 1:56\n\n 1 | {{ ('//' ~ bind_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                       ^\n"
- kind=output `('//' ~ blackbox_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:59 .. 1:60\n\n 1 | {{ ('//' ~ blackbox_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                      "
- kind=output `('//' ~ chrony_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:57 .. 1:58\n\n 1 | {{ ('//' ~ chrony_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                        "
- kind=output `('//' ~ consul_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:57 .. 1:58\n\n 1 | {{ ('//' ~ consul_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                        "
- kind=output `('//' ~ fail2ban_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:59 .. 1:60\n\n 1 | {{ ('//' ~ fail2ban_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                      "
- kind=output `('//' ~ influxdb_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:59 .. 1:60\n\n 1 | {{ ('//' ~ influxdb_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                      "
- kind=output `('//' ~ ipmi_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:55 .. 1:56\n\n 1 | {{ ('//' ~ ipmi_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                       ^\n"
- kind=output `('//' ~ memcached_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:60 .. 1:61\n\n 1 | {{ ('//' ~ memcached_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                     "
- kind=output `('//' ~ mongodb_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:58 .. 1:59\n\n 1 | {{ ('//' ~ mongodb_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                       "
- kind=output `('//' ~ mysqld_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:57 .. 1:58\n\n 1 | {{ ('//' ~ mysqld_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                        "
- kind=output `('//' ~ nginx_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:56 .. 1:57\n\n 1 | {{ ('//' ~ nginx_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                        ^"
- kind=output `('//' ~ node_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:55 .. 1:56\n\n 1 | {{ ('//' ~ node_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                       ^\n"
- kind=output `('//' ~ nvidia_gpu_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:61 .. 1:62\n\n 1 | {{ ('//' ~ nvidia_gpu_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                    "
- kind=output `('//' ~ postgres_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:59 .. 1:60\n\n 1 | {{ ('//' ~ postgres_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                      "
- kind=output `('//' ~ process_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:58 .. 1:59\n\n 1 | {{ ('//' ~ process_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                       "
- kind=output `('//' ~ prometheus_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:52 .. 1:53\n\n 1 | {{ ('//' ~ prometheus_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                    ^\n"
- kind=output `('//' ~ pushgateway_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:53 .. 1:54\n\n 1 | {{ ('//' ~ pushgateway_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                     ^\n"
- kind=output `('//' ~ redis_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:56 .. 1:57\n\n 1 | {{ ('//' ~ redis_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                        ^"
- kind=output `('//' ~ smartctl_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:59 .. 1:60\n\n 1 | {{ ('//' ~ smartctl_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                      "
- kind=output `('//' ~ smokeping_prober_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:58 .. 1:59\n\n 1 | {{ ('//' ~ smokeping_prober_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                       "
- kind=output `('//' ~ snmp_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:55 .. 1:56\n\n 1 | {{ ('//' ~ snmp_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                       ^\n"
- kind=output `('//' ~ systemd_exporter_web_listen_address) | ansible.builtin.urlsplit('port')`
  - python: TemplateAssertionError: "No filter named 'ansible.builtin.urlsplit'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:58 .. 1:59\n\n 1 | {{ ('//' ~ systemd_exporter_web_listen_address) | ansible.builtin.urlsplit('port') }}\n X |                                                       "
- kind=output `('dnf-automatic-install.timer' in dnf_automatic_timers.stdout) | ternary('dnf-automatic-install.timer', 'dnf-automatic.timer')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: Crinja::UndefinedError: "dnf_automatic_timers is undefined.\ntemplate: <string>:1:38 .. 1:65\n\n 1 | {{ ('dnf-automatic-install.timer' in dnf_automatic_timers.stdout) | ternary('dnf-automatic-install.timer', 'dnf-automatic.timer"
- kind=output `('molecule-notest' not in ansible_skip_tags) | ternary(vault_plugins_enable,
         lookup('fileglob', 'tasks/plugins/*.yml', wantlist=true) | map('basename') | map('splitext') | map('first'))`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:2:10 .. 2:65\n\n 1 | {{ ('molecule-notest' not in ansible_skip_tags) | ternary(vault_plugins_enable,\n 2 |          lookup('fileglob', 'tasks/plugins/*.yml', wantlist=tru"
- kind=output `('python-apt' if ansible_facts['python_version'] is version('3', '<') else 'python3-apt') -`
  - python: TemplateSyntaxError: "unexpected 'end of print statement'"
  - crinja: Crinja::TemplateSyntaxError: "Unexpected EXPR_END\ntemplate: <string>:1:96 .. 1:99\n\n 1 | {{ ('python-apt' if ansible_facts['python_version'] is version('3', '<') else 'python3-apt') - }}\n X |                                        "
- kind=output `('python-apt' if python_version is version('3', '<') else 'python3-apt') -`
  - python: TemplateSyntaxError: "unexpected 'end of print statement'"
  - crinja: Crinja::TemplateSyntaxError: "Unexpected EXPR_END\ntemplate: <string>:1:79 .. 1:82\n\n 1 | {{ ('python-apt' if python_version is version('3', '<') else 'python3-apt') - }}\n X |                                                         "
- kind=output `(['python-apt', 'libcap2-bin'] if ansible_facts['python_version'] is version('3', '<') else ['python3-apt', 'libcap2-bin']) -`
  - python: TemplateSyntaxError: "unexpected 'end of print statement'"
  - crinja: Crinja::TemplateSyntaxError: "Unexpected EXPR_END\ntemplate: <string>:1:130 .. 1:133\n\n 1 | {{ (['python-apt', 'libcap2-bin'] if ansible_facts['python_version'] is version('3', '<') else ['python3-apt', 'libcap2-bin']) - }}\n X |    "
- kind=output `(ansible_facts['architecture'] == 'aarch64') | ternary('no', 'yes')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:5 .. 1:33\n\n 1 | {{ (ansible_facts['architecture'] == 'aarch64') | ternary('no', 'yes') }}\n X |     ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `(ansible_facts['architecture'] == 'ppc64le') | ternary(['ppc64'], ['b32', 'b64'])`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:5 .. 1:33\n\n 1 | {{ (ansible_facts['architecture'] == 'ppc64le') | ternary(['ppc64'], ['b32', 'b64']) }}\n X |     ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `(ansible_facts['mounts'] | selectattr('mount', 'equalto', '/') | map(attribute='size_total') | first * 0.25 / 1024 / 1024) | int`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:5 .. 1:27\n\n 1 | {{ (ansible_facts['mounts'] | selectattr('mount', 'equalto', '/') | map(attribute='size_total') | first * 0.25 / 1024 / 1024) | int }}\n"
- kind=output `(ansible_facts['os_family'] == 'Debian') | ternary('apparmor', 'selinux')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:5 .. 1:30\n\n 1 | {{ (ansible_facts['os_family'] == 'Debian') | ternary('apparmor', 'selinux') }}\n X |     ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `(ansible_facts['pkg_mgr'] == 'apt')
                              | ternary((['python-apt'] if ansible_facts['python_version'] is version('3', '<') else ['python3-apt']),
                              []) + ['freeipmi']`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:2:60 .. 2:90\n\n 1 | {{ (ansible_facts['pkg_mgr'] == 'apt')\n 2 |                               | ternary((['python-apt'] if ansible_facts['python_version']"
- kind=output `(hostvars[k3s_control_delegate].k3s_node_ip | split(','))[0] | ansible.utils.ipwrap`
  - python: TemplateAssertionError: "No filter named 'ansible.utils.ipwrap'."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected POINT\ntemplate: <string>:1:74 .. 1:75\n\n 1 | {{ (hostvars[k3s_control_delegate].k3s_node_ip | split(','))[0] | ansible.utils.ipwrap }}\n X |                                                   "
- kind=output `(k3s_get_subgid['content'] | b64decode).split('\n')
      | select('search', ansible_facts['user_id']) | first | default('UserNotFound:0:0')`
  - python: TemplateAssertionError: "No filter named 'b64decode'."
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:2:26 .. 2:50\n\n 1 | {{ (k3s_get_subgid['content'] | b64decode).split('\\n')\n 2 |       | select('search', ansible_facts['user_id']) | first | default('User"
- kind=output `(k3s_get_subuid['content'] | b64decode).split('\n')
      | select('search', ansible_facts['user_id']) | first | default('UserNotFound:0:0')`
  - python: TemplateAssertionError: "No filter named 'b64decode'."
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:2:26 .. 2:50\n\n 1 | {{ (k3s_get_subuid['content'] | b64decode).split('\\n')\n 2 |       | select('search', ansible_facts['user_id']) | first | default('User"
- kind=output `(k3s_hash_sum_raw.content.split('\n') |
      select('search', 'k3s' + k3s_arch_suffix) |
      reject('search', 'images') |
      first).split() | first`
  - python: UndefinedError: "'k3s_hash_sum_raw' is undefined"
  - crinja: Crinja::UndefinedError: "k3s_hash_sum_raw is undefined.\ntemplate: <string>:1:5 .. 1:29\n\n 1 | {{ (k3s_hash_sum_raw.content.split('\\n') |\n X |     ^~~~~~~~~~~~~~~~~~~~~~~~\n 2 |       select('search', 'k3s' + k3s_arch_suffix) |\n"
- kind=output `(k3s_runtime_config['private-registry'] | default('')) | dirname or omit`
  - python: TemplateAssertionError: "No filter named 'dirname'."
  - crinja: Crinja::UndefinedError: "k3s_runtime_config is undefined.\ntemplate: <string>:1:5 .. 1:42\n\n 1 | {{ (k3s_runtime_config['private-registry'] | default('')) | dirname or omit }}\n X |     ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `(lookup('url', 'https://api.github.com/repos/remilapeyre/vault-acme/releases', split_lines=false) |
                                from_json)[0].get('tag_name') | replace('v', '')`
  - python: TemplateAssertionError: "No filter named 'from_json'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "from_json" registered\ntemplate: <string>:1:5 .. 2:42\n\n 1 | {{ (lookup(\'url\', \'https://api.github.com/repos/remilapeyre/vault-acme/releases\', split_lines=false) |\n X |     ^\n 2 |  '
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _alertmanager_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:73 .. 1:73\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _alertmanager_repo }}\n X |                                                         "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _apache_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:76 .. 1:76\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _apache_exporter_repo }}\n X |                                                      "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _bind_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:74 .. 1:74\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _bind_exporter_repo }}\n X |                                                        "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _blackbox_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:78 .. 1:78\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _blackbox_exporter_repo }}\n X |                                                    "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _cadvisor_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:69 .. 1:69\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _cadvisor_repo }}\n X |                                                             "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _chrony_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:76 .. 1:76\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _chrony_exporter_repo }}\n X |                                                      "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _consul_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:76 .. 1:76\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _consul_exporter_repo }}\n X |                                                      "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _influxdb_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:78 .. 1:78\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _influxdb_exporter_repo }}\n X |                                                    "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _ipmi_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:74 .. 1:74\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _ipmi_exporter_repo }}\n X |                                                        "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _memcached_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:79 .. 1:79\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _memcached_exporter_repo }}\n X |                                                   "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _mongodb_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:77 .. 1:77\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _mongodb_exporter_repo }}\n X |                                                     "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _mysqld_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:76 .. 1:76\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _mysqld_exporter_repo }}\n X |                                                      "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _nginx_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:75 .. 1:75\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _nginx_exporter_repo }}\n X |                                                       "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _node_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:74 .. 1:74\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _node_exporter_repo }}\n X |                                                        "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _nvidia_gpu_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:80 .. 1:80\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _nvidia_gpu_exporter_repo }}\n X |                                                  "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _postgres_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:78 .. 1:78\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _postgres_exporter_repo }}\n X |                                                    "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _process_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:77 .. 1:77\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _process_exporter_repo }}\n X |                                                     "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _prometheus_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:71 .. 1:71\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _prometheus_repo }}\n X |                                                           "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _pushgateway_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:72 .. 1:72\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _pushgateway_repo }}\n X |                                                          "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _redis_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:75 .. 1:75\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _redis_exporter_repo }}\n X |                                                       "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _smartctl_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:78 .. 1:78\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _smartctl_exporter_repo }}\n X |                                                    "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _smokeping_prober_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:77 .. 1:77\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _smokeping_prober_repo }}\n X |                                                     "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _snmp_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:74 .. 1:74\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _snmp_exporter_repo }}\n X |                                                        "
- kind=output `(lookup('url', 'https://api.github.com/repos/{{ _systemd_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:77 .. 1:77\n\n 1 | {{ (lookup('url', 'https://api.github.com/repos/{{ _systemd_exporter_repo }}\n X |                                                     "
- kind=output `(lookup('url', 'https://gitlab.com/api/v4/projects/{{ _fail2ban_exporter_repo`
  - python: TemplateSyntaxError: 'unexpected char "\'" at 18'
  - crinja: Crinja::TemplateSyntaxError: "Unterminated string literal\ntemplate: <string>:1:84 .. 1:84\n\n 1 | {{ (lookup('url', 'https://gitlab.com/api/v4/projects/{{ _fail2ban_exporter_repo }}\n X |                                              "
- kind=output `(lookup('url', vault_checksum_file_url, wantlist=true) | select('match', '.*' + (vault_pkg | regex_escape()) + '$') | first).split()[0]`
  - python: TemplateAssertionError: "No filter named 'regex_escape'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "regex_escape" registered\ntemplate: <string>:1:85 .. 1:111\n\n 1 | {{ (lookup(\'url\', vault_checksum_file_url, wantlist=true) | select(\'match\', \'.*\' + (vault_pkg | regex_escape()) + \''
- kind=output `(lookup('url', vault_checksum_file_url, wantlist=true) | select('match', '.*' + vault_pkg + '$') | first).split()[0]`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:5 .. 1:57\n\n 1 | {{ (lookup('url', vault_checksum_file_url, wantlist=true) | select('match', '.*' + vault_pkg + '$') | first).split()[0] }}\n X |     ^~~~~~~~~~~~~~~~~"
- kind=output `(lookup('url', vault_plugin_acme_release_url ~ '/vault-acme_SHA256SUMS',
                              wantlist=true) | select('match', '.*' + vault_plugin_acme_zip + '$') | first).split()[0]`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:5 .. 2:44\n\n 1 | {{ (lookup('url', vault_plugin_acme_release_url ~ '/vault-acme_SHA256SUMS',\n X |     ^\n 2 |                               wantlist=true) | select('ma"
- kind=output `(postgresql_global_config_options | items2dict(key_name='option', value_name='value')).log_directory`
  - python: TemplateAssertionError: "No filter named 'items2dict'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "items2dict" registered\ntemplate: <string>:1:5 .. 1:89\n\n 1 | {{ (postgresql_global_config_options | items2dict(key_name=\'option\', value_name=\'value\')).log_directory }}\n X |     ^~~'
- kind=output `(runner_config_file['content'] | b64decode).split('[[runners]]')[0]`
  - python: TemplateAssertionError: "No filter named 'b64decode'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "b64decode" registered\ntemplate: <string>:1:5 .. 1:46\n\n 1 | {{ (runner_config_file[\'content\'] | b64decode).split(\'[[runners]]\')[0] }}\n X |     ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=output `(runner_config_file['content'] | b64decode).split('[[runners]]')[1:]`
  - python: TemplateAssertionError: "No filter named 'b64decode'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "b64decode" registered\ntemplate: <string>:1:5 .. 1:46\n\n 1 | {{ (runner_config_file[\'content\'] | b64decode).split(\'[[runners]]\')[1:] }}\n X |     ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=output `(runner_config_file['content'] | b64decode).split('[[runners]]\n')`
  - python: TemplateAssertionError: "No filter named 'b64decode'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "b64decode" registered\ntemplate: <string>:1:5 .. 1:46\n\n 1 | {{ (runner_config_file[\'content\'] | b64decode).split(\'[[runners]]\\n\') }}\n X |     ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=output `- 'x'`
  - python: TypeError: "bad operand type for unary -: 'str'"
  - crinja: Crinja::Arguments::Error: "Operators needs to be numeric\ntemplate: <string>:1:4 .. 1:9\n\n 1 | {{ - 'x' }}\n X |    ^~~~~\n (called: operator[-])"
- kind=output `.Comm`
  - python: TemplateSyntaxError: "unexpected '.'"
  - crinja: Crinja::TemplateSyntaxError: 'Unexpected POINT\ntemplate: <string>:1:4 .. 1:5\n\n 1 | {{ .Comm }}\n X |    ^\n'
- kind=output `['auth', 'password'] | product([pam_auth_file, pam_password_file]) | list`
  - python: TemplateAssertionError: "No filter named 'product'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "product" registered\ntemplate: <string>:1:4 .. 1:69\n\n 1 | {{ [\'auth\', \'password\'] | product([pam_auth_file, pam_password_file]) | list }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=output `['libselinux-python', 'policycoreutils-python']
           if ansible_facts['python_version'] is version('3', '<') else
           ['python3-libselinux', 'python3-policycoreutils']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:2:15 .. 2:45\n\n 1 | {{ ['libselinux-python', 'policycoreutils-python']\n 2 |            if ansible_facts['python_version'] is version('3', '<') else\n X |  "
- kind=output `[_common_web_listen_address] |\n  flatten |\n  reject('match', '.+:\\\\d+$') |\n  list |\n  length`
  - python: TemplateSyntaxError: "unexpected char '\\\\' at 33"
  - crinja: Crinja::TemplateSyntaxError: "Not implemented expression value `\\`\ntemplate: <string>:1:34 .. 1:34\n\n 1 | {{ [_common_web_listen_address] |\\n  flatten |\\n  reject('match', '.+:\\\\\\\\d+$') |\\n  list |\\n  length }}\n X |                "
- kind=output `[_common_web_listen_address] |\n  flatten |\n  reject('match', '.+:\\d+$') |\n  list |\n  length`
  - python: TemplateSyntaxError: "unexpected char '\\\\' at 33"
  - crinja: Crinja::TemplateSyntaxError: "Not implemented expression value `\\`\ntemplate: <string>:1:34 .. 1:34\n\n 1 | {{ [_common_web_listen_address] |\\n  flatten |\\n  reject('match', '.+:\\\\d+$') |\\n  list |\\n  length }}\n X |                  "
- kind=output `[x] | \n reject('match', '.+:\\\\d+$') | list | length`
  - python: TemplateSyntaxError: "unexpected char '\\\\' at 9"
  - crinja: Crinja::TemplateSyntaxError: "Not implemented expression value `\\`\ntemplate: <string>:1:10 .. 1:10\n\n 1 | {{ [x] | \\n reject('match', '.+:\\\\\\\\d+$') | list | length }}\n X |          ^\n"
- kind=output `[x] | flatten |\nreject('match', '.+:\\\\d+$') | list | length`
  - python: TemplateSyntaxError: "unexpected char '\\\\' at 18"
  - crinja: Crinja::TemplateSyntaxError: "Not implemented expression value `\\`\ntemplate: <string>:1:19 .. 1:19\n\n 1 | {{ [x] | flatten |\\nreject('match', '.+:\\\\\\\\d+$') | list | length }}\n X |                   ^\n"
- kind=output `[x] |\nreject('match', '.+:\\\\d+$') | list | length`
  - python: TemplateSyntaxError: "unexpected char '\\\\' at 8"
  - crinja: Crinja::TemplateSyntaxError: "Not implemented expression value `\\`\ntemplate: <string>:1:9 .. 1:9\n\n 1 | {{ [x] |\\nreject('match', '.+:\\\\\\\\d+$') | list | length }}\n X |         ^\n"
- kind=output `__systemd_version.stdout_lines[0].split(' ')[-1]`
  - python: UndefinedError: "'__systemd_version' is undefined"
  - crinja: Crinja::UndefinedError: "__systemd_version is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ __systemd_version.stdout_lines[0].split(' ')[-1] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `__vault_plugin_acme_sha256sum.stat.checksum`
  - python: UndefinedError: "'__vault_plugin_acme_sha256sum' is undefined"
  - crinja: Crinja::UndefinedError: '__vault_plugin_acme_sha256sum is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ __vault_plugin_acme_sha256sum.stat.checksum }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `__vault_plugin_acme_zip_dir.path`
  - python: UndefinedError: "'__vault_plugin_acme_zip_dir' is undefined"
  - crinja: Crinja::UndefinedError: '__vault_plugin_acme_zip_dir is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ __vault_plugin_acme_zip_dir.path }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `__vault_plugin_acme_zip_file.dest`
  - python: UndefinedError: "'__vault_plugin_acme_zip_file' is undefined"
  - crinja: Crinja::UndefinedError: '__vault_plugin_acme_zip_file is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ __vault_plugin_acme_zip_file.dest }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `_apache_version.stdout.split()[2].split('/')[1]`
  - python: UndefinedError: "'_apache_version' is undefined"
  - crinja: Crinja::UndefinedError: "_apache_version is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ _apache_version.stdout.split()[2].split('/')[1] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `_bootstrap_install[bootstrap_distribution ~'_'~ bootstrap_distribution_major_version]|default(
                    _bootstrap_install[bootstrap_distribution] )|default(
                    _bootstrap_install[bootstrap_os_family] )`
  - python: UndefinedError: "'_bootstrap_install' is undefined"
  - crinja: Crinja::UndefinedError: "_bootstrap_install is undefined.\ntemplate: <string>:3:21 .. 3:61\n\n 1 | {{ _bootstrap_install[bootstrap_distribution ~'_'~ bootstrap_distribution_major_version]|default(\n 2 |                     _boots"
- kind=output `_bootstrap_packages[ansible_distribution ~'_'~ ansible_distribution_major_version]|default(
                           _bootstrap_packages[ansible_distribution] )|default(
                           _bootstrap_packages[ansible_os_family] )`
  - python: UndefinedError: "'_bootstrap_packages' is undefined"
  - crinja: Crinja::UndefinedError: "_bootstrap_packages is undefined.\ntemplate: <string>:3:28 .. 3:67\n\n 1 | {{ _bootstrap_packages[ansible_distribution ~'_'~ ansible_distribution_major_version]|default(\n 2 |                            _"
- kind=output `_bootstrap_packages[bootstrap_distribution ~'_'~ bootstrap_distribution_major_version]|default(
                     _bootstrap_packages[bootstrap_distribution] )|default(
                     _bootstrap_packages[bootstrap_os_family] )`
  - python: UndefinedError: "'_bootstrap_packages' is undefined"
  - crinja: Crinja::UndefinedError: "_bootstrap_packages is undefined.\ntemplate: <string>:3:22 .. 3:63\n\n 1 | {{ _bootstrap_packages[bootstrap_distribution ~'_'~ bootstrap_distribution_major_version]|default(\n 2 |                      _bo"
- kind=output `_common_binary_url | urlsplit('path') | basename`
  - python: TemplateAssertionError: "No filter named 'basename'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "urlsplit" registered\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ _common_binary_url | urlsplit(\'path\') | basename }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `_core_dependencies_specific_packages[ansible_distribution ~ '-' ~ ansible_distribution_major_version] | default(_core_dependencies_specific_packages[ansible_os_family ~ '-' ~ ansible_distribution_major_version] | default(_core_dependencies_specific_packages[ansible_os_family] ))`
  - python: UndefinedError: "'_core_dependencies_specific_packages' is undefined"
  - crinja: Crinja::UndefinedError: "_core_dependencies_specific_packages is undefined.\ntemplate: <string>:1:225 .. 1:281\n\n 1 | {{ _core_dependencies_specific_packages[ansible_distribution ~ '-' ~ ansible_distribution_major_version] | de"
- kind=output `_dashboards_copied | json_query('results[*].dest') | default([])`
  - python: TemplateAssertionError: "No filter named 'json_query'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "json_query" registered\ntemplate: <string>:1:4 .. 1:53\n\n 1 | {{ _dashboards_copied | json_query(\'results[*].dest\') | default([]) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=output `_dashboards_present | json_query('files[*].path') | default([])`
  - python: TemplateAssertionError: "No filter named 'json_query'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "json_query" registered\ntemplate: <string>:1:4 .. 1:52\n\n 1 | {{ _dashboards_present | json_query(\'files[*].path\') | default([]) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=output `_docker_ce_arch[ansible_architecture] | default(_docker_ce_arch['default'])`
  - python: UndefinedError: "'_docker_ce_arch' is undefined"
  - crinja: Crinja::UndefinedError: "_docker_ce_arch is undefined.\ntemplate: <string>:1:52 .. 1:78\n\n 1 | {{ _docker_ce_arch[ansible_architecture] | default(_docker_ce_arch['default']) }}\n X |                                              "
- kind=output `_docker_ce_dist[ansible_distribution] | default(_docker_ce_dist['default'])`
  - python: UndefinedError: "'_docker_ce_dist' is undefined"
  - crinja: Crinja::UndefinedError: "_docker_ce_dist is undefined.\ntemplate: <string>:1:52 .. 1:78\n\n 1 | {{ _docker_ce_dist[ansible_distribution] | default(_docker_ce_dist['default']) }}\n X |                                              "
- kind=output `_docker_ce_requirements[ansible_os_family ~ '-' ~ ansible_distribution_major_version] | default(_docker_ce_requirements['default'] )`
  - python: UndefinedError: "'_docker_ce_requirements' is undefined"
  - crinja: Crinja::UndefinedError: "_docker_ce_requirements is undefined.\ntemplate: <string>:1:100 .. 1:135\n\n 1 | {{ _docker_ce_requirements[ansible_os_family ~ '-' ~ ansible_distribution_major_version] | default(_docker_ce_requirements"
- kind=output `_epel_next[ansible_distribution_release] | default(_epel_next['default'])`
  - python: UndefinedError: "'_epel_next' is undefined"
  - crinja: Crinja::UndefinedError: "_epel_next is undefined.\ntemplate: <string>:1:55 .. 1:76\n\n 1 | {{ _epel_next[ansible_distribution_release] | default(_epel_next['default']) }}\n X |                                                     "
- kind=output `_epel_version[ansible_distribution ~ '-' ~ ansible_distribution_major_version] | default(_epel_version['default'] )`
  - python: UndefinedError: "'_epel_version' is undefined"
  - crinja: Crinja::UndefinedError: "_epel_version is undefined.\ntemplate: <string>:1:93 .. 1:118\n\n 1 | {{ _epel_version[ansible_distribution ~ '-' ~ ansible_distribution_major_version] | default(_epel_version['default'] ) }}\n X |       "
- kind=output `_fail2ban_version_raw.stdout | regex_search('([0-9]+\\.[0-9]+\\.[0-9]+)')`
  - python: TemplateAssertionError: "No filter named 'regex_search'."
  - crinja: Crinja::UndefinedError: "_fail2ban_version_raw is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ _fail2ban_version_raw.stdout | regex_search('([0-9]+\\\\.[0-9]+\\\\.[0-9]+)') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `_github_release.json.tag_name
      | regex_replace('^v?([0-9\\.]+)$', '\\1')`
  - python: TemplateAssertionError: "No filter named 'regex_replace'."
  - crinja: Crinja::UndefinedError: "_github_release is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ _github_release.json.tag_name\n X |    ^~~~~~~~~~~~~~~~~~~~\n 2 |       | regex_replace('^v?([0-9\\\\.]+)$', '\\\\1') }}\n"
- kind=output `_httpd_binary[ansible_os_family] | default(_httpd_binary['default'])`
  - python: UndefinedError: "'_httpd_binary' is undefined"
  - crinja: Crinja::UndefinedError: "_httpd_binary is undefined.\ntemplate: <string>:1:47 .. 1:71\n\n 1 | {{ _httpd_binary[ansible_os_family] | default(_httpd_binary['default']) }}\n X |                                               ^~~~~~~~"
- kind=output `_httpd_config_dest[ansible_os_family]`
  - python: UndefinedError: "'_httpd_config_dest' is undefined"
  - crinja: Crinja::UndefinedError: '_httpd_config_dest is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ _httpd_config_dest[ansible_os_family] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `_httpd_config_directory[ansible_os_family] | default(_httpd_config_directory['default'])`
  - python: UndefinedError: "'_httpd_config_directory' is undefined"
  - crinja: Crinja::UndefinedError: "_httpd_config_directory is undefined.\ntemplate: <string>:1:57 .. 1:91\n\n 1 | {{ _httpd_config_directory[ansible_os_family] | default(_httpd_config_directory['default']) }}\n X |                         "
- kind=output `_httpd_config_src[ansible_os_family]`
  - python: UndefinedError: "'_httpd_config_src' is undefined"
  - crinja: Crinja::UndefinedError: '_httpd_config_src is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ _httpd_config_src[ansible_os_family] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `_httpd_data_directory[ansible_os_family] | default(_httpd_data_directory['default'])`
  - python: UndefinedError: "'_httpd_data_directory' is undefined"
  - crinja: Crinja::UndefinedError: "_httpd_data_directory is undefined.\ntemplate: <string>:1:55 .. 1:87\n\n 1 | {{ _httpd_data_directory[ansible_os_family] | default(_httpd_data_directory['default']) }}\n X |                               "
- kind=output `_httpd_modules_path[ansible_os_family] | default(_httpd_modules_path['default'])`
  - python: UndefinedError: "'_httpd_modules_path' is undefined"
  - crinja: Crinja::UndefinedError: "_httpd_modules_path is undefined.\ntemplate: <string>:1:53 .. 1:83\n\n 1 | {{ _httpd_modules_path[ansible_os_family] | default(_httpd_modules_path['default']) }}\n X |                                     "
- kind=output `_httpd_openssl_crt_directory[ansible_os_family] | default(_httpd_openssl_crt_directory['default'])`
  - python: UndefinedError: "'_httpd_openssl_crt_directory' is undefined"
  - crinja: Crinja::UndefinedError: "_httpd_openssl_crt_directory is undefined.\ntemplate: <string>:1:62 .. 1:101\n\n 1 | {{ _httpd_openssl_crt_directory[ansible_os_family] | default(_httpd_openssl_crt_directory['default']) }}\n X |         "
- kind=output `_httpd_openssl_key_directory[ansible_os_family] | default(_httpd_openssl_key_directory['default'])`
  - python: UndefinedError: "'_httpd_openssl_key_directory' is undefined"
  - crinja: Crinja::UndefinedError: "_httpd_openssl_key_directory is undefined.\ntemplate: <string>:1:62 .. 1:101\n\n 1 | {{ _httpd_openssl_key_directory[ansible_os_family] | default(_httpd_openssl_key_directory['default']) }}\n X |         "
- kind=output `_httpd_ports_conf[ansible_os_family]`
  - python: UndefinedError: "'_httpd_ports_conf' is undefined"
  - crinja: Crinja::UndefinedError: '_httpd_ports_conf is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ _httpd_ports_conf[ansible_os_family] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `_httpd_server_root[ansible_os_family] | default(_httpd_server_root['default'])`
  - python: UndefinedError: "'_httpd_server_root' is undefined"
  - crinja: Crinja::UndefinedError: "_httpd_server_root is undefined.\ntemplate: <string>:1:52 .. 1:81\n\n 1 | {{ _httpd_server_root[ansible_os_family] | default(_httpd_server_root['default']) }}\n X |                                        "
- kind=output `_httpd_service[ansible_os_family] | default(_httpd_service['default'])`
  - python: UndefinedError: "'_httpd_service' is undefined"
  - crinja: Crinja::UndefinedError: "_httpd_service is undefined.\ntemplate: <string>:1:48 .. 1:73\n\n 1 | {{ _httpd_service[ansible_os_family] | default(_httpd_service['default']) }}\n X |                                                ^~~~"
- kind=output `_httpd_ssl_packages[ansible_os_family] | default(_httpd_ssl_packages['default'])`
  - python: UndefinedError: "'_httpd_ssl_packages' is undefined"
  - crinja: Crinja::UndefinedError: "_httpd_ssl_packages is undefined.\ntemplate: <string>:1:53 .. 1:83\n\n 1 | {{ _httpd_ssl_packages[ansible_os_family] | default(_httpd_ssl_packages['default']) }}\n X |                                     "
- kind=output `_httpd_vhosts_directory[ansible_os_family] | default(_httpd_vhosts_directory['default'])`
  - python: UndefinedError: "'_httpd_vhosts_directory' is undefined"
  - crinja: Crinja::UndefinedError: "_httpd_vhosts_directory is undefined.\ntemplate: <string>:1:57 .. 1:91\n\n 1 | {{ _httpd_vhosts_directory[ansible_os_family] | default(_httpd_vhosts_directory['default']) }}\n X |                         "
- kind=output `_latest_release.json.tag_name[1:]`
  - python: UndefinedError: "'_latest_release' is undefined"
  - crinja: Crinja::UndefinedError: '_latest_release is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ _latest_release.json.tag_name[1:] }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `_mysql_configuration_destination[ansible_os_family] | default(_mysql_configuration_destination['default'])`
  - python: UndefinedError: "'_mysql_configuration_destination' is undefined"
  - crinja: Crinja::UndefinedError: "_mysql_configuration_destination is undefined.\ntemplate: <string>:1:66 .. 1:109\n\n 1 | {{ _mysql_configuration_destination[ansible_os_family] | default(_mysql_configuration_destination['default']) }}\n "
- kind=output `_mysql_initialize_command[ansible_os_family]`
  - python: UndefinedError: "'_mysql_initialize_command' is undefined"
  - crinja: Crinja::UndefinedError: '_mysql_initialize_command is undefined.\ntemplate: <string>:1:4 .. 1:48\n\n 1 | {{ _mysql_initialize_command[ansible_os_family] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `_mysql_name[ansible_os_family ~ '-' ~ ansible_distribution_major_version] | default(_mysql_name['default'] )`
  - python: UndefinedError: "'_mysql_name' is undefined"
  - crinja: Crinja::UndefinedError: "_mysql_name is undefined.\ntemplate: <string>:1:88 .. 1:111\n\n 1 | {{ _mysql_name[ansible_os_family ~ '-' ~ ansible_distribution_major_version] | default(_mysql_name['default'] ) }}\n X |                "
- kind=output `_mysql_packages[ansible_os_family ~ '-' ~ ansible_distribution_major_version] | default(_mysql_packages[ansible_os_family] | default(_mysql_packages['default'] ))`
  - python: UndefinedError: "'_mysql_packages' is undefined"
  - crinja: Crinja::UndefinedError: "_mysql_packages is undefined.\ntemplate: <string>:1:137 .. 1:164\n\n 1 | {{ _mysql_packages[ansible_os_family ~ '-' ~ ansible_distribution_major_version] | default(_mysql_packages[ansible_os_family] | de"
- kind=output `_mysql_service[ansible_os_family][ansible_distribution_major_version] | default(_mysql_service['default'])`
  - python: UndefinedError: "'_mysql_service' is undefined"
  - crinja: Crinja::UndefinedError: "_mysql_service is undefined.\ntemplate: <string>:1:84 .. 1:109\n\n 1 | {{ _mysql_service[ansible_os_family][ansible_distribution_major_version] | default(_mysql_service['default']) }}\n X |               "
- kind=output `_mysql_socket[ansible_os_family] | default(_mysql_socket['default'])`
  - python: UndefinedError: "'_mysql_socket' is undefined"
  - crinja: Crinja::UndefinedError: "_mysql_socket is undefined.\ntemplate: <string>:1:47 .. 1:71\n\n 1 | {{ _mysql_socket[ansible_os_family] | default(_mysql_socket['default']) }}\n X |                                               ^~~~~~~~"
- kind=output `_nginx_user[ansible_os_family] | default(_nginx_user['default'])`
  - python: UndefinedError: "'_nginx_user' is undefined"
  - crinja: Crinja::UndefinedError: "_nginx_user is undefined.\ntemplate: <string>:1:45 .. 1:67\n\n 1 | {{ _nginx_user[ansible_os_family] | default(_nginx_user['default']) }}\n X |                                             ^~~~~~~~~~~~~~~~"
- kind=output `_phpmyadmin_httpd_group[ansible_os_family] | default(_phpmyadmin_httpd_group['default'])`
  - python: UndefinedError: "'_phpmyadmin_httpd_group' is undefined"
  - crinja: Crinja::UndefinedError: "_phpmyadmin_httpd_group is undefined.\ntemplate: <string>:1:57 .. 1:91\n\n 1 | {{ _phpmyadmin_httpd_group[ansible_os_family] | default(_phpmyadmin_httpd_group['default']) }}\n X |                         "
- kind=output `_phpmyadmin_httpd_user[ansible_os_family] | default(_phpmyadmin_httpd_user['default'])`
  - python: UndefinedError: "'_phpmyadmin_httpd_user' is undefined"
  - crinja: Crinja::UndefinedError: "_phpmyadmin_httpd_user is undefined.\ntemplate: <string>:1:56 .. 1:89\n\n 1 | {{ _phpmyadmin_httpd_user[ansible_os_family] | default(_phpmyadmin_httpd_user['default']) }}\n X |                            "
- kind=output `_phpmyadmin_requirements[ansible_os_family ~ '-' ~ ansible_distribution_major_version] | default(_phpmyadmin_requirements[ansible_os_family] | default([]))`
  - python: UndefinedError: "'_phpmyadmin_requirements' is undefined"
  - crinja: Crinja::UndefinedError: "_phpmyadmin_requirements is undefined.\ntemplate: <string>:1:101 .. 1:143\n\n 1 | {{ _phpmyadmin_requirements[ansible_os_family ~ '-' ~ ansible_distribution_major_version] | default(_phpmyadmin_requireme"
- kind=output `_selinux_policy[ansible_os_family] | default(_selinux_policy['default'])`
  - python: UndefinedError: "'_selinux_policy' is undefined"
  - crinja: Crinja::UndefinedError: "_selinux_policy is undefined.\ntemplate: <string>:1:49 .. 1:75\n\n 1 | {{ _selinux_policy[ansible_os_family] | default(_selinux_policy['default']) }}\n X |                                                 "
- kind=output `_selinux_requirements[ansible_distribution ~ '-' ~ ansible_distribution_major_version] | default (_selinux_requirements[ansible_os_family ~ '-' ~ ansible_distribution_major_version] | default(_selinux_requirements[ansible_os_family] | default(_selinux_requirements['default'] )))`
  - python: UndefinedError: "'_selinux_requirements' is undefined"
  - crinja: Crinja::UndefinedError: "_selinux_requirements is undefined.\ntemplate: <string>:1:247 .. 1:280\n\n 1 | {{ _selinux_requirements[ansible_distribution ~ '-' ~ ansible_distribution_major_version] | default (_selinux_requirements[a"
- kind=output `_subscription_manager_available.stdout`
  - python: UndefinedError: "'_subscription_manager_available' is undefined"
  - crinja: Crinja::UndefinedError: '_subscription_manager_available is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ _subscription_manager_available.stdout }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `_tmp_dashboards.path`
  - python: UndefinedError: "'_tmp_dashboards' is undefined"
  - crinja: Crinja::UndefinedError: '_tmp_dashboards is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ _tmp_dashboards.path }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `_users_requirements[ansible_facts['os_family']] | default(_users_requirements['default'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "_users_requirements is undefined.\ntemplate: <string>:1:62 .. 1:92\n\n 1 | {{ _users_requirements[ansible_facts['os_family']] | default(_users_requirements['default']) }}\n X |                            "
- kind=output `_users_sudo_includedir[ansible_facts['os_family']][ansible_facts['distribution_release']] | default(_users_sudo_includedir[ansible_facts['os_family']][ansible_facts['distribution_major_version']] | default(_users_sudo_includedir['default']))`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "_users_sudo_includedir is undefined.\ntemplate: <string>:1:210 .. 1:243\n\n 1 | {{ _users_sudo_includedir[ansible_facts['os_family']][ansible_facts['distribution_release']] | default(_users_sudo_included"
- kind=output `_vault_repository_url | urlsplit('netloc')`
  - python: TemplateAssertionError: "No filter named 'urlsplit'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "urlsplit" registered\ntemplate: <string>:1:4 .. 1:46\n\n 1 | {{ _vault_repository_url | urlsplit(\'netloc\') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `_vault_repository_url | urlsplit('scheme')`
  - python: TemplateAssertionError: "No filter named 'urlsplit'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "urlsplit" registered\ntemplate: <string>:1:4 .. 1:46\n\n 1 | {{ _vault_repository_url | urlsplit(\'scheme\') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `_zabbix_agent_conf_d_directory[ansible_distribution] | default(_zabbix_agent_conf_d_directory['default'])`
  - python: UndefinedError: "'_zabbix_agent_conf_d_directory' is undefined"
  - crinja: Crinja::UndefinedError: "_zabbix_agent_conf_d_directory is undefined.\ntemplate: <string>:1:67 .. 1:108\n\n 1 | {{ _zabbix_agent_conf_d_directory[ansible_distribution] | default(_zabbix_agent_conf_d_directory['default']) }}\n X |"
- kind=output `_zabbix_agent_conf_dest[ansible_distribution] | default(_zabbix_agent_conf_dest['default'])`
  - python: UndefinedError: "'_zabbix_agent_conf_dest' is undefined"
  - crinja: Crinja::UndefinedError: "_zabbix_agent_conf_dest is undefined.\ntemplate: <string>:1:60 .. 1:94\n\n 1 | {{ _zabbix_agent_conf_dest[ansible_distribution] | default(_zabbix_agent_conf_dest['default']) }}\n X |                      "
- kind=output `_zabbix_repository_package[ansible_distribution] | default(_zabbix_repository_package[ansible_os_family])`
  - python: UndefinedError: "'_zabbix_repository_package' is undefined"
  - crinja: Crinja::UndefinedError: '_zabbix_repository_package is undefined.\ntemplate: <string>:1:63 .. 1:108\n\n 1 | {{ _zabbix_repository_package[ansible_distribution] | default(_zabbix_repository_package[ansible_os_family]) }}\n X |    '
- kind=output `_zabbix_server_requirements[ansible_os_family ~ '-' ~ ansible_distribution_major_version] | default (_zabbix_server_requirements[ansible_os_family] )`
  - python: UndefinedError: "'_zabbix_server_requirements' is undefined"
  - crinja: Crinja::UndefinedError: "_zabbix_server_requirements is undefined.\ntemplate: <string>:1:105 .. 1:152\n\n 1 | {{ _zabbix_server_requirements[ansible_os_family ~ '-' ~ ansible_distribution_major_version] | default (_zabbix_server"
- kind=output `adminpasswordfile['stdout'] | default(jenkins_admin_password)`
  - python: UndefinedError: "'adminpasswordfile' is undefined"
  - crinja: Crinja::UndefinedError: "adminpasswordfile is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ adminpasswordfile['stdout'] | default(jenkins_admin_password) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `alertmanager_hipchat_api_url | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ alertmanager_hipchat_api_url | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_hipchat_auth_token | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ alertmanager_hipchat_auth_token | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_opsgenie_api_key | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ alertmanager_opsgenie_api_key | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_opsgenie_api_url | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ alertmanager_opsgenie_api_url | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_pagerduty_url | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ alertmanager_pagerduty_url | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_resolve_timeout | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ alertmanager_resolve_timeout | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_slack_api_url | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ alertmanager_slack_api_url | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_victorops_api_key | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ alertmanager_victorops_api_key | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_victorops_api_url | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ alertmanager_victorops_api_url | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_web_config.basic_auth_users`
  - python: UndefinedError: "'alertmanager_web_config' is undefined"
  - crinja: Crinja::UndefinedError: 'alertmanager_web_config is undefined.\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ alertmanager_web_config.basic_auth_users }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_web_config.http_server_config`
  - python: UndefinedError: "'alertmanager_web_config' is undefined"
  - crinja: Crinja::UndefinedError: 'alertmanager_web_config is undefined.\ntemplate: <string>:1:4 .. 1:46\n\n 1 | {{ alertmanager_web_config.http_server_config }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_web_config.tls_server_config`
  - python: UndefinedError: "'alertmanager_web_config' is undefined"
  - crinja: Crinja::UndefinedError: 'alertmanager_web_config is undefined.\ntemplate: <string>:1:4 .. 1:45\n\n 1 | {{ alertmanager_web_config.tls_server_config }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_wechat_corp_id | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ alertmanager_wechat_corp_id | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_wechat_secret | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ alertmanager_wechat_secret | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `alertmanager_wechat_url | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ alertmanager_wechat_url | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `all_zypper_repositories.stdout_lines | default([])`
  - python: UndefinedError: "'all_zypper_repositories' is undefined"
  - crinja: Crinja::UndefinedError: 'all_zypper_repositories is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ all_zypper_repositories.stdout_lines | default([]) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ansible_default_ipv4.address`
  - python: UndefinedError: "'ansible_default_ipv4' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_default_ipv4 is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ ansible_default_ipv4.address }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ansible_env.PATH`
  - python: UndefinedError: "'ansible_env' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_env is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ ansible_env.PATH }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `ansible_facts.architecture`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ ansible_facts.architecture }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ansible_facts.distribution`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ ansible_facts.distribution }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ansible_facts.distribution + '-' + ansible_facts['distribution_version']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ ansible_facts.distribution + '-' + ansible_facts['distribution_version'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts.distribution | lower`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ ansible_facts.distribution | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ansible_facts.distribution | title`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ ansible_facts.distribution | title }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ansible_facts.distribution_major_version`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ ansible_facts.distribution_major_version }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ansible_facts.distribution_release`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ ansible_facts.distribution_release }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ansible_facts.distribution_version`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ ansible_facts.distribution_version }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ansible_facts.distribution_version.split('.')[0]`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ ansible_facts.distribution_version.split('.')[0] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts.getent_passwd[vault_user][4]`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ ansible_facts.getent_passwd[vault_user][4] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ansible_facts.os_family`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ ansible_facts.os_family }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ansible_facts.os_family + '-' + ansible_facts['distribution_major_version']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ ansible_facts.os_family + '-' + ansible_facts['distribution_major_version'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts.processor_vcpus | default(ansible_facts.processor_count)`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_facts is undefined.\ntemplate: <string>:1:44 .. 1:73\n\n 1 | {{ ansible_facts.processor_vcpus | default(ansible_facts.processor_count) }}\n X |                                            ^~~~~~~~~'
- kind=output `ansible_facts['architecture']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ ansible_facts['architecture'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['distribution']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ ansible_facts['distribution'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['distribution'] | lower`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ ansible_facts['distribution'] | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['distribution'] | lower | replace(' ', '')`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ ansible_facts['distribution'] | lower | replace(' ', '') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['distribution'] | replace(' ', '-') | lower`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ ansible_facts['distribution'] | replace(' ', '-') | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['distribution_major_version']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ ansible_facts['distribution_major_version'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['distribution_major_version'] | lower`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:46\n\n 1 | {{ ansible_facts['distribution_major_version'] | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['distribution_release']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ ansible_facts['distribution_release'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['distribution_release']
    in gitlab_runner_remove_bash_logout_releases | default(false)`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ ansible_facts['distribution_release']\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |     in gitlab_runner_remove_bash_logout_rele"
- kind=output `ansible_facts['distribution_version']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ ansible_facts['distribution_version'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['distribution_version'] | lower`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ ansible_facts['distribution_version'] | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['distribution_version'] | replace([' ', '.'], '-') | lower`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ ansible_facts['distribution_version'] | replace([' ', '.'], '-') | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['getent_passwd'][user.name][4] | dirname`
  - python: TemplateAssertionError: "No filter named 'dirname'."
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ ansible_facts['getent_passwd'][user.name][4] | dirname }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['kernel']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ ansible_facts['kernel'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['mounts'] | selectattr('mount', 'equalto', '/boot/efi') | list | length > 0`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ ansible_facts['mounts'] | selectattr('mount', 'equalto', '/boot/efi') | list | length > 0 }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['os_family']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ ansible_facts['os_family'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['os_family'] | lower`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ ansible_facts['os_family'] | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['os_family'] | replace(' ', '-') | lower`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ ansible_facts['os_family'] | replace(' ', '-') | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['pkg_mgr']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ ansible_facts['pkg_mgr'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['processor_vcpus']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ ansible_facts['processor_vcpus'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['processor_vcpus']|default(ansible_facts['processor_count'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:45 .. 1:77\n\n 1 | {{ ansible_facts['processor_vcpus']|default(ansible_facts['processor_count']) }}\n X |                                             ^~~~"
- kind=output `ansible_facts['python']['version']['minor']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ ansible_facts['python']['version']['minor'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['python_version']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ ansible_facts['python_version'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['service_mgr']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ ansible_facts['service_mgr'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['system'] | lower`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ ansible_facts['system'] | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_facts['user_dir']`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ ansible_facts['user_dir'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_user | default(lookup('env', 'USER'))`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:27 .. 1:48\n\n 1 | {{ ansible_user | default(lookup('env', 'USER')) }}\n X |                           ^~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ansible_verbosity < 3`
  - python: UndefinedError: "'ansible_verbosity' is undefined"
  - crinja: Crinja::TypeError: 'cannot compare Crinja::Undefined with Int64\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ ansible_verbosity < 3 }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ansible_version.string`
  - python: UndefinedError: "'ansible_version' is undefined"
  - crinja: Crinja::UndefinedError: 'ansible_version is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ ansible_version.string }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `apache_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'apache_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'apache_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ apache_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `apache_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'apache_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'apache_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:46\n\n 1 | {{ apache_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `audited_command['command']`
  - python: UndefinedError: "'audited_command' is undefined"
  - crinja: Crinja::UndefinedError: "audited_command is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ audited_command['command'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `audited_command['path'] | default('/usr/bin')`
  - python: UndefinedError: "'audited_command' is undefined"
  - crinja: Crinja::UndefinedError: "audited_command is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ audited_command['path'] | default('/usr/bin') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `audited_command['stig_id']`
  - python: UndefinedError: "'audited_command' is undefined"
  - crinja: Crinja::UndefinedError: "audited_command is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ audited_command['stig_id'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `backend.address`
  - python: UndefinedError: "'backend' is undefined"
  - crinja: Crinja::UndefinedError: 'backend is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ backend.address }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `backend.name`
  - python: UndefinedError: "'backend' is undefined"
  - crinja: Crinja::UndefinedError: 'backend is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ backend.name }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `bind_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'bind_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'bind_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:45\n\n 1 | {{ bind_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `bind_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'bind_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'bind_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ bind_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `bootstrap_facts.stdout_lines | join(',') | regex_replace('^.*VERSION_ID=\"(\\d{1,2})(\\.\\d{1,4})*?\".*$', '\\1') | default('NA')`
  - python: TemplateAssertionError: "No filter named 'regex_replace'."
  - crinja: Crinja::UndefinedError: 'bootstrap_facts is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ bootstrap_facts.stdout_lines | join(\',\') | regex_replace(\'^.*VERSION_ID=\\"(\\\\d{1,2})(\\\\.\\\\d{1,4})*?\\".*$\', \'\\\\1\') | default(\'NA\') '
- kind=output `bootstrap_facts_packages.split()`
  - python: UndefinedError: "'bootstrap_facts_packages' is undefined"
  - crinja: Crinja::UndefinedError: 'bootstrap_facts_packages is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ bootstrap_facts_packages.split() }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `bootstrap_install.raw`
  - python: UndefinedError: "'bootstrap_install' is undefined"
  - crinja: Crinja::UndefinedError: 'bootstrap_install is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ bootstrap_install.raw }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `bootstrap_os_family_map | dict2items`
  - python: TemplateAssertionError: "No filter named 'dict2items'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "dict2items" registered\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ bootstrap_os_family_map | dict2items }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `bootstrap_os_family_map | dict2items | map(attribute='value') | flatten`
  - python: TemplateAssertionError: "No filter named 'flatten'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "dict2items" registered\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ bootstrap_os_family_map | dict2items | map(attribute=\'value\') | flatten }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=output `cert_item.domains | join(',')`
  - python: UndefinedError: "'cert_item' is undefined"
  - crinja: Crinja::UndefinedError: "cert_item is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ cert_item.domains | join(',') }}\n X |    ^~~~~~~~~~~~~~~~~~\n"
- kind=output `cert_item.email | default(certbot_admin_email)`
  - python: UndefinedError: "'cert_item' is undefined"
  - crinja: Crinja::UndefinedError: 'cert_item is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ cert_item.email | default(certbot_admin_email) }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `cert_item.name | default(cert_item.domains | first | replace('*.', ''))`
  - python: UndefinedError: "'cert_item' is undefined"
  - crinja: Crinja::UndefinedError: "cert_item is undefined.\ntemplate: <string>:1:29 .. 1:47\n\n 1 | {{ cert_item.name | default(cert_item.domains | first | replace('*.', '')) }}\n X |                             ^~~~~~~~~~~~~~~~~~\n"
- kind=output `cert_item.webroot | default(certbot_webroot)`
  - python: UndefinedError: "'cert_item' is undefined"
  - crinja: Crinja::UndefinedError: 'cert_item is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ cert_item.webroot | default(certbot_webroot) }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `cgroup.documentation`
  - python: UndefinedError: "'cgroup' is undefined"
  - crinja: Crinja::UndefinedError: 'cgroup is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ cgroup.documentation }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `cgroup.name`
  - python: UndefinedError: "'cgroup' is undefined"
  - crinja: Crinja::UndefinedError: 'cgroup is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ cgroup.name }}\n X |    ^~~~~~~~~~~\n'
- kind=output `check.item.dir`
  - python: UndefinedError: "'check' is undefined"
  - crinja: Crinja::UndefinedError: 'check is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ check.item.dir }}\n X |    ^~~~~~~~~~\n'
- kind=output `check.item.name`
  - python: UndefinedError: "'check' is undefined"
  - crinja: Crinja::UndefinedError: 'check is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ check.item.name }}\n X |    ^~~~~~~~~~\n'
- kind=output `check_ansible_config.stdout`
  - python: UndefinedError: "'check_ansible_config' is undefined"
  - crinja: Crinja::UndefinedError: 'check_ansible_config is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ check_ansible_config.stdout }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `check_ansible_roles.stdout`
  - python: UndefinedError: "'check_ansible_roles' is undefined"
  - crinja: Crinja::UndefinedError: 'check_ansible_roles is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ check_ansible_roles.stdout }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `check_ansible_version.stdout`
  - python: UndefinedError: "'check_ansible_version' is undefined"
  - crinja: Crinja::UndefinedError: 'check_ansible_version is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ check_ansible_version.stdout }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `chrony_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'chrony_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'chrony_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ chrony_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `chrony_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'chrony_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'chrony_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:46\n\n 1 | {{ chrony_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `clamav_service_details['group']`
  - python: UndefinedError: "'clamav_service_details' is undefined"
  - crinja: Crinja::UndefinedError: "clamav_service_details is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ clamav_service_details['group'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `clamav_service_details['mode']`
  - python: UndefinedError: "'clamav_service_details' is undefined"
  - crinja: Crinja::UndefinedError: "clamav_service_details is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ clamav_service_details['mode'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `clamav_service_details['socket_path']`
  - python: UndefinedError: "'clamav_service_details' is undefined"
  - crinja: Crinja::UndefinedError: "clamav_service_details is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ clamav_service_details['socket_path'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `clamav_service_details['socket_path'] | dirname`
  - python: TemplateAssertionError: "No filter named 'dirname'."
  - crinja: Crinja::UndefinedError: "clamav_service_details is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ clamav_service_details['socket_path'] | dirname }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `clamav_service_details['user']`
  - python: UndefinedError: "'clamav_service_details' is undefined"
  - crinja: Crinja::UndefinedError: "clamav_service_details is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ clamav_service_details['user'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `client.address|default('')`
  - python: UndefinedError: "'client' is undefined"
  - crinja: Crinja::UndefinedError: "client is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ client.address|default('') }}\n X |    ^~~~~~~~~~~~~~\n"
- kind=output `client.auth_method`
  - python: UndefinedError: "'client' is undefined"
  - crinja: Crinja::UndefinedError: 'client is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ client.auth_method }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `client.auth_options|default("")`
  - python: UndefinedError: "'client' is undefined"
  - crinja: Crinja::UndefinedError: 'client is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ client.auth_options|default("") }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `client.database`
  - python: UndefinedError: "'client' is undefined"
  - crinja: Crinja::UndefinedError: 'client is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ client.database }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `client.ip_address|default('')`
  - python: UndefinedError: "'client' is undefined"
  - crinja: Crinja::UndefinedError: "client is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ client.ip_address|default('') }}\n X |    ^~~~~~~~~~~~~~~~~\n"
- kind=output `client.ip_mask|default('')`
  - python: UndefinedError: "'client' is undefined"
  - crinja: Crinja::UndefinedError: "client is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ client.ip_mask|default('') }}\n X |    ^~~~~~~~~~~~~~\n"
- kind=output `client.type`
  - python: UndefinedError: "'client' is undefined"
  - crinja: Crinja::UndefinedError: 'client is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ client.type }}\n X |    ^~~~~~~~~~~\n'
- kind=output `client.user`
  - python: UndefinedError: "'client' is undefined"
  - crinja: Crinja::UndefinedError: 'client is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ client.user }}\n X |    ^~~~~~~~~~~\n'
- kind=output `config_toml_temp.path`
  - python: UndefinedError: "'config_toml_temp' is undefined"
  - crinja: Crinja::UndefinedError: 'config_toml_temp is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ config_toml_temp.path }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `consul_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'consul_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'consul_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ consul_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `consul_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'consul_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'consul_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:46\n\n 1 | {{ consul_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `current_runner | regex_search('id = (.*)', '\\1') | first_or_value | int`
  - python: TemplateAssertionError: "No filter named 'first_or_value'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "first_or_value" registered\ntemplate: <string>:1:4 .. 1:71\n\n 1 | {{ current_runner | regex_search(\'id = (.*)\', \'\\\\1\') | first_or_value | int }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=output `current_runner | regex_search('name = \"([^\"]*)\"', '\\1') | first_or_value | trim`
  - python: TemplateAssertionError: "No filter named 'first_or_value'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "first_or_value" registered\ntemplate: <string>:1:4 .. 1:81\n\n 1 | {{ current_runner | regex_search(\'name = \\"([^\\"]*)\\"\', \'\\\\1\') | first_or_value | trim }}\n X |    ^~~~~~~~~~~~~~~~~'
- kind=output `current_runner | regex_search('token_expires_at = (.*)', '\\1') | first_or_value`
  - python: TemplateAssertionError: "No filter named 'first_or_value'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "first_or_value" registered\ntemplate: <string>:1:4 .. 1:84\n\n 1 | {{ current_runner | regex_search(\'token_expires_at = (.*)\', \'\\\\1\') | first_or_value }}\n X |    ^~~~~~~~~~~~~~~~~~~~'
- kind=output `current_runner | regex_search('token_obtained_at = (.*)', '\\1') | first_or_value`
  - python: TemplateAssertionError: "No filter named 'first_or_value'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "first_or_value" registered\ntemplate: <string>:1:4 .. 1:85\n\n 1 | {{ current_runner | regex_search(\'token_obtained_at = (.*)\', \'\\\\1\') | first_or_value }}\n X |    ^~~~~~~~~~~~~~~~~~~'
- kind=output `current_runner[:20]`
  - python: UndefinedError: "'current_runner' is undefined"
  - crinja: Crinja::TypeError: "'Crinja::Undefined' object is not sliceable\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ current_runner[:20] }}\n X |    ^~~~~~~~~~~~~~~~~~~\n"
- kind=output `db.name`
  - python: UndefinedError: "'db' is undefined"
  - crinja: Crinja::UndefinedError: 'db is undefined.\ntemplate: <string>:1:4 .. 1:11\n\n 1 | {{ db.name }}\n X |    ^~~~~~~\n'
- kind=output `dict(__common_binary_checksums_raw.content.splitlines()
                                        | map('regex_findall', '^([a-fA-F0-9]+)\\s+(.+)$') | map('flatten') | map('reverse'))`
  - python: UndefinedError: "'__common_binary_checksums_raw' is undefined"
  - crinja: Crinja::UndefinedError: '__common_binary_checksums_raw is undefined.\ntemplate: <string>:1:9 .. 1:46\n\n 1 | {{ dict(__common_binary_checksums_raw.content.splitlines()\n X |         ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |     '
- kind=output `directory.allow_override`
  - python: UndefinedError: "'directory' is undefined"
  - crinja: Crinja::UndefinedError: 'directory is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ directory.allow_override }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `directory.mode | default('755')`
  - python: UndefinedError: "'directory' is undefined"
  - crinja: Crinja::UndefinedError: "directory is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ directory.mode | default('755') }}\n X |    ^~~~~~~~~~~~~~~\n"
- kind=output `directory.name`
  - python: UndefinedError: "'directory' is undefined"
  - crinja: Crinja::UndefinedError: 'directory is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ directory.name }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `directory.path`
  - python: UndefinedError: "'directory' is undefined"
  - crinja: Crinja::UndefinedError: 'directory is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ directory.path }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `directory.require`
  - python: UndefinedError: "'directory' is undefined"
  - crinja: Crinja::UndefinedError: 'directory is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ directory.require }}\n X |    ^~~~~~~~~~~~~~~~~\n'
- kind=output `docker_compose_vsn.stdout | regex_search('(\\d+(\\.\\d+)+)')`
  - python: TemplateAssertionError: "No filter named 'regex_search'."
  - crinja: Crinja::UndefinedError: "docker_compose_vsn is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ docker_compose_vsn.stdout | regex_search('(\\\\d+(\\\\.\\\\d+)+)') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `docker_daemon_options | to_nice_json`
  - python: TemplateAssertionError: "No filter named 'to_nice_json'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "to_nice_json" registered\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ docker_daemon_options | to_nice_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `docker_service_status.status['FragmentPath']`
  - python: UndefinedError: "'docker_service_status' is undefined"
  - crinja: Crinja::UndefinedError: "docker_service_status is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ docker_service_status.status['FragmentPath'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ensure_directory_access.results`
  - python: UndefinedError: "'ensure_directory_access' is undefined"
  - crinja: Crinja::UndefinedError: 'ensure_directory_access is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ ensure_directory_access.results }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `env.name`
  - python: UndefinedError: "'env' is undefined"
  - crinja: Crinja::UndefinedError: 'env is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ env.name }}\n X |    ^~~~~~~~\n'
- kind=output `env.value | default("")`
  - python: UndefinedError: "'env' is undefined"
  - crinja: Crinja::UndefinedError: 'env is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ env.value | default("") }}\n X |    ^~~~~~~~~~\n'
- kind=output `existing_runners | default({})
          | combine({runner_name: {'id': runner_id, 'token_obtained_at': token_obtained_at, 'token_expires_at': token_expires_at`
  - python: TemplateSyntaxError: "unexpected end of template, expected ','."
  - crinja: Crinja::TemplateSyntaxError: "Unexpected end of file, expected RIGHT_PAREN\ntemplate: <string>:2:132 .. 2:132\n\n 1 | {{ existing_runners | default({})\n 2 |           | combine({runner_name: {'id': runner_id, 'token_obtained_at': tok"
- kind=output `existing_version_shell.stdout if existing_version_shell.rc == 0 else '0'`
  - python: UndefinedError: "'existing_version_shell' is undefined"
  - crinja: Crinja::UndefinedError: "existing_version_shell is undefined.\ntemplate: <string>:1:37 .. 1:63\n\n 1 | {{ existing_version_shell.stdout if existing_version_shell.rc == 0 else '0' }}\n X |                                     ^~~~~"
- kind=output `existing_version_shell.stdout | trim if existing_version_shell.rc == 0 else '0'`
  - python: UndefinedError: "'existing_version_shell' is undefined"
  - crinja: Crinja::UndefinedError: "existing_version_shell is undefined.\ntemplate: <string>:1:44 .. 1:70\n\n 1 | {{ existing_version_shell.stdout | trim if existing_version_shell.rc == 0 else '0' }}\n X |                                   "
- kind=output `false if (lookup('env', 'CI')) or (lookup('env', 'MOLECULE_PROVISIONER_NAME')) else true`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:14 .. 1:33\n\n 1 | {{ false if (lookup('env', 'CI')) or (lookup('env', 'MOLECULE_PROVISIONER_NAME')) else true }}\n X |              ^~~~~~~~~~~~~~~~~~~\n"
- kind=output `filled_runners | default([]) + [existing_runners[gitlab_runner.name] | combine(gitlab_runner)]`
  - python: TemplateAssertionError: "No filter named 'combine'."
  - crinja: Crinja::UndefinedError: 'existing_runners is undefined.\ntemplate: <string>:1:36 .. 1:71\n\n 1 | {{ filled_runners | default([]) + [existing_runners[gitlab_runner.name] | combine(gitlab_runner)] }}\n X |                          '
- kind=output `forward.from`
  - python: UndefinedError: "'forward' is undefined"
  - crinja: Crinja::UndefinedError: 'forward is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ forward.from }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `forward.to`
  - python: UndefinedError: "'forward' is undefined"
  - crinja: Crinja::UndefinedError: 'forward is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ forward.to }}\n X |    ^~~~~~~~~~\n'
- kind=output `forwarded_port.dest`
  - python: UndefinedError: "'forwarded_port' is undefined"
  - crinja: Crinja::UndefinedError: 'forwarded_port is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ forwarded_port.dest }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `forwarded_port.src`
  - python: UndefinedError: "'forwarded_port' is undefined"
  - crinja: Crinja::UndefinedError: 'forwarded_port is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ forwarded_port.src }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `fromJson(needs.discover-scenarios.outputs.scenarios)`
  - python: UndefinedError: "'needs' is undefined"
  - crinja: Crinja::TypeError: ' is undefined\ntemplate: <string>:1:4 .. 1:56\n\n 1 | {{ fromJson(needs.discover-scenarios.outputs.scenarios) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `github.ref`
  - python: UndefinedError: "'github' is undefined"
  - crinja: Crinja::UndefinedError: 'github is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ github.ref }}\n X |    ^~~~~~~~~~\n'
- kind=output `github.repository`
  - python: UndefinedError: "'github' is undefined"
  - crinja: Crinja::UndefinedError: 'github is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ github.repository }}\n X |    ^~~~~~~~~~~~~~~~~\n'
- kind=output `github.workflow`
  - python: UndefinedError: "'github' is undefined"
  - crinja: Crinja::UndefinedError: 'github is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ github.workflow }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.capacity_per_instance`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.capacity_per_instance }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.max_instances`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.max_instances }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.max_use_count`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.max_use_count }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.plugin`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.plugin }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.plugin_config.config_file`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.plugin_config.config_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.plugin_config.credentials_file`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.plugin_config.credentials_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.plugin_config.endpoint`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.plugin_config.endpoint }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.plugin_config.name`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.plugin_config.name }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.plugin_config.profile`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.plugin_config.profile }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.plugin_config.project`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.plugin_config.project }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.plugin_config.resource_group_name`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.plugin_config.resource_group_name }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.plugin_config.subscription_id`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.plugin_config.subscription_id }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.autoscaler.plugin_config.zone`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.autoscaler.plugin_config.zone }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.builds_dir`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.builds_dir }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.builds_dir | default("")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ gitlab_runner.builds_dir | default("") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.builds_dir | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ gitlab_runner.builds_dir | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.builds_dir | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ gitlab_runner.builds_dir | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_azure_account_key`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ gitlab_runner.cache_azure_account_key }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_azure_account_key | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ gitlab_runner.cache_azure_account_key | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_azure_account_key | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ gitlab_runner.cache_azure_account_key | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_azure_account_name`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ gitlab_runner.cache_azure_account_name }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_azure_account_name | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ gitlab_runner.cache_azure_account_name | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_azure_account_name | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ gitlab_runner.cache_azure_account_name | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_azure_container_name`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ gitlab_runner.cache_azure_container_name }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_azure_container_name | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:45\n\n 1 | {{ gitlab_runner.cache_azure_container_name | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_azure_storage_domain`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ gitlab_runner.cache_azure_storage_domain }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_azure_storage_domain | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:45\n\n 1 | {{ gitlab_runner.cache_azure_storage_domain | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_dir`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.cache_dir }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_dir | default("")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.cache_dir | default("") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_dir | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.cache_dir | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_dir | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.cache_dir | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_gcs_access_id`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ gitlab_runner.cache_gcs_access_id }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_gcs_access_id | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.cache_gcs_access_id | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_gcs_access_id | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.cache_gcs_access_id | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_gcs_bucket_name`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ gitlab_runner.cache_gcs_bucket_name }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_gcs_bucket_name | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ gitlab_runner.cache_gcs_bucket_name | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_gcs_bucket_name | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ gitlab_runner.cache_gcs_bucket_name | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_gcs_credentials_file`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ gitlab_runner.cache_gcs_credentials_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_gcs_credentials_file | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:45\n\n 1 | {{ gitlab_runner.cache_gcs_credentials_file | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_gcs_credentials_file | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:45\n\n 1 | {{ gitlab_runner.cache_gcs_credentials_file | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_gcs_private_key`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ gitlab_runner.cache_gcs_private_key }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_gcs_private_key | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ gitlab_runner.cache_gcs_private_key | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_gcs_private_key | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ gitlab_runner.cache_gcs_private_key | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_path`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.cache_path }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_path | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ gitlab_runner.cache_path | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_access_key`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ gitlab_runner.cache_s3_access_key }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_access_key | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.cache_s3_access_key | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_access_key | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.cache_s3_access_key | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_bucket_location`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ gitlab_runner.cache_s3_bucket_location }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_bucket_location | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ gitlab_runner.cache_s3_bucket_location | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_bucket_location | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ gitlab_runner.cache_s3_bucket_location | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_bucket_name`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.cache_s3_bucket_name }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_bucket_name | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ gitlab_runner.cache_s3_bucket_name | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_bucket_name | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ gitlab_runner.cache_s3_bucket_name | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_insecure | default("") | lower`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.cache_s3_insecure | default("") | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_secret_key`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ gitlab_runner.cache_s3_secret_key }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_secret_key | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.cache_s3_secret_key | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_secret_key | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.cache_s3_secret_key | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_secret_key | hash("sha1")`
  - python: TemplateAssertionError: "No filter named 'hash'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.cache_s3_secret_key | hash("sha1") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_server_address`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ gitlab_runner.cache_s3_server_address }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_server_address | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ gitlab_runner.cache_s3_server_address | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_s3_server_address | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ gitlab_runner.cache_s3_server_address | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_shared | default("") | lower`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.cache_shared | default("") | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_type`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.cache_type }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.cache_type | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ gitlab_runner.cache_type | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.clone_url`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.clone_url }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.clone_url | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.clone_url | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.clone_url | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ gitlab_runner.clone_url | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.concurrent_specific | default(0)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.concurrent_specific | default(0) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.custom_build_dir_enabled | default(false) | lower`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ gitlab_runner.custom_build_dir_enabled | default(false) | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_allowed_pull_policies | default([]) | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ gitlab_runner.docker_allowed_pull_policies | default([]) | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_allowed_pull_policies | default([]) | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ gitlab_runner.docker_allowed_pull_policies | default([]) | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_devices | default([]) | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ gitlab_runner.docker_devices | default([]) | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_devices | default([]) | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ gitlab_runner.docker_devices | default([]) | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_disable_cache | default(false) | lower`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ gitlab_runner.docker_disable_cache | default(false) | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_disable_entrypoint_overwrite | default(false) | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:54\n\n 1 | {{ gitlab_runner.docker_disable_entrypoint_overwrite | default(false) | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=output `gitlab_runner.docker_dns | default("1.1.1.1")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ gitlab_runner.docker_dns | default("1.1.1.1") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_dns | default(false) | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ gitlab_runner.docker_dns | default(false) | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_dns | default(false) | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ gitlab_runner.docker_dns | default(false) | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_dns_search | default([])`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.docker_dns_search | default([]) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_dns_search | default(false) | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.docker_dns_search | default(false) | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_dns_search | default(false) | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.docker_dns_search | default(false) | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_helper_image`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ gitlab_runner.docker_helper_image }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_helper_image | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.docker_helper_image | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_helper_image | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.docker_helper_image | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_hostname`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ gitlab_runner.docker_hostname }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_hostname | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ gitlab_runner.docker_hostname | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_hostname | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ gitlab_runner.docker_hostname | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_image | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.docker_image | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_image | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.docker_image | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_image | default("alpine")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.docker_image | default("alpine") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_network_mode`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ gitlab_runner.docker_network_mode }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_network_mode | default("bridge") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.docker_network_mode | default("bridge") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_network_mode | default("bridge") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.docker_network_mode | default("bridge") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_oom_kill_disable | default("false")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ gitlab_runner.docker_oom_kill_disable | default("false") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_oom_kill_disable | default(false) | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ gitlab_runner.docker_oom_kill_disable | default(false) | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_privileged | default(false) | lower`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.docker_privileged | default(false) | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_pull_policy | default([]) | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ gitlab_runner.docker_pull_policy | default([]) | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_pull_policy | default([]) | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ gitlab_runner.docker_pull_policy | default([]) | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_security_opt | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.docker_security_opt | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_shm_size | default(false) | lower`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ gitlab_runner.docker_shm_size | default(false) | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_tls_verify | default(false) | lower`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.docker_tls_verify | default(false) | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_tlsverify | default(false) | lower`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ gitlab_runner.docker_tlsverify | default(false) | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_volumes | default([]) | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ gitlab_runner.docker_volumes | default([]) | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_volumes | default([]) | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ gitlab_runner.docker_volumes | default([]) | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.docker_wait_for_services_timeout | default(30)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:51\n\n 1 | {{ gitlab_runner.docker_wait_for_services_timeout | default(30) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.env_vars | default([]) | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.env_vars | default([]) | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.env_vars | default([]) | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.env_vars | default([]) | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.executor | default("shell")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.executor | default("shell") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.executor | default("shell") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.executor | default("shell") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.executor | default("shell") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.executor | default("shell") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.executor | replace("docker+machine", "machine") | default("shell")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.executor | replace("docker+machine", "machine") | default("shell") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.extra_configs | list`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ gitlab_runner.extra_configs | list }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.extra_configs | list | length`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ gitlab_runner.extra_configs | list | length }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.extra_configs[section] | list`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.extra_configs[section] | list }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.extra_configs[section] | list | length`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.extra_configs[section] | list | length }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.extra_configs[section][line] | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.extra_configs[section][line] | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.extra_registration_option`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ gitlab_runner.extra_registration_option }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.id`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ gitlab_runner.id }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.locked | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ gitlab_runner.locked | default(false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_IdleCount | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.machine_IdleCount | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_IdleCount | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.machine_IdleCount | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_IdleCountMin | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ gitlab_runner.machine_IdleCountMin | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_IdleCountMin | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ gitlab_runner.machine_IdleCountMin | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_IdleScaleFactor | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ gitlab_runner.machine_IdleScaleFactor | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_IdleScaleFactor | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ gitlab_runner.machine_IdleScaleFactor | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_IdleTime | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ gitlab_runner.machine_IdleTime | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_IdleTime | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ gitlab_runner.machine_IdleTime | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_MachineDriver | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ gitlab_runner.machine_MachineDriver | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_MachineDriver | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ gitlab_runner.machine_MachineDriver | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_MachineName | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.machine_MachineName | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_MachineName | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.machine_MachineName | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_MachineOptions | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ gitlab_runner.machine_MachineOptions | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_MachineOptions | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ gitlab_runner.machine_MachineOptions | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_MaxBuilds | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.machine_MaxBuilds | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_MaxBuilds | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.machine_MaxBuilds | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_MaxGrowthRate | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ gitlab_runner.machine_MaxGrowthRate | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.machine_MaxGrowthRate | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ gitlab_runner.machine_MaxGrowthRate | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.name`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ gitlab_runner.name }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.name | default(ansible_facts['hostname'] + '-' + gitlab_runner_index | string)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:33 .. 1:57\n\n 1 | {{ gitlab_runner.name | default(ansible_facts['hostname'] + '-' + gitlab_runner_index | string) }}\n X |                               "
- kind=output `gitlab_runner.name | default(ansible_hostname + '-' + gitlab_runner_index | string)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ gitlab_runner.name | default(ansible_hostname + '-' + gitlab_runner_index | string) }}\n X |    ^~~~~~~~~~~~~~~~~~~\n"
- kind=output `gitlab_runner.name | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ gitlab_runner.name | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.output_limit | default(4096)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.output_limit | default(4096) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.post_build_script | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.post_build_script | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.post_build_script | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.post_build_script | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.post_get_sources_script | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ gitlab_runner.post_get_sources_script | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.post_get_sources_script | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ gitlab_runner.post_get_sources_script | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.pre_build_script | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ gitlab_runner.pre_build_script | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.pre_build_script | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ gitlab_runner.pre_build_script | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.pre_get_sources_script | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ gitlab_runner.pre_get_sources_script | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.pre_get_sources_script | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ gitlab_runner.pre_get_sources_script | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.request_concurrency`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ gitlab_runner.request_concurrency }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.request_concurrency | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.request_concurrency | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.run_untagged | default(true)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.run_untagged | default(true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.shell`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ gitlab_runner.shell }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.shell | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ gitlab_runner.shell | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.shell | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ gitlab_runner.shell | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_disable_strict_host_key_checking`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:54\n\n 1 | {{ gitlab_runner.ssh_disable_strict_host_key_checking }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_disable_strict_host_key_checking | default("false")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:55\n\n 1 | {{ gitlab_runner.ssh_disable_strict_host_key_checking | default("false") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=output `gitlab_runner.ssh_host`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ gitlab_runner.ssh_host }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_host | default("")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.ssh_host | default("") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_host | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.ssh_host | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_host | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.ssh_host | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_identity_file`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ gitlab_runner.ssh_identity_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_identity_file | default("")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.ssh_identity_file | default("") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_identity_file | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.ssh_identity_file | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_identity_file | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ gitlab_runner.ssh_identity_file | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_password`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ gitlab_runner.ssh_password }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_password | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.ssh_password | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_password | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.ssh_password | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_password | hash("sha1")`
  - python: TemplateAssertionError: "No filter named 'hash'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.ssh_password | hash("sha1") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_port`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ gitlab_runner.ssh_port }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_port | default("")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.ssh_port | default("") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_port | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.ssh_port | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_port | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.ssh_port | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_user`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ gitlab_runner.ssh_user }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_user | default("")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.ssh_user | default("") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_user | default("") | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.ssh_user | default("") | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.ssh_user | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_runner.ssh_user | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.tags | default([]) | join(",")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ gitlab_runner.tags | default([]) | join(",") }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.tls_ca_file`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ gitlab_runner.tls_ca_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.tls_ca_file | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ gitlab_runner.tls_ca_file | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.tls_ca_file | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ gitlab_runner.tls_ca_file | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.tls_cert_file | default([]) | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ gitlab_runner.tls_cert_file | default([]) | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.tls_cert_file | default([]) | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ gitlab_runner.tls_cert_file | default([]) | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.tls_key_file | default([]) | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.tls_key_file | default([]) | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.tls_key_file | default([]) | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ gitlab_runner.tls_key_file | default([]) | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.token`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ gitlab_runner.token }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.token | default(gitlab_runner_registration_token)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ gitlab_runner.token | default(gitlab_runner_registration_token) }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.token | default(gitlab_runner_registration_token) | hash("sha1")`
  - python: TemplateAssertionError: "No filter named 'hash'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ gitlab_runner.token | default(gitlab_runner_registration_token) | hash("sha1") }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.token | hash("sha1")`
  - python: TemplateAssertionError: "No filter named 'hash'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ gitlab_runner.token | hash("sha1") }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.token | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ gitlab_runner.token | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.token_expires_at | default("0001-01-01T00:00:00Z")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ gitlab_runner.token_expires_at | default("0001-01-01T00:00:00Z") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.token_obtained_at`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ gitlab_runner.token_obtained_at }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.url | default(gitlab_runner_coordinator_url)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ gitlab_runner.url | default(gitlab_runner_coordinator_url) }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.url | default(gitlab_runner_coordinator_url) | regex_replace('https?:\/\/([^\/]+)\/?.*', '\\1')`
  - python: TemplateAssertionError: "No filter named 'regex_replace'."
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ gitlab_runner.url | default(gitlab_runner_coordinator_url) | regex_replace('https?:\\/\\/([^\\/]+)\\/?.*', '\\\\1') }}\n X |    ^~~~~~~~~~~"
- kind=output `gitlab_runner.url | default(gitlab_runner_coordinator_url) | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ gitlab_runner.url | default(gitlab_runner_coordinator_url) | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.url | default(gitlab_runner_coordinator_url) | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ gitlab_runner.url | default(gitlab_runner_coordinator_url) | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.virtualbox_base_folder | default("")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ gitlab_runner.virtualbox_base_folder | default("") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.virtualbox_base_folder | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ gitlab_runner.virtualbox_base_folder | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.virtualbox_base_folder | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ gitlab_runner.virtualbox_base_folder | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.virtualbox_base_name`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ gitlab_runner.virtualbox_base_name }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.virtualbox_base_name | default("") | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ gitlab_runner.virtualbox_base_name | default("") | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.virtualbox_base_name | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ gitlab_runner.virtualbox_base_name | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.virtualbox_base_snapshot | default("")`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ gitlab_runner.virtualbox_base_snapshot | default("") }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.virtualbox_base_snapshot | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ gitlab_runner.virtualbox_base_snapshot | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.virtualbox_base_snapshot | tojson`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ gitlab_runner.virtualbox_base_snapshot | tojson }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.virtualbox_disable_snapshots | default(false)`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ gitlab_runner.virtualbox_disable_snapshots | default(false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.virtualbox_disable_snapshots | default(false) | lower`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ gitlab_runner.virtualbox_disable_snapshots | default(false) | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner.virtualbox_disable_snapshots | default(false) | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'gitlab_runner is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ gitlab_runner.virtualbox_disable_snapshots | default(false) | to_json }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner_exists.stat.exists`
  - python: UndefinedError: "'gitlab_runner_exists' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner_exists is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ gitlab_runner_exists.stat.exists }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner_session_server.advertise_address`
  - python: UndefinedError: "'gitlab_runner_session_server' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner_session_server is undefined.\ntemplate: <string>:1:4 .. 1:50\n\n 1 | {{ gitlab_runner_session_server.advertise_address }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner_session_server.listen_address`
  - python: UndefinedError: "'gitlab_runner_session_server' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner_session_server is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ gitlab_runner_session_server.listen_address }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_runner_session_server.session_timeout`
  - python: UndefinedError: "'gitlab_runner_session_server' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_runner_session_server is undefined.\ntemplate: <string>:1:4 .. 1:48\n\n 1 | {{ gitlab_runner_session_server.session_timeout }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `gitlab_server_cert.cert`
  - python: UndefinedError: "'gitlab_server_cert' is undefined"
  - crinja: Crinja::UndefinedError: 'gitlab_server_cert is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ gitlab_server_cert.cert }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `go_arch_map[ansible_architecture] | default(ansible_architecture)`
  - python: UndefinedError: "'go_arch_map' is undefined"
  - crinja: Crinja::UndefinedError: 'go_arch_map is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ go_arch_map[ansible_architecture] | default(ansible_architecture) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_analytics.google_analytics_ua_id`
  - python: UndefinedError: "'grafana_analytics' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_analytics is undefined.\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ grafana_analytics.google_analytics_ua_id }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_analytics.reporting_enabled | default(True)`
  - python: UndefinedError: "'grafana_analytics' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_analytics is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ grafana_analytics.reporting_enabled | default(True) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_auth.disable_login_form | default('False')`
  - python: UndefinedError: "'grafana_auth' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_auth is undefined.\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ grafana_auth.disable_login_form | default('False') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `grafana_auth.disable_signout_menu | default('False')`
  - python: UndefinedError: "'grafana_auth' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_auth is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ grafana_auth.disable_signout_menu | default('False') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `grafana_auth.ldap.config_file | default('/etc/grafana/ldap.toml')`
  - python: UndefinedError: "'grafana_auth' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_auth is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ grafana_auth.ldap.config_file | default('/etc/grafana/ldap.toml') }}\n X |    ^~~~~~~~~~~~~~~~~\n"
- kind=output `grafana_auth.oauth_auto_login | default('False')`
  - python: UndefinedError: "'grafana_auth' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_auth is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ grafana_auth.oauth_auto_login | default('False') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `grafana_auth.signout_redirect_url | default('')`
  - python: UndefinedError: "'grafana_auth' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_auth is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ grafana_auth.signout_redirect_url | default('') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `grafana_image_storage.provider`
  - python: UndefinedError: "'grafana_image_storage' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_image_storage is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ grafana_image_storage.provider }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_log.level | default('info')`
  - python: UndefinedError: "'grafana_log' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_log is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ grafana_log.level | default('info') }}\n X |    ^~~~~~~~~~~~~~~~~~\n"
- kind=output `grafana_log.mode | default('console, file')`
  - python: UndefinedError: "'grafana_log' is undefined"
  - crinja: Crinja::UndefinedError: "grafana_log is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ grafana_log.mode | default('console, file') }}\n X |    ^~~~~~~~~~~~~~~~~\n"
- kind=output `grafana_metrics.basic_auth_password`
  - python: UndefinedError: "'grafana_metrics' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_metrics is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ grafana_metrics.basic_auth_password }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_metrics.basic_auth_username`
  - python: UndefinedError: "'grafana_metrics' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_metrics is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ grafana_metrics.basic_auth_username }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_metrics.graphite.address`
  - python: UndefinedError: "'grafana_metrics' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_metrics is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ grafana_metrics.graphite.address }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_metrics.graphite.prefix`
  - python: UndefinedError: "'grafana_metrics' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_metrics is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ grafana_metrics.graphite.prefix }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_metrics.interval_seconds | default(10)`
  - python: UndefinedError: "'grafana_metrics' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_metrics is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ grafana_metrics.interval_seconds | default(10) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_plugins | difference(installed_plugins.files)`
  - python: TemplateAssertionError: "No filter named 'difference'."
  - crinja: Crinja::UndefinedError: 'installed_plugins is undefined.\ntemplate: <string>:1:33 .. 1:56\n\n 1 | {{ grafana_plugins | difference(installed_plugins.files) }}\n X |                                 ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_security.admin_password`
  - python: UndefinedError: "'grafana_security' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_security is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ grafana_security.admin_password }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_security.admin_user`
  - python: UndefinedError: "'grafana_security' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_security is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ grafana_security.admin_user }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_server.socket`
  - python: UndefinedError: "'grafana_server' is undefined"
  - crinja: Crinja::UndefinedError: 'grafana_server is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ grafana_server.socket }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `grafana_server.socket | dirname`
  - python: TemplateAssertionError: "No filter named 'dirname'."
  - crinja: Crinja::UndefinedError: 'grafana_server is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ grafana_server.socket | dirname }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `group.gid | default(omit)`
  - python: UndefinedError: "'group' is undefined"
  - crinja: Crinja::UndefinedError: 'group is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ group.gid | default(omit) }}\n X |    ^~~~~~~~~~\n'
- kind=output `group.name`
  - python: UndefinedError: "'group' is undefined"
  - crinja: Crinja::UndefinedError: 'group is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ group.name }}\n X |    ^~~~~~~~~~\n'
- kind=output `group.name | replace(".", "dot")`
  - python: UndefinedError: "'group' is undefined"
  - crinja: Crinja::UndefinedError: 'group is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ group.name | replace(".", "dot") }}\n X |    ^~~~~~~~~~~\n'
- kind=output `group.state | default('present')`
  - python: UndefinedError: "'group' is undefined"
  - crinja: Crinja::UndefinedError: "group is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ group.state | default('present') }}\n X |    ^~~~~~~~~~~~\n"
- kind=output `group.sudo_options`
  - python: UndefinedError: "'group' is undefined"
  - crinja: Crinja::UndefinedError: 'group is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ group.sudo_options }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `group.system | default(omit)`
  - python: UndefinedError: "'group' is undefined"
  - crinja: Crinja::UndefinedError: 'group is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ group.system | default(omit) }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `grp.name`
  - python: UndefinedError: "'grp' is undefined"
  - crinja: Crinja::UndefinedError: 'grp is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ grp.name }}\n X |    ^~~~~~~~\n'
- kind=output `grp.state`
  - python: UndefinedError: "'grp' is undefined"
  - crinja: Crinja::UndefinedError: 'grp is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ grp.state }}\n X |    ^~~~~~~~~\n'
- kind=output `grub_update_cmd.split(' ')[0]`
  - python: UndefinedError: "'grub_update_cmd' is undefined"
  - crinja: Crinja::UndefinedError: "grub_update_cmd is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ grub_update_cmd.split(' ')[0] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `haproxy_version_result.stdout_lines[0] | regex_replace("^HA-?Proxy version (\d+(\.\d+)*).*$", "\1")`
  - python: TemplateAssertionError: "No filter named 'regex_replace'."
  - crinja: Crinja::UndefinedError: 'haproxy_version_result is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ haproxy_version_result.stdout_lines[0] | regex_replace("^HA-?Proxy version (\\d+(\\.\\d+)*).*$", "\\1") }}\n X |    ^~~~~~~~~~~~'
- kind=output `hardening_user_list.users`
  - python: UndefinedError: "'hardening_user_list' is undefined"
  - crinja: Crinja::UndefinedError: 'hardening_user_list is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ hardening_user_list.users }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `hardening_user_list.users | selectattr('dir', 'equalto', '') | map(attribute='name') | join(', ')`
  - python: UndefinedError: "'hardening_user_list' is undefined"
  - crinja: Crinja::UndefinedError: "hardening_user_list is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ hardening_user_list.users | selectattr('dir', 'equalto', '') | map(attribute='name') | join(', ') }}\n X |    ^~~~~~~~~~~~~~~~~"
- kind=output `hardening_user_list.users | selectattr('group', 'equalto', False) | map(attribute='name') | join(', ')`
  - python: UndefinedError: "'hardening_user_list' is undefined"
  - crinja: Crinja::UndefinedError: "hardening_user_list is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ hardening_user_list.users | selectattr('group', 'equalto', False) | map(attribute='name') | join(', ') }}\n X |    ^~~~~~~~~~~~"
- kind=output `hardening_user_list.users | selectattr('uid', 'greaterthan', 999) | list`
  - python: UndefinedError: "'hardening_user_list' is undefined"
  - crinja: Crinja::UndefinedError: "hardening_user_list is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ hardening_user_list.users | selectattr('uid', 'greaterthan', 999) | list }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `hostvars[host].ansible_facts['host'] | default(hostvars[host].ansible_facts['fqdn']) | string`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: "hostvars is undefined.\ntemplate: <string>:1:51 .. 1:64\n\n 1 | {{ hostvars[host].ansible_facts['host'] | default(hostvars[host].ansible_facts['fqdn']) | string }}\n X |                                   "
- kind=output `hostvars[host].k3s_control_node | string`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host].k3s_control_node | string }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `hostvars[host].k3s_primary_control_node | default(False) | string`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host].k3s_primary_control_node | default(False) | string }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `hostvars[host].k3s_runtime_config`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host].k3s_runtime_config }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `hostvars[host].wireguard__fact_public_key`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host].wireguard__fact_public_key }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `hostvars[host].wireguard_address.split('/')[0]`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: "hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host].wireguard_address.split('/')[0] }}\n X |    ^~~~~~~~~~~~~\n"
- kind=output `hostvars[host].wireguard_allowed_ips`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host].wireguard_allowed_ips }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `hostvars[host].wireguard_dc['endpoint']`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: "hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host].wireguard_dc['endpoint'] }}\n X |    ^~~~~~~~~~~~~\n"
- kind=output `hostvars[host].wireguard_dc['port']`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: "hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host].wireguard_dc['port'] }}\n X |    ^~~~~~~~~~~~~\n"
- kind=output `hostvars[host].wireguard_endpoint`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host].wireguard_endpoint }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `hostvars[host].wireguard_persistent_keepalive`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host].wireguard_persistent_keepalive }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `hostvars[host].wireguard_port`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host].wireguard_port }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `hostvars[host].wireguard_preshared_key`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host].wireguard_preshared_key }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `hostvars[host][config_key] | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[host][config_key] | to_json }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `hostvars[inventory_hostname]['ansible_' + vault_iface]['ipv4']['address']`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: "hostvars is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ hostvars[inventory_hostname]['ansible_' + vault_iface]['ipv4']['address'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `hostvars[item].ansible_facts['hostname']`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: "hostvars is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ hostvars[item].ansible_facts['hostname'] }}\n X |    ^~~~~~~~~~~~~\n"
- kind=output `hostvars[k3s_control_delegate].ansible_facts['host'] | default(hostvars[k3s_control_delegate].ansible_facts['fqdn'])`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: "hostvars is undefined.\ntemplate: <string>:1:67 .. 1:96\n\n 1 | {{ hostvars[k3s_control_delegate].ansible_facts['host'] | default(hostvars[k3s_control_delegate].ansible_facts['fqdn']) }}\n X |            "
- kind=output `hostvars[server]['vault_api_addr'] |
      default(vault_protocol + '://' +
      hostvars[server]['ansible_' + hostvars[server]['ansible_default_ipv4']['interface']]['ipv4']['address'] + ':' + (vault_port|string))`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: "hostvars is undefined.\ntemplate: <string>:3:7 .. 3:22\n\n 1 | {{ hostvars[server]['vault_api_addr'] |\n 2 |       default(vault_protocol + '://' +\n 3 |       hostvars[server]['ansible_' + hostvars[server"
- kind=output `httpd_additionnal_modules + _httpd_packages[ansible_os_family] | default(_httpd_packages['default'])`
  - python: UndefinedError: "'_httpd_packages' is undefined"
  - crinja: Crinja::UndefinedError: "_httpd_packages is undefined.\ntemplate: <string>:1:77 .. 1:103\n\n 1 | {{ httpd_additionnal_modules + _httpd_packages[ansible_os_family] | default(_httpd_packages['default']) }}\n X |                    "
- kind=output `httpd_custom_modules_to_activate_with_command + _httpd_modules_to_activate_with_command[ansible_os_family] | default(_httpd_modules_to_activate_with_command['default'])`
  - python: UndefinedError: "'_httpd_modules_to_activate_with_command' is undefined"
  - crinja: Crinja::UndefinedError: '_httpd_modules_to_activate_with_command is undefined.\ntemplate: <string>:1:121 .. 1:171\n\n 1 | {{ httpd_custom_modules_to_activate_with_command + _httpd_modules_to_activate_with_command[ansible_os_fami'
- kind=output `interactive_user_list.users`
  - python: UndefinedError: "'interactive_user_list' is undefined"
  - crinja: Crinja::UndefinedError: 'interactive_user_list is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ interactive_user_list.users }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `invalid_checksum_files.stdout_lines | default([]) | join(', ')`
  - python: UndefinedError: "'invalid_checksum_files' is undefined"
  - crinja: Crinja::UndefinedError: "invalid_checksum_files is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ invalid_checksum_files.stdout_lines | default([]) | join(', ') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `invalid_group_owner_files.stdout_lines | join('\n')`
  - python: UndefinedError: "'invalid_group_owner_files' is undefined"
  - crinja: Crinja::UndefinedError: "invalid_group_owner_files is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ invalid_group_owner_files.stdout_lines | join('\\n') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `invalid_owner_files.stdout_lines | join('\n')`
  - python: UndefinedError: "'invalid_owner_files' is undefined"
  - crinja: Crinja::UndefinedError: "invalid_owner_files is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ invalid_owner_files.stdout_lines | join('\\n') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ipmi_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'ipmi_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'ipmi_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:45\n\n 1 | {{ ipmi_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `ipmi_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'ipmi_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'ipmi_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ ipmi_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item | from_json`
  - python: TemplateAssertionError: "No filter named 'from_json'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "from_json" registered\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ item | from_json }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `item.1.path`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:10\n\n 1 | {{ item.1.path }}\n X |    ^~~~~~\n'
- kind=output `item.access | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ item.access | default(omit) }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `item.access_log`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.access_log }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `item.allow_override`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ item.allow_override }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.append`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.append }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.append_privs | default(false)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ item.append_privs | default(false) }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `item.append_privs | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ item.append_privs | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `item.auth.file|default(item.id)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:27 .. 1:34\n\n 1 | {{ item.auth.file|default(item.id) }}\n X |                           ^~~~~~~\n'
- kind=output `item.auth.name|default(item.id)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:27 .. 1:34\n\n 1 | {{ item.auth.name|default(item.id) }}\n X |                           ^~~~~~~\n'
- kind=output `item.aws_access_key | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ item.aws_access_key | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.aws_auth_type | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ item.aws_auth_type | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.aws_credentials_profile | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ item.aws_credentials_profile | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.aws_custom_metrics_namespaces | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ item.aws_custom_metrics_namespaces | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.aws_default_region | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ item.aws_default_region | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.aws_secret_key | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ item.aws_secret_key | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.backend_url`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ item.backend_url }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `item.basicAuthPassword | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ item.basicAuthPassword | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.basicAuthUser | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ item.basicAuthUser | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.case_sensitive | default(false)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ item.case_sensitive | default(false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.certificate_file`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ item.certificate_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.collation | default('utf8_general_ci')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.collation | default('utf8_general_ci') }}\n X |    ^~~~~~~~~~~~~~~\n"
- kind=output `item.collation | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.collation | default(omit) }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `item.config`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.config }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.content`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ item.content }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `item.correction`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.correction }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `item.custom_log`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.custom_log }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `item.dashboard_id`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ item.dashboard_id }}\n X |    ^~~~~~~~~~~~~~~~~\n'
- kind=output `item.database | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ item.database | default(omit) }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `item.datasource`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.datasource }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `item.db`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:11\n\n 1 | {{ item.db }}\n X |    ^~~~~~~\n'
- kind=output `item.db | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ item.db | default(omit) }}\n X |    ^~~~~~~~\n'
- kind=output `item.dest`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ item.dest }}\n X |    ^~~~~~~~~\n'
- kind=output `item.dir`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ item.dir }}\n X |    ^~~~~~~~\n'
- kind=output `item.documentation`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ item.documentation }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `item.documentroot`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ item.documentroot }}\n X |    ^~~~~~~~~~~~~~~~~\n'
- kind=output `item.enabled | ternary('present', 'absent')`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ item.enabled | ternary('present', 'absent') }}\n X |    ^~~~~~~~~~~~~\n"
- kind=output `item.encoding | default('UTF-8')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ item.encoding | default('UTF-8') }}\n X |    ^~~~~~~~~~~~~~\n"
- kind=output `item.encoding | default('utf8')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ item.encoding | default('utf8') }}\n X |    ^~~~~~~~~~~~~~\n"
- kind=output `item.encoding | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ item.encoding | default(omit) }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `item.encrypted | default(false)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.encrypted | default(false) }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `item.encrypted | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.encrypted | default(omit) }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `item.error_log`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ item.error_log }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `item.error_page`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.error_page }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `item.extra_args | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ item.extra_args | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `item.extra_parameters|indent(4)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ item.extra_parameters|indent(4) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.fail_on_role | default(true)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ item.fail_on_role | default(true) }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `item.filename | default(item.url | basename)`
  - python: TemplateAssertionError: "No filter named 'basename'."
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:28 .. 1:37\n\n 1 | {{ item.filename | default(item.url | basename) }}\n X |                            ^~~~~~~~~\n'
- kind=output `item.filename|default(item.server_name.split(' ')[0] ~ '.conf')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:26 .. 1:42\n\n 1 | {{ item.filename|default(item.server_name.split(' ')[0] ~ '.conf') }}\n X |                          ^~~~~~~~~~~~~~~~\n"
- kind=output `item.force | default(false)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.force | default(false) }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.grant_option | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ item.grant_option | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `item.group.name`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.group.name }}\n X |    ^~~~~~~~~~\n'
- kind=output `item.host | default('localhost')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.host | default('localhost') }}\n X |    ^~~~~~~~~~\n"
- kind=output `item.host | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.host | default(omit) }}\n X |    ^~~~~~~~~~\n'
- kind=output `item.host_all | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ item.host_all | default(omit) }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `item.id`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:11\n\n 1 | {{ item.id }}\n X |    ^~~~~~~\n'
- kind=output `item.index | default('index.html index.htm')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.index | default('index.html index.htm') }}\n X |    ^~~~~~~~~~~\n"
- kind=output `item.initial_import`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ item.initial_import }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.ip|default('*')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:11\n\n 1 | {{ item.ip|default('*') }}\n X |    ^~~~~~~\n"
- kind=output `item.isDefault | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.isDefault | default(omit) }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `item.item`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ item.item }}\n X |    ^~~~~~~~~\n'
- kind=output `item.key`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ item.key }}\n X |    ^~~~~~~~\n'
- kind=output `item.latest`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.latest }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.lc_collate | default('en_US.UTF-8')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ item.lc_collate | default('en_US.UTF-8') }}\n X |    ^~~~~~~~~~~~~~~~\n"
- kind=output `item.lc_ctype | default('en_US.UTF-8')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ item.lc_ctype | default('en_US.UTF-8') }}\n X |    ^~~~~~~~~~~~~~\n"
- kind=output `item.line`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ item.line }}\n X |    ^~~~~~~~~\n'
- kind=output `item.listen | default('80')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ item.listen | default('80') }}\n X |    ^~~~~~~~~~~~\n"
- kind=output `item.location`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ item.location }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `item.login_host | default('localhost')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ item.login_host | default('localhost') }}\n X |    ^~~~~~~~~~~~~~~~\n"
- kind=output `item.login_password | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ item.login_password | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.login_unix_socket | default(postgresql_unix_socket_directories[0])`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'postgresql_unix_socket_directories is undefined.\ntemplate: <string>:1:37 .. 1:74\n\n 1 | {{ item.login_unix_socket | default(postgresql_unix_socket_directories[0]) }}\n X |                               '
- kind=output `item.login_user | default(postgresql_user)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ item.login_user | default(postgresql_user) }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `item.mode`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ item.mode }}\n X |    ^~~~~~~~~\n'
- kind=output `item.name`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ item.name }}\n X |    ^~~~~~~~~\n'
- kind=output `item.name | default(item)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.name | default(item) }}\n X |    ^~~~~~~~~~\n'
- kind=output `item.objs | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.objs | default(omit) }}\n X |    ^~~~~~~~~~\n'
- kind=output `item.option`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.option }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.options|join(' ')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ item.options|join(' ') }}\n X |    ^~~~~~~~~~~~\n"
- kind=output `item.owner | default(postgresql_user)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.owner | default(postgresql_user) }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.parameter`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ item.parameter }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `item.password | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ item.password | default(omit) }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `item.path`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ item.path }}\n X |    ^~~~~~~~~\n'
- kind=output `item.persistent`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.persistent }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `item.plugin | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ item.plugin | default(omit) }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `item.plugin_auth_string | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ item.plugin_auth_string | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.plugin_hash_string | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ item.plugin_hash_string | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.pool_listen | mandatory`
  - python: TemplateAssertionError: "No filter named 'mandatory'."
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ item.pool_listen | mandatory }}\n X |    ^~~~~~~~~~~~~~~~~\n'
- kind=output `item.pool_listen_allowed_clients | default('127.0.0.1', true)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ item.pool_listen_allowed_clients | default('127.0.0.1', true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `item.pool_name`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ item.pool_name }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `item.pool_name | mandatory`
  - python: TemplateAssertionError: "No filter named 'mandatory'."
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.pool_name | mandatory }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `item.pool_pm | default('dynamic', true)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ item.pool_pm | default('dynamic', true) }}\n X |    ^~~~~~~~~~~~~\n"
- kind=output `item.pool_pm_max_children | default(50, true)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ item.pool_pm_max_children | default(50, true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.pool_pm_max_requests | default(500, true)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ item.pool_pm_max_requests | default(500, true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.pool_pm_max_spare_servers | default(5, true)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ item.pool_pm_max_spare_servers | default(5, true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.pool_pm_min_spare_servers | default(5, true)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ item.pool_pm_min_spare_servers | default(5, true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.pool_pm_start_servers | default(5, true)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ item.pool_pm_start_servers | default(5, true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.pool_pm_status_path`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ item.pool_pm_status_path }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.pool_template | default('www.conf.j2', true)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ item.pool_template | default('www.conf.j2', true) }}\n X |    ^~~~~~~~~~~~~~~~~~~\n"
- kind=output `item.port | default(httpd_port)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.port | default(httpd_port) }}\n X |    ^~~~~~~~~~\n'
- kind=output `item.port | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.port | default(omit) }}\n X |    ^~~~~~~~~~\n'
- kind=output `item.port|default(80)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ item.port|default(80) }}\n X |    ^~~~~~~~~\n'
- kind=output `item.priv | default('*.*:USAGE')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.priv | default('*.*:USAGE') }}\n X |    ^~~~~~~~~~\n"
- kind=output `item.priv | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.priv | default(omit) }}\n X |    ^~~~~~~~~~\n'
- kind=output `item.privs | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.privs | default(omit) }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.regexp`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.regexp }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.remote`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.remote }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.remove if item.remove is defined else omit`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:19 .. 1:31\n\n 1 | {{ item.remove if item.remove is defined else omit }}\n X |                   ^~~~~~~~~~~~\n'
- kind=output `item.require`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ item.require }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `item.return`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.return }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.revision_id`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ item.revision_id }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `item.role_attr_flags | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ item.role_attr_flags | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.roles`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.roles }}\n X |    ^~~~~~~~~~\n'
- kind=output `item.root`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ item.root }}\n X |    ^~~~~~~~~\n'
- kind=output `item.schema | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ item.schema | default(omit) }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `item.section`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ item.section }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `item.server_name`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ item.server_name }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `item.server_name.split(' ')[0]`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ item.server_name.split(' ')[0] }}\n X |    ^~~~~~~~~~~~~~~~\n"
- kind=output `item.server_name_redirect`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ item.server_name_redirect }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.serveralias | join(' ')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ item.serveralias | join(' ') }}\n X |    ^~~~~~~~~~~~~~~~~\n"
- kind=output `item.servername`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ item.servername }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `item.session_role | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ item.session_role | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `item.setting`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ item.setting }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `item.split(' ')[0]`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.split(' ')[0] }}\n X |    ^~~~~~~~~~\n"
- kind=output `item.src`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ item.src }}\n X |    ^~~~~~~~\n'
- kind=output `item.src | basename`
  - python: TemplateAssertionError: "No filter named 'basename'."
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ item.src | basename }}\n X |    ^~~~~~~~~\n'
- kind=output `item.ssl.cert_name|default('server.crt')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ item.ssl.cert_name|default('server.crt') }}\n X |    ^~~~~~~~\n"
- kind=output `item.ssl.cert_path|default(openssl_certs_path)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ item.ssl.cert_path|default(openssl_certs_path) }}\n X |    ^~~~~~~~\n'
- kind=output `item.ssl.key_name|default('server.key')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ item.ssl.key_name|default('server.key') }}\n X |    ^~~~~~~~\n"
- kind=output `item.ssl.key_path|default(openssl_keys_path)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ item.ssl.key_path|default(openssl_keys_path) }}\n X |    ^~~~~~~~\n'
- kind=output `item.ssl.port|default(443)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ item.ssl.port|default(443) }}\n X |    ^~~~~~~~\n'
- kind=output `item.ssl_certificate_file`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ item.ssl_certificate_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.ssl_certificate_key_file`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ item.ssl_certificate_key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.ssl_port | default(httpd_ssl_port)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ item.ssl_port | default(httpd_ssl_port) }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `item.state | default('present')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.state | default('present') }}\n X |    ^~~~~~~~~~~\n"
- kind=output `item.state | default('yes')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.state | default('yes') }}\n X |    ^~~~~~~~~~~\n"
- kind=output `item.state | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.state | default(omit) }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.target | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ item.target | default(omit) }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `item.target_roles | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ item.target_roles | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `item.template | default('template0')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ item.template | default('template0') }}\n X |    ^~~~~~~~~~~~~~\n"
- kind=output `item.template|default('etc/nginx/sites-available/site.j2')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ item.template|default('etc/nginx/sites-available/site.j2') }}\n X |    ^~~~~~~~~~~~~\n"
- kind=output `item.template|default(nginx_vhost_template)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ item.template|default(nginx_vhost_template) }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `item.tls_requires | default({})`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ item.tls_requires | default({}) }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `item.type`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ item.type }}\n X |    ^~~~~~~~~\n'
- kind=output `item.type | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.type | default(omit) }}\n X |    ^~~~~~~~~~\n'
- kind=output `item.update_password | default('always')`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ item.update_password | default('always') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `item.update_password | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ item.update_password | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `item.url`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ item.url }}\n X |    ^~~~~~~~\n'
- kind=output `item.user | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.user | default(omit) }}\n X |    ^~~~~~~~~~\n'
- kind=output `item.username if item.username is defined else item`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:21 .. 1:35\n\n 1 | {{ item.username if item.username is defined else item }}\n X |                     ^~~~~~~~~~~~~~\n'
- kind=output `item.value`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ item.value }}\n X |    ^~~~~~~~~~\n'
- kind=output `item.value | to_nice_yaml(indent=2, sort_keys=False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.value | to_nice_yaml(indent=2, sort_keys=False) }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.value | to_nice_yaml(indent=2,sort_keys=False)`
  - python: TemplateAssertionError: "No filter named 'to_nice_yaml'."
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item.value | to_nice_yaml(indent=2,sort_keys=False) }}\n X |    ^~~~~~~~~~~\n'
- kind=output `item.version`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ item.version }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `item.version | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ item.version | default(omit) }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `item.virtualenv | default(false) | ternary(omit, pip_executable)`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ item.virtualenv | default(false) | ternary(omit, pip_executable) }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `item.virtualenv | default(omit)`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ item.virtualenv | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `item['dir']`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item['dir'] }}\n X |    ^~~~~~~~~~~\n"
- kind=output `item['item']['name']`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item['item']['name'] }}\n X |    ^~~~~~~~~~~\n"
- kind=output `item['json']['key']`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: "item is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ item['json']['key'] }}\n X |    ^~~~~~~~~~~\n"
- kind=output `item[0]`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:11\n\n 1 | {{ item[0] }}\n X |    ^~~~~~~\n'
- kind=output `item[1]`
  - python: UndefinedError: "'item' is undefined"
  - crinja: Crinja::UndefinedError: 'item is undefined.\ntemplate: <string>:1:4 .. 1:11\n\n 1 | {{ item[1] }}\n X |    ^~~~~~~\n'
- kind=output `job_result.files`
  - python: UndefinedError: "'job_result' is undefined"
  - crinja: Crinja::UndefinedError: 'job_result is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ job_result.files }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `k3s_arch_lookup[ansible_facts['architecture']].arch`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "k3s_arch_lookup is undefined.\ntemplate: <string>:1:4 .. 1:49\n\n 1 | {{ k3s_arch_lookup[ansible_facts['architecture']].arch }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `k3s_arch_lookup[ansible_facts['architecture']].suffix`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "k3s_arch_lookup is undefined.\ntemplate: <string>:1:4 .. 1:49\n\n 1 | {{ k3s_arch_lookup[ansible_facts['architecture']].suffix }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `k3s_check_packages[k3s_os_distribution_version]`
  - python: UndefinedError: "'k3s_check_packages' is undefined"
  - crinja: Crinja::UndefinedError: 'k3s_check_packages is undefined.\ntemplate: <string>:1:4 .. 1:51\n\n 1 | {{ k3s_check_packages[k3s_os_distribution_version] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `k3s_control_delegate | to_uuid`
  - python: TemplateAssertionError: "No filter named 'to_uuid'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "to_uuid" registered\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ k3s_control_delegate | to_uuid }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `k3s_control_delegate_raw.stdout.split(' @@@ ')[0]`
  - python: UndefinedError: "'k3s_control_delegate_raw' is undefined"
  - crinja: Crinja::UndefinedError: "k3s_control_delegate_raw is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ k3s_control_delegate_raw.stdout.split(' @@@ ')[0] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `k3s_control_token | default(k3s_slurped_cluster_token.content | b64decode)`
  - python: TemplateAssertionError: "No filter named 'b64decode'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "b64decode" registered\ntemplate: <string>:1:32 .. 1:77\n\n 1 | {{ k3s_control_token | default(k3s_slurped_cluster_token.content | b64decode) }}\n X |                                ^~'
- kind=output `k3s_control_token_content | default(k3s_control_token | default(k3s_control_delegate | to_uuid))`
  - python: TemplateAssertionError: "No filter named 'to_uuid'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "to_uuid" registered\ntemplate: <string>:1:68 .. 1:98\n\n 1 | {{ k3s_control_token_content | default(k3s_control_token | default(k3s_control_delegate | to_uuid)) }}\n X |              '
- kind=output `k3s_drain_command[ansible_version.string is version_compare('1.33', '>=')]`
  - python: TemplateAssertionError: "No test named 'version_compare'."
  - crinja: Crinja::UndefinedError: "k3s_drain_command is undefined.\ntemplate: <string>:1:4 .. 1:78\n\n 1 | {{ k3s_drain_command[ansible_version.string is version_compare('1.33', '>=')] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `k3s_latest_release.json.data`
  - python: UndefinedError: "'k3s_latest_release' is undefined"
  - crinja: Crinja::UndefinedError: 'k3s_latest_release is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ k3s_latest_release.json.data }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `k3s_running_controller_list[0]`
  - python: UndefinedError: "'k3s_running_controller_list' is undefined"
  - crinja: Crinja::UndefinedError: 'k3s_running_controller_list is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ k3s_running_controller_list[0] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `k3s_runtime_config['bind-address'] | default('127.0.0.1')`
  - python: UndefinedError: "'k3s_runtime_config' is undefined"
  - crinja: Crinja::UndefinedError: "k3s_runtime_config is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ k3s_runtime_config['bind-address'] | default('127.0.0.1') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `k3s_runtime_config['data-dir'] | default('/var/lib/rancher/k3s')`
  - python: UndefinedError: "'k3s_runtime_config' is undefined"
  - crinja: Crinja::UndefinedError: "k3s_runtime_config is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ k3s_runtime_config['data-dir'] | default('/var/lib/rancher/k3s') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `k3s_runtime_config['data-dir'] | default(k3s_data_dir)`
  - python: UndefinedError: "'k3s_runtime_config' is undefined"
  - crinja: Crinja::UndefinedError: "k3s_runtime_config is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ k3s_runtime_config['data-dir'] | default(k3s_data_dir) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `k3s_runtime_config['default-local-storage-path'] | default(omit)`
  - python: UndefinedError: "'k3s_runtime_config' is undefined"
  - crinja: Crinja::UndefinedError: "k3s_runtime_config is undefined.\ntemplate: <string>:1:4 .. 1:51\n\n 1 | {{ k3s_runtime_config['default-local-storage-path'] | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `k3s_runtime_config['https-listen-port'] | default('6443')`
  - python: UndefinedError: "'k3s_runtime_config' is undefined"
  - crinja: Crinja::UndefinedError: "k3s_runtime_config is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ k3s_runtime_config['https-listen-port'] | default('6443') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `k3s_runtime_config['https-listen-port'] | default(6443)`
  - python: UndefinedError: "'k3s_runtime_config' is undefined"
  - crinja: Crinja::UndefinedError: "k3s_runtime_config is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ k3s_runtime_config['https-listen-port'] | default(6443) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `k3s_runtime_config['node-ip']`
  - python: UndefinedError: "'k3s_runtime_config' is undefined"
  - crinja: Crinja::UndefinedError: "k3s_runtime_config is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ k3s_runtime_config['node-ip'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `k3s_service_env_vars[env_var]`
  - python: UndefinedError: "'k3s_service_env_vars' is undefined"
  - crinja: Crinja::UndefinedError: 'k3s_service_env_vars is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ k3s_service_env_vars[env_var] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `k3s_service_handler[ansible_facts['service_mgr']]`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "k3s_service_handler is undefined.\ntemplate: <string>:1:4 .. 1:53\n\n 1 | {{ k3s_service_handler[ansible_facts['service_mgr']] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `l.vault_address`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ l.vault_address }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `l.vault_cluster_address`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ l.vault_cluster_address }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_port`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ l.vault_port }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `l.vault_proxy_protocol_authorized_addrs`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ l.vault_proxy_protocol_authorized_addrs }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_proxy_protocol_behavior`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ l.vault_proxy_protocol_behavior }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_tls_cert_file`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ l.vault_tls_cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_tls_certs_path`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ l.vault_tls_certs_path }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_tls_cipher_suites`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ l.vault_tls_cipher_suites }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_tls_client_ca_file`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ l.vault_tls_client_ca_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_tls_disable | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ l.vault_tls_disable | bool | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_tls_disable_client_certs | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ l.vault_tls_disable_client_certs | bool | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_tls_key_file`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ l.vault_tls_key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_tls_min_version`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ l.vault_tls_min_version }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_tls_private_path`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ l.vault_tls_private_path }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_tls_require_and_verify_client_cert | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ l.vault_tls_require_and_verify_client_cert | bool | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_x_forwarded_for_authorized_addrs`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ l.vault_x_forwarded_for_authorized_addrs }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_x_forwarded_for_hop_skips`
  - python: UndefinedError: "'l' is undefined"
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ l.vault_x_forwarded_for_hop_skips }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_x_forwarded_for_reject_not_authorized | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:50\n\n 1 | {{ l.vault_x_forwarded_for_reject_not_authorized | bool | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `l.vault_x_forwarded_for_reject_not_present | bool | lower`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: Crinja::UndefinedError: 'l is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ l.vault_x_forwarded_for_reject_not_present | bool | lower }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `letsencrypt_cert_domains != (cert_item.domains | map('trim') | select('!=', '') | list | sort)`
  - python: UndefinedError: "'cert_item' is undefined"
  - crinja: Crinja::UndefinedError: "cert_item is undefined.\ntemplate: <string>:1:33 .. 1:51\n\n 1 | {{ letsencrypt_cert_domains != (cert_item.domains | map('trim') | select('!=', '') | list | sort) }}\n X |                                 "
- kind=output `letsencrypt_cert_domains_dirty.stdout | trim | split(' ') | map('trim') | select('!=', '') | list | sort`
  - python: TemplateAssertionError: "No filter named 'split'."
  - crinja: Crinja::UndefinedError: "letsencrypt_cert_domains_dirty is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ letsencrypt_cert_domains_dirty.stdout | trim | split(' ') | map('trim') | select('!=', '') | list | sort }}\n X |   "
- kind=output `line | regex_escape`
  - python: TemplateAssertionError: "No filter named 'regex_escape'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "regex_escape" registered\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ line | regex_escape }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `line | to_json | regex_escape`
  - python: TemplateAssertionError: "No filter named 'regex_escape'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "regex_escape" registered\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ line | to_json | regex_escape }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `location.backend_url`
  - python: UndefinedError: "'location' is undefined"
  - crinja: Crinja::UndefinedError: 'location is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ location.backend_url }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `location.location`
  - python: UndefinedError: "'location' is undefined"
  - crinja: Crinja::UndefinedError: 'location is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ location.location }}\n X |    ^~~~~~~~~~~~~~~~~\n'
- kind=output `lookup("file", item)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: ' is undefined\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ lookup("file", item) }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `lookup('env', 'AWS_ACCESS_KEY_ID') | default('', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ lookup('env', 'AWS_ACCESS_KEY_ID') | default('', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'AWS_DEFAULT_REGION') | default('us-east-1', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ lookup('env', 'AWS_DEFAULT_REGION') | default('us-east-1', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'AWS_DYNAMODB_ENDPOINT') | default('', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ lookup('env', 'AWS_DYNAMODB_ENDPOINT') | default('', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'AWS_DYNAMODB_READ_CAPACITY') | default('5', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:46\n\n 1 | {{ lookup('env', 'AWS_DYNAMODB_READ_CAPACITY') | default('5', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'AWS_DYNAMODB_TABLE') | default('vault-dynamodb-backend', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ lookup('env', 'AWS_DYNAMODB_TABLE') | default('vault-dynamodb-backend', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'AWS_DYNAMODB_WRITE_CAPACITY') | default('5', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ lookup('env', 'AWS_DYNAMODB_WRITE_CAPACITY') | default('5', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'AWS_KMS_ENDPOINT') | default('', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ lookup('env', 'AWS_KMS_ENDPOINT') | default('', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'AWS_SECRET_ACCESS_KEY') | default('', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ lookup('env', 'AWS_SECRET_ACCESS_KEY') | default('', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'AWS_SESSION_TOKEN') | default('', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ lookup('env', 'AWS_SESSION_TOKEN') | default('', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'CI')`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ lookup('env', 'CI') }}\n X |    ^~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'DYNAMODB_HA_ENABLED') | default('false', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ lookup('env', 'DYNAMODB_HA_ENABLED') | default('false', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'GH_TOKEN') | default(omit)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ lookup('env', 'GH_TOKEN') | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'GH_USER') | default(omit)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ lookup('env', 'GH_USER') | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'HOME')`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ lookup('env', 'HOME') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_ADDR') |
                     default(vault_tls_disable | ternary('http', 'https') ~ '://' ~ vault_addr ~ ':' ~ vault_port, true)`
  - python: TemplateAssertionError: "No filter named 'ternary'."
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ lookup('env', 'VAULT_ADDR') |\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |                      default(vault_tls_disable | ternary('http', 'https') ~ "
- kind=output `lookup('env', 'VAULT_AWSKMS_SEAL_KEY_ID') | default('', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ lookup('env', 'VAULT_AWSKMS_SEAL_KEY_ID') | default('', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_CACERT') |
                       default(vault_tls_config_path ~ '/' ~ vault_tls_ca_file if not (vault_tls_disable) else '', true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ lookup('env', 'VAULT_CACERT') |\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n 2 |                        default(vault_tls_config_path ~ '/' ~ vault_tls_c"
- kind=output `lookup('env', 'VAULT_ENTERPRISE') | default(false, true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ lookup('env', 'VAULT_ENTERPRISE') | default(false, true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_IFACE') | default(ansible_default_ipv4.interface, true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_default_ipv4 is undefined.\ntemplate: <string>:1:43 .. 1:73\n\n 1 | {{ lookup('env', 'VAULT_IFACE') | default(ansible_default_ipv4.interface, true) }}\n X |                                        "
- kind=output `lookup('env', 'VAULT_OCIKMS_CRYPTO_ENDPOINT') | default('', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:48\n\n 1 | {{ lookup('env', 'VAULT_OCIKMS_CRYPTO_ENDPOINT') | default('', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_OCIKMS_MANAGEMENT_ENDPOINT') | default('', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:52\n\n 1 | {{ lookup('env', 'VAULT_OCIKMS_MANAGEMENT_ENDPOINT') | default('', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_OCIKMS_SEAL_KEY_ID') | default('', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ lookup('env', 'VAULT_OCIKMS_SEAL_KEY_ID') | default('', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_RAFT_DATA_PATH') | default(vault_data_path, true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ lookup('env', 'VAULT_RAFT_DATA_PATH') | default(vault_data_path, true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_RAFT_NODE_ID') | default(inventory_hostname_short, true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ lookup('env', 'VAULT_RAFT_NODE_ID') | default(inventory_hostname_short, true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_SKIP_VERIFY') | default('', false)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ lookup('env', 'VAULT_SKIP_VERIFY') | default('', false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_TLS_CA_CRT') | default('ca.crt', true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ lookup('env', 'VAULT_TLS_CA_CRT') | default('ca.crt', true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_TLS_CERT_FILE') | default(('tls.crt' if (vault_install_hashi_repo) else 'server.crt'), true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ lookup('env', 'VAULT_TLS_CERT_FILE') | default(('tls.crt' if (vault_install_hashi_repo) else 'server.crt'), true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~"
- kind=output `lookup('env', 'VAULT_TLS_DIR') | default(('/opt/vault/tls' if (vault_install_hashi_repo) else '/etc/vault/tls'), true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ lookup('env', 'VAULT_TLS_DIR') | default(('/opt/vault/tls' if (vault_install_hashi_repo) else '/etc/vault/tls'), true) }}\n X |    ^~~~~~~~~~~~~~~~"
- kind=output `lookup('env', 'VAULT_TLS_DISABLE') | default(true, true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ lookup('env', 'VAULT_TLS_DISABLE') | default(true, true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_TLS_GOSSIP') | default(false, true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:36\n\n 1 | {{ lookup('env', 'VAULT_TLS_GOSSIP') | default(false, true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_TLS_KEY_FILE') | default(('tls.key' if (vault_install_hashi_repo) else 'server.key'), true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ lookup('env', 'VAULT_TLS_KEY_FILE') | default(('tls.key' if (vault_install_hashi_repo) else 'server.key'), true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~"
- kind=output `lookup('env', 'VAULT_TLS_MIN_VERSION') | default('tls12', true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ lookup('env', 'VAULT_TLS_MIN_VERSION') | default('tls12', true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_TLS_SRC_FILES') | default(role_path ~ '/files', true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ lookup('env', 'VAULT_TLS_SRC_FILES') | default(role_path ~ '/files', true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_TOKEN') | default(lookup('file', '~/.vault-token', errors='ignore'), true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:43 .. 1:92\n\n 1 | {{ lookup('env', 'VAULT_TOKEN') | default(lookup('file', '~/.vault-token', errors='ignore'), true) }}\n X |                                          "
- kind=output `lookup('env', 'VAULT_UI') | default(true, true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:28\n\n 1 | {{ lookup('env', 'VAULT_UI') | default(true, true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('env', 'VAULT_VERSION') | default('2.0.3', true)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ lookup('env', 'VAULT_VERSION') | default('2.0.3', true) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('file', '/path/to/id_rsa')`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:37\n\n 1 | {{ lookup('file', '/path/to/id_rsa') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('file', '/path/to/id_rsa.pub')`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ lookup('file', '/path/to/id_rsa.pub') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('file', 'tests/id_rsa')`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ lookup('file', 'tests/id_rsa') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('file', 'tests/id_rsa.pub')`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ lookup('file', 'tests/id_rsa.pub') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('file', vault_gkms_credentials_src_file)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:51\n\n 1 | {{ lookup('file', vault_gkms_credentials_src_file) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('fileglob', grafana_dashboards_dir + '/*.json', wantlist=True)`
  - python: UndefinedError: "'grafana_dashboards_dir' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:73\n\n 1 | {{ lookup('fileglob', grafana_dashboards_dir + '/*.json', wantlist=True) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `lookup('first_found', params)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ lookup('first_found', params) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('first_found', possible_files)`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ lookup('first_found', possible_files) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('template', 'config.runners.autoscaler/autoscaler.j2') if gitlab_runner.autoscaler is defined else omit`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:69 .. 1:94\n\n 1 | {{ lookup('template', 'config.runners.autoscaler/autoscaler.j2') if gitlab_runner.autoscaler is defined else omit }}\n X |             "
- kind=output `lookup('template', 'config.runners.autoscaler/fleeting.plugin.' ~ gitlab_runner.autoscaler.plugin.split('/')[-1].split(':')[0] ~ '.j2')`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:139\n\n 1 | {{ lookup('template', 'config.runners.autoscaler/fleeting.plugin.' ~ gitlab_runner.autoscaler.plugin.split('/')[-1].split(':')[0] ~ '.j2') }}\n X |  "
- kind=output `lookup('template', 'config.runners.docker.services.j2') if gitlab_runner.docker_services is defined else omit`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:63 .. 1:93\n\n 1 | {{ lookup('template', 'config.runners.docker.services.j2') if gitlab_runner.docker_services is defined else omit }}\n X |              "
- kind=output `lookup('template', 'config.runners.docker.services_devices.j2') if gitlab_runner.docker_services_devices is defined else omit`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:71 .. 1:109\n\n 1 | {{ lookup('template', 'config.runners.docker.services_devices.j2') if gitlab_runner.docker_services_devices is defined else omit }}\n "
- kind=output `lookup('template', 'config.runners.feature_flags.j2') if gitlab_runner.feature_flags is defined else omit`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:61 .. 1:89\n\n 1 | {{ lookup('template', 'config.runners.feature_flags.j2') if gitlab_runner.feature_flags is defined else omit }}\n X |                  "
- kind=output `lookup('template', 'config.runners.machine.autoscaling.j2') if gitlab_runner.machine_autoscaling is defined else omit`
  - python: UndefinedError: "'gitlab_runner' is undefined"
  - crinja: Crinja::UndefinedError: "gitlab_runner is undefined.\ntemplate: <string>:1:67 .. 1:101\n\n 1 | {{ lookup('template', 'config.runners.machine.autoscaling.j2') if gitlab_runner.machine_autoscaling is defined else omit }}\n X |     "
- kind=output `lookup('template', 'pam_faillock.j2')`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ lookup('template', 'pam_faillock.j2') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('template', 'pwquality.conf.j2')`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ lookup('template', 'pwquality.conf.j2') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `lookup('url', 'https://github.com/prometheus/prometheus/releases/download/v' + prometheus_version + '/sha256sums.txt', wantlist=True) | list`
  - python: UndefinedError: "'prometheus_version' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:136\n\n 1 | {{ lookup('url', 'https://github.com/prometheus/prometheus/releases/download/v' + prometheus_version + '/sha256sums.txt', wantlist=True) | list }}\n "
- kind=output `machine[attr] | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'machine is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ machine[attr] | to_json }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `master.File`
  - python: UndefinedError: "'master' is undefined"
  - crinja: Crinja::UndefinedError: 'master is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ master.File }}\n X |    ^~~~~~~~~~~\n'
- kind=output `master.Position`
  - python: UndefinedError: "'master' is undefined"
  - crinja: Crinja::UndefinedError: 'master is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ master.Position }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `matrix.ansible-version`
  - python: UndefinedError: "'matrix' is undefined"
  - crinja: Crinja::UndefinedError: 'matrix is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ matrix.ansible-version }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `matrix.command`
  - python: UndefinedError: "'matrix' is undefined"
  - crinja: Crinja::UndefinedError: 'matrix is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ matrix.command }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `matrix.config.image`
  - python: UndefinedError: "'matrix' is undefined"
  - crinja: Crinja::UndefinedError: 'matrix is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ matrix.config.image }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `matrix.config.tag`
  - python: UndefinedError: "'matrix' is undefined"
  - crinja: Crinja::UndefinedError: 'matrix is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ matrix.config.tag }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `matrix.distro`
  - python: UndefinedError: "'matrix' is undefined"
  - crinja: Crinja::UndefinedError: 'matrix is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ matrix.distro }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `matrix.distro.image`
  - python: UndefinedError: "'matrix' is undefined"
  - crinja: Crinja::UndefinedError: 'matrix is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ matrix.distro.image }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `matrix.distro.tag`
  - python: UndefinedError: "'matrix' is undefined"
  - crinja: Crinja::UndefinedError: 'matrix is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ matrix.distro.tag }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `matrix.experimental`
  - python: UndefinedError: "'matrix' is undefined"
  - crinja: Crinja::UndefinedError: 'matrix is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ matrix.experimental }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `matrix.playbook`
  - python: UndefinedError: "'matrix' is undefined"
  - crinja: Crinja::UndefinedError: 'matrix is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ matrix.playbook }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `matrix.prebuilt`
  - python: UndefinedError: "'matrix' is undefined"
  - crinja: Crinja::UndefinedError: 'matrix is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ matrix.prebuilt }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `matrix.scenario`
  - python: UndefinedError: "'matrix' is undefined"
  - crinja: Crinja::UndefinedError: 'matrix is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ matrix.scenario }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `memcached_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'memcached_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'memcached_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:50\n\n 1 | {{ memcached_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `memcached_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'memcached_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'memcached_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:49\n\n 1 | {{ memcached_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `mktemp_result.path`
  - python: UndefinedError: "'mktemp_result' is undefined"
  - crinja: Crinja::UndefinedError: 'mktemp_result is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ mktemp_result.path }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `mongodb_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'mongodb_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'mongodb_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:48\n\n 1 | {{ mongodb_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `mongodb_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'mongodb_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'mongodb_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ mongodb_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `mysql_anonymous_hosts.stdout_lines|default([])`
  - python: UndefinedError: "'mysql_anonymous_hosts' is undefined"
  - crinja: Crinja::UndefinedError: 'mysql_anonymous_hosts is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ mysql_anonymous_hosts.stdout_lines|default([]) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `mysql_cli_version.stdout | regex_search('\d+\.\d+\.\d+(-[a-zA-Z]+)?')`
  - python: TemplateAssertionError: "No filter named 'regex_search'."
  - crinja: Crinja::UndefinedError: "mysql_cli_version is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ mysql_cli_version.stdout | regex_search('\\d+\\.\\d+\\.\\d+(-[a-zA-Z]+)?') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `mysql_replication_user.host | default('%')`
  - python: UndefinedError: "'mysql_replication_user' is undefined"
  - crinja: Crinja::UndefinedError: "mysql_replication_user is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ mysql_replication_user.host | default('%') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `mysql_replication_user.name`
  - python: UndefinedError: "'mysql_replication_user' is undefined"
  - crinja: Crinja::UndefinedError: 'mysql_replication_user is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ mysql_replication_user.name }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `mysql_replication_user.password`
  - python: UndefinedError: "'mysql_replication_user' is undefined"
  - crinja: Crinja::UndefinedError: 'mysql_replication_user is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ mysql_replication_user.password }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `mysql_replication_user.priv | default('*.*:REPLICATION SLAVE,REPLICATION CLIENT')`
  - python: UndefinedError: "'mysql_replication_user' is undefined"
  - crinja: Crinja::UndefinedError: "mysql_replication_user is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ mysql_replication_user.priv | default('*.*:REPLICATION SLAVE,REPLICATION CLIENT') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `mysql_replication_user.tls_requires | default({})`
  - python: UndefinedError: "'mysql_replication_user' is undefined"
  - crinja: Crinja::UndefinedError: 'mysql_replication_user is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ mysql_replication_user.tls_requires | default({}) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `mysql_replication_user.update_password | default('always')`
  - python: UndefinedError: "'mysql_replication_user' is undefined"
  - crinja: Crinja::UndefinedError: "mysql_replication_user is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ mysql_replication_user.update_password | default('always') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `mysql_root_hosts.stdout_lines|default([])`
  - python: UndefinedError: "'mysql_root_hosts' is undefined"
  - crinja: Crinja::UndefinedError: 'mysql_root_hosts is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ mysql_root_hosts.stdout_lines|default([]) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `mysqld_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'mysqld_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'mysqld_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ mysqld_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `mysqld_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'mysqld_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'mysqld_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:46\n\n 1 | {{ mysqld_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `myuser.group | default(omit)`
  - python: UndefinedError: "'myuser' is undefined"
  - crinja: Crinja::UndefinedError: 'myuser is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ myuser.group | default(omit) }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `nameserver_check.stdout_lines | length`
  - python: UndefinedError: "'nameserver_check' is undefined"
  - crinja: Crinja::UndefinedError: 'nameserver_check is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ nameserver_check.stdout_lines | length }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `new_api_keys['results']`
  - python: UndefinedError: "'new_api_keys' is undefined"
  - crinja: Crinja::UndefinedError: "new_api_keys is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ new_api_keys['results'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `nginx_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'nginx_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'nginx_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:46\n\n 1 | {{ nginx_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `nginx_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'nginx_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'nginx_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:45\n\n 1 | {{ nginx_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `node_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'node_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'node_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:45\n\n 1 | {{ node_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `node_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'node_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'node_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ node_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `node_signing_key.dest`
  - python: UndefinedError: "'node_signing_key' is undefined"
  - crinja: Crinja::UndefinedError: 'node_signing_key is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ node_signing_key.dest }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `not lookup('env', 'ANSIBLE_DEBUG') | bool`
  - python: TemplateAssertionError: "No filter named 'bool'."
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:8 .. 1:37\n\n 1 | {{ not lookup('env', 'ANSIBLE_DEBUG') | bool }}\n X |        ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `ns.protect_home`
  - python: UndefinedError: "'ns' is undefined"
  - crinja: Crinja::UndefinedError: 'ns is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ ns.protect_home }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `omit if user.group is defined and user.group == user.username
            else (user.group if user.group is defined else (users_group if users_group else omit))`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:12 .. 1:23\n\n 1 | {{ omit if user.group is defined and user.group == user.username\n X |            ^~~~~~~~~~~\n 2 |             else (user.group if user.group is'
- kind=output `option['name'] ~ ' ' ~ option['value']`
  - python: UndefinedError: "'option' is undefined"
  - crinja: Crinja::UndefinedError: "option is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ option['name'] ~ ' ' ~ option['value'] }}\n X |    ^~~~~~~~~~~~~\n"
- kind=output `option['stig_id']`
  - python: UndefinedError: "'option' is undefined"
  - crinja: Crinja::UndefinedError: "option is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ option['stig_id'] }}\n X |    ^~~~~~~~~~~~~~~~~\n"
- kind=output `org.id`
  - python: UndefinedError: "'org' is undefined"
  - crinja: Crinja::UndefinedError: 'org is undefined.\ntemplate: <string>:1:4 .. 1:10\n\n 1 | {{ org.id }}\n X |    ^~~~~~\n'
- kind=output `org.name`
  - python: UndefinedError: "'org' is undefined"
  - crinja: Crinja::UndefinedError: 'org is undefined.\ntemplate: <string>:1:4 .. 1:12\n\n 1 | {{ org.name }}\n X |    ^~~~~~~~\n'
- kind=output `os_vars.varloader_marker | default('MISSING')`
  - python: UndefinedError: "'os_vars' is undefined"
  - crinja: Crinja::UndefinedError: "os_vars is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ os_vars.varloader_marker | default('MISSING') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `os_vars_prefixed.varloader_marker | default('MISSING')`
  - python: UndefinedError: "'os_vars_prefixed' is undefined"
  - crinja: Crinja::UndefinedError: "os_vars_prefixed is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ os_vars_prefixed.varloader_marker | default('MISSING') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `package.documentation`
  - python: UndefinedError: "'package' is undefined"
  - crinja: Crinja::UndefinedError: 'package is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ package.documentation }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `package.name`
  - python: UndefinedError: "'package' is undefined"
  - crinja: Crinja::UndefinedError: 'package is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ package.name }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `php_installed_apc_confs.results`
  - python: UndefinedError: "'php_installed_apc_confs' is undefined"
  - crinja: Crinja::UndefinedError: 'php_installed_apc_confs is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ php_installed_apc_confs.results }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `php_installed_opcache_confs.results`
  - python: UndefinedError: "'php_installed_opcache_confs' is undefined"
  - crinja: Crinja::UndefinedError: 'php_installed_opcache_confs is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ php_installed_opcache_confs.results }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `postgres_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'postgres_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'postgres_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:49\n\n 1 | {{ postgres_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `postgres_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'postgres_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'postgres_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:48\n\n 1 | {{ postgres_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `print_array('save', redis_save)`
  - python: UndefinedError: "'print_array' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ print_array('save', redis_save) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `printf "%.0f" $value`
  - python: TemplateSyntaxError: "expected token 'end of print statement', got 'string'"
  - crinja: Crinja::TemplateSyntaxError: 'Not implemented expression value `$`\ntemplate: <string>:1:18 .. 1:18\n\n 1 | {{ printf "%.0f" $value }}\n X |                  ^\n'
- kind=output `printf "%.2f" $value`
  - python: TemplateSyntaxError: "expected token 'end of print statement', got 'string'"
  - crinja: Crinja::TemplateSyntaxError: 'Not implemented expression value `$`\ntemplate: <string>:1:18 .. 1:18\n\n 1 | {{ printf "%.2f" $value }}\n X |                  ^\n'
- kind=output `private_ssh_host_keys.stdout_lines | default([])`
  - python: UndefinedError: "'private_ssh_host_keys' is undefined"
  - crinja: Crinja::UndefinedError: 'private_ssh_host_keys is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ private_ssh_host_keys.stdout_lines | default([]) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `prometheus_alert_rules_files | map('ansible.builtin.fileglob') | flatten | map('ansible.builtin.realpath')`
  - python: TemplateAssertionError: "No filter named 'flatten'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "ansible.builtin.fileglob" registered\ntemplate: <string>:1:4 .. 1:65\n\n 1 | {{ prometheus_alert_rules_files | map(\'ansible.builtin.fileglob\') | flatten | map(\'ansible.builtin.realpa'
- kind=output `prometheus_scrape_config_files | map('ansible.builtin.fileglob') | flatten | map('ansible.builtin.realpath')`
  - python: TemplateAssertionError: "No filter named 'flatten'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "ansible.builtin.fileglob" registered\ntemplate: <string>:1:4 .. 1:67\n\n 1 | {{ prometheus_scrape_config_files | map(\'ansible.builtin.fileglob\') | flatten | map(\'ansible.builtin.real'
- kind=output `prometheus_scrape_configs | json_query('[*][].file_sd_configs[*][].files[]')`
  - python: TemplateAssertionError: "No filter named 'json_query'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "json_query" registered\ntemplate: <string>:1:4 .. 1:80\n\n 1 | {{ prometheus_scrape_configs | json_query(\'[*][].file_sd_configs[*][].files[]\') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=output `prometheus_static_targets_files | map('ansible.builtin.fileglob') | flatten | map('ansible.builtin.realpath')`
  - python: TemplateAssertionError: "No filter named 'flatten'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "ansible.builtin.fileglob" registered\ntemplate: <string>:1:4 .. 1:68\n\n 1 | {{ prometheus_static_targets_files | map(\'ansible.builtin.fileglob\') | flatten | map(\'ansible.builtin.rea'
- kind=output `prometheus_targets | dict2items`
  - python: TemplateAssertionError: "No filter named 'dict2items'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "dict2items" registered\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ prometheus_targets | dict2items }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `prometheus_web_config.basic_auth_users`
  - python: UndefinedError: "'prometheus_web_config' is undefined"
  - crinja: Crinja::UndefinedError: 'prometheus_web_config is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ prometheus_web_config.basic_auth_users }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `prometheus_web_config.http_server_config`
  - python: UndefinedError: "'prometheus_web_config' is undefined"
  - crinja: Crinja::UndefinedError: 'prometheus_web_config is undefined.\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ prometheus_web_config.http_server_config }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `prometheus_web_config.tls_server_config`
  - python: UndefinedError: "'prometheus_web_config' is undefined"
  - crinja: Crinja::UndefinedError: 'prometheus_web_config is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ prometheus_web_config.tls_server_config }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `prometheus_web_listen_address.split(':')[1]`
  - python: UndefinedError: "'prometheus_web_listen_address' is undefined"
  - crinja: Crinja::UndefinedError: "prometheus_web_listen_address is undefined.\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ prometheus_web_listen_address.split(':')[1] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `public_ssh_host_keys.stdout_lines | default([])`
  - python: UndefinedError: "'public_ssh_host_keys' is undefined"
  - crinja: Crinja::UndefinedError: 'public_ssh_host_keys is undefined.\ntemplate: <string>:1:4 .. 1:38\n\n 1 | {{ public_ssh_host_keys.stdout_lines | default([]) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `pushgateway_tls_server_config.cert_file`
  - python: UndefinedError: "'pushgateway_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'pushgateway_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:43\n\n 1 | {{ pushgateway_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `pushgateway_tls_server_config.key_file`
  - python: UndefinedError: "'pushgateway_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'pushgateway_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ pushgateway_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `raft_peer.api_addr`
  - python: UndefinedError: "'raft_peer' is undefined"
  - crinja: Crinja::UndefinedError: 'raft_peer is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ raft_peer.api_addr }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `registered_gitlab_runner_names + [json_item['msg']]`
  - python: UndefinedError: "'json_item' is undefined"
  - crinja: Crinja::UndefinedError: "json_item is undefined.\ntemplate: <string>:1:38 .. 1:54\n\n 1 | {{ registered_gitlab_runner_names + [json_item['msg']] }}\n X |                                      ^~~~~~~~~~~~~~~~\n"
- kind=output `registered_runners_json_result.container.Output | trim('\n') | split('\n')`
  - python: TemplateAssertionError: "No filter named 'split'."
  - crinja: Crinja::UndefinedError: "registered_runners_json_result is undefined.\ntemplate: <string>:1:4 .. 1:44\n\n 1 | {{ registered_runners_json_result.container.Output | trim('\\n') | split('\\n') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
- kind=output `registered_runners_json_result.stderr_lines`
  - python: UndefinedError: "'registered_runners_json_result' is undefined"
  - crinja: Crinja::UndefinedError: 'registered_runners_json_result is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ registered_runners_json_result.stderr_lines }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `root_user_check.stdout_lines | join(', ')`
  - python: UndefinedError: "'root_user_check' is undefined"
  - crinja: Crinja::UndefinedError: "root_user_check is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ root_user_check.stdout_lines | join(', ') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `rpmverify_package_list.stdout_lines | default([])`
  - python: UndefinedError: "'rpmverify_package_list' is undefined"
  - crinja: Crinja::UndefinedError: 'rpmverify_package_list is undefined.\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ rpmverify_package_list.stdout_lines | default([]) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `rpmverify_task.ansible_job_id`
  - python: UndefinedError: "'rpmverify_task' is undefined"
  - crinja: Crinja::UndefinedError: 'rpmverify_task is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ rpmverify_task.ansible_job_id }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `rule.description`
  - python: UndefinedError: "'rule' is undefined"
  - crinja: Crinja::UndefinedError: 'rule is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ rule.description }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `rule.parameter`
  - python: UndefinedError: "'rule' is undefined"
  - crinja: Crinja::UndefinedError: 'rule is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ rule.parameter }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `rule.stig_id`
  - python: UndefinedError: "'rule' is undefined"
  - crinja: Crinja::UndefinedError: 'rule is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ rule.stig_id }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `rule.value`
  - python: UndefinedError: "'rule' is undefined"
  - crinja: Crinja::UndefinedError: 'rule is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ rule.value }}\n X |    ^~~~~~~~~~\n'
- kind=output `rule['deployer_notes']['content']`
  - python: UndefinedError: "'rule' is undefined"
  - crinja: Crinja::UndefinedError: "rule is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ rule['deployer_notes']['content'] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `rule['deployer_notes']['status'] | title`
  - python: UndefinedError: "'rule' is undefined"
  - crinja: Crinja::UndefinedError: "rule is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ rule['deployer_notes']['status'] | title }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `rule['description']['VulnDiscussion'] | addmonospace`
  - python: TemplateAssertionError: "No filter named 'addmonospace'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "addmonospace" registered\ntemplate: <string>:1:4 .. 1:56\n\n 1 | {{ rule[\'description\'][\'VulnDiscussion\'] | addmonospace }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~'
- kind=output `rule['id']`
  - python: UndefinedError: "'rule' is undefined"
  - crinja: Crinja::UndefinedError: "rule is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ rule['id'] }}\n X |    ^~~~~~~~~~\n"
- kind=output `rule['severity'] | title`
  - python: UndefinedError: "'rule' is undefined"
  - crinja: Crinja::UndefinedError: "rule is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ rule['severity'] | title }}\n X |    ^~~~~~~~~~~~~~~\n"
- kind=output `rule['title'] | replace("\n", " ") | indent(2, False)`
  - python: UndefinedError: "'rule' is undefined"
  - crinja: Crinja::UndefinedError: 'rule is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ rule[\'title\'] | replace("\\n", " ") | indent(2, False) }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `runners_config_toml_temp.path`
  - python: UndefinedError: "'runners_config_toml_temp' is undefined"
  - crinja: Crinja::UndefinedError: 'runners_config_toml_temp is undefined.\ntemplate: <string>:1:4 .. 1:33\n\n 1 | {{ runners_config_toml_temp.path }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `secrets.GALAXY_API_KEY`
  - python: UndefinedError: "'secrets' is undefined"
  - crinja: Crinja::UndefinedError: 'secrets is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ secrets.GALAXY_API_KEY }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `secrets.GITHUB_TOKEN`
  - python: UndefinedError: "'secrets' is undefined"
  - crinja: Crinja::UndefinedError: 'secrets is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ secrets.GITHUB_TOKEN }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `secrets.galaxy_api_key`
  - python: UndefinedError: "'secrets' is undefined"
  - crinja: Crinja::UndefinedError: 'secrets is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ secrets.galaxy_api_key }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `section | regex_escape`
  - python: TemplateAssertionError: "No filter named 'regex_escape'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "regex_escape" registered\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ section | regex_escape }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `service.enabled | default(true) | bool | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'service is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ service.enabled | default(true) | bool | to_json }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `service.name`
  - python: UndefinedError: "'service' is undefined"
  - crinja: Crinja::UndefinedError: 'service is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ service.name }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `service[attr] | to_json`
  - python: TemplateAssertionError: "No filter named 'to_json'."
  - crinja: Crinja::UndefinedError: 'service is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ service[attr] | to_json }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `setting.message`
  - python: UndefinedError: "'setting' is undefined"
  - crinja: Crinja::UndefinedError: 'setting is undefined.\ntemplate: <string>:1:4 .. 1:19\n\n 1 | {{ setting.message }}\n X |    ^~~~~~~~~~~~~~~\n'
- kind=output `setting.name`
  - python: UndefinedError: "'setting' is undefined"
  - crinja: Crinja::UndefinedError: 'setting is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ setting.name }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `shosts_dirs.files | map(attribute='path') | difference(security_rhel7_remove_shosts_exclude_dirs)`
  - python: TemplateAssertionError: "No filter named 'difference'."
  - crinja: Crinja::UndefinedError: "shosts_dirs is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ shosts_dirs.files | map(attribute='path') | difference(security_rhel7_remove_shosts_exclude_dirs) }}\n X |    ^~~~~~~~~~~~~~~~~~\n"
- kind=output `shosts_find.ansible_job_id`
  - python: UndefinedError: "'shosts_find' is undefined"
  - crinja: Crinja::UndefinedError: 'shosts_find is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ shosts_find.ansible_job_id }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `smartctl_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'smartctl_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'smartctl_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:49\n\n 1 | {{ smartctl_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `smartctl_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'smartctl_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'smartctl_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:48\n\n 1 | {{ smartctl_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `smokeping_prober_tls_server_config.cert_file`
  - python: UndefinedError: "'smokeping_prober_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'smokeping_prober_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:48\n\n 1 | {{ smokeping_prober_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `smokeping_prober_tls_server_config.key_file`
  - python: UndefinedError: "'smokeping_prober_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'smokeping_prober_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ smokeping_prober_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `startsWith(matrix.distro, 'debian')`
  - python: UndefinedError: "'matrix' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:4 .. 1:39\n\n 1 | {{ startsWith(matrix.distro, 'debian') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `steps.set-scenarios.outputs.scenarios`
  - python: UndefinedError: "'steps' is undefined"
  - crinja: Crinja::UndefinedError: 'steps is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ steps.set-scenarios.outputs.scenarios }}\n X |    ^~~~~~~~~\n'
- kind=output `systemd_exporter_tls_server_config.cert_file`
  - python: UndefinedError: "'systemd_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'systemd_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:48\n\n 1 | {{ systemd_exporter_tls_server_config.cert_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `systemd_exporter_tls_server_config.key_file`
  - python: UndefinedError: "'systemd_exporter_tls_server_config' is undefined"
  - crinja: Crinja::UndefinedError: 'systemd_exporter_tls_server_config is undefined.\ntemplate: <string>:1:4 .. 1:47\n\n 1 | {{ systemd_exporter_tls_server_config.key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `temp_runner_config.path`
  - python: UndefinedError: "'temp_runner_config' is undefined"
  - crinja: Crinja::UndefinedError: 'temp_runner_config is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ temp_runner_config.path }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `temp_runner_config_dir.path`
  - python: UndefinedError: "'temp_runner_config_dir' is undefined"
  - crinja: Crinja::UndefinedError: 'temp_runner_config_dir is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ temp_runner_config_dir.path }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `upstream.keepalive`
  - python: UndefinedError: "'upstream' is undefined"
  - crinja: Crinja::UndefinedError: 'upstream is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ upstream.keepalive }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `upstream.name`
  - python: UndefinedError: "'upstream' is undefined"
  - crinja: Crinja::UndefinedError: 'upstream is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ upstream.name }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `upstream.strategy`
  - python: UndefinedError: "'upstream' is undefined"
  - crinja: Crinja::UndefinedError: 'upstream is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ upstream.strategy }}\n X |    ^~~~~~~~~~~~~~~~~\n'
- kind=output `url_check.status | default('N/A')`
  - python: UndefinedError: "'url_check' is undefined"
  - crinja: Crinja::UndefinedError: "url_check is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ url_check.status | default('N/A') }}\n X |    ^~~~~~~~~~~~~~~~~\n"
- kind=output `user.append | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ user.append | default(omit) }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `user.authorized_keys`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ user.authorized_keys }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `user.authorized_keys | default([]) | join('\n')`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: "user is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ user.authorized_keys | default([]) | join('\\n') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n"
- kind=output `user.authorized_keys_exclusive | default(users_authorized_keys_exclusive)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:35\n\n 1 | {{ user.authorized_keys_exclusive | default(users_authorized_keys_exclusive) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `user.comment | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ user.comment | default(omit) }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `user.exclusive_keys | default(false)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:24\n\n 1 | {{ user.exclusive_keys | default(false) }}\n X |    ^~~~~~~~~~~~~~~~~~~~\n'
- kind=output `user.expires | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ user.expires | default(omit) }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `user.group if user.group is defined else (users_group if users_group else user.username)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:18 .. 1:29\n\n 1 | {{ user.group if user.group is defined else (users_group if users_group else user.username) }}\n X |                  ^~~~~~~~~~~\n'
- kind=output `user.group | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ user.group | default(omit) }}\n X |    ^~~~~~~~~~~\n'
- kind=output `user.groups | default([]) | join(',') or omit`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: "user is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ user.groups | default([]) | join(',') or omit }}\n X |    ^~~~~~~~~~~~\n"
- kind=output `user.groups|join(',') if user.groups is defined else users_groups|join(',')`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: "user is undefined.\ntemplate: <string>:1:29 .. 1:41\n\n 1 | {{ user.groups|join(',') if user.groups is defined else users_groups|join(',') }}\n X |                             ^~~~~~~~~~~~\n"
- kind=output `user.home | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ user.home | default(omit) }}\n X |    ^~~~~~~~~~\n'
- kind=output `user.home | default(users_home ~ '/' ~ user.username )`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: "user is undefined.\ntemplate: <string>:1:43 .. 1:57\n\n 1 | {{ user.home | default(users_home ~ '/' ~ user.username ) }}\n X |                                           ^~~~~~~~~~~~~~\n"
- kind=output `user.home | default(users_home ~ '/' ~ user.username)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: "user is undefined.\ntemplate: <string>:1:43 .. 1:56\n\n 1 | {{ user.home | default(users_home ~ '/' ~ user.username) }}\n X |                                           ^~~~~~~~~~~~~\n"
- kind=output `user.home_create | default(users_home_create)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ user.home_create | default(users_home_create) }}\n X |    ^~~~~~~~~~~~~~~~~\n'
- kind=output `user.home_files | default(users_home_files)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ user.home_files | default(users_home_files) }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `user.home_mode if user.home_mode is defined else users_home_mode`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:22 .. 1:37\n\n 1 | {{ user.home_mode if user.home_mode is defined else users_home_mode }}\n X |                      ^~~~~~~~~~~~~~~\n'
- kind=output `user.name`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ user.name }}\n X |    ^~~~~~~~~\n'
- kind=output `user.name | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ user.name | default(omit) }}\n X |    ^~~~~~~~~~\n'
- kind=output `user.name | replace(".", "dot")`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ user.name | replace(".", "dot") }}\n X |    ^~~~~~~~~~\n'
- kind=output `user.password | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ user.password | default(omit) }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `user.password_lock | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:23\n\n 1 | {{ user.password_lock | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~\n'
- kind=output `user.password_validity_days`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ user.password_validity_days }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `user.private_keys`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ user.private_keys }}\n X |    ^~~~~~~~~~~~~~~~~\n'
- kind=output `user.shell | default(users_shell | default(omit))`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ user.shell | default(users_shell | default(omit)) }}\n X |    ^~~~~~~~~~~\n'
- kind=output `user.shell | default(users_shell)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ user.shell | default(users_shell) }}\n X |    ^~~~~~~~~~~\n'
- kind=output `user.ssh_key`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ user.ssh_key }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `user.ssh_key_bits | default(users_ssh_key_bits)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ user.ssh_key_bits | default(users_ssh_key_bits) }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `user.ssh_key_generate | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ user.ssh_key_generate | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `user.ssh_key_password | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ user.ssh_key_password | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `user.ssh_key_type | default('rsa')`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: "user is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ user.ssh_key_type | default('rsa') }}\n X |    ^~~~~~~~~~~~~~~~~~\n"
- kind=output `user.ssh_key_type | default(users_ssh_key_type)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ user.ssh_key_type | default(users_ssh_key_type) }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `user.ssh_keys`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ user.ssh_keys }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `user.state | default('present')`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: "user is undefined.\ntemplate: <string>:1:4 .. 1:15\n\n 1 | {{ user.state | default('present') }}\n X |    ^~~~~~~~~~~\n"
- kind=output `user.sudo_options`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ user.sudo_options }}\n X |    ^~~~~~~~~~~~~~~~~\n'
- kind=output `user.system | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:16\n\n 1 | {{ user.system | default(omit) }}\n X |    ^~~~~~~~~~~~\n'
- kind=output `user.uid | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ user.uid | default(omit) }}\n X |    ^~~~~~~~~\n'
- kind=output `user.unauthorized_keys`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ user.unauthorized_keys }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `user.update_password | default(omit)`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ user.update_password | default(omit) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `user.username`
  - python: UndefinedError: "'user' is undefined"
  - crinja: Crinja::UndefinedError: 'user is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ user.username }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `v | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:13\n\n 1 | {{ v | quote }}\n X |    ^~~~~~~~~\n'
- kind=output `v | string | password_hash('bcrypt', ('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890' | shuffle(seed=inventory_hostname) | join)[:22], rounds=9)`
  - python: TemplateAssertionError: "No filter named 'password_hash'."
  - crinja: Exception: "password_hash: unsupported hashtype 'bcrypt' (supported: md5, sha256, sha512)"
- kind=output `v | to_nice_json`
  - python: TemplateAssertionError: "No filter named 'to_nice_json'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "to_nice_json" registered\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ v | to_nice_json }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `value | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ value | quote }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `value.backend`
  - python: UndefinedError: "'value' is undefined"
  - crinja: Crinja::UndefinedError: 'value is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ value.backend }}\n X |    ^~~~~~~~~~~~~\n'
- kind=output `value.host`
  - python: UndefinedError: "'value' is undefined"
  - crinja: Crinja::UndefinedError: 'value is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ value.host }}\n X |    ^~~~~~~~~~\n'
- kind=output `value.port`
  - python: UndefinedError: "'value' is undefined"
  - crinja: Crinja::UndefinedError: 'value is undefined.\ntemplate: <string>:1:4 .. 1:14\n\n 1 | {{ value.port }}\n X |    ^~~~~~~~~~\n'
- kind=output `vault_api_addr | urlsplit('hostname')`
  - python: TemplateAssertionError: "No filter named 'urlsplit'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "urlsplit" registered\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ vault_api_addr | urlsplit(\'hostname\') }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `vault_architecture_map[ansible_architecture]`
  - python: UndefinedError: "'vault_architecture_map' is undefined"
  - crinja: Crinja::UndefinedError: 'vault_architecture_map is undefined.\ntemplate: <string>:1:4 .. 1:48\n\n 1 | {{ vault_architecture_map[ansible_architecture] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `vault_http_status[check_result.status | string]`
  - python: UndefinedError: "'check_result' is undefined"
  - crinja: Crinja::UndefinedError: 'vault_http_status is undefined.\ntemplate: <string>:1:4 .. 1:51\n\n 1 | {{ vault_http_status[check_result.status | string] }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `vault_installation is failed or installed_vault_version.stdout != vault_version~('+ent' if vault_enterprise)`
  - python: TemplateAssertionError: "No test named 'failed'."
  - crinja: Crinja::UndefinedError: "installed_vault_version is undefined.\ntemplate: <string>:1:36 .. 1:67\n\n 1 | {{ vault_installation is failed or installed_vault_version.stdout != vault_version~('+ent' if vault_enterprise) }}\n X |     "
- kind=output `vault_installation.stdout`
  - python: UndefinedError: "'vault_installation' is undefined"
  - crinja: Crinja::UndefinedError: 'vault_installation is undefined.\ntemplate: <string>:1:4 .. 1:29\n\n 1 | {{ vault_installation.stdout }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `vault_redirect_address |
  default(hostvars[inventory_hostname]['ansible_' + vault_iface]['ipv4']['address'])`
  - python: UndefinedError: "'hostvars' is undefined"
  - crinja: Crinja::UndefinedError: "hostvars is undefined.\ntemplate: <string>:2:11 .. 2:38\n\n 1 | {{ vault_redirect_address |\n 2 |   default(hostvars[inventory_hostname]['ansible_' + vault_iface]['ipv4']['address']) }}\n X |           ^~~"
- kind=output `vault_rhsm_subscription_name | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:40\n\n 1 | {{ vault_rhsm_subscription_name | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `vhost.allow_override | default(apache_allow_override)`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:4 .. 1:25\n\n 1 | {{ vhost.allow_override | default(apache_allow_override) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `vhost.certificate_chain_file`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:4 .. 1:32\n\n 1 | {{ vhost.certificate_chain_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `vhost.certificate_file`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:4 .. 1:26\n\n 1 | {{ vhost.certificate_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `vhost.certificate_key_file`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ vhost.certificate_key_file }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `vhost.documentroot`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:4 .. 1:22\n\n 1 | {{ vhost.documentroot }}\n X |    ^~~~~~~~~~~~~~~~~~\n'
- kind=output `vhost.extra_parameters | indent(width=2, first=True)`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:4 .. 1:27\n\n 1 | {{ vhost.extra_parameters | indent(width=2, first=True) }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `vhost.options | default(apache_options)`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:4 .. 1:18\n\n 1 | {{ vhost.options | default(apache_options) }}\n X |    ^~~~~~~~~~~~~~\n'
- kind=output `vhost.serveradmin`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ vhost.serveradmin }}\n X |    ^~~~~~~~~~~~~~~~~\n'
- kind=output `vhost.serveralias`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:4 .. 1:21\n\n 1 | {{ vhost.serveralias }}\n X |    ^~~~~~~~~~~~~~~~~\n'
- kind=output `vhost.servername`
  - python: UndefinedError: "'vhost' is undefined"
  - crinja: Crinja::UndefinedError: 'vhost is undefined.\ntemplate: <string>:1:4 .. 1:20\n\n 1 | {{ vhost.servername }}\n X |    ^~~~~~~~~~~~~~~~\n'
- kind=output `wg_addr.split('/')[0]`
  - python: UndefinedError: "'wg_addr' is undefined"
  - crinja: Crinja::UndefinedError: "wg_addr is undefined.\ntemplate: <string>:1:4 .. 1:17\n\n 1 | {{ wg_addr.split('/')[0] }}\n X |    ^~~~~~~~~~~~~\n"
- kind=output `wireguard__register_config['content'] | b64decode |
             regex_findall(wireguard_ubuntu_use_netplan |
             ternary('key:\s*(.*)$', 'PrivateKey\s*=\s*(.*)$'), multiline=True) |
             first`
  - python: TemplateAssertionError: "No filter named 'regex_findall'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "regex_findall" registered\ntemplate: <string>:1:4 .. 3:79\n\n 1 | {{ wireguard__register_config[\'content\'] | b64decode |\n X |    ^\n 2 |              regex_findall(wireguard_ubuntu_us'
- kind=output `wireguard__register_private_key.stdout`
  - python: UndefinedError: "'wireguard__register_private_key' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard__register_private_key is undefined.\ntemplate: <string>:1:4 .. 1:42\n\n 1 | {{ wireguard__register_private_key.stdout }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `wireguard__register_public_key.stdout`
  - python: UndefinedError: "'wireguard__register_public_key' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard__register_public_key is undefined.\ntemplate: <string>:1:4 .. 1:41\n\n 1 | {{ wireguard__register_public_key.stdout }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `wireguard_interface | quote`
  - python: TemplateAssertionError: "No filter named 'quote'."
  - crinja: Crinja::FeatureLibrary::UnknownFeatureError: 'no filter with name "quote" registered\ntemplate: <string>:1:4 .. 1:31\n\n 1 | {{ wireguard_interface | quote }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `wireguard_unmanaged_peers[peer].allowed_ips`
  - python: UndefinedError: "'wireguard_unmanaged_peers' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard_unmanaged_peers is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ wireguard_unmanaged_peers[peer].allowed_ips }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `wireguard_unmanaged_peers[peer].endpoint`
  - python: UndefinedError: "'wireguard_unmanaged_peers' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard_unmanaged_peers is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ wireguard_unmanaged_peers[peer].endpoint }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `wireguard_unmanaged_peers[peer].persistent_keepalive`
  - python: UndefinedError: "'wireguard_unmanaged_peers' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard_unmanaged_peers is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ wireguard_unmanaged_peers[peer].persistent_keepalive }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `wireguard_unmanaged_peers[peer].preshared_key`
  - python: UndefinedError: "'wireguard_unmanaged_peers' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard_unmanaged_peers is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ wireguard_unmanaged_peers[peer].preshared_key }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `wireguard_unmanaged_peers[peer].public_key`
  - python: UndefinedError: "'wireguard_unmanaged_peers' is undefined"
  - crinja: Crinja::UndefinedError: 'wireguard_unmanaged_peers is undefined.\ntemplate: <string>:1:4 .. 1:34\n\n 1 | {{ wireguard_unmanaged_peers[peer].public_key }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `world_writable_dirs.stdout`
  - python: UndefinedError: "'world_writable_dirs' is undefined"
  - crinja: Crinja::UndefinedError: 'world_writable_dirs is undefined.\ntemplate: <string>:1:4 .. 1:30\n\n 1 | {{ world_writable_dirs.stdout }}\n X |    ^~~~~~~~~~~~~~~~~~~~~~~~~~\n'
- kind=output `{'GITHUB_TOKEN': lookup('ansible.builtin.env', 'GITHUB_TOKEN')} if (lookup('ansible.builtin.env', 'GITHUB_TOKEN')) else {}`
  - python: UndefinedError: "'lookup' is undefined"
  - crinja: Crinja::TypeError: " is undefined\ntemplate: <string>:1:72 .. 1:117\n\n 1 | {{ {'GITHUB_TOKEN': lookup('ansible.builtin.env', 'GITHUB_TOKEN')} if (lookup('ansible.builtin.env', 'GITHUB_TOKEN')) else {} }}\n X |              "
- kind=output `{'i386': '386',
                                      'x86_64': 'amd64',
                                      'aarch64': 'arm64',
                                      'armv7l': 'armv7',
                                      'armv6l': 'armv6'}.get(ansible_facts['architecture'], ansible_facts['architecture'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:5:62 .. 5:91\n\n 3 |                                       'aarch64': 'arm64',\n 4 |                                       'armv7l': 'armv7',\n 5 |          "
- kind=output `{'i386': '386',
                                     'x86_64': 'amd64',
                                     'aarch64': 'arm64',
                                     'armv7l': 'armv7',
                                     'armv6l': 'armv6'}.get(ansible_facts['architecture'], ansible_facts['architecture'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:5:61 .. 5:90\n\n 3 |                                      'aarch64': 'arm64',\n 4 |                                      'armv7l': 'armv7',\n 5 |            "
- kind=output `{'i386': '386',
                                    'x86_64': 'amd64',
                                    'aarch64': 'arm64',
                                    'armv7l': 'armv7',
                                    'armv6l': 'armv6'}.get(ansible_facts['architecture'], ansible_facts['architecture'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:5:60 .. 5:89\n\n 3 |                                     'aarch64': 'arm64',\n 4 |                                     'armv7l': 'armv7',\n 5 |              "
- kind=output `{'i386': '386',
                                   'x86_64': 'amd64',
                                   'aarch64': 'arm64',
                                   'armv7l': 'armv7',
                                   'armv6l': 'armv6'}.get(ansible_facts['architecture'], ansible_facts['architecture'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:5:59 .. 5:88\n\n 3 |                                    'aarch64': 'arm64',\n 4 |                                    'armv7l': 'armv7',\n 5 |                "
- kind=output `{'i386': '386',
                                  'x86_64': 'amd64',
                                  'aarch64': 'arm64',
                                  'armv7l': 'armv7',
                                  'armv6l': 'armv6'}.get(ansible_facts['architecture'], ansible_facts['architecture'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:5:58 .. 5:87\n\n 3 |                                   'aarch64': 'arm64',\n 4 |                                   'armv7l': 'armv7',\n 5 |                  "
- kind=output `{'i386': '386',
                                 'x86_64': 'amd64',
                                 'aarch64': 'arm64',
                                 'armv7l': 'armv7',
                                 'armv6l': 'armv6'}.get(ansible_facts['architecture'], ansible_facts['architecture'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:5:57 .. 5:86\n\n 3 |                                  'aarch64': 'arm64',\n 4 |                                  'armv7l': 'armv7',\n 5 |                    "
- kind=output `{'i386': '386',
                                'x86_64': 'amd64',
                                'aarch64': 'arm64',
                                'armv7l': 'armv7',
                                'armv6l': 'armv6'}.get(ansible_facts['architecture'], ansible_facts['architecture'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:5:56 .. 5:85\n\n 3 |                                 'aarch64': 'arm64',\n 4 |                                 'armv7l': 'armv7',\n 5 |                      "
- kind=output `{'i386': '386',
                               'x86_64': 'amd64',
                               'aarch64': 'arm64',
                               'armv7l': 'armv7',
                               'armv6l': 'armv6'}.get(ansible_facts['architecture'], ansible_facts['architecture'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:5:55 .. 5:84\n\n 3 |                                'aarch64': 'arm64',\n 4 |                                'armv7l': 'armv7',\n 5 |                        "
- kind=output `{'i386': '386',
                              'x86_64': 'amd64',
                              'aarch64': 'arm64',
                              'armv7l': 'armv7',
                              'armv6l': 'armv6'}.get(ansible_facts['architecture'], ansible_facts['architecture'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:5:54 .. 5:83\n\n 3 |                               'aarch64': 'arm64',\n 4 |                               'armv7l': 'armv7',\n 5 |                          "
- kind=output `{'i386': '386',
                            'x86_64': 'amd64',
                            'aarch64': 'arm64',
                            'armv7l': 'armv7',
                            'armv6l': 'armv6'}.get(ansible_facts['architecture'], ansible_facts['architecture'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:5:52 .. 5:81\n\n 3 |                             'aarch64': 'arm64',\n 4 |                             'armv7l': 'armv7',\n 5 |                             '"
- kind=output `{'i386': '386', 'x86_64': 'amd64', 'aarch64': 'arm64'}.get(ansible_facts['architecture'], ansible_facts['architecture'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:1:63 .. 1:92\n\n 1 | {{ {'i386': '386', 'x86_64': 'amd64', 'aarch64': 'arm64'}.get(ansible_facts['architecture'], ansible_facts['architecture']) }}\n X |   "
- kind=output `{'i386': 'i386',
                                 'x86_64': 'x86_64',
                                 'aarch64': 'arm64',
                                 'armv7l': 'armv7',
                                 'armv6l': 'armv6'}.get(ansible_facts['architecture'], ansible_facts['architecture'])`
  - python: UndefinedError: "'ansible_facts' is undefined"
  - crinja: Crinja::UndefinedError: "ansible_facts is undefined.\ntemplate: <string>:5:57 .. 5:86\n\n 3 |                                  'aarch64': 'arm64',\n 4 |                                  'armv7l': 'armv7',\n 5 |                    "
