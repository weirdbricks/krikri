describe "divergence corpus" do
  it "replays 3501-wrong-role-qualifier" do
    expected, actual, report = divergence_transcripts(3501, "wrong-role-qualifier")
    assert_equal(expected, actual, report)
  end
end
