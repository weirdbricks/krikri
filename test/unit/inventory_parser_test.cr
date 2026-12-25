require "../minitest_helper"
require "file_utils"
require "../../src/krikri/inventory_parser"

private def root : String
  PluginSpecHelper.tmp_path("inventory_parser_spec")
end

private def build_pattern_inventory
  parse_ini(<<-INI)
    [web]
    web1.example.com
    web2.example.com
    web10

    [db]
    db1
    INI
end

private def write(path : String, content : String)
  Dir.mkdir_p(File.dirname(path))
  File.write(path, content)
end

private def parse_ini(content : String)
  write(File.join(root, "inventory.ini"), content)
  Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))
end

private def write_script(path : String, content : String)
  write(path, content)
  File.chmod(path, 0o755)
end

describe Krikri::InventoryParser do
  before_each do
    FileUtils.rm_rf(root) if Dir.exists?(root)
    Dir.mkdir_p(root)
  end

  describe "INI value parsing" do
    it "parses an unquoted integer as a number" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 port=8080
        INI
      inventory.hosts["web1"].vars["port"].must_equal(JSON::Any.new(8080_i64))
    end

    it "parses an unquoted float as a number" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 version=2.5
        INI
      inventory.hosts["web1"].vars["version"].must_equal(JSON::Any.new(2.5))
    end

    # Ansible runs INI values through Python's `ast.literal_eval`, which
    # knows only `True`/`False` and `None`: `true`, `false`, `TRUE`, `yes`,
    # `no` and `on` all stay plain strings (issue #2852).
    it "keeps lowercase true/yes as strings, the way literal_eval does" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 active=true enabled=yes switched=on
        INI
      inventory.hosts["web1"].vars["active"].must_equal(JSON::Any.new("true"))
      inventory.hosts["web1"].vars["enabled"].must_equal(JSON::Any.new("yes"))
      inventory.hosts["web1"].vars["switched"].must_equal(JSON::Any.new("on"))
    end

    it "keeps lowercase false/no as strings, the way literal_eval does" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 active=false enabled=no
        INI
      inventory.hosts["web1"].vars["active"].must_equal(JSON::Any.new("false"))
      inventory.hosts["web1"].vars["enabled"].must_equal(JSON::Any.new("no"))
    end

    # Python's own spelling, and the ONLY spelling that yields a bool.
    it "parses capitalized True/False as booleans" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 active=True enabled=False
        INI
      inventory.hosts["web1"].vars["active"].must_equal(JSON::Any.new(true))
      inventory.hosts["web1"].vars["enabled"].must_equal(JSON::Any.new(false))
    end

    it "keeps a quoted integer as a string (preserving leading zeros)" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 version="0123"
        INI
      inventory.hosts["web1"].vars["version"].must_equal(JSON::Any.new("0123"))
    end

    it "keeps a quoted boolean as a string" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 flag="true"
        INI
      inventory.hosts["web1"].vars["flag"].must_equal(JSON::Any.new("true"))
    end

    it "keeps a single-quoted integer as a string" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 code='007'
        INI
      inventory.hosts["web1"].vars["code"].must_equal(JSON::Any.new("007"))
    end

    it "keeps unquoted null as a string - only Python's None is null" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 myvar=null
        INI
      inventory.hosts["web1"].vars["myvar"].must_equal(JSON::Any.new("null"))
    end

    it "parses unquoted None as JSON null" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 myvar=None
        INI
      inventory.hosts["web1"].vars["myvar"].must_equal(JSON::Any.new(nil))
    end

    # `~` is YAML's null alias, and an INI inventory is not YAML -
    # Ansible leaves it as the one-character string.
    it "keeps a bare ~ as a string" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 myvar=~
        INI
      inventory.hosts["web1"].vars["myvar"].must_equal(JSON::Any.new("~"))
    end

    it "is case-SENSITIVE for None: only Python's own spelling is null" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 a=NULL b=Null c=none d=NONE e=None
        INI
      inventory.hosts["web1"].vars["a"].must_equal(JSON::Any.new("NULL"))
      inventory.hosts["web1"].vars["b"].must_equal(JSON::Any.new("Null"))
      inventory.hosts["web1"].vars["c"].must_equal(JSON::Any.new("none"))
      inventory.hosts["web1"].vars["d"].must_equal(JSON::Any.new("NONE"))
      inventory.hosts["web1"].vars["e"].must_equal(JSON::Any.new(nil))
    end

    # Container literals parse via `ast.literal_eval` (issue #2852). In a
    # [group:vars] block the whole line is one value; a host LINE is split
    # on whitespace first (Ansible shlex-splits it), so a literal with a
    # space in it never survives there on either engine.
    it "parses Python list and dict literals into real containers" do
      inventory = parse_ini(<<-INI)
        [web]
        web1

        [web:vars]
        nums=[1, 2]
        names=['a', 'b']
        mapping={'k': 'v'}
        mixed=[True, None, 'x']
        INI
      vars = inventory.groups["web"].vars
      vars["nums"].as_a.map(&.as_i).must_equal([1, 2])
      vars["names"].as_a.map(&.as_s).must_equal(["a", "b"])
      vars["mapping"].as_h["k"].as_s.must_equal("v")
      vars["mixed"].as_a[0].as_bool.must_equal(true)
      vars["mixed"].as_a[1].raw.must_be_nil
      vars["mixed"].as_a[2].as_s.must_equal("x")
    end

    # A set is told from a dict by whether its first element is followed
    # by a colon, and real's ini plugin coerces every set to a list - so
    # `{1,2}` is [1, 2] there, not the raw text (issue #2852).
    it "parses Python set literals into lists, the way real coerces them" do
      inventory = parse_ini(<<-INI)
        [web]
        web1

        [web:vars]
        pair={1,2}
        single={7}
        empty=set()
        INI
      vars = inventory.groups["web"].vars
      vars["pair"].as_a.map(&.as_i).must_equal([1, 2])
      vars["single"].as_a.map(&.as_i).must_equal([7])
      vars["empty"].as_a.must_be_empty
    end

    it "keeps an empty brace literal as the empty dict, not the empty set" do
      inventory = parse_ini(<<-INI)
        [web]
        web1

        [web:vars]
        nothing={}
        INI
      inventory.groups["web"].vars["nothing"].as_h.must_be_empty
    end

    # literal_eval raises for anything it cannot parse, and Ansible
    # keeps the raw string when it does.
    it "keeps a malformed container literal as a string" do
      inventory = parse_ini(<<-INI)
        [web]
        web1

        [web:vars]
        broken=[1, oops]
        INI
      inventory.groups["web"].vars["broken"].must_equal(JSON::Any.new("[1, oops]"))
    end

    it "keeps an unquoted plain string as a string" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 env=staging
        INI
      inventory.hosts["web1"].vars["env"].must_equal(JSON::Any.new("staging"))
    end
  end

  describe "basic INI parsing" do
    it "parses hosts, inline vars, and group membership" do
      inventory = parse_ini(<<-INI)
        [web]
        web1 ansible_user=deploy ansible_port=2222
        INI

      host = inventory.hosts["web1"]
      host.user.must_equal("deploy")
      host.port.must_equal(2222)
      inventory.groups["web"].hosts.has_key?("web1").must_equal(true)
    end

    it "applies ansible_user/ansible_port to every host of a range entry" do
      inventory = parse_ini(<<-INI)
        [web]
        web[01:03] ansible_user=deploy ansible_port=2222
        INI

      ["web01", "web02", "web03"].each do |name|
        host = inventory.hosts[name]
        host.user.must_equal("deploy")
        host.port.must_equal(2222)
      end
    end
  end

  describe "host:port entries (issue #1067)" do
    it "splits a host:port entry into the hostname and an ansible_port var" do
      inventory = parse_ini(<<-INI)
        [g]
        127.0.0.1:2202 ansible_user=root
        web[01:02]:2200
        INI

      # Ansible names the host WITHOUT the port and sets ansible_port as
      # an int var (verified with `ansible-inventory --list`).
      inventory.hosts.has_key?("127.0.0.1:2202").must_equal(false)
      host = inventory.hosts["127.0.0.1"]
      host.port.must_equal(2202)
      host.vars["ansible_port"].as_i?.must_equal(2202)
      host.user.must_equal("root")

      # The split happens BEFORE range expansion (ansible's
      # parse_address-then-expand order), so every expanded host
      # carries the port.
      ["web01", "web02"].each do |name|
        inventory.hosts[name].port.must_equal(2200)
        inventory.hosts[name].vars["ansible_port"].as_i?.must_equal(2200)
      end
    end

    it "lets an inline ansible_port= override the entry's :port suffix" do
      inventory = parse_ini(<<-INI)
        [g]
        127.0.0.1:2202 ansible_port=2223
        INI

      host = inventory.hosts["127.0.0.1"]
      host.port.must_equal(2223)
      host.vars["ansible_port"].as_i?.must_equal(2223)
    end

    it "splits only the bracketed form of a colonful host, keeping other colons literal" do
      inventory = parse_ini(<<-INI)
        [g]
        [::1]:2202
        foo:22:33
        INI

      inventory.hosts.has_key?("[::1]").must_equal(false)
      inventory.hosts["::1"].port.must_equal(2202)
      inventory.hosts["foo:22:33"].vars["ansible_port"]?.must_be_nil
    end

    it "splits host:port keys in a YAML inventory like ansible's yaml plugin" do
      write(File.join(root, "inventory.yml"), <<-YAML)
        all:
          hosts:
            "127.0.0.1:2202":
              ansible_user: root
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))

      inventory.hosts.has_key?("127.0.0.1:2202").must_equal(false)
      host = inventory.hosts["127.0.0.1"]
      host.port.must_equal(2202)
      host.vars["ansible_port"].as_i?.must_equal(2202)
      host.user.must_equal("root")
    end

    it "splits host:port entries in a host-list source" do
      inventory = Krikri::InventoryParser.parse_host_list("127.0.0.1:2202,web1")

      inventory.hosts["127.0.0.1"].port.must_equal(2202)
      inventory.hosts.has_key?("127.0.0.1:2202").must_equal(false)
      inventory.hosts.has_key?("web1").must_equal(true)
    end
  end

  # Real's yaml inventory plugin normalises a string section shorthand to
  # `{name: null}`, still declares a group whose definition is null, and
  # refuses a section (or host var value) that is not a mapping (issue
  # #2717, live-verified against ansible-core 2.21.6).
  describe "YAML inventory shorthands and null groups (issue #2717)" do
    it "declares a string hosts/children/vars shorthand as one null entry" do
      write(File.join(root, "inventory.yml"), <<-YAML)
        all:
          children:
            web:
              hosts: web1
              vars: hello
            parent:
              children: extra
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))

      inventory.get_hosts("web").map(&.name).must_equal(["web1"])
      inventory.groups["web"].vars["hello"].raw.must_be_nil
      inventory.groups["parent"].children.must_equal(["extra"])
      inventory.groups.has_key?("extra").must_equal(true)
      inventory.groups["extra"].hosts.empty?.must_equal(true)
    end

    it "declares a top-level null group as an empty group" do
      write(File.join(root, "inventory.yml"), <<-YAML)
        all:
          hosts:
            w1:
        emptygroup:
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))

      inventory.hosts.has_key?("w1").must_equal(true)
      inventory.groups.has_key?("emptygroup").must_equal(true)
      inventory.groups["emptygroup"].hosts.empty?.must_equal(true)
      inventory.groups["emptygroup"].children.empty?.must_equal(true)
    end

    it "refuses a non-string host key" do
      write(File.join(root, "inventory.yml"), "all:\n  hosts:\n    123:\n")

      assert_raises_message(Exception, /Host pattern 123 must be a string/) do
        Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))
      end
    end

    it "refuses a non-string top-level group key (issue #3442)" do
      write(File.join(root, "inventory.yml"), "42:\n  hosts:\n    h1:\n")

      assert_raises_message(Exception, /Unable to add group 42: Invalid group name/) do
        Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))
      end
    end

    it "refuses a non-string child group key (issue #3442)" do
      write(File.join(root, "inventory.yml"), "all:\n  children:\n    42:\n  hosts:\n    h1:\n")

      assert_raises_message(Exception, /Unable to add group 42: Invalid group name/) do
        Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))
      end
    end

    it "treats a falsy plugin key as a group named plugin" do
      write(File.join(root, "inventory.yml"), "plugin:\nall:\n  hosts:\n    h1:\n")
      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))
      inventory.hosts.has_key?("h1").must_equal(true)
      inventory.groups.has_key?("plugin").must_equal(true)
    end

    it "does not share mutable group_vars state between hosts (issue #3442)" do
      write(File.join(root, "inventory.ini"), "[web]\nh1\nh2\n")
      write(File.join(root, "group_vars", "web.yml"), "shared:\n  list: [1, 2]\n  nested:\n    a: 1\n")
      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      h1_list = inventory.hosts["h1"].vars["shared"].as_h["list"].as_a
      h2_list = inventory.hosts["h2"].vars["shared"].as_h["list"].as_a
      (h1_list.object_id == h2_list.object_id).must_equal(false)
      h1_list << JSON::Any.new(99_i64)
      inventory.hosts["h2"].vars["shared"].as_h["list"].as_a.size.must_equal(2)
      h1_nested = inventory.hosts["h1"].vars["shared"].as_h["nested"].as_h
      h2_nested = inventory.hosts["h2"].vars["shared"].as_h["nested"].as_h
      (h1_nested.object_id == h2_nested.object_id).must_equal(false)
    end

    it "refuses a list hosts/children section" do
      write(File.join(root, "inventory.yml"), "all:\n  children:\n    web:\n      children: [web]\n")

      assert_raises_message(Exception, /Invalid "children" entry for "web" group, requires a dictionary/) do
        Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))
      end

      write(File.join(root, "inventory.yml"), "all:\n  children:\n    web:\n      hosts: [h1]\n")

      assert_raises_message(Exception, /Invalid "hosts" entry for "web" group, requires a dictionary/) do
        Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))
      end
    end

    it "refuses a host var value that is not a mapping" do
      write(File.join(root, "inventory.yml"), "all:\n  hosts:\n    h1: \"oops\"\n")

      assert_raises_message(Exception, /Invalid data from file, expected dictionary/) do
        Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))
      end
    end

    it "treats a falsy host var value as no vars" do
      write(File.join(root, "inventory.yml"), <<-YAML)
        all:
          hosts:
            h1: []
            h2: 0
            h3: ""
            h4: false
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))

      %w[h1 h2 h3 h4].each do |name|
        inventory.hosts[name].vars.empty?.must_equal(true)
      end
    end
  end

  # The `toml` inventory plugin (in ansible-core's default
  # INVENTORY_ENABLED) claims every `.toml` source and has its own group
  # shape: `hosts`/`vars` tables and a `children` list (issue #2736).
  describe "TOML inventory (issue #2736)" do
    it "reads tables, arrays of tables and inline host var tables" do
      write(File.join(root, "inventory.toml"), <<-TOML)
        [all.vars]
        has_java = false

        [web]
        children = ["apache", "nginx"]

        [web.hosts]
        host1 = {}
        host2 = { ansible_port = 222 }

        [nginx.hosts]
        jenkins1 = {}

        [nginx.vars]
        has_java = true
        TOML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.toml"))

      inventory.hosts.keys.sort!.must_equal(%w[host1 host2 jenkins1])
      # jenkins1 comes in through the `nginx` child group.
      inventory.get_hosts("web").map(&.name).sort!.must_equal(%w[host1 host2 jenkins1])
      inventory.hosts["host2"].port.must_equal(222)
      inventory.groups["all"].vars["has_java"].as_bool.must_equal(false)
      inventory.groups["nginx"].vars["has_java"].as_bool.must_equal(true)
      inventory.groups["web"].children.sort!.must_equal(%w[apache nginx])
      inventory.groups.has_key?("apache").must_equal(true)
    end

    it "does not misread a .toml source as INI" do
      write(File.join(root, "inventory.toml"), <<-TOML)
        [web.hosts]
        w1 = { ansible_connection = "local" }

        [web.vars]
        color = "blue"
        TOML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.toml"))

      inventory.groups.has_key?("web.hosts").must_equal(false)
      inventory.get_hosts("web").map(&.name).must_equal(["w1"])
      inventory.groups["web"].vars["color"].as_s.must_equal("blue")
      inventory.hosts["w1"].vars["ansible_connection"].as_s.must_equal("local")
    end

    it "expands a host key range and keeps datetimes and wide integers" do
      write(File.join(root, "inventory.toml"), <<-TOML)
        [db.hosts]
        "db[01:02]" = {}

        [app.hosts]
        app = { started = 1979-05-27T07:32:00Z, id = 123456789012345678901234567890 }
        TOML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.toml"))

      inventory.get_hosts("db").map(&.name).sort!.must_equal(%w[db01 db02])
      app = inventory.hosts["app"].vars
      app["started"].as_s.must_equal("1979-05-27T07:32:00+00:00")
      app["id"].as_s.must_equal(Krikri.bigint_sentinel("123456789012345678901234567890"))
    end

    it "refuses an invalid TOML file" do
      write(File.join(root, "inventory.toml"), "[web.hosts\n")

      assert_raises_message(Exception, /TOML file '.*' is invalid\./) do
        Krikri::InventoryParser.parse(File.join(root, "inventory.toml"))
      end
    end

    it "refuses a non-table hosts entry" do
      write(File.join(root, "inventory.toml"), "[g]\nhosts = 5\n")

      assert_raises_message(Exception, /Invalid "hosts" entry for "g" group, requires a dict/) do
        Krikri::InventoryParser.parse(File.join(root, "inventory.toml"))
      end
    end
    it "treats a falsy plugin key as a group named plugin (issue #3442)" do
      write(File.join(root, "inventory.toml"), "plugin = \"\"\n[all.hosts]\nh1 = {}\n")
      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.toml"))
      inventory.hosts.has_key?("h1").must_equal(true)
      inventory.groups.has_key?("plugin").must_equal(false)
    end

    it "refuses a truthy plugin key" do
      write(File.join(root, "inventory.toml"), "plugin = \"toml\"\n[all.hosts]\nh1 = {}\n")
      assert_raises_message(Exception, /Plugin configuration TOML file, not TOML inventory/) do
        Krikri::InventoryParser.parse(File.join(root, "inventory.toml"))
      end
    end

    it "refuses a non-string child name with the plain type (issue #3442)" do
      write(File.join(root, "inventory.toml"), "[all]\nchildren = [42]\n[all.hosts]\nh1 = {}\n")
      assert_raises_message(Exception, /Invalid group name supplied, expected a string but got <class 'int'> for 42/) do
        Krikri::InventoryParser.parse(File.join(root, "inventory.toml"))
      end
    end

    it "refuses a non-table host value without the YAML falsy rule" do
      write(File.join(root, "inventory.toml"), "[all.hosts]\nh1 = \"\"\n")
      assert_raises_message(Exception, /Invalid data from file, expected dictionary/) do
        Krikri::InventoryParser.parse(File.join(root, "inventory.toml"))
      end
    end

    it "records a plugin-source VarOrigin for TOML vars (issue #3442)" do
      write(File.join(root, "inventory.toml"), "[all.vars]\nmyvar = \"{{ u }}\"\n[all.hosts.h1]\nhv = \"{{ u2 }}\"\n")
      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.toml"))
      inventory.hosts["h1"].var_origins["myvar"].is_a?(Krikri::TextVarOrigin).must_equal(true)
      inventory.hosts["h1"].var_origins["hv"].is_a?(Krikri::TextVarOrigin).must_equal(true)
    end
  end

  describe "host-pattern wildcard matching (fnmatch semantics)" do
    it "matches a trailing * over literal dots" do
      inventory = build_pattern_inventory
      names = inventory.get_hosts("web*.example.com").map(&.name).sort!
      names.must_equal(["web1.example.com", "web2.example.com"])
    end

    it "treats . and other regex metacharacters as literals (fnmatch)" do
      inventory = build_pattern_inventory
      inventory.get_hosts("web1.example.com").map(&.name).must_equal(["web1.example.com"])
      # fnmatch has no special chars here, so these are literal-name
      # misses, not regex operators
      inventory.get_hosts("web1+example.com").map(&.name).must_equal([] of Krikri::Host)
      inventory.get_hosts("web(x)").map(&.name).must_equal([] of Krikri::Host)
    end

    it "matches ? as any single character" do
      inventory = build_pattern_inventory
      inventory.get_hosts("db?").map(&.name).must_equal(["db1"])
      inventory.get_hosts("web?0").map(&.name).sort!.must_equal(["web10"])
    end

    it "treats [seq] as a character class and an unclosed [ as a literal" do
      inventory = build_pattern_inventory
      inventory.get_hosts("web[12].example.com").map(&.name).sort!.must_equal(["web1.example.com", "web2.example.com"])
      inventory.get_hosts("web[1").map(&.name).must_equal([] of Krikri::Host)
    end
  end

  describe "~regex host-pattern matching (ansible's ~ term)" do
    it "matches host names by regex, anchored at the start only (re.match)" do
      inventory = build_pattern_inventory
      inventory.get_hosts("~^web").map(&.name).sort!.must_equal(["web1.example.com", "web10", "web2.example.com"])
      # re.match() anchors the start, never the end: no `^` needed, and
      # a longer pattern still matches a name it is a prefix of.
      inventory.get_hosts("~db1").map(&.name).must_equal(["db1"])
      # Anchoring means it is not a substring search: "eb" starts no name.
      inventory.get_hosts("~eb").map(&.name).must_equal([] of Krikri::Host)
    end

    it "matches a group name by regex and yields that group's hosts" do
      inventory = build_pattern_inventory
      # No host is named "web", so this can only come from the group.
      inventory.get_hosts("~^web$").map(&.name).sort!.must_equal(["web1.example.com", "web10", "web2.example.com"])
      inventory.get_hosts("~^a").map(&.name).sort!.must_equal(["db1", "web1.example.com", "web10", "web2.example.com"])
    end

    it "honours a ! exclusion whose own term is a regex" do
      inventory = build_pattern_inventory
      inventory.get_hosts("~^web:!~^web1").map(&.name).must_equal(["web2.example.com"])
    end
  end

  describe "groups_for memoization" do
    it "reflects membership changes made after a cached call" do
      # Regression guard for the groups_for index: the memo must be
      # invalidated when group membership changes (e.g. meta:
      # refresh_inventory replacing hosts/groups in place), not served
      # stale.
      inventory = parse_ini(<<-INI)
        [web]
        web1
        INI

      inventory.groups_for("web1").must_equal(["web"])

      fresh = Krikri::Inventory.new
      web2 = Krikri::Host.new("web2")
      fresh.add_host(web2)
      fresh.get_or_create_group("web").add_host(web2)
      inventory.reload_from!(fresh)

      inventory.groups_for("web2").must_equal(["web"])
      inventory.groups_for("web1").must_equal([] of String)
    end
  end

  describe "group_vars/host_vars directory loading" do
    it "applies group_vars/all.yml to every host" do
      write(File.join(root, "inventory.ini"), <<-INI)
        web1
        web2
        INI
      write(File.join(root, "group_vars", "all.yml"), <<-YAML)
        datacenter: dc1
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["web1"].vars["datacenter"].as_s.must_equal("dc1")
      inventory.hosts["web2"].vars["datacenter"].as_s.must_equal("dc1")
    end

    it "applies group_vars/<group>.yml only to that group's hosts" do
      write(File.join(root, "inventory.ini"), <<-INI)
        [web]
        web1
        [db]
        db1
        INI
      write(File.join(root, "group_vars", "web.yml"), <<-YAML)
        role: webserver
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["web1"].vars["role"].as_s.must_equal("webserver")
      inventory.hosts["db1"].vars.has_key?("role").must_equal(false)
    end

    # A parent group declared purely as a [group:children] parent must still
    # apply its own group_vars file to hosts living in its child groups.
    it "applies a parent group's group_vars file to hosts living in its :children" do
      write(File.join(root, "inventory.ini"), <<-INI)
        [backend_nodes:children]
        backend

        [backend]
        node1
        node2
        INI
      write(File.join(root, "group_vars", "backend_nodes.yml"), <<-YAML)
        ops_probe_pubkey: "ssh-ed25519 AAAATESTKEY probe@ops"
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["node1"].vars["ops_probe_pubkey"].as_s.must_equal("ssh-ed25519 AAAATESTKEY probe@ops")
      inventory.hosts["node2"].vars["ops_probe_pubkey"].as_s.must_equal("ssh-ed25519 AAAATESTKEY probe@ops")
    end

    it "lets a child group's group_vars file beat its parent's for the same key" do
      write(File.join(root, "inventory.ini"), <<-INI)
        [prod:children]
        web

        [web]
        web1
        INI
      write(File.join(root, "group_vars", "prod.yml"), <<-YAML)
        datacenter: parent-dc
        YAML
      write(File.join(root, "group_vars", "web.yml"), <<-YAML)
        datacenter: child-dc
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["web1"].vars["datacenter"].as_s.must_equal("child-dc")
    end

    it "applies a parent group's file to BOTH its direct hosts and its :children hosts" do
      write(File.join(root, "inventory.ini"), <<-INI)
        [prod:children]
        web

        [prod]
        prod1

        [web]
        web1
        INI
      write(File.join(root, "group_vars", "prod.yml"), <<-YAML)
        tier: gold
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["prod1"].vars["tier"].as_s.must_equal("gold")
      inventory.hosts["web1"].vars["tier"].as_s.must_equal("gold")
    end

    it "applies host_vars/<hostname>.yml to just that host" do
      write(File.join(root, "inventory.ini"), <<-INI)
        web1
        web2
        INI
      write(File.join(root, "host_vars", "web1.yml"), <<-YAML)
        app_version: "1.2.3"
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["web1"].vars["app_version"].as_s.must_equal("1.2.3")
      inventory.hosts["web2"].vars.has_key?("app_version").must_equal(false)
    end

    it "lets host_vars override group_vars/all for the same key" do
      write(File.join(root, "inventory.ini"), <<-INI)
        web1
        INI
      write(File.join(root, "group_vars", "all.yml"), <<-YAML)
        env: staging
        YAML
      write(File.join(root, "host_vars", "web1.yml"), <<-YAML)
        env: production
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["web1"].vars["env"].as_s.must_equal("production")
    end

    # A host_vars file ranks above the inventory file's inline host line
    # (issue #2711).
    it "lets a host_vars file win over the same key on an inline host line" do
      write(File.join(root, "inventory.ini"), <<-INI)
        web1 ansible_user=inline_user
        INI
      write(File.join(root, "host_vars", "web1.yml"), <<-YAML)
        ansible_user: file_user
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["web1"].user.must_equal("file_user")
      inventory.hosts["web1"].vars["ansible_user"].as_s.must_equal("file_user")
    end

    # Inline host vars outrank every group_vars layer, just not a host_vars
    # file (issue #2711).
    it "lets an inline host var win over the same key in group_vars/" do
      write(File.join(root, "inventory.ini"), <<-INI)
        [web]
        web1 ansible_user=inline_user
        INI
      write(File.join(root, "group_vars", "web.yml"), <<-YAML)
        ansible_user: group_user
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["web1"].user.must_equal("inline_user")
    end

    it "sets ansible_user/ansible_port from a group_vars file" do
      write(File.join(root, "inventory.ini"), <<-INI)
        [web]
        web1
        INI
      write(File.join(root, "group_vars", "web.yml"), <<-YAML)
        ansible_user: deploy
        ansible_port: 2200
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["web1"].user.must_equal("deploy")
      inventory.hosts["web1"].port.must_equal(2200)
    end

    it "does nothing when no group_vars/host_vars directories exist" do
      inventory = parse_ini(<<-INI)
        web1
        INI

      inventory.hosts["web1"].vars.empty?.must_equal(true)
    end

    # Issue #2726: real's host_group_vars plugin loads every file under
    # group_vars/<group>/ and host_vars/<host>/, recursively and in sorted
    # filename order, and accepts .json (and extensionless) vars files.
    it "loads every file in an entity vars directory, recursively, in filename order" do
      write(File.join(root, "inventory.ini"), <<-INI)
        [web]
        web1
        INI
      write(File.join(root, "group_vars", "web", "a.yml"), "common: a\na: 1\n")
      write(File.join(root, "group_vars", "web", "b.yml"), "common: b\nb: 2\n")
      write(File.join(root, "group_vars", "web", "sub", "c.yml"), "c: 3\n")
      write(File.join(root, "group_vars", "web", "d.json"), %({"d": 4}\n))
      write(File.join(root, "group_vars", "web", "e"), "e: 5\n")
      write(File.join(root, "group_vars", "web", "f.txt"), "f: 6\n")
      write(File.join(root, "group_vars", "web", ".hidden.yml"), "hidden: yes\n")
      write(File.join(root, "group_vars", "web", "g.yml~"), "backup: yes\n")
      write(File.join(root, "host_vars", "web1", "hc.yml"), "hc: 7\n")
      write(File.join(root, "host_vars", "web1", "sub", "hsub.json"), %({"hsub": 8}\n))

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))
      vars = inventory.hosts["web1"].vars

      vars["a"].as_i.must_equal(1)
      vars["b"].as_i.must_equal(2)
      vars["common"].as_s.must_equal("b") # b.yml sorts after a.yml
      vars["c"].as_i.must_equal(3)
      vars["d"].as_i.must_equal(4)
      vars["e"].as_i.must_equal(5)
      vars.has_key?("f").must_equal(false)
      vars.has_key?("hidden").must_equal(false)
      vars.has_key?("backup").must_equal(false)
      vars["hc"].as_i.must_equal(7)
      vars["hsub"].as_i.must_equal(8)
    end

    it "lets an entity vars directory shadow the same-named file" do
      write(File.join(root, "inventory.ini"), <<-INI)
        [web]
        web1
        INI
      write(File.join(root, "group_vars", "web.yml"), "where: file\n")
      write(File.join(root, "group_vars", "web", "a.yml"), "where: dir\n")

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["web1"].vars["where"].as_s.must_equal("dir")
    end

    it "loads single-file .json and extensionless group_vars/host_vars entries" do
      write(File.join(root, "inventory.ini"), <<-INI)
        [web]
        web1
        [team]
        t1
        INI
      write(File.join(root, "group_vars", "web.json"), %({"gj": "yes"}\n))
      write(File.join(root, "host_vars", "web1.json"), %({"hj": 9}\n))
      write(File.join(root, "group_vars", "team"), "extless: extensionless\n")

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["web1"].vars["gj"].as_s.must_equal("yes")
      inventory.hosts["web1"].vars["hj"].as_i.must_equal(9)
      inventory.hosts["t1"].vars["extless"].as_s.must_equal("extensionless")
    end

    it "prefers .yml over .yaml over .json for a single-file entity" do
      write(File.join(root, "inventory.ini"), <<-INI)
        [web]
        web1
        INI
      write(File.join(root, "group_vars", "web.yml"), "order: yml\n")
      write(File.join(root, "group_vars", "web.yaml"), "order: yaml\n")
      write(File.join(root, "group_vars", "web.json"), %({"order": "json"}\n))

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.ini"))

      inventory.hosts["web1"].vars["order"].as_s.must_equal("yml")
    end
  end

  # Issue #2741: ansible's reconcile_inventory() puts every host that
  # belongs to no group other than the implicit `all` into `ungrouped`.
  # `group_names` excludes `all`, so without that membership a host
  # declared under an explicit [all] read as no groups at all.
  describe "ungrouped membership" do
    it "reports ungrouped for a host declared only under an explicit [all]" do
      inventory = parse_ini(<<-INI)
        [all]
        h1
        INI

      inventory.groups_for("h1").must_equal(["ungrouped"])
      inventory.hosts_in_group("ungrouped").map(&.name).must_equal(["h1"])
    end

    it "reports ungrouped for a YAML inventory host under all" do
      write(File.join(root, "inventory.yml"), <<-YAML)
        all:
          hosts:
            y1:
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))

      inventory.groups_for("y1").must_equal(["ungrouped"])
    end

    it "keeps a child group's name instead of ungrouped" do
      inventory = parse_ini(<<-INI)
        [all:children]
        web

        [web]
        w1
        INI

      inventory.groups_for("w1").must_equal(["web"])
    end

    it "does not put a host with a named group into ungrouped" do
      inventory = parse_ini(<<-INI)
        [all]
        h1

        [web]
        h1
        INI

      inventory.groups_for("h1").must_equal(["web"])
      inventory.hosts_in_group("ungrouped").must_be_empty
    end
  end

  describe "dynamic (executable script) inventory" do
    it "is detected by the executable bit, not the filename" do
      write_script(File.join(root, "dynamic-inventory"), <<-SH)
        #!/bin/sh
        [ "$1" = "--list" ] && echo '{"web": {"hosts": ["web1"]}}'
        SH

      inventory = Krikri::InventoryParser.parse(File.join(root, "dynamic-inventory"))

      inventory.hosts.has_key?("web1").must_equal(true)
      inventory.groups["web"].hosts.has_key?("web1").must_equal(true)
    end

    it "parses the full {hosts, vars, children} group format and _meta.hostvars" do
      write_script(File.join(root, "dynamic-inventory"), <<-SH)
        #!/bin/sh
        if [ "$1" = "--list" ]; then
        cat <<'JSON'
        {
          "web": {"hosts": ["web1"], "vars": {"role": "webserver"}},
          "db": {"hosts": ["db1"]},
          "prod": {"children": ["web", "db"]},
          "_meta": {"hostvars": {"web1": {"ansible_host": "10.0.0.1"}, "db1": {}}}
        }
        JSON
        fi
        SH

      inventory = Krikri::InventoryParser.parse(File.join(root, "dynamic-inventory"))

      inventory.hosts["web1"].vars["ansible_host"].as_s.must_equal("10.0.0.1")
      inventory.hosts["web1"].vars["role"].as_s.must_equal("webserver")
      inventory.groups["prod"].children.must_equal(["web", "db"])
    end

    it "parses the shorthand bare-array group format" do
      write_script(File.join(root, "dynamic-inventory"), <<-SH)
        #!/bin/sh
        [ "$1" = "--list" ] && echo '{"web": ["web1", "web2"]}'
        SH

      inventory = Krikri::InventoryParser.parse(File.join(root, "dynamic-inventory"))

      inventory.groups["web"].hosts.keys.sort!.must_equal(["web1", "web2"])
    end

    it "falls back to --host <name> per host when _meta is absent" do
      write_script(File.join(root, "dynamic-inventory"), <<-SH)
        #!/bin/sh
        if [ "$1" = "--list" ]; then
          echo '{"web": ["web1"]}'
        elif [ "$1" = "--host" ]; then
          [ "$2" = "web1" ] && echo '{"ansible_host": "10.0.0.9"}' || echo '{}'
        fi
        SH

      inventory = Krikri::InventoryParser.parse(File.join(root, "dynamic-inventory"))

      inventory.hosts["web1"].vars["ansible_host"].as_s.must_equal("10.0.0.9")
    end

    it "ignores _meta.hostvars entries for hosts no group lists" do
      write_script(File.join(root, "dynamic-inventory"), <<-SH)
        #!/bin/sh
        [ "$1" = "--list" ] && echo '{"web": {"hosts": ["w1"]}, "_meta": {"hostvars": {"w1": {"a": 1}, "ghost": {"b": 2}}}}'
        SH

      inventory = Krikri::InventoryParser.parse(File.join(root, "dynamic-inventory"))

      inventory.hosts.keys.must_equal(["w1"])
      inventory.hosts["w1"].vars["a"].as_i.must_equal(1)
    end

    it "rejects a source whose _meta has no hostvars dict" do
      write_script(File.join(root, "dynamic-inventory"), <<-SH)
        #!/bin/sh
        [ "$1" = "--list" ] && echo '{"web": ["w1"], "_meta": {}}'
        SH

      assert_raises_message(Exception, "Value contains '_meta.hostvars' which is 'NoneType' instead of 'dict'.") do
        Krikri::InventoryParser.parse(File.join(root, "dynamic-inventory"))
      end
    end

    it "rejects a source whose _meta.hostvars is not a dict" do
      write_script(File.join(root, "dynamic-inventory"), <<-SH)
        #!/bin/sh
        [ "$1" = "--list" ] && echo '{"web": ["w1"], "_meta": {"hostvars": []}}'
        SH

      assert_raises_message(Exception, "Value contains '_meta.hostvars' which is 'list' instead of 'dict'.") do
        Krikri::InventoryParser.parse(File.join(root, "dynamic-inventory"))
      end
    end

    it "rejects a source whose _meta is not a dict" do
      write_script(File.join(root, "dynamic-inventory"), <<-SH)
        #!/bin/sh
        [ "$1" = "--list" ] && echo '{"web": ["w1"], "_meta": []}'
        SH

      assert_raises_message(Exception, "Unable to get JSON decoder for inventory script result: Value contains '_meta' which is 'list' instead of 'dict'.") do
        Krikri::InventoryParser.parse(File.join(root, "dynamic-inventory"))
      end
    end

    it "raises a clear error when the script exits non-zero" do
      write_script(File.join(root, "dynamic-inventory"), <<-SH)
        #!/bin/sh
        echo "boom" >&2
        exit 1
        SH

      assert_raises_message(Exception, /Dynamic inventory script.*failed/) do
        Krikri::InventoryParser.parse(File.join(root, "dynamic-inventory"))
      end
    end

    it "still applies group_vars/host_vars beside the script" do
      write_script(File.join(root, "dynamic-inventory"), <<-SH)
        #!/bin/sh
        [ "$1" = "--list" ] && echo '{"web": {"hosts": ["web1"]}}'
        SH
      write(File.join(root, "group_vars", "all.yml"), <<-YAML)
        datacenter: dc1
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "dynamic-inventory"))

      inventory.hosts["web1"].vars["datacenter"].as_s.must_equal("dc1")
    end
  end

  describe ".validate" do
    it "does not warn about a host with no explicit user - ansible-playbook never emits this warning" do
      # ansible-playbook emits no "no user specified" inventory warning
      # (SSH falls back to the local OS user, and localhost/local connections
      # need no user at all).
      write(File.join(root, "hosts.ini"), "node ansible_connection=local\n")
      inventory = Krikri::InventoryParser.parse(File.join(root, "hosts.ini"))

      Krikri::InventoryParser.validate(inventory).must_equal([] of String)
    end

    it "still warns when the inventory has no hosts at all" do
      write(File.join(root, "empty.ini"), "\n")
      inventory = Krikri::InventoryParser.parse(File.join(root, "empty.ini"))

      Krikri::InventoryParser.validate(inventory).must_include("provided hosts list is empty, only localhost is available. Note that the implicit localhost does not match 'all'")
    end
  end

  describe "inline group var precedence and reach" do
    it "lets a child group's inline vars beat its parent's" do
      inventory = parse_ini(<<-INI)
        [prod:children]
        web

        [web]
        w1

        [prod:vars]
        tier=prod

        [web:vars]
        tier=web
        INI
      inventory.hosts["w1"].vars["tier"].as_s.must_equal("web")
    end

    it "reaches a grandchild group's hosts with a parent group's inline vars" do
      inventory = parse_ini(<<-INI)
        [prod:children]
        web

        [web:children]
        web8

        [web8]
        w8

        [prod:vars]
        region=eu
        INI
      inventory.hosts["w8"].vars["region"].as_s.must_equal("eu")
    end

    it "applies [all:vars] below every named group" do
      inventory = parse_ini(<<-INI)
        [all:vars]
        tier=all

        [web]
        w1

        [web:vars]
        tier=web
        INI
      inventory.hosts["w1"].vars["tier"].as_s.must_equal("web")
    end
  end

  describe "YAML inventory host merging" do
    it "keeps one Host object when a host is listed in two groups" do
      write(File.join(root, "inventory.yml"), <<-YAML)
        all:
          children:
            web:
              hosts:
                w1:
                  ansible_user: deploy
            db:
              hosts:
                w1:
                  ansible_port: 2222
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))
      host = inventory.hosts["w1"]
      inventory.hosts.size.must_equal(1)
      host.user.must_equal("deploy")
      host.port.must_equal(2222)
      inventory.get_hosts("web").first.same?(host).must_equal(true)
      inventory.get_hosts("db").first.same?(host).must_equal(true)
    end

    it "coerces a string ansible_port and tolerates a non-string ansible_user" do
      write(File.join(root, "inventory.yml"), <<-YAML)
        all:
          hosts:
            w1:
              ansible_port: "2202"
              ansible_user:
            w2:
              ansible_user: 123
        YAML

      inventory = Krikri::InventoryParser.parse(File.join(root, "inventory.yml"))
      inventory.hosts["w1"].port.must_equal(2202)
      inventory.hosts["w1"].user.must_be_nil
      inventory.hosts["w2"].user.must_be_nil
    end

    it "keeps an earlier file's ansible_port when a later file's host entry has none" do
      dir = File.join(root, "inventory-dir")
      Dir.mkdir_p(dir)
      write(File.join(dir, "01.ini"), "w1 ansible_port=2202 ansible_user=u1\n")
      write(File.join(dir, "02.ini"), "w1 ansible_user=u2\n")

      inventory = Krikri::InventoryParser.parse(dir)
      inventory.hosts["w1"].port.must_equal(2202)
      inventory.hosts["w1"].user.must_equal("u2")
    end
  end

  # Repeated `-i` sources: real ansible parses every one and merges them
  # into a single inventory (live-verified against ansible-core 2.21.6).
  describe "source merging" do
    it "unions the hosts and groups of every source" do
      a = File.join(root, "a.ini")
      b = File.join(root, "b.ini")
      write(a, "[a]\na1\n")
      write(b, "[b]\nb1\n")

      inventory, failures = Krikri::InventoryParser.parse_sources([a, b])

      failures.must_be_empty
      inventory.hosts.keys.sort!.must_equal(["a1", "b1"])
      inventory.groups_for("a1").must_include("a")
      inventory.groups_for("b1").must_include("b")
    end

    it "keeps one copy of a host declared in two sources, the later source's vars winning" do
      first = File.join(root, "first.ini")
      second = File.join(root, "second.ini")
      write(first, "[one]\nh1 shared=first only1=yes\n")
      write(second, "[two]\nh1 shared=second only2=yes\n")

      inventory, _ = Krikri::InventoryParser.parse_sources([first, second])

      inventory.hosts.keys.must_equal(["h1"])
      inventory.hosts["h1"].vars["shared"].as_s.must_equal("second")
      # Both groups (and both sources' spare vars) survive the merge.
      inventory.groups_for("h1").must_equal(["one", "two"])
      inventory.hosts["h1"].vars["only1"].as_s.must_equal("yes")
      inventory.hosts["h1"].vars["only2"].as_s.must_equal("yes")
    end

    it "unions a group split across two sources and lets the later source's group var win" do
      first = File.join(root, "g1.ini")
      second = File.join(root, "g2.ini")
      write(first, "[web]\nw1\n\n[web:vars]\ngv=from_first\nfirst_only=yes\n")
      write(second, "[web]\nw2\n\n[web:vars]\ngv=from_second\nsecond_only=yes\n")

      inventory, _ = Krikri::InventoryParser.parse_sources([first, second])

      inventory.hosts.keys.sort!.must_equal(["w1", "w2"])
      {"w1", "w2"}.each do |name|
        host = inventory.hosts[name]
        host.vars["gv"].as_s.must_equal("from_second")
        host.vars["first_only"].as_s.must_equal("yes")
        host.vars["second_only"].as_s.must_equal("yes")
      end
    end

    it "merges a directory source with a file source" do
      dir = File.join(root, "dir-source")
      Dir.mkdir_p(dir)
      write(File.join(dir, "00-da.ini"), "[da]\nda1\n")
      file = File.join(root, "df.ini")
      write(file, "[df]\ndf1\n")

      inventory, _ = Krikri::InventoryParser.parse_sources([dir, file])

      inventory.hosts.keys.sort!.must_equal(["da1", "df1"])
    end

    it "merges a host-list source with a file source" do
      file = File.join(root, "hl-file.ini")
      write(file, "[b]\nb1\n")

      inventory, _ = Krikri::InventoryParser.parse_sources(["hl1,hl2,", file])

      inventory.hosts.keys.sort!.must_equal(["b1", "hl1", "hl2"])
      inventory.groups_for("hl1").must_equal(["ungrouped"])
    end

    it "reports an unreadable source instead of dropping the sources that parsed" do
      good = File.join(root, "good.ini")
      write(good, "[a]\na1\n")
      missing = File.join(root, "missing.ini")

      inventory, failures = Krikri::InventoryParser.parse_sources([good, missing])

      failures.size.must_equal(1)
      failures.first.path.must_equal(missing)
      inventory.hosts.keys.must_equal(["a1"])
    end

    it "applies a constructed source to the hosts earlier sources merged" do
      hosts = File.join(root, "hosts.ini")
      constr = File.join(root, "constr.yml")
      write(hosts, "[app]\napp1\n")
      write(constr, <<-YAML)
        plugin: constructed
        strict: false
        compose:
          tier: '"web"'
        groups:
          made: "true"
        keyed_groups:
          - key: tier
            prefix: tier
            separator: '_'
        YAML

      inventory, failures = Krikri::InventoryParser.parse_sources([hosts, constr])

      failures.must_be_empty
      inventory.hosts_in_group("made").map(&.name).must_equal(["app1"])
      inventory.hosts_in_group("tier_web").map(&.name).must_equal(["app1"])
      inventory.hosts["app1"].vars["tier"].as_s.must_equal("web")
    end

    it "leaves a constructed source before the hosts source with nothing to transform" do
      hosts = File.join(root, "hosts.ini")
      constr = File.join(root, "constr.yml")
      write(hosts, "[app]\napp1\n")
      write(constr, "plugin: constructed\nstrict: false\ngroups:\n  made: \"true\"\n")

      inventory, _ = Krikri::InventoryParser.parse_sources([constr, hosts])

      inventory.groups.keys.wont_include("made")
      inventory.hosts.keys.must_equal(["app1"])
    end

    it "applies repeated constructed sources in source order" do
      hosts = File.join(root, "hosts.ini")
      composer = File.join(root, "compose.yml")
      grouper = File.join(root, "groups.yml")
      write(hosts, "[app]\napp1\n")
      write(composer, "plugin: constructed\nstrict: false\ncompose:\n  tier: '\"web\"'\n")
      write(grouper, "plugin: constructed\nstrict: false\ngroups:\n  second: \"tier == 'web'\"\n")

      inventory, _ = Krikri::InventoryParser.parse_sources([hosts, composer, grouper])

      inventory.hosts_in_group("second").map(&.name).must_equal(["app1"])
    end

    it "lets a constructed source read an earlier source's inline group vars" do
      hosts = File.join(root, "hosts.ini")
      constr = File.join(root, "constr.yml")
      write(hosts, "[app]\napp1\n\n[app:vars]\nmyvar=fromgroup\n")
      write(constr, "plugin: constructed\nstrict: false\ngroups:\n  hasvar: myvar == 'fromgroup'\n")

      inventory, _ = Krikri::InventoryParser.parse_sources([hosts, constr])

      inventory.hosts_in_group("hasvar").map(&.name).must_equal(["app1"])
    end
  end

  # `plugin: constructed` evaluates its compose/groups expressions against
  # the vars real's Constructable sees at that point: the host's own inline
  # vars plus the inline vars of the groups host.get_groups() names, never
  # the implicit `all` unless an earlier source declared the host under it.
  # `use_vars_plugins: true` additionally re-runs host_group_vars over the
  # sources processed so far (live-verified against ansible-core 2.21.6,
  # issue #2811).
  describe "constructed expression vars" do
    it "sees inline host and direct group vars, but not group_vars files by default" do
      dir = File.join(root, "constructed-default")
      write(File.join(dir, "00-hosts.ini"), <<-INI)
        [app]
        app1 inline_h=inline
        [all:vars]
        all_inline=from-all
        INI
      write(File.join(dir, "group_vars", "app.yml"), "file_var: from-file\n")
      write(File.join(dir, "01-constructed.yml"), <<-YAML)
        plugin: constructed
        strict: false
        compose:
          made_inline: inline_h | default("MISSING")
          made_file: file_var | default("MISSING")
          made_all: all_inline | default("MISSING")
        YAML

      host = Krikri::InventoryParser.parse(dir).hosts["app1"]
      host.vars["made_inline"].as_s.must_equal("inline")
      host.vars["made_file"].as_s.must_equal("MISSING")
      # The implicit all group is not in host.get_groups() mid-parse, so its
      # inline vars are not part of the expression view.
      host.vars["made_all"].as_s.must_equal("MISSING")
    end

    it "layers group_vars and host_vars files from the sources processed so far when use_vars_plugins is true" do
      dir = File.join(root, "constructed-vars-plugins")
      write(File.join(dir, "00-hosts.ini"), <<-INI)
        [app]
        app1 conflict=inline-host inline_h=inline
        [all:vars]
        all_inline=from-all
        INI
      write(File.join(dir, "group_vars", "app.yml"), "file_var: from-file\nconflict: group-file\n")
      write(File.join(dir, "group_vars", "other.yml"), "other_var: from-other\n")
      write(File.join(dir, "host_vars", "app1.yml"), "host_file_var: from-host-file\nconflict: host-file\n")
      write(File.join(dir, "01-constructed.yml"), <<-YAML)
        plugin: constructed
        strict: false
        use_vars_plugins: true
        compose:
          made_file: file_var | default("MISSING")
          made_host_file: host_file_var | default("MISSING")
          made_conflict: conflict | default("MISSING")
          made_other: other_var | default("MISSING")
          made_all: all_inline | default("MISSING")
        YAML

      host = Krikri::InventoryParser.parse(dir).hosts["app1"]
      host.vars["made_file"].as_s.must_equal("from-file")
      host.vars["made_host_file"].as_s.must_equal("from-host-file")
      # real's order: group layers, then the host's own inline vars, then
      # host_vars files.
      host.vars["made_conflict"].as_s.must_equal("host-file")
      # A group the host is not in, and the implicit all, stay invisible.
      host.vars["made_other"].as_s.must_equal("MISSING")
      host.vars["made_all"].as_s.must_equal("MISSING")
    end

    it "applies group_vars for an explicit parent group" do
      dir = File.join(root, "constructed-parent")
      write(File.join(dir, "00-hosts.ini"), <<-INI)
        [web]
        w1
        [prod:children]
        web
        INI
      write(File.join(dir, "group_vars", "prod.yml"), "parent_var: from-parent\n")
      write(File.join(dir, "01-constructed.yml"), <<-YAML)
        plugin: constructed
        strict: false
        use_vars_plugins: true
        compose:
          made_parent: parent_var | default("MISSING")
        YAML

      Krikri::InventoryParser.parse(dir).hosts["w1"].vars["made_parent"].as_s.must_equal("from-parent")
    end

    it "reports an invalid group_vars file as an inventory failure, not a crash (issue #3442)" do
      dir = File.join(root, "bad-group-vars")
      write(File.join(dir, "inventory.ini"), "[web]\nh1\n")
      write(File.join(dir, "group_vars", "web.yml"), "broken: [unclosed\n")
      # apply_inventory_vars runs after the per-source rescue in
      # parse_sources, so a bad vars file surfaces as its own error
      # naming the file rather than an empty failed source.
      assert_raises_message(Exception, /Invalid YAML in .*group_vars.*web\.yml/) do
        Krikri::InventoryParser.parse_sources([File.join(dir, "inventory.ini")])
      end
    end

    it "applies group_vars/all only when a source declares the host under all" do
      dir = File.join(root, "constructed-explicit-all")
      write(File.join(dir, "00-hosts.ini"), "[all]\napp1\n")
      write(File.join(dir, "group_vars", "all.yml"), "all_file_var: from-file-all\n")
      write(File.join(dir, "01-constructed.yml"), <<-YAML)
        plugin: constructed
        strict: false
        use_vars_plugins: true
        compose:
          made_all: all_file_var | default("MISSING")
        YAML

      Krikri::InventoryParser.parse(dir).hosts["app1"].vars["made_all"].as_s.must_equal("from-file-all")
    end
  end
end
