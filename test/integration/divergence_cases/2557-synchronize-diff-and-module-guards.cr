describe "divergence corpus" do
  it "replays 2557-synchronize-diff-and-module-guards" do
    expected, actual, report = divergence_transcripts(2557, "synchronize-diff-and-module-guards")
    assert_equal(expected, actual, report)
  end
end
