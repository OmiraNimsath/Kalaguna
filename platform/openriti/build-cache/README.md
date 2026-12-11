# OpenRiti build cache

Without a cache, every OpenRiti build of `forecast-api` downloaded about 670 MB: the Ballerina builder and run images, a JDK and the Ballerina distribution. That is slow, and on a home connection it adds up fast.

OpenRiti v1.3.4 has an optional build cache for k3d ([upstream guide](https://github.com/openchoreo/openchoreo/tree/v1.3.4/install/k3d/build-cache)). It runs a [Zot](https://zotregistry.dev/) registry inside the workflow plane that does two jobs:

- **Mirror:** builder, run and lifecycle images are pulled through Zot, so they are downloaded once.
- **Layer cache:** buildpack layers marked as cacheable (here, the Ballerina distribution) are stored in Zot and restored on the next build.

## Measured

| Build | Downloaded |
|---|---|
| No cache (day 1) | about 670 MB |
| First build with the cache (fills it) | 741 MB |
| Rebuild of the same commit | 41 MB |

That rebuild is the one that ran into problem 2 below, so after the fix a build downloads the JDK again (about 200 MB) and still reuses everything else. A build of a new commit will be measured with the first real `forecast-api` build.

## Files

| File | What it is |
|---|---|
| `ballerina-buildpack-build.yaml` | OpenRiti's cache-enabled Ballerina build template, with two fixes described below |
| `patch-workflow.jq` | Adds the `cache` parameter to OpenRiti's ClusterWorkflows. Upstream does this with yq; this is the same patch in jq |
| `mirrors.conf` | Podman registry mirror config that the patched workflows hand to each build |

Zot itself is installed from its Helm chart with OpenRiti's values file, pinned to the v1.3.4 tag.

## Two problems found with Ballerina builds

The upstream template failed for Ballerina, for two separate reasons. Both are fixed in `ballerina-buildpack-build.yaml` and marked `Kalaguna change`.

### 1. Podman could not save the built image

With the cache on, pack publishes the image to Zot and the template pulls it back and saves it as a tar for the publish step. That failed:

```
Error: creating an updated image manifest: Unknown media type during manifest conversion:
"application/vnd.docker.image.rootfs.diff.tar.gzip"
```

The Ballerina run image is OCI, so the published manifest is OCI. But the 7 layers the lifecycle (v0.20.11) adds were typed as Docker layers. Podman refuses to convert a manifest that mixes the two, whether saving as a Docker or an OCI archive.

The Docker and OCI gzip layer types hold the same bytes, so the fix rewrites only the media types in the manifest after pack publishes it. No layer changes.

### 2. The image had no Java when the JDK came from the cache

A rebuild of the same commit started and crashed at once with `java: command not found`.

The Ballerina buildpack (`choreo-buildpacks/ballerina` 1.0.0) writes its JDK layer settings, including `launch = true`, only when it downloads the JDK. When the lifecycle restores the JDK from the cache, the buildpack skips that step, so the JDK is left out of the image. The lifecycle restores that layer only when an image of the same commit is already in Zot. Zot's retention policy drops those images an hour after their last push or pull, at its next cleanup run, so the problem shows up when a commit is rebuilt soon after its first build.

The fix deletes that same-commit image before building, so the JDK is always installed fresh. The Ballerina distribution, which is only needed at build time, is still restored from the cache.

Both are worth reporting to OpenRiti.

## Setup

Until `scripts/setup.sh` does this, the steps are:

```bash
B=https://raw.githubusercontent.com/openchoreo/openchoreo/v1.3.4/install/k3d/build-cache

helm repo add project-zot http://zotregistry.dev/helm-charts/
helm upgrade --install build-cache project-zot/zot --version 0.1.117 \
  -n openchoreo-workflow-plane -f "$B/values-zot.yaml"
kubectl -n openchoreo-workflow-plane rollout status statefulset/build-cache

for t in containerfile-build paketo-buildpacks-build gcp-buildpacks-build; do
  kubectl apply -f "$B/workflow-templates/$t.yaml"
done
kubectl apply -f ballerina-buildpack-build.yaml

for w in dockerfile-builder paketo-buildpacks-builder gcp-buildpacks-builder ballerina-buildpack-builder; do
  kubectl get clusterworkflow "$w" -o json |
    jq --rawfile conf mirrors.conf -f patch-workflow.jq | kubectl apply -f -
done
```

Chart 0.1.117 is the release that ships Zot v2.1.17, the image OpenRiti's values file pins.

Components then opt in with:

```yaml
parameters:
  cache:
    mirror:
      enabled: true
    layers:
      mode: reuse
```

## Removing it

Builds keep working without Zot: the template checks whether the cache answers and falls back to a normal build. To remove it, `helm uninstall build-cache -n openchoreo-workflow-plane`, then delete the `build-cache-pvc-build-cache-0` PVC to free its 10 GiB.
