describe "divergence corpus" do
  it "replays 2330-b1-systems-suseconnect-status-str-subscript" do
    expected, actual, report = divergence_transcripts(2330, "b1-systems-suseconnect-status-str-subscript")
    assert_equal(expected, actual, report)
  end
end
