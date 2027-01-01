require "set"

module Krikri
  # The single source of truth for krikri's filter NAME inventory.
  #
  # Three views have to agree: FilterEngine's hand-rolled `case filter_name`
  # dispatch, the KNOWN_FILTER_NAMES set ConditionalEvaluator's compile-time
  # filter pre-pass checks, and the filters registered on the krikri-jinja
  # engine (krikri_jinja_filters.cr). DISPATCH below is the one table the
  # hand-rolled view derives from; test/unit/filter_name_sync_test.cr pins
  # the dispatch branches, KNOWN_FILTER_NAMES and the engine registrations to
  # it, modulo the documented ENGINE_ONLY and DELETED lists.
  module FilterNames
    # Every filter name the hand-rolled dispatch accepts, including the
    # ansible.utils FQCN spellings it implements and the community.general
    # bare aliases it strips. The dispatch's own branches are pinned to this
    # table by the sync spec, and KNOWN_FILTER_NAMES is derived from it.
    #
    # Deliberately EXCLUDES names the dispatch doesn't actually implement
    # (the select()-style test names like equalto/match/truthy that
    # #item_matches_test? handles for select/reject arguments but that are
    # not themselves top-level filters) - advertising one of those here would
    # make the pre-pass silently pass a `when:` that still hard-fails the
    # moment its clause is actually evaluated, the exact inconsistency the
    # pre-pass exists to eliminate. (to_nice_yaml used to sit in that
    # exclusion list too, but joined the dispatch itself once lazy-leaf
    # deferral needed its fail-on-access guard.)
    #
    # Every BARE ansible.utils ipaddr-family name (ipaddr/ipv4/ipv6/
    # ipsubnet/ipmath/next_nth_usable/previous_nth_usable/network_in_network/
    # network_in_usable/ip4_hex/nthhost/ipwrap) is absent from this table:
    # collection filters, not core, and the ansible.netcommon release
    # krikri pins (8.1.0) provides no ipaddr plugin and no redirect to
    # ansible.utils, so a `when:` using the bare spelling hard-fails
    # "No filter named 'x'." like ansible-core does (issues #134, #335 and
    # #2064 - bertvv.bind's template only rendered bare ipaddr because a
    # NEWER netcommon redirects it). The ansible.netcommon FQCN spellings of
    # the same three names are absent too: that release ships no such plugin
    # either, so real fails "No filter named 'ansible.netcommon.ipaddr'."
    # even inside a never-executed for loop (issue #2499). The ansible.utils
    # FQCN spellings (`ansible.utils.ipaddr` etc., ipwrap included) ARE
    # listed - the dispatch accepts them, and the pre-pass must not disagree
    # with the dispatch.
    DISPATCH = %w[
      fileglob realpath default d upper lower capitalize title trim
      dirname basename win_dirname win_basename win_splitdrive
      length count replace split sort unique version_sort
      flatten reverse join list first last min max int float string
      bool abs map select reject selectattr rejectattr to_datetime sum combine
      dict2items items2dict regex_search regex_findall regex_replace
      hash password_hash type_debug to_json urlencode b64encode b64decode
      from_json from_yaml json_query to_yaml checksum union path_join
      splitext urldecode urlsplit zip zip_longest product regex_escape
      to_nice_json to_nice_yaml human_readable human_to_bytes md5
      sha1 expanduser expandvars normpath relpath commonpath log pow
      to_uuid symmetric_difference combinations permutations
      rekey_on_member extract from_yaml_all vault unvault ternary
      intersect difference lists_mergeby random
      strftime format escape e
      ansible.utils.ipaddr ansible.utils.ipv4 ansible.utils.ipv6
      ansible.utils.ipsubnet ansible.utils.ipmath
      ansible.utils.next_nth_usable ansible.utils.previous_nth_usable
      ansible.utils.network_in_network ansible.utils.network_in_usable
      ansible.utils.ip4_hex ansible.utils.nthhost ansible.utils.ipwrap
    ]

    # Documented deletions: names real ansible-core 2.21.6 rejects on this
    # tree (Jinja2 has only `trim`, the installed community.general ships
    # no netmask_to_cidr and its 12.5.0 lists_mergeby filter module exports
    # only `lists_mergeby` - `list_mergeby` is a helper function, not a
    # filter, and map_format is a nephelaiio.plugins collection
    # filter only available when a role's filter_plugins supplies it), bare
    # and FQCN spellings alike, with "No filter named 'x'." (issues #2737 and
    # #3803, live-verified). Listed explicitly so the sync spec asserts none of
    # them reappear in any view by accident.
    DELETED = %w[strip netmask_to_cidr list_mergeby map_format]

    # Engine-only filter names registered on the krikri-jinja shared engine
    # but intentionally absent from the hand-rolled dispatch table: Jinja2
    # builtins the hand-rolled evaluator delegates to the engine for, the
    # Python-interop helpers, and krikri's engine-side-only Ansible filters
    # (comment, community.crypto.*, mandatory, quote, root, shuffle,
    # splitlines, subelements, pytruthy). The sync spec pins the engine's
    # registered filter set to DISPATCH + this list so a new registration
    # cannot drift silently.
    ENGINE_ONLY = %w[
      attr batch center comment
      community.crypto.openssl_privatekey_info
      community.crypto.split_pem
      community.crypto.x509_certificate_info
      dictsort filesizeformat forceescape groupby indent items mandatory
      pprint pytruthy quote root round safe shuffle slice splitlines striptags
      subelements tojson truncate urlize wordcount wordwrap xmlattr
    ]

    DISPATCH_SET    = Set.new(DISPATCH)
    DELETED_SET     = Set.new(DELETED)
    ENGINE_ONLY_SET = Set.new(ENGINE_ONLY)
  end
end
