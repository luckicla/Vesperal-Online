from PIL import ImageFont
import os, json
import os
G=os.environ.get("GAME","../../../wt-o2-duelo/game").rstrip("/")+"/"
out=["return {"]
for f in sorted(os.listdir(G+"fonts")):
    if not f.endswith(".ttf"): continue
    ft=ImageFont.truetype(G+"fonts/"+f,1000)
    asc,desc=ft.getmetrics()
    adv={}
    for cp in list(range(32,0x250))+[0x2013,0x2014,0x2018,0x2019,0x201c,0x201d,0x2022,0x2026,0xb7,0xb1,0xab,0xbb,0xbf,0xa1]:
        ch=chr(cp)
        try: adv[cp]=ft.getlength(ch)
        except Exception: pass
    out.append('  ["fonts/%s"] = {asc=%d, desc=%d, adv={%s}},' % (f,asc,desc,",".join("[%d]=%.1f"%(k,v) for k,v in adv.items())))
out.append("}")
open("./widths.lua","w").write("\n".join(out))
print("ok")
