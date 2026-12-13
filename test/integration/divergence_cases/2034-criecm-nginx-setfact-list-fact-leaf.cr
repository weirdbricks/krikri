describe "divergence corpus" do
  it "replays 2034-criecm-nginx-setfact-list-fact-leaf" do
    expected, actual, report = divergence_transcripts(2034, "criecm-nginx-setfact-list-fact-leaf")
    assert_equal(expected, actual, report)
  end
end
