describe "divergence corpus" do
  it "replays 2602-cpanm-parameter-shapes" do
    expected, actual, report = divergence_transcripts(2602, "cpanm-parameter-shapes")
    assert_equal(expected, actual, report)
  end
end
