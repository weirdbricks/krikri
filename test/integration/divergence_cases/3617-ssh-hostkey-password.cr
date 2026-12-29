describe "divergence corpus" do
  it "replays 3617-ssh-hostkey-password" do
    expected, actual, report = divergence_transcripts(3617, "ssh-hostkey-password")
    assert_equal(expected, actual, report)
  end
end
