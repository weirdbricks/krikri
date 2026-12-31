describe "divergence corpus" do
  it "replays 3637-param-sentinels-elements-empty-string" do
    expected, actual, report = divergence_transcripts(3637, "param-sentinels-elements-empty-string")
    assert_equal(expected, actual, report)
  end
end
