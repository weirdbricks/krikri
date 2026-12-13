require "../minitest_helper"
require "set"

# The classic suite pre-created a shared spec/tmp in before_suite; the
# minitest suite gives every test its own tmp_path subtree instead.
private def tmp_path(name : String) : String
  PluginSpecHelper.tmp_path(name)
end

describe "cron plugin" do
  it "creates the cron_file and adds a marked entry" do
    path = tmp_path("cron-create.txt")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("cron", {
      "name" => "nightly backup",
      "job" => "/usr/local/bin/backup.sh",
      "hour" => "2",
      "minute" => "0",
      "cron_file" => path, "user" => "root",
    })

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.must_include("#Ansible: nightly backup")
    content.must_include("0 2 * * * root /usr/local/bin/backup.sh")
  end

  # cron.py attaches {before, before_header, after, after_header} to a
  # changed result whenever diff mode is on, and ansible's callback
  # renders it as the task's ---/+++ block. Without it a --diff run
  # printed no diff for a cron change at all (issue #1466's repro).
  it "reports Ansible's before/after diff in diff mode" do
    path = tmp_path("cron-diff.txt")
    File.write(path, "#Ansible: other job\n0 1 * * * root /bin/true\n")

    result = PluginSpecHelper.run("cron", {
      "name" => "kpg job",
      "job" => "echo kpg",
      "minute" => "5",
      "month" => "6",
      "weekday" => "1",
      "cron_file" => path, "user" => "root",
      "_ansible_diff" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    diff = result["diff"]
    diff["before"].as_s.must_equal("#Ansible: other job\n0 1 * * * root /bin/true\n")
    diff["before_header"].as_s.must_equal(path)
    diff["after"].as_s.must_equal("#Ansible: other job\n0 1 * * * root /bin/true\n#Ansible: kpg job\n5 * * 6 1 root echo kpg\n")
    diff["after_header"].as_s.must_equal(path)
  end

  it "omits the diff payload when diff mode is off" do
    path = tmp_path("cron-no-diff.txt")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("cron", {
      "name" => "kpg job", "job" => "echo kpg",
      "cron_file" => path, "user" => "root",
    })

    result["changed"].as_bool.must_equal(true)
    result["diff"]?.must_be_nil
  end

  it "resolves a relative cron_file: against /etc/cron.d, matching Ansible" do
    # Path-resolution proof (cron.py's CronTab#__init__: a relative
    # cron_file: joins onto /etc/cron.d, only an absolute path is used
    # as-is). The observable evidence depends on privilege:
    # unprivileged, a permission error at exactly the resolved path;
    # as root (CI's job container), the file is actually created there.
    result = PluginSpecHelper.run("cron", {
      "name" => "run lynis",
      "job" => "/tmp/lynis/lynis --cronjob audit system",
      "hour" => "4",
      "minute" => "23",
      "cron_file" => "krikri-playbook-spec-relative", "user" => "root",
    })

    resolved = "/etc/cron.d/krikri-playbook-spec-relative"
    if File::Info.writable?("/etc/cron.d")
      # failed is a JSON::Any - normalize via as_bool, and use be_falsey:
      # a JSON::Any(false) is not == false for the matcher, and a SUCCESS
      # result omits the failed key entirely (nil) - the path that runs
      # on a root CI container where /etc/cron.d is writable.
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.read(resolved).must_include("/tmp/lynis/lynis")
      File.delete(resolved)
    else
      result["failed"]?.try(&.as_bool).must_equal(true)
      result["msg"].as_s.must_include(resolved)
    end
  end

  it "is idempotent on a second run with the same parameters" do
    path = tmp_path("cron-idempotent.txt")
    File.delete(path) if File.exists?(path)
    params = {
      "name" => "idempotent job",
      "job" => "/bin/true",
      "cron_file" => path, "user" => "root",
    }

    first = PluginSpecHelper.run("cron", params)
    first["changed"].as_bool.must_equal(true)

    second = PluginSpecHelper.run("cron", params)
    second["changed"].as_bool.must_equal(false)
  end

  it "is idempotent when the job carries a trailing newline (folded scalar)" do
    # hspaans.nagios round 2300278: a YAML folded scalar `job: >` arrives
    # with a trailing "\n"; real cron.py's get_cron_job strips it
    # (`job.strip('\r\n')`) before rendering, so the second run finds its
    # own entry and reports ok. Without the strip the rendered line ends
    # in "\n", the written crontab grows a blank line, and every rerun
    # reports changed forever.
    path = tmp_path("cron-folded-job.txt")
    File.delete(path) if File.exists?(path)
    params = {
      "name" => "Slack Heartbeat message",
      "minute" => "0", "hour" => "6,18",
      "job" => "/usr/local/lib/nagios/plugins/notification-slack.pl -field SERVICEDESC=\"Heartbeat\"\n",
      "cron_file" => path, "user" => "root",
    }

    first = PluginSpecHelper.run("cron", params)
    first["changed"].as_bool.must_equal(true)

    second = PluginSpecHelper.run("cron", params)
    second["changed"].as_bool.must_equal(false)
    File.read(path).must_equal("#Ansible: Slack Heartbeat message\n0 6,18 * * * root /usr/local/lib/nagios/plugins/notification-slack.pl -field SERVICEDESC=\"Heartbeat\"\n")
  end

  it "updates the schedule in place when it changes" do
    path = tmp_path("cron-update.txt")
    PluginSpecHelper.run("cron", {"name" => "job", "job" => "/bin/true", "hour" => "1", "cron_file" => path, "user" => "root"})

    result = PluginSpecHelper.run("cron", {"name" => "job", "job" => "/bin/true", "hour" => "5", "cron_file" => path, "user" => "root"})

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.must_include("* 5 * * * root /bin/true")
    content.wont_include("* 1 * * * /bin/true")
  end

  it "removes the entry when state=absent" do
    path = tmp_path("cron-remove.txt")
    PluginSpecHelper.run("cron", {"name" => "to remove", "job" => "/bin/true", "cron_file" => path, "user" => "root"})

    result = PluginSpecHelper.run("cron", {"name" => "to remove", "state" => "absent", "cron_file" => path, "user" => "root"})

    result["changed"].as_bool.must_equal(true)
    # cron.py unlinks a cron_file: whose last entry was just removed
    # instead of leaving an empty file behind.
    File.exists?(path).must_equal(false)
  end

  it "leaves other entries in the file untouched" do
    path = tmp_path("cron-multi.txt")
    PluginSpecHelper.run("cron", {"name" => "a", "job" => "/bin/a", "cron_file" => path, "user" => "root"})
    PluginSpecHelper.run("cron", {"name" => "b", "job" => "/bin/b", "cron_file" => path, "user" => "root"})

    PluginSpecHelper.run("cron", {"name" => "a", "state" => "absent", "cron_file" => path, "user" => "root"})

    content = File.read(path)
    content.wont_include("#Ansible: a")
    content.must_include("#Ansible: b")
    content.must_include("/bin/b")
  end

  it "does not write to disk in check mode" do
    path = tmp_path("cron-check-mode.txt")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("cron", {
      "name" => "would add",
      "job" => "/bin/true",
      "cron_file" => path, "user" => "root",
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    File.exists?(path).must_equal(false)
  end

  it "supports special_time as a shorthand for the schedule fields" do
    path = tmp_path("cron-special-time.txt")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("cron", {
      "name" => "on reboot",
      "job" => "/bin/true",
      "special_time" => "reboot",
      "cron_file" => path, "user" => "root",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_include("@reboot root /bin/true")
  end

  it "fails with a clear message when job is missing for state=present" do
    result = PluginSpecHelper.run("cron", {
      "name" => "no job",
      "cron_file" => tmp_path("cron-missing-job.txt"), "user" => "root",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("job")
  end

  it "fails when the crontab binary is missing, even with cron_file:" do
    # Ansible's CronTab.__init__ resolves crontab via get_bin_path(required=True)
    # before any read or write, so a cron_file: task still fatals on a host
    # without the binary. Run the plugin with a PATH that has no crontab
    # (find_required_binary also probes /sbin:/usr/sbin:/usr/local/sbin, none
    # of which hold crontab on a normal system).
    empty_dir = tmp_path("cron-empty-path-dir")
    Dir.mkdir_p(empty_dir)

    result = PluginSpecHelper.run("cron", {
      "name" => "run lynis",
      "job" => "/bin/true",
      "cron_file" => tmp_path("cron-no-crontab.txt"), "user" => "root",
    }, env: {"PATH" => empty_dir})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(%(Failed to find required executable "crontab"))
    File.exists?(tmp_path("cron-no-crontab.txt")).must_equal(false)
  end

  it "refuses to manage /etc/crontab via cron_file, before resolving crontab" do
    # cron.py main() fails on the literal "/etc/crontab" before CronTab is
    # built, so the refusal outranks the binary check - and l3d.akku_warning
    # (round 29934791) hit it while krikri happily wrote the system crontab.
    empty_dir = tmp_path("cron-empty-path-dir-etc-crontab")
    Dir.mkdir_p(empty_dir)

    result = PluginSpecHelper.run("cron", {
      "name"      => "check if akku still okay",
      "job"       => "/opt/akku.sh",
      "minute"    => "*/3",
      "user"      => "root",
      "cron_file" => "/etc/crontab",
    }, env: {"PATH" => empty_dir})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Will not manage /etc/crontab via cron_file, see documentation.")
  end

  it "reports a missing crontab binary before a missing job" do
    # cron.py main() constructs CronTab (whose __init__ resolves crontab
    # with get_bin_path(required=True)) before running its own "You must
    # specify 'job'" check, so a task with neither a job nor a crontab
    # binary must report the binary failure (round 1794605461, dnf chaos).
    empty_dir = tmp_path("cron-empty-path-dir-order")
    Dir.mkdir_p(empty_dir)

    result = PluginSpecHelper.run("cron", {
      "name" => "no job",
      "cron_file" => tmp_path("cron-no-binary-no-job.txt"), "user" => "root",
    }, env: {"PATH" => empty_dir})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(%(Failed to find required executable "crontab"))
    result["msg"].as_s.wont_include("You must specify 'job'")
  end

  it "reports crontab's rc/stdout/stderr when installing the crontab fails" do
    # cron.py's write() rejects an installation with
    # fail_json(msg="Failed to install new cronfile: <path>", stderr=err,
    # stdout=out, rc=rc): the message names only the tmp file, and
    # crontab's own output rides in the usual command fields, so a
    # rescue/ignore_errors task can read result.rc and result.stderr
    # (live-verified against ansible-core 2.21.5).
    shim_dir = tmp_path("cron-failing-install-bin")
    Dir.mkdir_p(shim_dir)
    shim = File.join(shim_dir, "crontab")
    File.write(shim, <<-'SH'
      #!/bin/sh
      case "$1" in
        -l) exit 0 ;;
      esac
      echo '"/tmp/crontabXXXXXXXX":2: bad minute' >&2
      echo "Invalid crontab file, can't install." >&2
      exit 1
      SH
    )
    File.chmod(shim, 0o755)

    result = PluginSpecHelper.run("cron", {
      "name"   => "demo-bad-minute",
      "minute" => "99",
      "job"    => "/bin/true",
      # /usr/bin:/bin after the shim: the binary probe itself runs
      # through bash and needs coreutils (`tr`/`printf`).
    }, env: {"PATH" => "#{shim_dir}:/usr/bin:/bin"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(%r{\AFailed to install new cronfile: /tmp/crontab[0-9a-f]{8}\z})
    result["rc"].as_i.must_equal(1)
    result["stdout"].as_s.must_equal("")
    result["stderr"].as_s.must_equal(%("/tmp/crontabXXXXXXXX":2: bad minute\nInvalid crontab file, can't install.\n))
  end

  describe "env: yes" do
    it "writes a NAME=\"value\" line at the top of the file" do
      path = tmp_path("cron-env-create.txt")
      File.write(path, "MAILTO=root\n")
      PluginSpecHelper.run("cron", {"name" => "OLD_JOB", "job" => "/bin/old", "cron_file" => path, "user" => "root"})

      result = PluginSpecHelper.run("cron", {
        "name" => "PATH",
        "env" => "true",
        "job" => "/opt/bin",
        "cron_file" => path, "user" => "root",
      })

      result["changed"].as_bool.must_equal(true)
      content = File.read(path)
      expect(content.starts_with?("PATH=\"/opt/bin\"\n")).must_equal(true)
      content.must_include("MAILTO=root")
      content.wont_include("#Ansible: PATH")
      content.must_include("#Ansible: OLD_JOB")
    end

    it "is idempotent on a second identical env run" do
      path = tmp_path("cron-env-idempotent.txt")
      params = {"name" => "PATH", "env" => "true", "job" => "/opt/bin", "cron_file" => path, "user" => "root"}

      PluginSpecHelper.run("cron", params)
      second = PluginSpecHelper.run("cron", params)

      second["changed"].as_bool.must_equal(false)
      File.read(path).must_equal("PATH=\"/opt/bin\"\n")
    end

    it "updates the value in place when it changes" do
      path = tmp_path("cron-env-update.txt")
      PluginSpecHelper.run("cron", {"name" => "PATH", "env" => "true", "job" => "/opt/bin", "cron_file" => path, "user" => "root"})

      result = PluginSpecHelper.run("cron", {"name" => "PATH", "env" => "true", "job" => "/usr/bin", "cron_file" => path, "user" => "root"})

      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("PATH=\"/usr/bin\"\n")
    end

    it "removes the variable when state=absent" do
      path = tmp_path("cron-env-absent.txt")
      PluginSpecHelper.run("cron", {"name" => "PATH", "env" => "true", "job" => "/opt/bin", "cron_file" => path, "user" => "root"})

      result = PluginSpecHelper.run("cron", {"name" => "PATH", "env" => "true", "state" => "absent", "cron_file" => path, "user" => "root"})

      result["changed"].as_bool.must_equal(true)
      File.read(path).wont_include("PATH=")
    end

    # Real bug, round 811204 (infOpen.lynis): the role manages crontab
    # vars with `value:` - cron.py's documented alias of `job` - and
    # ansible-playbook accepts it, but an unresolved alias left
    # `job` nil and the task failed with "job parameter required when
    # state=present". These mirror the role's exact task shape.
    describe "`value:` alias (cron.py's aliases: ['value'])" do
      it "creates an env-var line from value:" do
        path = tmp_path("cron-env-alias-create.txt")
        File.delete(path) if File.exists?(path)

        result = PluginSpecHelper.run("cron", {
          "name"      => "CURRENT_DATE",
          "env"       => "true",
          "value"     => "date +%Y%m%d",
          "user"      => "root",
          "cron_file" => path,
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
        File.read(path).must_include("CURRENT_DATE=\"date +%Y%m%d\"")
      end

      it "is idempotent on a second identical value: run" do
        path = tmp_path("cron-env-alias-idempotent.txt")
        params = {"name" => "CURRENT_DATE", "env" => "true", "value" => "date +%Y%m%d", "user" => "root", "cron_file" => path}

        PluginSpecHelper.run("cron", params)
        second = PluginSpecHelper.run("cron", params)

        second["changed"].as_bool.must_equal(false)
        File.read(path).must_equal("CURRENT_DATE=\"date +%Y%m%d\"\n")
      end

      it "removes the alias-defined variable when state=absent" do
        path = tmp_path("cron-env-alias-absent.txt")
        PluginSpecHelper.run("cron", {"name" => "CURRENT_DATE", "env" => "true", "value" => "date +%Y%m%d", "cron_file" => path, "user" => "root"})

        result = PluginSpecHelper.run("cron", {"name" => "CURRENT_DATE", "env" => "true", "value" => "date +%Y%m%d", "state" => "absent", "cron_file" => path, "user" => "root"})

        result["changed"].as_bool.must_equal(true)
        File.read(path).wont_include("CURRENT_DATE=")
      end

      it "honors value: on the plain-job path too (it aliases job)" do
        path = tmp_path("cron-job-alias.txt")
        File.delete(path) if File.exists?(path)

        result = PluginSpecHelper.run("cron", {
          "name" => "aliased job",
          "value" => "/bin/true",
          "cron_file" => path, "user" => "root",
        })

        result["changed"].as_bool.must_equal(true)
        File.read(path).must_include("* * * * * root /bin/true")
      end
    end

    it "inserts after the named variable with insertafter" do
      path = tmp_path("cron-env-insertafter.txt")
      File.write(path, "MAILTO=root\nSHELL=/bin/sh\n")

      PluginSpecHelper.run("cron", {
        "name" => "PATH",
        "env" => "true",
        "job" => "/opt/bin",
        "insertafter" => "MAILTO",
        "cron_file" => path, "user" => "root",
      })

      File.read(path).must_equal("MAILTO=root\nPATH=\"/opt/bin\"\nSHELL=/bin/sh\n")
    end

    it "inserts before the named variable with insertbefore" do
      path = tmp_path("cron-env-insertbefore.txt")
      File.write(path, "MAILTO=root\nSHELL=/bin/sh\n")

      PluginSpecHelper.run("cron", {
        "name" => "PATH",
        "env" => "true",
        "job" => "/opt/bin",
        "insertbefore" => "SHELL",
        "cron_file" => path, "user" => "root",
      })

      File.read(path).must_equal("MAILTO=root\nPATH=\"/opt/bin\"\nSHELL=/bin/sh\n")
    end

    it "fails hard when the insert target variable doesn't exist, leaving the file untouched" do
      path = tmp_path("cron-env-insert-missing.txt")
      File.write(path, "MAILTO=root\n")

      result = PluginSpecHelper.run("cron", {
        "name" => "PATH",
        "env" => "true",
        "job" => "/opt/bin",
        "insertafter" => "NOPE",
        "cron_file" => path, "user" => "root",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("Variable named 'NOPE' not found")
      File.read(path).must_equal("MAILTO=root\n")
    end

    it "fails when a new env variable's name contains a space" do
      result = PluginSpecHelper.run("cron", {
        "name" => "MY VAR",
        "env" => "true",
        "job" => "/opt/bin",
        "cron_file" => tmp_path("cron-env-space-name.txt"), "user" => "root",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("Invalid name for environment variable")
    end
  end

  describe "insertafter/insertbefore without env" do
    it "fails with Ansible's env-only validation message" do
      path = tmp_path("cron-insert-without-env.txt")

      result = PluginSpecHelper.run("cron", {
        "name" => "a job",
        "job" => "/bin/true",
        "insertafter" => "something",
        "cron_file" => path, "user" => "root",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("valid only with env=yes")
    end

    it "fails with Ansible's mutual-exclusion message when both are given" do
      result = PluginSpecHelper.run("cron", {
        "name" => "PATH",
        "env" => "true",
        "job" => "/opt/bin",
        "insertafter" => "MAILTO",
        "insertbefore" => "SHELL",
        "cron_file" => tmp_path("cron-insert-both.txt"), "user" => "root",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("parameters are mutually exclusive: insertafter|insertbefore")
    end
  end

  # The cron plugin's real backups land in the FIXED /tmp/crontab*
  # namespace (real crontab's own convention, not a tmp_path-able path),
  # and these three specs count glob deltas - under minitest's parallel
  # workers they would see each other's backups, so they serialize on
  # STATE_MUTEX.
  describe "backup" do
    # /tmp/crontab* is host-wide: any other process running this suite
    # (or real crontab) adds files there between a test's before/after
    # globs. So each test's crontab carries a unique marker, and only new
    # backups containing that marker count.
    private def new_backups_with(before : Set(String), marker : String) : Set(String)
      (Dir.glob("/tmp/crontab*").to_set - before).select { |f| (File.read(f) rescue "").includes?(marker) }.to_set
    end

    it "writes a /tmp/crontabXXXXXXXX backup of the original content and reports backup_file" do
      PluginSpecHelper::STATE_MUTEX.synchronize do
        path = tmp_path("cron-backup.txt")
        marker = "# krikri-cron-backup #{Random::Secure.hex(8)}"
        original = "MAILTO=root\n#{marker}\n"
        File.write(path, original)
        before = Dir.glob("/tmp/crontab*").to_set

        result = PluginSpecHelper.run("cron", {
          "name" => "a job",
          "job" => "/bin/true",
          "backup" => "true",
          "cron_file" => path, "user" => "root",
        })

        result["changed"].as_bool.must_equal(true)
        backup_file = result["backup_file"].as_s
        backup_file.must_match(%r{/tmp/crontab[a-z0-9_]{8}})
        File.read(backup_file).must_equal(original)
        new_backups_with(before, marker).must_equal([backup_file].to_set)
        File.delete(backup_file)
      end
    end

    it "reports no backup_file and leaves none behind when nothing changed" do
      PluginSpecHelper::STATE_MUTEX.synchronize do
        path = tmp_path("cron-backup-noop.txt")
        marker = "# krikri-cron-backup-noop #{Random::Secure.hex(8)}"
        File.write(path, "#{marker}\n")
        PluginSpecHelper.run("cron", {"name" => "a job", "job" => "/bin/true", "cron_file" => path, "user" => "root"})
        before = Dir.glob("/tmp/crontab*").to_set

        result = PluginSpecHelper.run("cron", {
          "name" => "a job",
          "job" => "/bin/true",
          "backup" => "true",
          "cron_file" => path, "user" => "root",
        })

        result["changed"].as_bool.must_equal(false)
        result["backup_file"]?.must_be_nil
        new_backups_with(before, marker).must_be_empty
      end
    end

    it "takes no backup in check mode and writes nothing" do
      PluginSpecHelper::STATE_MUTEX.synchronize do
        path = tmp_path("cron-backup-check.txt")
        marker = "# krikri-cron-backup-check #{Random::Secure.hex(8)}"
        original = "MAILTO=root\n#{marker}\n"
        File.write(path, original)
        before = Dir.glob("/tmp/crontab*").to_set

        result = PluginSpecHelper.run("cron", {
          "name" => "a job",
          "job" => "/bin/true",
          "backup" => "true",
          "_ansible_check_mode" => "true",
          "cron_file" => path, "user" => "root",
        })

        result["changed"].as_bool.must_equal(true)
        result["backup_file"]?.must_be_nil
        new_backups_with(before, marker).must_be_empty
        File.read(path).must_equal(original)
      end
    end

    it "backs up the env variant too" do
      path = tmp_path("cron-backup-env.txt")
      File.write(path, "PATH=/opt/bin\n")

      result = PluginSpecHelper.run("cron", {
        "name" => "PATH",
        "env" => "true",
        "job" => "/usr/bin",
        "backup" => "true",
        "cron_file" => path, "user" => "root",
      })

      backup_file = result["backup_file"].as_s
      File.read(backup_file).must_equal("PATH=/opt/bin\n")
      File.delete(backup_file)
    end
  end

  # Real cron.py's result carries `jobs`/`envs` - the FULL current list
  # of every marked job / env assignment in the crontab after the
  # operation, not just the one entry the task touched (live-verified
  # against ansible-core 2.19.11).
  describe "jobs/envs result fields (Ansible's full post-op lists)" do
    it "reports all current job names and env names after an add" do
      path = tmp_path("cron-fields.txt")
      File.delete(path) if File.exists?(path)

      PluginSpecHelper.run("cron", {"name" => "first job", "job" => "/bin/true", "cron_file" => path, "user" => "root"})
      result = PluginSpecHelper.run("cron", {"name" => "second job", "job" => "/bin/ls", "cron_file" => path, "user" => "root"})

      result["jobs"].as_a.map(&.as_s).must_equal(["first job", "second job"])
      result["envs"].as_a.must_be_empty
    end

    it "reports env names on the env: true path and keeps job names in sync" do
      path = tmp_path("cron-fields-env.txt")
      File.delete(path) if File.exists?(path)

      PluginSpecHelper.run("cron", {"name" => "a job", "job" => "/bin/true", "cron_file" => path, "user" => "root"})
      result = PluginSpecHelper.run("cron", {"name" => "MAILTO", "env" => "true", "job" => "root", "cron_file" => path, "user" => "root"})

      result["envs"].as_a.map(&.as_s).must_equal(["MAILTO"])
      result["jobs"].as_a.map(&.as_s).must_equal(["a job"])
    end

    it "updates the lists on state: absent" do
      path = tmp_path("cron-fields-absent.txt")
      File.write(path, "#Ansible: gone job\n* * * * * /bin/true\n#Ansible: stays\n1 1 1 1 1 /bin/ls\n")

      result = PluginSpecHelper.run("cron", {"name" => "gone job", "state" => "absent", "cron_file" => path, "user" => "root"})

      result["changed"].as_bool.must_equal(true)
      result["jobs"].as_a.map(&.as_s).must_equal(["stays"])
    end

    it "carries the full lists on a no-op second run too (Ansible exits with them every time)" do
      path = tmp_path("cron-fields-noop.txt")
      params = {"name" => "a job", "job" => "/bin/true", "cron_file" => path, "user" => "root"}
      PluginSpecHelper.run("cron", params)

      result = PluginSpecHelper.run("cron", params)

      result["changed"].as_bool.must_equal(false)
      result["jobs"].as_a.map(&.as_s).must_equal(["a job"])
    end

    it "reports an empty job list for a crontab with no marked entries" do
      path = tmp_path("cron-fields-empty.txt")
      File.write(path, "MAILTO=root\n* * * * * /bin/true\n")

      result = PluginSpecHelper.run("cron", {"name" => "brand new", "job" => "/bin/true", "cron_file" => path, "user" => "root"})

      result["jobs"].as_a.map(&.as_s).must_equal(["brand new"])
      result["envs"].as_a.map(&.as_s).must_equal(["MAILTO"])
    end
  end

  # cron.py attaches a diff dict to the result only when something changed
  # AND diff mode is on (task `diff: true` / --diff), with both headers
  # naming the managed crontab (live-verified against ansible-core 2.21.6).
  describe "--diff payload" do
    it "reports the before/after text and file headers for a new entry" do
      path = tmp_path("cron-diff-add.txt")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("cron", {
        "name" => "kpg other job",
        "job" => "/bin/true",
        "minute" => "5", "day" => "1", "month" => "6",
        "cron_file" => path, "user" => "root",
        "_ansible_diff" => "true",
      })

      diff = result["diff"]
      diff["before"].as_s.must_equal("")
      diff["after"].as_s.must_equal("#Ansible: kpg other job\n5 * 1 6 * root /bin/true\n")
      diff["before_header"].as_s.must_equal(path)
      diff["after_header"].as_s.must_equal(path)
    end

    it "omits the diff entirely when diff mode is off" do
      path = tmp_path("cron-diff-off.txt")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("cron", {"name" => "no diff", "job" => "/bin/true", "cron_file" => path, "user" => "root"})

      result["diff"]?.must_be_nil
    end

    it "carries the diff on the env: true path too" do
      path = tmp_path("cron-diff-env.txt")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("cron", {
        "name" => "MAILTO", "env" => "true", "job" => "root",
        "cron_file" => path, "user" => "root",
        "_ansible_diff" => "true",
      })

      diff = result["diff"]
      diff["before"].as_s.must_equal("")
      diff["after"].as_s.must_equal("MAILTO=\"root\"\n")
    end

    # Real cron.py's success result carries no msg/name/state: jobs and
    # envs first, then changed, then (only when given) cron_file echoing
    # the raw parameter - a relative name stays relative.
    it "registers jobs/envs/changed with the raw cron_file echoed" do
      path = tmp_path("cron-result-shape.txt")
      File.delete(path) if File.exists?(path)

      result = PluginSpecHelper.run("cron", {
        "name" => "shape job", "job" => "/bin/true",
        "cron_file" => path, "user" => "root",
      })

      result["msg"]?.must_be_nil
      result["name"]?.must_be_nil
      result["state"]?.must_be_nil
      result["cron_file"].as_s.must_equal(path)
      result["jobs"].as_a.map(&.as_s).must_equal(["shape job"])

      # Check mode reads the resolved /etc/cron.d path's (absent) file
      # without writing, so the raw echo is observable with no privilege.
      relative = PluginSpecHelper.run("cron", {
        "name" => "rel job", "job" => "/bin/true",
        "cron_file" => "krikri-spec-relative-absent", "user" => "root",
        "_ansible_check_mode" => "true",
      })
      relative["cron_file"].as_s.must_equal("krikri-spec-relative-absent")
    end

    # dom/dow are the argument_spec's aliases for day/weekday.
    it "honors the dom: and dow: aliases" do
      path = tmp_path("cron-aliases.txt")
      File.delete(path) if File.exists?(path)

      PluginSpecHelper.run("cron", {
        "name" => "alias job", "job" => "/bin/true", "dom" => "15", "dow" => "2",
        "cron_file" => path, "user" => "root",
      })

      File.read(path).must_include("* * 15 * 2 root /bin/true")
    end

    # An existing crontab without a terminating newline reports changed
    # on an otherwise no-op run (main()'s closing rule), and a CRLF
    # no-op keeps changed=false while render() normalizes the endings
    # only when it actually writes.
    it "reports changed for a missing terminating newline on a no-op" do
      path = tmp_path("cron-no-newline.txt")
      File.write(path, "#Ansible: j\n0 2 * * * root /bin/true")

      result = PluginSpecHelper.run("cron", {
        "name" => "j", "job" => "/bin/true", "minute" => "0", "hour" => "2",
        "cron_file" => path, "user" => "root",
      })

      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal("#Ansible: j\n0 2 * * * root /bin/true\n")
    end

    # Removing the only entry exits early: with _ansible_diff off the
    # result still carries diff={} (main()'s fallback dict).
    it "carries an empty diff dict on the emptied-file exit without diff mode" do
      path = tmp_path("cron-remove-nodiff.txt")
      File.write(path, "#Ansible: gone\n* * * * * root /bin/true\n")

      result = PluginSpecHelper.run("cron", {
        "name" => "gone", "state" => "absent", "cron_file" => path, "user" => "root",
      })

      result["changed"].as_bool.must_equal(true)
      File.exists?(path).must_equal(false)
      result["diff"].as_h.empty?.must_equal(true)
      result["cron_file"].as_s.must_equal(path)
      result["state"].as_s.must_equal("absent")
    end

    it "unlinks the emptied cron_file and names /dev/null as the after header" do
      path = tmp_path("cron-diff-remove.txt")
      File.write(path, "#Ansible: gone\n* * * * * root /bin/true\n")

      result = PluginSpecHelper.run("cron", {
        "name" => "gone", "state" => "absent", "cron_file" => path, "user" => "root",
        "_ansible_diff" => "true",
      })

      result["changed"].as_bool.must_equal(true)
      File.exists?(path).must_equal(false)
      diff = result["diff"]
      diff["before"].as_s.must_equal("#Ansible: gone\n* * * * * root /bin/true\n")
      diff["after"].as_s.must_equal("")
      diff["after_header"].as_s.must_equal("/dev/null")
    end
  end
end
