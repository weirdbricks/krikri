describe "divergence corpus" do
  it "replays 2995-andock-ci-fin" do
    expected, actual, report = divergence_transcripts(2995, "andock-ci-fin")
    assert_equal(expected, actual, report)
  end
end
