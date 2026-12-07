describe "divergence corpus" do
  it "replays 2440-marverix-chromium-get-url-existing-dest-shape" do
    expected, actual, report = divergence_transcripts(2440, "marverix-chromium-get-url-existing-dest-shape")
    assert_equal(expected, actual, report)
  end
end
