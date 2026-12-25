require "../minitest_helper"
require "../../src/krikri/ssm_registry"

class FakeSsmSession
  include Krikri::SsmRegistry::SessionHandle

  getter? terminated = false
  getter resume_calls = 0
  property close_reason_value : KrikriAwsSsm::CloseReason? = nil
  property resume_error : Exception? = nil

  def write(bytes : Bytes) : Nil
  end

  def write(text : String) : Nil
  end

  def write_raw(bytes : Bytes) : Nil
  end

  def read? : KrikriAwsSsm::Output?
    nil
  end

  def closed? : Bool
    @terminated
  end

  def close_reason : KrikriAwsSsm::CloseReason?
    @close_reason_value
  end

  def close_with(reason : KrikriAwsSsm::CloseReason) : Nil
    @close_reason_value = reason
    @terminated = true
  end

  def error : Exception?
    nil
  end

  def exit_code : Int32?
    nil
  end

  def terminate : Nil
    @terminated = true
  end

  def resume : Nil
    @resume_calls += 1
    if error = @resume_error
      raise error
    end
    @terminated = false
    @close_reason_value = nil
  end
end

private def registry_settings(region : String = "us-east-1", document : String? = nil) : Krikri::SsmSettings
  Krikri::SsmSettings.new("i-0123456789", region: region, document: document)
end

describe Krikri::SsmRegistry do
  serial!

  before_each do
    Krikri::SsmRegistry.close_all
    Krikri::SsmRegistry.session_factory = nil
  end

  after_each do
    Krikri::SsmRegistry.close_all
    Krikri::SsmRegistry.session_factory = nil
  end

  private def install_factory(created : Array(Krikri::SsmSettings)) : Nil
    Krikri::SsmRegistry.session_factory =
      ->(settings : Krikri::SsmSettings) : Krikri::SsmRegistry::SessionHandle {
        created << settings
        FakeSsmSession.new
      }
  end

  it "reuses one session for the same host and settings" do
    created = [] of Krikri::SsmSettings
    install_factory(created)
    settings = registry_settings

    first = Krikri::SsmRegistry.get_or_open("web1", settings)
    second = Krikri::SsmRegistry.get_or_open("web1", settings)

    first.same?(second).must_equal(true)
    created.size.must_equal(1)
    Krikri::SsmRegistry.size.must_equal(1)
  end

  it "does not alias two inventory names for one instance" do
    created = [] of Krikri::SsmSettings
    install_factory(created)
    settings = registry_settings

    one = Krikri::SsmRegistry.get_or_open("web1", settings)
    two = Krikri::SsmRegistry.get_or_open("web2", settings)

    one.same?(two).must_equal(false)
    created.size.must_equal(2)
    Krikri::SsmRegistry.size.must_equal(2)
  end

  it "opens a new session when the resolved settings identity changes" do
    created = [] of Krikri::SsmSettings
    install_factory(created)

    first = Krikri::SsmRegistry.get_or_open("web1", registry_settings(region: "us-east-1"))
    second = Krikri::SsmRegistry.get_or_open("web1", registry_settings(region: "us-west-2"))

    first.same?(second).must_equal(false)
    created.size.must_equal(2)
    Krikri::SsmRegistry.size.must_equal(2)
  end

  it "drops a closed session and opens a replacement" do
    created = [] of Krikri::SsmSettings
    install_factory(created)
    settings = registry_settings

    first = Krikri::SsmRegistry.get_or_open("web1", settings)
    first.terminate
    second = Krikri::SsmRegistry.get_or_open("web1", settings)

    first.same?(second).must_equal(false)
    created.size.must_equal(2)
  end

  it "reset terminates and forgets a host's sessions" do
    created = [] of Krikri::SsmSettings
    install_factory(created)
    settings = registry_settings

    one = Krikri::SsmRegistry.get_or_open("web1", settings)
    two = Krikri::SsmRegistry.get_or_open("web2", settings)
    Krikri::SsmRegistry.reset("web1")

    one.closed?.must_equal(true)
    two.closed?.must_equal(false)
    Krikri::SsmRegistry.size.must_equal(1)
  end

  it "close_all terminates and clears every session" do
    created = [] of Krikri::SsmSettings
    install_factory(created)
    settings = registry_settings

    one = Krikri::SsmRegistry.get_or_open("web1", settings)
    two = Krikri::SsmRegistry.get_or_open("web2", settings)
    Krikri::SsmRegistry.close_all

    one.closed?.must_equal(true)
    two.closed?.must_equal(true)
    Krikri::SsmRegistry.size.must_equal(0)
  end

  describe "capabilities cache lifecycle (#3514)" do
    it "evicts a host's capabilities on reset and reopens fresh" do
      created = [] of Krikri::SsmSettings
      install_factory(created)
      settings = registry_settings
      key = Krikri::SsmRegistry.key_for("web1", settings)

      Krikri::SsmRegistry.get_or_open("web1", settings)
      Krikri::SsmRegistry.store_capabilities(key, Krikri::SsmRegistry::TransferCapabilities.new(true))
      Krikri::SsmRegistry.capabilities_size.must_equal(1)

      Krikri::SsmRegistry.reset("web1")

      Krikri::SsmRegistry.capabilities_size.must_equal(0)
      Krikri::SsmRegistry.capabilities_for(key).must_be_nil
    end

    it "evicts on close_connection and leaves other hosts intact" do
      created = [] of Krikri::SsmSettings
      install_factory(created)
      settings = registry_settings
      key_one = Krikri::SsmRegistry.key_for("web1", settings)
      key_two = Krikri::SsmRegistry.key_for("web2", settings)

      Krikri::SsmRegistry.get_or_open("web1", settings)
      Krikri::SsmRegistry.get_or_open("web2", settings)
      caps = Krikri::SsmRegistry::TransferCapabilities.new(true, true)
      Krikri::SsmRegistry.store_capabilities(key_one, caps)
      Krikri::SsmRegistry.store_capabilities(key_two, caps)

      Krikri::SsmRegistry.close_connection("web1")

      Krikri::SsmRegistry.capabilities_for(key_one).must_be_nil
      Krikri::SsmRegistry.capabilities_for(key_two).must_equal(caps)
      Krikri::SsmRegistry.capabilities_size.must_equal(1)
    end

    it "evicts on close_all and on reopening after a drop" do
      created = [] of Krikri::SsmSettings
      install_factory(created)
      settings = registry_settings
      key = Krikri::SsmRegistry.key_for("web1", settings)
      caps = Krikri::SsmRegistry::TransferCapabilities.new(false, true)

      first = Krikri::SsmRegistry.get_or_open("web1", settings)
      Krikri::SsmRegistry.store_capabilities(key, caps)
      first.terminate
      second = Krikri::SsmRegistry.get_or_open("web1", settings)

      first.same?(second).must_equal(false)
      Krikri::SsmRegistry.capabilities_for(key).must_be_nil

      Krikri::SsmRegistry.store_capabilities(key, caps)
      Krikri::SsmRegistry.close_all
      Krikri::SsmRegistry.capabilities_size.must_equal(0)
      Krikri::SsmRegistry.capabilities_for(key).must_be_nil
    end

    it "keys capabilities by dispatch identity, not by session object" do
      created = [] of Krikri::SsmSettings
      install_factory(created)
      settings = registry_settings

      session = Krikri::SsmRegistry.get_or_open("web1", settings)
      Krikri::SsmRegistry.key_for(session).must_equal(Krikri::SsmRegistry.key_for("web1", settings))

      other = Krikri::SsmRegistry.get_or_open("web2", settings)
      Krikri::SsmRegistry.key_for(other).must_equal(Krikri::SsmRegistry.key_for("web2", settings))
      Krikri::SsmRegistry.key_for(session).wont_equal(Krikri::SsmRegistry.key_for(other))
    end
  end

  it "opens different hosts concurrently without holding the global mutex" do
    a_started = Channel(Nil).new(1)
    b_started = Channel(Nil).new(1)
    release_a = Channel(Nil).new(1)
    results = Channel(String).new(2)
    Krikri::SsmRegistry.session_factory =
      ->(settings : Krikri::SsmSettings) : Krikri::SsmRegistry::SessionHandle {
        if settings.target == "i-a"
          a_started.send(nil)
          release_a.receive
        else
          b_started.send(nil)
        end
        FakeSsmSession.new
      }

    spawn do
      Krikri::SsmRegistry.get_or_open("a", Krikri::SsmSettings.new("i-a"))
      results.send("a")
    end
    spawn do
      Krikri::SsmRegistry.get_or_open("b", Krikri::SsmSettings.new("i-b"))
      results.send("b")
    end

    a_started.receive
    select
    when b_started.receive
    when timeout(500.milliseconds)
      raise "host B's session open was blocked behind host A's"
    end
    release_a.send(nil)
    results.receive
    results.receive
    Krikri::SsmRegistry.size.must_equal(2)
  end

  it "opens one session when the same key is requested concurrently" do
    calls = Atomic(Int32).new(0)
    release = Channel(Nil).new(1)
    results = Channel(Krikri::SsmRegistry::SessionHandle).new(2)
    settings = registry_settings
    Krikri::SsmRegistry.session_factory =
      ->(_settings : Krikri::SsmSettings) : Krikri::SsmRegistry::SessionHandle {
        calls.add(1)
        release.receive
        FakeSsmSession.new
      }

    2.times do
      spawn { results.send(Krikri::SsmRegistry.get_or_open("same", settings)) }
    end
    sleep 100.milliseconds
    calls.get.must_equal(1)
    release.send(nil)
    first = results.receive
    second = results.receive
    first.same?(second).must_equal(true)
    calls.get.must_equal(1)
  end

  it "tracks the shell bootstrap state per session" do
    created = [] of Krikri::SsmSettings
    install_factory(created)
    session = Krikri::SsmRegistry.get_or_open("web1", registry_settings)

    Krikri::SsmRegistry.prepared?(session).must_equal(false)
    Krikri::SsmRegistry.mark_prepared(session)
    Krikri::SsmRegistry.prepared?(session).must_equal(true)

    Krikri::SsmRegistry.reset("web1")
    Krikri::SsmRegistry.prepared?(session).must_equal(false)
  end

  it "resumes a network-lost session instead of opening a new one" do
    created = [] of Krikri::SsmSettings
    install_factory(created)
    settings = registry_settings
    session = Krikri::SsmRegistry.get_or_open("web1", settings).as(FakeSsmSession)
    Krikri::SsmRegistry.mark_prepared(session)
    session.close_with(KrikriAwsSsm::CloseReason::NetworkLost)

    again = Krikri::SsmRegistry.get_or_open("web1", settings)

    again.same?(session).must_equal(true)
    session.resume_calls.must_equal(1)
    created.size.must_equal(1)
    # The reattached pty needs its stty/prompt bootstrap again.
    Krikri::SsmRegistry.prepared?(session).must_equal(false)
  end

  it "opens a fresh session when the last operation did not finish" do
    created = [] of Krikri::SsmSettings
    install_factory(created)
    settings = registry_settings
    session = Krikri::SsmRegistry.get_or_open("web1", settings).as(FakeSsmSession)
    Krikri::SsmRegistry.begin_operation(session)
    Krikri::SsmRegistry.end_operation(session, false)
    session.close_with(KrikriAwsSsm::CloseReason::NetworkLost)

    again = Krikri::SsmRegistry.get_or_open("web1", settings)

    again.same?(session).must_equal(false)
    session.resume_calls.must_equal(0)
    created.size.must_equal(2)
  end

  it "does not resume a session the server-side closed" do
    created = [] of Krikri::SsmSettings
    install_factory(created)
    settings = registry_settings
    session = Krikri::SsmRegistry.get_or_open("web1", settings).as(FakeSsmSession)
    session.close_with(KrikriAwsSsm::CloseReason::SessionTimeout)

    again = Krikri::SsmRegistry.get_or_open("web1", settings)

    again.same?(session).must_equal(false)
    session.resume_calls.must_equal(0)
    created.size.must_equal(2)
  end

  it "falls back to a new session when resume fails" do
    created = [] of Krikri::SsmSettings
    install_factory(created)
    settings = registry_settings
    session = Krikri::SsmRegistry.get_or_open("web1", settings).as(FakeSsmSession)
    session.close_with(KrikriAwsSsm::CloseReason::NetworkLost)
    session.resume_error = KrikriAwsSsm::SessionNotFound.new("SessionNotFound", "gone")

    again = Krikri::SsmRegistry.get_or_open("web1", settings)

    again.same?(session).must_equal(false)
    session.resume_calls.must_equal(1)
    created.size.must_equal(2)
  end
end
