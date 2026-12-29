describe "divergence corpus" do
  it "replays 3648-split-explicit-maxsplit-none" do
    expected, actual, report = divergence_transcripts(3648, "split-explicit-maxsplit-none")
    assert_equal(expected, actual, report)
  end
end
