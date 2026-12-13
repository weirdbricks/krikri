describe "divergence corpus" do
  it "replays 2401-opentelekomcloud-keypair-sdk" do
    expected, actual, report = divergence_transcripts(2401, "opentelekomcloud-keypair-sdk")
    assert_equal(expected, actual, report)
  end
end
