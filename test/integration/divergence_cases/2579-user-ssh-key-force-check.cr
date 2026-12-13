describe "divergence corpus" do
  it "replays 2579-user-ssh-key-force-check" do
    expected, actual, report = divergence_transcripts(2579, "user-ssh-key-force-check")
    assert_equal(expected, actual, report)
  end
end
