#!/usr/bin/env bash
# Assembles one versioned-go-control-plane release tree from an upstream
# go-control-plane checkout. The release workflow runs it; it also runs
# locally (macOS or Linux) to check a release before the workflow is started.
#
#   scripts/assemble.sh prepare  <go-control-plane-dir> <envoy-version>
#   scripts/assemble.sh finalize <go-control-plane-dir> <envoy-version>
#
# prepare
#   Renames the upstream module path in every .go file and in the root
#   go.mod. For each module (envoy, ratelimit, contrib) that already has a
#   release for this Envoy version, the upstream directory is REMOVED and
#   replaced with that release's tarball, and the result must be identical to
#   what the Go module proxy serves for the existing tag. Existing module tags
#   are immutable: the proxy and sum.golang.org already recorded them, so a
#   release only ever reuses them, never re-tags them.
#   Writes <module>_exists=true|false to $GITHUB_OUTPUT when it is set.
#
# finalize
#   Points the root go.mod at our envoy and ratelimit modules at this Envoy
#   version, tidies it and verifies the tree: no upstream module path left,
#   everything builds and vets, and, when the envoy module is already
#   published, the root module also builds the way a consumer resolves it
#   (from the module proxy, without the local replace directives).
#
# Needs: go, gh (authenticated, or GH_TOKEN), perl, tar, diff.
set -euo pipefail

REPO="CloudNativeWorks/versioned-go-control-plane"
BASE="github.com/${REPO}"
UPSTREAM="github.com/envoyproxy/go-control-plane"
PROXY="${VGCP_GOPROXY:-https://proxy.golang.org}"
MODULES=(envoy ratelimit contrib)

die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*"; }

[ $# -eq 3 ] || die "usage: $0 prepare|finalize <go-control-plane-dir> <envoy-version>"
cmd=$1
[ -d "$2" ] || die "directory not found: $2"
dir=$(cd "$2" && pwd)
envoy=$3
[[ "$envoy" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "envoy version must look like v1.40.2, got: $envoy"

export GOWORK=off

release_exists() { gh release view "$1" --repo "$REPO" >/dev/null 2>&1; }

output() {
	echo "$1"
	if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1" >>"$GITHUB_OUTPUT"; fi
}

# proxy_module_dir prints the directory of <module>@<version> as the module
# proxy serves it, downloaded into the module cache and checked against
# sum.golang.org.
proxy_module_dir() {
	local tmp
	tmp=$(mktemp -d)
	printf 'module vgcpcheck\n\ngo 1.21\n' >"$tmp/go.mod"
	(cd "$tmp" && GOFLAGS=-mod=mod GOPROXY="$PROXY" go mod download -json "$1@$2") |
		sed -n 's/^[[:space:]]*"Dir": "\(.*\)",$/\1/p'
	rm -rf "$tmp"
}

# restore_module <name> <strict>: strict=true for the modules the root
# go.mod requires (envoy, ratelimit): their released content must equal the
# module proxy's, since that is what every consumer builds against.
restore_module() {
	local name=$1 strict=$2 tag="$1/$envoy" tmp pdir
	if ! release_exists "$tag"; then
		log "$tag has no release: it will be generated"
		output "${name}_exists=false"
		return
	fi
	log "$tag is released: reusing it unchanged"
	tmp=$(mktemp -d)
	gh release download "$tag" --repo "$REPO" --dir "$tmp" >/dev/null
	tar -xzf "$tmp"/*.tar.gz -C "$tmp"
	[ -d "$tmp/$name" ] || die "$tag tarball has no $name/ directory"
	# Remove the upstream copy first: copying over it would leave behind
	# files that exist only in the newer upstream protos.
	rm -rf "${dir:?}/$name"
	cp -R "$tmp/$name" "$dir/$name"
	rm -rf "$tmp"

	pdir=$(proxy_module_dir "$BASE/$name" "$envoy")
	[ -n "$pdir" ] || die "the module proxy has no $BASE/$name@$envoy"
	# The proxy zip adds the repository LICENSE to a nested module; nothing
	# else may differ.
	if diff -r -q -x LICENSE "$pdir" "$dir/$name" >/dev/null; then
		log "$tag matches the module proxy"
	else
		diff -r -q -x LICENSE "$pdir" "$dir/$name" | head -20 >&2 || true
		if [ "$strict" = true ]; then
			die "$tag release tarball differs from what the module proxy serves for it"
		fi
		# contrib is not required by the root module, so consumers of a
		# release never resolve it through this tag; report and go on.
		echo "warning: $tag release tarball differs from what the module proxy serves for it (not required by the root module)" >&2
	fi
	output "${name}_exists=true"
}

prepare() {
	log "renaming $UPSTREAM -> $BASE"
	find "$dir" -type f -name '*.go' -not -path '*/.git/*' \
		-exec perl -pi -e "s|\\Q${UPSTREAM}\\E|${BASE}|g" {} +
	perl -pi -e "s|\\Q${UPSTREAM}\\E|${BASE}|g" "$dir/go.mod"
	restore_module envoy true
	restore_module ratelimit true
	restore_module contrib false
}

verify() {
	cd "$dir"
	log "verifying $dir"

	if grep -n "$UPSTREAM" go.mod; then
		die "root go.mod still names $UPSTREAM"
	fi
	local m v
	for m in envoy ratelimit; do
		v=$(go list -m -f '{{.Version}}' "$BASE/$m")
		[ "$v" = "$envoy" ] || die "root go.mod requires $BASE/$m $v, want $envoy"
	done
	for m in "${MODULES[@]}"; do
		[ -f "$m/go.mod" ] || continue
		v=$(cd "$m" && go list -m -f '{{.Path}}')
		[ "$v" = "$BASE/$m" ] || die "$m/go.mod declares module $v, want $BASE/$m"
	done

	local leaked
	leaked=$(go list -deps -f '{{.ImportPath}}' ./... | grep "^${UPSTREAM}" || true)
	[ -z "$leaked" ] || die "packages still import $UPSTREAM: $leaked"

	go build ./...
	go vet ./pkg/...
	log "root module builds and vets"

	if release_exists "envoy/$envoy"; then
		local tmp
		tmp=$(mktemp -d)
		cp go.mod "$tmp/consumer.mod"
		cp go.sum "$tmp/consumer.sum"
		go mod edit -modfile="$tmp/consumer.mod" \
			-dropreplace="$BASE/envoy" -dropreplace="$BASE/ratelimit"
		GOFLAGS=-mod=mod GOPROXY="$PROXY" go build -modfile="$tmp/consumer.mod" ./...
		rm -rf "$tmp"
		log "root module builds against the published envoy/$envoy and ratelimit/$envoy"
	else
		log "envoy/$envoy is not published yet: consumer build skipped"
	fi
}

finalize() {
	cd "$dir"
	log "pointing go.mod at envoy/$envoy and ratelimit/$envoy"
	go mod edit \
		-require="$BASE/envoy@$envoy" -require="$BASE/ratelimit@$envoy" \
		-replace="$BASE/envoy=./envoy" -replace="$BASE/ratelimit=./ratelimit"
	go mod tidy
	verify
}

case "$cmd" in
prepare) prepare ;;
finalize) finalize ;;
*) die "unknown command: $cmd (want prepare or finalize)" ;;
esac
