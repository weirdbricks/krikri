describe "divergence corpus" do
  it "replays 2579-user-ssh-key-check-mode" do
    expected, actual, report = divergence_transcripts(2579, "user-ssh-key-check-mode")
    assert_equal(expected, actual, report)
  end
end
