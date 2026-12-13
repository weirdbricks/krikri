require "../minitest_helper"
require "file_utils"

# Regression spec for the credential-staging wiring in mysql_db's
# dump/import path: when login_password is given - with OR without the
# user's own config_file - the password must reach mysqldump/mysql via a
# staged 0600 defaults file, NOT via --password= on argv, and the staged
# file must be gone afterwards. A previous security pass staged the file
# but never added the --defaults-extra-file= flag to the tool's command
# line, so dump/import silently ran with no credentials at all; the gap
# fixed alongside this spec kept --password= on argv whenever
# config_file: was given together with login_password:. The client
# honors only the FIRST --defaults-extra-file, so both files cannot ride
# as flags - the staged file instead !include's config_file FIRST and
# declares [client] password AFTER the include, so login_password still
# overrides the config file's password (last occurrence wins).
#
# No MySQL server is involved: mysqldump/mysql are shimmed on PATH to
# capture their argv and whatever the staged defaults file contained,
# which is exactly what the server would have authenticated against.
private def with_shims(&)
  dir = File.tempname("krikri-mysql-db-spec")
  Dir.mkdir(dir)
  shim_dir = File.join(dir, "shims")
  Dir.mkdir(shim_dir)
  capture_dir = File.join(dir, "capture")
  Dir.mkdir(capture_dir)

  shim_body = <<-'SH'
    #!/bin/bash
    printf '%s\n' "$@" > "$CAPTURE_DIR/argv"
    for arg in "$@"; do
      case "$arg" in
        --defaults-extra-file=*) cp "${arg#--defaults-extra-file=}" "$CAPTURE_DIR/defaults_file" 2>/dev/null ;;
        --defaults-file=*) cp "${arg#--defaults-file=}" "$CAPTURE_DIR/defaults_file" 2>/dev/null ;;
      esac
    done
    echo "SHIM-OK"
    exit 0
    SH
  %w[mysqldump mysql].each do |name|
    path = File.join(shim_dir, name)
    File.write(path, shim_body)
    File.chmod(path, 0o755)
  end

  # The plugin connects before it shells out (issue #1976), so the
  # credential-staging run needs a server to connect to. The fake one
  # answers the connect and the version read, then lets the shim capture
  # the CLI's argv.
  server = FakeMySqlServer.new(databases: ["mydb"])
  PluginSpecHelper::ENV_MUTEX.synchronize do
    old_path = ENV["PATH"]?
    old_capture = ENV["CAPTURE_DIR"]?
    ENV["CAPTURE_DIR"] = capture_dir
    ENV["PATH"] = "#{shim_dir}:#{old_path}"
    begin
      yield capture_dir, server
    ensure
      server.close
      old_path ? (ENV["PATH"] = old_path) : (ENV.delete("PATH"))
      old_capture ? (ENV["CAPTURE_DIR"] = old_capture) : (ENV.delete("CAPTURE_DIR"))
    end
  end
  FileUtils.rm_rf(dir)
end

describe "mysql_db dump/import credential staging" do
  exclusive! # PATH is process-wide: a concurrent test's child would inherit the shim
  it "dump passes login_password via the staged --defaults-extra-file, never argv" do
    with_shims do |capture_dir, server|
      target = File.tempname("krikri-dump.sql")
      begin
        result = PluginSpecHelper.run("mysql_db", {
          "login_host"     => "127.0.0.1",
          "login_port"     => server.port.to_s,
          "name"           => "mydb",
          "state"          => "dump",
          "target"         => target,
          "login_user"     => "dbadmin",
          "login_password" => "s3cret'pw!",
        })

        server.wait
        result["changed"].as_bool.must_equal(true)
        argv = File.read(File.join(capture_dir, "argv"))
        argv.must_include("--defaults-extra-file=")
        argv.wont_include("--password=")
        argv.wont_include("s3cret")

        staged_path = argv.split('\n').find!(&.starts_with?("--defaults-extra-file="))
        staged_path = staged_path.lchop("--defaults-extra-file=")
        File.read(File.join(capture_dir, "defaults_file")).must_equal(
          "[client]\nuser=dbadmin\npassword=s3cret'pw!\n")
        File.exists?(staged_path).must_equal(false)
      ensure
        File.delete?(target)
      end
    end
  end

  it "import passes login_password via the staged --defaults-extra-file, never argv" do
    with_shims do |capture_dir, server|
      target = File.tempname("krikri-import.sql")
      File.write(target, "CREATE TABLE t (id int);")
      begin
        result = PluginSpecHelper.run("mysql_db", {
          "login_host"     => "127.0.0.1",
          "login_port"     => server.port.to_s,
          "name"           => "mydb",
          "state"          => "import",
          "target"         => target,
          "login_user"     => "dbadmin",
          "login_password" => "s3cret'pw!",
        })

        server.wait
        result["changed"].as_bool.must_equal(true)
        argv = File.read(File.join(capture_dir, "argv"))
        argv.must_include("--defaults-extra-file=")
        argv.wont_include("--password=")
        argv.wont_include("s3cret")
        File.read(File.join(capture_dir, "defaults_file")).must_equal(
          "[client]\nuser=dbadmin\npassword=s3cret'pw!\n")
      ensure
        File.delete?(target)
      end
    end
  end

  it "dump with config_file + login_password stages the password, never --password= on argv" do
    with_shims do |capture_dir, server|
      target = File.tempname("krikri-dump.sql")
      begin
        result = PluginSpecHelper.run("mysql_db", {
          "login_host"     => "127.0.0.1",
          "login_port"     => server.port.to_s,
          "name"           => "mydb",
          "state"          => "dump",
          "target"         => target,
          "config_file"    => "/etc/my.cnf",
          "login_user"     => "dbadmin",
          "login_password" => "s3cret'pw!",
        })

        server.wait
        result["changed"].as_bool.must_equal(true)
        argv = File.read(File.join(capture_dir, "argv"))
        argv.must_include("--defaults-extra-file=")
        argv.wont_include("--password=")
        argv.wont_include("s3cret")
        argv.wont_include("--defaults-extra-file=/etc/my.cnf")

        staged_path = argv.split('\n').find!(&.starts_with?("--defaults-extra-file="))
        staged_path = staged_path.lchop("--defaults-extra-file=")
        File.read(File.join(capture_dir, "defaults_file")).must_equal(
          "!include /etc/my.cnf\n[client]\nuser=dbadmin\npassword=s3cret'pw!\n")
        File.exists?(staged_path).must_equal(false)
      ensure
        File.delete?(target)
      end
    end
  end

  it "import with config_file + login_password stages the password, never --password= on argv" do
    with_shims do |capture_dir, server|
      target = File.tempname("krikri-import.sql")
      File.write(target, "CREATE TABLE t (id int);")
      begin
        result = PluginSpecHelper.run("mysql_db", {
          "login_host"     => "127.0.0.1",
          "login_port"     => server.port.to_s,
          "name"           => "mydb",
          "state"          => "import",
          "target"         => target,
          "config_file"    => "/etc/my.cnf",
          "login_user"     => "dbadmin",
          "login_password" => "s3cret'pw!",
        })

        server.wait
        result["changed"].as_bool.must_equal(true)
        argv = File.read(File.join(capture_dir, "argv"))
        argv.must_include("--defaults-extra-file=")
        argv.wont_include("--password=")
        argv.wont_include("s3cret")
        File.read(File.join(capture_dir, "defaults_file")).must_equal(
          "!include /etc/my.cnf\n[client]\nuser=dbadmin\npassword=s3cret'pw!\n")
      ensure
        File.delete?(target)
      end
    end
  end

  it "restrict_config_file with config_file + login_password stages the merged file as --defaults-file=" do
    with_shims do |capture_dir, server|
      target = File.tempname("krikri-dump.sql")
      begin
        result = PluginSpecHelper.run("mysql_db", {
          "login_host"           => "127.0.0.1",
          "login_port"           => server.port.to_s,
          "name"                 => "mydb",
          "state"                => "dump",
          "target"               => target,
          "config_file"          => "/etc/my.cnf",
          "restrict_config_file" => "true",
          "login_user"           => "dbadmin",
          "login_password"       => "s3cret'pw!",
        })

        server.wait
        result["changed"].as_bool.must_equal(true)
        argv = File.read(File.join(capture_dir, "argv"))
        argv.must_include("--defaults-file=")
        argv.wont_include("--defaults-extra-file=")
        argv.wont_include("--password=")
        argv.wont_include("s3cret")
        argv.wont_include("--defaults-file=/etc/my.cnf")

        staged_path = argv.split('\n').find!(&.starts_with?("--defaults-file="))
        staged_path = staged_path.lchop("--defaults-file=")
        File.read(File.join(capture_dir, "defaults_file")).must_equal(
          "!include /etc/my.cnf\n[client]\nuser=dbadmin\npassword=s3cret'pw!\n")
        File.exists?(staged_path).must_equal(false)
      ensure
        File.delete?(target)
      end
    end
  end

  it "config_file without login_password is still passed straight through as --defaults-extra-file=" do
    with_shims do |capture_dir, server|
      target = File.tempname("krikri-dump.sql")
      begin
        result = PluginSpecHelper.run("mysql_db", {
          "login_host"  => "127.0.0.1",
          "login_port"  => server.port.to_s,
          "name"        => "mydb",
          "state"       => "dump",
          "target"      => target,
          "config_file" => "/etc/my.cnf",
          "login_user"  => "dbadmin",
        })

        server.wait
        result["changed"].as_bool.must_equal(true)
        argv = File.read(File.join(capture_dir, "argv"))
        argv.must_include("--defaults-extra-file=/etc/my.cnf")
        argv.must_include("--user=dbadmin")
        argv.wont_include("--password=")
      ensure
        File.delete?(target)
      end
    end
  end
end
