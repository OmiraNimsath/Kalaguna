# Adds build-cache settings to an OpenRiti ClusterWorkflow. This is the yq
# patch from OpenRiti v1.3.4 install/k3d/build-cache/README.md (step 3.1)
# written in jq, so setup needs no extra tool.
#
#   kubectl get clusterworkflow <name> -o json |
#     jq --rawfile conf mirrors.conf -f patch-workflow.jq | kubectl apply -f -
#
# It stops instead of guessing if the build step is not where v1.3.4 puts it.
if .spec.runTemplate.spec.templates[0].steps[1][0].name != "build-image"
then error("unexpected step layout in \(.metadata.name)") else . end
| del(.metadata.creationTimestamp, .metadata.generation, .metadata.managedFields,
      .metadata.resourceVersion, .metadata.uid, .status)
| .spec.parameters.openAPIV3Schema.properties.cache = {
    type: "object",
    default: {mirror: {enabled: true}, layers: {mode: "reuse"}},
    description: "Build cache configuration. mirror.enabled controls upstream image pull-through caching via a mounted registries.conf. layers.mode controls layer cache behavior: disabled, reuse, or rebuild.",
    properties: {
      mirror: {type: "object", default: {enabled: true}, properties: {enabled: {
        type: "boolean", default: true,
        description: "Pull upstream builder, run, lifecycle, and base images through the workflow-plane cache registry when available"}}},
      layers: {type: "object", default: {mode: "reuse"}, properties: {mode: {
        type: "string", default: "reuse", enum: ["disabled", "reuse", "rebuild"],
        description: "Layer cache mode: disabled skips cache, reuse reads and writes cache, rebuild ignores existing cache and writes a fresh cache"}}}
    }
  }
| .spec.runTemplate.spec.arguments.parameters |=
    ([.[] | select(.name != "build-cache" and .name != "cache-layers-mode")] + [
      {name: "build-cache", value: "build-cache.openchoreo-workflow-plane.svc.cluster.local:5100"},
      {name: "cache-layers-mode", value: "${parameters.cache.layers.mode}"}])
| .spec.runTemplate.spec.templates[0].steps[1][0].arguments.parameters |=
    ([.[] | select(.name != "build-cache" and .name != "cache-layers-mode")] + [
      {name: "build-cache", value: "{{workflow.parameters.build-cache}}"},
      {name: "cache-layers-mode", value: "{{workflow.parameters.cache-layers-mode}}"}])
| .spec.resources = ([(.spec.resources // [])[] | select(.id != "build-registries-conf")] + [{
    id: "build-registries-conf",
    includeWhen: "${parameters.cache.mirror.enabled}",
    template: {apiVersion: "v1", kind: "ConfigMap",
      metadata: {name: "${metadata.workflowRunName}-registries-conf", namespace: "${metadata.namespace}"},
      data: {"mirrors.conf": $conf}}}])
