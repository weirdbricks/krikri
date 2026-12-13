module Krikri
  # The host-pattern terms of *pattern* that match no inventory host, named
  # the way ansible-core names them in "[WARNING]: Could not match supplied
  # host pattern, ignoring: <term>". Two details of manager.py's
  # _evaluate_patterns are load-bearing here, both live-verified against
  # 2.21.6:
  #
  # - A term is matched and reported WITHOUT its `&`/`!` sigil
  #   (_match_one_pattern strips it first), which is the whole point of the
  #   warning: `--limit 'be-1:!nope'` warns about `nope`, so a typo in an
  #   excluded group name is visible instead of silently selecting too many
  #   hosts.
  # - order_patterns visits every regular term, then the `&` intersections,
  #   then the `!` exclusions regardless of written order, so
  #   `all:!nope:&nosuch` warns about nosuch before nope.
  #
  # 'all' and 'ungrouped' always resolve to a group (even an empty one), so
  # they never warn.
  #
  # Shared by both CLI surfaces that take a pattern plus a --limit: the
  # playbook CLI (a play's `hosts:` field and its --limit, both validated
  # there) and the ad-hoc CLI (its --limit only - real ad-hoc validates the
  # limit subset the same way and warns for each token that matched
  # nothing, live-verified vs 2.21.6 on issue #2463).
  module HostPatternMatch
    def self.unmatched_terms(inventory : Inventory, pattern : String) : Array(String)
      regular = [] of String
      intersections = [] of String
      exclusions = [] of String
      pattern.split(/[,:]/).map(&.strip).reject(&.empty?).each do |token|
        case token[0]
        when '!' then exclusions << token[1..]
        when '&' then intersections << token[1..]
        else          regular << token
        end
      end

      (regular + intersections + exclusions).select do |term|
        next false if term.empty?
        next false if term == "all" || term == "ungrouped"
        inventory.get_hosts(term).empty?
      end
    end
  end
end
