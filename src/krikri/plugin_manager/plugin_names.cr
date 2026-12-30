require "../plugin_manager"

module Krikri
  class PluginManager
    # Strips the FQCN collection prefix a module name may carry
    # (`ansible.builtin.debug` -> `debug`) down to the bare name used to
    # look up both the plugin binary and the upload/full-vars predicates
    # below. Shared by every call site so the stripped namespace stays in
    # one place.
    def self.simple_plugin_name(module_name : String) : String
      # The pattern lives in RuntimePluginRegistry so the external-plugin
      # namespace ban (issue #1755) cannot drift from what is stripped
      # here. Its dots are escaped so `community.` cannot also match
      # `communityXgeneral.`.
      module_name.sub(RuntimePluginRegistry::STRIPPED_NAMESPACE, "")
    end

    # The `vars` payload of every pruned (non-full-vars) plugin config -
    # what build_plugin_config sends over the wire instead of the whole
    # vars context.
    #
    # It must be enough, together with the config's own `host` entry, for
    # the plugin PROCESS to resolve the same ConnectionSettings its own
    # SSH calls dial with: the ansible_ssh_* args are the load-bearing
    # half of issue #2 - a controller-only plugin (fetch's remote read,
    # wait_for_connection's connection probe) runs as its own process and
    # dials back out over ssh itself, so without ansible_ssh_common_args/
    # ansible_ssh_extra_args in here its transport resolved an empty
    # args list and ssh walked every agent identity instead of honoring
    # `-o IdentitiesOnly=yes` ("Too many authentication failures").
    # ansible_user/ansible_port/ansible_host do NOT need to repeat here:
    # build_plugin_config writes their resolved values into the `host`
    # entry ConnectionSettings falls back to.
    #
    # Deliberately NOT the password keys (ansible_password/
    # ansible_ssh_pass/...): this JSON is also what crosses the wire to
    # the REMOTE plugin binary, and a controller credential must not be
    # shipped to the target - remote dispatch never dials out, so it has
    # no use for one anyway. A controller-only plugin with PASSWORD auth
    # therefore still cannot resolve a password in-process; that gap is
    # outside issue #2's key/agent-auth scope.
    WIRE_VAR_KEYS = [
      "ansible_connection", "ansible_host",
      "ansible_ssh_private_key_file", "ansible_private_key_file",
      "ansible_ssh_common_args", "ansible_ssh_extra_args",
      # A controller-only plugin's dial-out must spawn the same ssh binary
      # the controller itself would (issue #1483); a path carries no
      # secret, so shipping it to the remote binary is harmless.
      "ansible_ssh_executable",
      # Controller-only plugins rebuild their own SSH connection and run
      # remote commands through the same shell executable (issue #3048).
      "ansible_shell_executable",
      # The shell plugin's remote_tmp option decides where copy/template
      # stage their source and where module tmpdirs live; the target-side
      # binary cannot read the controller's ANSIBLE_REMOTE_TMP/ansible.cfg,
      # so the executor resolves those tiers and ships the value here
      # (issue #3749).
      "ansible_remote_tmp",
      "playbook_dir", "ansible_pkg_mgr",
      # The interpreter keys the mysql_* plugins' driver gate probes with
      # (mysql_connection.cr): a task pinning ansible_python_interpreter
      # decides which Python's driver set the gate must ask, the way real
      # ansible runs the module payload under exactly that interpreter -
      # and discovered_interpreter_python is the discovery fact the gate
      # falls back to. pip.cr documents wanting both of these from its
      # vars too (its candidate order starts with them), so forwarding
      # them here serves it the same way.
      "ansible_python_interpreter", "discovered_interpreter_python",
      # fetch's flat: false layout names the PLAY host's inventory name in
      # the destination path, and under `delegate_to:` that is not the
      # host entry's name (which carries the delegate) - see
      # FetchPlugin#dest_host_name / issue #1502.
      "inventory_hostname",
    ]

    # The aws_ssm connection options a controller-only plugin's own
    # dial-out needs to resolve the same SsmSettings the executor used.
    # fetch: runs on the controller and opens its own SSM session for the
    # remote read/checksum, so without these it fell back to the public
    # AWS endpoint with no region/endpoint override and its existence
    # check failed with a misleading "remote file does not exist".
    # Non-secret values only: this JSON also crosses the session to every
    # REMOTE plugin binary (which sees ansible_connection=local and never
    # dials out, so it has no use for them either).
    SSM_WIRE_VAR_KEYS = [
      "ansible_aws_ssm_instance_id",
      "ansible_aws_ssm_region",
      "ansible_aws_ssm_profile",
      "ansible_aws_ssm_document",
      "ansible_aws_ssm_timeout",
      "ansible_aws_ssm_retries",
      "ansible_aws_ssm_endpoint_url",
      "ansible_shell_type",
    ]

    # Static credentials from the connection options. Added ONLY for a
    # CONTROLLER-ONLY plugin: that config is handed to a local plugin
    # process on stdin. A remote plugin's config crosses the session, and
    # a controller credential must never be shipped there - the same rule
    # that keeps the SSH password keys out of WIRE_VAR_KEYS.
    SSM_CREDENTIAL_WIRE_VAR_KEYS = [
      "ansible_aws_ssm_access_key_id",
      "ansible_aws_ssm_secret_access_key",
      "ansible_aws_ssm_session_token",
      "aws_access_key_id",
      "aws_secret_access_key",
    ]

    # Same @@local_md5_cache contract (computed once per distinct local
    # file per process), but aware that build.sh's fat plugin binary
    # means many DIFFERENT plugin names now resolve to the SAME
    # underlying file (hardlinked, see build_fat_plugin's own comment in
    # build.sh) - a naive per-path cache still re-hashes that one file
    # once per name (measured: dozens of `md5sum` calls against the same ~15 MB
    # fat binary took ~1.6s real time - real, avoidable cost before any
    # SSH round trip even starts). `File.same?` (a cheap stat-based
    # device+inode comparison, no file content read) checks the small
    # set of already-seen DISTINCT files first; only a genuinely new file
    # pays the real `Digest::MD5` read.
    private def self.cached_md5(path : String) : String
      if md5 = @@local_md5_cache[path]?
        return md5
      end

      @@local_md5_representatives.each do |repr_path, repr_md5|
        if File.same?(path, repr_path)
          @@local_md5_cache[path] = repr_md5
          return repr_md5
        end
      end

      md5 = Digest::MD5.new.file(path).hexfinal
      @@local_md5_cache[path] = md5
      @@local_md5_representatives[path] = md5
      md5
    end
  end
end
