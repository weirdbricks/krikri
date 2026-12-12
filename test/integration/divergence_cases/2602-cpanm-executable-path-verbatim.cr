describe "divergence corpus" do
  it "replays 2602-cpanm-executable-path-verbatim" do
    expected, actual, report = divergence_transcripts(2602, "cpanm-executable-path-verbatim")
    assert_equal(expected, actual, report)
  end
end
