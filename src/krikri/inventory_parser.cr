require "yaml"
require "./unsafe_values"
require "./vault"
require "./host"
require "./var_origin"
require "./inventory_plugins"
require "./controller_python"
require "./python_vars_runner"
require "./toml_parser"
require "./ansible_config"
require "./yaml_user_data"

module Krikri
  # Real InventoryManager refuses a malformed host-pattern regex with this
  # controlled error rather than a traceback.
  class InvalidHostPatternError < Exception
    getter pattern : String

    def initialize(@pattern : String)
      super("Invalid host list pattern: #{@pattern}")
    end
  end

  # A group_vars/host_vars file real's host_group_vars plugin cannot load:
  # a malformed YAML document or a non-mapping root that combine_vars
  # refuses. `display` is the single [ERROR] line real prints once a play
  # touches an affected host; `message` keeps the path-bearing form used
  # by the direct parser API.
  class VarsFileLoadError < Exception
    getter path : String
    getter display : String

    def initialize(@path : String, message : String, @display : String)
      super(message)
    end
  end

  # Inventory - represents the complete inventory
  class Inventory
    property hosts : Hash(String, Host)
    property groups : Hash(String, HostGroup)

    # Memoized host_name -> group_names index for #groups_for, rebuilt
    # only when a cheap structural fingerprint changes (see #groups_for).
    @groups_by_host_cache : Hash(String, Array(String))?
    @groups_index_fingerprint : UInt64? = nil
    # Host name -> vars-file load error. Ansible loads group_vars/host_vars
    # lazily when a play first touches a host, so the failure surfaces after
    # the PLAY banner for that host, not at parse time.
    getter vars_file_errors = Hash(String, VarsFileLoadError).new

    def initialize
      @hosts = Hash(String, Host).new
      @groups = Hash(String, HostGroup).new

      # Create default groups
      @groups["all"] = HostGroup.new("all")
      @groups["ungrouped"] = HostGroup.new("ungrouped")
      # InventoryData's __init__ makes `ungrouped` `all`'s FIRST child, so
      # every enumeration rooted at `all` lists an ungrouped host before a
      # named-group one - which is the host order a `hosts: all` play runs
      # in under serial/`-f 1`/run_once (issue #2853).
      @groups["all"].add_child("ungrouped")
    end

    # Ansible's host-pattern language: terms separated by `:` or
    # `,`, where a plain term is UNIONed, `!term` excludes and `&term`
    # intersects, applied left to right.
    def get_hosts(pattern : String) : Array(Host)
      terms = split_pattern(pattern)
      return single_pattern_hosts(pattern) if terms.size <= 1 && !pattern.starts_with?('!') && !pattern.starts_with?('&')

      # A pattern that STARTS with an exclusion or intersection is
      # implicitly relative to every host: `!web` means "all except web",
      # not "nothing except web" (verified against ansible-core 2.19.4).
      first = terms.first
      result = (first.starts_with?('!') || first.starts_with?('&')) ? @hosts.values.dup : [] of Host

      seen = Set(String).new
      terms.each do |term|
        case term[0]?
        when '!'
          excluded = single_pattern_hosts(term[1..]).map(&.name).to_set
          result.reject! { |host| excluded.includes?(host.name) }
          seen.clear
          result.each { |host| seen.add(host.name) }
        when '&'
          required = single_pattern_hosts(term[1..]).map(&.name).to_set
          result.select! { |host| required.includes?(host.name) }
          seen.clear
          result.each { |host| seen.add(host.name) }
        else
          single_pattern_hosts(term).each do |host|
            next unless seen.add?(host.name)
            result << host
          end
        end
      end
      result
    end

    # Split on `:`/`,` while leaving an inventory RANGE alone -
    # `web[01:03]` is one term, not two.
    private def split_pattern(pattern : String) : Array(String)
      terms = [] of String
      current = String::Builder.new
      depth = 0

      pattern.each_char do |char|
        case char
        when '[' then depth += 1; current << char
        when ']' then depth -= 1 if depth > 0; current << char
        when ':', ','
          if depth > 0
            current << char
          else
            terms << current.to_s
            current = String::Builder.new
          end
        else current << char
        end
      end
      terms << current.to_s

      terms.map(&.strip).reject(&.empty?)
    end

    # Every host of *name*, following `:children` transitively - a parent
    # group's own `hosts` hash holds only hosts declared directly under
    # it, so a group defined purely as a parent (`[prod:children]`)
    # otherwise resolved to nothing at all.
    # Public so the executor can build the `groups` magic var with the
    # same transitive view (a parent group's own hosts hash is empty).
    def hosts_in_group(name : String, seen = Set(String).new) : Array(Host)
      return [] of Host unless group = @groups[name]?
      return [] of Host unless seen.add?(name)

      hosts = group.hosts.values.dup
      seen_hosts = Set(String).new(hosts.map(&.name))
      group.children.each do |child|
        hosts_in_group(child, seen).each do |host|
          next unless seen_hosts.add?(host.name)
          hosts << host
        end
      end
      hosts
    end

    # One term of a pattern - the original single-pattern behavior.
    private def single_pattern_hosts(pattern : String) : Array(Host)
      # Ansible's `~regex` term (manager.py's _match_one_pattern): the
      # remainder is a raw regex, so it must be tried before the literal
      # group/host-name lookups below - real only bypasses the pattern
      # machinery for a term that is an exact HOST name, never a group.
      return regex_pattern_hosts(pattern) if pattern.starts_with?('~')

      case pattern
      when "all", "*"
        all_group_hosts
      when "localhost"
        if host = @hosts["localhost"]?
          [host]
        else
          # Implicit localhost: local connection, controller's python.
          localhost = Host.new("localhost", ENV["USER"]? || "root", 22)
          localhost.vars["ansible_connection"] = JSON::Any.new("local")
          # Real's _create_implicit_localhost sets address = "127.0.0.1"
          # (which becomes ansible_host via the connection vars) and leaves
          # inventory_file/inventory_dir unset (Host#inventory_source nil).
          localhost.vars["ansible_host"] = JSON::Any.new("127.0.0.1")
          # Real's implicit localhost also carries its own sys.executable
          # as ansible_python_interpreter (`_create_implicit_localhost`),
          # so its modules run under the Python ansible itself runs under
          # - that is where libraries installed beside ansible (boto3,
          # issue #1005) are importable.
          ControllerPython.apply_implicit_localhost_interpreter(localhost.vars)
          [localhost]
        end
      else
        if @groups.has_key?(pattern)
          hosts_in_group(pattern)
        elsif host = @hosts[pattern]?
          [host]
        elsif pattern.includes?("*") || pattern.includes?("?") || pattern.includes?("[")
          # fnmatch semantics (`Inventory._match` = fnmatch.fnmatch):
          # ONLY `*`, `?`, and `[seq]` are special; every other regex
          # metacharacter is LITERAL. Escape everything, then
          # re-substitute the three fnmatch specials (see fnmatch_to_regex).
          regex = /^#{Inventory.fnmatch_to_regex(pattern)}$/
          @hosts.select { |name, _| name =~ regex }.values
        else
          [] of Host
        end
      end
    end

    # Every host, in the order real's own `all` group enumerates them:
    # Group#_get_hosts walks get_descendants(include_self=True,
    # preserve_ordering=True), i.e. `all`'s own members first, then its
    # child groups in insertion order (ungrouped, then every top-level
    # group in creation order - see #link_top_level_groups!), then deeper
    # descendants. A `hosts: all` play iterates in this order, so this is
    # what puts an ungrouped host ahead of a named-group one under
    # serial/`-f 1`/run_once (issue #2853; live-verified vs 2.21.6).
    private def all_group_hosts : Array(Host)
      ordered = ["all"]
      ordered.concat(@groups["all"]?.try(&.children) || [] of String)
      visited = Set(String).new(ordered)

      # Breadth-first over the child edges, the way real's
      # preserve_ordering walk extends its list a level at a time.
      level = ordered[1..]
      until level.empty?
        next_level = [] of String
        level.each do |name|
          next unless group = @groups[name]?
          group.children.each do |child|
            next unless visited.add?(child)
            ordered << child
            next_level << child
          end
        end
        level = next_level
      end

      hosts = [] of Host
      seen_hosts = Set(String).new
      ordered.each do |name|
        next unless group = @groups[name]?
        group.hosts.each do |host_name, host|
          next unless seen_hosts.add?(host_name)
          hosts << host
        end
      end
      hosts
    end

    # A `~regex` term's matches, in Ansible's order (manager.py's
    # _enumerate_matches): every matching GROUP contributes its transitive
    # hosts first, then matching HOST names are appended; host names are
    # always checked for a regex term, even when a group matched. The
    # pattern is used with re.match(), i.e. anchored at the start only -
    # `~^be-` and `~be-` match be-1, and `~be` does too, since a trailing
    # pattern constrains nothing (live-verified against 2.21.6).
    private def regex_pattern_hosts(pattern : String) : Array(Host)
      regex = Regex.new("\\A(?:#{pattern.lchop('~')})")
      matched = [] of Host
      seen = Set(String).new

      @groups.each_key do |name|
        next unless regex.matches?(name)
        # "all" is the implicit group every host belongs to, and it is
        # kept as an empty HostGroup - single_pattern_hosts("all") takes
        # the same shortcut.
        members = name == "all" ? @hosts.values : hosts_in_group(name)
        members.each do |host|
          next unless seen.add?(host.name)
          matched << host
        end
      end

      @hosts.each do |name, host|
        next unless regex.matches?(name)
        next unless seen.add?(host.name)
        matched << host
      end

      matched
    rescue Regex::Error | ArgumentError
      # Real's manager._match_list refuses the whole run with
      # "Invalid host list pattern: <pattern>" (rc 1). Crystal's Regex.new
      # raises ArgumentError for an invalid pattern, Regex::Error for
      # others; both reach the CLI's controlled error path.
      raise InvalidHostPatternError.new(pattern)
    end

    # Translates an fnmatch-style wildcard pattern (`*`, `?`, `[seq]`)
    # into a regex source string with everything else escaped.
    protected def self.fnmatch_to_regex(pattern : String) : String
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
            # A bracket class passes through as-is (fnmatch semantics -
            # `web[01]` matches web0/web1 as a class); an UNCLOSED `[`
            # is a literal bracket, also matching fnmatch's rule.
            close = pattern.index(']', i + 1)
            if close
              out_io << pattern[i..close]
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

    # Every group *host_name* belongs to, following :children upward, in
    # the sorted order Ansible's `group_names` uses. Only "all" is
    # excluded (verified: a host in [web] under [prod:children] reports
    # exactly "prod, web").
    #
    # "ungrouped" is NOT excluded: Ansible reports
    # `group_names == ["ungrouped"]` for a host in no other group. It
    # only ever shows up for such a host, since any grouped host is not
    # in "ungrouped" to begin with.
    def groups_for(host_name : String) : Array(String)
      # O(#groups) structural fingerprint - host count plus each group's
      # direct-host and child counts - instead of walking every group's
      # full transitive host tree (O(groups x hosts), with an O(n^2) dedup
      # inside) on EVERY call. This is called once per (task, host) for
      # the `group_names` magic var, i.e. the hottest inventory path
      # there is; the fingerprint makes the transitive walk pay for
      # itself once, then every subsequent call is a hash lookup. The
      # fingerprint catches every membership mutation (add_host/
      # add_group/get_or_create_group add or replace entries;
      # HostGroup#add_host/add_child and reload_from! change the counted
      # sizes; group VARS changes don't count, correctly - they don't
      # affect membership).
      fingerprint = groups_index_fingerprint
      if (index = @groups_by_host_cache).nil? || @groups_index_fingerprint != fingerprint
        index = Hash(String, Array(String)).new
        @groups.each do |group_name, _|
          next if group_name == "all"
          hosts_in_group(group_name).each do |host|
            groups = index[host.name] ||= [] of String
            groups << group_name
          end
        end
        @groups_by_host_cache = index
        @groups_index_fingerprint = fingerprint
      end

      # `.sort` (not `.sort!`): the arrays are the memoized index's own
      # entries - sort! would mutate the cache in place and hand the
      # caller a live reference into it.
      (index[host_name]? || [] of String).sort
    end

    private def groups_index_fingerprint : UInt64
      hash = @hosts.size.to_u64
      @groups.each do |name, group|
        hash = hash &* 31 &+ group.hosts.size.to_u64
        hash = hash &* 31 &+ group.children.size.to_u64
        hash = hash &* 31 &+ name.hash.to_u64
        group.hosts.each_key do |host_name|
          hash = hash &* 31 &+ host_name.hash.to_u64
        end
      end
      hash
    end

    # ansible's InventoryData.reconcile_inventory() puts every host that is
    # a member of no group other than the implicit `all` into `ungrouped`.
    # `group_names` excludes `all` (#groups_for), so without this a host
    # declared under an explicit [all] - or in the `hosts:` of a YAML
    # inventory's `all:` group - reported no groups at all. Live-verified
    # vs 2.21.6: such a host reads `group_names: ["ungrouped"]`, while a
    # host in any named (or child) group is left out of ungrouped and keeps
    # only that group's name.
    #
    # Runs after every source is merged, never per source: a host ungrouped
    # in one source may gain a real group from a later one.
    def reconcile_ungrouped! : Nil
      link_top_level_groups!
      return if @hosts.empty?

      grouped = Set(String).new
      @groups.each do |name, _group|
        next if name == "all" || name == "ungrouped"
        hosts_in_group(name).each { |host| grouped.add?(host.name) }
      end

      ungrouped = get_or_create_group("ungrouped")
      @hosts.each_value do |host|
        ungrouped.add_host(host) unless grouped.includes?(host.name)
      end
      @groups_by_host_cache = nil
    end

    # real's reconcile_inventory also makes every group with no parent a
    # child of `all`, in group-creation order and after the `ungrouped`
    # edge #initialize already wrote. That child list - not the host
    # insertion order - is what orders a `hosts: all` play, so leaving it
    # unbuilt ran a named group's hosts BEFORE the ungrouped ones
    # (issue #2853). A nested group is skipped here on purpose: real
    # reaches it through its parent, one level deeper.
    private def link_top_level_groups! : Nil
      parented = Set(String).new
      @groups.each_value do |group|
        group.children.each { |child| parented.add?(child) }
      end

      all = get_or_create_group("all")
      @groups.each_key do |name|
        next if name == "all"
        all.add_child(name) unless parented.includes?(name)
      end
      @groups_by_host_cache = nil
    end

    # Add a host
    def add_host(host : Host) : Nil
      @hosts[host.name] = host
      @groups_by_host_cache = nil
    end

    def record_vars_file_error(host_name : String, error : VarsFileLoadError) : Nil
      @vars_file_errors[host_name] ||= error
    end

    def vars_file_error_for(host_name : String) : VarsFileLoadError?
      @vars_file_errors[host_name]?
    end

    def first_vars_file_error : VarsFileLoadError?
      @vars_file_errors.each_value.first?
    end

    # Get or create group
    def get_or_create_group(name : String) : HostGroup
      @groups_by_host_cache = nil unless @groups.has_key?(name)
      @groups[name] ||= HostGroup.new(name)
    end

    # Replaces this inventory's own hosts/groups with a freshly-parsed
    # inventory's data, in place - used by `meta: refresh_inventory`
    # (see TaskExecutor#execute_meta). Mutating in place, rather than
    # having the caller just swap in the new Inventory object wholesale,
    # is what lets a single shared instance (krikri-playbook.cr's own
    # `inventory` local plus every play's TaskExecutor `@inventory`, all
    # the SAME object) see the refresh without any callback/reference-
    # cell plumbing between the two - matches Ansible's own
    # documented behavior, verified live: refreshing does NOT change
    # which hosts the CURRENT play iterates over (already fixed before
    # this runs), only what a LATER play's own `hosts:` pattern match
    # sees.
    def reload_from!(fresh : Inventory) : Nil
      @hosts = fresh.hosts
      @groups = fresh.groups
      @vars_file_errors = fresh.vars_file_errors
      @groups_by_host_cache = nil
    end
  end

  # Host group
  class HostGroup
    property name : String
    property hosts : Hash(String, Host)
    property children : Array(String)
    property vars : Hash(String, JSON::Any)
    # Where each of this group's own vars was defined (see Host#var_origins
    # for why) - applied to member hosts by apply_group_vars mirroring the
    # value merge.
    property var_origins : Hash(String, VarOrigin)
    # ansible's Group.priority: 1 unless a consumed ansible_group_priority
    # variable set it; sort_groups orders by (depth, priority, name).
    property priority : Int64 = 1_i64
    property? priority_explicit : Bool = false

    def initialize(@name : String)
      @hosts = Hash(String, Host).new
      @children = [] of String
      @vars = Hash(String, JSON::Any).new
      @var_origins = Hash(String, VarOrigin).new
      @priority = 1_i64
      @priority_explicit = false
    end

    # Real's Group.set_variable: ansible_group_priority is consumed into
    # the group's priority and never stored as a variable. Returns true
    # when the key was consumed.
    def set_variable(key : String, value : JSON::Any) : Bool
      if key == "ansible_group_priority"
        apply_priority(value)
        true
      else
        @vars[key] = value
        false
      end
    end

    private def apply_priority(value : JSON::Any) : Nil
      parsed = case raw = value.raw
               when Int64   then raw
               when Float64 then raw.to_i64
               when Bool    then raw ? 1_i64 : 0_i64
               when String  then raw.strip.to_i64?
               end
      if parsed
        @priority = parsed
        @priority_explicit = true
      else
        shown = value.as_s? || value.to_s
        STDERR.puts "[WARNING]: Invalid priority value '#{shown}' for group '#{@name}'.Setting priority to default value: invalid literal for int() with base 10: '#{shown}'"
      end
    end

    # Add host to group
    def add_host(host : Host) : Nil
      @hosts[host.name] = host
    end

    # Add child group
    def add_child(group_name : String) : Nil
      @children << group_name unless @children.includes?(group_name)
    end
  end

  # Inventory Parser - supports INI and YAML formats
  class InventoryParser
    # Ansible's INVENTORY_IGNORE_EXTS default: files with these
    # suffixes are skipped when an inventory DIRECTORY is read, so an
    # editor backup or a stray README next to the real sources doesn't
    # get parsed as inventory. Taken verbatim from `ansible-config dump`
    # on ansible-core 2.19.4.
    IGNORED_INVENTORY_EXTENSIONS = %w[
      .pyc .pyo .swp .bak ~ .rpm .md .txt .rst .orig .cfg .retry
    ]

    # Extensions the `yaml` inventory plugin claims by default
    # (`yaml_extensions` = ['.yaml', '.yml', '.json']). JSON is a YAML
    # subset, and real hands a `.json` source to that plugin, so it gets
    # the YAML inventory shape (groups/hosts/vars/children) rather than
    # being read as INI.
    YAML_INVENTORY_EXTENSIONS = %w[.yaml .yml .json]

    # Extensions ansible's host_group_vars plugin probes for a single-file
    # group_vars/host_vars entry, in its own order (`C.YAML_FILENAME_EXTENSIONS`).
    # A directory of the same name shadows all of them (see #vars_files_for).
    VARS_FILENAME_EXTENSIONS = %w[.yml .yaml .json]

    def self.yaml_inventory_source?(path : String) : Bool
      YAML_INVENTORY_EXTENSIONS.any? { |extension| path.ends_with?(extension) }
    end

    # The alphabet real indexes a one-letter range against: Python's
    # `string.ascii_letters`, lowercase first then uppercase. Its `index`
    # is a substring search, so `[ab:cd]` expands a..c and a cross-case
    # `[a:C]` runs a..z then A..C - matching both keeps real's host set
    # and order.
    ASCII_LETTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"

    # Parse inventory from a file, a directory of inventory sources, or a
    # comma-separated host list (auto-detect).
    #
    # *playbook_dir* is the playbook's directory when known (nil for the
    # ad-hoc CLI). Ansible loads group_vars/host_vars from BOTH the
    # inventory's directory and the playbook's, with the playbook side
    # winning a same-key conflict between the two file trees.
    def self.parse(path : String, playbook_dir : String? = nil) : Inventory
      inventory = parse_source(path, playbook_dir)
      # Custom vars plugins run once per top-level parse, after every
      # source has been merged and group_vars/host_vars applied - the
      # same shape ansible's VariableManager sees (see PythonVarsRunner).
      PythonVarsRunner.apply(inventory, path, playbook_dir)
      inventory
    end

    # One enabled inventory plugin's rejected attempt at one source, in
    # the shape real warns with. The ini plugin is special: its own parse
    # wraps every failure with "Failed to parse inventory." and keeps the
    # file as the exception's object, while inventory/manager.py tags
    # every other plugin's failure with its own plugin/source origin.
    #
    # `cause` is the next exception in real's own `raise ... from` chain.
    # Only the constructed plugin does that (it re-raises every failure as
    # AnsibleParserError("Failed to parse <path>.") from the original), and
    # real prints each cause as a further "<<< caused by >>>" block, with
    # an Origin only when that cause carried one.
    #
    # A class rather than a record: `cause` points at another failure, and a
    # Crystal struct cannot hold itself by value.
    class InventoryPluginFailure
      getter plugin : String
      getter message : String
      getter origin : String?
      getter cause : InventoryPluginFailure?

      def initialize(@plugin : String, @message : String, @origin : String? = nil, @cause : InventoryPluginFailure? = nil)
      end

      # real's exception text, format_exception_message: the cause chain
      # joined with ": ", each left part first stripped of trailing periods
      # and spaces (concat_message), so the wrapper's own sentence period
      # does not sit before the colon.
      def full_message : String
        rest = cause.try(&.full_message)
        rest ? "#{message.rstrip(". ")}: #{rest}" : message
      end
    end

    # A source no enabled plugin could parse. `attempts` is empty when no
    # plugin's verify_file claimed it (a missing file, or a source only a
    # disabled plugin knows) - real then prints just its own "Unable to
    # parse" warning, with no per-plugin block above it.
    record FailedInventorySource, path : String, attempts : Array(InventoryPluginFailure)

    # Raised by #parse_source when no enabled plugin parsed the source;
    # every plugin's rejection rides along for the caller to report, and
    # the message joins them for a direct #parse caller.
    class InventorySourceError < Exception
      getter path : String
      getter attempts : Array(InventoryPluginFailure)

      def initialize(@path : String, @attempts : Array(InventoryPluginFailure))
        super(@attempts.empty? ? "Unable to parse #{@path} as an inventory source" : @attempts.map(&.full_message).join("\n"))
      end
    end

    # The ini plugin's own failure wrapper: every parse error is re-raised
    # as "Failed to parse inventory." with the FILE as its object
    # (plugins/inventory/ini.py), so the rendered block prefixes the text
    # and points Origin at the source, even through `auto`'s dispatch.
    #
    # The partially built inventory rides along because real does NOT
    # roll a failed source back: a source that fails after declaring
    # hosts or groups leaves them in the inventory for the rest of the
    # run (live-verified against 2.21.6), and the caller merges them.
    #
    # Every file plugin shares that: real hands each one the ONE
    # InventoryData and mutates it as it walks the document, so the YAML
    # and TOML plugins leave the groups they already declared behind too
    # when a later entry is invalid (issue #2854).
    class PartialInventoryError < Exception
      getter inventory : Inventory?

      def initialize(message : String, @inventory : Inventory? = nil)
        super(message)
      end
    end

    class IniInventoryError < PartialInventoryError
      getter source : String

      def initialize(@source : String, message : String, @inventory : Inventory? = nil)
        super(message, @inventory)
      end
    end

    # `-vvv`'s inventory lines are buffered: real prints them from inside
    # the inventory parse, which in krikri runs before the config-file
    # line they follow in the output.
    @@source_notices = [] of String

    def self.drain_source_notices : Array(String)
      notices = @@source_notices
      @@source_notices = [] of String
      notices
    end

    private def self.source_notice(line : String) : Nil
      @@source_notices << line
    end

    # Whether *ex* is a failure the inventory input itself can cause:
    # a bare `raise "…"` (bare Exception), an IO failure reading the
    # file, a YAML/TOML/JSON parse error, a vault failure, a constructed or
    # python plugin refusal, a value out of range, or a bad-cast
    # on a wrong-shaped value. Anything else (a NilAssertionError, a
    # RuntimeError, …) is a programming error and must propagate instead
    # of being dressed up as a bad inventory (issue #3442).
    private def self.inventory_input_error?(ex : Exception) : Bool
      case ex
      when IO::Error, YAML::Error, Vault::Error, TomlParser::Error, JSON::ParseException,
           TypeCastError, KeyError, IndexError, ArgumentError, OverflowError,
           InventoryPlugins::ConstructedError, InventoryPlugins::ConstructedParseError,
           PythonInventoryRunner::PluginError, PythonInventoryRunner::Unavailable
        true
      else
        ex.class == Exception
      end
    end

    # Parse and MERGE every inventory source, the way ansible-playbook
    # merges every repeatable `-i` (and every entry of an ansible.cfg
    # inventory pathlist). Sources are folded in command-line order, so a
    # later source's value wins for a var two sources both set, while
    # groups, their members, children and vars are unioned
    # (live-verified against 2.21.6). A source that fails to parse is
    # returned in the failure list and skipped rather than aborting the
    # run - real warns per source and carries on with the rest.
    #
    # The per-source parses DEFER their group_vars/host_vars and inline
    # group-var application, and the full precedence pass runs here ONCE
    # over the merged inventory (see apply_inventory_vars). Applying them
    # per source would bake an earlier source's group var into its own
    # hosts before a later source's value could win, and would keep a
    # group_vars file from reaching hosts declared in another source.
    # Within one layer a later source's file beats an earlier one's; the
    # playbook tree is simply the last tree in the inventory group_vars
    # and host_vars layers, so it does NOT outrank an inventory host_vars
    # file (issue #2711).
    def self.parse_sources(sources : Array(String), playbook_dir : String? = nil, defer_vars_errors : Bool = false) : {Inventory, Array(FailedInventorySource)}
      merged = Inventory.new
      failures = [] of FailedInventorySource
      adjacent_dirs = [] of String?
      any_parsed = false

      sources.each do |source|
        constructed_doc, preload = constructed_source_document(source)
        begin
          parsed, source_failures = parse_source_collect(source, playbook_dir, defer_vars: true,
            yaml_preload: preload, partial_target: merged)
          failures.concat(source_failures)
          if parsed
            any_parsed = true
            if constructed_doc
              # Only the sources that parsed BEFORE this one count, the same
              # processed_sources view the directory path records (#2811).
              apply_constructed_source(merged, constructed_doc, adjacent_dirs.compact, source, playbook_dir)
            else
              merge_inventory(merged, parsed)
            end
            adjacent_dirs << adjacent_vars_dir(source)
          end
        rescue ex : Exception
          # Merging itself failed (a group_vars/host_vars file that cannot
          # be loaded, say); an individual unparseable source is already
          # reported through source_failures. A programming error must not
          # look like a bad inventory (issue #3442).
          raise ex unless inventory_input_error?(ex) || ex.is_a?(InventorySourceError) || ex.is_a?(PartialInventoryError)
          failures << FailedInventorySource.new(source, [] of InventoryPluginFailure)
        end
      end

      # Real's InventoryManager only reconciles (links groups onto `all` and
      # puts ungrouped hosts into `ungrouped`) when at least one source
      # parsed; a failed source's partial hosts stay reachable by name but
      # are invisible to `hosts: all`/`*`.
      merged.reconcile_ungrouped! if any_parsed
      apply_inventory_vars(merged, adjacent_dirs, playbook_dir, defer_errors: defer_vars_errors)
      # Custom vars plugins see every source's own directory, once, after
      # the merge - the same single pass a one-source inventory gets.
      PythonVarsRunner.apply(merged, sources, playbook_dir)
      {merged, failures}
    end

    # A `constructed` source given as its own `-i` FILE. Real's inventory
    # manager hands every plugin the ONE shared inventory, so the source's
    # compose/groups/keyed_groups apply to the hosts the earlier `-i`
    # sources already merged, and one sorted before any host source
    # transforms nothing (issue #2813). Answers the parsed document plus
    # the preload pair, so the dispatch below does not read the file twice.
    private def self.constructed_source_document(source : String) : {YAML::Any?, {YAML::Any, YamlSourceMap?}?}
      return {nil, nil} unless File.file?(source) && yaml_inventory_source?(source)
      enabled = Krikri::AnsibleConfig.inventory_enabled_plugins
      return {nil, nil} unless enabled.includes?("auto") || enabled.includes?("constructed")
      text = File.read(source)
      doc = begin
        Krikri::YamlUserData.parse(text)
      rescue YAML::ParseException | YAML::Error
        nil
      end
      return {nil, nil} unless doc && InventoryPlugins.plugin_name(doc) == "constructed"
      {doc, {doc, YamlSourceMap.scan(text)}}
    end

    # The directory whose group_vars/host_vars tree belongs to *source*: a
    # source FILE's own directory, a source directory itself. A host list
    # (`-i web1,web2,`) has none, exactly like ansible's host_list plugin.
    private def self.adjacent_vars_dir(source : String) : String?
      return nil if source.includes?(',')
      File.directory?(source) ? File.expand_path(source) : File.expand_path(File.dirname(source))
    end

    # Runs the enabled inventory plugins against one source exactly the
    # way inventory/manager.py's parse_source does: a DIRECTORY is
    # recursed first (real never consults a plugin for one), and a file
    # goes through the enabled plugins in configured order, each one's
    # verify_file deciding whether it is attempted. The first plugin that
    # parses wins; every rejected attempt is returned so the caller can
    # print real's per-plugin failure blocks.
    #
    # A source that failed is `nil` plus its failures; a parsed source is
    # its Inventory, which may still carry a failure for a file inside a
    # directory that the other files made parseable.
    #
    # *partial_target* receives whatever a rejected plugin attempt had
    # already declared before raising: real runs every plugin against the
    # one shared inventory and never rolls a failed source back, so a
    # source that fails after `[web]` leaves that group (and any hosts
    # already added) in the run. It is also the inventory a `constructed`
    # source transforms, since real's constructed plugin parses against
    # the manager's in-progress inventory rather than a fresh one (issue
    # #2818).
    private def self.parse_source_collect(source : String, playbook_dir : String?, defer_vars : Bool,
                                          yaml_preload : {YAML::Any, YamlSourceMap?}? = nil,
                                          partial_target : Inventory? = nil,
                                          prior_groups : Set(String)? = nil) : {Inventory?, Array(FailedInventorySource)}
      failures = [] of FailedInventorySource
      if File.directory?(source)
        inventory = parse_directory(source, playbook_dir, defer_vars, failures, prior_groups, partial_target)
        return {inventory, failures}
      end

      attempts = [] of InventoryPluginFailure
      Krikri::AnsibleConfig.inventory_enabled_plugins.each do |plugin|
        unless inventory_plugin_verifies?(plugin, source)
          source_notice("#{plugin} declined parsing #{source} as it did not pass its verify_file() method")
          next
        end

        begin
          known_groups = partial_target.try(&.groups.keys.to_set) || Set(String).new
          known_groups.concat(prior_groups) if prior_groups
          inventory = parse_with_plugin(plugin, source, playbook_dir, defer_vars, yaml_preload,
            known_groups: known_groups.empty? ? nil : known_groups, existing: partial_target)
          source_notice("Parsed #{source} inventory source with #{plugin} plugin")
          return {inventory, failures}
        rescue ex
          # Bare by design: real's parse_source loop catches every exception
          # a plugin raises and reports it as that plugin's failure, whatever
          # its class (inventory/manager.py).
          attempts << inventory_plugin_failure(plugin, source, ex)
          # Every file plugin leaves whatever it had already declared in
          # the run (see PartialInventoryError) - the ini plugin's own
          # partial parse, and the groups a YAML/TOML document declared
          # before the bad entry (issue #2854).
          if (target = partial_target) && ex.is_a?(PartialInventoryError) && (partial = ex.inventory)
            merge_inventory(target, partial)
          end
        end
      end

      {nil, [FailedInventorySource.new(source, attempts)]}
    end

    # The dispatch behind #parse, WITHOUT the custom vars plugin pass.
    #
    # *defer_vars* skips the source's own group_vars/host_vars and inline
    # group-var passes so #parse_sources can run them once over the merged
    # inventory (see its comment).
    private def self.parse_source(path : String, playbook_dir : String? = nil, defer_vars : Bool = false) : Inventory
      inventory, failures = parse_source_collect(path, playbook_dir, defer_vars)
      return inventory if inventory

      raise InventorySourceError.new(path, failures.flat_map(&.attempts))
    end

    # An enabled plugin's verify_file. real's base implementation accepts
    # a readable file (and at -vvv says so when it does not), and each
    # plugin narrows it: host_list only a non-path with a comma, script
    # only an executable, yaml by extension (none or a yaml one),
    # toml/ini by their own exclusion, and auto only a `.yml`/`.yaml`
    # file (plugins/inventory/*.py). host_list never calls the base
    # check, so it is also the only plugin with no skip line.
    private def self.inventory_plugin_verifies?(plugin : String, source : String) : Bool
      case plugin
      when "host_list"
        !File.exists?(source) && source.includes?(',')
      when "script"
        inventory_plugin_base_verifies?(source) && File::Info.executable?(source)
      when "auto"
        return false unless source.ends_with?(".yml") || source.ends_with?(".yaml")
        inventory_plugin_base_verifies?(source)
      when "yaml"
        inventory_plugin_base_verifies?(source) && yaml_plugin_extension?(source)
      when "ini"
        inventory_plugin_base_verifies?(source) && !source.ends_with?(".toml")
      when "toml"
        inventory_plugin_base_verifies?(source) && source.ends_with?(".toml")
      when "constructed"
        inventory_plugin_base_verifies?(source) && constructed_plugin_extension?(source)
      when "aws_ec2"
        inventory_plugin_base_verifies?(source) && (source.ends_with?(".yml") || source.ends_with?(".yaml"))
      else
        # A plugin krikri does not model cannot claim a source. Real would
        # only reach one that is installed AND enabled, which the default
        # list never contains.
        false
      end
    end

    # real's BaseInventoryPlugin.verify_file, whose -vvv skip line every
    # plugin but host_list prints through it.
    private def self.inventory_plugin_base_verifies?(path : String) : Bool
      return true if readable_inventory_file?(path)
      source_notice("Skipping due to inventory source not existing or not being readable by the current user")
      false
    end

    private def self.readable_inventory_file?(path : String) : Bool
      File.file?(path) && File::Info.readable?(path)
    end

    # The yaml plugin's own extension check: no extension, or one of
    # `yaml_extensions` (default '.yaml'/'.yml'/'.json').
    private def self.yaml_plugin_extension?(path : String) : Bool
      extension = File.extname(path)
      extension.empty? || YAML_INVENTORY_EXTENSIONS.includes?(extension)
    end

    # constructed's verify_file also accepts `.config`.
    private def self.constructed_plugin_extension?(path : String) : Bool
      extension = File.extname(path)
      extension.empty? || extension == ".config" || YAML_INVENTORY_EXTENSIONS.includes?(extension)
    end

    # *known_groups* is every group an EARLIER source already declared.
    # real's ini plugin validates `[group:vars]` and child references
    # against the one shared inventory, so a directory whose
    # `01-prod.ini` is `[prod:children] web` accepts `web` because
    # `00-web.ini` declared it first - the per-file parse here has to be
    # told what the run has already seen.
    #
    # *existing* is the inventory real has accumulated so far, which only
    # a `constructed` source reads: it transforms the hosts earlier
    # sources declared, not a fresh empty inventory. It gets an empty
    # Inventory back because its changes are already in that target.
    private def self.parse_with_plugin(plugin : String, source : String, playbook_dir : String?, defer_vars : Bool,
                                       yaml_preload : {YAML::Any, YamlSourceMap?}? = nil,
                                       known_groups : Set(String)? = nil,
                                       existing : Inventory? = nil) : Inventory
      case plugin
      when "host_list"
        parse_host_list(source, playbook_dir, defer_vars)
      when "script"
        parse_dynamic(source, playbook_dir, defer_vars)
      when "ini"
        parse_ini(source, playbook_dir, defer_vars, known_groups: known_groups)
      when "yaml"
        if preloaded = yaml_preload
          parse_yaml(source, preloaded[0], playbook_dir, preloaded[1], defer_vars)
        else
          parse_yaml(source, playbook_dir: playbook_dir, defer_vars: defer_vars)
        end
      when "toml"
        parse_toml(source, playbook_dir, defer_vars)
      when "auto"
        parse_auto_source(source, playbook_dir, defer_vars, yaml_preload, known_groups, existing)
      when "constructed"
        doc = load_yaml_document(source, yaml_preload)
        begin
          if target = existing
            # A directory's earlier sources all live beside this constructed
            # file, so their adjacent vars dir is this one; the top-level -i
            # path passes its own list in parse_sources.
            apply_constructed_source(target, doc, [adjacent_vars_dir(source)].compact, source, playbook_dir)
            Inventory.new
          else
            InventoryPlugins.parse_plugin(source, doc, "constructed", playbook_dir: playbook_dir)
          end
        rescue ex
          # real's constructed.parse re-raises every failure with the path
          # named, keeping the expression error as its cause; the warning
          # block shows both levels (issue #2818).
          raise InventoryPlugins::ConstructedParseError.new(source, ex.message || ex.class.name)
        end
      when "aws_ec2"
        InventoryPlugins.parse_plugin(source, load_yaml_document(source, yaml_preload), "aws_ec2", playbook_dir: playbook_dir)
      else
        raise "Inventory plugin '#{plugin}' is not supported"
      end
    end

    private def self.load_yaml_document(source : String, yaml_preload : {YAML::Any, YamlSourceMap?}?) : YAML::Any
      return yaml_preload[0] if yaml_preload
      Krikri::YamlUserData.parse(File.read(source))
    end

    # `auto` hands a YAML source to the plugin its top-level `plugin:` key
    # names, re-running that plugin's own verify_file and parse (see
    # plugins/inventory/auto.py). A source without the key, an unknown
    # name, or one the named plugin refuses is a failure of the auto
    # attempt itself, worded as auto words it.
    private def self.parse_auto_source(source : String, playbook_dir : String?, defer_vars : Bool,
                                       yaml_preload : {YAML::Any, YamlSourceMap?}? = nil,
                                       known_groups : Set(String)? = nil,
                                       existing : Inventory? = nil) : Inventory
      doc = load_yaml_document(source, yaml_preload)
      raw_name = doc.as_h?.try { |hash| hash[YAML::Any.new("plugin")]? }.try(&.as_s?)
      unless raw_name && !raw_name.empty?
        raise "no root 'plugin' key found, '#{source}' is not a valid YAML inventory plugin config file"
      end

      # The collection prefix only picks the loader, which the config
      # token's last segment identifies here; the error texts keep the
      # token as written.
      name = raw_name.split(".").last
      case name
      when "host_list", "ini", "yaml", "toml", "script", "constructed", "aws_ec2"
        unless inventory_plugin_verifies?(name, source)
          raise "inventory source '#{source}' could not be verified by inventory plugin '#{raw_name}'"
        end
        source_notice("Using inventory plugin '#{raw_name}' to process inventory source '#{source}'")
        parse_with_plugin(name, source, playbook_dir, defer_vars, yaml_preload, known_groups, existing)
      else
        begin
          InventoryPlugins.parse_plugin(source, doc, name, playbook_dir: playbook_dir)
        rescue PythonInventoryRunner::Unavailable
          raise "inventory config '#{source}' specifies unknown plugin '#{raw_name}'"
        end
      end
    end

    # One rejected plugin attempt, rendered the way real's inventory
    # manager does it. An ini failure gets its own wrapper text and the
    # file as origin even when `auto` dispatched it; everything else is
    # tagged with the plugin/source origin.
    #
    # A constructed failure keeps real's two-level chain: the "Failed to
    # parse <path>." wrapper (the one manager tags with the origin) and the
    # expression error as its cause, which real prints as a second
    # "<<< caused by >>>" block with no origin line.
    private def self.inventory_plugin_failure(plugin : String, source : String, ex : Exception) : InventoryPluginFailure
      if ex.is_a?(IniInventoryError)
        InventoryPluginFailure.new(plugin, "Failed to parse inventory: #{ex.message}", source)
      elsif ex.is_a?(InventoryPlugins::ConstructedParseError)
        InventoryPluginFailure.new(plugin, ex.message || "Failed to parse '#{source}'.",
          "<inventory plugin '#{plugin}' with source '#{source}'>",
          cause: InventoryPluginFailure.new("", ex.cause_message))
      else
        InventoryPluginFailure.new(plugin, ex.message || ex.class.name, "<inventory plugin '#{plugin}' with source '#{source}'>")
      end
    end

    # An inventory DIRECTORY: every source inside it is parsed and the
    # results merged, which is how Ansible lets a project split
    # `production/` into `01-web.ini`, `02-db.ini`, `hosts.yml` and so
    # on. Sources are read in filename order; ignored extensions
    # (IGNORED_INVENTORY_EXTENSIONS), hidden files and nested
    # directories are skipped, as they are there.
    #
    # Every file is parsed with its own group_vars/host_vars and inline
    # group-var passes DEFERRED, then the precedence pass runs once over the
    # merged inventory: an `[all:vars]` block in one file has to reach hosts
    # defined in another, and a group whose membership (or a child's) is
    # declared in a different file must see those hosts (verified against
    # Ansible).
    #
    # Returns nil when not one file could be parsed, after recording each
    # file's own failure plus the directory-level one real warns with (a
    # directory's parse_source has no plugin failures of its own, so it
    # reports the source itself).
    def self.parse_directory(path : String, playbook_dir : String? = nil, defer_vars : Bool = false,
                             failures : Array(FailedInventorySource)? = nil,
                             prior_groups : Set(String)? = nil,
                             partial_target : Inventory? = nil) : Inventory?
      merged = Inventory.new
      parsed_any = false
      # The adjacent-vars directory of every source that parsed so far, in
      # order: real's inventory.processed_sources, which a constructed
      # source consults when use_vars_plugins is on (issue #2811). A source
      # that failed is absent even when it left partial hosts behind, and
      # the constructed source itself is added only after it runs.
      processed_dirs = [] of String

      sources = Dir.children(path).sort!.map { |child| File.join(path, child) }
      sources.each do |source|
        next unless File.file?(source)
        next if File.basename(source).starts_with?('.')
        next if IGNORED_INVENTORY_EXTENSIONS.any? { |extension| source.ends_with?(extension) }

        # Parse each YAML source once: the preload feeds the plugin
        # dispatch (and the yaml plugin's source map). A YAML parse
        # failure here is NOT fatal - it falls through to the plugin
        # dispatch, whose yaml attempt raises it.
        is_yaml_source = yaml_inventory_source?(source)
        if is_yaml_source
          text = File.read(source)
          doc = begin
            Krikri::YamlUserData.parse(text)
          rescue YAML::ParseException | YAML::Error
            nil
          end
          merged_map = doc ? YamlSourceMap.scan(text) : nil
        else
          doc = nil
          merged_map = nil
        end
        preload = doc && merged_map ? {doc, merged_map} : nil

        # A `constructed` source is dispatched like any other and gets
        # `merged` as its existing inventory, so its options transform the
        # hosts merged so far at this sorted position - real processes a
        # directory's sources in filename order, so one sorted before the
        # sources that declare the hosts sees NO hosts (issue #2714).
        directory_prior = prior_groups.try(&.dup) || Set(String).new
        directory_prior.concat(merged.groups.keys)
        inventory, source_failures = parse_source_collect(source, playbook_dir, defer_vars: true, yaml_preload: preload, partial_target: merged, prior_groups: directory_prior)
        failures.try &.concat(source_failures)
        if inventory
          merge_inventory(merged, inventory)
          parsed_any = true
          processed_dirs << path
        end
      end

      unless parsed_any
        # Real's directory parse leaves whatever a failed inner file already
        # declared in the one shared inventory, even when no file parsed.
        if target = partial_target
          merge_inventory(target, merged)
        end
        failures.try &.push(FailedInventorySource.new(path, [] of InventoryPluginFailure))
        return nil
      end

      load_group_and_host_vars(merged, path, playbook_dir) unless defer_vars
      merged
    end

    # A `constructed` source transforms the hosts merged so far, at the
    # sorted position its filename gives it: real processes a directory's
    # sources in filename order, so a constructed file sorted before the
    # sources that declare the hosts sees NO hosts (issue #2714). Deferring
    # it to the end of the directory instead transformed every host.
    #
    # The expression view is real Constructable.get_all_host_vars: the
    # host's own inline vars plus the inline vars of the groups
    # host.get_groups() names, which mid-parse are the host's groups and
    # their explicit parents, never the implicit `all` - `all` has no
    # parent edge, so it only reaches the list when an earlier source
    # declared the host under it (live-verified vs 2.21.6, issue #2811).
    # use_vars_plugins: true additionally re-runs the configured vars
    # plugins over the sources processed so far, in real's order: the
    # plugins' group-tier values come after the inline group vars but under
    # the group_vars files (host_group_vars runs after a legacy plugin
    # within one source), then the host's own inline vars, then the
    # plugins' host-tier values, then the host_vars file (issue #2822).
    #
    # All of it is merged for this step only and rolled back afterwards -
    # see restore_constructed_layer. The rollback runs even when a strict
    # expression fails the source: the group vars are krikri's way to expose
    # them to the expressions, not host vars real would leave behind, and
    # the failed source's own partial compose results still have to stay
    # (real never rolls those back either).
    #
    # *source* is the constructed file's own path, used only to place the
    # conditional-as-template deprecation's Origin (issue #2812).
    # *playbook_dir* locates the playbook-adjacent vars plugin directories
    # for use_vars_plugins (issue #2822).
    private def self.apply_constructed_source(inventory : Inventory, doc : YAML::Any,
                                              source_dirs : Array(String), source : String,
                                              playbook_dir : String?) : Nil
      before = snapshot_host_vars(inventory)
      host_groups = constructed_host_groups(inventory)
      use_vars_plugins = InventoryPlugins.constructed_use_vars_plugins?(doc)
      # Asked before the inline group layer goes on, so the plugins see real's
      # Host objects (a host carries only its own inline vars; group vars are
      # resolved by the expression view, not stored on the host). The tiers
      # are merged at their precedence positions below.
      plugin_tiers = use_vars_plugins ? PythonVarsRunner.constructed_tiers(inventory, host_groups, source_dirs, playbook_dir) : nil
      apply_constructed_inline_group_vars(inventory, host_groups)
      if use_vars_plugins
        PythonVarsRunner.apply_constructed_group_tier(inventory, plugin_tiers)
        apply_constructed_group_vars_files(inventory, host_groups, source_dirs)
      end
      restore_host_vars(inventory, before)
      if use_vars_plugins
        PythonVarsRunner.apply_constructed_host_tier(inventory, plugin_tiers)
        apply_constructed_host_vars_files(inventory, source_dirs)
      end
      after_groups = snapshot_host_vars(inventory)
      begin
        InventoryPlugins.apply_constructed_options(inventory, doc, source)
      ensure
        restore_constructed_layer(inventory, before, after_groups)
      end
    end

    # The groups real's Constructable sees through host.get_groups() when a
    # constructed source runs mid-parse: the host's groups following
    # explicit parent edges, plus `all` only when an earlier source
    # declared the host under it directly. Sorted by (depth, priority,
    # name), real's own group-var combine order.
    private def self.constructed_host_groups(inventory : Inventory) : Hash(String, Array(String))
      all_group = inventory.groups["all"]?
      depths = group_depths(inventory)
      groups_by_host = Hash(String, Array(String)).new
      inventory.hosts.each_key do |name|
        groups = inventory.groups_for(name).dup
        groups << "all" if all_group && all_group.hosts.has_key?(name)
        groups.sort_by! do |group_name|
          {depths[group_name]? || 0,
           inventory.groups[group_name]?.try(&.priority) || 1_i64,
           group_name}
        end
        groups_by_host[name] = groups
      end
      groups_by_host
    end

    private def self.apply_constructed_inline_group_vars(inventory : Inventory, host_groups : Hash(String, Array(String))) : Nil
      host_groups.each do |host_name, groups|
        next unless host = inventory.hosts[host_name]?
        groups.each do |group_name|
          next unless group = inventory.groups[group_name]?
          apply_group_vars_to_host(group, host)
        end
      end
    end

    # `use_vars_plugins: true`: the group_vars/<group> files real's
    # host_group_vars plugin loads for every source processed before the
    # constructed file. A later source wins a key two sources both set
    # (real combines one source's whole plugin result at a time); within a
    # source the groups apply in constructed_host_groups order, since
    # real's own host.get_groups() insertion order is not reproducible for
    # ancestors (a Python set walk).
    private def self.apply_constructed_group_vars_files(inventory : Inventory, host_groups : Hash(String, Array(String)), source_dirs : Array(String)) : Nil
      return if source_dirs.empty?
      inventory.hosts.each do |host_name, host|
        groups = host_groups[host_name]? || [] of String
        source_dirs.each do |dir|
          groups.each do |group_name|
            apply_vars_file(inventory, [host], File.join(dir, "group_vars", group_name))
          end
        end
      end
    end

    # The host_vars/<host> half of the same vars-plugin pass, layered above
    # the host's own inline vars - real combines host.get_vars() with the
    # plugin's result before merging it over the group layers.
    private def self.apply_constructed_host_vars_files(inventory : Inventory, source_dirs : Array(String)) : Nil
      return if source_dirs.empty?
      inventory.hosts.each do |host_name, host|
        source_dirs.each do |dir|
          apply_vars_file(inventory, [host], File.join(dir, "host_vars", host_name))
        end
      end
    end

    # Folds *source* into *target*: hosts are unioned (a host named in
    # two files keeps both files' vars, later file winning per key), and
    # so are groups, their members, their children and their vars.
    private def self.merge_inventory(target : Inventory, source : Inventory) : Nil
      source.hosts.each do |name, host|
        if existing = target.hosts[name]?
          host.vars.each do |key, value|
            existing.vars[key] = value
            # The later file's value wins, so its origin travels with it.
            if origin = host.var_origins[key]?
              existing.var_origins[key] = origin
            else
              existing.var_origins.delete(key)
            end
          end
          existing.user = host.user if host.user
          existing.port = host.port if host.port
        else
          target.add_host(host)
        end
      end

      source.vars_file_errors.each do |hostname, error|
        target.record_vars_file_error(hostname, error)
      end

      source.groups.each do |name, group|
        target_group = target.get_or_create_group(name)
        group.hosts.each_key do |hostname|
          # Deliberately the TARGET's copy of the host, so a host merged
          # from an earlier file stays one object across every group it
          # belongs to (group vars are applied through these references).
          if host = target.hosts[hostname]?
            target_group.add_host(host)
          end
        end
        group.children.each { |child| target_group.add_child(child) }
        if group.priority_explicit?
          target_group.priority = group.priority
          target_group.priority_explicit = true
        end
        group.vars.each do |key, value|
          target_group.vars[key] = value
          if origin = group.var_origins[key]?
            target_group.var_origins[key] = origin
          else
            target_group.var_origins.delete(key)
          end
        end
      end
    end

    # `-i "alpha,beta,"` - a literal list of hosts rather than a file.
    #
    # Unlike an INI host line, a host_list entry is never range-expanded:
    # real's host_list plugin calls parse_address(entry, allow_ranges=False)
    # and adds the entry VERBATIM when that fails, so `-i 'web[01:03],'` is
    # ONE host literally named `web[01:03]`, not web01..web03
    # (live-verified vs 2.21.6). A range-looking entry also keeps any
    # `:port` suffix rather than splitting it: real extracts the port first,
    # rejects the range afterwards, then falls back to the untouched
    # original, so `web[01:03]:2222` stays one whole literal host.
    def self.parse_host_list(path : String, playbook_dir : String? = nil, defer_vars : Bool = false) : Inventory
      inventory = Inventory.new

      path.split(',').each do |entry|
        entry = entry.strip
        next if entry.empty?

        # Same `host:port` split as the file-based sources (verified with
        # `ansible-inventory -i '127.0.0.1:2202,' --list`).
        hostname, entry_port = split_host_port(entry)
        if hostname.includes?('[')
          hostname = entry
          entry_port = nil
        end

        host = Host.new(hostname)
        # Real's host_list source has no path, so InventoryData records
        # the CLI string itself as inventory_file and basedir() finds no
        # file or directory to derive inventory_dir from, leaving it
        # None (live-verified vs 2.21.6) - issue #2792.
        host.inventory_source = path
        seed_entry_port(host, entry_port) if entry_port
        inventory.add_host(host)
        inventory.get_or_create_group("ungrouped").add_host(host)
        inventory.get_or_create_group("all").add_host(host)
      end

      # Ansible's host_list source has no inventory directory, but
      # playbook-adjacent group_vars/host_vars still apply (the common
      # `ansible-playbook -i localhost, play.yml` shape).
      unless defer_vars
        load_group_and_host_vars(inventory, nil, playbook_dir)
      end

      inventory
    end

    # Parse a dynamic inventory: run the executable with --list and parse
    # its JSON output, in Ansible's standard dynamic inventory shape:
    #
    #   {
    #     "group1": {"hosts": ["h1", "h2"], "vars": {...}, "children": [...]},
    #     "group2": ["h3"],                    # shorthand: bare host list
    #     "_meta": {"hostvars": {"h1": {...}}} # optional but preferred -
    #                                          # avoids a --host call per host
    #   }
    #
    # If the script doesn't provide _meta.hostvars, falls back to the
    # older, slower per-host `--host <name>` convention Ansible also
    # supports. Only inventory scripts (the original, universal dynamic
    # inventory mechanism - any executable, any language) are implemented;
    # Ansible's newer YAML-defined inventory *plugins* (aws_ec2.yml and
    # friends, each with its own config schema and API calls) are not.
    def self.parse_dynamic(path : String, playbook_dir : String? = nil, defer_vars : Bool = false) : Inventory
      inventory = Inventory.new

      output = IO::Memory.new
      error = IO::Memory.new
      status = Process.run(path, ["--list"], output: output, error: error)
      unless status.success?
        raise "Dynamic inventory script '#{path}' failed (--list): #{error.to_s.strip}"
      end

      begin
        json = JSON.parse(output.to_s)
      rescue ex : JSON::ParseException
        raise "Dynamic inventory script '#{path}' did not return valid JSON: #{ex.message}"
      end

      json.as_h.each do |group_name, group_data|
        next if group_name.to_s == "_meta"
        apply_dynamic_group(inventory, group_name.to_s, group_data)
      end

      # The script plugin validates _meta whenever the key is present, and a
      # violation rejects the WHOLE source rather than falling back to what
      # the groups declared. `hostvars` must be a dict: the plugin reads it
      # with `gdata.get('hostvars')` and raises naming the type it found when
      # the key is missing (None) or holds anything else (issue #2740).
      if meta = json["_meta"]?
        meta_hash = meta.as_h?
        unless meta_hash
          # A non-dict _meta fails before that, in the plugin's JSON profile
          # detection, so it carries the decoder's wording (live-verified
          # against 2.21.6).
          raise "Unable to get JSON decoder for inventory script result: Value contains '_meta' which is '#{json_native_type_name(meta)}' instead of 'dict'."
        end

        hostvars = meta_hash["hostvars"]?
        hostvars_hash = hostvars.try(&.as_h?)
        unless hostvars_hash
          raise "Value contains '_meta.hostvars' which is '#{json_native_type_name(hostvars)}' instead of 'dict'."
        end

        # hostvars only DECORATE hosts some group's list already declared:
        # the plugin loops over the hosts it learned from the groups and
        # reads `data_from_meta.get(host, {})` for each, so an entry naming a
        # host no group lists is silently ignored instead of inventing one
        # (issue #2739).
        hostvars_hash.each do |hostname, vars_json|
          if host = inventory.hosts[hostname.to_s]?
            apply_host_vars_json(host, vars_json)
          end
        end
      else
        # No _meta at all: this script only supports the older per-host
        # convention, so fetch each discovered host's vars individually.
        inventory.hosts.each_value do |host|
          fetch_dynamic_host_vars(path, host)
        end
      end

      # A script-discovered host still has the script as its declaring
      # source: real sets current_source to it before the plugin runs, so
      # add_host stamps inventory_file/inventory_dir on every host the
      # script lists (issue #2792).
      inventory.hosts.each_value do |host|
        host.inventory_source ||= File.expand_path(path)
      end

      unless defer_vars
        load_group_and_host_vars(inventory, File.dirname(path), playbook_dir)
      end

      inventory
    end

    # Seeds a host's ansible_port var from a split `host:port` entry.
    # Callers apply the entry's own vars afterwards, so an explicit
    # `ansible_port=` assignment still wins (see parse_host_line).
    private def self.seed_entry_port(host : Host, entry_port : Int32) : Nil
      host.vars["ansible_port"] = JSON::Any.new(entry_port.to_i64)
      host.port = entry_port
    end

    # Apply one top-level group entry from a dynamic inventory's --list
    # output - either the shorthand bare-array form or the full
    # {hosts:, vars:, children:} hash form.
    private def self.apply_dynamic_group(inventory : Inventory, group_name : String, group_data : JSON::Any) : Nil
      group = inventory.get_or_create_group(group_name)

      if hosts_array = group_data.as_a?
        hosts_array.each { |hval| group.add_host(get_or_create_dynamic_host(inventory, hval.as_s)) }
        return
      end

      hash = group_data.as_h?
      return unless hash

      if hosts_list = hash["hosts"]?.try(&.as_a?)
        hosts_list.each { |hval| group.add_host(get_or_create_dynamic_host(inventory, hval.as_s)) }
      end

      if vars_hash = hash["vars"]?.try(&.as_h?)
        vars_hash.each { |k, v| group.set_variable(k.to_s, Vault.maybe_decrypt_json(v)) }
      end

      if children = hash["children"]?.try(&.as_a?)
        children.each do |itm|
          group.add_child(itm.as_s)
          inventory.get_or_create_group(itm.as_s)
        end
      end
    end

    private def self.get_or_create_dynamic_host(inventory : Inventory, name : String) : Host
      inventory.hosts[name]? || begin
        host = Host.new(name)
        inventory.add_host(host)
        host
      end
    end

    # The type name real's `native_type_name` prints in an inventory script's
    # rejection message (`NoneType`, `list`, `str`, ...), from the JSON shape
    # that produced it.
    private def self.json_native_type_name(value : JSON::Any?) : String
      return "NoneType" if value.nil?

      case value.raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      when String  then "str"
      when Array   then "list"
      else              "dict"
      end
    end

    # Apply a hostvars hash (from _meta.hostvars or a --host call) to a
    # host, handling ansible_user/ansible_port the same way inline
    # inventory vars already do.
    private def self.apply_host_vars_json(host : Host, vars_json : JSON::Any) : Nil
      hash = vars_json.as_h?
      return unless hash

      hash.each do |key, value|
        key_str = key.to_s
        json_value = Vault.maybe_decrypt_json(value)
        host.vars[key_str] = json_value

        case key_str
        when "ansible_user"
          host.user = json_value.as_s? || host.user
        when "ansible_port"
          host.port = json_value.as_i? || json_value.as_s?.try(&.to_i?) || host.port
        end
      end
    end

    # Older/simpler dynamic inventory scripts (no _meta) expect one
    # `--host <name>` call per host instead.
    private def self.fetch_dynamic_host_vars(path : String, host : Host) : Nil
      output = IO::Memory.new
      status = Process.run(path, ["--host", host.name], output: output, error: Process::Redirect::Close)
      return unless status.success?

      begin
        json = JSON.parse(output.to_s)
      rescue JSON::ParseException
        return
      end

      apply_host_vars_json(host, json)
    end

    # A group real's ini plugin has been told about but has not seen
    # DECLARED yet: a `[group:vars]` section before any `[group]`, or a
    # child named in a `[parent:children]` section before its own
    # declaration. Either is legal as long as a later section declares
    # the group; what is left pending is a source-wide parse error.
    private record PendingGroupDeclaration, line : Int32, state : Symbol, name : String, parents : Array(String)

    # Parse INI format inventory. Every failure leaves through
    # IniInventoryError so the warning block carries real's own wording
    # ("Failed to parse inventory: <cause>", Origin the file) and the
    # hosts/groups declared before the bad line, which real keeps.
    def self.parse_ini(path : String, playbook_dir : String? = nil, defer_vars : Bool = false,
                       known_groups : Set(String)? = nil) : Inventory
      parse_ini_file(path, playbook_dir, defer_vars, known_groups)
    end

    private def self.parse_ini_file(path : String, playbook_dir : String?, defer_vars : Bool,
                                    known_groups : Set(String)?) : Inventory
      inventory = Inventory.new
      begin
        parse_ini_lines(path, playbook_dir, defer_vars, inventory, known_groups)
        inventory
      rescue ex : IniInventoryError
        raise ex
      rescue ex : Exception
        if inventory_input_error?(ex)
          raise IniInventoryError.new(path, ex.message || ex.class.name, inventory)
        end
        raise ex
      end
    end

    private def self.parse_ini_lines(path : String, playbook_dir : String?, defer_vars : Bool, inventory : Inventory,
                                     known_groups : Set(String)?) : Nil
      content = File.read(path)

      current_group : String? = nil
      group_type = :hosts # :hosts, :vars or :children, per the current section

      # Real resolves group references at the END of the file, in
      # insertion order, so a child or a [group:vars] section declared
      # before its group is legal but one never declared rejects the
      # whole source (plugins/inventory/ini.py's pending_declarations).
      pending_declarations = {} of String => PendingGroupDeclaration

      content.lines.each_with_index do |raw_line, line_idx|
        # The raw line and its 1-based number travel with every parse
        # call: an inventory var's VarOrigin is the defining LINE (real
        # prints no column for inventory origins and underlines the whole
        # line).
        line = raw_line.strip
        line_no = line_idx + 1

        # Empty lines and comments (`#`/`;`) carry no entries.
        next if line.empty? || line.starts_with?("#") || line.starts_with?(";")

        # Check for group header. The shape is ansible's own ini section
        # regex: a non-empty, space- and ':'-free group name, an optional
        # `:tag`, a literal `]`, then optional whitespace and a `#`
        # comment. That trailing comment is not cosmetic - ansible's own
        # ini plugin EXAMPLES write `[apache:children] # child groups ...`,
        # and treating such a line as a host line invented a host named
        # "[apache:children]" and silently dropped the group.
        if match = line.match(/\A\[([^:\]\s]+)(?::(\w+))?\](?:\s*#.*)?\z/)
          current_group = match[1]
          group_type = case tag = match[2]?
                       when "vars"     then :vars
                       when "children" then :children
                       when nil        then :hosts
                       else
                         # Real refuses the whole source: a tag is either
                         # hosts (implicit), vars or children.
                         raise "Section [#{current_group}:#{tag}] has unknown type: #{tag}"
                       end

          # A [group:vars] header alone does not declare the group; a
          # later [group] or [group:children] does. Record the pending
          # dependency unless this group was already declared.
          if group_type == :vars && !group_declared?(inventory, known_groups, current_group) && !pending_declarations.has_key?(current_group)
            pending_declarations[current_group] = PendingGroupDeclaration.new(line_no, :vars, current_group, [] of String)
          end

          inventory.get_or_create_group(current_group)

          # A non-vars header DECLARES the group, resolving whatever the
          # file had queued for it: a pending child is attached to all
          # its parents now, a pending vars dependency simply goes away.
          if group_type != :vars
            if declaration = pending_declarations[current_group]?
              if declaration.state == :children
                add_pending_children(inventory, current_group, pending_declarations)
              elsif declaration.state == :vars
                pending_declarations.delete(current_group)
              end
            end
          end
          next
        elsif line.starts_with?('[') && line.ends_with?(']')
          # Starts and ends like a section but did not match the shape
          # (a space in the name, an unclosed bracket inside, ...).
          raise "Invalid section entry: '#{line}'. Please make sure that there are no spaces in the section entry, and that there are no other invalid characters"
        end

        # Dispatch on the current section's kind.
        if current_group
          case group_type
          when :hosts
            parse_host_line(line, current_group, inventory, path, line_no)
          when :vars
            parse_var_line(line, current_group, inventory, path, line_no)
          when :children
            parse_child_line(line, current_group, inventory, line_no, pending_declarations, known_groups)
          end
        else
          # No group - add to ungrouped
          parse_host_line(line, "ungrouped", inventory, path, line_no)
        end
      end

      # Whatever is still pending was never declared: the first one (in
      # file order) rejects the source, exactly as real reports only the
      # first unresolved reference.
      pending_declarations.each_value do |declaration|
        if declaration.state == :vars
          raise "Section [#{declaration.name}:vars] not valid for undefined group '#{declaration.name}'."
        else
          raise "Section [#{declaration.parents.last}:children] includes undefined group '#{declaration.name}'."
        end
      end

      # The whole precedence pass - inline [group:vars] sections,
      # group_vars/host_vars files, then the inline host lines - see
      # load_group_and_host_vars.
      unless defer_vars
        load_group_and_host_vars(inventory, File.dirname(path), playbook_dir)
      end
    end

    # Whether *name* is already a group for this run: declared by this
    # file, or by a source parsed before it (real validates against its
    # one shared inventory, so a later file's child may point at a group
    # an earlier file declared).
    private def self.group_declared?(inventory : Inventory, known_groups : Set(String)?, name : String) : Bool
      inventory.groups.has_key?(name) || (known_groups.try(&.includes?(name)) || false)
    end

    # Resolves a child group declaration now that the group exists:
    # attach it to every parent that named it while pending, and recurse
    # for a parent that is itself still pending as a child (a chain of
    # [a:children] b / [b:children] c is one declaration's worth of
    # pending work).
    private def self.add_pending_children(inventory : Inventory, group_name : String,
                                          pending_declarations : Hash(String, PendingGroupDeclaration)) : Nil
      declaration = pending_declarations.delete(group_name) || return
      declaration.parents.each do |parent|
        inventory.get_or_create_group(parent).add_child(group_name)
        if parent_declaration = pending_declarations[parent]?
          if parent_declaration.state == :children
            add_pending_children(inventory, parent, pending_declarations)
          end
        end
      end
    end

    # Parse YAML format inventory
    def self.parse_yaml(path : String, playbook_dir : String? = nil, defer_vars : Bool = false) : Inventory
      text = File.read(path)
      UnsafeValues.mark_yaml_text(text, path)
      parse_yaml(path, Krikri::YamlUserData.parse(text), playbook_dir, YamlSourceMap.scan(text), defer_vars)
    rescue ex : YAML::ParseException | YAML::Error
      raise "Invalid YAML in inventory file: #{ex.message}"
    end

    # Overload taking an already-parsed document - parse_directory hands
    # over the doc it already read for its constructed-source sniff, so
    # each directory source is read + parsed once, not twice.
    def self.parse_yaml(path : String, yaml : YAML::Any, playbook_dir : String? = nil, source_map : YamlSourceMap? = nil, defer_vars : Bool = false) : Inventory
      inventory = Inventory.new

      # A document with a truthy top-level `plugin:` key is a plugin
      # CONFIG file, not a YAML inventory - real's yaml plugin refuses it
      # (plugins/inventory/yaml.py), which is what makes `plugin: yaml`
      # itself unparseable and leaves only `auto` to try it (issue
      # #2721). A falsy value is not a plugin marker and is treated as an
      # ordinary (empty) group named `plugin`, as real does.
      if root = yaml.as_h?
        if plugin_value = root[YAML::Any.new("plugin")]?
          unless python_falsy?(plugin_value)
            raise "Plugin configuration YAML file, not YAML inventory"
          end
        end
      end

      # YAML inventory structure: every top-level key is a group (Ansible's
      # yaml inventory plugin iterates them all) - not just `all:`, which
      # silently produced an empty inventory for the legal top-level
      # `webservers:` group-file shape. A null definition is still a group
      # (`emptygroup:` is a declared empty group), and a non-mapping one is
      # warned about and skipped; both are handled by parse_yaml_group
      # (issue #2717).
      if root = yaml.as_h?
        # Real's plugin adds each group as it reaches it and never rolls
        # back, so a document whose SECOND entry is invalid still leaves
        # the first one (and the failing group itself) in the run
        # (issue #2854).
        begin
          root.each do |group_name, group_def|
            parse_yaml_group(group_name, group_def, inventory, path, source_map, group_name.to_s)
          end
        rescue ex : PartialInventoryError
          raise ex
        rescue ex : Exception
          raise PartialInventoryError.new(ex.message || ex.class.name, inventory) if inventory_input_error?(ex)
          raise ex
        end
      elsif yaml.raw.nil?
        raise "Parsed empty YAML file"
      else
        raise "Invalid data from file, expected dictionary and got:\n\n#{python_native_str(yaml)}"
      end

      # The whole precedence pass - inline vars: blocks, group_vars/
      # host_vars files, then the inline hosts: vars - see
      # load_group_and_host_vars.
      unless defer_vars
        load_group_and_host_vars(inventory, File.dirname(path), playbook_dir)
      end

      inventory
    end

    # Parse TOML inventory - the `toml` plugin ansible-core's default
    # INVENTORY_ENABLED ends with, and the one that claims every `.toml`
    # source. Its shape differs from the YAML plugin's: `hosts` and `vars`
    # must be tables and `children` a list of group names, so it gets its
    # own group walker (issue #2736).
    def self.parse_toml(path : String, playbook_dir : String? = nil, defer_vars : Bool = false) : Inventory
      inventory = Inventory.new

      # Real's plugin error wraps the decoder failure without its detail,
      # and its `repr` of the path is the single-quoted form.
      data = begin
        Krikri.with_yaml_bigint_marker { Krikri::YamlUserData.escape_tree(TomlParser.parse(File.read(path))) }
      rescue TomlParser::Error
        raise "TOML file '#{path}' is invalid."
      end

      root = data.as_h?
      raise "Parsed empty TOML file" if root.nil? || root.empty?
      # A truthy top-level `plugin:` is a plugin configuration file, as in
      # real's `data.get('plugin')` test; a falsy one is an ordinary group
      # named `plugin` that the walker warns about and skips (issue #3442).
      if plugin_value = root[YAML::Any.new("plugin")]?
        raise "Plugin configuration TOML file, not TOML inventory" unless python_falsy?(plugin_value)
      end

      root.each do |group_name, group_def|
        # Real's plugin adds each group as it reaches it and never rolls
        # back, so a document whose later entry is invalid still leaves
        # the earlier ones (and the failing group itself) in the run
        # (issue #2854).
        begin
          parse_toml_group(group_name, group_def, inventory, path)
        rescue ex : PartialInventoryError
          raise ex
        rescue ex : Exception
          raise PartialInventoryError.new(ex.message || ex.class.name, inventory) if inventory_input_error?(ex)
          raise ex
        end
      end

      unless defer_vars
        load_group_and_host_vars(inventory, File.dirname(path), playbook_dir)
      end

      inventory
    end

    # One group walker for the YAML and TOML inventory plugins, which
    # share the get-or-create / vars / hosts / children walk but differ
    # where real's two plugins differ (live-verified on 2.21.6, issue
    # #3442): YAML lists `vars`/`children`/`hosts` as mappings (with a
    # bare-string shorthand), TOML takes `vars`/`hosts` as tables and
    # `children` as a list of names. YAML words a type error with its
    # datatag class and accepts a falsy host value as `{}`, TOML words
    # it with the plain builtin class and refuses every non-table host
    # value. Non-string group/host/child names are refused in both,
    # except that TOML keys are always strings by construction.
    private def self.parse_yaml_group(group_name : YAML::Any, yaml : YAML::Any, inventory : Inventory, origin_path : String? = nil, source_map : YamlSourceMap? = nil, prefix : String = "") : Nil
      parse_inventory_group(group_name, yaml, inventory, :yaml, origin_path, source_map, prefix)
    end

    private def self.parse_toml_group(group_name : YAML::Any, yaml : YAML::Any, inventory : Inventory, origin_path : String) : Nil
      parse_inventory_group(group_name, yaml, inventory, :toml, origin_path, nil, group_name.to_s)
    end

    private def self.parse_inventory_group(group_name_any : YAML::Any, yaml : YAML::Any, inventory : Inventory, format : Symbol,
                                           origin_path : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      group_data = yaml.as_h?
      # Real warns and skips a group definition that is neither a mapping
      # nor null; it is not a group at all, so nothing is declared.
      unless group_data || yaml.raw.nil?
        STDERR.puts "[WARNING]: Skipping '#{group_name_any}' as this is not a valid group definition"
        return
      end

      group_name = require_inventory_name(group_name_any, format, group: true)
      group = inventory.get_or_create_group(group_name)
      return if group_data.nil?

      if format == :yaml
        {"vars", "children", "hosts"}.each do |section|
          if value = group_data[YAML::Any.new(section)]?
            if entry = value.as_s?
              group_data[YAML::Any.new(section)] = YAML::Any.new({YAML::Any.new(entry) => YAML::Any.new(nil)})
            end
          end
        end
        {"vars", "children", "hosts"}.each do |section|
          if value = group_data[YAML::Any.new(section)]?
            raw = value.raw
            unless raw.nil? || raw.is_a?(Hash)
              raise "Invalid \"#{section}\" entry for \"#{group_name}\" group, requires a dictionary, found \"#{python_tagged_type(raw)}\" instead."
            end
          end
        end

        if hosts_yaml = group_data[YAML::Any.new("hosts")]?.try(&.as_h?)
          hosts_yaml.each do |host_key, host_vars|
            host_pattern = require_inventory_name(host_key, format, host: true)
            unless host_vars.raw.is_a?(Hash) || python_falsy?(host_vars)
              raise "Invalid data from file, expected dictionary and got:\n\n#{python_native_str(host_vars)}"
            end
            hostname_pattern, entry_port = split_host_port(host_pattern)
            expand_host_range(hostname_pattern).each do |hostname|
              host = get_or_create_inventory_host(inventory, hostname, origin_path)
              seed_entry_port(host, entry_port) if entry_port
              if host_vars_hash = host_vars.as_h?
                host_vars_hash.each do |key, value|
                  key_text = Vault.yaml_key_text(key, typed_keys: true, time_mode: :marker)
                  host.vars[key_text] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker))
                  if origin_path && source_map && (pos = source_map.at?("#{prefix}/hosts/#{host_key}/#{key}"))
                    host.var_origins[key_text] = FileVarOrigin.new(File.expand_path(origin_path), pos[0], pos[1])
                  end
                  sync_inventory_host_var(host, key_text, value)
                end
              end
              group.add_host(host)
            end
          end
        end

        if vars_yaml = group_data[YAML::Any.new("vars")]?.try(&.as_h?)
          vars_yaml.each do |key, value|
            key_text = Vault.yaml_key_text(key, typed_keys: true, time_mode: :marker)
            consumed = group.set_variable(key_text, Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker)))
            if !consumed && origin_path && source_map && (pos = source_map.at?("#{prefix}/vars/#{key}"))
              group.var_origins[key_text] = FileVarOrigin.new(File.expand_path(origin_path), pos[0], pos[1])
            end
          end
        end

        if children_yaml = group_data[YAML::Any.new("children")]?.try(&.as_h?)
          children_yaml.each do |child_name, child_yaml|
            parse_yaml_group(child_name, child_yaml, inventory, origin_path, source_map, "#{prefix}/children/#{child_name}")
            group.add_child(child_name.to_s)
          end
        end
        return
      end

      group_data.each do |key_any, value|
        key = key_any.as_s? || key_any.to_s
        case key
        when "vars"
          vars_data = value.as_h?
          unless vars_data
            raise "Invalid \"vars\" entry for \"#{group_name}\" group, requires a dict, found \"#{python_plain_type(value.raw)}\" instead."
          end
          vars_data.each do |var_key, var_value|
            var_name = require_inventory_name(var_key, format)
            consumed = group.set_variable(var_name, Vault.maybe_decrypt_json(Vault.yaml_value_to_json(var_value, typed_keys: true, time_mode: :marker)))
            apply_toml_var_origin(group, var_name, origin_path) unless consumed
          end
        when "children"
          children_data = value.as_a?
          unless children_data
            raise "Invalid \"children\" entry for \"#{group_name}\" group, requires a list, found \"#{python_plain_type(value.raw)}\" instead."
          end
          children_data.each do |child|
            child_name = require_inventory_name(child, format, group: true)
            inventory.get_or_create_group(child_name)
            group.add_child(child_name)
          end
        when "hosts"
          hosts_data = value.as_h?
          unless hosts_data
            raise "Invalid \"hosts\" entry for \"#{group_name}\" group, requires a dict, found \"#{python_plain_type(value.raw)}\" instead."
          end
          hosts_data.each do |host_key, host_vars|
            host_pattern = require_inventory_name(host_key, format, host: true)
            vars_data = host_vars.as_h?
            unless vars_data
              raise "Invalid data from file, expected dictionary and got:\n\n#{python_native_str(host_vars)}"
            end
            hostname_pattern, entry_port = split_host_port(host_pattern)
            expand_host_range(hostname_pattern).each do |hostname|
              host = get_or_create_inventory_host(inventory, hostname, origin_path)
              seed_entry_port(host, entry_port) if entry_port
              vars_data.each do |var_key, var_value|
                var_name = require_inventory_name(var_key, format)
                host.vars[var_name] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(var_value, typed_keys: true, time_mode: :marker))
                apply_toml_var_origin(host, var_name, origin_path)
                sync_inventory_host_var(host, var_name, var_value)
              end
              group.add_host(host)
            end
          end
        else
          STDERR.puts "[WARNING]: Skipping unexpected key \"#{key}\" in group \"#{group_name}\", only \"vars\", \"children\" and \"hosts\" are valid"
        end
      end
    end

    private def self.require_inventory_name(name : YAML::Any, format : Symbol, host : Bool = false, group : Bool = false) : String
      if found = name.as_s?
        return found
      end
      if host
        raise "Host pattern #{python_native_str(name)} must be a string. Enclose integers/floats in quotation marks."
      end
      type_name = format == :yaml ? python_tagged_type(name.raw) : python_plain_type(name.raw)
      if group
        raise "Unable to add group #{python_native_str(name)}: Invalid group name supplied, expected a string but got #{type_name} for #{python_native_str(name)}" if format == :yaml
        raise "Invalid group name supplied, expected a string but got #{type_name} for #{python_native_str(name)}"
      end
      raise "Invalid variable name supplied, expected a string but got #{type_name} for #{python_native_str(name)}"
    end

    private def self.get_or_create_inventory_host(inventory : Inventory, hostname : String, origin_path : String?) : Host
      if host = inventory.hosts[hostname]?
        return host
      end
      host = Host.new(hostname)
      host.inventory_source = File.expand_path(origin_path) if origin_path
      inventory.add_host(host)
      host
    end

    private def self.sync_inventory_host_var(host : Host, key : String, value : YAML::Any) : Nil
      case key
      when "ansible_user"
        host.user = value.as_s? || host.user
      when "ansible_port"
        host.port = value.as_i? || value.as_s?.try(&.to_i?) || host.port
      end
    end

    # Real's TOML plugin hands plain tomllib values (no datatag Origin),
    # so the undefined-variable chain stops at the plugin/source origin
    # with the raw value as its text, exactly like a CLI extra var
    # (issue #3442).
    private def self.apply_toml_var_origin(target : Host | HostGroup, var_name : String, origin_path : String?) : Nil
      return unless origin_path
      label = "<inventory plugin 'toml' with source '#{File.expand_path(origin_path)}'>"
      text = target.is_a?(Host) ? target.vars[var_name]?.try(&.raw) : target.vars[var_name]?.try(&.raw)
      target.var_origins[var_name] = TextVarOrigin.new(label, text.is_a?(String) ? text : text.to_s)
    end

    # The plain python type name the TOML inventory plugin's own messages
    # use. Its values come straight from tomllib (no ansible datatags), so
    # these are the builtin class names.
    private def self.python_plain_type(value : YAML::Any::Type) : String
      case value
      when Nil
        "<class 'NoneType'>"
      when Bool
        "<class 'bool'>"
      when Int64
        "<class 'int'>"
      when Float64
        "<class 'float'>"
      when String
        "<class 'str'>"
      when Array(YAML::Any)
        "<class 'list'>"
      when Hash(YAML::Any, YAML::Any)
        "<class 'dict'>"
      else
        "<class 'object'>"
      end
    end

    # Expands one inventory host entry into every hostname it names, the
    # way ansible-core's expand_hostname_range does. It splits at the
    # FIRST `[`...`]`, expands that bound list, then recurses on any
    # further range in the result - so `db[01:03]node[1:2]` is the full
    # cross product, not just its last range. An empty begin is 0
    # (`x[:2]` -> x0 x1 x2); an empty end, unequal zero-padded widths
    # and a non-numeric/non-letter bound are parse errors; an empty range
    # (`z[3:1]`) names no host rather than staying literal. A plain
    # hostname (no `[`) is returned unchanged.
    def self.expand_host_range(entry : String) : Array(String)
      return [entry] unless entry.includes?('[')

      open = entry.index('[')
      close = entry.index(']')
      # Real replaces the first `[` and the first `]` before splitting;
      # anything else is not a range it can make sense of.
      if open.nil? || close.nil? || close < open
        raise "host range must be begin:end or begin:end:step"
      end

      head = entry[0, open]
      bounds = entry[(open + 1)...close].split(':')
      unless bounds.size == 2 || bounds.size == 3
        raise "host range must be begin:end or begin:end:step"
      end

      beg = bounds[0]
      ending = bounds[1]
      beg = "0" if beg.empty?
      raise "host range must specify end value" if ending.empty?

      # Zero-padding comes from how the BEGIN was written; the end must
      # use the same width or real refuses the whole source.
      width = 0
      if beg[0] == '0' && beg.size > 1
        width = beg.size
        unless width == ending.size
          raise "host range must specify equal-length begin and end formats"
        end
      end

      tail = close + 1 < entry.size ? entry[(close + 1)..] : ""
      rendered = [] of String

      alpha_beg = ASCII_LETTERS.index(beg)
      alpha_end = ASCII_LETTERS.index(ending)
      if alpha_beg && alpha_end
        raise "host range must have begin <= end" if alpha_beg > alpha_end

        alpha_step = bounds.size == 3 ? bounds[2].to_i? : 1
        if alpha_step.nil? || alpha_step == 0
          # Python's slice rejects that step, falls back to `int()` on
          # letter bounds, and reports the begin bound it cannot convert.
          raise "invalid literal for int() with base 10: '#{beg}'"
        end
        if alpha_step > 0
          index = alpha_beg
          while index <= alpha_end
            rendered << ASCII_LETTERS[index].to_s
            index += alpha_step
          end
        end
        # A negative step with begin <= end selects nothing in Python.
      else
        from = beg.to_i? || raise "invalid literal for int() with base 10: '#{beg}'"
        to = ending.to_i? || raise "invalid literal for int() with base 10: '#{ending}'"
        step = bounds.size == 3 ? (bounds[2].to_i? || raise "invalid literal for int() with base 10: '#{bounds[2]}'") : 1
        raise "range() arg 3 must not be zero" if step == 0

        value = from
        while step > 0 ? value <= to : value >= to
          rendered << (width > 0 ? value.to_s.rjust(width, '0') : value.to_s)
          value += step
        end
      end

      names = [] of String
      rendered.each do |part|
        names.concat(expand_host_range("#{head}#{part}#{tail}"))
      end
      names
    end

    # The port half of ansible-core's parse_address
    # (lib/ansible/parsing/utils/addresses.py), applied BEFORE range
    # expansion exactly as its ini/yaml/host_list inventory sources do:
    # `beta:2345` and `192.168.0.1:2202` split into (host, port),
    # `[::1]:2202` - the only port form an IPv6 literal accepts - splits
    # through the bracketed form, and anything else keeps its colons
    # (`::1`, `foo:22:33`, `web[01:03]`). The result is the hostname
    # WITHOUT the port and the port as a value for ansible_port - the
    # documented `host:port` inventory form (issue #1067). An entry
    # whose host part would be empty (`:2202`) is left untouched: real
    # rejects the token outright ("Not a valid network hostname") and
    # this parser has no fatal-error path to mirror that with, so the
    # pre-split literal behavior is kept instead of inventing a
    # nameless host.
    private def self.split_host_port(entry : String) : {String, Int32?}
      match = entry.match(/\A\[(.+)\]:([0-9]+)\z/) ||
              entry.match(/\A((?:[^:\[\]]|\[[^\]]*\])*):([0-9]+)\z/)
      return {entry, nil} unless match
      host = match[1]
      return {entry, nil} if host.empty?
      {host, match[2].to_i}
    end

    # Parse host line from INI. *path*/*line_no* label the line for
    # Host#var_origins.
    private def self.parse_host_line(line : String, group_name : String, inventory : Inventory, path : String? = nil, line_no : Int32 = 0) : Nil
      # Format: hostname key=value key=value
      #
      # Split the way Ansible does - `shlex.split`, not a plain
      # whitespace split. Two things follow from that, both verified
      # against ansible-core 2.19.4: a quoted value may CONTAIN spaces
      # (`w1 motd='hello there'` is one token), and the quotes are
      # consumed by the splitter, so what reaches the value parser is
      # already unquoted. That second part is why `w1 port="6"` is the
      # INT 6 here while `port="6"` inside a [group:vars] block is the
      # STRING "6" - there the quotes survive into literal_eval, which
      # reads them as a Python string literal.
      parts = shlex_split(line)
      return if parts.empty?

      # A `host:port` entry (the documented INI form) splits into the
      # hostname and an ansible_port value before the token is looked at
      # any further - ansible-core's ini plugin runs parse_address's
      # port half first and only then expands ranges, so
      # `web[01:03]:2202` is three hosts all on port 2202. Verified
      # against `ansible-inventory --list`: the inventory hostname is
      # the host part ALONE and ansible_port lands as an INT var.
      host_pattern, entry_port = split_host_port(parts[0])

      # real's ini plugin overrides the shared host-pattern expander with
      # two checks of its own (plugins/inventory/ini.py): a pattern still
      # ending in ':' after the port half was split off is reserved for
      # `<host>:<port>`, and `---` is the YAML-file marker, never a host.
      # Both reject the WHOLE source (issue #2728).
      if host_pattern.strip.ends_with?(':') && entry_port.nil?
        raise "Invalid host pattern '#{host_pattern}' supplied, ending in ':' is not allowed, this character is reserved to provide a port."
      end

      # Real shlex-splits the line with comments ON, then requires every
      # remaining token to be key=value - a bare `;` (or any other token
      # without `=`) is a hard parse error, not something to ignore.
      variables = [] of {String, String}
      parts[1..-1].each do |part|
        unless part.includes?("=")
          raise "Expected key=value host variable assignment, got: #{part}"
        end
        key, value = part.split("=", 2)
        variables << {key, value}
      end

      # A host entry may be a RANGE standing for several hosts -
      # `web[01:03]`, `n[1:3]`, `h[a:c]`, `x[01:10:3]`, `srv[1:2].ex.com`.
      expand_host_range(host_pattern).each do |hostname|
        if hostname.strip == "---"
          raise "Invalid host pattern '#{host_pattern}' supplied, '---' is normally a sign this is a YAML file."
        end

        host = inventory.hosts[hostname]?
        unless host
          host = Host.new(hostname)
          # Who declared this host is recorded here, where it is first
          # created, so a second source listing the same host keeps the
          # first one's inventory_file/inventory_dir - real's add_host
          # writes them only for a host it has not seen before (issue
          # #2792).
          host.inventory_source = File.expand_path(path) if path
          inventory.add_host(host)
        end

        # The split port becomes an ansible_port VAR, seeded before the
        # line's own key=value pairs apply - ansible's inventory
        # add_host(host, port=...) sets it first and the inline
        # assignments overwrite it, so `127.0.0.1:2202 ansible_port=2223`
        # ends up on 2223 (verified with `ansible-inventory --list`).
        # The end-of-line ansible_port handling below then mirrors it
        # onto Host#port.
        if entry_port
          seed_entry_port(host, entry_port)
          if path
            host.var_origins["ansible_port"] = FileVarOrigin.new(File.expand_path(path), line_no, 0)
          end
        end

        # Apply the line's key=value pairs.
        variables.each do |(key, value)|
          host.vars[key] = parse_value(value)
          # Origin of the inline value: the defining inventory line, no
          # column - real's inventory origins render line-only.
          if path
            host.var_origins[key] = FileVarOrigin.new(File.expand_path(path), line_no, 0)
          end
        end

        # ansible_host deliberately leaves host.name alone: the
        # connection layer reads it from host vars directly.

        # Mirror ansible_user/ansible_port onto the Host fields.
        if ansible_user = host.vars["ansible_user"]?.try(&.as_s?)
          host.user = ansible_user
        end

        # Special handling for ansible_port
        if ansible_port = host.vars["ansible_port"]?
          if port = ansible_port.as_i?
            host.port = port
          elsif port = ansible_port.as_s?.try(&.to_i?)
            host.port = port
          end
        end

        group = inventory.get_or_create_group(group_name)
        group.add_host(host)
      end
    end

    # Parse variable line from INI. *path*/*line_no* label the line for
    # HostGroup#var_origins (applied to member hosts by apply_group_vars).
    private def self.parse_var_line(line : String, group_name : String, inventory : Inventory, path : String? = nil, line_no : Int32 = 0) : Nil
      unless line.includes?("=")
        raise "Expected key=value, got: #{line}"
      end

      key, value = line.split("=", 2)
      group = inventory.get_or_create_group(group_name)
      key = key.strip
      consumed = group.set_variable(key, parse_value(value.strip))
      if path && !consumed
        group.var_origins[key] = FileVarOrigin.new(File.expand_path(path), line_no, 0)
      end
    end

    # Parse child group line from INI
    private def self.parse_child_line(line : String, group_name : String, inventory : Inventory, line_no : Int32 = 0,
                                      pending_declarations : Hash(String, PendingGroupDeclaration)? = nil,
                                      known_groups : Set(String)? = nil) : Nil
      # Real's groupname pattern is the name up to whitespace-plus-`#`
      # (an inline comment); a `#` with no whitespace before it is part of
      # the name (`kid#x` is a legal group name).
      match = line.match(/\A([^:\]\s]+)(?:\s*#.*)?\z/)
      unless match
        raise "Expected group name, got: #{line}"
      end
      child_group_name = match[1]
      group = inventory.get_or_create_group(group_name)

      # A child named before its own [group] section is legal: real
      # queues the reference and only rejects the source when the group
      # is never declared (issue #2728). Creating the group here would
      # have made an undefined child look declared.
      if group_declared?(inventory, known_groups, child_group_name)
        group.add_child(child_group_name)
      elsif pending = pending_declarations
        if declaration = pending[child_group_name]?
          declaration.parents << group_name
        else
          pending[child_group_name] = PendingGroupDeclaration.new(line_no, :children, child_group_name, [group_name])
        end
      else
        inventory.get_or_create_group(child_group_name)
        group.add_child(child_group_name)
      end
    end

    # The python type name real's yaml inventory plugin interpolates into
    # `Invalid "<section>" entry for "<group>" group, requires a dictionary,
    # found "<type>" instead.`. Ansible's YAML loader hands the plugin
    # tagged subclasses, so an int/float/list prints as its datatag class
    # while a bool stays the plain builtin (live-verified on 2.21.6).
    private def self.python_tagged_type(value : YAML::Any::Type) : String
      case value
      when Bool
        "<class 'bool'>"
      when Int64
        "<class 'ansible.module_utils._internal._datatag._AnsibleTaggedInt'>"
      when Float64
        "<class 'ansible.module_utils._internal._datatag._AnsibleTaggedFloat'>"
      when Array(YAML::Any)
        "<class 'ansible.module_utils._internal._datatag._AnsibleTaggedList'>"
      when Hash(YAML::Any, YAML::Any)
        "<class 'ansible.module_utils._internal._datatag._AnsibleTaggedDict'>"
      when String
        "<class 'ansible.module_utils._internal._datatag._AnsibleTaggedStr'>"
      when Time
        "<class 'ansible.module_utils._internal._datatag._AnsibleTaggedDate'>"
      else
        "<class 'object'>"
      end
    end

    # True for the values Python treats as false: null, false, 0, 0.0 and
    # empty string/list/mapping. Real's `value or {}` on a host's vars
    # relies on exactly this set (live-verified on 2.21.6).
    private def self.python_falsy?(value : YAML::Any) : Bool
      case raw = value.raw
      when Nil
        true
      when Bool
        !raw
      when Int64
        raw == 0
      when Float64
        raw == 0.0
      when String
        raw.empty?
      when Array(YAML::Any)
        raw.empty?
      when Hash(YAML::Any, YAML::Any)
        raw.empty?
      else
        false
      end
    end

    # str() of a YAML value the way Python prints it, for the error texts
    # real builds with an f-string or to_native().
    private def self.python_native_str(value : YAML::Any) : String
      case raw = value.raw
      when Nil
        "None"
      when Bool
        raw ? "True" : "False"
      when String
        raw
      when Array(YAML::Any)
        "[" + raw.map { |item| python_repr(item) }.join(", ") + "]"
      when Hash(YAML::Any, YAML::Any)
        "{" + raw.map { |key, item| "#{python_repr(key)}: #{python_repr(item)}" }.join(", ") + "}"
      else
        raw.to_s
      end
    end

    private def self.python_repr(value : YAML::Any) : String
      case raw = value.raw
      when String
        "'#{raw}'"
      else
        python_native_str(value)
      end
    end

    # Apply every static-inventory variable layer to *inventory*, in
    # ansible-core's documented precedence order (lowest first). Real's
    # VariableManager combines `C.VARIABLE_PRECEDENCE` layers with
    # combine_vars (a later layer overrides a key an earlier one set), then
    # overlays the host's own vars and the two host_vars trees:
    #
    #   1. inline group vars on the implicit `all` group
    #   2. inline group vars on every named group (deepest group last)
    #   3. inventory-tree group_vars/all, per -i source in order
    #   4. playbook-tree group_vars/all
    #   5. inventory-tree group_vars/<group>, per source in order
    #   6. playbook-tree group_vars/<group>
    #   7. inline host vars (the inventory file/script host line)
    #   8. inventory-tree host_vars/<host>, per source in order
    #   9. playbook-tree host_vars/<host>
    #
    # The three inversions of issue #2711 all follow from this order: a
    # host_vars file outranks an inline host line, an inventory host_vars
    # file outranks a playbook group_vars file, and an inventory group_vars
    # file outranks a playbook group_vars/all. The named-group file layers
    # deliberately do NOT share one depth ranking across trees: real applies
    # every inventory-tree named-group file, then every playbook-tree
    # named-group file, so a shallower playbook group still beats a deeper
    # inventory group (live-verified against 2.21.6). Within one tree the
    # deeper group wins; a tie is broken by group name, later name winning.
    #
    # Parsed group_vars/host_vars files for one apply_inventory_vars
    # pass (issue #3442): the same file is read and parsed once, not once
    # per host, and the cache dies with the pass. Values handed to hosts
    # are deep copies, so two hosts sharing a file never share mutable
    # state; vault failures are replayed per host exactly as the
    # uncached code recorded them.
    private class VarsFileCache
      record Entry, vars : Hash(String, JSON::Any), origins : Hash(String, VarOrigin)?, vault_message : String?, error : VarsFileLoadError?

      getter entries = Hash(String, Entry).new

      def deep_copy(value : JSON::Any) : JSON::Any
        case raw = value.raw
        when Hash
          copied = Hash(String, JSON::Any).new
          raw.each { |k, v| copied[k] = deep_copy(v) }
          JSON::Any.new(copied)
        when Array
          JSON::Any.new(raw.map { |item| deep_copy(item) })
        else
          value
        end
      end
    end

    private def self.deep_copy_json(value : JSON::Any) : JSON::Any
      case raw = value.raw
      when Hash
        copied = Hash(String, JSON::Any).new
        raw.each { |k, v| copied[k] = deep_copy_json(v) }
        JSON::Any.new(copied)
      when Array
        JSON::Any.new(raw.map { |item| deep_copy_json(item) })
      else
        value
      end
    end

    # Real's loader error normalization for a YAML syntax error in a
    # vars file: capitalize the context and full-stop the message.
    private def self.normalize_vars_yaml_error(message : String) : String
      if match = message.match(/\A(.+?) at line \d+, column \d+, (while .+)\z/)
        problem = match[1]
        context = match[2].sub(/ at line \d+, column \d+\z/, "")
        "#{capitalize_vars_yaml_first(context)} #{problem}."
      else
        stripped = message.sub(/ at line \d+, column \d+\z/, "")
        capitalized = capitalize_vars_yaml_first(stripped)
        capitalized.ends_with?(".") ? capitalized : "#{capitalized}."
      end
    end

    private def self.capitalize_vars_yaml_first(text : String) : String
      text.empty? ? text : "#{text[0].upcase}#{text[1..]}"
    end

    # Python class name combine_vars reports for a non-mapping vars file
    # root. Ansible YAML tags int/float/string/list/dict; bool stays plain.
    private def self.yaml_combine_type_name(value : YAML::Any) : String
      case value.raw
      when Bool                       then "bool"
      when Int64                      then "_AnsibleTaggedInt"
      when Float64                    then "_AnsibleTaggedFloat"
      when String                     then "_AnsibleTaggedStr"
      when Array(YAML::Any)           then "_AnsibleTaggedList"
      when Hash(YAML::Any, YAML::Any) then "_AnsibleTaggedDict"
      else                                 "NoneType"
      end
    end

    private def self.cached_vars_file(cache : VarsFileCache?, path : String) : VarsFileCache::Entry
      if cache
        if entry = cache.entries[path]?
          return entry
        end
      end
      entry = begin
        text = Vault.maybe_decrypt(File.read(path))
        UnsafeValues.mark_yaml_text(text, path)
        yaml = Krikri::YamlUserData.parse(text)
        hash = yaml.as_h?
        if hash
          parsed = Hash(String, JSON::Any).new
          origins = Hash(String, VarOrigin).new
          source_map = YamlSourceMap.scan(text)
          hash.each do |key, value|
            key_str = Vault.yaml_key_text(key, typed_keys: true, time_mode: :marker)
            parsed[key_str] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker))
            if pos = source_map.at?(key.to_s)
              origins[key_str] = FileVarOrigin.new(File.expand_path(path), pos[0], pos[1])
            end
          end
          VarsFileCache::Entry.new(parsed, origins, nil, nil)
        elsif python_falsy?(yaml)
          # Empty/null/false-y roots are ignored by real (`if new_data:`).
          VarsFileCache::Entry.new(Hash(String, JSON::Any).new, nil, nil, nil)
        else
          message = "Could not process '#{path}': failed to combine variables, expected dicts but got a 'dict' and a '#{yaml_combine_type_name(yaml)}'."
          error = VarsFileLoadError.new(path, message, "[ERROR]: #{message}")
          VarsFileCache::Entry.new(Hash(String, JSON::Any).new, nil, nil, error)
        end
      rescue ex : Vault::Error
        VarsFileCache::Entry.new(Hash(String, JSON::Any).new, nil, Vault.decrypt_failure_message(ex), nil)
      rescue ex : YAML::ParseException | YAML::Error
        # Real's host_group_vars fails the run's host-var load with
        # "YAML parsing failed: ..." after the PLAY banner, rc 4; the
        # direct parser API keeps the path-bearing message.
        normalized = normalize_vars_yaml_error(ex.message || "invalid YAML")
        message = "Invalid YAML in #{path}: #{ex.message}"
        error = VarsFileLoadError.new(path, message, "[ERROR]: YAML parsing failed: #{normalized}")
        VarsFileCache::Entry.new(Hash(String, JSON::Any).new, nil, nil, error)
      end
      if cache
        cache.entries[path] = entry
      end
      entry
    end

    # group_vars/<name> and host_vars/<name> may each be one file (any of
    # VARS_FILENAME_EXTENSIONS, extensionless included) or a DIRECTORY whose
    # files all load in sorted order - #vars_files_for resolves one layer's
    # files the way ansible's host_group_vars plugin does.
    private def self.load_group_and_host_vars(inventory : Inventory, inventory_dir : String?, playbook_dir : String? = nil) : Nil
      inventory.reconcile_ungrouped!
      apply_inventory_vars(inventory, [inventory_dir], playbook_dir)
    end

    # The full precedence pass over a merged inventory. *inventory_dirs*
    # are the adjacent-vars directories of the `-i` sources in command-line
    # order (nil for a host-list source); the playbook tree follows them.
    private def self.apply_inventory_vars(inventory : Inventory, inventory_dirs : Array(String?), playbook_dir : String?, defer_errors : Bool = false) : Nil
      # The inventory file/script's own host vars are already on each Host
      # and belong at layer 7, above every group layer. Lift them off so
      # the group layers below can fill their keys, then put them back.
      inline_host_vars = snapshot_host_vars(inventory)
      inventory.hosts.each_value do |host|
        host.vars.clear
        host.var_origins.clear
      end

      cache = VarsFileCache.new
      ordered = ordered_group_names(inventory)
      apply_inline_group_vars(inventory, ordered)

      dirs = inventory_dirs.compact
      dirs.each { |source_dir| apply_all_group_vars_file(inventory, source_dir, cache) }
      if playbook_vars_dir = playbook_dir
        apply_all_group_vars_file(inventory, playbook_vars_dir, cache)
      end
      dirs.each { |source_dir| apply_named_group_vars_files(inventory, source_dir, ordered, cache) }
      if playbook_vars_dir = playbook_dir
        apply_named_group_vars_files(inventory, playbook_vars_dir, ordered, cache)
      end

      restore_host_vars(inventory, inline_host_vars)

      dirs.each { |source_dir| apply_host_vars_files(inventory, source_dir, cache) }
      if playbook_vars_dir = playbook_dir
        apply_host_vars_files(inventory, playbook_vars_dir, cache)
      end

      sync_host_connection_vars(inventory)

      unless defer_errors
        if error = inventory.first_vars_file_error
          raise error
        end
      end
    end

    # Layers 1 and 2: the inline vars a source declares on its groups.
    # ansible merges `all`'s vars first, then every named group the host
    # belongs to sorted by (depth, priority, name), so a deeper group -
    # then higher priority, then the alphabetically later name - has the
    # last word.
    private def self.apply_inline_group_vars(inventory : Inventory, ordered : Array(String)? = nil) : Nil
      if all_group = inventory.groups["all"]?
        inventory.hosts.each_value { |host| apply_group_vars_to_host(all_group, host) }
      end

      (ordered || ordered_group_names(inventory)).each do |group_name|
        group = inventory.groups[group_name]
        inventory.hosts_in_group(group_name).each do |host|
          apply_group_vars_to_host(group, host)
        end
      end
    end

    # Layer 3/4: group_vars/all.yml from one directory tree. The callers
    # run inventory sources first (in order), then the playbook tree, so a
    # later source wins within the inventory layer and the playbook layer
    # wins over all of them.
    private def self.apply_all_group_vars_file(inventory : Inventory, dir : String, cache : VarsFileCache? = nil) : Nil
      apply_vars_file(inventory, inventory.hosts.values, File.join(dir, "group_vars", "all"), cache)
    end

    # Layer 5/6: group_vars/<group>.yml from one directory tree. Sources
    # run first and the playbook tree last, so every playbook named-group
    # file outranks every inventory one. Within a tree the sorted order
    # makes the deeper (or alphabetically later) group win.
    private def self.apply_named_group_vars_files(inventory : Inventory, dir : String, ordered : Array(String)? = nil, cache : VarsFileCache? = nil) : Nil
      group_vars_dir = File.join(dir, "group_vars")
      (ordered || ordered_group_names(inventory)).each do |group_name|
        apply_vars_file(inventory, inventory.hosts_in_group(group_name), File.join(group_vars_dir, group_name), cache)
      end
    end

    # Layer 8/9: host_vars/<host>.yml from one directory tree, a later
    # source's tree winning and the playbook tree after every inventory one.
    private def self.apply_host_vars_files(inventory : Inventory, dir : String, cache : VarsFileCache? = nil) : Nil
      host_vars_dir = File.join(dir, "host_vars")
      inventory.hosts.each do |name, host|
        apply_vars_file(inventory, [host], File.join(host_vars_dir, name), cache)
      end
    end

    # Named groups in ansible's merge order (helpers.sort_groups):
    # distance from `all` (a top-level group is 1, its child 2, ...)
    # ascending, then ansible_group_priority ascending, then group name
    # ascending. combine_vars applies this list in order, so the last one
    # written wins.
    private def self.ordered_group_names(inventory : Inventory) : Array(String)
      depths = group_depths(inventory)
      names = inventory.groups.keys.reject { |name| name == "all" }
      names.sort_by! do |name|
        {depths[name]? || 1,
         inventory.groups[name]?.try(&.priority) || 1_i64,
         name}
      end
      names
    end

    # Distance from `all` for every group, computed the way
    # Group#add_child_group maintains depth: a group with no real parent is
    # a direct child of `all` (depth 1), and every child is one deeper than
    # its deepest parent. The bounded relaxation also terminates on the
    # cycles a malformed inventory can write.
    private def self.group_depths(inventory : Inventory) : Hash(String, Int32)
      depths = Hash(String, Int32).new
      inventory.groups.each_key { |name| depths[name] = name == "all" ? 0 : 1 }

      inventory.groups.size.times do
        changed = false
        inventory.groups.each do |name, group|
          next if name == "all"
          group.children.each do |child|
            next if child == "all"
            candidate = depths[name] + 1
            if candidate > (depths[child]? || 1)
              depths[child] = candidate
              changed = true
            end
          end
        end
        break unless changed
      end

      depths
    end

    # A host's own vars before any group layer runs, plus their origins.
    private def self.snapshot_host_vars(inventory : Inventory) : Hash(String, Tuple(Hash(String, JSON::Any), Hash(String, VarOrigin)))
      snapshot = Hash(String, Tuple(Hash(String, JSON::Any), Hash(String, VarOrigin))).new
      inventory.hosts.each do |name, host|
        snapshot[name] = {host.vars.dup, host.var_origins.dup}
      end
      snapshot
    end

    # Put a saved inline-host layer back on top of whatever group layers
    # have written. Keys the snapshot does not carry keep their group value
    # and origin.
    private def self.restore_host_vars(inventory : Inventory, snapshot : Hash(String, Tuple(Hash(String, JSON::Any), Hash(String, VarOrigin)))) : Nil
      inventory.hosts.each do |name, host|
        next unless (saved = snapshot[name]?)
        saved[0].each do |key, value|
          host.vars[key] = value
          if origin = saved[1][key]?
            host.var_origins[key] = origin
          else
            host.var_origins.delete(key)
          end
        end
      end
    end

    # `constructed` sources evaluate their compose/groups conditions against
    # the inline host vars plus the inline group vars of every group the
    # host belongs to (real's Constructable.get_all_host_vars merges
    # get_group_vars(host.get_groups()) in). Those group vars were merged
    # just for that step; keep only the keys the constructed pass itself
    # added or changed, so a group var is never mistaken for a host's own
    # inline var by the precedence pass that follows.
    private def self.restore_constructed_layer(inventory : Inventory, before : Hash(String, Tuple(Hash(String, JSON::Any), Hash(String, VarOrigin))), after_groups : Hash(String, Tuple(Hash(String, JSON::Any), Hash(String, VarOrigin)))) : Nil
      inventory.hosts.each do |name, host|
        next unless (saved = before[name]?)
        next unless (group_state = after_groups[name]?)

        merged_vars = saved[0].dup
        merged_origins = saved[1].dup
        host.vars.each do |key, value|
          prior = group_state[0][key]?
          next if prior && prior == value
          merged_vars[key] = value
          if origin = host.var_origins[key]?
            merged_origins[key] = origin
          else
            merged_origins.delete(key)
          end
        end
        host.vars = merged_vars
        host.var_origins = merged_origins
      end
    end

    # Layer 7 decides the two Host fields the connection layer reads; the
    # vars themselves are already merged by precedence above.
    private def self.sync_host_connection_vars(inventory : Inventory) : Nil
      inventory.hosts.each_value do |host|
        if user = host.vars["ansible_user"]?
          host.user = user.as_s? || host.user
        end
        if port = host.vars["ansible_port"]?
          host.port = port.as_i? || port.as_s?.try(&.to_i?) || host.port
        end
      end
    end

    # Load every vars file #vars_files_for finds at *base_path* and
    # overwrite its top-level keys on every given host, in ansible's order
    # (later files win). Overwriting (not set-if-absent) is what lets the
    # layer pass above express ansible's precedence: the caller invokes
    # layers from lowest to highest precedence, and inside one layer a
    # directory's files merge in filename order.
    private def self.apply_vars_file(inventory : Inventory, hosts : Array(Host), base_path : String, cache : VarsFileCache? = nil) : Nil
      vars_files_for(base_path).each { |path| apply_one_vars_file(inventory, hosts, path, cache) }
    end

    # The files ansible's host_group_vars plugin loads for *base_path* (an
    # entity path with no extension), in the plugin's own discovery order:
    # an extensionless file named exactly *base_path* wins outright, then
    # .yml, .yaml, .json; a DIRECTORY named *base_path* instead shadows all
    # of them and contributes its whole tree. Verified against 2.21.6's
    # DataLoader#find_vars_files.
    private def self.vars_files_for(base_path : String) : Array(String)
      ([""] + VARS_FILENAME_EXTENSIONS).each do |extension|
        candidate = "#{base_path}#{extension}"
        next unless File.exists?(candidate)
        return File.directory?(candidate) ? vars_files_under(candidate) : [candidate]
      end
      [] of String
    end

    # Every vars file under *dir*, depth-first in sorted filename order -
    # `_get_dir_vars_files` in ansible-core. Hidden (leading '.') and backup
    # ('~' suffix) entries are skipped, a subdirectory only recurses when its
    # own name carries no dot, and a file counts when it has a valid extension
    # or none at all.
    private def self.vars_files_under(dir : String) : Array(String)
      found = [] of String
      Dir.children(dir).sort!.each do |entry|
        next if entry.starts_with?('.') || entry.ends_with?('~')
        path = File.join(dir, entry)
        extension = File.extname(entry)
        if File.directory?(path)
          found.concat(vars_files_under(path)) if extension.empty?
        elsif extension.empty? || VARS_FILENAME_EXTENSIONS.includes?(extension)
          found << path
        end
      end
      found
    end

    private def self.apply_one_vars_file(inventory : Inventory, hosts : Array(Host), path : String, cache : VarsFileCache? = nil) : Nil
      entry = cached_vars_file(cache, path)
      if error = entry.error
        hosts.each { |host| inventory.record_vars_file_error(host.name, error) }
        return
      end
      if message = entry.vault_message
        # A whole vault-armored group_vars/host_vars file is decrypted
        # before parsing (ansible's DataLoader does the same), so a file
        # no supplied secret can open contributes no vars rather than
        # parsing to a bare string - the silent "encrypted group_vars are
        # just ignored" bug of issue #1462. ansible only reads a host's
        # vars when a play touches that host, so the refusal is recorded
        # per affected host and raised by the play loop; a play on
        # unrelated hosts runs normally.
        hosts.each { |host| host.vault_error ||= message }
        return
      end
      origins = entry.origins || Hash(String, VarOrigin).new
      hosts.each do |host|
        entry.vars.each do |key_str, value|
          host.vars[key_str] = deep_copy_json(value)
          if origin = origins[key_str]?
            host.var_origins[key_str] = origin
          else
            host.var_origins.delete(key_str)
          end
        end
      end
    end

    # Apply inline group variables to hosts, beneath whatever host vars they
    # already carry.
    #
    # Public because a CUSTOM inventory plugin source (PythonInventoryRunner)
    # populates its inventory outside this parser: its groups' vars still
    # have to reach the member hosts the way every other format's do, and a
    # constructed inventory source evaluates its conditions against the same
    # inline host + inline group view real's Constructable builds.
    def self.apply_group_vars(inventory : Inventory) : Nil
      inline_host_vars = snapshot_host_vars(inventory)
      apply_inline_group_vars(inventory)
      restore_host_vars(inventory, inline_host_vars)
    end

    private def self.apply_group_vars_to_host(group : HostGroup, host : Host) : Nil
      group.vars.each do |key, value|
        host.vars[key] = value
        if origin = group.var_origins[key]?
          host.var_origins[key] = origin
        else
          host.var_origins.delete(key)
        end
      end
    end

    # POSIX `shlex.split`, enough of it for an inventory host line:
    # whitespace separates tokens; single quotes take everything
    # literally up to the next single quote; double quotes do the same
    # but honour backslash escapes; a backslash outside quotes escapes
    # the next character; and adjacent quoted and unquoted runs
    # concatenate into ONE token (`a"b"c` is `abc`, `\'it\'\'s\'` is
    # `its`), which is the behavior a naive "strip surrounding quotes"
    # approach gets wrong. An unquoted `#` starts a comment that runs to
    # end of line, even with no whitespace before it (`a=b#c` is just
    # `a=b`) - real calls shlex.split(line, comments=True).
    private def self.shlex_split(line : String) : Array(String)
      tokens = [] of String
      current = String::Builder.new
      started = false
      index = 0

      while index < line.size
        char = line[index]

        case char
        when ' ', '\t'
          if started
            tokens << current.to_s
            current = String::Builder.new
            started = false
          end
        when '#'
          # Outside quotes a `#` ends the current token and comments out
          # the rest of the line, whitespace before it or not.
          tokens << current.to_s if started
          return tokens
        when '\''
          started = true
          index += 1
          while index < line.size && line[index] != '\''
            current << line[index]
            index += 1
          end
        when '"'
          started = true
          index += 1
          while index < line.size && line[index] != '"'
            if line[index] == '\\' && index + 1 < line.size
              index += 1
              current << line[index]
            else
              current << line[index]
            end
            index += 1
          end
        when '\\'
          started = true
          index += 1
          current << line[index] if index < line.size
        else
          started = true
          current << char
        end

        index += 1
      end

      tokens << current.to_s if started
      tokens
    end

    # An INI inventory value, typed exactly as Ansible types it - by
    # running the raw text through Python's `ast.literal_eval` and keeping
    # the string when that raises. That is a narrower rule than it looks,
    # and the difference is not cosmetic:
    #
    #   True / False        -> bool        true / false / TRUE -> STRING
    #   None                -> null        none / null / ~     -> STRING
    #   3 / -7 / 1.5        -> number      yes / no / on / off -> STRING
    #   0x10 / 0o17 / 0b101 -> int         (1, 2)              -> list
    #   [1, 2] / {'k': 'v'} -> list/dict   "a\tb"              -> a TAB
    #
    # (Verified value by value against ansible-core 2.21.6, for both
    # `[group:vars]` blocks and inline host-line vars.)
    #
    # Note the consequences: a `[all:vars] enabled=false` is the
    # *string* "false" on Ansible - which is TRUTHY - and a
    # list-valued inventory var stays a list, so `loop:` iterates its
    # elements.
    #
    # Because real uses literal_eval rather than a type-by-shape guess,
    # non-decimal ints, string ESCAPES and one-element tuples are typed
    # too: `hex=0x10` is 16, `esc="a\tb"` holds a real tab, and
    # `tuple=(1,2)` is the list [1, 2] (real's ini plugin coerces tuples
    # and sets on the way in). Bytes literals arrive as text (`b'x'` is
    # "x"). Issue #2852.
    private def self.parse_value(value : String) : JSON::Any
      # Python's tokenizer ends a line at `#` unless it is inside a string
      # literal, which is why `x=1 # trailing` is the INT 1 while
      # `y="a # b"` keeps its hash. Only the PARSE sees the stripped
      # text: a value that is no literal stays exactly what the file
      # wrote, comment and all (`z=foo # bar` is the string "foo # bar").
      if parsed = PythonLiteralParser.parse(strip_python_comment(value))
        return Krikri.escape_user_markers_json(parsed)
      end
      JSON::Any.new(Krikri.escape_user_markers(value))
    end

    # Everything after the first `#` that is not inside a quoted string,
    # the way Python's tokenizer cuts a comment off a single line. An
    # inventory value is always one line, so no newline is involved.
    private def self.strip_python_comment(value : String) : String
      quote : Char? = nil
      escaped = false
      value.each_char_with_index do |char, index|
        if quote
          if escaped
            escaped = false
          elsif char == '\\'
            escaped = true
          elsif char == quote
            quote = nil
          end
        elsif char == '\'' || char == '"'
          quote = char
        elsif char == '#'
          return value[0, index]
        end
      end
      value
    end

    # `ast.literal_eval` for the literal shapes an inventory carries:
    # numbers (decimal/hex/octal/binary, `_` separators, a leading sign),
    # strings (both quote styles, the r/b/u prefixes and the escapes they
    # carry), True/False/None, `...`, and nested lists, tuples, sets and
    # dicts. Anything else - a name like `yes`, two values side by side, an
    # f-string, a call such as `frozenset()`, an octal digit code point
    # above ASCII - is not a literal this can produce, so `parse` answers
    # nil and the caller keeps the raw text exactly as the file wrote it.
    #
    # Tuples and sets come back as lists because real coerces them on the
    # way in (ini.py's _parse_recursive_coerce_types_and_tag), and a dict's
    # keys must be strings because an inventory var is a string-keyed
    # mapping here - there is no JSON spelling for real's int-keyed dict.
    private class PythonLiteralParser
      PREFIX_CHARS = "rRbBuU"
      QUOTE_CHARS  = "'\""
      HEX_DIGITS   = "0123456789abcdefABCDEF"
      OCTAL_DIGITS = "01234567"

      # CPython's number literals, anchored at the current position. The
      # bases come before the decimal alternatives so `0x1f` is not read
      # as the int 0, and every float shape comes before the plain decimal
      # int so `1e3` is not read as the int 1 followed by junk. A float
      # needs a `.` or an exponent, which is what keeps a rejected int
      # literal (`0123`) from slipping through as one.
      NUMBER = Regex.new(
        "\\A[+-]?(?:0[xX][0-9a-fA-F](?:_?[0-9a-fA-F])*" \
        "|0[oO][0-7](?:_?[0-7])*" \
        "|0[bB][01](?:_?[01])*" \
        "|(?:[0-9](?:_?[0-9])*)?\\.[0-9](?:_?[0-9])*(?:[eE][+-]?[0-9](?:_?[0-9])*)?" \
        "|[0-9](?:_?[0-9])*\\.(?:[0-9](?:_?[0-9])*)?(?:[eE][+-]?[0-9](?:_?[0-9])*)?" \
        "|[0-9](?:_?[0-9])*[eE][+-]?[0-9](?:_?[0-9])*" \
        "|0(?:_?0)*" \
        "|[1-9](?:_?[0-9])*)")

      def self.parse(text : String) : JSON::Any?
        new(text).parse
      end

      def initialize(@text : String)
        @index = 0
      end

      def parse : JSON::Any?
        skip_space
        first = parse_value
        return nil unless first
        skip_space

        # A bare `1, 2` is a tuple in Python like `(1, 2)` is; both become
        # a list for the caller.
        items = [first] of JSON::Any
        saw_comma = false
        while current == ','
          saw_comma = true
          @index += 1
          skip_space
          break if @index >= @text.size
          following = parse_value
          return nil unless following
          items << following
          skip_space
        end
        return nil unless @index == @text.size
        return JSON::Any.new(items) if saw_comma
        first
      end

      private def current : Char?
        @text[@index]?
      end

      private def skip_space : Nil
        while (char = current) && char.ascii_whitespace?
          @index += 1
        end
      end

      private def parse_value : JSON::Any?
        char = current
        return nil unless char

        case char
        when '['
          parse_list
        when '('
          parse_paren
        when '{'
          parse_brace
        when '\'', '"'
          parse_string(raw: false)
        when '.'
          if @text[@index, 3]? == "..."
            @index += 3
            return JSON::Any.new("...")
          end
          parse_number
        when '0'..'9', '+', '-'
          parse_number
        when 'T', 'F', 'N'
          parse_keyword
        when 's'
          # `set()` is the one call literal_eval accepts, and the only
          # spelling of an EMPTY set (`{}` is the empty dict). Real tags
          # the set like every other and coerces it to the empty list.
          if @text[@index, 5]? == "set()"
            @index += 5
            return JSON::Any.new([] of JSON::Any)
          end
          nil
        else
          PREFIX_CHARS.includes?(char) ? parse_prefixed_string : nil
        end
      end

      private def parse_keyword : JSON::Any?
        if @text[@index, 4]? == "True"
          @index += 4
          return JSON::Any.new(true)
        end
        if @text[@index, 5]? == "False"
          @index += 5
          return JSON::Any.new(false)
        end
        if @text[@index, 4]? == "None"
          @index += 4
          return JSON::Any.new(nil)
        end
        nil
      end

      private def parse_number : JSON::Any?
        match = NUMBER.match(@text[@index..])
        return nil unless match
        token = match[0]
        @index += token.size

        digits = token.delete('_')
        negative = false
        if digits.starts_with?('+')
          digits = digits[1..]
        elsif digits.starts_with?('-')
          negative = true
          digits = digits[1..]
        end

        if digits.size > 2 && digits[0] == '0'
          base = case digits[1]
                 when 'x', 'X' then 16
                 when 'o', 'O' then 8
                 when 'b', 'B' then 2
                 end
          if base
            value = digits[2..].to_i64?(base: base)
            return nil unless value
            return JSON::Any.new(negative ? -value : value)
          end
        end

        if digits.includes?('.') || digits.includes?('e') || digits.includes?('E')
          # Crystal's own float parse wants a digit on both sides of the
          # dot, which CPython's `.5`/`1.` need not have.
          text = digits.starts_with?('.') ? "0#{digits}" : digits
          text = "#{text}0" if text.ends_with?('.')
          float = text.to_f64?
          return nil unless float
          return JSON::Any.new(negative ? -float : float)
        end

        value = digits.to_i64?
        return nil unless value
        JSON::Any.new(negative ? -value : value)
      end

      private def parse_list : JSON::Any?
        @index += 1 # the '['
        items = [] of JSON::Any
        loop do
          skip_space
          if current == ']'
            @index += 1
            return JSON::Any.new(items)
          end
          item = parse_value
          return nil unless item
          items << item
          skip_space
          if current == ','
            @index += 1
            next
          end
          return nil unless current == ']'
          @index += 1
          return JSON::Any.new(items)
        end
      end

      private def parse_paren : JSON::Any?
        @index += 1 # the '('
        skip_space
        if current == ')'
          @index += 1
          return JSON::Any.new([] of JSON::Any) # () is an empty tuple
        end

        first = parse_value
        return nil unless first
        skip_space
        unless current == ','
          return nil unless current == ')'
          @index += 1
          return first # `(x)` is just x; only a comma makes a tuple
        end

        @index += 1 # the ','
        items = [first] of JSON::Any
        loop do
          skip_space
          if current == ')'
            @index += 1
            return JSON::Any.new(items)
          end
          item = parse_value
          return nil unless item
          items << item
          skip_space
          if current == ','
            @index += 1
            next
          end
          return nil unless current == ')'
          @index += 1
          return JSON::Any.new(items)
        end
      end

      # A brace literal is a dict when its first element is followed by a
      # colon and a SET otherwise - `{}` itself is the empty dict, and
      # `set()` the empty set. Which one it is cannot be told from the
      # opening brace, so the first element is parsed before committing
      # (issue #2852's own repro carries `setv={1,2}`).
      private def parse_brace : JSON::Any?
        @index += 1 # the '{'
        skip_space
        if current == '}'
          @index += 1
          return JSON::Any.new({} of String => JSON::Any)
        end

        first = parse_value
        return nil unless first
        skip_space
        return parse_set_body(first) unless current == ':'

        @index += 1 # the ':'
        skip_space
        entries = {} of String => JSON::Any
        key_text = first.as_s? || return nil
        value = parse_value
        return nil unless value
        entries[key_text] = value
        loop do
          skip_space
          if current == '}'
            @index += 1
            return JSON::Any.new(entries)
          end
          return nil unless current == ','
          @index += 1
          skip_space
          # A trailing comma before the brace is legal in Python.
          if current == '}'
            @index += 1
            return JSON::Any.new(entries)
          end
          key = parse_value
          return nil unless key
          key_text = key.as_s? || return nil
          skip_space
          return nil unless current == ':'
          @index += 1
          skip_space
          value = parse_value
          return nil unless value
          entries[key_text] = value
        end
      end

      # The rest of a set literal, its first element already parsed. A
      # duplicate collapses the way it does in the Python set, and the
      # written order is kept: real's own order is the set's hash order,
      # which for a small int is the value itself and for a string varies
      # per process, so this only claims the reproducible cases.
      private def parse_set_body(first : JSON::Any) : JSON::Any?
        items = [first] of JSON::Any
        loop do
          if current == '}'
            @index += 1
            return JSON::Any.new(items)
          end
          return nil unless current == ','
          @index += 1
          skip_space
          # A trailing comma before the brace is legal in Python.
          if current == '}'
            @index += 1
            return JSON::Any.new(items)
          end
          item = parse_value
          return nil unless item
          items << item unless items.any? { |existing| existing == item }
          skip_space
        end
      end

      # A string's r/b/u prefix, in the one or two-letter combinations
      # CPython accepts (`rb'x'`, `Rb'x'`, `u'x'`). `f` is deliberately
      # absent: an f-string is not a literal, so it falls through to the
      # caller's raw text, as literal_eval's rejected JoinedStr node does.
      private def parse_prefixed_string : JSON::Any?
        raw = false
        flags = Set(Char).new
        while flags.size < 2 && (char = current) && PREFIX_CHARS.includes?(char)
          flag = char.downcase
          return nil if flags.includes?(flag)
          if flag == 'u'
            return nil unless flags.empty?
          elsif flags.includes?('u')
            return nil
          end
          flags.add?(flag)
          raw = true if flag == 'r'
          @index += 1
        end
        return nil if flags.empty?
        return nil unless (char = current) && QUOTE_CHARS.includes?(char)
        parse_string(raw)
      end

      private def parse_string(raw : Bool) : JSON::Any?
        quote = current
        return nil unless quote
        @index += 1
        text = String::Builder.new
        loop do
          char = current
          return nil unless char # unterminated
          if char == '\\'
            if raw
              # A raw string keeps the backslash, and still consumes the
              # character after it, so `r'\'` cannot end the literal.
              text << char
              @index += 1
              escaped = current
              return nil unless escaped
              text << escaped
              @index += 1
              next
            end
            @index += 1
            return nil unless append_escape(text)
            next
          end
          @index += 1
          return JSON::Any.new(text.to_s) if char == quote
          text << char
        end
      end

      # One backslash escape of a (non-raw) string literal, with the
      # backslash already consumed. Python keeps an escape it does not
      # know as the backslash plus the character (`'\d'` is two
      # characters), which is what the final else does.
      private def append_escape(text : String::Builder) : Bool
        char = current
        return false unless char
        @index += 1

        case char
        when 'n'  then text << '\n'
        when 't'  then text << '\t'
        when 'r'  then text << '\r'
        when 'a'  then text << '\a'
        when 'b'  then text << '\b'
        when 'f'  then text << '\f'
        when 'v'  then text << '\v'
        when '\\' then text << '\\'
        when '\'' then text << '\''
        when '"'  then text << '"'
        when '\n' then nil # a line continuation contributes nothing
        when 'x'  then return append_hex_code(text, 2)
        when 'u'  then return append_hex_code(text, 4)
        when 'U'  then return append_hex_code(text, 8)
        when '0'..'7'
          # Up to three octal digits, the first one already consumed.
          octal = String.build do |digits|
            digits << char
            while digits.bytesize < 3 && (next_char = current) && OCTAL_DIGITS.includes?(next_char)
              digits << next_char
              @index += 1
            end
          end
          return append_codepoint(text, octal.to_i32(base: 8))
        else
          text << '\\' << char
        end
        true
      end

      private def append_hex_code(text : String::Builder, size : Int32) : Bool
        digits = @text[@index, size]?
        return false unless digits && digits.size == size
        return false unless digits.each_char.all? { |digit| HEX_DIGITS.includes?(digit) }
        @index += size
        append_codepoint(text, digits.to_i32(base: 16))
      end

      private def append_codepoint(text : String::Builder, code : Int32) : Bool
        return false if code < 0 || code > 0x10FFFF || (0xD800 <= code <= 0xDFFF)
        text << code.chr
        true
      end
    end

    # Validate inventory
    # Inventory statistics for the `-vvv` summary in krikri-playbook.cr.
    def self.stats(inventory : Inventory) : Hash(String, Int32)
      {
        "hosts"  => inventory.hosts.size,
        "groups" => inventory.groups.size - 2, # Exclude 'all' and 'ungrouped'
        "vars"   => inventory.groups.sum { |_, group| group.vars.size },
      }
    end

    def self.validate(inventory : Inventory) : Array(String)
      warnings = [] of String

      if inventory.hosts.empty? && Krikri::AnsibleConfig.localhost_warning_enabled?
        warnings << "provided hosts list is empty, only localhost is available. Note that the implicit localhost does not match 'all'"
      end

      warnings
    end
  end
end
