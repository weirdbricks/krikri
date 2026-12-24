describe "divergence corpus" do
  it "replays 3365-user-local-create-group-gid" do
    expected, actual, report = divergence_transcripts(3365, "user-local-create-group-gid")
    assert_equal(expected, actual, report)
  end
end
