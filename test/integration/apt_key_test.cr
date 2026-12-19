require "../minitest_helper"
require "http/server"

# ansible.builtin.apt_key was entirely unimplemented before - found via
# cloudalchemy.grafana's own "Import Grafana GPG signing key" task,
# which apt-key add's a key fetched from a url:.
#
# Read-only against the real system apt-key keyring in the sense that
# it doesn't assume anything about pre-existing keys - it only checks
# for the presence of a fake, spec-only key ID that can't collide with
# a real one.
private FAKE_KEY_ID   = "DEADBEEFCAFEF00D"
private FAKE_KEY_BODY = "not a real GPG key, just spec fixture content\n"

# The classic suite kept these as file-scoped locals; the minitest
# binary compiles every file together, so the url:-fetch double's
# server becomes private file-level constants started once at require
# time (as before).
private APT_KEY_VALID_KEY_PATH = File.join(__DIR__, "..", "fixtures", "apt_key_spec_valid_key.asc")

private APT_KEY_TEST_SERVER = HTTP::Server.new do |context|
  case context.request.path
  when "/key.asc"
    context.response.status_code = 200
    context.response.print(FAKE_KEY_BODY)
  when "/valid-key.asc"
    context.response.status_code = 200
    context.response.print(File.read(APT_KEY_VALID_KEY_PATH))
  when "/temporary-redirect-307"
    # urllib's HTTPRedirectHandler follows this hop; curl's --location
    # would too. Relative Location exercises the same urljoin the real
    # handler does.
    context.response.status_code = 307
    context.response.headers["Location"] = "/key.asc"
  when "/permanent-redirect-308"
    # urllib does NOT register http_error_308 before Python 3.11 - the
    # exact shape http://packages.elasticsearch.org/GPG-KEY-elasticsearch
    # answers azavea.logstash's apt_key task with (issue #427); on 3.11+
    # it is followed like any other redirect (issue #3104).
    context.response.status_code = 308
    context.response.headers["Location"] = "/key.asc"
  else
    context.response.status_code = 404
  end
end
private APT_KEY_TEST_ADDRESS = APT_KEY_TEST_SERVER.bind_unused_port
spawn { APT_KEY_TEST_SERVER.listen }
Fiber.yield

private APT_KEY_TEST_BASE = "http://#{APT_KEY_TEST_ADDRESS}"

private VALID_KEY_ASC   = File.read(File.join(__DIR__, "..", "fixtures", "apt_key_spec_valid_key.asc"))
private EXPIRED_KEY_ASC = File.read(File.join(__DIR__, "..", "fixtures", "apt_key_spec_expired_key.asc"))

# Minimal apt-key double: no real apt-key binary on this dev machine
# (and a real one would mutate the actual system keyring), so the
# post-add verification flow (round 83166) is exercised against this.
# State ("keys already listed") lives in $KRIKRI_APT_KEY_STATE. The add
# branch mirrors the real one's expired-key quirk that motivated the
# fix: gpg marks an expired key's pub line with validity field 'e', and
# real `apt-key add` prints OK and exits 0 even though the key never
# becomes visible to a later listing.
private APT_KEY_SHIM = <<-'SH'
#!/bin/bash
STATE="${KRIKRI_APT_KEY_STATE:?}"
args=("$@")
for i in "${!args[@]}"; do
  case "${args[$i]}" in
    adv)
      rest=("${args[@]:$((i+1))}")
      if [[ "${rest[*]}" == *--list-public-keys* ]]; then
        [ -f "$STATE" ] && cat "$STATE"
        exit 0
      fi
      ;;
    add)
      f="${args[$((i+1))]}"
      shim_gnupg="$(mktemp -d)"
      parsed=$(GNUPGHOME="$shim_gnupg" gpg --with-colons "$f" 2>/dev/null | awk -F: '$1=="pub"{print $2" "$5; exit}')
      rm -rf "$shim_gnupg"
      validity="${parsed%% *}" key_id="${parsed##* }"
      if [ -n "$key_id" ] && [ "$validity" != "e" ]; then
        echo "pub  2048R/$key_id 2020-01-01" >> "$STATE"
      fi
      echo OK
      exit 0
      ;;
  esac
done
exit 1
SH

# The child env that lets the plugin see an apt-key double: PATH with the
# shim dir in front. It is passed as `env:` to PluginSpecHelper.run (merged
# over this process's own env for the child only) instead of overriding
# this process's PATH, which is process-global: a plain (non-serial) test
# keeps spawning commands straight through a serial test's window, so the
# override used to break whatever it spawned mid-window (issue #1190).
private def apt_key_shim_env(shim_dir : String, state_file : String) : Hash(String, String)
  {"PATH" => [shim_dir, ENV["PATH"]?].compact.join(':'), "KRIKRI_APT_KEY_STATE" => state_file}
end

# A stand-in for the target's Python answering the version probe plugins
# make with `-c "... sys.version_info[0], sys.version_info[1]"`.
private def apt_key_fake_python_reporting_version(major : Int32, minor : Int32) : String
  path = PluginSpecHelper.tmp_path("apt-key-spec-python-#{major}-#{minor}")
  FileUtils.mkdir_p(File.dirname(path))
  File.write(path, "#!/bin/sh\nprintf '#{major} #{minor}\\n'\n")
  File.chmod(path, 0o755)
  path
end

# Installs the apt-key double at the front of the CHILD's PATH for the
# block's duration and yields that env for `env:` on PluginSpecHelper.run;
# the plugin's local remote_exec shells out via bash and inherits it.
private def with_apt_key_shim(state_file : String, &)
  shim_dir = File.tempname(".krikri-spec-aptkey-shim")
  shim = File.join(shim_dir, "apt-key")
  Dir.mkdir(shim_dir)
  File.write(shim, APT_KEY_SHIM)
  File.chmod(shim, 0o755)
  yield apt_key_shim_env(shim_dir, state_file)
ensure
  File.delete(shim.not_nil!) rescue nil
  Dir.delete(shim_dir.not_nil!) rescue nil
end

# The issue-833 recv failure shape, pinned byte for byte to what the
# round-29896430 host's real apt-key printed for a failed
# pool.sks-keyservers.net fetch: an "Executing:" line on stdout, the
# deprecation warning + gpg failure on stderr, exit 2.
private APT_KEY_RECV_FAIL_SHIM = <<-'SH'
#!/bin/bash
STATE="${KRIKRI_APT_KEY_STATE:?}"
args=("$@")
for i in "${!args[@]}"; do
  case "${args[$i]}" in
    adv)
      rest=("${args[@]:$((i+1))}")
      if [[ "${rest[*]}" == *--list-public-keys* ]]; then
        [ -f "$STATE" ] && cat "$STATE"
        exit 0
      fi
      if [[ "${rest[*]}" == *--recv* ]]; then
        echo attempt >> "${KRIKRI_APT_KEY_ATTEMPTS:?}"
        echo "Executing: /tmp/apt-key-gpghome.wxdEHDAZLE/gpg.1.sh --no-tty --keyserver pool.sks-keyservers.net --recv 1C61A2656FB57B7E4DE0F4C1FC918B335044912E"
        echo "Warning: apt-key is deprecated. Manage keyring files in trusted.gpg.d instead (see apt-key(8))." >&2
        echo "gpg: keyserver receive failed: Server indicated a failure" >&2
        exit 2
      fi
      ;;
  esac
done
exit 1
SH

# The pgp.mit.edu coin-flip's rc-0 face (issue #1132): the recv "wins"
# - exit 0, "Executing:" line and all - but adds nothing to the state,
# so the post-add verification finds the key absent, exactly like the
# round's own ansible-side run did.
private APT_KEY_RECV_OK_NO_ADD_SHIM = <<-'SH'
#!/bin/bash
STATE="${KRIKRI_APT_KEY_STATE:?}"
args=("$@")
for i in "${!args[@]}"; do
  case "${args[$i]}" in
    adv)
      rest=("${args[@]:$((i+1))}")
      if [[ "${rest[*]}" == *--list-public-keys* ]]; then
        [ -f "$STATE" ] && cat "$STATE"
        exit 0
      fi
      if [[ "${rest[*]}" == *--recv* ]]; then
        echo "Executing: /tmp/apt-key-gpghome.wxdEHDAZLE/gpg.1.sh --no-tty --keyserver pgp.mit.edu --recv 5072E1F5"
        echo "Warning: apt-key is deprecated. Manage keyring files in trusted.gpg.d instead (see apt-key(8))." >&2
        exit 0
      fi
      ;;
  esac
done
exit 1
SH

# The same recv failure, but with the per-invocation gpg home real
# apt-key builds (`mktemp -d /tmp/apt-key-gpghome.XXXXXXXXXX`), which
# the shim records so the spec can pin the passthrough without
# hardcoding a path: apt-key's own homedir differs on every call, and
# the plugin never sees it anywhere except in the child's stdout.
private APT_KEY_RECV_RANDOM_HOME_SHIM = <<-'SH'
#!/bin/bash
STATE="${KRIKRI_APT_KEY_STATE:?}"
args=("$@")
for i in "${!args[@]}"; do
  case "${args[$i]}" in
    adv)
      rest=("${args[@]:$((i+1))}")
      if [[ "${rest[*]}" == *--list-public-keys* ]]; then
        [ -f "$STATE" ] && cat "$STATE"
        exit 0
      fi
      if [[ "${rest[*]}" == *--recv* ]]; then
        homedir=$(mktemp -d /tmp/apt-key-gpghome.XXXXXXXXXX)
        printf '%s' "$homedir" > "${KRIKRI_APT_KEY_HOMEDIR:?}"
        echo "Executing: $homedir/gpg.1.sh ${rest[*]}"
        echo "Warning: apt-key is deprecated. Manage keyring files in trusted.gpg.d instead (see apt-key(8))." >&2
        echo "gpg: keyserver receive failed: Server indicated a failure" >&2
        rmdir "$homedir" 2>/dev/null
        exit 2
      fi
      ;;
  esac
done
exit 1
SH

# Installs an arbitrary apt-key double at the front of the CHILD's PATH
# for the block's duration and yields the shim's own path (the resolved
# binary path the plugin's failure `cmd` is built from) and the child env
# for `env:` on PluginSpecHelper.run.
private def with_apt_key_shim_body(shim_body : String, state_file : String, &)
  shim_dir = File.tempname(".krikri-spec-aptkey-shim")
  shim = File.join(shim_dir, "apt-key")
  Dir.mkdir(shim_dir)
  File.write(shim, shim_body)
  File.chmod(shim, 0o755)
  yield shim, apt_key_shim_env(shim_dir, state_file)
ensure
  File.delete(shim.not_nil!) rescue nil
  Dir.delete(shim_dir.not_nil!) rescue nil
end

# The mirror image of with_apt_key_shim: a CHILD PATH with no apt-key
# anywhere on it, which is the state of every current Debian/Ubuntu host
# (apt-key was dropped in Debian 12 / Ubuntu 22.04+) and the state
# Ansible's find_needed_binaries() then fails the task on.
private def without_apt_key_on_path(&)
  yield({"PATH" => "/nonexistent-apt-key-path"})
end

private def apt_key_spec_state_file : String
  File.tempname(".krikri-spec-aptkey-state")
end

describe "apt_key plugin" do
  it "fails when more than one of data:/file:/keyserver:/url: is given, matching Ansible's exact message" do
    # Real apt_key.py's argument_spec declares mutually_exclusive=
    # (('data', 'file', 'keyserver', 'url'),) and validates it BEFORE
    # main() runs anything. Live-verified against ansible-core 2.19.4
    # with a local-connection playbook: the message is the whole
    # declaration-order tuple joined by |, regardless of which of the
    # four were given.
    result = PluginSpecHelper.run("apt_key", {"state" => "present", "url" => "https://example.com/key.gpg", "data" => VALID_KEY_ASC})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: data|file|keyserver|url")
  end

  it "counts an explicitly empty param as given for the mutual-exclusion check (matches Ansible's key-presence semantics)" do
    # Real check_mutually_exclusive -> count_terms counts param KEYS
    # (set(terms).intersection(parameters)), not truthy values, so
    # url: "" + data: still fails - live-verified against ansible-core
    # 2.19.4.
    result = PluginSpecHelper.run("apt_key", {"state" => "present", "url" => "", "data" => VALID_KEY_ASC})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: data|file|keyserver|url")
  end

  it "fails with Invalid key_id (and id: null) when adding with no id: and no material (issue #2532)" do
    # Real apt_key.py derives nothing from nothing, assigns r['id'] =
    # None, then parse_key_id(None) raises and it fails "Invalid
    # key_id" carrying that null - there is no "Missing required
    # parameter: url or data" text in the module (live-verified vs
    # ansible-core 2.21.6 with a stub apt-key: {"changed": false,
    # "id": null, "msg": "Invalid key_id"}).
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present"}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Invalid key_id")
      result["id"].raw.must_be_nil
    end
    File.delete(state) rescue nil
  end

  it "fails with Invalid key_id (and id: null) when removing with no id: and no material (issue #2532)" do
    # The absent branch shares main()'s derivation + parse, so the
    # same shape: no "Missing required parameter: id" exists in
    # apt_key.py (live-verified vs 2.21.6).
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "absent"}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Invalid key_id")
      result["id"].raw.must_be_nil
    end
    File.delete(state) rescue nil
  end

  it "fails with Ansible's 'No key to add' when an explicit id: is not listed and no material is given (issue #2532)" do
    # With id: given the derivation block is skipped, the key is not
    # in the listing, and every source branch is empty - apt_key.py's
    # else clause fails 'No key to add ... how did i get here?!?!'
    # carrying the whole r dict with changed: true (live-verified vs
    # 2.21.6 against a stub apt-key listing one other key).
    state = apt_key_spec_state_file
    File.write(state, "pub  2048R/#{FAKE_KEY_ID} 2020-01-01\n")
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"id" => "0011223344556677", "state" => "present"}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No key to add ... how did i get here?!?!")
      result["id"].as_s.must_equal("0011223344556677")
      result["before"].as_a.map(&.as_s).must_equal([FAKE_KEY_ID])
    end
    File.delete(state) rescue nil
  end

  it "reports apt-key add failures in Ansible's add_key fail_json shapes (issue #2532)" do
    # Real add_key fails "Unable to add a key from binary data" (data:/
    # url: bodies, fed on stdin) / "Unable to add a key from file <path>"
    # (file:, plus the keyfile key), each carrying cmd (the resolved
    # binary path), rc and the child's stdout/stderr - never krikri's
    # old "apt-key add failed: <stderr>" paraphrase. The double's add
    # exits 1 with fixed streams so every key can be pinned.
    fail_shim = <<-'SH'
      #!/bin/bash
      STATE="${KRIKRI_APT_KEY_STATE:?}"
      args=("$@")
      for i in "${!args[@]}"; do
        case "${args[$i]}" in
          adv) [ -f "$STATE" ] && cat "$STATE"; exit 0 ;;
          add) echo 'add-boom-out'; echo 'add-boom-err' >&2; exit 1 ;;
        esac
      done
      exit 1
      SH
    state = apt_key_spec_state_file
    with_apt_key_shim_body(fail_shim, state) do |shim_path, env|
      result = PluginSpecHelper.run("apt_key", {"id" => "0011223344556677", "data" => VALID_KEY_ASC, "state" => "present"}, env: env)
      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Unable to add a key from binary data")
      result["cmd"].as_s.must_equal("#{shim_path} add -")
      result["rc"].as_i.must_equal(1)
      result["stdout"].as_s.must_equal("add-boom-out\n")
      result["stderr"].as_s.must_equal("add-boom-err\n")
      result.as_h.has_key?("keyfile").must_equal(false)

      key_path = PluginSpecHelper.tmp_path("apt-key-add-fail.asc")
      File.write(key_path, VALID_KEY_ASC)
      result = PluginSpecHelper.run("apt_key", {"id" => "0011223344556677", "file" => key_path, "state" => "present"}, env: env)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Unable to add a key from file #{key_path}")
      result["cmd"].as_s.must_equal("#{shim_path} add #{key_path}")
      result["keyfile"].as_s.must_equal(key_path)
      result["rc"].as_i.must_equal(1)
    end
    File.delete(state) rescue nil
  end

  it "reports apt-key del failures as 'Unable to remove a key with id <short>' with the run_command context (issue #2532)" do
    # Real remove_key deletes by SHORT id under the resolved binary and
    # fails with that wording plus cmd/rc/key_id/stdout/stderr - the
    # old "apt-key del failed: <stderr>" paraphrase never existed.
    state = apt_key_spec_state_file
    File.write(state, "pub  2048R/#{FAKE_KEY_ID} 2020-01-01\n")
    fail_shim = <<-'SH'
      #!/bin/bash
      STATE="${KRIKRI_APT_KEY_STATE:?}"
      args=("$@")
      for i in "${!args[@]}"; do
        case "${args[$i]}" in
          adv) cat "$STATE"; exit 0 ;;
          del) echo 'del-boom-out'; echo 'del-boom-err' >&2; exit 1 ;;
        esac
      done
      exit 1
      SH
    with_apt_key_shim_body(fail_shim, state) do |shim_path, env|
      result = PluginSpecHelper.run("apt_key", {"id" => FAKE_KEY_ID, "state" => "absent"}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Unable to remove a key with id CAFEF00D")
      result["cmd"].as_s.must_equal("#{shim_path} del CAFEF00D")
      result["rc"].as_i.must_equal(1)
      result["key_id"].as_s.must_equal(FAKE_KEY_ID)
      result["stdout"].as_s.must_equal("del-boom-out\n")
      result["stderr"].as_s.must_equal("del-boom-err\n")
    end
    File.delete(state) rescue nil
  end

  it "hands a nonexistent file: to gpg/apt-key itself instead of failing on a staging copy (issue #2532)" do
    # Ansible never copies file: - gpg --with-colons reads the path in
    # the derivation (or apt-key add reads it when id: is given), so a
    # missing file fails with the child's own "can't open" / add
    # context, never a "Failed to read key file ... cp: cannot stat"
    # paraphrase (live-verified vs 2.21.6 for both shapes).
    missing = PluginSpecHelper.tmp_path("apt-key-missing-key.asc")
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"file" => missing, "state" => "present"}, env: env)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Unable to extract key from '#{missing}'")
      result["stderr"].as_s.must_include("can't open '#{missing}'")
    end
    # With id: given, the add reads the missing path itself - the
    # exit-1 double's failure is add_key's file shape, keyfile key and
    # all (the default double would exit 0 for a path it cannot parse
    # and land on the verification message instead).
    fail_add_shim = <<-'SH'
      #!/bin/bash
      STATE="${KRIKRI_APT_KEY_STATE:?}"
      args=("$@")
      for i in "${!args[@]}"; do
        case "${args[$i]}" in
          adv) [ -f "$STATE" ] && cat "$STATE"; exit 0 ;;
          add) echo 'gpg: no valid OpenPGP data found.' >&2; exit 1 ;;
        esac
      done
      exit 1
      SH
    with_apt_key_shim_body(fail_add_shim, state) do |shim_path, env|
      result = PluginSpecHelper.run("apt_key", {"id" => "0011223344556677", "file" => missing, "state" => "present"}, env: env)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Unable to add a key from file #{missing}")
      result["cmd"].as_s.must_equal("#{shim_path} add #{missing}")
      result["keyfile"].as_s.must_equal(missing)
    end
    File.delete(state) rescue nil
  end

  it "carries the whole r dict on a not-removed verification failure (issue #2532)" do
    # apt_key.py's del-then-re-list failure is fail_json(msg=error_no_
    # error % 'the key was not removed', **r) - changed: true, id/
    # short_id/fp/key_id/before AND after. The old krikri shape was
    # msg-only with changed: true.
    state = apt_key_spec_state_file
    File.write(state, "pub  2048R/#{FAKE_KEY_ID} 2020-01-01\n")
    noop_del_shim = <<-'SH'
      #!/bin/bash
      for a in "$@"; do if [ "$a" = "del" ]; then exit 0; fi; done
      cat "${KRIKRI_APT_KEY_STATE:?}"
      exit 0
      SH
    with_apt_key_shim_body(noop_del_shim, state) do |_shim_path, env|
      result = PluginSpecHelper.run("apt_key", {"id" => FAKE_KEY_ID, "state" => "absent"}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("apt-key did not return an error, but the key was not removed (check that the id is correct and *not* a subkey)")
      result["id"].as_s.must_equal(FAKE_KEY_ID)
      result["before"].as_a.map(&.as_s).must_equal([FAKE_KEY_ID])
      result["after"].as_a.map(&.as_s).must_equal([FAKE_KEY_ID])
    end
    File.delete(state) rescue nil
  end

  it "reports a listing failure with Ansible's all_keys context and the resolved binary (issue #2532)" do
    # Real all_keys fails "Unable to list public keys" with cmd built
    # from the get_bin_path-resolved apt-key, the tilde-expanded
    # keyring: unquoted, plus rc/stdout/stderr. The old krikri shape
    # was msg-only, and its synthetic empty listing for a missing
    # keyring: file hid this path entirely (live-verified vs 2.21.6:
    # a tilde keyring: reaches apt-key expanded).
    state = apt_key_spec_state_file
    list_fail_shim = <<-'SH'
      #!/bin/bash
      echo 'list-boom-out'; echo 'list-boom-err' >&2; exit 3
      SH
    with_apt_key_shim_body(list_fail_shim, state) do |shim_path, env|
      result = PluginSpecHelper.run("apt_key", {"id" => "0011223344556677", "state" => "present"}, env: env)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Unable to list public keys")
      result["cmd"].as_s.must_equal("#{shim_path} adv --list-public-keys --keyid-format=long")
      result["rc"].as_i.must_equal(3)
      result["stdout"].as_s.must_equal("list-boom-out\n")
      result["stderr"].as_s.must_equal("list-boom-err\n")

      home = ENV["HOME"]?
      if home
        result = PluginSpecHelper.run("apt_key", {"id" => "0011223344556677", "keyring" => "~/nope.gpg", "state" => "present"}, env: env)
        result["cmd"].as_s.must_equal("#{shim_path} --keyring #{File.join(home.to_s, "nope.gpg")} adv --list-public-keys --keyid-format=long")
      end
    end
    File.delete(state) rescue nil
  end

  it "accepts Python-int()-parseable ids (sign, underscores, spaces) exactly like parse_key_id (issue #2532)" do
    # parse_key_id validates with int(key_id, 16), which accepts a
    # leading sign, surrounding whitespace, and single underscores
    # between digits - and slices the result verbatim, underscores
    # and sign included, so none of '+DEADBEEFCAFEF00',
    # 'DEAD_BEEF_CAFE_F00D' or ' DEADBEEFCAFEF00D ' is the listed key
    # and each exits ok unchanged with the sliced fp/short_id
    # (live-verified vs 2.21.6; a hex regex rejected all three).
    state = apt_key_spec_state_file
    File.write(state, "pub  2048R/#{FAKE_KEY_ID} 2020-01-01\n")
    with_apt_key_shim(state) do |env|
      {"+DEADBEEFCAFEF00" => "FCAFEF00", "DEAD_BEEF_CAFE_F00D" => "AFE_F00D", " DEADBEEFCAFEF00D " => "AFEF00D "}.each do |raw_id, short_id|
        result = PluginSpecHelper.run("apt_key", {"id" => raw_id, "state" => "absent"}, env: env)
        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(false)
        result["id"].as_s.must_equal(raw_id)
        result["short_id"].as_s.must_equal(short_id)
      end
    end
    File.delete(state) rescue nil
  end

  it "words schemeless/unsupported/space urls and masks credentials like fetch_url (issue #2532)" do
    # fetch_url's branches (live-verified vs 2.21.6): no scheme dies
    # standalone as "unknown url type: '<url>'" with status: -1 and the
    # masked url: key; an unsupported scheme is a URLError under the
    # "Failed to download key at <masked>:" prefix; a space in the path
    # is http.client's control-character guard. Credentialed urls are
    # masked in every message (mask_url), never leaked raw.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"url" => "not a url", "state" => "present"}, env: env)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("unknown url type: 'not a url'")
      result["status"].as_i.must_equal(-1)
      result["url"].as_s.must_equal("not a url")

      result = PluginSpecHelper.run("apt_key", {"url" => "foo://127.0.0.1/k", "state" => "present"}, env: env)
      result["msg"].as_s.must_equal("Failed to download key at foo://127.0.0.1/k: Request failed: <urlopen error unknown url type: foo>")

      result = PluginSpecHelper.run("apt_key", {"url" => "http://127.0.0.1:9/a b", "state" => "present"}, env: env)
      result["msg"].as_s.must_equal("Failed to download key at http://127.0.0.1:9/a b: An unknown error occurred: URL can't contain control characters. '/a b' (found at least ' ')")

      result = PluginSpecHelper.run("apt_key", {"url" => "http://user:secret@127.0.0.1:9/k", "state" => "present"}, env: env)
      result["msg"].as_s.must_equal("Failed to download key at http://****:****@127.0.0.1:9/k: Request failed: <urlopen error [Errno 111] Connection refused>")
      result["msg"].as_s.wont_include("secret")
    end
    File.delete(state) rescue nil
  end

  it "rejects a state: outside the choices with AnsibleModule's wording before any binary lookup (issue #2532)" do
    # Argument-spec validation (choices) runs before main() - ahead of
    # find_needed_binaries - so even on a host with no apt-key the
    # choices error wins (live-verified vs 2.21.6). The bogus state
    # must never fall through to the add path, which the old downcase
    # dispatch silently did.
    without_apt_key_on_path do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "bogus", "id" => "0011223344556677"}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("value of state must be one of: absent, present, got: bogus")
    end
  end

  it "derives the key id from data: material for state: absent without id: (mircomasa.filebeat shape)" do
    # Real apt_key.py's main() derives the id from url:/data:/file:
    # material BEFORE the state branches, so
    # `apt_key: {url: ..., state: absent}` (mircomasa.filebeat's
    # temporary elasticsearch-key task, round 1200473) removes the key
    # the url points at without any id:. With the derived id not
    # in the (empty) listing the task is ok, changed=false, exactly like
    # ansible-playbook's own run.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "absent", "data" => VALID_KEY_ASC}, env: env)

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["id"].as_s.must_equal("E07A3F141278AEBD")
    end
    File.delete(state) rescue nil
  end

  it "fails state: absent + keyserver: without id:, matching Ansible's keyserver message" do
    # main()'s keyserver check runs before the state branches, for
    # state: present and state: absent alike.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "absent", "keyserver" => "hkp://keys.example.com"}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Missing key_id, required with keyserver.")
    end
    File.delete(state) rescue nil
  end

  it "succeeds unchanged for id: alone when the key is already installed (kreinhub.docker_compose_install)" do
    state = apt_key_spec_state_file
    File.write(state, "pub  2048R/#{FAKE_KEY_ID} 2020-01-01\n")
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "id" => FAKE_KEY_ID}, env: env)

      result["changed"].as_bool.must_equal(false)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    end
  ensure
    File.delete(state.not_nil!) rescue nil
  end

  it "reports already-absent as unchanged for a key id that was never added" do
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "absent", "id" => FAKE_KEY_ID}, env: env)

      result["changed"].as_bool.must_equal(false)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    end
    File.delete(state) rescue nil
  end

  # Ansible's find_needed_binaries() resolves `apt-key` (then `gpg`)
  # through module.get_bin_path(..., required=True) BEFORE any of the
  # key_id / key-material validation above - and in ansible-core 2.19
  # that helper fail_jsons itself rather than raising, so the bare
  # get_bin_path text is the WHOLE message (apt_key.py's own `except
  # ValueError`, whose exit_json would have appended "Apt-key has been
  # deprecated...", is dead code). apt-key was dropped from Debian 12 /
  # Ubuntu 22.04+, so on a current host this is what every apt_key:
  # task does - which is why the tests above install the double rather
  # than relying on the host having one. Verified against
  # ansible-playbook 2.19.11 on a host with no apt-key, for the
  # state: present / state: absent / absent+id / keyserver shapes
  # alike: all four report the executable message, none reach their own
  # validation.
  it "fails on a host without apt-key before any key validation, with get_bin_path's own message" do
    without_apt_key_on_path do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "absent", "id" => FAKE_KEY_ID}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_include(%(Failed to find required executable "apt-key" in paths: ))
    end
  end

  it "requires id when keyserver: is given, matching Ansible's exact message" do
    # Real bug found via a proactive scope-cut audit: keyserver: was
    # entirely unimplemented. Verified against real
    # the Ansible module's observed behavior - `if not key_id: if
    # keyserver: module.fail_json(msg="Missing key_id, required with
    # keyserver.")` - matched verbatim, not paraphrased. A real fetch
    # (`apt-key adv --keyserver ... --recv ...`) needs network access
    # and a real apt-key binary (not installed on this dev machine
    # either), so only the validation path is exercised here.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "keyserver" => "keyserver.ubuntu.com"}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Missing key_id, required with keyserver.")
    end
    File.delete(state) rescue nil
  end

  it "fetches url: via curl (not Crystal's own HTTP::Client) and reaches apt-key add, not a crash" do
    # Real bug: Crystal's own HTTP::Client silently truncated chunked-
    # transfer-encoded HTTPS response bodies for at least one real key
    # server (pkgs.tailscale.com) - 200 OK, no error, but a partial
    # body, which gpg/apt-key then correctly rejected as invalid key
    # material. Switched url: fetching to shell out to curl instead
    # (this dev machine has curl but no real apt-key binary, so this
    # confirms the fetch itself succeeds and the plugin reaches - and
    # fails cleanly at - the apt-key add step, not a truncated-body
    # false negative or a crash).
    result = PluginSpecHelper.run("apt_key", {"state" => "present", "url" => "#{APT_KEY_TEST_BASE}/key.asc"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.wont_include("Failed to fetch key")
  end

  it "reports a failed url: key-material parse as ansible's 'inline data' plus gpg's own stderr (issue #2214)" do
    # darkwizard242.adoptopenjdk's key URL (adoptopenjdk.jfrog.io) now
    # redirects to an HTML page, so the fetched bytes are not a PGP key
    # and the no-id: derivation fails. ansible's get_key_id_from_data
    # hands gpg the bytes on STDIN as filename '-', so its failure reads
    # "Unable to extract key from 'inline data'" and carries the parse's
    # stdout/stderr - never a path, and never only a msg. krikri named
    # its staging tempfile there (a random value where ansible has a
    # constant) and dropped gpg's stderr, which is the whole diagnostic.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "url" => "#{APT_KEY_TEST_BASE}/key.asc"}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Unable to extract key from 'inline data'")
      result["stdout"].as_s.must_equal("")
      result["stdout_lines"].as_a.must_be_empty
      result["stderr"].as_s.must_include("gpg: no valid OpenPGP data found.")
      result["stderr_lines"].as_a.last.as_s.must_equal("gpg: processing message failed: Unknown system error")
    end
    File.delete(state) rescue nil
  end

  it "names the file: path, quoted, when a key-material parse fails on file: (issue #2214)" do
    # The other half of ansible's get_key_id_from_file: with file:
    # material gpg reads that path itself, and the failure names it -
    # still inside the format string's own single quotes.
    key_path = PluginSpecHelper.tmp_path("invalid-key.asc")
    File.write(key_path, FAKE_KEY_BODY)

    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "file" => key_path}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Unable to extract key from '#{key_path}'")
      result["stderr"].as_s.must_include("gpg: no valid OpenPGP data found.")
    end
    File.delete(state) rescue nil
  end

  it "trims whitespace around a url: the way urllib's Request() does (YAML folded url:, issue #1864)" do
    # iancleary.nodejs writes the key url as a YAML folded block
    # (`url: >`), so the module receives it with a trailing newline.
    # ansible's fetch_url passes it through urllib's Request(), whose
    # unwrap() starts with str.strip(), and fetches it normally; curl 8
    # rejects a URL containing any control character ("URL rejected:
    # Malformed input to a URL function"), so krikri failed the task
    # where ansible reported changed (issue #1864).
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "id" => "1278AEBD", "url" => " #{APT_KEY_TEST_BASE}/valid-key.asc\n"}, env: env)

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    end
    File.delete(state) rescue nil
  end

  it "fails a 308 url: with urllib's HTTP Error on a pre-3.11 Python instead of following it like curl" do
    # Real apt_key.py's download_key runs fetch_url through urllib, whose
    # redirect handling on Python <= 3.10 follows only 301/302/303/307 - a
    # 308 falls to the default error handler and the task fails with
    # "Failed to download key at <url>: HTTP Error 308: Permanent
    # Redirect" (confirmed on the azavea.logstash ubuntu 22.04 host, and
    # reproduced here by running ansible's own module_utils.urls
    # open_url with the 3.10 redirect_request code tuple). curl's
    # --location follows 308, so krikri used to download the key and
    # report changed where ansible is fatal, cascading into every later
    # task (issue #427). The apt-key double stands in for the binary the
    # benchmark hosts all still had - without it the find_needed_binaries
    # check fails long before the fetch, on this dev machine.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "url" => "#{APT_KEY_TEST_BASE}/permanent-redirect-308"},
        vars: {"ansible_python_interpreter" => apt_key_fake_python_reporting_version(3, 10)}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to download key at #{APT_KEY_TEST_BASE}/permanent-redirect-308: HTTP Error 308: Permanent Redirect")
    end
    File.delete(state) rescue nil
  end

  it "follows a 308 url: redirect on Python 3.11 and later" do
    # Issue #3104: on 3.11+ urllib registers http_error_308, so ansible's
    # fetch_url follows the hop and the key download succeeds - the same
    # later apt-key failure path the 307 spec reaches, not a download error.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "url" => "#{APT_KEY_TEST_BASE}/permanent-redirect-308"},
        vars: {"ansible_python_interpreter" => apt_key_fake_python_reporting_version(3, 11)}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.wont_include("Failed to download key")
    end
    File.delete(state) rescue nil
  end

  it "still follows a 307 url: redirect, which urllib follows too" do
    # The mirror image of the 308 spec: 307 IS in urllib's followed set
    # (ansible's handler delegates to stdlib's 301/302/303/307), so the
    # key behind the redirect must still download - reaching the same
    # later failure the plain 200 fetch hits, not a download error.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "url" => "#{APT_KEY_TEST_BASE}/temporary-redirect-307"}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.wont_include("Failed to download key")
    end
    File.delete(state) rescue nil
  end

  it "maps a curl timeout (exit 28) to Ansible's urllib timed-out message" do
    # A real unroutable URL takes 10s to time out under the plugin's curl
    # timeout args, so a fake curl fronted on PATH (same mechanism as the
    # apt-key double above) stands in: exit 28 with a stderr line and no -w
    # output, like a transfer that died before it ever connected. Real
    # ansible's message for a connect that never completed is urllib's bare
    # "<urlopen error timed out>" - no errno prefix and none of curl's own
    # stderr, which krikri used to leak with a trailing newline. A stall
    # AFTER the connection is the other branch; see the ssl read timeout
    # case below.
    shim_dir = PluginSpecHelper.tmp_path("curl-timeout-shim")
    Dir.mkdir(shim_dir)
    fake_curl = File.join(shim_dir, "curl")
    File.write(fake_curl, <<-'SH')
      #!/bin/bash
      echo 'curl: (28) Failed to connect to keyserver.example.com port 443 after 10000 ms: Connection timed out' >&2
      exit 28
      SH
    File.chmod(fake_curl, 0o755)
    File.write(File.join(shim_dir, "apt-key"), APT_KEY_SHIM)
    File.chmod(File.join(shim_dir, "apt-key"), 0o755)
    state = PluginSpecHelper.tmp_path("apt-key-state")
    result = PluginSpecHelper.run("apt_key", {"state" => "present", "url" => "https://keyserver.example.com/key.gpg"},
      env: apt_key_shim_env(shim_dir, state))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to download key at https://keyserver.example.com/key.gpg: Request failed: <urlopen error timed out>")
  end

  it "words a key server that connected and then stalled as urlopen's ssl read timeout" do
    # Issue #2375: fetch_url's 10s timeout is per socket operation, so a peer
    # that accepted and then sent nothing times out on the READ - an OSError
    # for urllib, which urls.py words "Connection failure: <str(ex)>" with the
    # ssl socket's own "The read operation timed out" (live-verified against
    # ansible-core 2.21.6). curl reports this and a connect timeout alike as
    # exit 28, so the -w line's CONNECT_TIME is what tells them apart.
    shim_dir = PluginSpecHelper.tmp_path("curl-read-timeout-shim")
    Dir.mkdir(shim_dir)
    fake_curl = File.join(shim_dir, "curl")
    File.write(fake_curl, <<-'SH')
      #!/bin/bash
      echo '000 0.012345'
      echo 'curl: (28) Operation too slow. Less than 1 bytes/sec transferred the last 10 seconds' >&2
      exit 28
      SH
    File.chmod(fake_curl, 0o755)
    File.write(File.join(shim_dir, "apt-key"), APT_KEY_SHIM)
    File.chmod(File.join(shim_dir, "apt-key"), 0o755)
    state = PluginSpecHelper.tmp_path("apt-key-state2")
    result = PluginSpecHelper.run("apt_key", {"state" => "present", "url" => "https://keyserver.example.com/key.gpg"},
      env: apt_key_shim_env(shim_dir, state))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to download key at https://keyserver.example.com/key.gpg: Connection failure: The read operation timed out")
  end

  it "reports a TLS handshake reset (curl exit 35) through urllib's Request failed wording (issue #3032)" do
    # webarchitect609.skype's "Add GPG key." hit a key server that reset the
    # TLS handshake: real apt_key's fetch_url catches urllib's URLError and
    # reports "Request failed: <urlopen error [Errno 104] Connection reset by
    # peer>", where krikri fell through to the unknown-error catch-all
    # leaking curl's "(35) Recv failure: Connection reset by peer". Curl 35
    # can also be a handshake EOF whose text embeds the target python's
    # _ssl.c line, so the failed fetch is re-run under the pinned interpreter.
    shim_dir = PluginSpecHelper.tmp_path("curl-tls-reset-shim")
    Dir.mkdir(shim_dir)
    fake_curl = File.join(shim_dir, "curl")
    File.write(fake_curl, <<-'SH')
      #!/bin/bash
      echo 'curl: (35) Recv failure: Connection reset by peer' >&2
      exit 35
      SH
    File.chmod(fake_curl, 0o755)
    fake_python = File.join(shim_dir, "python3")
    File.write(fake_python, <<-'SH')
      #!/bin/bash
      echo '<urlopen error [Errno 104] Connection reset by peer>'
      exit 0
      SH
    File.chmod(fake_python, 0o755)
    File.write(File.join(shim_dir, "apt-key"), APT_KEY_SHIM)
    File.chmod(File.join(shim_dir, "apt-key"), 0o755)
    state = PluginSpecHelper.tmp_path("apt-key-state")
    result = PluginSpecHelper.run("apt_key", {"state" => "present", "url" => "https://repo.skype.com/data/SKYPE-GPG-KEY"},
      vars: {"ansible_python_interpreter" => fake_python},
      env: apt_key_shim_env(shim_dir, state))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to download key at https://repo.skype.com/data/SKYPE-GPG-KEY: Request failed: <urlopen error [Errno 104] Connection reset by peer>")
  end

  it "reports a TLS rejection (curl 60) as the target python's own urlopen error text" do
    # Issue #1186 (racqspace.cert_manager's "Add helm key to apt"):
    # ansible reports fetch_url's URLError branch - "Request failed:
    # <urlopen error [SSL: CERTIFICATE_VERIFY_FAILED] certificate verify
    # failed: unable to get local issuer certificate (_ssl.c:1000)>" on
    # that round's ubuntu host - where krikri leaked curl's own multi-line
    # stderr ("curl: (60) SSL certificate problem: ..."). The trailing
    # (_ssl.c:<line>) is a CPython source line number that varies per
    # interpreter build (the same reason reads (_ssl.c:1147) on round
    # 29902240's rocky host), so the plugin re-runs the failed fetch under
    # the target's python and passes its str() through VERBATIM - the fake
    # python here pins the issue's own 1000, so any rewriting of the text
    # would show.
    shim_dir = PluginSpecHelper.tmp_path("curl-ssl-reject-shim")
    Dir.mkdir(shim_dir)
    fake_curl = File.join(shim_dir, "curl")
    File.write(fake_curl, <<-'SH')
      #!/bin/bash
      echo 'curl: (60) SSL certificate problem: unable to get local issuer certificate' >&2
      exit 60
      SH
    File.chmod(fake_curl, 0o755)
    fake_python = File.join(shim_dir, "python3")
    File.write(fake_python, <<-'SH')
      #!/bin/bash
      echo '<urlopen error [SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed: unable to get local issuer certificate (_ssl.c:1000)>'
      exit 0
      SH
    File.chmod(fake_python, 0o755)
    File.write(File.join(shim_dir, "apt-key"), APT_KEY_SHIM)
    File.chmod(File.join(shim_dir, "apt-key"), 0o755)
    state = PluginSpecHelper.tmp_path("apt-key-state")
    # The doubles ride on the CHILD's PATH only (apt_key_shim_env): a
    # process-wide PATH would put the fake curl/python3 in front of every
    # concurrently running spec's plugin and flip its fetch (the same
    # leak issue #1190 fixed for the apt-key double).
    result = PluginSpecHelper.run("apt_key", {"state" => "present", "url" => "https://baltocdn.com/helm/signing.asc"},
      vars: {"ansible_python_interpreter" => fake_python},
      env: apt_key_shim_env(shim_dir, state))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to download key at https://baltocdn.com/helm/signing.asc: Request failed: <urlopen error [SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed: unable to get local issuer certificate (_ssl.c:1000)>")
  end

  it "rebuilds the TLS rejection from curl's own reason when no target python can word it" do
    # The verbatim pass-through above needs a live target python; when
    # none can answer (its probe ran but raised no urlopen error - the
    # fake python exits 1 here), the message is rebuilt from curl's
    # "SSL certificate problem: <reason>" line - libcrypto's
    # X509_verify_cert_error_string, word for word the <reason> CPython
    # prints - under the wrapper and the pinned (_ssl.c:1147) line number
    # http_download.cr already uses for want of a live interpreter,
    # instead of leaking curl's stderr wording.
    shim_dir = PluginSpecHelper.tmp_path("curl-ssl-fallback-shim")
    Dir.mkdir(shim_dir)
    fake_curl = File.join(shim_dir, "curl")
    File.write(fake_curl, <<-'SH')
      #!/bin/bash
      echo 'curl: (60) SSL certificate problem: unable to get local issuer certificate' >&2
      exit 60
      SH
    File.chmod(fake_curl, 0o755)
    fake_python = File.join(shim_dir, "python3")
    File.write(fake_python, <<-'SH')
      #!/bin/bash
      exit 1
      SH
    File.chmod(fake_python, 0o755)
    File.write(File.join(shim_dir, "apt-key"), APT_KEY_SHIM)
    File.chmod(File.join(shim_dir, "apt-key"), 0o755)
    state = PluginSpecHelper.tmp_path("apt-key-state")
    result = PluginSpecHelper.run("apt_key", {"state" => "present", "url" => "https://baltocdn.com/helm/signing.asc"},
      vars: {"ansible_python_interpreter" => fake_python},
      env: apt_key_shim_env(shim_dir, state))

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to download key at https://baltocdn.com/helm/signing.asc: Request failed: <urlopen error [SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed: unable to get local issuer certificate (_ssl.c:1147)>")
  end

  it "attempts a real keyserver fetch (and fails cleanly, not a crash) when id: is given but not yet present" do
    # This dev machine has no real apt-key binary or network access for
    # a real fetch, so this only confirms the plugin reaches and
    # attempts the keyserver: command path (rather than skipping it or
    # crashing) - fails with a clear "Error fetching key" message
    # instead of an unhandled exception either way. The pre-add listing
    # (Ansible's all_keys, added with the round 83166 fix) runs
    # against the apt-key double; its --recv path is left failing.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "keyserver" => "keyserver.ubuntu.com", "id" => FAKE_KEY_ID}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("Error fetching key")
    end
    File.delete(state) rescue nil
  end

  it "reports a keyserver fetch failure in Ansible's import_key fail_json shape (issue #833)" do
    # webarchitect609.dropbox round 29896430: the divergence was the
    # failure result's SHAPE. Real import_key's msg carries the
    # KEYSERVER NAME - never the child's stderr, which krikri used to
    # append - and its fail_json rides out the whole run_command context
    # (cmd with the resolved binary path, forced_environment, rc,
    # stdout/stderr and the _lines splits), so the fatal dump carries
    # them all. The shim's fixed output pins each key's value.
    state = apt_key_spec_state_file
    attempts = File.tempname(".krikri-spec-aptkey-attempts")
    with_apt_key_shim_body(APT_KEY_RECV_FAIL_SHIM, state) do |shim_path, env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "keyserver" => "pool.sks-keyservers.net", "id" => FAKE_KEY_ID},
        env: env.merge({"KRIKRI_APT_KEY_ATTEMPTS" => attempts}))

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Error fetching key #{FAKE_KEY_ID} from keyserver: pool.sks-keyservers.net")
      result["msg"].as_s.wont_include("apt-key is deprecated")
      result["cmd"].as_s.must_equal("#{shim_path} adv --no-tty --keyserver pool.sks-keyservers.net --recv #{FAKE_KEY_ID}")
      result["rc"].as_i.must_equal(2)
      result["stdout"].as_s.must_equal("Executing: /tmp/apt-key-gpghome.wxdEHDAZLE/gpg.1.sh --no-tty --keyserver pool.sks-keyservers.net --recv 1C61A2656FB57B7E4DE0F4C1FC918B335044912E\n")
      result["stdout_lines"].as_a.must_equal(["Executing: /tmp/apt-key-gpghome.wxdEHDAZLE/gpg.1.sh --no-tty --keyserver pool.sks-keyservers.net --recv 1C61A2656FB57B7E4DE0F4C1FC918B335044912E"])
      result["stderr"].as_s.must_equal("Warning: apt-key is deprecated. Manage keyring files in trusted.gpg.d instead (see apt-key(8)).\ngpg: keyserver receive failed: Server indicated a failure\n")
      result["stderr_lines"].as_a.must_equal(["Warning: apt-key is deprecated. Manage keyring files in trusted.gpg.d instead (see apt-key(8)).", "gpg: keyserver receive failed: Server indicated a failure"])
      forced = result["forced_environment"].as_h
      forced.size.must_equal(4)
      %w[LANG LC_ALL LC_MESSAGES LANGUAGE].each do |key|
        forced[key].as_s.must_equal(forced["LANG"].as_s)
      end
      forced["LANG"].as_s.must_match(/\A(C\.utf8|C\.UTF-8|en_US\.utf8|en_US\.UTF-8|C|POSIX)\z/)
      # import_key's `for retry in range(5)` - five recv attempts before
      # the failure surfaces, not one.
      File.read(attempts).lines.size.must_equal(5)
    end
    File.delete(state) rescue nil
    File.delete(attempts) rescue nil
  end

  it "passes the keyserver child's stdout through verbatim, random apt-key gpg home included (issue #998)" do
    # stancel.nginx_install round 1794130429: the round's ansible-vs-
    # krikri diff was the gpg home apt-key names in its "Executing:"
    # line, which `mktemp -d /tmp/apt-key-gpghome.XXXXXXXXXX` makes
    # different on every invocation - real ansible differs against
    # itself there in exactly the same field, so nothing on krikri's
    # side can match it. What must hold is the property that makes it
    # unmatchable rather than a gap: import_key hands run_command's
    # stdout/stderr to fail_json untouched, so the plugin passes the
    # child's bytes through as its own (no normalising, stripping or
    # masking of temp paths), and a role that registers the result sees
    # exactly what ansible would have put there.
    state = apt_key_spec_state_file
    home_file = File.tempname(".krikri-spec-aptkey-homedir")
    with_apt_key_shim_body(APT_KEY_RECV_RANDOM_HOME_SHIM, state) do |_shim_path, env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "keyserver" => "pool.sks-keyservers.net", "id" => FAKE_KEY_ID},
        env: env.merge({"KRIKRI_APT_KEY_HOMEDIR" => home_file}))

      home = File.read(home_file).strip
      home.must_match(%r{\A/tmp/apt-key-gpghome\.[A-Za-z0-9]{10}\z})
      executing = "Executing: #{home}/gpg.1.sh --no-tty --keyserver pool.sks-keyservers.net --recv #{FAKE_KEY_ID}"
      result["failed"].as_bool.must_equal(true)
      result["stdout"].as_s.must_equal("#{executing}\n")
      result["stdout_lines"].as_a.must_equal([executing])
      # The path belongs to the child's stream only: import_key's msg
      # carries the keyserver name and never any of the child's output.
      result["msg"].as_s.must_equal("Error fetching key #{FAKE_KEY_ID} from keyserver: pool.sks-keyservers.net")
      result["msg"].as_s.wont_include("apt-key-gpghome")
    end
    File.delete(state) rescue nil
    File.delete(home_file) rescue nil
  end

  it "requires no key material when keyserver: + id: are given (url/data/file are alternatives, not prerequisites)" do
    # Regression: the round 83166 rework of #add_key initially required
    # url:/data:/file: even on the keyserver: path, breaking
    # keyserver+id (Ansible's --recv needs neither). The double
    # fails --recv, so reaching "Error fetching key" proves the flow
    # got past the material check instead of failing earlier.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "keyserver" => "keyserver.ubuntu.com", "id" => FAKE_KEY_ID}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("Error fetching key")
    end
    File.delete(state) rescue nil
  end

  it "adds data: key material end to end and converges (changed on first run, unchanged on the second)" do
    # Round 83166 flow: with no id:, the key id is derived from the
    # material itself (gpg --with-colons), checked against the listing,
    # added, and VERIFIED in the listing afterwards. The fixture key's
    # id is E07A3F141278AEBD. Also pins the idempotency result: a key
    # already present must report changed: false (the rework initially
    # lost that and reported changed: true on every run).
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "data" => VALID_KEY_ASC}, env: env)

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)

      result2 = PluginSpecHelper.run("apt_key", {"state" => "present", "data" => VALID_KEY_ASC}, env: env)

      result2["changed"].as_bool.must_equal(false)
      falsey?(result2["failed"]?.try(&.as_bool)).must_equal(true)
    end
    File.delete(state) rescue nil
  end

  it "fails with Ansible's post-add verification message when the add exits 0 but the key never lands in the listing (round 83166, expired key)" do
    # The actual acandid.jenkins failure mode: its key material is an
    # EXPIRED signing key. Derivation from the colon format still
    # yields the id (Ansible's word-based "expired" filter only
    # matches the human-format listing), the add prints OK and exits
    # 0, but the expired key never shows up in the listing - so the
    # task must FAIL here rather than report success. The double's add
    # branch reproduces exactly that quirk (expired validity field 'e'
    # in gpg --with-colons output is not recorded).
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "data" => EXPIRED_KEY_ASC}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("apt-key did not return an error, but failed to add the key (check that the id is correct and *not* a subkey)")
      %w[id short_id fp key_id before after].each { |key| result.as_h.has_key?(key).must_equal(true) }
    end
    File.delete(state) rescue nil
  end

  it "reports shortened before/after when the keyserver add exits 0 but the key never lands (8-char id, issue #1132)" do
    # The actual cowops.debian-mysql shape: pgp.mit.edu flakily answers
    # an --recv with rc 0 but no key (the round's own ansible side hit
    # exactly this - after == before, task failed with the
    # verification message), and with an 8-char id: apt_key.py runs in
    # short_format, so the before/after it reports are the listed ids
    # shortened to their last 8 chars ("EFE21092", not
    # "D94AA3F0EFE21092"). Krikri reported the unshortened 16-char
    # long ids in those arrays - a deterministic output gap that shows
    # up whenever either engine hits the rc-0 side of the keyserver's
    # coin flip. The double answers --recv with rc 0 and never adds.
    state = apt_key_spec_state_file
    File.write(state, "pub  2048R/D94AA3F0EFE21092 2020-01-01\n")
    with_apt_key_shim_body(APT_KEY_RECV_OK_NO_ADD_SHIM, state) do |_shim_path, env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "keyserver" => "pgp.mit.edu", "id" => "5072E1F5"}, env: env)

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("apt-key did not return an error, but failed to add the key (check that the id is correct and *not* a subkey)")
      result["id"].as_s.must_equal("5072E1F5")
      result["short_id"].as_s.must_equal("5072E1F5")
      result["fp"].as_s.must_equal("5072E1F5")
      result["key_id"].as_s.must_equal("5072E1F5")
      result["before"].as_a.map(&.as_s).must_equal(["EFE21092"])
      result["after"].as_a.map(&.as_s).must_equal(["EFE21092"])
    end
    File.delete(state) rescue nil
  end

  it "recognizes a key already present when id: is an 8-char short id (changed: false, no re-add)" do
    # The listing (--keyid-format=long) only ever yields 16-char long ids
    # (or 40-char fingerprints via the colon-format fallback), and an
    # 8-char short id is the last 8 chars of those - so the pre-fix
    # exact-membership check against the raw listing could never match a
    # short id and always re-added (or failed post-add verification).
    # Found live via mrlesmithjr.docker's id: 0EBFCD88 (download.docker.com)
    # and alannix_lw.lacework_agent_ansible_role's id: EE0CC692
    # (keyserver.ubuntu.com): ansible-playbook succeeded on both,
    # krikri failed with the "did not return an error" message even
    # though apt-key add really had added the key.
    state = apt_key_spec_state_file
    File.write(state, "pub  2048R/#{FAKE_KEY_ID} 2020-01-01\n")
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "data" => VALID_KEY_ASC, "id" => "CAFEF00D"}, env: env)

      result["changed"].as_bool.must_equal(false)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      # Real apt_key.py's success shape (live-verified 2.19.11): the r
      # dict [changed, id, short_id, fp, key_id, before] with no msg
      # key - id stays the RAW 8-char id, before is the parsed listing
      # shortened to last-8 ids (short_format, issue #1132: ansible's
      # round output showed before/after as ["EFE21092", ...], the
      # last-8 forms, never the 16-char long ids --keyid-format=long
      # prints).
      result["id"].as_s.must_equal("CAFEF00D")
      result["short_id"].as_s.must_equal("CAFEF00D")
      result["fp"].as_s.must_equal("CAFEF00D")
      result["key_id"].as_s.must_equal("CAFEF00D")
      result["before"].as_a.map(&.as_s).must_equal(["CAFEF00D"])
      result.as_h.keys.must_equal(["changed", "id", "short_id", "fp", "key_id", "before"])
    end
    File.delete(state) rescue nil
  end

  it "passes post-add verification when a key is added via an 8-char short id" do
    # The exact mrlesmithjr.docker / lacework failure shape: a real,
    # successful add followed by a re-list that must match the id: that
    # was given as its 8-char short form (1278AEBD is the fixture key's
    # own E07A3F141278AEBD shortened). Pre-fix this failed with the
    # post-add verification message because the listing's 16-char id
    # can never equal an 8-char one.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key", {"state" => "present", "data" => VALID_KEY_ASC, "id" => "1278AEBD"}, env: env)

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      # Real apt_key.py's success shape (live-verified 2.19.11): the r
      # dict [changed, id, short_id, fp, key_id, before, after] with no
      # msg key - after present because an add ran, shortened to its
      # last-8 form like before (issue #1132).
      result["id"].as_s.must_equal("1278AEBD")
      result["short_id"].as_s.must_equal("1278AEBD")
      result["before"].as_a.must_be_empty
      result["after"].as_a.map(&.as_s).must_equal(["1278AEBD"])
      result.as_h.keys.must_equal(["changed", "id", "short_id", "fp", "key_id", "before", "after"])
    end
    File.delete(state) rescue nil
  end

  it "check mode: reports changed without fetching from the keyserver (cowops.debian-mysql, issue #1146)" do
    # apt_key.py supports check mode fully and gates its whole add path
    # on `if not module.check_mode` AFTER the membership decision: a
    # check-mode run still resolves the id and lists the keyring, but
    # the keyserver fetch, the apt-key add, the missing-material failure
    # and the post-add verification never run - the task exits
    # changed=true with no `after`. Krikri used to run the real fetch in
    # check mode, so a dead keyserver (the role's pgp.mit.edu) turned a
    # check-mode run fatal where ansible-playbook reported changed. The
    # double exits 1 on --recv, so a success result here proves no
    # fetch ran.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key",
        {"state" => "present", "keyserver" => "keyserver.ubuntu.com", "id" => FAKE_KEY_ID, "_ansible_check_mode" => "true"}, env: env)

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      # apt_key.py's check-mode r dict: [changed, id, short_id, fp,
      # key_id, before] - after is only set once an add really ran.
      result.as_h.keys.must_equal(["changed", "id", "short_id", "fp", "key_id", "before"])
      File.exists?(state).must_equal(false)
    end
    File.delete(state) rescue nil
  end

  it "check mode: reports changed for state: absent without deleting the key" do
    # Same gate on the remove path: changed=true when the key is listed,
    # but `apt-key del` (and its after re-list) are skipped in check
    # mode. The double exits 1 on del, so a success result here proves
    # the del never ran.
    state = apt_key_spec_state_file
    File.write(state, "pub  2048R/#{FAKE_KEY_ID} 2020-01-01\n")
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key",
        {"state" => "absent", "id" => FAKE_KEY_ID, "_ansible_check_mode" => "true"}, env: env)

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result.as_h.keys.must_equal(["changed", "id", "short_id", "fp", "key_id", "before"])
      File.read(state).must_equal("pub  2048R/#{FAKE_KEY_ID} 2020-01-01\n")
    end
    File.delete(state) rescue nil
  end

  it "check mode: reports changed without running apt-key add when material is given" do
    # With data: and no id:, ansible's check-mode run still derives the
    # key id from the material (gpg --with-colons is read-only) and
    # lists the keyring, but never runs the add - so the shim's state
    # file (written only by its add branch) must not come into
    # existence.
    state = apt_key_spec_state_file
    with_apt_key_shim(state) do |env|
      result = PluginSpecHelper.run("apt_key",
        {"state" => "present", "data" => VALID_KEY_ASC, "_ansible_check_mode" => "true"}, env: env)

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["id"].as_s.must_equal("E07A3F141278AEBD")
      result.as_h.keys.must_equal(["changed", "id", "short_id", "fp", "key_id", "before"])
      File.exists?(state).must_equal(false)
    end
    File.delete(state) rescue nil
  end
end
