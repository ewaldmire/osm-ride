import json, numpy as np
from PIL import Image, ImageDraw
from pathlib import Path
R = Path(__file__).resolve().parent.parent
meta = json.loads((R/"data/terrain.json").read_text())
h = np.frombuffer((R/"data/terrain.f32").read_bytes(), dtype=np.float32).reshape(meta["nz"], meta["nx"])
img = np.zeros(h.shape + (3,), np.uint8)
water = h < 0
img[water] = (np.clip(60 + h[water]*1.5, 20, 60)[:, None] * [0.3, 0.8, 1.6]).astype(np.uint8)
land = ~water
t = np.clip(h[land] / 35.0, 0, 1)[:, None]
img[land] = ((1 - t) * np.array([90, 150, 60]) + t * np.array([150, 140, 110])).astype(np.uint8)
img[(h >= 0) & (h < 1.5)] = (210, 195, 150)
im = Image.fromarray(img); d = ImageDraw.Draw(im)
route = json.loads((R/"data/route.json").read_text())
for p, b in zip(route["points"], route["bridge"]):
    i = (p[0]-meta["x0"])/meta["cell"]; j = (p[2]-meta["z0"])/meta["cell"]
    d.point((i, j), fill=(255, 140, 0) if b else (30, 30, 30))
s = route["points"][0]; i=(s[0]-meta["x0"])/meta["cell"]; j=(s[2]-meta["z0"])/meta["cell"]
d.ellipse((i-5,j-5,i+5,j+5), outline=(255,0,0), width=2)
im = im.resize((im.width*2, im.height*2), Image.NEAREST)
im.save(R/"shots/preview_map.png"); print("saved", im.size)
