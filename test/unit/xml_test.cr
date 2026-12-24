require "../minitest_helper"
require "json"
require "file_utils"
require "../../src/krikri/param_sentinels"

# Unit-tests the community.general.xml plugin through its real binary
# entrypoint (the same way PluginManager invokes it). The module's core
# value is the lxml/libxml2 semantics - xpath mutation, auto-creation of
# missing parent elements, idempotency, namespace handling - so the spec
# drives real files on disk, mirroring the corpus roles' own usage
# (alvistack/buluma Atlassian web.xml patching, Saltbox config.xml
# editing, and the upstream module's own documented examples).
def run_xml(params : JSON::Any, vars : Hash(String, String) = {} of String => String,
            env : Hash(String, String)? = nil) : JSON::Any
  binary = File.join(PluginSpecHelper::PLUGINS_DIR, "xml")
  raise "Plugin binary not found: #{binary} (run ./build.sh first)" unless File.exists?(binary)

  config = {
    "host"   => {"name" => "localhost", "user" => ENV["USER"]? || "root", "port" => 22},
    "params" => params,
    "vars"   => vars,
  }

  output = IO::Memory.new
  Process.run(binary, env: env, input: Process::Redirect::Pipe, output: output, error: Process::Redirect::Inherit) do |process|
    process.input.print(config.to_json)
    process.input.close
  end

  JSON.parse(output.to_s)
end

def xml_params(hash : Hash(String, String)) : JSON::Any
  JSON.parse(hash.to_json)
end

describe "community.general.xml plugin" do
  describe "value set (state: present)" do
    it "sets element text and reports changed" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<?xml version="1.0" encoding="UTF-8"?>\n<business><rating>10</rating></business>\n))
      result = run_xml(xml_params({"path" => path, "xpath" => "/business/rating", "value" => "11"}))
      result["changed"].must_equal(true)
      File.read(path).must_include("<rating>11</rating>")
      File.delete(path)
    end

    it "is idempotent on rerun" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<?xml version="1.0" encoding="UTF-8"?>\n<business><rating>11</rating></business>\n))
      result = run_xml(xml_params({"path" => path, "xpath" => "/business/rating", "value" => "11"}))
      result["changed"].must_equal(false)
      File.delete(path)
    end

    it "auto-creates missing elements with parent chain" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<business><name>co</name></business>))
      result = run_xml(xml_params({"path" => path, "xpath" => "/business/website/validxhtml"}))
      result["changed"].must_equal(true)
      content = File.read(path)
      content.must_include("<website>")
      content.must_include("<validxhtml/>")
      File.delete(path)
    end

    # community.general 13.0.0 added create_if_missing; 13.4.0 (the
    # podman-diff pin) accepts it and treats false + nonmatching xpath as
    # a silent no-op success (observed live: failed=False changed=False).
    it "treats create_if_missing=false with a nonmatching xpath as a silent no-op success" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<business><name>co</name></business>))
      result = run_xml(xml_params({"path" => path, "xpath" => "/business/missing", "value" => "x", "create_if_missing" => "false"}))
      expect(falsey?(result["failed"]?)).must_equal(true)
      result["changed"].must_equal(false)
      File.read(path).wont_include("missing")
      File.delete(path)
    end

    it "still creates the missing target when create_if_missing is explicitly true" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<business><name>co</name></business>))
      result = run_xml(xml_params({"path" => path, "xpath" => "/business/missing", "value" => "x", "create_if_missing" => "true"}))
      expect(falsey?(result["failed"]?)).must_equal(true)
      result["changed"].must_equal(true)
      File.read(path).must_include("<missing>x</missing>")
      File.delete(path)
    end

    it "auto-creates a missing xpath target for a value set like real set_target_inner" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<business><name>co</name></business>))
      result = run_xml(xml_params({"path" => path, "xpath" => "/business/missing", "value" => "x"}))
      expect(falsey?(result["failed"]?)).must_equal(true)
      result["changed"].must_equal(true)
      File.read(path).must_include("<missing>x</missing>")
      File.delete(path)
    end
  end

  describe "namespaced xpath (alvistack/buluma web.xml shape)" do
    it "auto-creates missing namespaced elements unprefixed under a default namespace" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<?xml version="1.0" encoding="UTF-8"?>\n<web-app xmlns="http://java.sun.com/xml/ns/javaee" version="3.1">\n  <display-name>Jira</display-name>\n</web-app>\n))
      params = JSON.parse(%({
        "path": "#{path}",
        "xpath": "/ns:web-app/ns:session-config/ns:session-timeout",
        "namespaces": {"ns": "http://java.sun.com/xml/ns/javaee"},
        "value": "30",
        "state": "present"
      }))
      result = run_xml(params)
      result["changed"].must_equal(true)
      expect(falsey?(result["failed"]?)).must_equal(true)
      content = File.read(path)
      content.must_include("<session-config><session-timeout>30</session-timeout></session-config>")
      content.wont_include("<:")
      rerun = run_xml(params)
      rerun["changed"].must_equal(false)
      expect(falsey?(rerun["failed"]?)).must_equal(true)
      File.read(path).must_equal(content)
      File.delete(path)
    end

    it "sets a namespaced element's text with pretty_print" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<?xml version="1.0" encoding="UTF-8"?>\n<web-app xmlns="http://java.sun.com/xml/ns/javaee">\n  <session-config>\n    <session-timeout>60</session-timeout>\n  </session-config>\n</web-app>\n))
      result = run_xml(JSON.parse(%({
        "path": "#{path}",
        "xpath": "/ns:web-app/ns:session-config/ns:session-timeout",
        "namespaces": {"ns": "http://java.sun.com/xml/ns/javaee"},
        "value": "30",
        "pretty_print": "true",
        "state": "present"
      })))
      result["changed"].must_equal(true)
      content = File.read(path)
      content.must_include("<session-timeout>30</session-timeout>")
      content.must_include("encoding='UTF-8'")
      # pretty_print: the output stays multi-line indented
      content.must_include("\n  <session-config>")
      File.delete(path)
    end

    it "honors a parser-marked literal namespaces mapping" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<?xml version="1.0" encoding="UTF-8"?>\n<web-app xmlns="http://java.sun.com/xml/ns/javaee">\n  <display-name>Jira</display-name>\n</web-app>\n))
      result = run_xml(xml_params({
        "path"       => path,
        "xpath"      => "/ns:web-app/ns:session-config/ns:session-timeout",
        "namespaces" => Krikri::NON_STRING_PARAM_PREFIX + %({"ns": "http://java.sun.com/xml/ns/javaee"}),
        "value"      => "30",
        "state"      => "present",
      }))
      result["changed"].must_equal(true)
      result["actions"]["namespaces"]["ns"].as_s.must_equal("http://java.sun.com/xml/ns/javaee")
      File.read(path).must_include("<session-timeout>30</session-timeout>")
      File.delete(path)
    end

    it "honors a double-encoded namespaces mapping from a templated dict" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<?xml version="1.0" encoding="UTF-8"?>\n<web-app xmlns="http://java.sun.com/xml/ns/javaee">\n  <display-name>Jira</display-name>\n</web-app>\n))
      result = run_xml(xml_params({
        "path"       => path,
        "xpath"      => "/ns:web-app/ns:session-config/ns:session-timeout",
        "namespaces" => %({"ns": "http://java.sun.com/xml/ns/javaee"}).to_json,
        "value"      => "30",
        "state"      => "present",
      }))
      result["changed"].must_equal(true)
      result["actions"]["namespaces"]["ns"].as_s.must_equal("http://java.sun.com/xml/ns/javaee")
      File.read(path).must_include("<session-timeout>30</session-timeout>")
      File.delete(path)
    end
  end

  describe "predicate xpath (seraph-config.xml shape)" do
    it "sets text via a [text()='...'] predicate match" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<security-config><parameters><init-param><param-name>autologin.cookie.age</param-name><param-value>1209600</param-value></init-param></parameters></security-config>))
      result = run_xml(xml_params({
        "path"         => path,
        "xpath"        => "/security-config/parameters/init-param[param-name[text()='autologin.cookie.age']]/param-value",
        "value"        => "3600",
        "pretty_print" => "true",
        "state"        => "present",
      }))
      result["changed"].must_equal(true)
      File.read(path).must_include("<param-value>3600</param-value>")
      File.delete(path)
    end
  end

  describe "attributes" do
    it "sets an attribute via the attribute param" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<business><website><validxhtml/></website></business>))
      result = run_xml(xml_params({
        "path"      => path,
        "xpath"     => "/business/website/validxhtml",
        "attribute" => "validatedon",
        "value"     => "1976-08-05",
      }))
      result["changed"].must_equal(true)
      File.read(path).must_include("validatedon=\"1976-08-05\"")
      File.delete(path)
    end

    it "deletes an attribute via @attr xpath + state absent" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<business><rating subjective="true">10</rating></business>))
      result = run_xml(xml_params({"path" => path, "xpath" => "/business/rating/@subjective", "state" => "absent"}))
      result["changed"].must_equal(true)
      File.read(path).must_include("</rating>")
      File.read(path).wont_include("subjective")
      File.delete(path)
    end

    it "creates an empty attribute when only @attr is given" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<business><website><validxhtml/></website></business>))
      result = run_xml(xml_params({"path" => path, "xpath" => "/business/website/validxhtml/@validatedon"}))
      result["changed"].must_equal(true)
      File.read(path).must_include("validatedon=\"\"")
      File.delete(path)
    end
  end

  describe "state: absent element deletion" do
    it "deletes matched elements" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<config><element name="test1"><text>remove</text></element><element name="test2"><text>keep</text></element></config>))
      result = run_xml(xml_params({"path" => path, "xpath" => "/config/element[@name='test1']", "state" => "absent"}))
      result["changed"].must_equal(true)
      content = File.read(path)
      content.wont_include("test1")
      content.must_include("test2")
      File.delete(path)
    end
  end

  describe "children" do
    it "add_children appends hash and string children" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<business><beers><beer>Rochefort 10</beer></beers></business>))
      result = run_xml(JSON.parse(%({
        "path": "#{path}",
        "xpath": "/business/beers",
        "add_children": [{"beer": "Old Rasputin"}, "empty_one"],
        "state": "present"
      })))
      result["changed"].must_equal(true)
      content = File.read(path)
      content.must_include("<beer>Old Rasputin</beer>")
      content.must_include("<empty_one/>")
      File.delete(path)
    end

    it "set_children replaces existing children idempotently" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<config><element><text>old</text><text>old2</text></element></config>))
      params = JSON.parse(%({
        "path": "#{path}",
        "xpath": "/config/element",
        "set_children": [{"text": "new"}],
        "state": "present"
      }))
      first = run_xml(params)
      first["changed"].must_equal(true)
      File.read(path).must_include("<text>new</text>")
      second = run_xml(params)
      second["changed"].must_equal(false)
      File.delete(path)
    end
  end

  # Issue #3522: real insert_target_children reads getparent() of the loc
  # match (insertafter: last, insertbefore: first) and of the first match,
  # and getparent() is None for the document root, so those lookups raise
  # and the task fails before any write.
  describe "insertafter/insertbefore on a match without a parent element" do
    it "fails insertafter when the xpath matches only the root element" do
      result = run_xml(JSON.parse(%({"xmlstring": "<root><a/></root>", "xpath": "/root", "add_children": ["new"], "insertafter": true})))
      result["failed"].must_equal(true)
      result["changed"].must_equal(false)
      result["msg"].as_s.must_equal("Task failed: Module failed: 'NoneType' object has no attribute 'index'")
    end

    it "fails insertbefore when the xpath matches only the root element" do
      result = run_xml(JSON.parse(%({"xmlstring": "<root><a/></root>", "xpath": "/root", "add_children": ["new"], "insertbefore": true})))
      result["failed"].must_equal(true)
      result["changed"].must_equal(false)
      result["msg"].as_s.must_equal("Task failed: Module failed: 'NoneType' object has no attribute 'index'")
    end

    it "fails insertafter when the last match is nested and the root is also a match" do
      result = run_xml(JSON.parse(%({"xmlstring": "<a><b/><a/></a>", "xpath": "//a", "add_children": ["new"], "insertafter": true})))
      result["failed"].must_equal(true)
      result["changed"].must_equal(false)
      result["msg"].as_s.must_equal("Task failed: Module failed: 'NoneType' object has no attribute 'insert'")
    end

    it "fails insertbefore when the first match is the root and the xpath also matches a nested element" do
      result = run_xml(JSON.parse(%({"xmlstring": "<a><b/><a/></a>", "xpath": "//a", "add_children": ["new"], "insertbefore": true})))
      result["failed"].must_equal(true)
      result["changed"].must_equal(false)
      result["msg"].as_s.must_equal("Task failed: Module failed: 'NoneType' object has no attribute 'index'")
    end

    it "fails in check mode too, since real runs the insert on the in-memory tree" do
      result = run_xml(JSON.parse(%({"xmlstring": "<root><a/></root>", "xpath": "/root", "add_children": ["new"], "insertafter": true, "_ansible_check_mode": true})))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_equal("Task failed: Module failed: 'NoneType' object has no attribute 'index'")
    end

    it "leaves the file and its backup untouched when the root insert fails" do
      path = File.tempname("xmlspec", ".xml")
      original = %(<root><a/></root>\n)
      File.write(path, original)
      result = run_xml(JSON.parse(%({"path": "#{path}", "xpath": "/root", "add_children": ["new"], "insertafter": true, "backup": true})))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_equal("Task failed: Module failed: 'NoneType' object has no attribute 'index'")
      File.read(path).must_equal(original)
      Dir.glob("#{path}*").must_equal([path])
      File.delete(path)
    end

    it "still inserts after the last match when both matches sit under parents" do
      result = run_xml(JSON.parse(%({"xmlstring": "<root><p><b/></p><p><b/></p></root>", "xpath": "//b", "add_children": ["new"], "insertafter": true})))
      result["changed"].must_equal(true)
      result["xmlstring"].as_s.must_include("<p><b/><new/></p><p><b/></p>")
    end

    it "does nothing for an empty add_children list on the root match" do
      result = run_xml(JSON.parse(%({"xmlstring": "<root><a/></root>", "xpath": "/root", "add_children": [], "insertafter": true})))
      result["changed"].must_equal(false)
    end
  end

  describe "read-only operations" do
    it "count returns matches without changed" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<business><beers><beer>a</beer><beer>b</beer></beers></business>))
      result = run_xml(xml_params({"path" => path, "xpath" => "/business/beers/beer", "count" => "true"}))
      result["changed"].must_equal(false)
      result["count"].must_equal(2)
      File.delete(path)
    end

    it "content: text returns matches as {tag: text}" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<config><element>replaced</element></config>))
      result = run_xml(xml_params({"path" => path, "xpath" => "/config/element", "content" => "text"}))
      result["changed"].must_equal(false)
      result["matches"][0]["element"].must_equal("replaced")
      File.delete(path)
    end

    it "content: attribute returns matches as {tag: {attr: val}}" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<business><rating subjective="true">10</rating></business>))
      result = run_xml(xml_params({"path" => path, "xpath" => "/business/rating", "content" => "attribute"}))
      result["changed"].must_equal(false)
      result["matches"][0]["rating"]["subjective"].must_equal("true")
      File.delete(path)
    end
  end

  describe "pretty_print only (no xpath)" do
    it "reformats a file and is idempotent" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<business><name>co</name></business>))
      first = run_xml(xml_params({"path" => path, "pretty_print" => "true"}))
      first["changed"].must_equal(true)
      pretty = File.read(path)
      pretty.must_include("\n  <name>")
      second = run_xml(xml_params({"path" => path, "pretty_print" => "true"}))
      second["changed"].must_equal(false)
      File.delete(path)
    end
  end

  describe "check_mode" do
    it "reports changed without writing" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<business><rating>10</rating></business>))
      result = run_xml(xml_params({"path" => path, "xpath" => "/business/rating", "value" => "11", "_ansible_check_mode" => "true"}))
      result["changed"].must_equal(true)
      File.read(path).must_include("<rating>10</rating>")
      File.delete(path)
    end
  end

  describe "xmlstring mode" do
    it "returns the transformed string instead of writing a file" do
      result = run_xml(xml_params({"xmlstring" => "<a><b>1</b></a>", "xpath" => "/a/b", "value" => "2"}))
      result["changed"].must_equal(true)
      result["xmlstring"].as_s.must_include("<b>2</b>")
    end
  end

  describe "argument validation (AnsibleModule init order, before any parsing)" do
    it "rejects mutually exclusive action params" do
      result = run_xml(xml_params({"xmlstring" => "<a/>", "xpath" => "/a", "value" => "1", "count" => "true"}))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_include("parameters are mutually exclusive")
    end

    it "rejects an invalid content choice" do
      result = run_xml(xml_params({"xmlstring" => "<a/>", "xpath" => "/a", "content" => "bogus"}))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_include("value of content must be one of: attribute, text")
    end

    it "rejects an invalid state choice" do
      result = run_xml(xml_params({"xmlstring" => "<a/>", "xpath" => "/a", "state" => "bogus"}))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_include("value of state must be one of: absent, present")
    end

    it "rejects a non-boolean value for a bool-typed param" do
      result = run_xml(xml_params({"xmlstring" => "<a><b/></a>", "xpath" => "/a/b", "count" => "krikri_bool"}))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_include("is not a valid boolean")
    end

    # Not coerced to false: the invalid string fails the bool gate before a
    # nonmatching xpath can take the create_if_missing=false no-op path.
    it "rejects a non-boolean create_if_missing instead of coercing it to false" do
      result = run_xml(xml_params({"xmlstring" => "<a><b/></a>", "xpath" => "/a/missing", "value" => "x", "create_if_missing" => "krikri_bool"}))
      result["failed"].must_equal(true)
      result["changed"].must_equal(false)
      result["msg"].as_s.must_include("argument 'create_if_missing' is of type str and we were unable to convert to bool: The value 'krikri_bool' is not a valid boolean.")
    end

    it "fails when attribute is given without value (required_by)" do
      result = run_xml(xml_params({"xmlstring" => "<a><b/></a>", "xpath" => "/a/b", "attribute" => "x"}))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_include("missing parameter(s) required by 'attribute': value")
    end

    it "accepts an empty-string value with attribute (sets the attribute empty)" do
      # buluma.bamboo passes `value: "{{ bamboo_master_fqdn }}"` where the
      # default is "" (round 5460345); real ansible-core 2.19.11 + community
      # general 12.5.0 treats that as a provided empty-string value.
      result = run_xml(xml_params({"xmlstring" => "<a><b/></a>", "xpath" => "/a/b", "attribute" => "x", "value" => ""}))
      expect(falsey?(result["failed"]?)).must_equal(true)
      result["changed"].must_equal(true)
      result["xmlstring"].as_s.must_include(%(<b x=""/>))
    end

    it "still fails when value is an explicit null with attribute (required_by)" do
      # The wire carries an explicit null as JSON null or NONE_SENTINEL -
      # both mean Python None, which required_by rejects.
      raw_values = [JSON::Any.new(nil), JSON::Any.new("__crystal_ansible_none__")]
      raw_values.each do |raw_value|
        params = JSON.parse(%({"xmlstring": "<a><b/></a>", "xpath": "/a/b", "attribute": "x", "value": #{raw_value.to_json}}))
        result = run_xml(params)
        result["failed"].must_equal(true)
        result["msg"].as_s.must_include("missing parameter(s) required by 'attribute': value")
      end
    end

    it "skips required_by when the TRIGGER is an explicit null, like ansible's None" do
      # check_required_by ignores a None trigger (`parameters[key] is
      # None`), so a null `attribute:` demands no value: - only a given
      # one does, and the task goes on to run the action.
      raw_values = [JSON::Any.new(nil), JSON::Any.new("__crystal_ansible_none__")]
      raw_values.each do |raw_value|
        params = JSON.parse(%({"xmlstring": "<a><b/></a>", "xpath": "/a/b", "attribute": #{raw_value.to_json}}))
        result = run_xml(params)
        falsey?(result["failed"]?).must_equal(true)
        (result["msg"]?.try(&.as_s?) || "").includes?("required by 'attribute'").must_equal(false)
      end
    end

    it "fails when value is given without xpath (required_by)" do
      result = run_xml(xml_params({"xmlstring" => "<a/>", "value" => "1"}))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_include("missing parameter(s) required by 'value': xpath")
    end

    it "fails on unclosed elements (strict parse, no RECOVER)" do
      result = run_xml(xml_params({"xmlstring" => "<root><a>1</root>", "xpath" => "/root/a", "count" => "true"}))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_include("Error while parsing document")
    end
  end

  describe "xpath semantics (matching Ansible module)" do
    it "treats add_children on a nonmatching xpath as a silent no-op" do
      result = run_xml(JSON.parse(%({"xmlstring": "<a><b/></a>", "xpath": "/a/nope", "add_children": [{"c": "1"}]})))
      expect(falsey?(result["failed"]?)).must_equal(true)
      result["changed"].must_equal(false)
    end

    it "creates a missing bare-xpath target (no create_if_missing involved)" do
      result = run_xml(xml_params({"xmlstring" => "<a/>", "xpath" => "/a/b"}))
      expect(falsey?(result["failed"]?)).must_equal(true)
      result["changed"].must_equal(true)
      result["xmlstring"].as_s.must_include("<b/>")
    end

    it "reports changed=false for idempotent xmlstring ops (no byte-diff false positive)" do
      result = run_xml(xml_params({"xmlstring" => "<a><b>1</b></a>", "xpath" => "/a/b", "value" => "1"}))
      expect(falsey?(result["failed"]?)).must_equal(true)
      result["changed"].must_equal(false)
    end

    it "print_match is read-only: changed stays false" do
      result = run_xml(xml_params({"xmlstring" => "<a><b>1</b></a>", "xpath" => "/a/b", "print_match" => "true"}))
      expect(falsey?(result["failed"]?)).must_equal(true)
      result["changed"].must_equal(false)
    end

    it "coerces a string set_children to a one-element list like check_type_list" do
      # AnsibleModule's check_type_list comma-splits a string arg into the
      # children list (live-verified vs 2.21.6: `set_children: "strchild"`
      # replaces the match's children with one <strchild/> - case
      # 3109-xml-children-shapes), so a plain string names ONE child; it is
      # not a type error.
      result = run_xml(xml_params({"xmlstring" => "<a><b/></a>", "xpath" => "/a/b", "set_children" => "notalist"}))
      expect(falsey?(result["failed"]?)).must_equal(true)
      result["changed"].must_equal(true)
      result["xmlstring"].as_s.must_include("<notalist/>")
    end
  end

  describe "failure modes" do
    it "rejects an invalid xpath expression at compile time like lxml" do
      result = run_xml(xml_params({"xmlstring" => "<a/>", "xpath" => "/web-app/[", "value" => "30"}))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_equal("Syntax error in xpath expression: /web-app/[ (Invalid expression)")
    end

    it "reports an undefined namespace prefix with the tree context in set_target" do
      ns_xml = %(<web-app xmlns="http://java.sun.com/xml/ns/javaee" version="3.1">\n  <display-name>Jira</display-name>\n</web-app>\n)
      result = run_xml(xml_params({"xmlstring" => ns_xml, "xpath" => "/ns:web-app/ns:session-config/ns:session-timeout", "value" => "30"}))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_equal(
        "Xpath /ns:web-app/ns:session-config/ns:session-timeout causes a failure: Undefined namespace prefix\n" \
        "  -- tree is b'<web-app xmlns=\"http://java.sun.com/xml/ns/javaee\" version=\"3.1\">\\n" \
        "  <display-name>Jira</display-name>\\n</web-app>\\n'"
      )
    end

    it "includes the tree context when spawn nodes cannot be processed" do
      result = run_xml(xml_params({"xmlstring" => "<web-app><display-name>J</display-name></web-app>", "xpath" => "//zzz", "value" => "30"}))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_equal(
        "Can't process Xpath / in order to spawn nodes! tree is b'<web-app>\\n" \
        "  <display-name>J</display-name>\\n</web-app>\\n'"
      )
    end

    it "fails on a missing path" do
      result = run_xml(xml_params({"path" => "/nonexistent/xmlspec_missing.xml", "xpath" => "/a", "value" => "b"}))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_include("does not exist")
    end

    it "fails on malformed XML" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(not < xml))
      result = run_xml(xml_params({"path" => path, "xpath" => "/a", "value" => "b"}))
      result["failed"].must_equal(true)
      result["msg"].as_s.must_include("Error while parsing document")
      File.delete(path)
    end

    it "fails when no action parameter is given" do
      path = File.tempname("xmlspec", ".xml")
      File.write(path, %(<a/>))
      result = run_xml(xml_params({"path" => path}))
      result["failed"].must_equal(true)
      File.delete(path)
    end
  end

  # The lxml gate must probe the interpreter the task pins, the way real
  # ansible runs the module under ansible_python_interpreter. A fake
  # discovered python3.13 (first in INTERPRETER_FALLBACK, put first on PATH)
  # lacks lxml; the pinned fake interpreter has it.
  describe "lxml interpreter gate" do
    it "passes the gate under the task's pinned ansible_python_interpreter where discovery would fail" do
      dir = PluginSpecHelper.tmp_path("xml-lxml-gate")
      FileUtils.rm_rf(dir)
      FileUtils.mkdir_p(File.join(dir, "discovered"))
      FileUtils.mkdir_p(File.join(dir, "pinned"))

      discovered = File.join(dir, "discovered", "python3.13")
      File.write(discovered, <<-SHIM)
        #!/bin/sh
        case "$*" in
          *"import lxml.etree"*)
            echo "ModuleNotFoundError: No module named 'lxml'" >&2
            exit 1 ;;
          *) exit 0 ;;
        esac
        SHIM
      File.chmod(discovered, 0o755)

      pinned = File.join(dir, "pinned", "python3")
      File.write(pinned, "#!/bin/sh\nexit 0\n")
      File.chmod(pinned, 0o755)

      path_env = {"PATH" => "#{File.join(dir, "discovered")}:#{ENV["PATH"]? || "/usr/bin:/bin"}"}
      xml_file = File.join(dir, "config.xml")
      File.write(xml_file, %(<business><rating>10</rating></business>\n))
      params = xml_params({"path" => xml_file, "xpath" => "/business/rating", "value" => "11"})

      begin
        # Discovery alone: the gate probes the fake python3.13 and fails.
        discovered_result = run_xml(params, env: path_env)
        discovered_result["failed"]?.try(&.as_bool?).must_equal(true)
        discovered_result["msg"].as_s.must_include("Failed to import the required Python library (lxml)")
        File.read(xml_file).must_include("<rating>10</rating>")

        # Pinned task interpreter with lxml: the gate passes and the task runs.
        pinned_result = run_xml(params, {"ansible_python_interpreter" => pinned}, path_env)
        (pinned_result["msg"]?.try(&.as_s?) || "").wont_include("Failed to import the required Python library")
        pinned_result["changed"].must_equal(true)
        File.read(xml_file).must_include("<rating>11</rating>")
      ensure
        FileUtils.rm_rf(dir)
      end
    end
  end
end
