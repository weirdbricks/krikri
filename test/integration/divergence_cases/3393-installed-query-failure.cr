describe "divergence corpus" do
  it "replays 3393-installed-query-failure" do
    expected, actual, report = divergence_transcripts(3393, "installed-query-failure")
    assert_equal(expected, actual, report)
  end
end
