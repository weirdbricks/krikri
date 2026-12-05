require "../minitest_helper"
require "file_utils"

# Runs the compiled binary against a real playbook - the bug is in the
# task-executor's role-relative src: resolution, not in the synchronize
# plugin/rsync argv itself.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "synchronize:'s relative src: in a role with no files/ dir" do
  it "hands rsync the basedir-joined absolute src, like real's path_dwim_relative miss" do
    # Issue #2351 (tinyblargon.docker_deploy's "Copy the deployment"):
    # the role ships no files/ dir, so the old role_files_dir-nil early
    # return left src: "docker-deploy/" RELATIVE in the params. rsync's
    # own `cmd` in the failure then named "docker-deploy/", where
    # ansible-playbook names the loader-basedir-joined
    # "<playbook dir>/docker-deploy/" - real's path_dwim_relative searches
    # a role's files/ dir whether or not it exists, and its last candidate
    # (what a total miss returns) is path_dwim(src).
    src_dir = File.tempname("synchronize-basedir-src")
    Dir.mkdir_p(File.join(src_dir, "roles", "myrole", "tasks"))
    Dir.mkdir_p(File.join(src_dir, "deployment-dest"))
    File.write(File.join(src_dir, "roles", "myrole", "tasks", "main.yml"), <<-YAML)
      - name: Copy the deployment
        ansible.posix.synchronize:
          src: "docker-deploy/"
          dest: #{File.join(src_dir, "deployment-dest")}
      YAML

    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - myrole
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: src_dir)
    text = output.to_s

    status.success?.must_equal(false, text)
    text.must_include(%("cmd": "/usr/bin/rsync))
    text.must_include("#{src_dir}/docker-deploy/")
    text.wont_include("<<CHANGED>>%i %n%L' docker-deploy/ ")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end
end
