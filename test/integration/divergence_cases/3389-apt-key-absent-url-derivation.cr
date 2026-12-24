describe "divergence corpus" do
  it "replays 3389-apt-key-absent-url-derivation" do
    expected, actual, report = divergence_transcripts(3389, "apt-key-absent-url-derivation")
    assert_equal(expected, actual, report)
  end
end
