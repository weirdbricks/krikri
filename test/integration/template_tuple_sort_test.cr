require "../minitest_helper"

# Runs the compiled binary against a real playbook (real template
# rendering), since this bug is in the krikri-jinja engine's
# Value#compare (lib/jinja/src/runtime/value.cr), reached only through
# a real {% for %} + sort filter template render.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "sorting a dict's .items() (a list of 2-tuples) in a template" do
  it "sorts lexicographically by key instead of raising 'cannot compare'" do
    # Real bug found benchmarking Oefenweb.bash's own .bash_aliases.j2:
    # `{% for key, value in bash_aliases.items() | sort %}`. Value#compare
    # had cases for Array/Bool/Number/String but none for the Jinja engine::Tuple -
    # a tuple-vs-tuple comparison (needed to sort a list of 2-tuples)
    # fell through to the generic "cannot compare X with Y" error even
    # though the Jinja engine::Tuple already implements element-wise `<=>` via its
    # own `delegate :<=>, to: @data` - Value#compare just never routed a
    # Tuple pair into it.
    src = File.tempname("tuple-sort-src", ".j2")
    dest = File.tempname("tuple-sort-dest")
    playbook = File.tempname("tuple-sort", ".yml")
    File.write(src, <<-J2)
      {% for key, value in bash_aliases.items() | sort %}
      alias {{ key }}='{{ value }}'
      {% endfor %}
      J2

    File.write(playbook, <<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          bash_aliases:
            ll: "ls -la"
            la: "ls -A"
        tasks:
          - name: render
            ansible.builtin.template:
              src: #{src}
              dest: #{dest}
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.wont_include("cannot compare")
    rendered = File.read(dest)
    if la_index = rendered.index("alias la=")
      if ll_index = rendered.index("alias ll=")
        (la_index < ll_index).must_equal(true)
      else
        flunk("expected to find 'alias ll=' in rendered output: #{rendered}")
      end
    else
      flunk("expected to find 'alias la=' in rendered output: #{rendered}")
    end
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end
end
