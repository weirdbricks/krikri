require "../minitest_helper"
require "../../src/krikri/ssh_manager"
require "../../src/krikri/ssm_transport"
require "../../src/krikri/connection_settings"

# A shell that answers the transport's markers without a network or pty:
# the prep line gets its sentinel, and a command line gets one fixed
# stdout/exit-code/end-marker sequence.
class FakeSsmShellSession
  include Krikri::SsmRegistry::SessionHandle

  getter writes = [] of String
  getter command_seen = Channel(String).new(8)
  property gate : Channel(Nil)?

  @outputs = Channel(KrikriAwsSsm::Output?).new(32)
  @closed = false
  @pending_markers : Array(String)? = nil
  property close_reason_value : KrikriAwsSsm::CloseReason? = nil
  getter resume_calls = 0

  def write(bytes : Bytes) : Nil
    write(String.new(bytes))
  end

  def write(text : String) : Nil
    @writes << text
    text.each_line do |raw_line|
      handle(raw_line.chomp)
    end
  end

  def write_raw(bytes : Bytes) : Nil
    write(bytes)
  end

  def read? : KrikriAwsSsm::Output?
    @outputs.receive?
  end

  def closed? : Bool
    @closed
  end

  def close_reason : KrikriAwsSsm::CloseReason?
    @close_reason_value
  end

  def drop_network : Nil
    @close_reason_value = KrikriAwsSsm::CloseReason::NetworkLost
    @closed = true
  end

  def error : Exception?
    nil
  end

  def exit_code : Int32?
    nil
  end

  def terminate : Nil
    @closed = true
    @outputs.close
  end

  def resume : Nil
    @resume_calls += 1
    @closed = false
    @close_reason_value = nil
  end

  private def emit(text : String) : Nil
    @outputs.send(KrikriAwsSsm::Output.new(KrikriAwsSsm::Stream::Stdout, text.to_slice)) unless @closed
  end

  private def handle(line : String) : Nil
    if line.includes?("stty -echo")
      if first = line.scan(/KRIKRI-SSM-[0-9a-f]+-/).first?
        emit(first[0] + "KRIKRI\n")
      end
      return
    end

    if ready = line.scan(/KRIKRI-SSM-READY-[0-9a-f]+-/).first?
      markers = line.scan(/KRIKRI-SSM-(?:BEGIN|END)-[0-9a-f]+/).map(&.[0])
      @pending_markers = markers.size >= 2 ? markers : nil
      emit(ready[0] + "READY\n")
      return
    end

    # The base64 payload follows the bootstrap command line; emit the
    # fixed result on its first line, then go back to ignoring input.
    if pending = @pending_markers
      @pending_markers = nil
      emit("\n#{pending[0]}\n")
      emit("hello\n")
      emit("\n0\n")
      emit("#{pending[1]}\n")
      return
    end

    markers = line.scan(/KRIKRI-SSM-(?:BEGIN|END)-[0-9a-f]+/).map(&.[0])
    return unless markers.size >= 2
    start = markers[0]
    finish = markers[1]
    @command_seen.send(line)
    if gate = @gate
      gate.receive
    end
    emit("\n#{start}\n")
    emit("hello\n")
    emit("\n0\n")
    emit("#{finish}\n")
  end
end

private def ssm_test_connection(settings : Krikri::SsmSettings) : Krikri::ConnectionSettings
  Krikri::ConnectionSettings.new(
    settings.target, "ssm-user", nil, nil, nil,
    [] of String, [] of String,
    host_name: "web1", connection_type: "aws_ssm", ssm: settings
  )
end

private def install_fake_ssm_session : FakeSsmShellSession
  fake = FakeSsmShellSession.new
  Krikri::SsmRegistry.session_factory =
    ->(_settings : Krikri::SsmSettings) : Krikri::SsmRegistry::SessionHandle { fake }
  fake
end

describe Krikri::SsmTransport do
  serial!

  before_each do
    Krikri::SsmRegistry.close_all
    Krikri::SsmRegistry.session_factory = nil
  end

  after_each do
    Krikri::SsmRegistry.close_all
    Krikri::SsmRegistry.session_factory = nil
  end

  describe ".wrapped_base64_size" do
    it "matches the exact newline-wrapped size the streaming writer emits" do
      Krikri::SsmTransport.wrapped_base64_size(0_i64).must_equal(0_i64)
      Krikri::SsmTransport.wrapped_base64_size(1_i64).must_equal(5_i64) # 4 chars + newline
      Krikri::SsmTransport.wrapped_base64_size(2250_i64).must_equal(3001_i64)
      Krikri::SsmTransport.wrapped_base64_size(2251_i64).must_equal(3001_i64 + 5_i64)
      # A 40MB source: 4/3 base64 expansion plus one newline per 3000 chars.
      size = 40_i64 * 1024 * 1024
      encoded = 4_i64 * ((size + 2) // 3)
      expected = encoded + (encoded + 2999) // 3000
      Krikri::SsmTransport.wrapped_base64_size(size).must_equal(expected)
    end
  end

  describe ".parse_exec_output" do
    it "discards the banner, strips CRs and splits stdout from the exit code" do
      raw = "welcome banner\r\n" \
            "\nBEGIN-MARK\r\n" \
            "hello\r\n" \
            "\r\n" \
            "0\r\n" \
            "END-MARK\r\n"
      parsed = Krikri::SsmTransport.parse_exec_output(raw, "warn\r\n", "BEGIN-MARK", "END-MARK") ||
               raise "expected the markers to parse"
      parsed[:exit_code].must_equal(0)
      parsed[:stdout].must_equal("hello\n")
      parsed[:stderr].must_equal("warn\n")
    end

    it "keeps a nonzero exit code and output without a trailing newline" do
      raw = "BEGIN-MARK\nboom\n42\nEND-MARK\n"
      parsed = Krikri::SsmTransport.parse_exec_output(raw, "", "BEGIN-MARK", "END-MARK") ||
               raise "expected the markers to parse"
      parsed[:exit_code].must_equal(42)
      parsed[:stdout].must_equal("boom")
    end

    it "returns nil when either marker is missing" do
      Krikri::SsmTransport.parse_exec_output("BEGIN-MARK\nhi\n\n0\n", "", "BEGIN-MARK", "END-MARK").must_be_nil
      Krikri::SsmTransport.parse_exec_output("hi\n\n0\n", "", "BEGIN-MARK", "END-MARK").must_be_nil
    end
  end

  it "runs a command through the registry's session" do
    fake = install_fake_ssm_session
    conn = ssm_test_connection(Krikri::SsmSettings.new("i-0123456789"))

    result = Krikri::SsmTransport.exec(conn, "echo hi", 10)

    result[:exit_code].must_equal(0)
    result[:stdout].must_equal("hello\n")
    result[:stderr].must_equal("")
    fake.closed?.must_equal(false)
  end

  it "resumes an idle session after a network drop instead of reopening" do
    fake = install_fake_ssm_session
    conn = ssm_test_connection(Krikri::SsmSettings.new("i-0123456789"))

    Krikri::SsmTransport.exec(conn, "echo hi", 10)
    fake.drop_network
    result = Krikri::SsmTransport.exec(conn, "echo hi", 10)

    result[:exit_code].must_equal(0)
    fake.resume_calls.must_equal(1)
    fake.closed?.must_equal(false)
  end

  it "waits for the bootstrap ready marker before streaming a base64 payload" do
    fake = install_fake_ssm_session
    conn = ssm_test_connection(Krikri::SsmSettings.new("i-0123456789"))
    script = "echo hi\n" + ("x" * 50_000)

    result = Krikri::SsmTransport.exec_script(conn, script, 10)

    result[:exit_code].must_equal(0)
    command_index = fake.writes.index(&.includes?("head -c")) || raise "missing bootstrap command"
    command_line = fake.writes[command_index]
    command_line.must_include("KRIKRI-SSM-READY-")
    assert fake.writes.size > command_index + 1
    fake.writes[(command_index + 1)..].each do |payload|
      payload.each_line do |line|
        assert line.bytesize <= Krikri::SsmTransport::BASE64_LINE_BYTES + 1
      end
    end
  end

  it "sends the target's shell history away before it types anything" do
    fake = install_fake_ssm_session
    conn = ssm_test_connection(Krikri::SsmSettings.new("i-0123456789"))

    result = Krikri::SsmTransport.exec(conn, "echo hi", 10)

    result[:exit_code].must_equal(0)
    prepared = fake.writes.find(&.includes?("stty -echo")) || raise "missing prep line"
    prepared.starts_with?("HISTFILE=/dev/null; ").must_equal(true)
  end

  it "routes a quote-heavy command through the bootstrap instead of the pty line" do
    fake = install_fake_ssm_session
    conn = ssm_test_connection(Krikri::SsmSettings.new("i-0123456789"))
    command = "echo " + ("'" * 1_200)

    result = Krikri::SsmTransport.exec(conn, command, 10)

    result[:exit_code].must_equal(0)
    command_line = fake.writes.find(&.includes?("head -c")) || raise "missing bootstrap command"
    command_line.wont_include(command)
  end

  it "serializes two concurrent operations on one session" do
    fake = install_fake_ssm_session
    gate = Channel(Nil).new(1)
    fake.gate = gate
    conn = ssm_test_connection(Krikri::SsmSettings.new("i-0123456789"))
    results = Channel(Krikri::SsmTransport::Result).new(2)

    spawn { results.send(Krikri::SsmTransport.exec(conn, "echo one", 10)) }
    fake.command_seen.receive

    spawn { results.send(Krikri::SsmTransport.exec(conn, "echo two", 10)) }
    # B must be waiting on the per-session lock, not interleaving markers.
    select
    when fake.command_seen.receive
      raise "the second operation wrote to the session while the first was in flight"
    when timeout(250.milliseconds)
    end

    gate.send(nil)
    first = results.receive
    first[:exit_code].must_equal(0)
    fake.command_seen.receive
    gate.send(nil)
    second = results.receive
    second[:exit_code].must_equal(0)
  end

  it "refuses a Windows-flavoured target before opening a session" do
    conn = ssm_test_connection(Krikri::SsmSettings.new("i-0123456789", shell_type: "powershell"))

    result = Krikri::SsmTransport.exec(conn, "echo hi", 10)

    result[:exit_code].must_equal(255)
    result[:stderr].must_equal(Krikri::SsmSettings::WINDOWS_UNSUPPORTED_MESSAGE)
  end

  describe ".compress_for_upload" do
    it "gzip-compresses a multi-MB source into a complete, readable stream" do
      source_path = PluginSpecHelper.tmp_path("ssm-upload-source.bin")
      File.open(source_path, "wb") do |file|
        3.times { file.write(Random::Secure.random_bytes(1_048_576)) }
      end
      # The target's probe reports xz first, but the pinned xz shard
      # truncates multi-megabyte streams (its close can stop before the
      # footer, and the target's `xz -dc` then exits 1), so the uploader
      # must pick gzip. Reading the whole stream back proves the footer
      # and every block are there.
      capabilities = Krikri::SsmTransport::TransferCapabilities.new("xz", true)

      source = Krikri::SsmTransport.compress_for_upload(source_path, capabilities)
      begin
        source.decoder.must_equal("gzip")
        decompressed = 0_i64
        File.open(source.path, "rb") do |input|
          Compress::Gzip::Reader.open(input) do |reader|
            buffer = Bytes.new(65_536)
            while (count = reader.read(buffer)) > 0
              decompressed += count
            end
          end
        end
        decompressed.must_equal(3_i64 * 1_048_576)
      ensure
        source.cleanup.call
      end
    end

    it "streams the raw file when the target has no decompressor" do
      source_path = PluginSpecHelper.tmp_path("ssm-upload-raw.bin")
      File.write(source_path, "hello")

      source = Krikri::SsmTransport.compress_for_upload(
        source_path, Krikri::SsmTransport::TransferCapabilities.new("raw", false))

      source.decoder.must_equal("raw")
      source.path.must_equal(source_path)
    end
  end
end

describe "Krikri::SSHManager (ssm transport delegation)" do
  serial!

  before_each do
    Krikri::SsmRegistry.close_all
    Krikri::SsmRegistry.session_factory = nil
  end

  after_each do
    Krikri::SsmRegistry.close_all
    Krikri::SsmRegistry.session_factory = nil
  end

  it "delegates exec to the SSM transport when the connection is SSM" do
    install_fake_ssm_session
    conn = ssm_test_connection(Krikri::SsmSettings.new("i-0123456789"))

    result = Krikri::SSHManager.exec("i-0123456789", "ssm-user", "echo hi", connection: conn)

    result[:exit_code].must_equal(0)
    result[:stdout].must_equal("hello\n")
  end
end

private def old_per_line_stream(path : String) : String
  String.build do |io|
    File.open(path, "rb") do |input|
      buffer = Bytes.new(Krikri::SsmTransport::RAW_CHUNK_BYTES)
      while (count = input.read_greedy(buffer)) > 0
        io << Base64.strict_encode(buffer[0, count]) << '\n'
      end
    end
  end
end

describe "Krikri::SsmTransport frames, batching and compression" do
  serial!

  it "uses large frames by default and the shard defaults with KRIKRI_SSM_LEGACY_FRAMES=1" do
    settings = Krikri::SsmSettings.new("i-0123456789")
    previous = ENV[Krikri::SsmTransport::LEGACY_FRAMES_ENV]?
    begin
      ENV.delete(Krikri::SsmTransport::LEGACY_FRAMES_ENV)
      tuned = Krikri::SsmTransport.shard_settings(settings)
      tuned.chunk_size.must_equal(16_384)
      tuned.send_window_bytes.must_equal(262_144_i64)
      tuned.retransmit_on_deadline?.must_equal(true)
      tuned.min_retransmission_timeout.must_equal(10.milliseconds)

      ENV[Krikri::SsmTransport::LEGACY_FRAMES_ENV] = "1"
      legacy = Krikri::SsmTransport.shard_settings(settings)
      defaults = KrikriAwsSsm::Settings.new(target: "i-0123456789")
      legacy.chunk_size.must_equal(defaults.chunk_size)
      legacy.send_window_bytes.must_equal(defaults.send_window_bytes)
      legacy.retransmit_on_deadline?.must_equal(false)
      legacy.min_retransmission_timeout.must_equal(defaults.min_retransmission_timeout)
    ensure
      if previous
        ENV[Krikri::SsmTransport::LEGACY_FRAMES_ENV] = previous
      else
        ENV.delete(Krikri::SsmTransport::LEGACY_FRAMES_ENV)
      end
    end
  end

  it "parses the probe with and without zstd" do
    ok = ->(out : String) { {exit_code: 0, stdout: out, stderr: ""} }
    caps = Krikri::SsmTransport.parse_capabilities(ok.call("xz gzip zstd\n"))
    {caps.decoder, caps.gzip, caps.zstd}.must_equal({"xz", true, true})
    caps = Krikri::SsmTransport.parse_capabilities(ok.call("gzip gzip no\n"))
    {caps.decoder, caps.gzip, caps.zstd}.must_equal({"gzip", true, false})
    # an older two-field probe answer stays valid
    caps = Krikri::SsmTransport.parse_capabilities(ok.call("gzip gzip\n"))
    {caps.decoder, caps.gzip, caps.zstd}.must_equal({"gzip", true, false})
    caps = Krikri::SsmTransport.parse_capabilities(ok.call("raw no zstd\n"))
    {caps.decoder, caps.gzip, caps.zstd}.must_equal({"raw", false, true})
    caps = Krikri::SsmTransport.parse_capabilities({exit_code: 1, stdout: "", stderr: ""})
    {caps.decoder, caps.gzip, caps.zstd}.must_equal({"raw", false, false})
    assert Krikri::SsmTransport::PROBE_COMMAND.includes?("command -v zstd")
  end

  it "selects the upload compressor from target and local zstd" do
    local_zstd = Process.find_executable("zstd")
    source_path = PluginSpecHelper.tmp_path("ssm-upload-matrix.bin")
    File.write(source_path, "hello world " * 5000)
    [true, false].each do |target_zstd|
      [true, false].each do |target_gzip|
        [local_zstd, nil].each do |local|
          caps = Krikri::SsmTransport::TransferCapabilities.new("raw", target_gzip, target_zstd)
          source = Krikri::SsmTransport.compress_for_upload(source_path, caps, local)
          begin
            expected = if target_zstd && local
                         "zstd"
                       elsif target_gzip
                         "gzip"
                       else
                         "raw"
                       end
            source.decoder.must_equal(expected)
          ensure
            source.cleanup.call
          end
        end
      end
    end
  end

  it "round-trips a zstd upload and falls back to gzip when local zstd fails" do
    source_path = PluginSpecHelper.tmp_path("ssm-upload-zstd.bin")
    File.write(source_path, "payload " * 20000)
    caps = Krikri::SsmTransport::TransferCapabilities.new("gzip", true, true)
    if local_zstd = Process.find_executable("zstd")
      source = Krikri::SsmTransport.compress_for_upload(source_path, caps, local_zstd)
      begin
        source.decoder.must_equal("zstd")
        decoded = IO::Memory.new
        Process.run(local_zstd, ["-dcq", source.path], output: decoded).success?.must_equal(true)
        decoded.to_s.must_equal(File.read(source_path))
      ensure
        source.cleanup.call
      end
    end
    # a "zstd" that always fails must not break the upload
    source = Krikri::SsmTransport.compress_for_upload(source_path, caps, "/bin/false")
    begin
      source.decoder.must_equal("gzip")
    ensure
      source.cleanup.call
    end
  end

  it "fails a compressed download of a missing file instead of streaming nothing" do
    dir = File.tempname("krikri-dl-src")
    Dir.mkdir(dir)
    begin
      present = File.join(dir, "it's here")
      File.write(present, "payload\n")
      {"zstd", "gzip"}.each do |mode|
        next if mode == "zstd" && Process.find_executable("zstd").nil?
        missing = Krikri::SsmTransport.download_source_command(File.join(dir, "nope"), mode)
        status = Process.run("sh", ["-c", missing], output: Process::Redirect::Close, error: Process::Redirect::Close)
        refute status.success?, "#{mode}: missing file must fail"
        found = Krikri::SsmTransport.download_source_command(present, mode)
        status = Process.run("sh", ["-c", found], output: Process::Redirect::Close, error: Process::Redirect::Close)
        assert status.success?, "#{mode}: readable file must succeed"
      end
      assert_equal "base64 < #{Krikri::Shell.quote_arg(present)}",
        Krikri::SsmTransport.download_source_command(present, "raw")
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "selects the download mode" do
    caps = ->(gzip : Bool, zstd : Bool) { Krikri::SsmTransport::TransferCapabilities.new("raw", gzip, zstd) }
    mode = ->(explicit : Bool, c : Krikri::SsmTransport::TransferCapabilities, local : String?) {
      Krikri::SsmTransport.download_mode(explicit, c, local)
    }
    mode.call(false, caps.call(true, true), "/usr/bin/zstd").must_equal("zstd")
    mode.call(false, caps.call(true, true), nil).must_equal("gzip")
    mode.call(false, caps.call(true, false), "/usr/bin/zstd").must_equal("gzip")
    mode.call(false, caps.call(false, true), "/usr/bin/zstd").must_equal("zstd")
    mode.call(false, caps.call(false, true), nil).must_equal("raw")
    mode.call(false, caps.call(false, false), "/usr/bin/zstd").must_equal("raw")
    mode.call(true, caps.call(true, true), "/usr/bin/zstd").must_equal("gzip")
  end

  it "batches payload writes without changing the byte stream" do
    raw = Krikri::SsmTransport::RAW_CHUNK_BYTES
    sizes = [0, 1, 2, raw - 1, raw, raw + 1, 2 * raw, raw * 21, raw * 21 + 1, raw * 42, 1_000_000]
    sizes.each do |size|
      path = PluginSpecHelper.tmp_path("ssm-batch-#{size}.bin")
      File.write(path, Random.new(size).random_bytes(size))
      fake = FakeSsmShellSession.new
      Krikri::SsmTransport.write_stream_payload(fake, path, 30)
      written = fake.writes.join
      written.must_equal(old_per_line_stream(path))
      written.bytesize.to_i64.must_equal(Krikri::SsmTransport.wrapped_base64_size(size.to_i64))
      written.each_line { |line| assert line.chomp.bytesize <= Krikri::SsmTransport::BASE64_LINE_BYTES }
      assert fake.writes.size <= (size // (raw * 21)) + 1
    end
  end

  it "batches script payload writes into the same lines" do
    payload = Base64.strict_encode(Random.new(7).random_bytes(300_000))
    fake = FakeSsmShellSession.new
    Krikri::SsmTransport.write_payload(fake, payload, 30)
    expected = String.build do |io|
      offset = 0
      while offset < payload.bytesize
        len = Math.min(3000, payload.bytesize - offset)
        io << payload.byte_slice(offset, len) << '\n'
        offset += len
      end
    end
    fake.writes.join.must_equal(expected)
    fake.writes.join.bytesize.to_i64.must_equal(Krikri::SsmTransport.wrapped_encoded_size(payload.bytesize.to_i64))
  end
end
