describe "divergence corpus" do
  it "replays 2579-user-generate-ssh-key-null" do
    expected, actual, report = divergence_transcripts(2579, "user-generate-ssh-key-null")
    assert_equal(expected, actual, report)
  end
end
