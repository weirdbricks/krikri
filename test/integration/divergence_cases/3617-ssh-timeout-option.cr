describe "divergence corpus" do
  it "replays 3617-ssh-timeout-option" do
    expected, actual, report = divergence_transcripts(3617, "ssh-timeout-option")
    assert_equal(expected, actual, report)
  end
end
