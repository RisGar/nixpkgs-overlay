#!/usr/bin/env python3
import base64
import glob
import io
import json
import os
import re
import shutil
import subprocess
import tarfile
import tempfile
import urllib.request


def get_latest_release(owner, repo):
    url = f"https://api.github.com/repos/{owner}/{repo}/releases/latest"
    req = urllib.request.Request(url, headers={"User-Agent": "nix-update-script"})
    try:
        with urllib.request.urlopen(req) as response:
            data = json.loads(response.read())
            return data.get("tag_name")
    except Exception:
        return None


def get_release_assets(owner, repo, tag):
    """The `assets` entries of one release, or [] if they cannot be listed."""
    url = f"https://api.github.com/repos/{owner}/{repo}/releases/tags/{tag}"
    req = urllib.request.Request(url, headers={"User-Agent": "nix-update-script"})
    try:
        with urllib.request.urlopen(req) as response:
            data = json.loads(response.read())
        return data.get("assets") or []
    except Exception:
        return []


def changed_segment(old, new):
    """The differing middle of two strings sharing a prefix and a suffix.

    `(old_seg, new_seg)` is empty for both when the strings are equal.
    """
    i = 0
    while i < min(len(old), len(new)) and old[i] == new[i]:
        i += 1
    j = 0
    while j < min(len(old), len(new)) - i and old[-1 - j] == new[-1 - j]:
        j += 1
    return old[i : len(old) - j], new[i : len(new) - j]


def release_asset_url(url_str, owner, repo, tag, current_version, latest_version):
    """The URL of the same asset in a newer release.

    Rewriting the version inside the URL is only a guess: release asset names
    carry more than the version, such as the short commit
    (Lightning-0.9.8-c04ea54-macos-arm64.zip), and no version-derived rewrite
    can produce that. The release's own asset list is authoritative -- the
    name with the version bumped is looked up among it -- and because that
    commit is new in every release, the lookup also accepts an asset whose
    name matches apart from a single "-"-delimited token (the one upstream
    stamps next to the version), as long as only one asset does. Assets named
    after the version alone take the exact path. Without a hit, the guess
    stands: that is what the URL rewrite produced before this lookup existed.
    """
    guess = url_str.replace(current_version, latest_version)
    name = guess.rsplit("/", 1)[-1]
    assets = get_release_assets(owner, repo, tag)
    for asset in assets:
        if asset.get("name") == name:
            return asset.get("browser_download_url") or guess

    want = name.split("-")
    near = []
    for asset in assets:
        candidate = (asset.get("name") or "").split("-")
        if len(candidate) != len(want):
            continue
        if sum(1 for c, w in zip(candidate, want) if c != w) == 1:
            near.append(asset)
    if len(near) == 1 and near[0].get("browser_download_url"):
        return near[0]["browser_download_url"]
    return guess


def get_latest_commit(owner, repo):
    url = f"https://api.github.com/repos/{owner}/{repo}/commits"
    req = urllib.request.Request(url, headers={"User-Agent": "nix-update-script"})
    try:
        with urllib.request.urlopen(req) as response:
            data = json.loads(response.read())
            return data[0]["sha"]
    except Exception:
        return None


def version_key(version):
    """Sortable key for a version string (semver-ish).

    Components are split on ".", "-" and "+" and mapped to (number, suffix)
    pairs, so "3.0.0" > "2.1.1" and "1.2" < "1.2.1". Suffixes sort before
    "~" (the stand-in for a missing suffix), so prereleases compare older
    than the release they precede: "3.0.0-rc1" < "3.0.0". Purely
    alphabetic leading labels like "release-" are ignored.
    """
    key = []
    for comp in re.split(r"[.\-+]", str(version).lower().lstrip("vV")):
        if not comp:
            continue
        m = re.match(r"(\d*)(.*)", comp)
        key.append((int(m.group(1) or "0"), m.group(2) or "~"))
    while key and key[0][0] == 0 and key[0][1] != "~":
        key.pop(0)
    return key


VERSION_TAG_RE = re.compile(r"^[vV]?\d+\.\d+")


def is_older_version(candidate, current):
    """True if `candidate` is strictly older than `current` (semver-ish).

    Only compares strings that look like version tags ("3.0.0", "v2.1.1",
    "3.0.0-rc1"); anything else (commit hashes, "nightly") keeps the
    previous update behavior.
    """
    if not VERSION_TAG_RE.match(str(candidate)) or not VERSION_TAG_RE.match(
        str(current)
    ):
        return False
    cand, cur = version_key(candidate), version_key(current)
    for i in range(max(len(cand), len(cur))):
        a = cand[i] if i < len(cand) else (0, "~")
        b = cur[i] if i < len(cur) else (0, "~")
        if a != b:
            return a < b
    return False


def prefetch_hash(owner, repo, rev):
    cmd = ["nix", "run", "nixpkgs#nix-prefetch-github", "--", owner, repo, "--rev", rev]
    result = subprocess.run(cmd, capture_output=True, text=True, check=True)
    data = json.loads(result.stdout)
    return data["hash"]


def get_pypi_sdist(pname, version=None):
    """Return (version, sdist_url) for a PyPI project's source tarball.

    Without `version` the newest release is used. Returns (None, None) if the
    project or its sdist cannot be resolved (offline, renamed, wheels only).
    """
    endpoint = (
        f"https://pypi.org/pypi/{pname}/{version}/json"
        if version
        else f"https://pypi.org/pypi/{pname}/json"
    )
    req = urllib.request.Request(endpoint, headers={"User-Agent": "nix-update-script"})
    try:
        with urllib.request.urlopen(req) as response:
            data = json.loads(response.read())
    except Exception:
        return None, None
    resolved = version or data["info"]["version"]
    for f in data["urls"]:
        if f.get("packagetype") == "sdist" and f["filename"].endswith(".tar.gz"):
            return resolved, f["url"]
    return resolved, None


def parse_fetchpypi(content):
    """Extract (pname, version) from the `fetchPypi { ... }` call in a file.

    The fetchPypi pname is the *PyPI project name*, which often differs from
    the derivation's pname (e.g. jellyfin_mpv_shim vs jellyfin-mpv-shim) and
    is what the sdist URL is built from. `version` is None when the call uses
    `inherit version;`.
    """
    match = re.search(r"fetchPypi\s*\{([^{}]*)\}", content, re.S)
    if not match:
        return None, None
    body = match.group(1)
    pname = re.search(r'pname\s*=\s*"([^"]+)"', body)
    version = re.search(r'version\s*=\s*"([^"]+)"', body)
    return (pname.group(1) if pname else None), (version.group(1) if version else None)


def declared_rev(content, version):
    """The rev/tag a file pins through its `version`, e.g. "v1.38.1".

    Packages commonly write `rev = "v${version}"` or `tag = "v${version}"`, so
    the rev the file means is derived from the version it declares -- not from
    whatever the default branch points at. Returns None when the rev is spelled
    out literally instead.
    """
    if not version:
        return None
    match = re.search(
        r'(?:rev|tag)\s*=\s*"([^"]*)\$\{[^}]*version[^}]*\}([^"]*)"', content
    )
    if not match:
        return None
    return f"{match.group(1)}{version}{match.group(2)}"


def prefetch_url_hash(url, unpack=False):
    cmd = ["nix", "store", "prefetch-file", "--json"]
    if unpack:
        # `fetchzip` hashes the unpacked tree, so the archive has to be
        # unpacked here as well or the hash would not match it.
        cmd.append("--unpack")
    cmd.append(url)
    result = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if result.returncode == 0:
        return json.loads(result.stdout)["hash"]
    return None


# A repository archive fetched at one of its tags. Tangled, gitea, codeberg and
# forgejo all serve `<remote>/archive/<ref>.tar.gz`, and a package hosted there
# has no release API to ask -- the repository's tags are what it can follow.
ARCHIVE_URL_RE = re.compile(
    r"(?P<remote>https?://[^\"\s]+?)/archive/(?P<ref>[^/\"]+)"
    r"\.(?:tar\.gz|tgz|tar\.xz|txz|tar\.bz2|zip)$"
)


def archive_source(content, evaluated_url):
    """(url, remote, ref) of the repository archive a file fetches, or None.

    The URL the file spells out is preferred over the one the fetcher reports:
    a host that redirects (tangled serves a repository by DID) makes the fetched
    URL point at the redirect target, while the file's own names the repository
    whose tags the update follows.
    """
    candidates = re.findall(r'"(https?://[^"\s]+/archive/[^"\s]+)"', content)
    if evaluated_url:
        candidates.append(evaluated_url)
    for url in candidates:
        match = ARCHIVE_URL_RE.search(url)
        if match:
            return url, match.group("remote"), match.group("ref")
    return None


# A tarball fetched straight from the npm registry, together with the hash
# pinned next to it. The URL usually spells the version as `${version}`, so
# the version is bumped through the file's own `version` attribute while only
# the hash is rewritten in place.
NPM_FETCHURL_RE = re.compile(
    r'url = "(?P<url>https://registry\.npmjs\.org/'
    r'(?P<name>@[^/"]+/[^/"]+|[^/@"]+)/-/[^"]+\.tgz)";'
    r"(?P<gap>\s*)hash = \"(?P<hash>sha256-[^\"]+)\""
)


def get_npm_latest(pname):
    """The (version, tarball_url) the npm registry tags as `latest`.

    The registry is the upstream of an npm-installed CLI -- the project's
    GitHub releases may lag it or be prereleases only -- so its `latest`
    dist-tag is what such a package tracks.
    """
    req = urllib.request.Request(
        f"https://registry.npmjs.org/{pname}",
        headers={"User-Agent": "nix-update-script"},
    )
    try:
        with urllib.request.urlopen(req) as response:
            data = json.loads(response.read())
    except Exception:
        return None, None
    latest = (data.get("dist-tags") or {}).get("latest")
    if not latest:
        return None, None
    version = (data.get("versions") or {}).get(latest) or {}
    return latest, (version.get("dist") or {}).get("tarball")


def npm_lockfile(tarball_url):
    """A package-lock.json for the release behind `tarball_url`, or None.

    The published tarball ships no lockfile, and its devDependencies point at
    unpublished @deepseek-ai packages (the registry answers E404), so the lock
    is generated against the same stripped manifest the build uses -- npm is
    taken from nixpkgs because the script runs with nothing but nix in scope.
    """
    try:
        with urllib.request.urlopen(tarball_url) as response:
            tarball = response.read()
    except Exception as e:
        print(f"Failed to download {tarball_url}: {e}")
        return None

    tmp = tempfile.mkdtemp(prefix="update-py-npm-")
    try:
        with tarfile.open(fileobj=io.BytesIO(tarball), mode="r:gz") as archive:
            archive.extractall(tmp)
        roots = [d for d in os.listdir(tmp) if os.path.isdir(os.path.join(tmp, d))]
        if len(roots) != 1:
            print(f"Unexpected layout in {tarball_url}: {roots}")
            return None
        root = os.path.join(tmp, roots[0])

        manifest = os.path.join(root, "package.json")
        with open(manifest, "r") as f:
            pkg = json.load(f)
        pkg.pop("devDependencies", None)
        with open(manifest, "w") as f:
            json.dump(pkg, f, indent=2)

        nodejs = subprocess.run(
            ["nix", "build", "--no-link", "--print-out-paths", "nixpkgs#nodejs"],
            capture_output=True,
            text=True,
            check=False,
        )
        if nodejs.returncode != 0:
            print(f"Failed to get nodejs: {nodejs.stderr.strip()}")
            return None
        npm = os.path.join(nodejs.stdout.strip(), "bin", "npm")

        result = subprocess.run(
            [
                npm,
                "install",
                "--package-lock-only",
                "--ignore-scripts",
                "--no-audit",
                "--no-fund",
            ],
            cwd=root,
            capture_output=True,
            text=True,
            env={**os.environ, "HOME": tmp},
        )
        if result.returncode != 0:
            print(f"Failed to generate package-lock.json: {result.stderr.strip()[:400]}")
            return None
        with open(os.path.join(root, "package-lock.json"), "r") as f:
            return f.read()
    except Exception as e:
        print(f"Failed to generate package-lock.json: {e}")
        return None
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


# Fixed-output hashes that cover a fetched dependency tree. Unlike `src`, their
# values cannot be derived from upstream metadata -- nix has to run the fetcher
# to learn them. Each attribute maps to the markers its derivation name carries
# (see nixpkgs' build-support/{go,rust,node}), so a mismatch reported for some
# *other* fixed-output derivation -- a stale `src`, say -- is not mistaken for
# the one being probed.
FOD_HASH_ATTRS = {
    "vendorHash": ("go-modules",),
    "cargoHash": ("-vendor", "cargo-deps"),
    "npmDepsHash": ("npm-deps",),
}

# A valid sha256 SRI that can never match, used to make nix report the hash it
# actually computed for a fixed-output derivation.
FAKE_HASH = "sha256-" + base64.b64encode(b"\x00" * 32).decode()

FOD_MISMATCH_RE = re.compile(
    r"fixed-output derivation '([^']+)':.*?got:\s*(sha256-[A-Za-z0-9+/=]+)", re.S
)


def probe_fod_hash(filepath, pkg_name, attr, content):
    """Return the hash nix computes for `attr` in `content`, or None.

    The build runs on a throwaway copy of the tree (with `attr` set to a bogus
    hash) so the file in the repository is never left holding a dummy value,
    and the real hash is read back from the mismatch nix reports -- the same
    procedure the nixpkgs manual describes for `vendorHash`.
    """
    if not pkg_name or attr not in FOD_HASH_ATTRS:
        return None
    pinned = re.search(rf'{attr} = "([^"]+)"', content)
    if not pinned:
        return None

    tmp = tempfile.mkdtemp(prefix="update-py-")
    try:
        root = os.path.join(tmp, "tree")
        shutil.copytree(
            ".",
            root,
            symlinks=True,
            ignore=shutil.ignore_patterns(".git", ".jj", ".reasonix", "result*"),
        )
        with open(os.path.join(root, filepath), "w") as f:
            f.write(content.replace(pinned.group(0), f'{attr} = "{FAKE_HASH}"'))

        expr = (
            f"(builtins.getFlake {json.dumps(os.path.abspath(root))})"
            f".packages.${{builtins.currentSystem}}.{pkg_name}"
        )
        result = subprocess.run(
            ["nix", "build", "--no-link", "--impure", "--expr", expr],
            capture_output=True,
            text=True,
        )
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    markers = FOD_HASH_ATTRS[attr]
    for derivation, got in FOD_MISMATCH_RE.findall(result.stdout + result.stderr):
        if any(marker in os.path.basename(derivation) for marker in markers):
            return got
    return None


def get_latest_git_tag(url):
    cmd = ["git", "ls-remote", "--tags", url]
    result = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        return None, None
    tags = []
    for line in result.stdout.strip().split("\n"):
        if not line:
            continue
        parts = line.split("\t")
        if len(parts) != 2:
            continue
        rev, ref = parts
        if ref.endswith("^{}"):
            continue
        tags.append((ref.replace("refs/tags/", ""), rev))
    if not tags:
        return None, None
    # Highest version wins, so we never "update" to an older tag.
    best_tag, best_rev = max(tags, key=lambda t: version_key(t[0]))
    return best_tag, best_rev


def get_all_pkg_info():
    expr = """
    with builtins;
    let
      flake = getFlake (toString ./.);
      pkgs = flake.packages.${currentSystem};
      getInfo = name: p: let src = if p ? src then p.src else null; in {
        inherit name;
        pname = p.pname or p.name or null;
        version = p.version or null;
        src = if src != null then {
          owner = src.owner or null;
          repo = src.repo or null;
          rev = src.rev or null;
          hash = src.outputHash or null;
          url = src.url or null;
          urls = src.urls or null;
        } else null;
      };
    in mapAttrs getInfo pkgs
    """
    cmd = ["nix", "eval", "--json", "--impure", "--expr", expr]
    res = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if res.returncode != 0:
        print("Failed to evaluate flake packages!")
        return {}
    return json.loads(res.stdout)


def get_pkg_data_for_file(filepath, all_data):
    base = os.path.basename(filepath)
    name = (
        os.path.basename(os.path.dirname(filepath))
        if base == "default.nix"
        else base.replace(".nix", "")
    )
    if name in all_data:
        return all_data[name]
    for v in all_data.values():
        if v.get("pname") == name or v.get("pname") == name.replace("-", "_"):
            return v
    return None


def get_pkg_info_from_file(filepath):
    """Source metadata for one package file, evaluated on its own.

    The flake's package set only carries what the current system can build, so
    a package for another platform -- margin is linux-only -- has no entry
    there, and its source would never be followed. Evaluating the file directly
    still finds it. A file that needs an argument the flake's overlay supplies
    (`nix-gleam`, a `src` another package pins) fails to evaluate this way and
    comes back as unknown, which leaves it untouched.
    """
    expr = f"""
    let
      flake = builtins.getFlake (toString ./.);
      pkgs = flake.inputs.nixpkgs.legacyPackages.${{builtins.currentSystem}};
      getInfo = p: let src = p.src or null; in {{
        name = p.name or null;
        pname = p.pname or null;
        version = p.version or null;
        src = if src != null then {{
          owner = src.owner or null;
          repo = src.repo or null;
          rev = src.rev or null;
          hash = src.outputHash or null;
          url = src.url or null;
          urls = src.urls or null;
        }} else null;
      }};
      probe = builtins.tryEval (
        getInfo (pkgs.callPackage (flake.outPath + {json.dumps("/" + filepath)}) {{ }})
      );
    in
    if probe.success then probe.value else null
    """
    res = subprocess.run(
        ["nix", "eval", "--json", "--impure", "--expr", expr],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0 or not res.stdout.strip():
        return None
    return json.loads(res.stdout)


def update_npm_file(filepath, content, pkg_data):
    """Bump a package whose source is an npm-registry tarball.

    Such a package carries no GitHub metadata to follow (its `src` is a
    tarball rewritten into a build-ready tree), so the release to move to
    comes from the registry's `latest` dist-tag. Bumping one also means
    regenerating the vendored package-lock.json of the stripped manifest and
    re-deriving `npmDepsHash`, which no upstream metadata covers.
    """
    match = NPM_FETCHURL_RE.search(content)
    if not match:
        return
    pkg_name = match.group("name")

    pinned_version = re.search(r'version = "([^"]+)"', content)
    current_version = (
        pinned_version.group(1) if pinned_version else pkg_data.get("version")
    )
    latest_version, tarball_url = get_npm_latest(pkg_name)

    new_content = content
    bumped = False
    lock_path = os.path.join(os.path.dirname(filepath) or ".", "package-lock.json")
    previous_lock = None
    if os.path.exists(lock_path):
        with open(lock_path, "r") as f:
            previous_lock = f.read()

    if not latest_version or not tarball_url:
        print(f"[{filepath}] Skipping: cannot resolve {pkg_name} on the npm registry")
    elif latest_version == current_version:
        pass  # nothing to bump; the dependency hash is re-checked below
    elif is_older_version(latest_version, current_version):
        print(
            f"[{filepath}] Skipping {pkg_name}: latest {latest_version} is older "
            f"than current {current_version} (prerelease pinned?)"
        )
    else:
        new_hash = prefetch_url_hash(tarball_url)
        lockfile = npm_lockfile(tarball_url) if new_hash else None
        if not new_hash or lockfile is None:
            print(
                f"[{filepath}] Skipping {pkg_name} {latest_version}: could not fetch "
                "the tarball or generate its package-lock.json"
            )
        else:
            new_content = new_content.replace(
                f'version = "{current_version}"', f'version = "{latest_version}"'
            )
            # The URL keeps the `${version}` template it normally carries; a
            # literal version in it is rewritten along with the hash.
            new_content = NPM_FETCHURL_RE.sub(
                lambda m: (
                    f'url = "{m.group("url").replace(current_version, latest_version)}";'
                    f'{m.group("gap")}hash = "{new_hash}"'
                ),
                new_content,
            )
            with open(lock_path, "w") as f:
                f.write(lockfile)
            bumped = True

    # Re-check the fetched-dependency hash, exactly as the tail of update_file
    # does for the go/cargo/npm hashes of other packages: it is not covered by
    # any upstream metadata, so a toolchain or lockfile change leaves it stale
    # without any version change to trigger an update.
    pinned = re.search(r'npmDepsHash = "([^"]+)"', new_content)
    fresh = (
        probe_fod_hash(filepath, pkg_data.get("name"), "npmDepsHash", new_content)
        if pinned
        else None
    )
    if pinned and not fresh and bumped:
        # A stale npmDepsHash does not build, so rather than leave the tree
        # half-updated (new version and lockfile, old hash) roll it back.
        if previous_lock is None:
            os.remove(lock_path)
        else:
            with open(lock_path, "w") as f:
                f.write(previous_lock)
        print(f"[{filepath}] Skipping: could not derive npmDepsHash for {latest_version}")
        return
    if bumped:
        print(f"[{filepath}] Updating version {current_version} -> {latest_version}...")
    if fresh and fresh != pinned.group(1):
        print(f"[{filepath}] Updating npmDepsHash {pinned.group(1)} -> {fresh}...")
        new_content = new_content.replace(pinned.group(0), f'npmDepsHash = "{fresh}"')

    if content != new_content:
        with open(filepath, "w") as f:
            f.write(new_content)


def update_file(filepath, pkg_data):
    if not pkg_data or not pkg_data.get("src"):
        return

    src = pkg_data["src"]
    with open(filepath, "r") as f:
        content = f.read()

    # A package sourced from the npm registry has no GitHub metadata to
    # follow, so it is updated from the registry instead.
    if NPM_FETCHURL_RE.search(content):
        update_npm_file(filepath, content, pkg_data)
        return

    new_content = content
    current_version = pkg_data.get("version")
    current_hash = src.get("hash")
    current_rev = src.get("rev")

    latest_version = None
    latest_rev = None
    new_hash = None
    # (old, new) for the part of a release asset's name that differs beyond
    # the version, e.g. the short commit in Lightning-0.9.8-c04ea54-...zip.
    asset_rename = None
    # (old, new) for an archive URL that spells its tag out literally instead
    # of through `${version}`.
    archive_rename = None

    try:
        if "fetchFromGitHub" in content and src.get("owner") and src.get("repo"):
            owner, repo = src["owner"], src["repo"]
            is_commit = (
                current_rev
                and len(current_rev) == 40
                and all(c in "0123456789abcdefABCDEF" for c in current_rev)
            )
            latest_rev = (
                get_latest_commit(owner, repo)
                if is_commit
                else get_latest_release(owner, repo)
            )
            if not latest_rev and not is_commit:
                # Repos that publish no GitHub releases: re-prefetch the rev the
                # file declares (`rev`/`tag` interpolated from `version`) rather
                # than the default-branch head. The head is not what such a file
                # points at, and because prefetching realises the resulting
                # store path, a wrong hash would keep being reused silently.
                latest_rev = declared_rev(
                    content, current_version
                ) or get_latest_commit(owner, repo)
            if (
                latest_rev
                and not is_commit
                and is_older_version(latest_rev, current_rev)
            ):
                print(
                    f"[{filepath}] Skipping {owner}/{repo}: latest release "
                    f"{latest_rev} is older than current {current_rev} "
                    "(prerelease pinned?)"
                )
                latest_rev = None
            if latest_rev and latest_rev != current_rev:
                # A release tag carries the version too; derive it so the
                # version attribute stays in sync when the rev is written
                # indirectly, e.g. rev = "v${finalAttrs.version}". The tag's
                # prefix is stripped case-insensitively: upstreams tag both
                # "v1.2.3" and "V1.2.3", and a version that keeps the tag's own
                # capital (V1.54.0) is not a version -- written into a file whose
                # rev is spelled "v${version}" it produces a rev that no longer
                # exists upstream, and the tag is the only thing that ever had
                # that spelling.
                if VERSION_TAG_RE.match(latest_rev):
                    latest_version = latest_rev.lstrip("vV")
                # Prefetch only when the file pins the hash this would rewrite:
                # a file whose derivation src comes from somewhere else -- a
                # wrapper that callPackages another repo's package.nix, say --
                # has nothing to learn from this src, and the prefetch would
                # download it for nothing.
                if current_hash and f'hash = "{current_hash}"' in content:
                    new_hash = prefetch_hash(owner, repo, latest_rev)

                # Rust packages that vendor their Cargo.lock for
                # importCargoLock (pure eval cannot read it out of the fetched
                # src) must keep the vendored copy in sync with the src rev;
                # cargoRoot says where upstream keeps it.
                lockfile = re.search(
                    r"lockFile = \./([A-Za-z0-9_.-]+Cargo\.lock)", content
                )
                if lockfile:
                    cargo_root = re.search(r'cargoRoot = "([^"]+)"', content)
                    root_path = (cargo_root.group(1) + "/") if cargo_root else ""
                    lock_url = (
                        f"https://raw.githubusercontent.com/{owner}/{repo}/{latest_rev}"
                        f"/{root_path}Cargo.lock"
                    )
                    dest = os.path.join(
                        os.path.dirname(filepath) or ".", lockfile.group(1)
                    )
                    try:
                        req = urllib.request.Request(
                            lock_url, headers={"User-Agent": "nix-update-script"}
                        )
                        with urllib.request.urlopen(req, timeout=30) as response:
                            lock_data = response.read()
                        with open(dest, "wb") as f:
                            f.write(lock_data)
                        print(
                            f"[{filepath}] Updated vendored Cargo.lock from rev {latest_rev}"
                        )
                    except Exception as e:
                        print(f"[{filepath}] Failed to update vendored Cargo.lock: {e}")

        elif "fetchPypi" in content and current_hash:
            pypi_pname, pinned_version = parse_fetchpypi(content)
            pypi_pname = pypi_pname or (pkg_data.get("pname") or "").replace("-", "_")
            pinned_version = pinned_version or current_version
            if pypi_pname and pinned_version:
                latest_version, sdist_url = get_pypi_sdist(pypi_pname)
                if latest_version is not None:
                    if latest_version == pinned_version:
                        # Nothing to bump, but the hash is still re-checked
                        # below: PyPI allows a yanked release to be
                        # re-uploaded with different contents, which silently
                        # invalidates the hash pinned for that version.
                        latest_version = None
                    elif is_older_version(latest_version, pinned_version):
                        print(
                            f"[{filepath}] Skipping {pypi_pname}: latest {latest_version} "
                            f"is older than current {pinned_version} "
                            "(prerelease pinned?)"
                        )
                        latest_version, sdist_url = None, None
                if sdist_url:
                    new_hash = prefetch_url_hash(sdist_url)
                    if new_hash == current_hash:
                        new_hash = None

        elif (archive := archive_source(content, src.get("url"))) is not None:
            url, remote, ref = archive
            # A ref spelled `${version}` follows the version attribute, so
            # bumping that rewrites the URL; a literal ref has to be renamed
            # in place (see `archive_rename` below).
            versioned_ref = "${" in ref
            tag, _ = get_latest_git_tag(remote)
            if not tag:
                print(f"[{filepath}] Skipping: no tags to follow in {remote}")
            elif not VERSION_TAG_RE.match(tag):
                print(f"[{filepath}] Skipping: newest tag {tag} is not a version")
            elif current_version and tag.lstrip("vV") == current_version:
                # Already on the newest tag; only the fetched-dependency hashes
                # are re-checked below.
                pass
            elif current_version and is_older_version(tag, current_version):
                print(
                    f"[{filepath}] Skipping: latest tag {tag} is older than "
                    f"current {current_version} (prerelease pinned?)"
                )
            else:
                latest_version = tag.lstrip("vV")
                if versioned_ref:
                    new_url = re.sub(r"\$\{[^}]*version[^}]*\}", latest_version, url)
                else:
                    new_url = url.replace(f"archive/{ref}.", f"archive/{tag}.")
                    archive_rename = (f"archive/{ref}.", f"archive/{tag}.")
                if (
                    f'version = "{current_version}"' not in content
                    and archive_rename is None
                ):
                    print(
                        f"[{filepath}] Skipping: cannot rewrite the archive ref "
                        f"to {tag} in the file"
                    )
                else:
                    new_hash = prefetch_url_hash(
                        new_url,
                        unpack="fetchzip" in content or "stripRoot" in content,
                    )

        elif ("builtins.fetchGit" in content or "fetchGit" in content) and (
            src.get("url") or src.get("urls")
        ):
            url = src.get("url") or src.get("urls")[0]
            if url and current_rev:
                tag, latest_rev = get_latest_git_tag(url)
                if tag and latest_rev != current_rev:
                    latest_version = tag.lstrip("vV")
                    if current_version and is_older_version(
                        latest_version, current_version
                    ):
                        print(
                            f"[{filepath}] Skipping: latest tag {tag} is older "
                            f"than current {current_version} (prerelease pinned?)"
                        )
                        latest_version = None
                        latest_rev = None

        elif (
            src.get("url")
            and "github.com/" in src.get("url")
            and "/releases/download/" in src.get("url")
            and current_version
        ):
            url_str = src.get("url")
            match = re.search(
                r"https://github\.com/([^/]+)/([^/]+)/releases/download/", url_str
            )
            if match:
                owner, repo = match.group(1), match.group(2)
                latest_tag = get_latest_release(owner, repo)
                if latest_tag:
                    latest_version = latest_tag.lstrip("vV")
                    if latest_version != current_version:
                        if is_older_version(latest_version, current_version):
                            print(
                                f"[{filepath}] Skipping: latest release "
                                f"{latest_tag} is older than current "
                                f"{current_version} (prerelease pinned?)"
                            )
                            latest_version = None
                        else:
                            new_url = release_asset_url(
                                url_str,
                                owner,
                                repo,
                                latest_tag,
                                current_version,
                                latest_version,
                            )
                            guess = url_str.replace(current_version, latest_version)
                            if new_url != guess:
                                # Diff the asset *names*, not the URLs: the API
                                # reports every asset under the repository's
                                # current name, so after an upstream rename the
                                # URL paths differ too (github redirects the old
                                # one). A whole-URL diff then spans the path, the
                                # version and the stamped commit at once, and no
                                # file spells that out -- the rename would go
                                # unannounced and unapplied.
                                asset_rename = changed_segment(
                                    guess.rsplit("/", 1)[-1], new_url.rsplit("/", 1)[-1]
                                )
                            new_hash = prefetch_url_hash(new_url)
                            if new_hash is None:
                                # A release can be published before its assets
                                # are uploaded. Bumping the version then would
                                # leave the file pointing at a URL that does not
                                # exist yet, still carrying the previous asset
                                # name (and so the previous commit).
                                print(
                                    f"[{filepath}] Skipping: {new_url} is not "
                                    "downloadable (assets not published yet?)"
                                )
                                return
    except Exception as e:
        print(f"[{filepath}] Failed to fetch updates: {e}")
        return

    # A release asset whose name changes by more than the version has to be
    # renamed in the file too. When the file does not spell that rename out --
    # the changed part includes something it writes indirectly, such as the
    # version in `Lightning-${finalAttrs.version}-...` -- writing the version and
    # the hash alone would leave the old name (and the old commit it stamps)
    # behind, pointing at a URL that does not exist. Leave the file untouched.
    if asset_rename and asset_rename[0] and asset_rename[0] not in new_content:
        print(
            f"[{filepath}] Skipping: cannot rename asset "
            f"{asset_rename[0]} -> {asset_rename[1]} in the file"
        )
        return

    # Every replacement below is applied -- and announced -- only when the
    # pinned string it targets is really in the file. A file that carries the
    # value indirectly (rev = "v${finalAttrs.version}", a src pinned by another
    # repo) has its update handled where that value is written, or nowhere at
    # all; announcing it here would claim an edit the file never receives.
    if latest_version and current_version and latest_version != current_version:
        pinned = f'version = "{current_version}"'
        if pinned in new_content:
            print(
                f"[{filepath}] Updating version {current_version} -> {latest_version}..."
            )
            new_content = new_content.replace(pinned, f'version = "{latest_version}"')

    if latest_rev and current_rev and latest_rev != current_rev:
        pinned = f'rev = "{current_rev}"'
        if pinned in new_content:
            print(f"[{filepath}] Updating rev {current_rev} -> {latest_rev}...")
            new_content = new_content.replace(pinned, f'rev = "{latest_rev}"')

    # A release asset whose name changes by more than the version has to be
    # renamed in the file too: the version itself is written as
    # `Lightning-${finalAttrs.version}-...`, so the version replacement above
    # reaches it, but the short commit the release stamps next to it is a
    # literal there and only the release's asset list knows its new value.
    if asset_rename and asset_rename[0] and asset_rename[0] in new_content:
        print(
            f"[{filepath}] Updating asset name "
            f"{asset_rename[0]} -> {asset_rename[1]}..."
        )
        new_content = new_content.replace(asset_rename[0], asset_rename[1])

    if archive_rename and archive_rename[0] in new_content:
        print(
            f"[{filepath}] Updating archive ref "
            f"{archive_rename[0]} -> {archive_rename[1]}..."
        )
        new_content = new_content.replace(archive_rename[0], archive_rename[1])

    if new_hash and current_hash and new_hash != current_hash:
        pinned = f'hash = "{current_hash}"'
        if pinned in new_content:
            print(f"[{filepath}] Updating hash {current_hash} -> {new_hash}...")
            new_content = new_content.replace(pinned, f'hash = "{new_hash}"')

    # Re-check the fetched-dependency hashes (go modules, cargo, npm) of the
    # updated content. They are not covered by any upstream metadata: a
    # nixpkgs/toolchain bump can change what the fetcher builds for the *same*
    # source rev, which leaves the pinned hash stale without any version change
    # to trigger an update.
    for attr in FOD_HASH_ATTRS:
        pinned = re.search(rf'{attr} = "([^"]+)"', new_content)
        if not pinned:
            continue
        fresh = probe_fod_hash(filepath, pkg_data.get("name"), attr, new_content)
        if fresh and fresh != pinned.group(1):
            print(f"[{filepath}] Updating {attr} {pinned.group(1)} -> {fresh}...")
            new_content = new_content.replace(pinned.group(0), f'{attr} = "{fresh}"')

    if content != new_content:
        with open(filepath, "w") as f:
            f.write(new_content)


def main():
    print("Evaluating packages")
    all_data = get_all_pkg_info()
    if not all_data:
        return

    files = glob.glob("pkgs/*.nix") + glob.glob("pkgs/*/*.nix")
    for f in files:
        data = get_pkg_data_for_file(f, all_data) or get_pkg_info_from_file(f)
        update_file(f, data)
    print("Done checking all packages.")


if __name__ == "__main__":
    main()
