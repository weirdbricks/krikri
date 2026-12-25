require "../minitest_helper"
require "../../src/krikri/plugin_helpers/facts_gatherer"
require "../../src/krikri/variable_substitutor/jinja_renderer"
require "../../src/krikri/krikri_jinja_filters"

# Ansible's ansible_mounts entries carry the space/inode stats
# (size_total, size_available, block_*, inode_*) as INTEGERS. This
# codebase's facts gatherer used to store them all as STRINGS, so any
# role doing real arithmetic on them in a .j2 template failed with
# the engine's "Both operators need to be numeric" - mullholland.motd's
# motd.j2 does exactly that (`{{ (mnt.size_total / 1024 / 1024 /
# 1024) | round(1) }}`, round 300197): ansible-playbook rendered
# the template fine, krikri failed the whole task.
describe "ansible_mounts stat types" do
  it "stores the space/inode stats as integers, like Ansible" do
    facts = Krikri::FactsGatherer.gather_facts(["mounts"])

    mounts = facts["ansible_mounts"]?
    skip "no mounts on this host" unless mounts.is_a?(Array(Hash(String, Int64 | String)))

    mounts.each do |mount|
      # Ansible's own ansible_mounts entries keep the mtab line's columns
      # (plus udevadm's "N/A" uuid), never the truncated `opts` key this
      # gatherer invented (issue #2280).
      %w[mount device fstype options uuid].each do |key|
        value = mount[key]?
        value.must_be_instance_of(String, "#{key} should be a string, got #{value.class}")
      end
      mount["dump"]?.must_be_instance_of(Int64)
      mount["passno"]?.must_be_instance_of(Int64)
      mount.has_key?("opts").must_equal(false)

      # Some kernel pseudo-filesystems (cgroup2, proc, ...) reject `stat -f`;
      # those entries legitimately carry only the string fields.
      skip("conditional skip") unless mount.has_key?("size_total")

      %w[size_total size_available block_size block_total block_available
        block_used inode_total inode_available inode_used].each do |key|
        value = mount[key]?
        value.must_be_instance_of(Int64, "#{key} should be an integer, got #{value.class} (#{value})")
      end
    end
  end

  # ansible's get_mount_size (facts/utils.py) subtracts the NON-ROOT available
  # counts, so an ext4 root with reserved blocks reports a bigger `block_used`
  # than f_bfree alone would give, and `size_total` multiplies f_frsize while
  # `block_size` is f_bsize.
  it "accounts for used blocks and inodes the way ansible's get_mount_size does" do
    facts = Krikri::FactsGatherer.gather_facts(["mounts"])

    mounts = facts["ansible_mounts"]?
    skip "no mounts on this host" unless mounts.is_a?(Array(Hash(String, Int64 | String)))
    skip "no mounts on this host" if mounts.empty?

    mounts.each do |mount|
      skip("conditional skip") unless mount.has_key?("block_total")
      mount["block_used"].as(Int64).must_equal(
        mount["block_total"].as(Int64) - mount["block_available"].as(Int64))
      mount["inode_used"].as(Int64).must_equal(
        mount["inode_total"].as(Int64) - mount["inode_available"].as(Int64))
    end
  end

  it "renders the mullholland.motd arithmetic template shape" do
    mounts_json = JSON.parse(%([
      {"device": "nvme0n1p1", "mount": "/", "fstype": "ext4", "options": "rw",
       "size_total": 412316860416, "size_available": 300000000000,
       "block_size": 4096, "block_total": 100000000, "block_available": 73000000,
       "block_used": 27000000, "inode_total": 25000000, "inode_available": 19000000,
       "inode_used": 6000000},
      {"device": "vda2", "mount": "/boot", "fstype": "xfs", "options": "rw",
       "size_total": 1024000000, "size_available": 500000000,
       "block_size": 4096, "block_total": 250000, "block_available": 122000,
       "block_used": 128000, "inode_total": 125000, "inode_available": 120000,
       "inode_used": 5000}
    ]))

    vars = {"ansible_mounts" => mounts_json}
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars)

    template = <<-TPL
      {% for mnt in ansible_mounts | sort(attribute='device') %}
      Mount: {{ mnt.device }}({{ mnt.mount }})({{ (mnt.size_total / 1024 / 1024 / 1024)| round(1) }}GB)
      {% endfor %}
      TPL

    rendered = renderer.render(template)
    rendered.must_include("nvme0n1p1")
    rendered.must_include("384.0GB")
    # sort(attribute='device'): 'n' < 'v', so nvme0n1p1 sorts first
    vda_pos = rendered.index!("vda2")
    nvme_pos = rendered.index!("nvme0n1p1")
    expect((vda_pos) > (nvme_pos)).must_equal(true)
  end
end
