# Versioned Go Control Plane

Releases of Envoy's [go-control-plane](https://github.com/envoyproxy/go-control-plane) pinned to a specific Envoy version. For a chosen go-control-plane version and Envoy version, the Envoy protos are generated from that Envoy release and published together under the module path `github.com/CloudNativeWorks/versioned-go-control-plane`.

## Tags

| Module | Tag | Example |
|---|---|---|
| go-control-plane (root) | `<go-control-plane version>-<envoy version>` | `v0.15.0-v1.40.2` |
| Envoy protos | `envoy/<envoy version>` | `envoy/v1.40.2` |
| Rate limit protos | `ratelimit/<envoy version>` | `ratelimit/v1.40.2` |
| Contrib protos | `contrib/<envoy version>` | `contrib/v1.40.2` |

Releases made before v0.15.0-v1.40.2 use the older `<go-control-plane version>-envoy<envoy version>` form (e.g. `v0.14.0-envoy1.40.2`). They stay published as they are.

## How to use

```
go get github.com/CloudNativeWorks/versioned-go-control-plane@v0.15.0-v1.40.2
go get github.com/CloudNativeWorks/versioned-go-control-plane/envoy@v1.40.2
```

## Publishing a release

Run the **Generate Versioned Go Control Plane** workflow with the upstream go-control-plane version and the Envoy version:

```
gh workflow run versioned-control-plane.yml \
  -R CloudNativeWorks/versioned-go-control-plane \
  -f control_plane_version=v0.15.0 -f envoy_version=v1.40.2
```

Published tags are never moved. The Go module proxy and sum.golang.org keep the content of a tag forever once it has been fetched, so moving a tag breaks every build that fetches it directly from GitHub (checksum mismatch). The workflow therefore:

- fails if the release tag already exists;
- reuses the `envoy/`, `ratelimit/` and `contrib/` modules that already have a release for the Envoy version, unchanged, and leaves their tags alone. `envoy` and `ratelimit` must match what the module proxy serves for those tags, or the run fails;
- generates and tags only the modules that have no release yet;
- writes the root `go.mod` to require `envoy` and `ratelimit` at the Envoy version, then builds and vets the tree, and builds it again the way a consumer resolves it (from the module proxy, without local replaces).

The assembly and checks are in `scripts/assemble.sh`. To check a release locally before running the workflow (needs `go` and an authenticated `gh`):

```
git clone --depth 1 --branch v0.15.0 https://github.com/envoyproxy/go-control-plane.git /tmp/gcp
scripts/assemble.sh prepare  /tmp/gcp v1.40.2
scripts/assemble.sh finalize /tmp/gcp v1.40.2
```

Local checks work only for an Envoy version that already has an `envoy/` release; generating new protos needs Envoy's build image and runs in the workflow.
