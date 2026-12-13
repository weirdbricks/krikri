describe "divergence corpus" do
  it "replays 2724-split-explicit-separator-and-maxsplit" do
    expected, actual, report = divergence_transcripts(2724, "split-explicit-separator-and-maxsplit")
    assert_equal(expected, actual, report)
  end
end
