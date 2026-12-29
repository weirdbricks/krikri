describe "divergence corpus" do
  it "replays 3630-wire-pymod-invalid-utf8" do
    expected, actual, report = divergence_transcripts(3630, "wire-pymod-invalid-utf8")
    assert_equal(expected, actual, report)
  end
end
