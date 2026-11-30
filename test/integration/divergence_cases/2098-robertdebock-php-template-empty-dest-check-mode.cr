describe "divergence corpus" do
  it "replays 2098-robertdebock-php-template-empty-dest-check-mode" do
    expected, actual, report = divergence_transcripts(2098, "robertdebock-php-template-empty-dest-check-mode")
    assert_equal(expected, actual, report)
  end
end
