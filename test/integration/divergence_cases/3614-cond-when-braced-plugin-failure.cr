describe "divergence corpus" do
  it "replays 3614-cond-when-braced-plugin-failure" do
    expected, actual, report = divergence_transcripts(3614, "cond-when-braced-plugin-failure")
    assert_equal(expected, actual, report)
  end
end
