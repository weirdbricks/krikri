describe "divergence corpus" do
  it "replays 3792-openssh-keypair-dest-mode-bits" do
    expected, actual, report = divergence_transcripts(3792, "openssh-keypair-dest-mode-bits")
    assert_equal(expected, actual, report)
  end
end
