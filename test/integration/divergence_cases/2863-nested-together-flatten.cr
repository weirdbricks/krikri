describe "divergence corpus" do
  it "replays 2863-nested-together-flatten" do
    expected, actual, report = divergence_transcripts(2863, "nested-together-flatten")
    assert_equal(expected, actual, report)
  end
end
