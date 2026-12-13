describe "divergence corpus" do
  it "replays 2605-authorized-key-exclusive-skipped-lines" do
    expected, actual, report = divergence_transcripts(2605, "authorized-key-exclusive-skipped-lines")
    assert_equal(expected, actual, report)
  end
end
