describe "divergence corpus" do
  it "replays 2068-with-first-found-parent-role-vars" do
    expected, actual, report = divergence_transcripts(2068, "with-first-found-parent-role-vars")
    assert_equal(expected, actual, report)
  end
end
