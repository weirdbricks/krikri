describe "divergence corpus" do
  it "replays 2213-codethinklabs-buildbox-casd-vars-dict-when" do
    expected, actual, report = divergence_transcripts(2213, "codethinklabs-buildbox-casd-vars-dict-when")
    assert_equal(expected, actual, report)
  end
end
