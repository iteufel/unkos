"""Extract the signed package records selected by pacman from the locked indexes."""
import base64
import pathlib
import sys
import tarfile

cache, selection, packages = map(pathlib.Path, sys.argv[1:])
selected = {
    tuple(fields)
    for line in selection.read_text().splitlines()
    if len(fields := line.split()) == 2 and fields[0] in ("core", "extra")
}
if not selected:
    sys.exit("Pacman did not select packages from the locked repositories")

for repo in ("core", "extra"):
    with tarfile.open(cache / (repo + ".db")) as database:
        for member in database:
            if not member.name.endswith("/desc"):
                continue
            records = database.extractfile(member).read().decode().strip().split("\n\n")
            item = dict(record.split("\n", 1) for record in records)
            filename = item.get("%FILENAME%")
            if (repo, filename) not in selected:
                continue
            if pathlib.Path(filename).name != filename:
                sys.exit("Invalid package filename in repository index")
            selected.remove((repo, filename))
            # The verified repository index already carries the detached
            # package signature. Pacman checks it against its trusted keyring.
            signature = base64.b64decode(item["%PGPSIG%"], validate=True)
            (packages / (filename + ".sig")).write_bytes(signature)
            print(repo, filename, item["%SHA256SUM%"])
if selected:
    sys.exit(f"Unresolved package archives: {sorted(selected)}")
