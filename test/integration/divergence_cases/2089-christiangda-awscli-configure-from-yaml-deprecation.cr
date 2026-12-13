describe "divergence corpus" do
  it "replays 2089-christiangda-awscli-configure-from-yaml-deprecation" do
    expected, actual, report = divergence_transcripts(2089, "christiangda-awscli-configure-from-yaml-deprecation")
    assert_equal(expected, actual, report)
  end
end
