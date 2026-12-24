describe "divergence corpus" do
  it "replays 3281-bare-name-wire-dispatch" do
    expected, actual, report = divergence_transcripts(3281, "bare-name-wire-dispatch")
    assert_equal(expected, actual, report)
  end
end
