# Failure drills

Each drill gets one file, written in two halves:

1. **Before the drill:** what will be done, and what is expected to happen to the API, the dashboards and the alerts.
2. **After the drill:** what actually happened, with timestamps and screenshots, and any difference from the expectation.

The expectation is written first, so the result cannot be bent to fit it afterwards. A difference between the two is a finding, not a failure.

Planned drills, all in staging: slow upstream, upstream outage, recovery, and pod loss. They are described in section 8 of [PROJECT_PLAN.md](../../PROJECT_PLAN.md).
