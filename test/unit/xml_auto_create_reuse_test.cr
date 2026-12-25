require "../minitest_helper"
require "json"
require "file_utils"
require "../../src/krikri/param_sentinels"

# Auto-creation of missing xpath targets (community.general.xml's
# check_or_make_target / set_target_inner). The plugin evaluates the inner
# xpath once per recursion level and reuses that node-set while the tree is
# unchanged; these cases pin the document and result the unchanged plugin
# produces for the shapes that reuse touches: missing and nested paths,
# predicates (with and without a value), several matching parents, namespaces,
# text() and equality forms, scalar and invalid xpaths, and check mode.

# The fixture documents, by name.
def auto_create_fixture(kind : String) : String
  case kind
  when "simple"
    %(<?xml version="1.0"?>\n<root><a><b>1</b></a></root>\n)
  when "multi"
    %(<?xml version="1.0"?>\n<root><p><c/></p><p><c/></p></root>\n)
  when "items"
    %(<?xml version="1.0"?>\n<root><item id="1"/><item id="2"/></root>\n)
  when "ns"
    %(<?xml version="1.0"?>\n<root xmlns:x="urn:x"><x:a><x:b/></x:a></root>\n)
  when "mixed"
    %(<?xml version="1.0"?>\n<root><p a="1"><c d="x"/></p><p a="2"/><q><p a="3"><c/></p></q></root>\n)
  else
    raise "unknown auto-create fixture: #{kind}"
  end
end

# Runs the xml plugin binary on a file at `path`, with the given params JSON
# object merged over the path, and returns the plugin's result.
def auto_create_run(path : String, params_json : String) : JSON::Any
  binary = File.join(PluginSpecHelper::PLUGINS_DIR, "xml")
  raise "Plugin binary not found: #{binary} (run ./build.sh first)" unless File.exists?(binary)

  params = JSON.parse(params_json).as_h
  params["path"] = JSON::Any.new(path)
  config = {
    "host"   => {"name" => "localhost", "user" => ENV["USER"]? || "root", "port" => 22},
    "params" => params,
    "vars"   => {} of String => String,
  }

  output = IO::Memory.new
  Process.run(binary, input: Process::Redirect::Pipe, output: output, error: Process::Redirect::Inherit) do |process|
    process.input.print(config.to_json)
    process.input.close
  end

  JSON.parse(output.to_s)
end

describe "community.general.xml auto-creation evaluates each xpath once" do
  it "creates a missing three-level chain under an existing parent" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("simple"))
    result = auto_create_run(path, %({"xpath": "/root/x/y/z", "value": "v"}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root><a><b>1</b></a><x><y><z>v</z></y></x></root>))
    File.delete(path)
  end

  it "creates a missing four-level bare path without a value" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("simple"))
    result = auto_create_run(path, %({"xpath": "/root/x/y/z/w"}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root><a><b>1</b></a><x><y><z><w/></z></y></x></root>))
    File.delete(path)
  end

  it "creates a missing chain below an existing element and sets the leaf" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("simple"))
    result = auto_create_run(path, %({"xpath": "/root/a/x/y", "value": "v"}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root><a><b>1</b><x><y>v</y></x></a></root>))
    File.delete(path)
  end

  it "adds a predicate element that carries the predicate attribute" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("items"))
    result = auto_create_run(path, %({"xpath": "/root/item[@id='3']", "value": "v"}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root><item id="1"/><item id="2"/><item id="3">v</item></root>))
    File.delete(path)
  end

  it "creates a predicate element under a missing parent path" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("items"))
    result = auto_create_run(path, %({"xpath": "/root/nope/item[@id='3']", "value": "v"}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root><item id="1"/><item id="2"/><nope><item id="3">v</item></nope></root>))
    File.delete(path)
  end

  it "spawns a predicate child with an and-clause under the last of two parents" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("multi"))
    result = auto_create_run(path, %({"xpath": "/root/p/c[@a='1' and @b='2']", "value": "v"}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root><p><c/></p><p><c/><c a="1" b="2">v</c></p></root>))
    File.delete(path)
  end

  it "spawns a predicate child under a nested predicate path that is missing" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("mixed"))
    result = auto_create_run(path, %({"xpath": "/root/p[@a='9']/c/d", "value": "v"}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root><p a="1"><c d="x"/></p><p a="2"/><q><p a="3"><c/></p></q><p a="9"><c><d>v</d></c></p></root>))
    File.delete(path)
  end

  it "applies a positional predicate to the first of two parents only" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("multi"))
    result = auto_create_run(path, %({"xpath": "/root/p[1]/c", "value": "v"}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root><p><c>v</c></p><p><c/></p></root>))
    File.delete(path)
  end

  it "creates a missing leaf under every matching parent with a value" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("multi"))
    result = auto_create_run(path, %({"xpath": "/root/p/c/d", "value": "v"}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root><p><c><d>v</d></c></p><p><c><d>v</d></c></p></root>))
    File.delete(path)
  end

  it "creates a missing leaf under every matching parent without a value" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("multi"))
    result = auto_create_run(path, %({"xpath": "/root/p/c/d"}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root><p><c><d/></c></p><p><c><d/></c></p></root>))
    File.delete(path)
  end

  it "creates a missing namespaced leaf under a prefixed parent" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("ns"))
    result = auto_create_run(path, %({"xpath": "/root/x:a/x:new", "value": "v", "namespaces": {"x": "urn:x"}}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root xmlns:x="urn:x"><x:a><x:b/><x:new>v</x:new></x:a></root>))
    File.delete(path)
  end

  it "reports an undefined namespace prefix as a failure and leaves the file alone" do
    path = File.tempname("xmlautocreate", ".xml")
    original = auto_create_fixture("ns")
    File.write(path, original)
    result = auto_create_run(path, %({"xpath": "/root/q:a", "value": "v", "namespaces": {"x": "urn:x"}}))
    result["failed"].must_equal(true)
    result["msg"].as_s.must_include("causes a failure: Undefined namespace prefix")
    File.read(path).must_equal(original)
    File.delete(path)
  end

  it "creates a text-equality leaf that carries the compared text" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("simple"))
    result = auto_create_run(path, %({"xpath": "/root/new/text()='zz'"}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root><a><b>1</b></a><new>zz</new></root>))
    File.delete(path)
  end

  it "leaves an existing target untouched when the value is unchanged" do
    path = File.tempname("xmlautocreate", ".xml")
    original = auto_create_fixture("simple")
    File.write(path, original)
    result = auto_create_run(path, %({"xpath": "/root/a/b", "value": "1"}))
    result["changed"].must_equal(false)
    File.read(path).must_equal(original)
    File.delete(path)
  end

  it "sets the value on every node a multi-match xpath selects" do
    path = File.tempname("xmlautocreate", ".xml")
    File.write(path, auto_create_fixture("items"))
    result = auto_create_run(path, %({"xpath": "/root/item", "value": "v"}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(%(<?xml version='1.0' encoding='UTF-8'?>\n<root><item id="1">v</item><item id="2">v</item></root>))
    File.delete(path)
  end

  it "rejects a scalar count() xpath used as a target and leaves the file alone" do
    path = File.tempname("xmlautocreate", ".xml")
    original = auto_create_fixture("items")
    File.write(path, original)
    result = auto_create_run(path, %({"xpath": "count(/root/item)", "value": "2"}))
    result["failed"].must_equal(true)
    result["msg"].as_s.must_include("Xpath count(/root/item) causes a failure: 'float' object is not subscriptable")
    File.read(path).must_equal(original)
    File.delete(path)
  end

  it "rejects an invalid xpath with the syntax error and leaves the file alone" do
    path = File.tempname("xmlautocreate", ".xml")
    original = auto_create_fixture("simple")
    File.write(path, original)
    result = auto_create_run(path, %({"xpath": "/root/a[", "value": "v"}))
    result["failed"].must_equal(true)
    result["msg"].must_equal("Syntax error in xpath expression: /root/a[ (Invalid expression)")
    File.read(path).must_equal(original)
    File.delete(path)
  end

  it "reports a missing chain as changed in check mode without writing it" do
    path = File.tempname("xmlautocreate", ".xml")
    original = auto_create_fixture("simple")
    File.write(path, original)
    result = auto_create_run(path, %({"xpath": "/root/x/y/z", "value": "v", "_ansible_check_mode": true}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(original)
    File.delete(path)
  end

  it "reports a missing predicate target as changed in check mode without writing it" do
    path = File.tempname("xmlautocreate", ".xml")
    original = auto_create_fixture("items")
    File.write(path, original)
    result = auto_create_run(path, %({"xpath": "/root/item[@id='3']", "value": "v", "_ansible_check_mode": true}))
    result["changed"].must_equal(true)
    File.read(path).must_equal(original)
    File.delete(path)
  end
end
