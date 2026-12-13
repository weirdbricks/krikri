describe "divergence corpus" do
  it "replays 2252-timorunge-freeipa-client-fact-read-after-undefined" do
    expected, actual, report = divergence_transcripts(2252, "timorunge-freeipa-client-fact-read-after-undefined")
    assert_equal(expected, actual, report)
  end
end
