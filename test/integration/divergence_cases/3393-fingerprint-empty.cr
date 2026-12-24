describe "divergence corpus" do
  it "replays 3393-fingerprint-empty" do
    expected, actual, report = divergence_transcripts(3393, "fingerprint-empty")
    assert_equal(expected, actual, report)
  end
end
