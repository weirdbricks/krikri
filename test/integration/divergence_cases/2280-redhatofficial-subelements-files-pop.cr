describe "divergence corpus" do
  it "replays 2280-redhatofficial-subelements-files-pop" do
    expected, actual, report = divergence_transcripts(2280, "redhatofficial-subelements-files-pop")
    assert_equal(expected, actual, report)
  end
end
