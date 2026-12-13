describe "divergence corpus" do
  it "replays 2633-meta-end-role-outside-role" do
    expected, actual, report = divergence_transcripts(2633, "meta-end-role-outside-role")
    assert_equal(expected, actual, report)
  end
end
