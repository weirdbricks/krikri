require "json"

module Krikri
  # The one place the wordings apt.py produces while resolving package
  # NAMES live, and the one rule that picks between them. `apt:` and the
  # `package:` module's apt backend both have to reproduce them, because
  # both hand their name list to the same real apt.py - so the two plugins
  # carried a copy-pasted `no_package_msg` (and its 3-line comment) each,
  # and a fix at one site could not reach the other. Required by
  # plugins/apt.cr and plugins/package.cr.
  module AptPackageName
    # apt.py sends a name containing any of `*?[]!` through its fnmatch
    # expansion (`expand_pkgspec_from_fnmatches`), which fails a no-match
    # with the PLURAL "No package(s) matching 'X' available" (no "is"),
    # while a plain name it cannot find gets the singular wording. Which
    # of the two a failed task shows is decided here, so a name krikri
    # passes through unchanged (a literal `name: "['a', 'b']"` string
    # comma-splits into `['a'` - brackets make it a glob) gets the exact
    # message real prints.
    # package_status()'s cache-miss failure (and the fnmatch
    # no-match failure in AptPackageGlob): a direct fail_json in
    # real apt.py, so it carries neither cache key - the omit flag
    # is set here, at the one place every such exit goes through,
    # instead of keying off the message text in AptPlugin#execute.
    # Lives here because AptPackageGlob is shared with package.cr.
    private def no_package_result(name : String) : PluginResult
      @omit_cache_updated = true
      PluginResult.new(
        changed: false,
        failed: true,
        msg: no_package_msg(name)
      )
    end

    private def no_package_msg(name : String) : String
      if name.matches?(/[*?\[\]!]/)
        "No package(s) matching '#{name}' available"
      else
        "No package matching '#{name}' is available"
      end
    end

    # Ansible's list-typed package name options (`name:` on package/apt/dnf)
    # run module_utils/common/validation.py's check_type_list: a real list
    # arrives as a list, a whole-span `{{ list_var }}` container arg arrives
    # as double-quoted JSON (`["a","b"]`), and any other STRING splits on
    # commas only. ONLY valid JSON is decoded - never a Python-repr repair
    # pass: a literal `"['pkg1']"` string or a `{% if %}...{% else %}
    # ['pkg1']{% endif %}` block's rendered output is a plain STRING in
    # ansible-core because native typing needs the whole AST to be one
    # output node wrapping one expression. A role's
    # `"{{ base_packages }} + {{ extra_packages }}"` likewise renders two
    # repr strings joined by ` + `, still a plain string. So a bracket-shaped
    # string that is not valid JSON MUST still comma-split like any other
    # string: treating it as one atomic name left the whole
    # `['htop', ...] + [...]` text intact and made apt report that instead of
    # the first comma-split token `['htop'` (the glob no-match ansible
    # reports, issue #2979, live-verified vs ansible-core 2.21.6). Empty
    # comma segments are KEPT: ansible fails with "No package matching ''
    # is available" for one (live-verified for `name: ""`, leading, middle
    # and trailing commas).
    #
    # `decode_json: false` is for the NON_STRING_PARAM_PREFIX-marked "[]"
    # string (see plugins/package.cr), which is a native Python str, not an
    # empty list, and must stay one literal name.
    #
    # One parser for both `apt:` and `package:`'s apt backend: they hand
    # their name list to the same real apt.py, and keeping a copy in each
    # plugin is how the bracket branch here drifted from package.cr's.
    private def parse_package_name_list(name_param : String, decode_json : Bool = true) : Array(String)
      trimmed = name_param.strip
      if decode_json && trimmed.starts_with?('[') && trimmed.ends_with?(']')
        parsed = begin
          Array(String).from_json(trimmed)
        rescue
          nil
        end
        return parsed if parsed
      end
      trimmed.split(',').map(&.strip)
    end

    # install()'s own wording for a spec whose NAME python-apt's cache
    # answered for but whose requested version it cannot install - it
    # carries the SPEC ("name=version"), not the bare name, because real
    # formats `msg="no available installation candidate for %s" % package`.
    private def no_candidate_msg(spec : String) : String
      "no available installation candidate for #{spec}"
    end

    # Which of those two wordings an unsatisfiable spec gets. apt.py's
    # package_status() asks python-apt for cache[name] BEFORE it ever looks
    # at a pinned version, and python-apt raises KeyError (which
    # package_status turns into the "No package matching" fail_json) for a
    # name whose cache entry carries no versions unless some package
    # Provides: it. A name the cache answers for fails later, inside
    # install(), with no_candidate_msg. So one question decides both, and
    # every place that resolves a spec against the cache has to ask it the
    # same way:
    #   - no apt-cache policy stanza at all: unknown.
    #   - a `Candidate: (none)` stanza with no provider: unknown. apt
    #     prints that stub for a name other packages merely Depend: on, so
    #     issue #2326's azavea.python pin (`python=2.7.5-5ubuntu3` on a host
    #     where only python3 is packaged) looked like a known name with an
    #     unsatisfiable pin instead of a name apt has never had.
    #   - an installed name always answers: its own version sits in the
    #     cache's version table even when no repo carries it.
    private def apt_cache_unknown?(cached : Bool, candidate : String?, providers : Bool, installed : Bool) : Bool
      return false if installed
      return true unless cached
      candidate.nil? && !providers
    end
  end
end
