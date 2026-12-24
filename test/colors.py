import struct, sys
d = open(sys.argv[1], "rb").read()
off, w, h, bpp = struct.unpack_from("<I", d, 10)[0], *struct.unpack_from("<ii", d, 18), struct.unpack_from("<H", d, 28)[0]
row = (w * bpp // 8 + 3) & ~3
for y in range(abs(h)):
    r = off + (abs(h) - 1 - y if h > 0 else y) * row
    print(" ".join("%02x%02x%02x" % (d[r + x * bpp // 8 + 2], d[r + x * bpp // 8 + 1], d[r + x * bpp // 8]) for x in range(w)))
