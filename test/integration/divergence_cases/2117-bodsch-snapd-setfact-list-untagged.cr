describe "divergence corpus" do
  it "replays 2117-bodsch-snapd-setfact-list-untagged" do
    expected, actual, report = divergence_transcripts(2117, "bodsch-snapd-setfact-list-untagged")
    assert_equal(expected, actual, report)
  end
end
