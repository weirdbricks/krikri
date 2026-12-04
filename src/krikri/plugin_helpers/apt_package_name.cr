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
    private def no_package_msg(name : String) : String
      if name.matches?(/[*?\[\]!]/)
        "No package(s) matching '#{name}' available"
      else
        "No package matching '#{name}' is available"
      end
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
