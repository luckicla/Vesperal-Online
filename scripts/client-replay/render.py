import json, sys, math
from PIL import Image, ImageDraw, ImageFont, ImageChops
import os
G = os.environ.get("GAME", "../../../wt-o2-duelo/game").rstrip("/") + "/"
fontcache = {}
def font(path, px):
    key = (path, int(round(px)))
    if key not in fontcache:
        fontcache[key] = ImageFont.truetype(G + path, max(5, int(round(px))))
    return fontcache[key]
imgcache = {}
def load(path):
    if path not in imgcache:
        try: imgcache[path] = Image.open(G + path).convert("RGBA")
        except Exception: imgcache[path] = None
    return imgcache[path]
def render(logfile, out, bg=(14, 9, 24)):
    base = Image.new("RGBA", (1280, 720), bg + (255,))
    scissor = None
    for line in open(logfile):
        e = json.loads(line)
        op = e["op"]
        if op == "scissor": scissor = e["r"]; continue
        c = e.get("c", [1, 1, 1, 1])
        col = (int(c[0] * 255), int(c[1] * 255), int(c[2] * 255), int(max(0, min(1, c[3])) * 255))
        add = e.get("bm") == "add"
        layer = Image.new("RGBA", base.size, (0, 0, 0, 0))
        d = ImageDraw.Draw(layer)
        if op == "rect":
            box = (min(e["x1"], e["x2"]), min(e["y1"], e["y2"]), max(e["x1"], e["x2"]) - 1, max(e["y1"], e["y2"]) - 1)
            if box[2] < box[0] or box[3] < box[1]: continue
            if e["mode"] == "fill": d.rectangle(box, fill=col)
            else: d.rectangle(box, outline=col, width=max(1, int(e.get("lw", 1))))
        elif op == "circle":
            box = (e["cx"] - e["r"], e["cy"] - e["r"], e["cx"] + e["r"], e["cy"] + e["r"])
            if e["mode"] == "fill": d.ellipse(box, fill=col)
            else: d.ellipse(box, outline=col, width=max(1, int(e.get("lw", 1))))
        elif op == "poly":
            pts = list(zip(e["pts"][0::2], e["pts"][1::2]))
            if len(pts) >= 3:
                if e["mode"] == "fill": d.polygon(pts, fill=col)
                else: d.line(pts + [pts[0]], fill=col, width=max(1, int(e.get("lw", 1))))
        elif op == "line":
            pts = list(zip(e["pts"][0::2], e["pts"][1::2]))
            if len(pts) >= 2: d.line(pts, fill=col, width=max(1, int(e.get("lw", 1))))
        elif op == "text":
            f = font(e["font"], e["px"])
            d.text((e["x"], e["y"]), e["s"], font=f, fill=col)
        elif op == "canvas":
            pts = e["pts"]
            xs, ys = pts[0::2], pts[1::2]
            if (max(xs) - min(xs)) > 1000 and (max(ys) - min(ys)) > 600:
                # fondo animado del juego (shader): se aproxima con su violeta oscuro
                for yy in range(0, 720, 4):
                    k = yy / 720
                    d.rectangle((0, yy, 1280, yy + 4), fill=(int(24 + 10 * k), int(14 + 6 * k), int(40 + 14 * k), 255))
            else:
                d.polygon(list(zip(pts[0::2], pts[1::2])), outline=(120, 120, 160, 70))
        elif op in ("img", "mesh"):
            path = e.get("path") if op == "img" else e.get("tex")
            im = load(path) if path and not path.startswith("#gen") else None
            if op == "mesh" and im is not None:
                r = e["r"]; sz = int(r * 2)
                w, h = im.size; s = min(w, h) * .78
                crop = im.crop((w / 2 - s / 2, h * .44 - s / 2, w / 2 + s / 2, h * .44 + s / 2)).resize((sz, sz))
                mask = Image.new("L", (sz, sz), 0); ImageDraw.Draw(mask).ellipse((0, 0, sz - 1, sz - 1), fill=255)
                layer.paste(crop, (int(e["cx"] - r), int(e["cy"] - r)), mask)
            elif op == "img":
                pts = e["pts"]
                gen = path is None or path.startswith("#gen")
                if gen:
                    # brillo radial / degradado generados: se aproximan con un óvalo suave
                    xs, ys = pts[0::2], pts[1::2]
                    box = (min(xs), min(ys), max(xs), max(ys))
                    gl = Image.new("L", (64, 64), 0)
                    for yy in range(64):
                        for xx in range(64):
                            dd = math.hypot((xx - 31.5) / 32, (yy - 31.5) / 32); v = max(0, 1 - dd); gl.putpixel((xx, yy), int(v * v * 255))
                    if (e.get("w"), e.get("h")) == (64, 64):
                        w2 = max(2, int(box[2] - box[0])); h2 = max(2, int(box[3] - box[1]))
                        gl = gl.resize((w2, h2))
                        tint = Image.new("RGBA", (w2, h2), col[:3] + (255,))
                        a = gl.point(lambda v: int(v * col[3] / 255))
                        tint.putalpha(a)
                        layer.paste(tint, (int(box[0]), int(box[1])), tint)
                    elif (e.get("w"), e.get("h")) == (1, 64):
                        w2 = max(1, int(box[2] - box[0])); h2 = max(1, int(abs(box[3] - box[1])))
                        grad = Image.new("L", (1, 64))
                        for yy in range(64): grad.putpixel((0, yy), int((1 - yy / 63) * 255))
                        grad = grad.resize((w2, h2)); a = grad.point(lambda v: int(v * col[3] / 255))
                        tint = Image.new("RGBA", (w2, h2), col[:3] + (255,)); tint.putalpha(a)
                        layer.paste(tint, (int(min(box[0], box[2])), int(min(box[1], box[3]))), tint)
                elif im is not None:
                    q = e.get("quad")
                    src = im.crop((q[0], q[1], q[0] + q[2], q[1] + q[3])) if q else im
                    x0, y0, x1, y1, x2, y2, x3, y3 = pts
                    w2 = max(1, int(round(math.hypot(x1 - x0, y1 - y0)))); h2 = max(1, int(round(math.hypot(x3 - x0, y3 - y0))))
                    if w2 * h2 < 4_000_000:
                        src = src.resize((w2, h2), Image.NEAREST if max(src.size) <= 96 else Image.BILINEAR)
                        rot = math.degrees(math.atan2(y1 - y0, x1 - x0))
                        # tinte y opacidad
                        r_, g_, b_, a_ = src.split()
                        tint = Image.new("RGBA", src.size, col[:3] + (255,))
                        src = ImageChops.multiply(src, tint)
                        a_ = a_.point(lambda v: int(v * col[3] / 255)); src.putalpha(a_)
                        if abs(rot) > .3:
                            big = Image.new("RGBA", (w2 * 2 + 4, h2 * 2 + 4), (0, 0, 0, 0)); big.paste(src, (w2 // 2 + 2, h2 // 2 + 2))
                            big = big.rotate(-rot, expand=True, resample=Image.BILINEAR)
                            cx, cy = (x0 + x2) / 2, (y0 + y2) / 2
                            layer.paste(big, (int(cx - big.size[0] / 2), int(cy - big.size[1] / 2)), big)
                        else:
                            layer.paste(src, (int(round(min(x0, x1, x2, x3))), int(round(min(y0, y1, y2, y3)))), src)
        if scissor:
            m = Image.new("L", base.size, 0); ImageDraw.Draw(m).rectangle((scissor[0], scissor[1], scissor[2] - 1, scissor[3] - 1), fill=255)
            layer.putalpha(ImageChops.multiply(layer.getchannel("A"), m))
        if add:
            a = layer.getchannel("A")
            rgb = Image.merge("RGB", layer.split()[:3])
            rgb = ImageChops.multiply(rgb, Image.merge("RGB", (a, a, a)))
            b2 = ImageChops.add(base.convert("RGB"), rgb)
            base = Image.merge("RGBA", b2.split() + (Image.new("L", base.size, 255),))
        else:
            base = Image.alpha_composite(base, layer)
    base.convert("RGB").save(out)
if __name__ == "__main__":
    render(sys.argv[1], sys.argv[2])
