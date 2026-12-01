describe "divergence corpus" do
  it "replays 2131-manala-php-packages-string-version" do
    expected, actual, report = divergence_transcripts(2131, "manala-php-packages-string-version")
    assert_equal(expected, actual, report)
  end
end
