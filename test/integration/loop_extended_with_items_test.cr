require "../minitest_helper"
require "file_utils"

# `ansible_loop` (loop_control.extended) describes the list the task ACTUALLY
# iterates: items are rendered first, and `with_items:` flattens one level.
# Building it from the raw declared list exposed unrendered template text in
# allitems/nextitem/previtem and made length/first/last/revindex count the
# shorter unflattened list.
private LOOP_EXTENDED_ROOT   = File.expand_path("../..", __DIR__)
private LOOP_EXTENDED_BINARY = File.join(LOOP_EXTENDED_ROOT, "bin", "krikri-playbook")

describe "ansible_loop over a flattened with_items: list" do
  it "counts the flattened items and exposes only rendered values" do
    dir = File.tempname("loop-extended")
    Dir.mkdir_p(dir)
    inventory = File.join(dir, "inventory.ini")
    File.write(inventory, "localhost ansible_connection=local\n")
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          rendered: from_var
        tasks:
          - ansible.builtin.debug:
              msg: "item={{ item }} len={{ ansible_loop.length }} last={{ ansible_loop.last }} rev0={{ ansible_loop.revindex0 }} all={{ ansible_loop.allitems }}"
            with_items:
              - ["{{ rendered }}", "b"]
              - ["c"]
            loop_control:
              extended: true
      YAML

    output = IO::Memory.new
    status = Process.run(LOOP_EXTENDED_BINARY, ["-i", inventory, playbook], output: output, error: output)
    text = output.to_s

    status.success?.must_equal(true, text)
    text.wont_include("{{ rendered }}")
    text.must_include(%(item=from_var len=3 last=False rev0=2 all=['from_var', 'b', 'c']), text)
    text.must_include(%(item=b len=3 last=False rev0=1 all=['from_var', 'b', 'c']), text)
    text.must_include(%(item=c len=3 last=True rev0=0 all=['from_var', 'b', 'c']), text)
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
