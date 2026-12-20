/// True when a lecture event at [nowMs] comes less than [gapMs] after the
/// last one written at [lastMs], so it can be skipped.
///
/// The lecture clock goes back to 0 for a new recording (and to the chosen
/// point on "رجوع"), while [lastMs] may still hold a time of the recording
/// before it. A time in the future is never "too soon": without this, the
/// laser and the movement of a second recording were not written until its
/// clock passed the last event of the first one.
bool tooSoonToRecord(int nowMs, int lastMs, int gapMs) {
  final since = nowMs - lastMs;
  return since >= 0 && since < gapMs;
}
