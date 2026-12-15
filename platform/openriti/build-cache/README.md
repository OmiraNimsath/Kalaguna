# OpenRiti build cache

Without a cache, every OpenRiti build of `forecast-api` downloaded about 670 MB: the Ballerina builder and run images, a JDK and the Ballerina distribution. That is slow, and on a home connection it adds up fast.

OpenRiti v1.3.4 has an optional build cache for k3d ([upstream guide](https://github.com/openchoreo/openchoreo/tree/v1.3.4/install/k3d/build-cache)). It runs a [Zot](https://zotregistry.dev/) registry inside the workflow plane that does two jobs:

- **Mirror:** builder, run and lifecycle images are pulled through Zot, so they are downloaded once.
- **Layer cache:** buildpack layers marked as cacheable (here, the JDK and the Ballerina distribution) are stored in Zot and restored on the next build.

## Measured

| Build | Downloaded |
|---|---|
| No cache (day 1) | about 670 MB |
| First build with the cache, mirror and layer cache empty | 741 MB |
| Mirror filled, layer cache empty (JDK and Ballerina downloaded) | 573 MB |
| New commit, everything cached | 44 MB |

The last row is `forecast-api` build 07 on 2026-12-12: it took 4 min 37 s, and its image started and served requests. Before the fix for problem 2, a cached build also came to about 41 MB, but its image had no Java.

## Files

| File | What it is |
|---|---|
| `ballerina-buildpack-build.yaml` | OpenRiti's cache-enabled Ballerina build template, with the two fixes described below and a CPU limit |
| `patch-workflow.jq` | Adds the `cache` parameter to OpenRiti's ClusterWorkflows. Upstream does this with yq; this is the same patch in jq |
| `mirrors.conf` | Podman registry mirror config that the patched workflows hand to each build |
| `values-zot.yaml` | OpenRiti's Helm values for Zot, with two fixes for the mirror described below |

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

Every second build produced an image that crashed at once with `java: command not found`, and the build after it downloaded the JDK and the Ballerina distribution again.

The Ballerina buildpack (`choreo-buildpacks/ballerina` 1.0.0) declares buildpack API 0.8. Since API 0.6, the lifecycle restores cached layers with their types (`launch`, `build`, `cache`) cleared, and the buildpack has to set them again. This buildpack writes them only when it downloads a layer. On a cache hit it finds the same download URL and skips the whole block, so:

- the JDK layer is not marked `launch`, and is left out of the image
- neither layer is marked `cache`, so both drop out of the cache, and the next build downloads them again and works

An earlier version of this fix deleted the previous image of the same commit before building. That build happened to work only because the cache was empty at the time.

The fix copies the buildpack out of the builder image at build time and inserts, before each of the two download blocks, a few lines that write the same layer types on a cache hit. `pack build --buildpack` then uses the patched copy. The builder's order holds only this buildpack, so nothing else changes. If a later buildpack version changes those lines, the patch no longer finds them and the build fails with a clear message, rather than quietly building without the fix.

### CPU limit

The upstream template sets no resources on the build container, and the containers podman starts for the build run inside its cgroup. A Ballerina compile used every CPU on the node, which starved the Kubernetes API, and controllers across the cluster lost their leader leases and restarted. The template now requests 500m CPU and 1 GiB and is limited to 2 CPUs and 4 GiB. Builds still take about 4 minutes.

## Two problems found with the mirror

After a cluster restart a build sat at `Trying to pull ghcr.io/openchoreo/buildpack/ballerina@sha256:...` for over 15 minutes. The builder had gone from the mirror, and Zot could not fetch it again. Both are fixed in `values-zot.yaml`.

### 3. Zot deleted the mirrored builder after two hours

OpenRiti's templates pin the builder and run images by digest, so the copies Zot mirrors have no tag. OpenRiti's retention policy for `mirror/**` keeps tags but says nothing about untagged images. In Zot v2.1.17 an unset `deleteUntagged` means true, and the delay before untagged images go falls back to `gcDelay`, which is 2 hours here. So each garbage collection run, every 6 hours and once at start-up, deleted any builder mirrored more than 2 hours earlier.

The fix sets `"deleteUntagged": false` on the `mirror/**` policy. The pinned digests only change when OpenRiti is upgraded, so this keeps a few hundred MB at most.

### 4. Zot's sync from ghcr.io failed over HTTP/2

Fetching the builder again, Zot's sync failed twice after about 7 minutes:

```
failed to sync image: stream error: stream ID 13; PROTOCOL_ERROR; received from peer
```

While Zot syncs, it holds the client's request open, and podman tries the mirror again before falling back to ghcr.io, so a build waited out several of these. The network was not the cause: the same image layer (37 MB) downloaded in 4.2 s over HTTP/2 from a plain pod in the cluster.

The fix sets `GODEBUG=http2client=0` on Zot, which makes Go's HTTP client use HTTP/1.1. The next sync completed, and Zot then served all 12 amd64 blobs of the builder (75 MB) from its own storage in about a second, with nothing downloaded.

All four are worth reporting to OpenRiti.

## Setup

`scripts/setup.sh` does all of this. By hand, the steps are:

```bash
B=https://raw.githubusercontent.com/openchoreo/openchoreo/v1.3.4/install/k3d/build-cache

helm repo add project-zot http://zotregistry.dev/helm-charts/
helm upgrade --install build-cache project-zot/zot --version 0.1.117 \
  -n openchoreo-workflow-plane -f values-zot.yaml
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
