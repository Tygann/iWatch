#!/usr/bin/env python3
"""Generate entirely original abstract landscapes for the offline iWatch shoot."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont
import math
import random
import sys

SCENES = {
    "distant-signal": ("DISTANT SIGNAL", (23,17,48), (189,89,104), (255,200,134)),
    "night-orchard": ("NIGHT ORCHARD", (10,28,35), (49,107,104), (156,211,145)),
    "a-quiet-orbit": ("A QUIET ORBIT", (13,26,54), (67,91,154), (155,194,238)),
    "glass-coast": ("GLASS COAST", (21,21,45), (111,75,127), (238,170,172)),
    "north-of-evening": ("NORTH OF EVENING", (12,32,49), (104,122,123), (231,209,156)),
    "paper-sky": ("PAPER SKY", (46,31,40), (187,110,89), (252,204,143)),
    "after-the-rain": ("AFTER THE RAIN", (10,25,35), (65,99,125), (180,191,216)),
    "the-long-way-home": ("THE LONG WAY HOME", (16,33,29), (88,110,68), (222,181,106)),
}

def render(key, size, title, sky, horizon, light, wide=False):
    w,h = size
    r = random.Random(key + ("-wide" if wide else ""))
    image = Image.new("RGB", size)
    d = ImageDraw.Draw(image)
    for y in range(h):
        f = min(1, (y / (h * 0.68)) ** 1.5)
        d.line((0,y,w,y), tuple(round(a+(b-a)*f) for a,b in zip(sky,horizon)))
    for _ in range(w//8):
        x,y=r.randrange(w),r.randrange(h//2)
        if r.random() < .68:
            d.point((x,y), fill=tuple(round(a*.55+b*.45) for a,b in zip(sky,light)))
        else:
            d.ellipse((x,y,x+2,y+2),fill=light)
    cx,cy=w*(.68 if wide else .57),h*.37
    radius=min(w,h)*(.136 if key=="distant-signal" else .115)
    d.ellipse((cx-radius,cy-radius,cx+radius,cy+radius),fill=light)
    for row in range(4):
        ps=[]
        for i in range(24):
            x=w * i/23
            y=h*(.58+row*.103)+math.sin(i*.5+row)*h*.055+r.randrange(-h//40,h//40)
            ps.append((x,y))
        ink=tuple(round(c*(.57-row*.12)) for c in horizon)
        d.polygon(ps+[(w,h),(0,h)],fill=ink)
    if key=="distant-signal":
        # A solitary radio antenna; original vector shapes, not poster artwork.
        mast=w*.39
        d.line((mast,h*.73,mast,h*.29),fill=(12,15,23),width=max(3,w//125))
        d.arc((mast-w*.11,h*.31,mast+w*.035,h*.418),18,182,fill=(12,15,23),width=max(4,w//80))
        d.line((mast,h*.40,mast-w*.08,h*.32),fill=(12,15,23),width=max(2,w//250))
    if not wide:
        font=ImageFont.load_default(size=max(17,w//20))
        d.text((w/2,h*.84),title,anchor="mm",font=font,fill=(250,244,231))
    return image

def main():
    out=Path(sys.argv[1])
    out.mkdir(parents=True,exist_ok=True)
    for name,palette in SCENES.items():
        render(name,(360,540),*palette).save(out/f"{name}.png",optimize=True)
        if name in {"distant-signal","after-the-rain","the-long-way-home"}:
            render(name,(1040,584),*palette,wide=True).save(out/f"{name}-wide.png",optimize=True)
if __name__=="__main__":
    main()
