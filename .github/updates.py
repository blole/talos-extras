#!/usr/bin/env python3
"""New versions of what is built here, for workflows/updates.yaml.

updates.py look [--dry-run]
    opens or updates a pull request when Sidero has released a newer Talos, or a
    Talos 1.14 with a newer 580 driver, and starts the builds that test it
updates.py merge
    merges those that a person approved, once their builds have passed

Every version here follows from two of Sidero's releases, so they are changed
together: Talos's own names its kernel and its extensions, and the newest 1.14,
the last with 580, has that driver and the container toolkit made for it.
"""

import io
import json
import re
import subprocess
import sys
import tarfile
import urllib.request
from datetime import UTC, datetime, timedelta

# most bad releases are noticed within days
AGE = timedelta(days=3)
# the last Talos with the driver, and the driver
DRIVER_TALOS = "1.14"
DRIVER = "580"
VERSIONS = "versions.env"
RECIPE = "nvidia-580/recipe/pkg.yaml"
VERSIONS_470 = "nvidia-470/versions.env"
FILES = [VERSIONS, RECIPE, VERSIONS_470]
# what has to pass
BUILDS = ["build.yaml", "nvidia-470.yaml"]
BRANCHES = "updates/"
BOT = "github-actions[bot]"
BOT_EMAIL = "41898282+github-actions[bot]@users.noreply.github.com"
RAW = "https://raw.githubusercontent.com/siderolabs"


def run(*command: str) -> str:
    return subprocess.run(
        command, check=True, stdout=subprocess.PIPE, text=True
    ).stdout.strip()


def gh(*command: str) -> object:
    return json.loads(run("gh", *command) or "null")


def fetch(url: str, **headers: str) -> bytes:
    request = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def find(pattern: str, text: str) -> str:
    found = re.search(pattern, text, re.MULTILINE)
    if not found:
        raise SystemExit(f"nothing matches {pattern!r} any more")
    return found[1]


def numbers(version: str) -> tuple[int, ...]:
    return tuple(int(n) for n in re.findall(r"\d+", version))


def line(version: str) -> str:
    """v1.15.2 is of the line 1.15"""
    return ".".join(version.removeprefix("v").split(".")[:2])


def releases() -> dict[str, datetime]:
    found = gh("api", "repos/siderolabs/talos/releases?per_page=100")
    return {
        r["tag_name"]: datetime.fromisoformat(r["published_at"])
        for r in found
        if not r["draft"] and re.fullmatch(r"v\d+\.\d+\.\d+", r["tag_name"])
    }


def newest(of: str, out: dict[str, datetime], now: datetime) -> str | None:
    old_enough = [v for v, at in out.items() if line(v) == of and now - at >= AGE]
    return max(old_enough, key=numbers, default=None)


def extensions(talos: str) -> dict[str, str]:
    """Sidero's extensions for that Talos, by name: a list in an image"""
    registry, name = "https://ghcr.io", "siderolabs/extensions"
    url = f"{registry}/token?scope=repository:{name}:pull"
    login = {"Authorization": "Bearer " + json.loads(fetch(url))["token"]}
    kinds = ", ".join(
        f"application/vnd.{kind}+json"
        for kind in (
            "oci.image.index.v1",
            "oci.image.manifest.v1",
            "docker.distribution.manifest.list.v2",
            "docker.distribution.manifest.v2",
        )
    )

    def manifest(reference: str) -> dict:
        url = f"{registry}/v2/{name}/manifests/{reference}"
        return json.loads(fetch(url, Accept=kinds, **login))

    image = manifest(talos)
    if "manifests" in image:
        image = manifest(image["manifests"][0]["digest"])
    for layer in image["layers"]:
        # without the login once it sends us on to its storage
        request = urllib.request.Request(
            f"{registry}/v2/{name}/blobs/{layer['digest']}"
        )
        request.add_unredirected_header("Authorization", login["Authorization"])
        with urllib.request.urlopen(request, timeout=60) as response:
            blob = io.BytesIO(response.read())
        with tarfile.open(fileobj=blob) as files:
            for member in files:
                if member.name.lstrip("./") == "image-digests":
                    text = files.extractfile(member).read().decode()
                    return {
                        re.split("[:@]", image.rpartition("/")[2])[0]: image
                        for image in text.split()
                    }
    raise SystemExit(f"no list of extensions for Talos {talos}")


def pkgs(talos: str) -> tuple[str, str, str]:
    """What that Talos calls its version of siderolabs/pkgs, its commit, and the
    versions in it"""
    makefile = fetch(f"{RAW}/talos/{talos}/Makefile").decode()
    name = find(r"^PKGS \?= (\S+)$", makefile)
    # v1.15.0-11-g5d965ca, or just v1.15.0
    reference = re.sub(r"^.*-g(?=[0-9a-f]+$)", "", name)
    commit = gh("api", f"repos/siderolabs/pkgs/commits/{reference}")["sha"]
    return name, commit, fetch(f"{RAW}/pkgs/{commit}/Pkgfile").decode()


def put(text: str, values: dict[str, str]) -> str:
    """With those lines NAME=value"""
    for name, value in values.items():
        text, count = re.subn(
            f"^{name}=.*$", f"{name}={value}", text, flags=re.MULTILINE
        )
        if count != 1:
            raise SystemExit(f"{name} is there {count} times")
    return text


def updated(files: dict[str, str], talos: str, driver_talos: str) -> dict[str, str]:
    name, commit, pkgfile = pkgs(talos)
    of_talos = extensions(talos)
    toolkit = extensions(driver_talos)["nvidia-container-toolkit-lts"]
    of_driver = pkgs(driver_talos)[2]
    driver = find(r"^\s+nvidia_driver_lts_version: (\S+)$", of_driver)
    # Not an update to skip quietly: from then on 580 has to come from elsewhere.
    if not driver.startswith(f"{DRIVER}."):
        raise SystemExit(f"Talos {driver_talos} has the driver {driver}, not {DRIVER}")
    if f":{driver}-" not in toolkit and f":{driver}@" not in toolkit:
        raise SystemExit(f"{toolkit} isn't for the driver {driver}")

    recipe = files[RECIPE]
    old = find(r"nvidia_driver-linux-x86_64-([\d.]+)-archive", recipe)
    recipe = recipe.replace(old, driver)
    for kind in ("sha256", "sha512"):
        value = find(rf"^\s+nvidia_driver_lts_amd64_{kind}: (\S+)$", of_driver)
        recipe, count = re.subn(
            rf"^(\s+{kind}: ).*$", rf"\g<1>{value}", recipe, flags=re.MULTILINE
        )
        if count != 1:
            raise SystemExit(f"{RECIPE} has {count} lines with {kind}")
    installer = f"NVIDIA-Linux-x86_64-{driver}.run"
    url = f"https://download.nvidia.com/XFree86/Linux-x86_64/{driver}/{installer}"
    return {
        VERSIONS: put(
            # the comment that says where the two came from
            re.sub(r"extensions:v[\d.]+", f"extensions:{talos}", files[VERSIONS]),
            {
                "TALOS": talos,
                "PKGS": name,
                "PKGS_COMMIT": commit,
                "TOOLKIT": toolkit,
                "GVISOR": of_talos["gvisor"],
                "REALTEK": of_talos["realtek-firmware"],
            },
        ),
        RECIPE: recipe,
        VERSIONS_470: put(
            files[VERSIONS_470],
            {
                "KERNEL": find(r"^\s+linux_version: (\S+)$", pkgfile),
                "KERNEL_SHA256": find(r"^\s+linux_sha256: (\S+)$", pkgfile),
                "V580": driver,
                "V580_SHA256": fetch(f"{url}.sha256sum").decode().split()[0],
            },
        ),
    }


def facts(files: dict[str, str]) -> dict[str, str]:
    """What people know the versions by"""
    versions = files[VERSIONS]
    return {
        "Talos": find(r"^TALOS=v(\S+)$", versions),
        "Linux": find(r"^KERNEL=(\S+)$", files[VERSIONS_470]),
        "NVIDIA's driver": find(r"^V580=(\S+)$", files[VERSIONS_470]),
        "its container toolkit": find(r"^TOOLKIT=[^:]+:([^@]+)", versions),
        "gVisor": find(r"^GVISOR=[^:]+:([^@]+)", versions),
        "Realtek's firmware": find(r"^REALTEK=[^:]+:([^@]+)", versions),
    }


def describe(before: dict[str, str], after: dict[str, str]) -> tuple[str, str]:
    old, new = facts(before), facts(after)
    changed = [what for what in new if old[what] != new[what]]
    named = [what for what in ("Talos", "NVIDIA's driver") if what in changed]
    title = "update " + " and ".join(
        f"{what} to {new[what]}" for what in named or changed
    )
    rows = "\n".join(f"| {what} | {old[what]} | {new[what]} |" for what in changed)
    body = f"""| | from | to |
|---|---|---|
{rows}

What changed in [Talos {new["Talos"]}](https://github.com/siderolabs/talos/releases/tag/v{new["Talos"]}).

The runs of `build` and `nvidia-470` on this branch test it, which takes about two hours when the kernel or the driver changed.
Once they have passed and this is approved, it merges by itself, in either order, and `main` then makes the installers.
No node changes with that.

To fix something in it, push to this branch: it is then left as it is.
To skip this version, close it."""
    return title, body


def at(reference: str) -> dict[str, str]:
    return {path: run("git", "show", f"{reference}:{path}") + "\n" for path in FILES}


def start_builds(branch: str) -> None:
    for workflow in BUILDS:
        # what this token pushes starts nothing by itself
        run("gh", "workflow", "run", workflow, f"--ref={branch}")


def propose(branch: str, before: dict[str, str], after: dict[str, str]) -> None:
    title, body = describe(before, after)
    pulls = gh(
        "pr", "list", f"--head={branch}", "--state=all", "--limit=50",
        "--json=number,state,title",
    )  # fmt: skip
    if any(p["state"] == "CLOSED" and p["title"] == title for p in pulls):
        print(f"{title}: somebody closed that")
        return
    is_open = any(p["state"] == "OPEN" for p in pulls)
    if run("git", "ls-remote", "--heads", "origin", branch):
        run(
            "git",
            "fetch",
            "--quiet",
            "origin",
            f"+{branch}:refs/remotes/origin/{branch}",
        )
        theirs = f"origin/{branch}"
        authors = run("git", "log", "--format=%ae", f"origin/main..{theirs}")
        if set(authors.split()) - {BOT_EMAIL}:
            print(f"{branch}: somebody else works on it, so it stays as it is")
            return
        # A push would take back an approval and build for two hours.
        if at(theirs) == after and is_open:
            print(f"{title}: proposed already")
            return
    run("git", "checkout", "--quiet", "-B", branch, "origin/main")
    for path, text in after.items():
        with open(path, "w") as file:
            file.write(text)
    run(
        "git", "-c", f"user.name={BOT}", "-c", f"user.email={BOT_EMAIL}",
        "commit", "--quiet", f"--message={title}", "--", *FILES,
    )  # fmt: skip
    run("git", "push", "--quiet", "--force", "origin", branch)
    if is_open:
        run("gh", "pr", "edit", branch, f"--title={title}", f"--body={body}")
    else:
        run(
            "gh", "pr", "create", "--base=main", f"--head={branch}",
            f"--title={title}", f"--body={body}", "--assignee=blole", "--reviewer=blole",
        )  # fmt: skip
    start_builds(branch)
    print(f"{title}: proposed")


def look(*, dry_run: bool) -> None:
    now = datetime.now(UTC)
    out = releases()
    before = at("HEAD" if dry_run else "origin/main")
    current = "v" + facts(before)["Talos"]
    ours = line(current)
    major, minor = numbers(ours)
    following = f"{major}.{minor + 1}"
    driver_talos = newest(DRIVER_TALOS, out, now)
    if not driver_talos:
        raise SystemExit(f"no release of Talos {DRIVER_TALOS} in GitHub's list")
    # never back, also when somebody took a release before it was old enough
    targets = {ours: max(current, newest(ours, out, now) or current, key=numbers)}
    # A new line often needs work here, and its .0 isn't for nodes yet.
    if (candidate := newest(following, out, now)) and not candidate.endswith(".0"):
        targets[following] = candidate
    for of, talos in targets.items():
        print(f"{of}: Talos {talos}, and the driver of {driver_talos}")
        after = updated(before, talos, driver_talos)
        if after == before:
            print("  nothing new")
        elif dry_run:
            print(*describe(before, after), sep="\n\n")
        else:
            propose(BRANCHES + of, before, after)


def merge() -> None:
    pulls = gh(
        "pr", "list", "--state=open", "--base=main", "--limit=50",
        "--json=number,headRefName,headRefOid,isCrossRepository,reviewDecision,title",
    )  # fmt: skip
    for pull in pulls:
        if pull["isCrossRepository"] or not pull["headRefName"].startswith(BRANCHES):
            continue
        what = f"#{pull['number']} {pull['title']}"
        if pull["reviewDecision"] != "APPROVED":
            print(f"{what}: not approved")
            continue
        commit = pull["headRefOid"]
        passed = {
            workflow: gh(
                "run", "list", f"--workflow={workflow}", f"--commit={commit}",
                "--status=success", "--json=databaseId",
            )
            for workflow in BUILDS
        }  # fmt: skip
        if missing := [workflow for workflow, runs in passed.items() if not runs]:
            print(f"{what}: {', '.join(missing)} hasn't passed")
            continue
        # GitHub checks the approval again, by main's rules
        run(
            "gh", "api", "--method=PUT",
            f"repos/{{owner}}/{{repo}}/pulls/{pull['number']}/merge",
            f"--raw-field=sha={commit}", "--raw-field=merge_method=rebase",
        )  # fmt: skip
        print(f"{what}: merged")
        start_builds("main")


if __name__ == "__main__":
    match sys.argv[1:]:
        case ["look"]:
            look(dry_run=False)
        case ["look", "--dry-run"]:
            look(dry_run=True)
        case ["merge"]:
            merge()
        case _:
            sys.exit(__doc__)
