#!/usr/bin/env python3
"""What a Dockerfile needs from the local Docker image store, and which build arguments it declares.

    dockerfile_info.py locals   <Dockerfile> [NAME=VALUE ...]   one image name per line: the FROM images, with the
                                                                ARG defaults and the NAME=VALUE overrides filled in,
                                                                that are not stages of the same file
    dockerfile_info.py args     <Dockerfile>                    one declared ARG name per line

The capped builder cannot see images built on this host, so the build script gives it each of the first kind as a
named build context.
"""
import re
import sys


def parse(path):
    stages, froms, args, defaults = set(), [], [], {}
    with open(path) as f:
        text = f.read().replace("\\\n", " ")
    for line in text.splitlines():
        line = line.strip()
        m = re.match(r"ARG\s+([A-Za-z_][A-Za-z0-9_]*)(?:=(.*))?$", line, re.I)
        if m:
            args.append(m[1])
            if m[2] is not None and m[1] not in defaults:
                defaults[m[1]] = m[2].strip().strip('"\'')
            continue
        m = re.match(r"FROM\s+(?:--\S+\s+)*(\S+)(?:\s+AS\s+(\S+))?", line, re.I)
        if m:
            froms.append(m[1])
            if m[2]:
                stages.add(m[2].lower())
    return froms, stages, args, defaults


def expand(value, values):
    return re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*)(?::-([^}]*))?\}|\$([A-Za-z_][A-Za-z0-9_]*)",
                  lambda m: values.get(m[1] or m[3], m[2] if m[2] is not None else m[0]), value)


def main(argv):
    if len(argv) < 3 or argv[1] not in ("locals", "args"):
        sys.exit(__doc__)
    froms, stages, args, defaults = parse(argv[2])
    if argv[1] == "args":
        print("\n".join(dict.fromkeys(args)))
        return
    values = dict(defaults)
    values.update(a.split("=", 1) for a in argv[3:] if "=" in a)
    seen = []
    for image in froms:
        image = expand(image, values)
        if image.lower() in stages or image == "scratch" or "$" in image or image in seen:
            continue
        seen.append(image)
    print("\n".join(seen))


main(sys.argv)
