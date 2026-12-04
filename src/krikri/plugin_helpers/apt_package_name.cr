module Krikri
  # The one place the wordings apt.py produces while resolving package
  # NAMES live. `apt:` and the `package:` module's apt backend both have to
  # reproduce them, because both hand their name list to the same real
  # apt.py - so the two plugins carried a copy-pasted `no_package_msg`
  # (and its 3-line comment) each, and a fix at one site could not reach
  # the other. Required by plugins/apt.cr and plugins/package.cr.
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
  end
end
