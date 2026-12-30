describe "divergence corpus" do
  it "replays 3689-hash-missing-hashlib-algorithms" do
    expected, actual, report = divergence_transcripts(3689, "hash-missing-hashlib-algorithms")
    assert_equal(expected, actual, report)
  end
end
