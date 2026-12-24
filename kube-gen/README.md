# kube-gen

Writes Blood types from Kubernetes' OpenAPI description, or from CRDs. It does the job of Go's code generators, or
kube-rs's `k8s-openapi` and `kopium`. The types in [`kube/generated`](../kube/generated/) came from it.

```sh
blood build kube_gen.main -o ./kube-gen

# Built-in kinds, for your cluster's version
kubectl get --raw /openapi/v2 > swagger.json
./kube-gen --out mytypes --namespace my --openapi swagger.json storage/v1/VolumeAttachment

# A CRD
kubectl get crd certificates.cert-manager.io -o yaml > certificates.yaml
./kube-gen --out mytypes --namespace my --crd certificates.yaml
```

## What the types look like

- `podIP` becomes `pod_ip`, and a name that is a Blood keyword gets an underscore: `type_`.
- Optional fields are `Option`, except that an absent list or map is an empty one.
- A quantity such as `500m` and a time are text. `kube.Quantity.parse` reads the first. Fields that can hold anything, or that contain themselves, are
  `kube.Json`.

## Limits

- Generate everything that shares types in one run, because each run is separate.
- A broken generated file in the workspace stops `kube-gen` itself from building. Delete it and generate again.
- It only goes from CRDs to Blood. For the other way, see [`kube.crd`](../kube/#your-own-types).
