import json, sys, math
import numpy as np
from PIL import Image, ImageDraw, ImageFont
import os
G=os.environ.get('VESPERAL_GAME','../../../game').rstrip('/')+'/'
W,H=1280,720
d=json.load(open(sys.argv[1]))
out=sys.argv[2]
scale=float(sys.argv[3]) if len(sys.argv)>3 else 1.0
canvas=np.zeros((H,W,4),dtype=np.float32)   # rgba premult no; usamos rgb + alpha acumulado
canvas[...,3]=1.0
# fondo aproximado del remolino de «shop» (rojo oscuro con brillo central), ya oscurecido como B.draw(app, ..., .35)
yy,xx=np.mgrid[0:H,0:W]
dx=(xx-W/2)/(W/2); dy=(yy-H/2)/(H/2); dd=np.clip(np.sqrt(dx*dx+dy*dy),0,1.4)
PAL={'map':('#020309','#0e2250','#4a74b4'),'combat':('#010505','#0a4a43','#22897a'),'shop':('#060105','#3e0a1a','#972438'),'rest':('#050103','#35060f','#7a1730'),
'event':('#020104','#120d1f','#33204f'),'reward':('#060105','#3e0a1a','#972438'),'summary':('#04020a','#1f0a3d','#6d2a8f')}
bg=sys.argv[4] if len(sys.argv)>4 else 'map'
def hx(h): return np.array([int(h[1:3],16),int(h[3:5],16),int(h[5:7],16)])/255.0
c0,c1,c2=[hx(x) for x in PAL[bg]]
t=np.clip(1-dd,0,1)[...,None]
swirl=0.5+0.5*np.sin(np.arctan2(dy,dx)*3+dd*6)
base=c0*(1-t)+(c1*(1-0.35*swirl[...,None])+c2*0.35*swirl[...,None])*t
canvas[...,:3]=base*0.65
imgcache={}
fontcache={}
def load(path):
    if path in imgcache: return imgcache[path]
    try: im=Image.open(G+path).convert('RGBA')
    except Exception: im=None
    imgcache[path]=im; return im
def font(path,size):
    key=(path,round(size*2))
    if key not in fontcache:
        fontcache[key]=ImageFont.truetype(G+path, max(5,int(round(size))), layout_engine=ImageFont.Layout.BASIC)
    return fontcache[key]
def tf(m,x,y): return m[0]*x+m[1]*y+m[2], m[3]*x+m[4]*y+m[5]
def blend(layer_rgba, x0, y0, c, sc, mode):
    # layer_rgba: float array h,w,4 (rgb 0..1, a 0..1) colocada en (x0,y0)
    h,w=layer_rgba.shape[:2]
    X0,Y0,X1,Y1=x0,y0,x0+w,y0+h
    cx0,cy0,cx1,cy1=max(0,X0),max(0,Y0),min(W,X1),min(H,Y1)
    if sc:
        sx,sy,sw,sh=sc
        cx0,cy0,cx1,cy1=max(cx0,int(math.ceil(sx))),max(cy0,int(math.ceil(sy))),min(cx1,int(math.floor(sx+sw))),min(cy1,int(math.floor(sy+sh)))
    if cx1<=cx0 or cy1<=cy0: return
    sub=layer_rgba[cy0-Y0:cy1-Y0, cx0-X0:cx1-X0]
    a=sub[...,3:4]*c[3]
    rgb=sub[...,:3]*np.array(c[:3],dtype=np.float32)
    dst=canvas[cy0:cy1,cx0:cx1,:3]
    if mode=='add': dst[...]=np.minimum(1.0,dst+rgb*a)
    else: dst[...]=dst*(1-a)+rgb*a
def shape_layer(draw_fn, bbox):
    x0,y0,x1,y1=[int(math.floor(bbox[0])),int(math.floor(bbox[1])),int(math.ceil(bbox[2]))+1,int(math.ceil(bbox[3]))+1]
    x0=max(x0,-50); y0=max(y0,-50); x1=min(x1,W+50); y1=min(y1,H+50)
    if x1<=x0 or y1<=y0: return None,0,0
    im=Image.new('L',(x1-x0,y1-y0),0)
    dr=ImageDraw.Draw(im)
    draw_fn(dr,x0,y0)
    arr=np.asarray(im,dtype=np.float32)/255.0
    layer=np.ones((arr.shape[0],arr.shape[1],4),dtype=np.float32); layer[...,3]=arr
    return layer,x0,y0
for c in d['cmds']:
    k=c['k']; m=c['m']; col=c['col']; sc=c.get('sc'); mode=c['bl']
    if k=='rect':
        x,y,w,h=c['x'],c['y'],c['w'],c['h']
        pts=[tf(m,x,y),tf(m,x+w,y),tf(m,x+w,y+h),tf(m,x,y+h)]
        xs=[p[0] for p in pts]; ys=[p[1] for p in pts]
        if c['mode']=='fill':
            layer,lx,ly=shape_layer(lambda dr,ox,oy: dr.polygon([(p[0]-ox,p[1]-oy) for p in pts],fill=255),(min(xs),min(ys),max(xs),max(ys)))
        else:
            lw=max(1,int(round(c['lw']*m[0])))
            layer,lx,ly=shape_layer(lambda dr,ox,oy: dr.line([(p[0]-ox,p[1]-oy) for p in pts+[pts[0]]],fill=255,width=lw),(min(xs)-lw,min(ys)-lw,max(xs)+lw,max(ys)+lw))
        if layer is not None: blend(layer,lx,ly,col,sc,mode)
    elif k=='poly':
        p=c['pts']; pts=[tf(m,p[i],p[i+1]) for i in range(0,len(p),2)]
        xs=[q[0] for q in pts]; ys=[q[1] for q in pts]
        if c['mode']=='fill':
            layer,lx,ly=shape_layer(lambda dr,ox,oy: dr.polygon([(q[0]-ox,q[1]-oy) for q in pts],fill=255),(min(xs),min(ys),max(xs),max(ys)))
        else:
            lw=max(1,int(round(c['lw']*m[0])))
            layer,lx,ly=shape_layer(lambda dr,ox,oy: dr.line([(q[0]-ox,q[1]-oy) for q in pts+[pts[0]]],fill=255,width=lw),(min(xs)-lw,min(ys)-lw,max(xs)+lw,max(ys)+lw))
        if layer is not None: blend(layer,lx,ly,col,sc,mode)
    elif k=='circle':
        x,y=tf(m,c['x'],c['y']); r=c['r']*m[0]
        if c['mode']=='fill':
            layer,lx,ly=shape_layer(lambda dr,ox,oy: dr.ellipse([x-r-ox,y-r-oy,x+r-ox,y+r-oy],fill=255),(x-r,y-r,x+r,y+r))
        else:
            lw=max(1,int(round(c['lw'])))
            layer,lx,ly=shape_layer(lambda dr,ox,oy: dr.ellipse([x-r-ox,y-r-oy,x+r-ox,y+r-oy],outline=255,width=lw),(x-r,y-r,x+r,y+r))
        if layer is not None: blend(layer,lx,ly,col,sc,mode)
    elif k=='line':
        p=c['pts']; pts=[tf(m,p[i],p[i+1]) for i in range(0,len(p),2)]
        xs=[q[0] for q in pts]; ys=[q[1] for q in pts]
        lw=max(1,int(round(c['lw'])))
        layer,lx,ly=shape_layer(lambda dr,ox,oy: dr.line([(q[0]-ox,q[1]-oy) for q in pts],fill=255,width=lw),(min(xs)-lw,min(ys)-lw,max(xs)+lw,max(ys)+lw))
        if layer is not None: blend(layer,lx,ly,col,sc,mode)
    elif k=='img':
        w0,h0=int(c['w']),int(c['h'])
        if c.get('kind')=='generated':
            n=w0*h0
            if h0==64 and w0==1:   # degradado vertical
                arr=np.zeros((64,1,4),dtype=np.float32); arr[...,:3]=1; arr[:,0,3]=1-np.arange(64)/63.0
            elif w0==64:
                yy,xx=np.mgrid[0:64,0:64]; dx=(xx-31.5)/32; dy=(yy-31.5)/32; dd=np.sqrt(dx*dx+dy*dy); v=np.maximum(0,1-dd)
                arr=np.ones((64,64,4),dtype=np.float32); arr[...,3]=v*v
            else:
                yy,xx=np.mgrid[0:h0,0:w0]; dx=(xx-(w0-1)/2)/(w0/2); dy=(yy-(h0-1)/2)/(h0/2); v=np.maximum(0,1-np.sqrt(dx*dx+dy*dy))
                arr=np.ones((h0,w0,4),dtype=np.float32); arr[...,3]=v**1.5
            im=Image.fromarray((arr*255).astype(np.uint8),'RGBA')
        else:
            im=load(c['path'])
            if im is None: continue
        if c.get('quad'):
            qx,qy,qw,qh=c['quad']; im=im.crop((int(round(qx)),int(round(qy)),int(round(qx+qw)),int(round(qy+qh))))
        sx,sy=c['sx']*m[0],c['sy']*m[4]
        tw,th=max(1,int(round(im.width*abs(sx)))),max(1,int(round(im.height*abs(sy))))
        if tw>4000 or th>4000: continue
        im2=im.resize((tw,th),Image.LANCZOS if tw<im.width else Image.BILINEAR)
        ox,oy=c['ox']*sx,c['oy']*sy
        px,py=tf(m,c['x'],c['y'])
        if abs(c['r'])>1e-6:
            # rotación alrededor del punto de origen
            big=Image.new('RGBA',(tw*3,th*3),(0,0,0,0)); big.paste(im2,(tw,th))
            ang=-math.degrees(c['r'])
            rot=big.rotate(ang,center=(tw+ox,th+oy),resample=Image.BICUBIC)
            im2=rot; ox,oy=tw+ox,th+oy
        arr=np.asarray(im2,dtype=np.float32)/255.0
        # el alfa y el color vienen de la imagen; se multiplican por el color actual
        rgb=arr[...,:3]; a=arr[...,3:4]
        layer=np.concatenate([rgb,a],axis=2)
        x0=int(round(px-ox)); y0=int(round(py-oy))
        blend(layer,x0,y0,col,sc,mode)
    elif k=='text':
        f=font(c['font'] or 'fonts/texto.ttf', (c['size'] or 12)*m[0])
        x,y=tf(m,c['x'],c['y'])
        txt=c['s']
        bbox=f.getbbox(txt) if txt else (0,0,1,1)
        wtxt=int(bbox[2])+6; htxt=int(f.size*1.6)+4
        im=Image.new('L',(wtxt,htxt),0); dr=ImageDraw.Draw(im)
        try: dr.text((0,0),txt,font=f,fill=255,anchor='la')
        except Exception: dr.text((0,0),txt.encode('ascii','replace').decode(),font=f,fill=255)
        arr=np.asarray(im,dtype=np.float32)/255.0
        layer=np.ones((arr.shape[0],arr.shape[1],4),dtype=np.float32); layer[...,3]=arr
        blend(layer,int(round(x)),int(round(y)),col,sc,mode)
img=Image.fromarray((np.clip(canvas[...,:3],0,1)*255).astype(np.uint8),'RGB')
if scale!=1: img=img.resize((int(W*scale),int(H*scale)),Image.LANCZOS)
img.save(out)
print('guardado',out)
