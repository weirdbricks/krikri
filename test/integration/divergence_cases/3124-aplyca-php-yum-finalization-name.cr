describe "divergence corpus" do
  it "replays 3124-aplyca-php-yum-finalization-name" do
    expected, actual, report = divergence_transcripts(3124, "aplyca-php-yum-finalization-name")
    assert_equal(expected, actual, report)
  end
end
