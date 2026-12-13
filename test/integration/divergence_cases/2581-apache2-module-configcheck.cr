describe "divergence corpus" do
  it "replays 2581-apache2-module-configcheck" do
    expected, actual, report = divergence_transcripts(2581, "apache2-module-configcheck")
    assert_equal(expected, actual, report)
  end
end
