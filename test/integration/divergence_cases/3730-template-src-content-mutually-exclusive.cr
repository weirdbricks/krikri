describe "divergence corpus" do
  it "replays 3730-template-src-content-mutually-exclusive" do
    expected, actual, report = divergence_transcripts(3730, "template-src-content-mutually-exclusive")
    assert_equal(expected, actual, report)
  end
end
