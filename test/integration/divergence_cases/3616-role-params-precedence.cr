describe "divergence corpus" do
  it "replays 3616-role-params-precedence" do
    expected, actual, report = divergence_transcripts(3616, "role-params-precedence")
    assert_equal(expected, actual, report)
  end
end
