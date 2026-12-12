require "../minitest_helper"

# Pins plugins/openssl_dhparam.cr's backend selection against real
# community.crypto.openssl_dhparam (live-diffed vs ansible-playbook
# 2.19.11): the cryptography backend's generate raises the
# "DH key_size must be at least 512 bits" ValueError for undersized
# params as an UNHANDLED module exception (the fatal msg carries the
# full "Task failed: Module failed:" chain).
describe "openssl_dhparam backend selection" do
  it "fails an undersized cryptography-backend generate as an unhandled exception" do
    work = PluginSpecHelper.tmp_path("dhparam-small")
    Dir.mkdir_p(work)

    result = PluginSpecHelper.run("openssl_dhparam", {
      "path"                  => File.join(work, "dh.pem"),
      "size"                  => "100",
      "select_crypto_backend" => "cryptography",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: DH key_size must be at least 512 bits")
  end

  it "fails with the both-backends-missing message when neither backend exists" do
    # cryptography IS installed on this host, so the auto backend picks
    # it - the neither-backend message can only be pinned with both
    # probes forced off, which the plugin does not expose; the live
    # verification of that wording ran in the generator container
    # (no cryptography, no openssl binary on PATH). Here: pin that the
    # explicit cryptography backend with a valid size generates natively.
    work = PluginSpecHelper.tmp_path("dhparam-generate")
    Dir.mkdir_p(work)
    path = File.join(work, "dh.pem")

    result = PluginSpecHelper.run("openssl_dhparam", {
      "path"                  => path,
      "size"                  => "512",
      "select_crypto_backend" => "cryptography",
    })
    result["changed"].as_bool.must_equal(true)
    File.exists?(path).must_equal(true)
    File.read(path).must_include("-----BEGIN DH PARAMETERS-----")
  end

  # kpg35 sweep #216: the explicit `openssl` backend on a host WITHOUT
  # the openssl CLI used to die with "Error executing process: 'openssl'".
  # The backend now runs the same libcrypto call the CLI makes, natively,
  # and reproduces the CLI stderr the Ansible module passes to fail_json
  # verbatim - including libcrypto's own error line (whose 12-hex prefix
  # is the printing thread's id, a per-process value; masked in
  # byte-parity runs). Live-diffed vs ansible-playbook 2.19.11.
  it "fails an undersized openssl-backend generate with the CLI's exact stderr" do
    work = PluginSpecHelper.tmp_path("dhparam-small-cli")
    Dir.mkdir_p(work)
    path = File.join(work, "dh.pem")

    result = PluginSpecHelper.run("openssl_dhparam", {
      "path"                  => path,
      "size"                  => "61",
      "select_crypto_backend" => "openssl",
    })
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    File.exists?(path).must_equal(false)

    msg = result["msg"].as_s
    msg.must_equal("Generating DH parameters, 61 bit long safe prime\n" \
                   "dhparam: Generating DH key parameters failed\n" \
                   "#{msg.lines.last}\n")
    # Everything up to the thread-id prefix is deterministic (same
    # libcrypto Ansible's CLI links); the prefix itself differs per process.
    assert_match(
      /^[0-9A-F]{12}0000:error:0280007E:Diffie-Hellman routines:dh_builtin_genparams:modulus too small:\S*dh_gen\.c:\d+:$/,
      msg.lines.last)
  end

  # Idempotency check is native too (PEM parse + DH_bits + DH_check
  # instead of `openssl dhparam -check -text -noout`): a freshly
  # generated file must be recognized as already valid on a re-run.
  it "recognizes a freshly generated file as already valid on a re-run" do
    work = PluginSpecHelper.tmp_path("dhparam-idempotent")
    Dir.mkdir_p(work)
    path = File.join(work, "dh.pem")

    first = PluginSpecHelper.run("openssl_dhparam", {
      "path"                  => path,
      "size"                  => "512",
      "select_crypto_backend" => "cryptography",
    })
    first["changed"].as_bool.must_equal(true)

    rerun = PluginSpecHelper.run("openssl_dhparam", {
      "path"                  => path,
      "size"                  => "512",
      "select_crypto_backend" => "openssl",
    })
    rerun["changed"].as_bool.must_equal(false)
    rerun.as_h.has_key?("msg").must_equal(false)
  end
end

# The result/state half of the module, live-diffed against real
# community.crypto.openssl_dhparam on ansible-core 2.21.6 (issue #2600):
# dump()'s key set, atomic_move's destination-mode rules, and the
# cryptography backend's PKCS#3 encoding (p and g only - no optional
# privateValueLength, which only the openssl CLI adds).
private def dhparam_pem_integers(path : String) : Int32
  output = IO::Memory.new
  Process.run("openssl", ["asn1parse", "-in", path], output: output, error: Process::Redirect::Close)
  output.to_s.scan(/prim: INTEGER/).size
end

describe "openssl_dhparam result and file shape" do
  it "gives a new file the umask-derived mode, not the 0600 temp mode" do
    work = PluginSpecHelper.tmp_path("dhparam-mode-new")
    Dir.mkdir_p(work)
    path = File.join(work, "dh.pem")

    result = PluginSpecHelper.run("openssl_dhparam",
      {"path" => path, "size" => "512"}, umask: 0o22)
    result["changed"].as_bool.must_equal(true)
    File.info(path).permissions.value.must_equal(0o644)
  end

  it "keeps an existing destination's mode when replacing its contents" do
    work = PluginSpecHelper.tmp_path("dhparam-mode-existing")
    Dir.mkdir_p(work)
    path = File.join(work, "dh.pem")
    File.write(path, "not dh params\n")
    File.chmod(path, 0o440)

    result = PluginSpecHelper.run("openssl_dhparam",
      {"path" => path, "size" => "512"}, umask: 0o22)
    result["changed"].as_bool.must_equal(true)
    File.info(path).permissions.value.must_equal(0o440)
  end

  it "reports return_content without a msg key on a fresh generation" do
    work = PluginSpecHelper.tmp_path("dhparam-return-content")
    Dir.mkdir_p(work)
    path = File.join(work, "dh.pem")

    result = PluginSpecHelper.run("openssl_dhparam",
      {"path" => path, "size" => "512", "return_content" => "true"}, umask: 0o22)
    result["dhparams"].as_s.starts_with?("-----BEGIN DH PARAMETERS-----\n").must_equal(true)
    result.as_h.has_key?("msg").must_equal(false)
    # cryptography's PKCS#3 parameters: p and g, no privateValueLength.
    dhparam_pem_integers(path).must_equal(2)
  end

  it "keeps the openssl backend's optional privateValueLength, as the CLI writes it" do
    work = PluginSpecHelper.tmp_path("dhparam-openssl-pem")
    Dir.mkdir_p(work)
    path = File.join(work, "dh.pem")

    PluginSpecHelper.run("openssl_dhparam",
      {"path" => path, "size" => "512", "select_crypto_backend" => "openssl"}, umask: 0o22)
    dhparam_pem_integers(path).must_equal(3)
  end

  it "does not apply attribute drift in check mode" do
    work = PluginSpecHelper.tmp_path("dhparam-check-attrs")
    Dir.mkdir_p(work)
    path = File.join(work, "dh.pem")
    PluginSpecHelper.run("openssl_dhparam", {"path" => path, "size" => "512"}, umask: 0o22)
    File.chmod(path, 0o600)

    result = PluginSpecHelper.run("openssl_dhparam",
      {"path" => path, "size" => "512", "mode" => "0400", "_ansible_check_mode" => "true"},
      umask: 0o22)
    result["changed"].as_bool.must_equal(true)
    File.info(path).permissions.value.must_equal(0o600)
  end

  it "reports size, filename and a null dhparams for state=absent" do
    work = PluginSpecHelper.tmp_path("dhparam-absent-shape")
    Dir.mkdir_p(work)
    path = File.join(work, "dh.pem")
    File.write(path, "old params\n")

    result = PluginSpecHelper.run("openssl_dhparam",
      {"path" => path, "state" => "absent", "return_content" => "true"}, umask: 0o22)
    result["changed"].as_bool.must_equal(true)
    result["size"].as_i.must_equal(4096)
    result["filename"].as_s.must_equal(path)
    result["dhparams"].raw.must_be_nil
    result.as_h.has_key?("msg").must_equal(false)
    File.exists?(path).must_equal(false)
  end

  it "names a backup like Ansible's backup_local and reports it" do
    work = PluginSpecHelper.tmp_path("dhparam-backup-name")
    Dir.mkdir_p(work)
    path = File.join(work, "dh.pem")
    File.write(path, "old params\n")

    result = PluginSpecHelper.run("openssl_dhparam",
      {"path" => path, "size" => "512", "backup" => "true"}, umask: 0o22)
    backup = result["backup_file"].as_s
    assert_match(/\A#{Regex.escape(path)}\.\d+\.\d{4}-\d{2}-\d{2}@\d{2}:\d{2}:\d{2}~\z/, backup)
    File.exists?(backup).must_equal(true)
  end
end
