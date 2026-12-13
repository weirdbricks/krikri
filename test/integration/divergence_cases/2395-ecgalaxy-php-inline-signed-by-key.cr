describe "divergence corpus" do
  it "replays 2395-ecgalaxy-php-inline-signed-by-key" do
    expected, actual, report = divergence_transcripts(2395, "ecgalaxy-php-inline-signed-by-key")
    assert_equal(expected, actual, report)
  end
end
