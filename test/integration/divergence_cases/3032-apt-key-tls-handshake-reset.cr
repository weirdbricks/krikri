describe "divergence corpus" do
  it "replays 3032-apt-key-tls-handshake-reset" do
    expected, actual, report = divergence_transcripts(3032, "apt-key-tls-handshake-reset")
    assert_equal(expected, actual, report)
  end
end
