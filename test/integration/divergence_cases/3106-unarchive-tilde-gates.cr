describe "divergence corpus" do
  it "replays 3106-unarchive-tilde-gates" do
    expected, actual, report = divergence_transcripts(3106, "unarchive-tilde-gates")
    assert_equal(expected, actual, report)
  end
end
