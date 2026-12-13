module Krikri
  module PluginHelpers
    # ansible/module_utils/yumdnf.py's listify_comma_sep_strings_in_list ends
    # with `if some_list == [""]: return []`, and the dnf, yum and dnf5
    # modules all share that helper - so a request that is EXACTLY one empty
    # name becomes no request at all. `name: ""` is what a role default of
    # `""` or an unset `lookup('env', ...)` hands such a task, and real
    # ansible answers it as the nameless invocation: "Nothing to do", or the
    # update_cache-only path when the task asked for a cache refresh - never
    # a package operation. Live-verified against ansible-core 2.21.6 on
    # Rocky 9: `package: {name: ""}` and `dnf: {name: ""}` both report
    # {"msg": "Nothing to do", "changed": false, "results": [], "rc": 0}
    # (issue #2469, sfromm.postgresql's `package: name={{
    # postgresql_yum_repo_url }}` over its `""` default).
    #
    # The collapse is narrow on purpose: `name: ","` is two empty segments,
    # not one empty name, and real still fails it with "Failed to install
    # some of the specified packages". apt's module has no yumdnf helper at
    # all and fails "No package matching '' is available" for any empty
    # name, which is why only the RPM family consults this rule.
    #
    # Spelled once for every caller - the dnf/yum/dnf5 plugins' own
    # parse_package_names and the package action-plugin's dispatcher used to
    # carry (or lack) their own copy of the rule.
    module YumdnfNameRequest
      def self.collapse(names : Array(String)) : Array(String)
        names == [""] ? [] of String : names
      end
    end
  end
end
