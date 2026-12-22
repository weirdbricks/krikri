require "./apt_package_name"

module Krikri
  # apt.py's `expand_pkgspec_from_fnmatches`, which every install/remove
  # path runs over its specs before resolving anything: a NAME carrying
  # any of `*?[]!` is fnmatched against the apt cache's own package
  # names, and each match is acted on in its place. A role's
  # `name: zabbix-agent2-plugin-*` therefore installs every plugin
  # package the configured repos carry, and a pattern that matches
  # nothing IS the plural failure - real fails it inside install()/
  # remove(), before any apt-get call.
  #
  # `apt:` and the `package:` module's apt backend hand their name list
  # to the same real apt.py, so both have to expand it. The machinery
  # lived only in plugins/apt.cr, which is how `package:` kept looking a
  # whole pattern up as one literal package name: an already-satisfied
  # `libaio1*` (real expands it to the installed libaio1t64) fell through
  # to apt-get's simulate run and reported changed in check mode where
  # Ansible reported ok (issue #2338). Kept in one place here because the
  # cache-reference filtering below (issue #1974) is subtle enough that a
  # second copy would drift.
  module AptPackageGlob
    private def expand_package_globs(packages : Array(String)) : PluginResult | Array(String)
      expanded = [] of String
      packages.each do |spec|
        base_name, _pinned_version = split_name_version(spec)
        unless base_name.matches?(/[*?\[\]!]/)
          expanded << spec
          next
        end
        matches = apt_cache_names_matching(base_name)
        if matches.empty?
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: no_package_msg(base_name)
          )
        end
        # Real's fnmatch.filter collects bare names out of the cache and
        # extends the spec list with those - a `=version` pin on the
        # pattern is dropped, never re-applied to the matches.
        expanded.concat(matches)
      end
      expanded
    end

    # apt.py's fnmatch target: python-apt's cache keys. `apt-cache
    # pkgnames` is the same cache's name listing, in the cache's own
    # (sorted) order, and `--all-names` widens it to every name the
    # cache otherwise only references - which real's iteration never
    # yields (see the filter below). Real also keeps an arch-qualified
    # name (`pkg:arch`) out of its fnmatch cache unless the pattern
    # itself carries a `:arch`, so `apt*` can only select native
    # packages while a pattern that names one keeps them.
    private def apt_cache_names_matching(pattern : String) : Array(String)
      probe = remote_exec("apt-cache pkgnames --all-names")
      return [] of String if probe[:exit_code] != 0
      regex = Regex.new("\\A#{apt_glob_regex_source(pattern)}\\z")
      names = [] of String
      probe[:stdout].to_s.each_line do |line|
        name = line.strip
        next if name.empty?
        next if !pattern.includes?(':') && name.includes?(':')
        names << name if name.matches?(regex)
      end
      names.sort!
      apt_cache_packages_only(names)
    end

    # python-apt's cache iteration - what real's fnmatch actually runs
    # over - only yields packages the cache holds at least one version
    # of. `apt-cache pkgnames --all-names` also lists names that exist
    # only as a dependency reference or a Provides: target: trixie's
    # vim-gnome has no versions at all, it survives only in gtimelog's
    # `Depends: vim-gnome`. Expanding `name: vim-g*` to that name made
    # this engine fail "No package matching 'vim-gnome' is available" in
    # check mode, one task before real ansible - which never selects the
    # name and installs vim-gtk3 and friends - ever fails (issue #1974,
    # kevinmagni.zabbix_agent2's `zabbix-agent2-plugin-*` install).
    # `apt-cache policy` tells the two apart in ONE batched probe: a
    # name's own stanza carries a Version table only when the cache has
    # versions for it (a dpkg-status-only package's own version is a row
    # there too, and the exact-stanza rule keeps the regex fallback's
    # foreign stanzas out).
    private def apt_cache_packages_only(names : Array(String)) : Array(String)
      return names if names.empty?
      probe = remote_exec("apt-cache policy #{names.map { |name| shell_single_quote(name) }.join(" ")} 2>/dev/null")
      output = probe[:stdout].to_s
      names.select { |name| apt_policy_stanza_has_versions?(output, name) }
    end

    private def apt_policy_stanza_has_versions?(output : String, name : String) : Bool
      stanza = exact_policy_stanza(output, name)
      start = stanza.index(&.includes?("Version table:")) || return false
      stanza[(start + 1)..].any? { |line| !line.strip.empty? }
    end

    # Only the requested name's OWN stanza may answer for it. apt-cache
    # falls back to an unanchored POSIX regex over every package name
    # when no package carries the argument exactly, so `apt-cache policy
    # python3.6` on jammy prints libcasa-python3-6's stanza - candidate
    # and all - ahead of the two dead python3.6 remnants. Reading the
    # first Candidate: line in that output made a name python-apt's
    # exact cache lookup can't find look installable, and apt-get's own
    # regex fallback then really installed the unrelated package
    # (issue #1413, allenluce.python3: `python3.6` reported changed
    # instead of "No package matching 'python3.6' is available", and the
    # warm rerun "ok" because that package was already in place).
    private def exact_policy_stanza(output : String, name : String) : Array(String)
      # apt-cache reports an arch-qualified request under the bare
      # package name (`policy libc6:amd64` prints "libc6:").
      wanted = [name, name.split(':').first]
      stanza = [] of String
      found = false
      output.each_line do |line|
        header = line.rstrip
        if !header.empty? && !line.starts_with?(' ') && !line.starts_with?('\t') && header.ends_with?(':')
          found = wanted.includes?(header.rchop(':'))
          next
        end
        stanza << line if found
      end
      stanza
    end

    # Python fnmatch.translate for the apt name match: `*`, `?` and a
    # bracketed class are the only specials (a leading `!` inside the
    # brackets negates it, as in shell), everything else is literal -
    # `!` outside a class included.
    private def apt_glob_regex_source(pattern : String) : String
      String.build do |out_io|
        i = 0
        while i < pattern.size
          char = pattern[i]
          case char
          when '*'
            out_io << ".*"
            i += 1
          when '?'
            out_io << "."
            i += 1
          when '['
            close = pattern.index(']', i + 1)
            body = close ? pattern[(i + 1)...close] : ""
            # An empty (`[]`) or negated-but-empty (`[!]`) class is not
            # a class at all in fnmatch - the bracket is literal there.
            if close && !body.empty? && body != "!"
              if body.starts_with?('!')
                out_io << "[^" << body.lchop('!')
              else
                out_io << '[' << body
              end
              out_io << ']'
              i = close + 1
            else
              out_io << "\\["
              i += 1
            end
          else
            out_io << Regex.escape(char.to_s)
            i += 1
          end
        end
      end
    end
  end
end
