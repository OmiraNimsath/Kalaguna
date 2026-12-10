# scripts

Shell scripts for local setup and drills. Not written yet.

- `setup.sh`: creates the OpenRiti project and component, installs Grafana with its dashboards and alerting, installs Toxiproxy and the stub in staging, and prints the portal, Grafana and API URLs
- `teardown.sh`: deletes the k3d cluster
- drill helpers: start and stop each failure drill the same way every time

The scripts are written for bash on Linux or WSL2. The repository forces LF line endings (see `.gitattributes`) so they still run when the repo is cloned on Windows.
