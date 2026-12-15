# 0014. On AWS, nginx on port 80 makes production, and only production, public

- Date: 2026-12-14
- Status: accepted

## Context

OpenRiti sends every API request through one data-plane gateway, on port 19080, and picks the environment by host name: `<environment>-default.openchoreoapis.localhost`. Names under `.localhost` work only on the machine itself. On the AWS proof, the API has to answer from anywhere, including in a browser, through the one port the plan opens. The first OpenRiti test run left this open (question 3 in [PROJECT_PLAN.md](../../PROJECT_PLAN.md#16-open-questions-answer-in-the-day-1-test-run)), expecting the gateway's host name to need a real domain.

Three ways were considered:

- **Give the data plane a real host name**, such as a DNS record or a wildcard DNS name built from the IP address. It needs a domain or an outside DNS service, makes OpenRiti's install on AWS differ from the laptop's, and puts all three environments on the open port.
- **Open port 19080** and send the host name as a header. That works with `curl` but not in a browser, and it also exposes development and staging.
- **nginx on the instance, on port 80**, passing only `/forecast-api-api/` to the gateway with production's host name.

## Decision

nginx on port 80, set up by [infra/aws/bootstrap.sh](../../infra/aws/bootstrap.sh):

- Requests under `/forecast-api-api/` go to `127.0.0.1:19080` with the host name `production-default.openchoreoapis.localhost`. Everything else gets 404, except `/`, which redirects to the list of districts.
- Each client address is limited to 20 requests a second, with a burst of 40. Over that, nginx answers 429. Load tests run on the instance and go straight to the gateway, so the limit does not touch them.
- The security group opens port 80 and nothing else.

## Consequences

- OpenRiti is installed exactly as on the laptop. The only addition is outside the cluster.
- Only production is public. Development, staging, the portal, Grafana and Argo are reached through Session Manager port forwarding.
- The API is plain HTTP on the instance's IP address, with no domain and no TLS. That is acceptable for one evening: the API is read-only and carries no user data. A real deployment would need a domain and a certificate.
- k3d publishes its ports (6550, 8080, 19080 and others) on every interface of the instance. The security group is what keeps them closed, so port 80 must stay its only inbound rule.
- The limit protects Open-Meteo and the evening's measurements from one noisy client. It does not stop a distributed flood; nothing in a one-evening proof would.
- It is not tested yet. It gets tested on the AWS proof evening.
