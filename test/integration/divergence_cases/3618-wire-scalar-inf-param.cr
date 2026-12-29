describe "divergence corpus" do
  it "replays 3618-wire-scalar-inf-param" do
    expected, actual, report = divergence_transcripts(3618, "wire-scalar-inf-param")
    assert_equal(expected, actual, report)
  end
end
