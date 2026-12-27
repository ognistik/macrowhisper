# Releasing Macrowhisper

[Documentation index](../README.md)

The release helper keeps builds inside the repository, builds the static editor,
signs and notarizes the standalone executable, packages the executable with its
JSON schema and editor resources, and prepares the installer, Homebrew formula,
and GitHub release.

Run the commands in this guide from the repository root. For the signed local
binary used for manual testing, including its stable output path and signature
checks, see the [development build and test guide](README.md).

## One-time setup

The release commands require Xcode's build tools, Node/npm for the pinned editor
build, a Developer ID Application signing identity, a Keychain notary profile,
authenticated GitHub CLI access, and the sibling Homebrew formula repository.
The script checks its required commands before drafting a release.

Copy `.release.env.example` to `.release.env`, fill in the signing identity and
Keychain notary profile, and make sure `.release.env` is listed in
`.git/info/exclude`.

The Homebrew formula is expected at `../homebrew-formulae/macrowhisper.rb` by
default. Set `HOMEBREW_FORMULA` in `.release.env` if it lives elsewhere.

The draft preflight contacts Apple's notary service before building. If Apple
reports that a required agreement is missing or expired, accept the pending team
agreement in the Apple developer account before retrying.

## Editor release verification

Before the first editor-enabled release, build a fresh signed manual-test binary
from the release candidate and verify its designated requirement, Developer ID
identity, schema, and bundled editor assets using the
[development build procedure](README.md#signed-xcode-build-for-manual-testing).
In an explicitly authorized isolated runtime session, verify `-e` and `-eu`
with Safari and a Chromium browser; normal, occupied, and changed preferred
ports; disabling and re-enabling the editor while automation continues; a save
during listener handoff; disconnection and draft recovery; and
the running editor's loopback-only, authenticated-read/write, Origin/Host, and
same-user bootstrap boundaries. Then check keyboard-only and VoiceOver use,
light and dark appearances, narrow layout, and 200% browser zoom. The
[editor development notes](web-editor-plan.md#editor-access-boundary) give the
scope and the documented localhost impersonation limitation.

A different local process deliberately serving the old editor address while
Macrowhisper is stopped, followed by a user visit to that process's page, is
outside this release's threat model. Record it as a limitation; it does not
block release verification or require a new browser approval, extension,
Keychain trust, or launcher design. Keep the CLI-only `-e`/`-eu` opening flow.

## Release workflow

Start on `main` with a clean Macrowhisper working tree and a clean Homebrew
formula repository, except for the uncommitted editor-layout migration
described below when preparing its first release. `prepare` rejects any other
branch, an equal or older version, or a version already in the changelog. The
changelog must have an `UNRELEASED` section. Choose the intended new version as
three numeric components without the `v` prefix; `2.1.2` below is an example,
not a fixed release target:

```sh
RELEASE_VERSION=2.1.2
scripts/release.sh prepare "$RELEASE_VERSION"
```

`prepare` moves the current unreleased notes into a dated version section,
updates `APP_VERSION` in `src/macrowhisper/main.swift`, and updates the version
and seeded description in the root `versions.json`. Review those three files
and shorten the description for the update dialog. These are local changes;
preparation does not build or publish anything.

Preview the exact user-facing update dialog with:

```sh
scripts/release.sh preview
```

The preview uses `macrowhisper` from `PATH`. To choose an existing local binary,
pass `--binary /absolute/path/to/macrowhisper` or set `MACROWHISPER_BIN`.

Run a non-mutating preflight if desired:

```sh
scripts/release.sh draft "$RELEASE_VERSION" --dry-run
```

The dry run still performs external preflight checks, including GitHub CLI
authentication/release lookup and an Apple notary profile history request. It
does not build, sign, notarize, package, create a GitHub draft, or update the
formula.

Before drafting, the only allowed Macrowhisper working-tree changes are the
prepared `CHANGELOG.md`, `versions.json`, `scripts/install.sh`,
`scripts/release.sh`, and `src/macrowhisper/main.swift`. The script and installer
changes must be the reviewed release-tooling changes for that release; do not
use this allowlist to hide unrelated edits. Keep the installer and formula on the published version and checksum until
the draft creates the new archive. The new installer expects the nested editor
layout, so use an isolated fixture archive when testing it before drafting.
Keep the combined changes local until publication. Pushing the new
`versions.json` or Alfred workflow version to `main` early can notify users
before the matching release exists.

Build, sign, notarize, package, and create the GitHub draft:

```sh
scripts/release.sh draft "$RELEASE_VERSION"
```

The draft first runs `npm --prefix editor ci` and
`npm --prefix editor run build`, then verifies `.build/editor/index.html` and
its non-empty `assets/` directory. Xcode's Release phase copies that exact
editor tree into the product beside the binary. The draft then builds a
universal `arm64`/`x86_64` executable, signs and notarizes it, verifies its
reported version and signature, verifies the copied editor resources, and
packages the result. It updates the installer version/checksum and the sibling
Homebrew formula, then creates and pushes `release/vVERSION` with a release
commit and creates the GitHub draft against that branch. The formula changes
remain uncommitted until publication.

Before contacting GitHub or Apple's notary service, draft preflight checks that
the sibling Homebrew formula installs the nested binary, schema, and editor
paths and tests for the editor entry point and built assets. For the first
editor-enabled release, keep the migration to those paths as the only
uncommitted change in the formula repository. Preflight checks that the
committed formula still targets the old flat archive, the prepared formula
keeps its current URL, checksum, and version test, and the rest of the formula
is unchanged. Do not commit the new install layout until its matching archive
exists. Drafting then updates the formula URL, checksum, and version test for
that archive; publication commits the formula together with the release.

For later releases, the formula may already have the nested layout committed.
It must be clean before drafting, and the helper leaves its new version,
checksum, and URL uncommitted until publication.

The final archive contains exactly these top-level paths (directory entries may
also be present):

```text
bin/macrowhisper
share/macrowhisper/macrowhisper-schema.json
share/macrowhisper/editor/index.html
share/macrowhisper/editor/assets/...
```

The release helper rejects any other archive path and requires at least one
editor asset file. This layout is deliberately independent of the current
working directory: the daemon resolves resources from the executable's
Homebrew-style prefix (including a resolved Homebrew symlink).

### Homebrew formula expectations

The formula lives in the separate `homebrew-formulae` repository. Check that
its local `main` matches the published formula before applying the layout
migration. Drafting changes its download metadata locally. Publishing commits
and pushes the formula after the matching GitHub archive is available.
The formula's `def install` must install the nested paths explicitly:

```ruby
def install
  bin.install "bin/macrowhisper"
  share_dir = share/"macrowhisper"
  share_dir.install "share/macrowhisper/macrowhisper-schema.json"
  share_dir.install "share/macrowhisper/editor"
end
```

The formula test should continue checking the version/help/config command and
also assert that
`share/"macrowhisper/editor/index.html"` and at least one file below
`share/"macrowhisper/editor/assets"` exist. The URL and SHA-256 must match the
archive generated at `.build/release/vVERSION/macrowhisper-VERSION-macos.tar.gz`.
Do not flatten the archive paths or copy editor files into `bin`.

The script installer uses the same tree. With its default `BIN_DIR` it installs
the binary at `/usr/local/bin/macrowhisper` and resources at
`/usr/local/share/macrowhisper`; with a custom absolute `BIN_DIR`, it uses the
parent prefix and preserves spaces in the path. It verifies the archive checksum
and required paths before staging an upgrade. An upgrade moves the legacy
schema formerly installed beside the binary into the same rollback staging area
before installing the shared resource tree. Keep the version and hash lines in
`scripts/install.sh` synchronized with the release archive.

Review the draft release, its `vVERSION` title and tag, the release notes, and the
uploaded archive. Publishing is a separate, explicit action:

```sh
scripts/release.sh publish "$RELEASE_VERSION"
```

Publish from the clean `release/vVERSION` branch, with exactly the expected
formula file modified in the sibling repository. The command asks for
confirmation unless `--yes` is supplied. It checks that remote `main` remains
an ancestor of the release branch, publishes the draft, fast-forwards and
pushes `main`, commits and pushes the formula update, and deletes the temporary
local and remote release branches.

## Recovery notes

The temporary `release/vVERSION` branch keeps published `main` metadata from
notifying users before the release exists. If drafting is interrupted, inspect
the current branch, both repositories' changes, any GitHub draft, and
`.build/release/vVERSION` before rerunning or cleaning up. The branch is created
late in drafting, after building and updating the local formula. A failed run
can therefore leave local changes even when no release branch exists yet.

Drafting recreates its version-specific build directory and rejects an existing
release branch or GitHub release. Publishing performs several external steps
in sequence; if it fails partway through, inspect which steps completed before
retrying. Do not assume the entire operation rolled back.

The final archive, release notes, checksum, and notarization response remain under
`.build/release/vVERSION` for inspection. A package failure before installer
metadata or the release commit leaves the existing installed binary/resources
untouched. If an installed update must be rolled back, stop the service if it is
running, retain the prior archive and its matching version/hash, and rerun that
prior archive's installer with the intended `BIN_DIR`; the release helper does
not perform installation or service changes. Resource and binary replacement is
staged together, and a failed installer replacement restores the previous owned
pair.
