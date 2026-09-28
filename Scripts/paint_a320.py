#!/usr/bin/env python3
"""Bake vector-based liveries into the supplied 40k mesh's actual UV coordinates.

Uses NumPy, standard Python and Apple USD command-line tools already installed.
No generative texture service or new package installation is required.
"""
import argparse, hashlib, json, pathlib, shutil, struct, subprocess, zlib
import numpy as np
ROOT = pathlib.Path(__file__).resolve().parents[1]
ART = ROOT / 'AssetSources/AI/A320/liveries/artwork'
OUT = ROOT / 'AssetSources/AI/A320/liveries/authored'
RUNTIME = ROOT / 'AssetSources/AI/Runtime'


def png(path, pixels):
    h, w, c = pixels.shape
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)
    rows = b''.join(b'\0' + row.tobytes() for row in pixels.astype(np.uint8))
    path.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2 if c == 3 else 6, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(rows, 7)) + chunk(b'IEND', b''))


def read_png(data, channels):
    width, height = struct.unpack_from(">II", data, 16)
    mode = "rgba" if channels == 4 else "rgb"
    raw = subprocess.run(["magick", "png:-", "-depth", "8", f"{mode}:-"],
                         input=data, stdout=subprocess.PIPE, check=True).stdout
    return np.frombuffer(raw, dtype=np.uint8).reshape(height, width, channels)


def load_glb(path):
    raw = path.read_bytes(); n = struct.unpack_from('<I', raw, 12)[0]
    doc = json.loads(raw[20:20+n]); binary = memoryview(raw)[28+n:]
    primitive = doc['meshes'][0]['primitives'][0]
    if doc.get('extensionsRequired') or len(doc['nodes']) != 1 or len(doc['meshes']) != 1 or len(doc['meshes'][0]['primitives']) != 1:
        raise ValueError('Expected one uncompressed static mesh')
    def read(index):
        a = doc['accessors'][index]; view = doc['bufferViews'][a['bufferView']]
        count = {'VEC3': 3, 'VEC2': 2, 'SCALAR': 1}[a['type']]
        dtype = {5126:'<f4',5123:'<u2',5125:'<u4'}[a['componentType']]
        stride = np.dtype(dtype).itemsize
        return np.ndarray((a['count'],count), dtype=dtype, buffer=binary,
            offset=view.get('byteOffset',0)+a.get('byteOffset',0), strides=(view.get('byteStride',count*stride),stride)).copy()
    p = read(primitive['attributes']['POSITION']).astype(float)
    normal = read(primitive['attributes']['NORMAL']).astype(float)
    uv = read(primitive['attributes']['TEXCOORD_0']).astype(float)
    faces = read(primitive['indices']).reshape(-1,3)
    node = doc['nodes'][0]
    if node.get('matrix') or node.get('translation') or node.get('scale'):
        raise ValueError('Inspect changed scene transforms before importing')
    x,y,z,w = node.get('rotation',[0,0,0,1])
    r = np.array([[1-2*(y*y+z*z),2*(x*y-z*w),2*(x*z+y*w)],
                  [2*(x*y+z*w),1-2*(x*x+z*z),2*(y*z-x*w)],
                  [2*(x*z-y*w),2*(y*z+x*w),1-2*(x*x+y*y)]])
    p = p @ r.T; normal = normal @ r.T
    original = json.loads((ROOT/'AssetSources/AI/A320/processed/manifest.json').read_text())
    p -= original['sourcePivot']; p = np.stack((-p[:,2],p[:,1],p[:,0]),axis=1)*original['metersPerSourceUnit']
    normal = np.stack((-normal[:,2],normal[:,1],normal[:,0]),axis=1)
    normal /= np.maximum(np.linalg.norm(normal,axis=1,keepdims=True),1e-12)
    return raw,p,normal,uv,faces


def mask(name,w,h):
    # Bitmap memory rows run top to bottom; paint samples use bottom-origin V.
    alpha = np.fromfile(ART/(name+'.rgba'),dtype=np.uint8).reshape(h,w,4)[:,:,3].astype(float)/255
    return alpha[::-1]
MASKS={}


def sample(name,u,v):
    m=MASKS[name]; h,w=m.shape
    valid=(u>=0)&(u<=1)&(v>=0)&(v<=1)
    x=np.clip(u*(w-1),0,w-1); y=np.clip(v*(h-1),0,h-1)
    ix=x.astype(int); iy=y.astype(int); jx=np.minimum(ix+1,w-1); jy=np.minimum(iy+1,h-1)
    fx=x-ix; fy=y-iy
    a=(m[iy,ix]*(1-fx)+m[iy,jx]*fx)*(1-fy)+(m[jy,ix]*(1-fx)+m[jy,jx]*fx)*fy
    return a*valid


def rounded_rect(u,v,w,h,r):
    dx=np.maximum(abs(u)-w/2+r,0); dy=np.maximum(abs(v)-h/2+r,0)
    return np.sqrt(dx*dx+dy*dy)-r


def paint(p,n,livery):
    x,y,z=p.T; ax=abs(x)
    color=np.tile([237.,239.,241.],(len(p),1))
    navy=np.array([10.,29.,61.]) if livery=='lufthansa' else np.array([0.,64.,128.])
    wings=(ax>2.2)&(z>-6)&(y>-.8)
    color[wings]=[198,204,210]
    # Wing in-spar panel and understated trailing-edge seams.
    spar=wings&(z>(-3.3+.38*ax))&(z<(1.5+.36*ax))&(ax<13)&(z<10)
    color[spar]=[185,192,199]
    tail=(z>8.7)&(y>2.05)&(ax<.7)
    rear=(z>12.6-.8*y)&(ax<1.65)
    color[tail|rear]=navy
    if livery=='airbus':
        ribbon=(z>9.5-.85*y)&(z<12.6-.8*y)&(ax<2.3)
        color[ribbon]=[52,160,212]
    side=(ax>.5)&(ax<2.35)&(abs(n[:,0])>.25)
    # Readable typography on BOTH physical sides, without mirrored lettering.
    if livery=='lufthansa':
        u=np.where(x<0,(z+13)/7.0,(-z-6)/7.0)
        a=sample('wordmark',u,(y-.82)/1.0)*side
    else:
        u=np.where(x<0,(z+13)/7.0,(-z-6)/7.0)
        a=sample('airbus-wordmark',u,(y-.9)/1.2)*side
    color=color*(1-a[:,None])+navy*a[:,None]
    # Tail branding from precise vector masks. Face the crane toward the nose.
    u=(z-14.25)/2.7 if livery=='lufthansa' else np.where(x<0,(z-14.25)/2.7,(16.95-z)/2.7)
    a=sample('crane' if livery=='lufthansa' else 'a320',u,(y-3.85)/(2.7 if livery=='lufthansa' else 1.3))*tail
    color=color*(1-a[:,None])+np.array([249.,250.,252.])*a[:,None]
    # Door outlines and a regular dark cabin window row.
    for center in [-14.4,13.25]:
        d=rounded_rect(z-center,y-.2,1.05,1.95,.13)
        edge=(abs(d)<.025)&side
        color[edge]=[151,161,172]
    window_center=-13.25+np.round((z+13.25)/.54)*.54
    valid=(z>-13.5)&(z<12.4)&(abs(z+2.5)>.40)&(abs(z+1.4)>.40)&side
    d=rounded_rect(z-window_center,y-.47,.24,.34,.08)
    rim=(d<.028)&valid; glass=(d<0)&valid
    color[rim]=[125,139,153]; color[glass]=[29,43,57]
    for center in [-2.5,-1.4]:
        d=rounded_rect(z-center,y-.55,.56,1.1,.09)
        color[(abs(d)<.021)&side]=[142,153,164]
    # Cockpit panes projected from the side and wrapping onto the forward nose.
    cockpit=(z>-17.65)&(z<-15.45)&(y>.55)&(y<1.45)&(abs(n[:,1])<.85)
    slope=(y-.55)>(-.35*(z+16.7))
    pane=cockpit&slope
    color[pane]=[31,48,65]
    # Pane separators follow z strips; retain a pale surrounding frame.
    color[pane&(abs(z+16.45)<.045)]=[215,220,224]
    engines=(ax>3.8)&(ax<7.8)&(y<-1.0)&(z>-7.8)&(z<-1.0)
    color[engines]=[233,236,239]
    intake=engines&(z<-5.25)&(n[:,2]<-.35)
    color[intake]=[44,53,62]
    winglets=(ax>14.2)&(z>2)&(z<9)
    color[winglets]=navy
    return color


def bake(points,normals,uv,faces,livery,size):
    image=np.full((size,size,3),235,dtype=np.uint8); filled=np.zeros((size,size),bool)
    coords=uv*(size-1)
    for count,f in enumerate(faces):
        t=coords[f]; lo=np.maximum(np.floor(t.min(0)).astype(int),0); hi=np.minimum(np.ceil(t.max(0)).astype(int),size-1)
        if np.any(hi<lo):continue
        xx,yy=np.meshgrid(np.arange(lo[0],hi[0]+1),np.arange(lo[1],hi[1]+1))
        denom=(t[1,1]-t[2,1])*(t[0,0]-t[2,0])+(t[2,0]-t[1,0])*(t[0,1]-t[2,1])
        if abs(denom)<1e-10:continue
        a=((t[1,1]-t[2,1])*(xx-t[2,0])+(t[2,0]-t[1,0])*(yy-t[2,1]))/denom
        b=((t[2,1]-t[0,1])*(xx-t[2,0])+(t[0,0]-t[2,0])*(yy-t[2,1]))/denom
        inside=(a>=-1e-6)&(b>=-1e-6)&((a+b)<=1.000001)
        if not inside.any():continue
        weights=np.stack([a[inside],b[inside],1-a[inside]-b[inside]],axis=1)
        p=weights@points[f]; n=weights@normals[f]
        image[yy[inside],xx[inside]]=np.clip(paint(p,n,livery),0,255).astype(np.uint8)
        filled[yy[inside],xx[inside]]=True
    # Keep a consistent UV-space gutter as resolution rises. At 4K, four
    # pixels were too narrow and exposed pale seams in minified tail islands.
    for _ in range(max(4, size // 256)):
        old=filled.copy()
        for axis,shift in [(0,1),(0,-1),(1,1),(1,-1)]:
            neighbor=np.roll(old,shift,axis=axis); take=(~filled)&neighbor
            if axis==0:take[0 if shift==1 else -1,:]=False
            else:take[:,0 if shift==1 else -1]=False
            image[take]=np.roll(image,shift,axis=axis)[take];filled[take]=True
    return image


def write_usd(path,points,normals,uv,faces,texture):
    def vec(a):return ', '.join('('+', '.join(f'{float(v):.8g}' for v in row)+')' for row in a)
    st=uv.copy();st[:,1]=1-st[:,1]
    text='''#usda 1.0
(defaultPrim = "Aircraft"\nupAxis = "Y"\nmetersPerUnit = 1)
def Xform "Aircraft" (kind = "component") {
 def Mesh "Airframe" (prepend apiSchemas = ["MaterialBindingAPI"]) {
  uniform token subdivisionScheme = "none"
  rel material:binding = </Aircraft/Paint>
'''
    text+='  int[] faceVertexCounts = ['+', '.join(['3']*len(faces))+']\n'
    text+='  int[] faceVertexIndices = ['+', '.join(map(str,faces.ravel()))+']\n'
    text+='  point3f[] points = ['+vec(points)+']\n'
    text+='  normal3f[] normals = ['+vec(normals)+'] (interpolation = "vertex")\n'
    text+='  texCoord2f[] primvars:st = ['+vec(st)+'] (interpolation = "vertex")\n'
    text+='  float3[] extent = ['+vec([points.min(0),points.max(0)])+']\n }\n'
    text+=''' def Material "Paint" {
  token outputs:surface.connect = </Aircraft/Paint/PBR.outputs:surface>
  def Shader "PBR" {
   uniform token info:id = "UsdPreviewSurface"
   color3f inputs:diffuseColor.connect = </Aircraft/Paint/Texture.outputs:rgb>
   float inputs:roughness = 0.55
   float inputs:metallic = 0.05
   token outputs:surface
  }
  def Shader "UV" {
   uniform token info:id = "UsdPrimvarReader_float2"
   string inputs:varname = "st"
   float2 outputs:result
  }
  def Shader "Texture" {
   uniform token info:id = "UsdUVTexture"
'''
    text+='   asset inputs:file = @'+texture+'@\n'
    text+='''   token inputs:sourceColorSpace = "sRGB"
   float2 inputs:st.connect = </Aircraft/Paint/UV.outputs:result>
   token inputs:wrapS = "clamp"
   token inputs:wrapT = "clamp"
   float3 outputs:rgb
  }
 }
}
'''
    path.write_text(text)


def write_glb(path,p,n,uv,f,texture):
    image=texture.read_bytes(); blocks=[];views=[];offset=0
    for a in [p.astype('<f4'),n.astype('<f4'),uv.astype('<f4'),f.astype('<u4').ravel(),np.frombuffer(image,dtype=np.uint8)]:
        block=a.tobytes();views.append(dict(buffer=0,byteOffset=offset,byteLength=len(block)));block+=b'\0'*((-len(block))%4);blocks.append(block);offset+=len(block)
    access=[]
    for i,(count,kind,ctype) in enumerate([(len(p),'VEC3',5126),(len(n),'VEC3',5126),(len(uv),'VEC2',5126),(f.size,'SCALAR',5125)]):
        a=dict(bufferView=i,componentType=ctype,count=count,type=kind)
        if i==0:a.update(min=p.min(0).tolist(),max=p.max(0).tolist())
        access.append(a)
    doc=dict(asset=dict(version='2.0',generator='AeroTrack vector livery baker'),scene=0,scenes=[dict(nodes=[0])],nodes=[dict(mesh=0)],
        meshes=[dict(primitives=[dict(attributes=dict(POSITION=0,NORMAL=1,TEXCOORD_0=2),indices=3,material=0)])],
        materials=[dict(name=path.stem,pbrMetallicRoughness=dict(baseColorTexture=dict(index=0),metallicFactor=.05,roughnessFactor=.55))],
        textures=[dict(source=0)],images=[dict(bufferView=4,mimeType='image/png')],bufferViews=views,accessors=access,buffers=[dict(byteLength=offset)])
    js=json.dumps(doc,separators=(',',':')).encode();js+=b' '*((-len(js))%4);bin=b''.join(blocks)
    path.write_bytes(struct.pack('<III',0x46546c67,2,28+len(js)+len(bin))+struct.pack('<II',len(js),0x4e4f534a)+js+struct.pack('<II',len(bin),0x004e4942)+bin)


def main():
    parser=argparse.ArgumentParser();parser.add_argument('--size',type=int,default=4096);args=parser.parse_args()
    if not 256 <= args.size <= 8192:
        parser.error('Texture size must be between 256 and 8192')
    OUT.mkdir(parents=True,exist_ok=True)
    subprocess.run(['xcrun', 'swift', '-module-cache-path', '/tmp/AeroTrackSwiftCache',
                    str(ROOT/'Scripts/render_livery_artwork.swift'),
                    str(ART/'lufthansa-crane-source.svg'), str(ART)], check=True)
    for name,w,h in [('crane',1024,1024),('wordmark',2400,400),('airbus-wordmark',2200,400),('a320',1200,400)]:MASKS[name]=mask(name,w,h)
    source=ROOT/'AssetSources/AI/A320/A320-uv-master.glb'; raw,p,n,uv,f=load_glb(source)
    metadata=dict(source=source.name,sha256=hashlib.sha256(raw).hexdigest(),triangles=len(f),vertices=len(p),resolution=args.size,uvsPreserved=True,liveries=[])
    for livery in ['lufthansa','airbus']:
        print('Painting',livery,flush=True)
        texture=OUT/(livery+'-basecolor.png');png(texture,bake(p,n,uv,f,livery,args.size))
        write_usd(OUT/(livery+'.usda'),p,n,uv,f,texture.name)
        subprocess.run(['usdcat',str(OUT/(livery+'.usda')),'-o',str(OUT/(livery+'.usdc'))],check=True)
        package=OUT/('A320-'+livery+'.usdz');subprocess.run(['usdzip',str(package),'--asset',str(OUT/(livery+'.usdc'))],check=True)
        shutil.copyfile(package,RUNTIME/package.name)
        write_glb(OUT/('A320-'+livery+'.glb'),p,n,uv,f,texture)
        metadata['liveries'].append(dict(name=livery,texture=texture.name,package=package.name))
        print('Saved',package,flush=True)
    (OUT/'manifest.json').write_text(json.dumps(metadata,indent=2)+'\n')

if __name__=='__main__':main()
