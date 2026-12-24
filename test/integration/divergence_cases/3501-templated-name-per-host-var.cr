describe "divergence corpus" do
  it "replays 3501-templated-name-per-host-var" do
    expected, actual, report = divergence_transcripts(3501, "templated-name-per-host-var")
    assert_equal(expected, actual, report)
  end
end
