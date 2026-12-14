describe "divergence corpus" do
  it "replays 2829-profile-tasks-load" do
    expected, actual, report = divergence_transcripts(2829, "profile-tasks-load")
    assert_equal(expected, actual, report)
  end
end
