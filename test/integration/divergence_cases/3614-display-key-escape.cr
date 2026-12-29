describe "divergence corpus" do
  it "replays 3614-display-key-escape" do
    expected, actual, report = divergence_transcripts(3614, "display-key-escape")
    assert_equal(expected, actual, report)
  end
end
