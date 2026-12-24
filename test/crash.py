import json, sys
body = open(sys.argv[1]).read().split("\n", 1)[1]
d = json.loads(body)
print(d.get("exception"), d.get("termination"), d.get("asi"))
t = d["threads"][d.get("faultingThread", 0)]
for f in t["frames"][:25]:
    print("  ", d["usedImages"][f["imageIndex"]].get("name"), f.get("symbol"), f.get("sourceFile", ""), f.get("sourceLine", ""))
