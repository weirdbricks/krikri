describe "divergence corpus" do
  it "replays 3221-role-meta-collections-deprecation-origin" do
    expected, actual, report = divergence_transcripts(3221, "role-meta-collections-deprecation-origin")
    assert_equal(expected, actual, report)
  end
end
