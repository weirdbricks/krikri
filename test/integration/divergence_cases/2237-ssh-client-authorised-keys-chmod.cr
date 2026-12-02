describe "divergence corpus" do
  it "replays 2237-ssh-client-authorised-keys-chmod" do
    expected, actual, report = divergence_transcripts(2237, "ssh-client-authorised-keys-chmod")
    assert_equal(expected, actual, report)
  end
end
