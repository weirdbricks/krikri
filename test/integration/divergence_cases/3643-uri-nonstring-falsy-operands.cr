describe "divergence corpus" do
  it "replays 3643-uri-nonstring-falsy-operands" do
    expected, actual, report = divergence_transcripts(3643, "uri-nonstring-falsy-operands")
    assert_equal(expected, actual, report)
  end
end
