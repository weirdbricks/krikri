describe "divergence corpus" do
  it "replays 3618-wire-uri-headers-inf" do
    expected, actual, report = divergence_transcripts(3618, "wire-uri-headers-inf")
    assert_equal(expected, actual, report)
  end
end
